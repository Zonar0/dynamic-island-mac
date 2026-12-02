import AppKit
import Combine
import SwiftUI

enum IslandPresentation: Equatable { case compact, expanded }
enum IslandTab: String, CaseIterable { case media, timer, shelf, system }
enum MediaExtra: String { case lyrics, queue, sound, playlists }

struct HUDContent: Equatable {
    enum Kind: Equatable {
        case volume(muted: Bool)
        case brightness
        case message(title: String, subtitle: String, symbol: String, color: Color)
        /// Bannière « nouveau morceau » (pochette lue dans MediaManager).
        case track(title: String, artist: String)
        /// Alerte interactive (notification d'app, appel, capture, AirDrop…).
        case alert(IslandAlert)
    }
    var kind: Kind
    var value: Double

    var isMessage: Bool {
        switch kind {
        case .message, .track, .alert: return true
        default: return false
        }
    }
}

/// État central de l'île : présentation, tailles, HUD, visibilité.
@MainActor
final class IslandViewModel: ObservableObject {
    @Published var presentation: IslandPresentation = .compact
    @Published var tab: IslandTab = .media
    @Published var mediaExtra: MediaExtra? = nil
    /// Un fichier est glissé au-dessus de l'île.
    @Published var dropTargeted = false
    /// Saisie en cours (nom de tâche) : l'île ne se replie pas.
    @Published var isEditingText = false
    @Published private(set) var hud: HUDContent?
    @Published private(set) var hiddenForFullscreen = false
    @Published var compactHeight: CGFloat = 24
    /// Largeur de l'encoche physique éventuelle (MacBook Pro). 0 sur MacBook Air M1.
    @Published var physicalNotchWidth: CGFloat = 0
    /// Agrandissement propre à l'écran de cette île (écrans de tailles différentes en mode automatique).
    @Published var zoom: CGFloat = 1
    /// Largeur maximale de l'île compacte pour ne pas recouvrir les menus / icônes (unités de l'île, ∞ = aucune).
    @Published var maxCompactWidth: CGFloat = .infinity
    /// Préréglage de taille de l'écran : largeur relative et distance du haut propres à cette île.
    @Published var widthFactor: CGFloat = 1
    @Published var topOffsetOverride: CGFloat?
    /// Rendu hors écran (images de documentation) : pas de vues AppKit.
    var isSnapshot = false
    /// Nom de l'écran de cette île (préréglages par écran).
    var screenName = ""
    /// Largeur à l'échelle de cette île.
    func Wd(_ v: CGFloat) -> CGFloat { W(v) * widthFactor }
    /// Largeur de l'écran de cette île (unités de l'île) : l'île ouverte n'en dépasse jamais.
    @Published var screenWidth: CGFloat = 1470
    /// Taille du canevas transparent qui contient l'île (unités de l'île).
    var canvasSize: CGSize { IslandWindowController.baseWindowSize(screenWidth: screenWidth, factor: widthFactor) }

    let settings: AppSettings
    let media: MediaManager
    let pomodoro: PomodoroTimer
    var openSettings: (SettingsTab?) -> Void = { _ in }

    private var hudWork: DispatchWorkItem?
    private var cancellables = Set<AnyCancellable>()

    static let spring = Animation.spring(response: 0.48, dampingFraction: 0.82)

    init(settings: AppSettings, media: MediaManager, pomodoro: PomodoroTimer) {
        self.settings = settings
        self.media = media
        self.pomodoro = pomodoro
        // La taille dépend de l'activité média / minuteur : on relaie leurs changements.
        media.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        pomodoro.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        settings.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        PowerState.shared.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        // Activités en direct (micro / caméra, téléchargements, Concentration).
        PrivacyMonitor.shared.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        DownloadMonitor.shared.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        FocusMonitor.shared.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        RecordingMonitor.shared.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        CapsLockMonitor.shared.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
    }

    // MARK: - Dérivés

    /// Écran avec une vraie encoche (MacBook Pro 14/16", MacBook Air M2 et suivants).
    var hasPhysicalNotch: Bool { physicalNotchWidth > 0 }
    var isNotch: Bool { settings.style == .notch }
    /// Style « encoche » sur un écran à encoche : l'île épouse l'encoche matérielle (rien n'est dessiné dessous).
    /// En style « bulle », la bulle se place simplement sous l'encoche.
    var fitsHardwareNotch: Bool { hasPhysicalNotch && isNotch }

    /// Décalage vertical du contenu des HUD et alertes : sous l'encoche matérielle (rien n'y est visible),
    /// ou légèrement abaissé dans l'encoche dessinée.
    var hudContentTop: CGFloat {
        if fitsHardwareNotch { return compactHeight + S(2) }
        return isNotch ? compactHeight * 0.35 : 0
    }
    /// Hauteur ajoutée aux HUD et alertes pour que leur contenu passe sous l'encoche matérielle.
    private var physicalNotchExtra: CGFloat { fitsHardwareNotch ? compactHeight * 0.65 + S(2) : 0 }

    /// Fond de l'île selon le thème choisi.
    var backgroundColor: Color {
        switch settings.islandTheme {
        case .black: return .black
        case .graphite: return Color(red: 0.13, green: 0.13, blue: 0.14)
        case .midnight: return Color(red: 0.05, green: 0.07, blue: 0.17)
        case .artwork:
            // L'île compacte en mode encoche reste noire (continuité avec le bord de l'écran).
            guard hasMedia, media.artwork != nil, isExpanded || !isNotch else { return .black }
            return media.tint.darkened(0.78)
        case .custom: return Color(hex: settings.themeColorHex) ?? .black
        }
    }

    /// Alignement horizontal de l'île sur l'écran.
    var horizontalAlignment: HorizontalAlignment {
        switch settings.islandPosition {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }
    var isExpanded: Bool { presentation == .expanded }
    var hasMedia: Bool { media.current != nil }
    var hasActivity: Bool { hasMedia || pomodoro.isActive || !liveActivities.isEmpty }

    /// Activités en direct affichées à droite de l'île compacte.
    enum LiveActivity: Hashable { case recording, mic, camera, download, focus, capsLock }
    var liveActivities: [LiveActivity] {
        guard settings.liveActivities else { return [] }
        var out: [LiveActivity] = []
        if settings.recordingIndicator && RecordingMonitor.shared.isRecording { out.append(.recording) }
        if settings.privacyIndicators && PrivacyMonitor.shared.cameraActive { out.append(.camera) }
        if settings.privacyIndicators && PrivacyMonitor.shared.micActive { out.append(.mic) }
        if settings.downloadsActivity && !DownloadMonitor.shared.items.isEmpty { out.append(.download) }
        if settings.focusIndicator && FocusMonitor.shared.activeName != nil { out.append(.focus) }
        if settings.capsLockIndicator && CapsLockMonitor.shared.isOn { out.append(.capsLock) }
        return out
    }
    /// Mac branché : icône de charge dans l'île.
    var showsCharging: Bool {
        let p = PowerState.shared
        return settings.showChargingIndicator && p.hasBattery && p.onAC
    }
    var isVisible: Bool { !(hiddenForFullscreen && hud == nil) }

    var baseHeight: CGFloat { isNotch ? compactHeight : S(32) }
    var topOffset: CGFloat {
        if isNotch { return 0 }
        let wanted = topOffsetOverride ?? CGFloat(settings.bubbleTopOffset)
        // Bulle sur un écran à encoche : juste sous l'encoche, jamais derrière.
        return hasPhysicalNotch ? max(wanted, compactHeight + S(6)) : wanted
    }

    /// Île masquée car rien n'est en cours (option « Masquer quand rien n'est en cours »).
    var isIdleHidden: Bool {
        settings.hideWhenIdle && !fitsHardwareNotch && !hasActivity && !showsCharging && hud == nil && !isExpanded
    }

    /// Rayon de l'évasement concave en haut (encoche uniquement).
    var flare: CGFloat { isNotch ? (isExpanded || hud?.isMessage == true ? S(14) : 6) : 0 }
    /// Rayon des coins supérieurs convexes (bulle uniquement).
    var topCorner: CGFloat { isNotch ? 0 : bubbleRadius }
    var bottomCorner: CGFloat {
        if isNotch { return isExpanded ? S(28) : (hud?.isMessage == true ? S(20) : 11) }
        return bubbleRadius
    }
    private var bubbleRadius: CGFloat {
        let s = size
        return isExpanded ? S(32) : min(s.height / 2, s.width / 2, S(26))
    }
    var contentInset: CGFloat { isNotch ? flare + S(14) : (isExpanded ? S(22) : baseHeight * 0.32) }

    /// Tout ce qui définit la silhouette : sert de clé d'animation (une seule forme, donc morphing fluide).
    struct Geometry: Equatable {
        var size: CGSize
        var flare: CGFloat
        var topCorner: CGFloat
        var bottomCorner: CGFloat
        var topOffset: CGFloat
        var opacity: Double
    }

    var geometry: Geometry {
        Geometry(size: size, flare: flare, topCorner: topCorner, bottomCorner: bottomCorner,
                 topOffset: topOffset, opacity: isVisible && !(isIdleHidden && !isNotch) ? 1 : 0)
    }

    /// Hauteur de l'en-tête (onglets) de l'île ouverte : au moins la barre des menus, mais jamais
    /// plus petite que les onglets mis à l'échelle (sinon ils touchent le bord de l'écran en mode encoche).
    /// Avec une encoche matérielle, les onglets passent sous l'encoche (sinon leur milieu serait caché).
    var expandedHeaderHeight: CGFloat {
        if fitsHardwareNotch { return compactHeight + S(28) }
        return isNotch ? max(compactHeight, S(32)) : S(22)
    }

    /// Largeur minimale de l'encoche dessinée. Avec une encoche matérielle : exactement sa largeur
    /// (le corps de la forme = largeur − 2 × évasement de 6 pt), pour qu'au repos l'île se confonde avec elle.
    private var minNotch: CGFloat {
        fitsHardwareNotch ? physicalNotchWidth + 2 * 6 + 2 : Wd(190)
    }

    var size: CGSize {
        let h = baseHeight
        let band = expandedHeaderHeight
        if isIdleHidden {
            // Encoche : se rétracte dans le bord. Bulle : se contracte en petite pilule puis s'efface.
            return isNotch ? CGSize(width: max(S(40), min(minNotch, compactSize.width) - S(40)), height: 0)
                           : CGSize(width: S(44), height: S(12))
        }
        if let hud {
            if case .alert(let a) = hud.kind, a.isRich {
                // Alerte avec boutons / champ de réponse / vignette : un peu plus grande.
                return CGSize(width: min(isNotch ? max(Wd(400), minNotch + S(80)) : Wd(380), screenWidth - 16),
                              height: isNotch ? h + S(62) + physicalNotchExtra : S(88))
            }
            if hud.isMessage {
                return CGSize(width: min(isNotch ? max(Wd(360), minNotch + S(60)) : Wd(340), screenWidth - 16),
                              height: isNotch ? h + S(26) + physicalNotchExtra : S(52))
            }
            // Volume / luminosité : sous une encoche matérielle, la barre passe en dessous.
            return CGSize(width: min(isNotch ? max(Wd(320), minNotch + S(60)) : Wd(290), screenWidth - 16),
                          height: fitsHardwareNotch ? h + S(30) : (isNotch ? h : S(34)))
        }
        if isExpanded {
            // Paroles grand format.
            if tab == .media && hasMedia && mediaExtra == .lyrics {
                return CGSize(width: EW(isNotch ? 470 : 440, screenWidth: screenWidth, factor: widthFactor), height: (isNotch ? band : S(12)) + S(318))
            }
            // Base au plus juste pour le lecteur ; le minuteur et l'étagère ont besoin d'un peu plus.
            var extra: CGFloat = 0
            switch tab {
            case .media: extra = (hasMedia && mediaExtra != nil) ? S(82) : 0
            case .timer: extra = S(56)
            case .shelf: extra = S(22)
            case .system: extra = -S(4) + (DownloadMonitor.shared.items.isEmpty ? 0 : S(26))
            }
            return CGSize(width: EW(isNotch ? 450 : 420, screenWidth: screenWidth, factor: widthFactor), height: (isNotch ? band + S(106) : S(144)) + extra)
        }
        return compactSize
    }

    /// Taille de l'île compacte (indépendante de l'état ouvert / HUD) : le contenu compact s'y tient
    /// pendant les animations, sans grossir quand l'île s'ouvre.
    var compactSize: CGSize {
        if fitsHardwareNotch { return physicalNotchCompactSize }
        let h = baseHeight
        var w: CGFloat
        var minimum: CGFloat
        let height: CGFloat
        if hasActivity {
            w = isNotch ? max(Wd(270), minNotch + S(80)) : Wd(230)
            minimum = S(isNotch ? 104 : 96)
            if hasMedia && pomodoro.isActive && settings.showTimerInCompact { w += S(58); minimum += S(58) }
            if showsCharging { w += S(24); minimum += S(24) }
            let live = CGFloat(liveActivities.count) + (liveActivities.contains(.recording) ? 1.6 : 0)
            if live > 0 {
                w += S(19) * live; minimum += S(19) * live
                // Sans musique ni minuteur, l'île n'a besoin que de la place des indicateurs.
                if !hasMedia && !pomodoro.isActive {
                    w = isNotch ? max(minNotch, S(70) + S(19) * live) : S(56) + S(19) * live
                    minimum = S(30) + S(19) * live
                }
            }
            height = h
        } else if showsCharging {
            w = isNotch ? minNotch + S(70) : Wd(170)
            minimum = S(isNotch ? 70 : 64)
            height = isNotch ? h : S(30)
        } else {
            w = isNotch ? minNotch : Wd(120)
            minimum = S(isNotch ? 60 : 56)
            height = isNotch ? h : S(28)
        }
        // Ne recouvre ni les menus ni les icônes de la barre des menus (sauf encoche physique, déjà « perdue »).
        if physicalNotchWidth == 0 {
            w = min(w, max(minimum, maxCompactWidth))
        }
        return CGSize(width: w, height: height)
    }

    /// Île compacte autour d'une encoche matérielle : rien ne doit être dessiné sous l'encoche, donc le contenu
    /// va dans deux « oreilles » de part et d'autre, de même largeur (l'île reste centrée sur l'encoche).
    private var physicalNotchCompactSize: CGSize {
        let h = baseHeight
        let gap = S(8)
        // Côté gauche : pochette, icône du minuteur ou anneau de charge.
        var left: CGFloat = 0
        if media.current != nil { left = max(14, h - 7) }
        else if pomodoro.isActive { left = h * 0.5 }
        else if showsCharging { left = max(16, h * 0.72) }
        // Côté droit : chrono, charge, activités en direct, égaliseur.
        var right: [CGFloat] = []
        if pomodoro.isActive && (media.current == nil || settings.showTimerInCompact) { right.append(S(58)) }
        if showsCharging { right.append(hasActivity ? max(14, h * 0.6) : S(62)) }
        for item in liveActivities { right.append(item == .recording ? S(48) : max(14, h * 0.6)) }
        if media.current != nil && settings.showEqualizer { right.append(S(18)) }
        let rightWidth = right.reduce(0, +) + gap * CGFloat(max(0, right.count - 1))
        let content = max(left, rightWidth)
        guard content > 0 else { return CGSize(width: minNotch, height: h) }   // au repos : exactement l'encoche
        let ear = content + S(10) + 6 + S(6)      // marge intérieure + évasement + écart avec l'encoche
        return CGSize(width: physicalNotchWidth + 2 * ear, height: h)
    }

    // MARK: - Actions

    func expand() {
        guard presentation != .expanded, isVisible else { return }
        if !hasMedia && pomodoro.isActive { tab = .timer }
        withAnimation(Self.spring) { presentation = .expanded }
        Feedback.play(.open)
        media.isExpanded = true
        media.refreshLikeState()
    }

    func collapse() {
        guard presentation != .compact else { return }
        withAnimation(Self.spring) { presentation = .compact }
        if settings.uiSounds { Feedback.sound(settings.uiSoundName, volume: Float(settings.uiSoundVolume) * 0.5) }
        media.isExpanded = false
    }

    func setFullscreen(_ fullscreen: Bool) {
        let hide = fullscreen && settings.hideInFullscreen
        guard hide != hiddenForFullscreen else { return }
        withAnimation(.easeInOut(duration: 0.25)) { hiddenForFullscreen = hide }
        if hide { collapse() }
    }

    var onEndEditing: () -> Void = {}
    func endEditing() { onEndEditing() }

    /// Fichier glissé au-dessus de l'île : on l'ouvre sur l'étagère.
    func setDropTargeted(_ targeted: Bool) {
        guard targeted != dropTargeted else { return }
        dropTargeted = targeted
        if targeted && settings.shelfEnabled {
            tab = .shelf
            expand()
        }
    }

    func hideHUD() {
        hudWork?.cancel()
        hud = nil
    }

    /// L'alerte reste affichée (souris dessus, réponse en cours).
    @Published var holdHUD = false {
        didSet { if !holdHUD && oldValue && hud != nil { scheduleHUDDismiss(after: 2.5) } }
    }

    func dismissHUD() {
        hudWork?.cancel()
        holdHUD = false
        withAnimation(Self.spring) { hud = nil }
    }

    private func scheduleHUDDismiss(after delay: Double) {
        hudWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.holdHUD { return }
                withAnimation(Self.spring) { self.hud = nil }
            }
        }
        hudWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Retire l'alerte `id` si elle est affichée (appel terminé, bannière disparue…).
    func dismissAlert(id: String) {
        if case .alert(let a) = hud?.kind, a.id == id { dismissHUD() }
    }

    func showHUD(_ kind: HUDContent.Kind, value: Double, duration: Double? = nil) {
        // Une réponse en cours n'est jamais remplacée par une autre notification.
        if holdHUD, case .alert = hud?.kind { return }
        hudWork?.cancel()
        let content = HUDContent(kind: kind, value: value)
        if hud == nil {
            withAnimation(Self.spring) { hud = content }
        } else {
            withAnimation(.easeOut(duration: 0.15)) { hud = content }
        }
        scheduleHUDDismiss(after: duration ?? settings.hudDuration)
    }
}
