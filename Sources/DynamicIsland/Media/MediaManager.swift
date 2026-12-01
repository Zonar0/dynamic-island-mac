import AppKit
import CoreAudio
import Combine
import SwiftUI

/// Agrège Spotify et YouTube, choisit la source affichée et expose les commandes.
@MainActor
final class MediaManager: ObservableObject {
    @Published private(set) var current: NowPlaying?
    @Published private(set) var artwork: NSImage?
    /// Pochette floutée (fond de la vue des paroles).
    @Published private(set) var blurredArtwork: NSImage?
    @Published private(set) var tint: Color = .white
    @Published private(set) var isLiked: Bool?
    @Published private(set) var likeMessage: String?
    /// Vrai si un onglet YouTube a été trouvé mais que le JavaScript via Apple Events est désactivé.
    @Published private(set) var youtubeJSBlocked = false

    @Published private(set) var lyrics: LyricsResult?
    @Published private(set) var lyricsLoading = false
    @Published private(set) var upNext: [SpotifyAPI.QueueItem] = []
    @Published private(set) var queueMessage: String?
    @Published private(set) var spotifyVolume: Int?
    /// Modes de lecture (Spotify : via les boutons de l'app ; YouTube : boucle de la vidéo).
    @Published private(set) var shuffle: ShuffleMode?
    @Published private(set) var repeatMode: RepeatMode?
    /// Smart shuffle et « répéter le titre » disponibles (lecture des boutons de Spotify possible).
    @Published private(set) var modesPrecise = false

    var onNeedsSpotifyLogin: () -> Void = {}
    /// Nouveau morceau (pour la bannière « Lecture en cours »).
    var onTrackChange: (NowPlaying) -> Void = { _ in }

    private let settings: AppSettings
    private let api = SpotifyAPI.shared
    private let spotify = SpotifyBridge()
    private let youtube = YouTubeBridge()
    private let modes = SpotifyModes()
    private let queue = DispatchQueue(label: "dynamicisland.media.scripts", qos: .userInitiated)

    private var timer: Timer?
    private var polling = false
    private var tick = 0
    private var lastTabs: [YouTubeTab] = []
    private var lastSpotify: NowPlaying?
    private var screensAsleep = false
    var volumeDragging = false
    /// Le panneau des paroles est affiché : synchronisation fine.
    var lyricsVisible = false {
        didSet {
            if lyricsVisible && !oldValue {
                outputLatency = AudioLatency.currentOutputLatency()
                poll(force: true)
            }
        }
    }
    /// Retard entre la position du lecteur et le son réellement entendu (sortie audio, TV…).
    private(set) var outputLatency: Double = 0
    private var currentTab: YouTubeTab?
    private var lastSourceWasYouTube = false
    private var lastSourceWasSystem = false
    private let system = SystemNowPlaying.shared
    private static let browserBundles: Set<String> = ["com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser",
                                                      "com.brave.Browser", "com.microsoft.edgemac", "org.mozilla.firefox",
                                                      "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "com.apple.SafariTechnologyPreview"]
    private var lastYouTubeID: String?
    private var artworkURL: URL?
    private var artCache: [URL: NSImage] = [:]
    private var likedCache: [String: Bool] = [:]
    private var messageWork: DispatchWorkItem?
    private var cancellables = Set<AnyCancellable>()

    init(settings: AppSettings) {
        self.settings = settings
    }

    /// L'île est déployée : on rafraîchit plus souvent (barre de progression visible).
    var isExpanded = false {
        didSet { if isExpanded && !oldValue { poll(force: true); refreshModes() } }
    }

    func start() {
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = 0.4
        RunLoop.main.add(t, forMode: .common)
        timer = t

        // Spotify (et Spicetify) publie une notification à chaque changement : réaction immédiate.
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.spotify.client.PlaybackStateChanged"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll(force: true) }
        }
        // Économie d'énergie : aucune requête pendant que les écrans dorment.
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensAsleep = true }
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.screensAsleep = false
                self?.poll(force: true)
            }
        }
        NotificationCenter.default.addObserver(forName: .spotifyAuthChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.likedCache.removeAll()
                self?.refreshLikeState()
            }
        }
        observeSpicetify()
        system.onChange = { [weak self] in
            guard let self else { return }
            // Un navigateur se met à jouer : on lit tout de suite l'onglet YouTube (pochette, boucle…).
            if let i = self.system.info, Self.browserBundles.contains(i.bundleID), i.isPlaying, !self.lastSourceWasYouTube {
                self.poll(force: true)
            }
            self.apply(spotify: nil, fetchedSpotify: false, youtube: nil)
        }
        if settings.otherAppsEnabled { system.start() }
        settings.$otherAppsEnabled.dropFirst().sink { [weak self] on in
            guard let self else { return }
            if on { self.system.start() } else { self.system.stop() }
        }.store(in: &cancellables)
        settings.$tintFromArtwork.dropFirst().sink { [weak self] on in
            guard let self else { return }
            self.tint = on ? (self.artwork?.vibrantTint() ?? .white) : self.settings.accentColor
        }.store(in: &cancellables)
        settings.$accentHex.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self, !self.settings.tintFromArtwork else { return }
            DispatchQueue.main.async { self.tint = self.settings.accentColor }
        }.store(in: &cancellables)
        $current.map { $0?.isPlaying ?? false }.removeDuplicates()
            .combineLatest(settings.$liveVisualizer, settings.$showEqualizer)
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { playing, live, eq in AudioLevelMeter.shared.setActive(playing && live && eq) }
            .store(in: &cancellables)
        // Nouvelle sortie audio : le visualiseur se rebranche dessus.
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main) { _, _ in
            let meter = AudioLevelMeter.shared
            guard meter.isRunning else { return }
            meter.setActive(false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { meter.setActive(true) }
        }
        poll(force: true)
    }

    // MARK: - Polling

    /// Cadence adaptative (économie de batterie) :
    /// - Spotify : sur notification, toutes les 2 s si l'île est ouverte, sinon toutes les 6 s (resynchronisation).
    /// - YouTube : 1–2 s s'il est la source affichée, sinon toutes les 4 s pour détecter une nouvelle lecture.
    func poll(force: Bool = false) {
        ListeningStats.shared.tick(current)
        guard !polling, !screensAsleep || force else { return }
        tick += 1
        let spotifyRunning = settings.spotifyEnabled && SpotifyBridge.isRunning
        let browsers = settings.youtubeEnabled ? YouTubeBridge.runningBrowsers() : []
        if !spotifyRunning { lastSpotify = nil }
        if browsers.isEmpty { lastTabs = [] }

        let spotifyIsCurrent = current?.source == .spotify
        // Spotify prévient lui-même à chaque changement (notification) : les relevés réguliers ne servent qu'à
        // recaler la position. Paroles affichées : chaque seconde ; île ouverte : 2 s ; sinon rarement.
        let spotifyPlaying = spotifyIsCurrent && current?.isPlaying == true
        let spotifyEvery = lyricsVisible ? 1 : (isExpanded && spotifyIsCurrent ? 2 : (spotifyPlaying ? 15 : 60))
        let wantSpotify = spotifyRunning && (force || tick % spotifyEvery == 0)
        // YouTube : interroger Safari / Chrome coûte cher (à eux aussi). Quand « À l'écoute » de macOS est
        // disponible, on ne le fait que si un navigateur est l'app qui joue.
        let browserPlaying: Bool = {
            guard system.isReliable else { return true }
            guard let i = system.info else { return false }
            return Self.browserBundles.contains(i.bundleID)
        }()
        let ytCadence: Int
        if lastSourceWasYouTube && current?.isPlaying == true { ytCadence = isExpanded || lyricsVisible ? 1 : 3 }
        else if browserPlaying { ytCadence = 4 }
        else { ytCadence = system.isReliable ? 0 : 10 }
        let wantYouTube = !browsers.isEmpty && ytCadence > 0 && (force || tick % ytCadence == 0)

        guard wantSpotify || wantYouTube else {
            // Rien à interroger : on met tout de même à jour la sélection (source fermée…).
            if (current != nil) && !spotifyRunning && browsers.isEmpty { apply(spotify: nil, fetchedSpotify: true, youtube: []) }
            return
        }

        polling = true
        let readModes = isExpanded && !link.connected && (current?.source == .spotify || current == nil)
        let spotify = self.spotify, youtube = self.youtube
        queue.async {
            let s = wantSpotify ? spotify.fetch() : nil
            let vol = wantSpotify ? spotify.lastVolume : nil
            let modeState = (wantSpotify && readModes) ? self.modes.read() : nil
            let y: [YouTubeTab]? = wantYouTube ? youtube.fetch(browsers: browsers) : nil
            Task { @MainActor in
                if wantSpotify, let vol, !self.volumeDragging { self.spotifyVolume = vol }
                if let modeState, !self.modesBusy { self.applyModes(modeState) }
                self.apply(spotify: s, fetchedSpotify: wantSpotify, youtube: y)
                self.polling = false
            }
        }
    }

    private func apply(spotify fetched: NowPlaying?, fetchedSpotify: Bool, youtube y: [YouTubeTab]?) {
        if fetchedSpotify { lastSpotify = fetched }
        let s = lastSpotify
        if let y {
            lastTabs = y
            youtubeJSBlocked = y.contains { !$0.jsAvailable }
        }
        // Sans JavaScript on ne connaît pas l'état de lecture : on ne retient que l'onglet actif au premier plan.
        let tabs = lastTabs.filter { $0.jsAvailable || $0.isFrontActive }

        // Autres apps (« À l'écoute » de macOS) : ni Spotify ni un navigateur déjà lu via YouTube.
        var sys: NowPlaying?
        if settings.otherAppsEnabled, let i = system.info, i.bundleID != SpotifyBridge.bundleID,
           !(Self.browserBundles.contains(i.bundleID) && !tabs.isEmpty) {
            var artURL: URL?
            if let a = system.artwork {
                let url = URL(string: "di-artwork://local/\(UInt(bitPattern: a.key.hashValue))")!
                artCache[url] = a.image
                artURL = url
            }
            sys = NowPlaying(source: .system(bundleID: i.bundleID, app: i.appName, video: i.isVideo),
                             id: "\(i.bundleID)|\(i.title)|\(i.artist)", title: i.title, artist: i.artist,
                             artworkURL: artURL, isPlaying: i.isPlaying, duration: i.duration,
                             position: i.elapsed + (i.isPlaying ? max(0, Date().timeIntervalSince(i.timestamp)) : 0),
                             fetchedAt: Date())
        }

        var pick: NowPlaying?
        var tab: YouTubeTab?
        if let s, s.isPlaying {
            pick = s; lastSourceWasYouTube = false; lastSourceWasSystem = false
        } else if let t = tabs.first(where: { $0.info.isPlaying }) {
            pick = t.info; tab = t; lastSourceWasYouTube = true; lastSourceWasSystem = false; lastYouTubeID = t.info.id
        } else if let sys, sys.isPlaying {
            pick = sys; lastSourceWasYouTube = false; lastSourceWasSystem = true
        } else if lastSourceWasYouTube, let t = tabs.first(where: { $0.info.id == lastYouTubeID }) {
            pick = t.info; tab = t
        } else if lastSourceWasSystem, let sys {
            pick = sys
        } else if let s {
            pick = s; lastSourceWasYouTube = false; lastSourceWasSystem = false
        } else if let sys {
            pick = sys; lastSourceWasSystem = true
        } else {
            lastSourceWasYouTube = false; lastSourceWasSystem = false
        }

        currentTab = tab
        if let tab {
            let r: RepeatMode = tab.loop ? .track : .off
            if repeatMode != r { repeatMode = r }
            if shuffle != nil { shuffle = nil }
        }
        let previousID = current?.id
        if let pick, let cur = current, Self.sameContent(pick, cur) {
            // Même morceau, même état : on ne republie que si la position a dérivé (évite des rendus inutiles).
            // Tolérance serrée quand les paroles sont visibles (sinon on évite des rendus inutiles).
            let tolerance = lyricsVisible ? 0.12 : 1.5
            if abs(cur.currentPosition(at: Date()) - pick.position) > tolerance { current = pick }
        } else if pick?.id != current?.id || (pick == nil) != (current == nil) {
            withAnimation(.easeInOut(duration: 0.25)) { current = pick }
        } else {
            current = pick
        }
        loadArtwork(pick?.artworkURL)
        if pick?.id != previousID {
            refreshLikeState(useCache: true)
            loadLyrics()
            if isExpanded { refreshQueue() }
            if previousID != nil, let pick, pick.isPlaying { onTrackChange(pick) }
        }
    }

    private static func sameContent(_ a: NowPlaying, _ b: NowPlaying) -> Bool {
        a.id == b.id && a.source == b.source && a.title == b.title && a.artist == b.artist
            && a.isPlaying == b.isPlaying && a.artworkURL == b.artworkURL && abs(a.duration - b.duration) < 1
    }

    func debugModes(shuffle: ShuffleMode?, repeatMode: RepeatMode?) {
        self.shuffle = shuffle; self.repeatMode = repeatMode; modesPrecise = true
    }

    func debugExtras(lyrics: LyricsResult?, queue: [SpotifyAPI.QueueItem], volume: Int?) {
        self.lyrics = lyrics
        upNext = queue
        spotifyVolume = volume
    }

    /// Utilisé par le mode --snapshot pour générer des aperçus.
    func debugInject(_ np: NowPlaying?, artwork: NSImage?, liked: Bool?) {
        current = np
        self.artwork = artwork
        tint = artwork?.vibrantTint() ?? .white
        isLiked = liked
    }

    // MARK: - Pochette

    private func loadArtwork(_ url: URL?) {
        guard url != artworkURL else { return }
        artworkURL = url
        guard let url else {
            artwork = nil; blurredArtwork = nil; tint = .white
            return
        }
        if let img = artCache[url] { setArtwork(img); return }
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let img = NSImage(data: data) else { return }
            if artCache.count > 40 { artCache.removeAll() }
            artCache[url] = img
            if artworkURL == url { setArtwork(img) }
        }
    }

    private func setArtwork(_ img: NSImage) {
        let source = img
        DispatchQueue.global(qos: .utility).async {
            let blurred = source.blurredForBackground()
            DispatchQueue.main.async { MainActor.assumeIsolated { if self.artwork === source { self.blurredArtwork = blurred } } }
        }
        withAnimation(.easeInOut(duration: 0.3)) {
            artwork = img
            tint = settings.tintFromArtwork ? img.vibrantTint() : settings.accentColor
        }
    }

    // MARK: - Commandes

    func togglePlayPause() {
        guard var c = current else { return }
        c.position = c.currentPosition(at: Date()); c.fetchedAt = Date(); c.isPlaying.toggle()
        current = c
        perform(spotify: { $0.playPause() }, youtube: YouTubeBridge.toggleJS, system: "toggle", fallbackKey: SystemMediaKey.play)
    }

    func next() {
        perform(spotify: { $0.next() }, youtube: YouTubeBridge.nextJS, system: "next", fallbackKey: SystemMediaKey.next)
    }

    func previous() {
        perform(spotify: { $0.previous() }, youtube: YouTubeBridge.previousJS, system: "previous", fallbackKey: SystemMediaKey.previous)
    }

    func seek(toFraction f: Double) {
        guard var c = current, c.duration > 0 else { return }
        let target = f * c.duration
        c.position = target; c.fetchedAt = Date()
        current = c
        perform(spotify: { $0.seek(to: target) }, youtube: YouTubeBridge.seekJS(target),
                system: String(format: "seek %.2f", target), fallbackKey: nil)
    }

    private func perform(spotify action: @escaping (SpotifyBridge) -> Void, youtube js: String, system cmd: String, fallbackKey: Int32?) {
        guard let c = current else { return }
        if case .system = c.source {
            system.send(cmd)
            return
        }
        let bridge = spotify, yt = youtube, tab = currentTab
        queue.async {
            if c.source == .spotify {
                action(bridge)
            } else if let tab {
                if !(tab.jsAvailable && yt.run(js: js, on: tab)), let key = fallbackKey {
                    SystemMediaKey.post(key)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            MainActor.assumeIsolated { self?.poll(force: true) }
        }
    }

    func openSource() {
        guard let c = current else { return }
        let bundleID: String
        switch c.source {
        case .spotify: bundleID = SpotifyBridge.bundleID
        case .youtube: bundleID = currentTab?.browser.bundleID ?? "com.apple.Safari"
        case .system(let b, _, _): bundleID = b
        }
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.activate()
    }

    func launchSpotify() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: SpotifyBridge.bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        } else if let web = URL(string: "https://open.spotify.com") {
            NSWorkspace.shared.open(web)
        }
    }

    // MARK: - Paroles

    func loadLyrics() {
        guard settings.lyricsEnabled, let c = current else { lyrics = nil; return }
        let id = c.id
        lyrics = nil
        lyricsLoading = true
        Task {
            let r = await LyricsService.shared.lyrics(title: c.title, artist: c.artist, duration: c.duration)
            guard current?.id == id else { return }
            lyrics = r
            lyricsLoading = false
        }
    }

    // MARK: - File d'attente Spotify

    func refreshQueue() {
        guard let c = current, c.source == .spotify else {
            upNext = []; queueMessage = L("File d'attente disponible avec Spotify uniquement.")
            return
        }
        guard api.isConnected else { upNext = []; queueMessage = L("Connectez Spotify dans les réglages."); return }
        if api.needsReconnectForQueue { queueMessage = L("Reconnectez Spotify (nouvelle autorisation requise).") }
        Task {
            do {
                let q = try await api.queue()
                upNext = q
                queueMessage = q.isEmpty ? L("File d'attente vide.") : nil
            } catch SpotifyAPIError.http(let code, _) where code == 401 || code == 403 {
                queueMessage = L("Reconnectez Spotify (Réglages › Média) pour autoriser la file d'attente.")
            } catch {
                queueMessage = L("File indisponible : {0}", error.localizedDescription)
            }
        }
    }

    /// Saute jusqu'au morceau choisi dans la file (n × « suivant »).
    func skip(toQueueIndex index: Int) {
        let bridge = spotify
        let count = index + 1
        upNext.removeFirst(min(count, upNext.count))
        queueSkipInProgress = true
        queue.async {
            for _ in 0..<count {
                bridge.next()
                usleep(250_000)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.queueSkipInProgress = false
                    self.poll(force: true)
                    self.refreshQueue()
                }
            }
        }
    }
    private var queueSkipInProgress = false

    // MARK: - Aléatoire / répétition

    private var modesBusy = false

    private func applyModes(_ st: SpotifyModes.State) {
        if shuffle != st.shuffle { shuffle = st.shuffle }
        if repeatMode != st.repeatMode { repeatMode = st.repeatMode }
        if modesPrecise != st.precise { modesPrecise = st.precise }
    }

    private let link = SpicetifyLink.shared

    /// Branche l'état venant de l'extension Spicetify (prioritaire quand elle est connectée).
    /// Pochette animée Spotify (Canvas) du titre affiché, si disponible.
    var canvasURL: URL? {
        guard settings.showCanvas, let c = current, c.source == .spotify,
              let cv = link.canvas, cv.track == c.id else { return nil }
        return cv.url
    }

    var canAddToPlaylist: Bool {
        guard let c = current, c.source == .spotify, c.id.hasPrefix("spotify:track:") else { return false }
        return link.connected && !link.needsExtensionUpdate
    }

    func addCurrent(toPlaylist p: SpicetifyLink.PlaylistItem) {
        guard let c = current, c.source == .spotify else { return }
        link.onAdded = { [weak self] ok, _ in
            self?.flash(ok ? L("Ajouté à « {0} »", p.name) : L("Impossible d'ajouter à « {0} »", p.name))
        }
        link.add(track: c.id, toPlaylist: p.id)
    }

    private func observeSpicetify() {
        link.$canvas.map { $0?.url }.removeDuplicates().combineLatest(link.$playlists, link.$playlistsLoading)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        link.$shuffle.combineLatest(link.$repeatMode, link.$connected)
            .receive(on: RunLoop.main)
            .sink { [weak self] shuffle, rep, connected in
                guard let self, connected, self.current?.source == .spotify || self.current == nil else { return }
                if self.shuffle != shuffle { self.shuffle = shuffle }
                if self.repeatMode != rep { self.repeatMode = rep }
                if !self.modesPrecise { self.modesPrecise = true }
            }
            .store(in: &cancellables)
        link.$connected
            .receive(on: RunLoop.main)
            .sink { [weak self] connected in if !connected { self?.modesPrecise = false } }
            .store(in: &cancellables)
    }

    /// Aléatoire : désactivé → aléatoire → aléatoire intelligent → désactivé.
    func cycleShuffle() {
        guard let c = current, c.source == .spotify else { return }
        let next: ShuffleMode
        switch shuffle ?? .off {
        case .off: next = .on
        case .on: next = .smart
        case .smart: next = .off
        }
        if link.connected {
            shuffle = next
            link.setShuffle(next)
            if next == .smart && !link.smartAvailable {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.shuffle != .smart else { return }
                        self.flash(L("Lecture aléatoire intelligente indisponible pour ce contenu"))
                    }
                }
            }
            return
        }
        // Sans l'extension : aléatoire simple uniquement (AppleScript).
        let target: ShuffleMode = next == .smart ? .off : next
        if next == .smart { flash(L("Aléatoire intelligent : installez l'extension Spicetify (Réglages › Média)")) }
        shuffle = target
        modesBusy = true
        let modes = self.modes
        queue.async {
            let st = modes.setShuffle(target)
            Task { @MainActor in
                self.modesBusy = false
                if let st { self.applyModes(st) }
            }
        }
    }

    /// Répétition : désactivée → playlist/album → titre → désactivée. YouTube : boucle de la vidéo.
    func cycleRepeat() {
        guard let c = current else { return }
        if case .youtube = c.source {
            guard let tab = currentTab else { return }
            let newLoop = !(repeatMode == .track)
            repeatMode = newLoop ? .track : .off
            let yt = youtube
            queue.async { _ = yt.run(js: YouTubeBridge.toggleLoopJS, on: tab) }
            return
        }
        let next: RepeatMode
        switch repeatMode ?? .off {
        case .off: next = .context
        case .context: next = .track
        case .track: next = .off
        }
        if link.connected {
            repeatMode = next
            link.setRepeat(next)
            return
        }
        let target: RepeatMode = next == .track ? .off : next
        if next == .track { flash(L("Répéter le titre : installez l'extension Spicetify (Réglages › Média)")) }
        repeatMode = target
        modesBusy = true
        let modes = self.modes
        queue.async {
            let st = modes.setRepeat(target)
            Task { @MainActor in
                self.modesBusy = false
                if let st { self.applyModes(st) }
            }
        }
    }

    /// Relecture immédiate des modes (à l'ouverture de l'île).
    func refreshModes() {
        if link.connected { link.requestState(); return }
        guard current?.source == .spotify, !modesBusy else { return }
        let modes = self.modes
        queue.async {
            let st = modes.read()
            Task { @MainActor in if let st, !self.modesBusy { self.applyModes(st) } }
        }
    }

    // MARK: - Volume Spotify

    func setSpotifyVolume(_ v: Int) {
        spotifyVolume = v
        let bridge = spotify
        queue.async { bridge.setVolume(v) }
    }

    // MARK: - Favoris (Titres likés)

    func refreshLikeState(useCache: Bool = false) {
        guard let c = current, c.source == .spotify else { isLiked = nil; return }
        let uri = c.id
        if useCache || likedCache[uri] != nil { isLiked = likedCache[uri] }
        guard c.canBeLiked, api.isConnected else {
            if !api.isConnected { isLiked = nil }
            return
        }
        Task {
            do {
                let saved = try await api.isSaved(uri)
                likedCache[uri] = saved
                if current?.id == uri { isLiked = saved }
            } catch {
                DebugLog.warn("Spotify", "Vérification du cœur impossible : \(error)")
            }
        }
    }

    func toggleLike() {
        guard let c = current, c.canBeLiked else { return }
        guard api.isConnected else {
            flash(L("Connectez Spotify dans les réglages"))
            onNeedsSpotifyLogin()
            return
        }
        let uri = c.id
        let newValue = !(isLiked ?? false)
        isLiked = newValue
        likedCache[uri] = newValue
        Task {
            do {
                try await api.setSaved(uri, saved: newValue)
                flash(newValue ? L("Ajouté aux Titres likés") : L("Retiré des Titres likés"))
            } catch {
                likedCache[uri] = !newValue
                if current?.id == uri { isLiked = !newValue }
                flash(L("Échec : {0}", error.localizedDescription))
            }
        }
    }

    private func flash(_ text: String) {
        messageWork?.cancel()
        withAnimation { likeMessage = text }
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { withAnimation { self?.likeMessage = nil } }
        }
        messageWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: w)
    }
}
