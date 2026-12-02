import AppKit
import ApplicationServices
import CoreAudio
import CoreMediaIO
import CoreWLAN
import Network

// MARK: - Micro / caméra

/// Indicateurs « micro / caméra utilisés » (comme les points orange / vert de l'iPhone).
@MainActor
final class PrivacyMonitor: ObservableObject {
    static let shared = PrivacyMonitor()
    @Published private(set) var micActive = false
    @Published private(set) var cameraActive = false

    private var started = false
    private var watchedAudio = Set<AudioObjectID>()
    private var watchedCameras = Set<CMIOObjectID>()

    func start() {
        guard !started else { return }
        started = true
        // Nouveaux appareils audio / caméras branchés.
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.watchAll() }
        }
        var caddr = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                              mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                              mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &caddr, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.watchAll() }
        }
        watchAll()
    }

    private func watchAll() {
        for dev in AudioOutputs.allDeviceIDs() where !watchedAudio.contains(dev) && Self.hasInput(dev) {
            watchedAudio.insert(dev)
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                               mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(dev, &a, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.update() }
            }
        }
        for cam in Self.cameras() where !watchedCameras.contains(cam) {
            watchedCameras.insert(cam)
            var a = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                                              mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
                                              mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard))
            CMIOObjectAddPropertyListenerBlock(cam, &a, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.update() }
            }
        }
        update()
    }

    private func update() {
        let mic = AudioOutputs.allDeviceIDs().contains { dev in
            guard Self.hasInput(dev) else { return false }
            // Nos propres appareils agrégés (égaliseur, volume logiciel) ne comptent pas.
            if let uid = AudioOutputs.string(dev, kAudioDevicePropertyDeviceUID), uid.hasPrefix("DynamicIsland-") { return false }
            var running: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                               mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &running) == noErr && running != 0
        }
        let cam = Self.cameras().contains { id in
            var running: UInt32 = 0
            var used: UInt32 = 0
            var a = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                                              mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
                                              mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard))
            return CMIOObjectGetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &running) == 0 && running != 0
        }
        if mic != micActive { micActive = mic }
        if cam != cameraActive { cameraActive = cam }
    }

    private static func hasInput(_ dev: AudioObjectID) -> Bool {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                           mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(dev, &a, 0, nil, &size) == noErr && size > 0
    }

    private static func cameras() -> [CMIOObjectID] {
        var a = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                          mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                          mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &a, 0, nil, &size) == 0, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &a, 0, nil, size, &used, &ids) == 0 else { return [] }
        return ids
    }
}

// MARK: - Téléchargements

/// Téléchargements en cours dans ~/Téléchargements (Safari, Chrome, Firefox, Arc…).
@MainActor
final class DownloadMonitor: ObservableObject {
    static let shared = DownloadMonitor()

    struct Item: Identifiable, Equatable {
        let id: String          // chemin du fichier temporaire
        var name: String
        var fraction: Double?   // nil = progression inconnue
        var bytes: Int64
    }

    @Published private(set) var items: [Item] = []
    var onFinished: (String) -> Void = { _ in }
    /// Fichier reçu par AirDrop (déposé dans Téléchargements).
    var onAirDrop: (URL) -> Void = { _ in }
    private var knownFiles: Set<String>?

    private var source: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    private static let partialExtensions: Set<String> = ["download", "crdownload", "part", "opdownload", "partial"]

    /// Progression globale (moyenne des téléchargements dont on connaît la taille).
    var overallFraction: Double? {
        let known = items.compactMap(\.fraction)
        return known.isEmpty ? nil : known.reduce(0, +) / Double(known.count)
    }

    private var starting = false

    func start() {
        guard source == nil, !starting else { return }
        starting = true
        let path = folder.path
        // Premier accès au dossier Téléchargements : macOS peut afficher une demande d'autorisation, et `open`
        // attend la réponse. Fait sur le fil principal, ça figeait l'app au premier lancement (« ne répond pas »).
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fd = open(path, O_EVTONLY)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.starting else { if fd >= 0 { close(fd) }; return }
                    self.starting = false
                    guard fd >= 0 else { DebugLog.warn("Téléchargements", "Dossier inaccessible (autorisation refusée ?)"); return }
                    let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
                    s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scan() } }
                    s.setCancelHandler { close(fd) }
                    s.resume()
                    self.source = s
                    self.scan()
                }
            }
        }
    }

    func stop() {
        starting = false
        source?.cancel(); source = nil
        timer?.invalidate(); timer = nil
        items = []
    }

    private func scan() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        // Nouveaux fichiers complets : AirDrop les marque (quarantaine « sharingd » / « AirDrop »).
        let complete = Set(names.filter { !$0.hasPrefix(".") && !Self.partialExtensions.contains(($0 as NSString).pathExtension.lowercased()) })
        if let known = knownFiles {
            for n in complete.subtracting(known) {
                let path = folder.appendingPathComponent(n).path
                var buf = [UInt8](repeating: 0, count: 512)
                let len = getxattr(path, "com.apple.quarantine", &buf, buf.count, 0, 0)
                if len > 0, let q = String(bytes: buf[0..<len], encoding: .utf8),
                   q.localizedCaseInsensitiveContains("sharingd") || q.localizedCaseInsensitiveContains("airdrop") {
                    onAirDrop(URL(fileURLWithPath: path))
                }
            }
        }
        knownFiles = complete
        var found: [Item] = []
        for n in names {
            let ext = (n as NSString).pathExtension.lowercased()
            guard Self.partialExtensions.contains(ext) else { continue }
            let path = folder.appendingPathComponent(n).path
            let display = Self.displayName(n)
            let (fraction, bytes) = Self.progress(path: path, ext: ext)
            found.append(Item(id: path, name: display, fraction: fraction, bytes: bytes))
        }
        // Téléchargements terminés : le fichier temporaire a disparu et le fichier final existe.
        for old in items where !found.contains(where: { $0.id == old.id }) {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(old.name).path) { onFinished(old.name) }
        }
        if found != items { items = found }
        // Tant qu'un téléchargement est en cours, on relève la progression chaque seconde.
        if found.isEmpty {
            timer?.invalidate(); timer = nil
        } else if timer == nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.scan() } }
            t.tolerance = 0.3
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    private static func displayName(_ n: String) -> String {
        var s = (n as NSString).deletingPathExtension
        // Chrome : « Unconfirmed 1234.crdownload » → nom inconnu.
        if s.hasPrefix("Unconfirmed ") || s.hasPrefix(".com.google.Chrome") { s = L("Téléchargement") }
        return s
    }

    private static func progress(path: String, ext: String) -> (Double?, Int64) {
        // Les navigateurs publient la progression dans un attribut étendu (barre de progression du Finder).
        let attr = "com.apple.progress.fractionCompleted"
        var buf = [UInt8](repeating: 0, count: 64)
        let len = getxattr(path, attr, &buf, buf.count, 0, 0)
        var fraction: Double?
        if len > 0, let s = String(bytes: buf[0..<len], encoding: .utf8), let v = Double(s.trimmingCharacters(in: .controlCharacters)) {
            fraction = min(1, max(0, v))
        }
        var bytes: Int64 = 0
        if ext == "download" {
            // Safari : paquet .download avec Info.plist.
            let plist = (path as NSString).appendingPathComponent("Info.plist")
            if let d = NSDictionary(contentsOfFile: plist) {
                let done = (d["DownloadEntryProgressBytesSoFar"] as? NSNumber)?.int64Value ?? 0
                let total = (d["DownloadEntryProgressTotalToLoad"] as? NSNumber)?.int64Value ?? 0
                bytes = done
                if fraction == nil, total > 0 { fraction = Double(done) / Double(total) }
            }
        } else {
            bytes = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        return (fraction, bytes)
    }
}

// MARK: - Réseau

/// Débit en direct, changement de Wi-Fi et VPN.
@MainActor
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()

    @Published private(set) var downBps: Double = 0
    @Published private(set) var upBps: Double = 0
    @Published private(set) var wifiName: String?
    @Published private(set) var vpnActive = false
    @Published private(set) var interfaceName = ""

    enum Event { case wifi(String?), vpn(Bool), offline }
    var onEvent: (Event) -> Void = { _ in }

    private let monitor = NWPathMonitor()
    private var lastCounters: (rx: UInt64, tx: UInt64, at: Date)?
    private var rateTimer: Timer?
    private var started = false
    private var lastOnline = true

    func start() {
        guard !started else { return }
        started = true
        wifiName = CWWiFiClient.shared().interface()?.ssid()
        vpnActive = Self.vpnUp()
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.pathChanged(path) } }
        }
        monitor.start(queue: DispatchQueue(label: "dynamicisland.network"))
    }

    private func pathChanged(_ path: NWPath) {
        let online = path.status == .satisfied
        if !online && lastOnline { onEvent(.offline) }
        lastOnline = online
        // Laisse le temps au Wi-Fi d'annoncer son nom.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let vpn = Self.vpnUp()
                if vpn != self.vpnActive { self.vpnActive = vpn; self.onEvent(.vpn(vpn)) }
                let ssid = CWWiFiClient.shared().interface()?.ssid()
                let usesWifi = path.usesInterfaceType(.wifi)
                if usesWifi && !path.isExpensive, ssid != self.wifiName || (online && !self.lastWifiAnnounced) {
                    self.wifiName = ssid
                    self.lastWifiAnnounced = true
                    if online { self.onEvent(.wifi(ssid)) }
                } else if !usesWifi {
                    self.wifiName = nil
                    self.lastWifiAnnounced = false
                }
            }
        }
    }
    private var lastWifiAnnounced = true

    /// Débit : relevé toutes les secondes uniquement pendant que l'onglet Système est affiché.
    func setRateSampling(_ on: Bool) {
        if on, rateTimer == nil {
            lastCounters = nil
            sample()
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.sample() } }
            RunLoop.main.add(t, forMode: .common)
            rateTimer = t
        } else if !on {
            rateTimer?.invalidate(); rateTimer = nil
        }
    }

    private func sample() {
        let (rx, tx, name) = Self.counters()
        let now = Date()
        if let last = lastCounters {
            let dt = max(0.2, now.timeIntervalSince(last.at))
            downBps = Double(rx &- last.rx) / dt
            upBps = Double(tx &- last.tx) / dt
        }
        interfaceName = name
        lastCounters = (rx, tx, now)
    }

    /// Octets reçus / envoyés sur les interfaces physiques actives (Wi-Fi, Ethernet).
    private static func counters() -> (UInt64, UInt64, String) {
        var rx: UInt64 = 0, tx: UInt64 = 0
        var names: [String] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return (0, 0, "") }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let ifa = cur.pointee
            let name = String(cString: ifa.ifa_name)
            if ifa.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), name.hasPrefix("en"),
               (ifa.ifa_flags & UInt32(IFF_UP)) != 0, let data = ifa.ifa_data {
                let d = data.assumingMemoryBound(to: if_data.self).pointee
                if d.ifi_ibytes > 0 || d.ifi_obytes > 0 {
                    rx += UInt64(d.ifi_ibytes); tx += UInt64(d.ifi_obytes)
                    names.append(name)
                }
            }
            p = ifa.ifa_next
        }
        return (rx, tx, names.joined(separator: ", "))
    }

    /// VPN : une interface tunnel (utun, ipsec, ppp…) active avec une adresse IPv4.
    static func vpnUp() -> Bool {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return false }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let ifa = cur.pointee
            let name = String(cString: ifa.ifa_name)
            if ["utun", "ipsec", "ppp", "tun", "tap", "wg"].contains(where: { name.hasPrefix($0) }),
               (ifa.ifa_flags & UInt32(IFF_UP)) != 0, ifa.ifa_addr?.pointee.sa_family == UInt8(AF_INET) {
                return true
            }
            p = ifa.ifa_next
        }
        return false
    }

    static func format(_ bps: Double) -> String {
        let units = [L("o/s"), L("Ko/s"), L("Mo/s"), L("Go/s")]
        var v = bps, i = 0
        while v >= 1000 && i < units.count - 1 { v /= 1000; i += 1 }
        return i == 0 ? "\(Int(v)) \(units[i])" : String(format: v < 10 ? "%.1f %@" : "%.0f %@", v, units[i])
    }
}

// MARK: - Concentration

/// Mode Concentration actif (lu sur l'icône Concentration de la barre des menus, présente quand un mode est actif).
@MainActor
final class FocusMonitor: ObservableObject {
    static let shared = FocusMonitor()
    /// Nom du mode actif, ou nil.
    @Published private(set) var activeName: String?

    private var timer: Timer?
    private let queue = DispatchQueue(label: "dynamicisland.focus", qos: .utility)
    private var busy = false

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        check()
    }

    func check() {
        guard !busy, AXIsProcessTrusted() else { return }
        busy = true
        queue.async {
            let name = Self.readFocus()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.busy = false
                    if name != self.activeName { self.activeName = name }
                }
            }
        }
    }

    private nonisolated static func focusExtra() -> AXUIElement? {
        for bid in ["com.apple.MenuBarAgent", "com.apple.controlcenter"] {
            guard let ra = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first else { continue }
            let el = AXUIElementCreateApplication(ra.processIdentifier)
            AXUIElementSetMessagingTimeout(el, 0.3)
            guard let bar = ControlCenterBridge.attr(el, "AXExtrasMenuBar") else { continue }
            for k in (ControlCenterBridge.attr(bar as! AXUIElement, "AXChildren") as? [AXUIElement]) ?? [] {
                let ident = (ControlCenterBridge.attr(k, "AXIdentifier") as? String ?? "").lowercased()
                if ident.contains("focus") || ident.contains("donotdisturb") { return k }
            }
        }
        return nil
    }

    private nonisolated static func readFocus() -> String? {
        guard let e = focusExtra() else { return nil }
        let value = ControlCenterBridge.attr(e, "AXValue") as? String
        let desc = ControlCenterBridge.attr(e, "AXDescription") as? String
        let name = [value, desc].compactMap { $0 }.first { !$0.isEmpty && $0.lowercased() != "concentration" && $0.lowercased() != "focus" }
        return name ?? desc ?? L("Concentration")
    }

    /// Ouvre le menu Concentration du système (ou les réglages s'il n'est pas dans la barre des menus).
    func openMenu() {
        queue.async {
            if let e = Self.focusExtra() {
                AXUIElementPerformAction(e, kAXPressAction as CFString)
            } else {
                DispatchQueue.main.async {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Focus-Settings.extension") { NSWorkspace.shared.open(url) }
                }
            }
        }
    }
}

// MARK: - Enregistrement d'écran

/// Enregistrement d'écran en cours (Capture d'écran / Cmd+Maj+5, ou indicateur système d'enregistrement).
@MainActor
final class RecordingMonitor: ObservableObject {
    static let shared = RecordingMonitor()
    @Published private(set) var startedAt: Date?
    var isRecording: Bool { startedAt != nil }

    private var timer: Timer?
    private let queue = DispatchQueue(label: "dynamicisland.recording", qos: .utility)
    private var busy = false

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t
        check()
    }

    func stop() { timer?.invalidate(); timer = nil; startedAt = nil }

    private var checks = 0

    private func check() {
        guard !busy else { return }
        checks += 1
        // L'enregistreur de macOS n'existe que pendant une capture ; l'indicateur système n'est relu que toutes les 15 s.
        let captureUI = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.screencaptureui").isEmpty
        let checkIndicator = checks % 5 == 0 || startedAt != nil
        guard captureUI || checkIndicator else { if startedAt != nil { startedAt = nil }; return }
        busy = true
        queue.async {
            let active = Self.detect(windows: captureUI, indicator: checkIndicator)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.busy = false
                    if active && self.startedAt == nil { self.startedAt = Date() }
                    if !active && self.startedAt != nil { self.startedAt = nil }
                }
            }
        }
    }

    private nonisolated static func detect(windows: Bool, indicator: Bool) -> Bool {
        // 1. Bouton « Arrêter l'enregistrement » de l'outil Capture d'écran (dans la barre des menus).
        if windows, let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] {
            for w in list where (w[kCGWindowOwnerName as String] as? String) == "screencaptureui" {
                if let layer = w[kCGWindowLayer as String] as? Int, layer >= 24, layer <= 26 { return true }
            }
        }
        // 2. Indicateur système d'enregistrement de l'écran (barre des menus).
        guard indicator, AXIsProcessTrusted() else { return false }
        for bid in ["com.apple.controlcenter", "com.apple.MenuBarAgent", "com.apple.screencaptureui"] {
            guard let ra = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first else { continue }
            let el = AXUIElementCreateApplication(ra.processIdentifier)
            AXUIElementSetMessagingTimeout(el, 0.25)
            guard let bar = ControlCenterBridge.attr(el, "AXExtrasMenuBar") else { continue }
            for k in (ControlCenterBridge.attr(bar as! AXUIElement, "AXChildren") as? [AXUIElement]) ?? [] {
                let text = [ControlCenterBridge.attr(k, "AXIdentifier"), ControlCenterBridge.attr(k, "AXDescription")]
                    .compactMap { $0 as? String }.joined(separator: " ").lowercased()
                if text.contains("enregistrement de l") || text.contains("screen recording") || text.contains("screencapture")
                    || text.contains("arrêter l’enregistrement") || text.contains("arrêter l'enregistrement") || text.contains("stop recording") {
                    return true
                }
            }
        }
        return false
    }
}

// MARK: - Verrouillage majuscule

@MainActor
final class CapsLockMonitor: ObservableObject {
    static let shared = CapsLockMonitor()
    @Published private(set) var isOn = NSEvent.modifierFlags.contains(.capsLock)
    var onChange: (Bool) -> Void = { _ in }
    private var monitors: [Any] = []

    func start() {
        guard monitors.isEmpty else { return }
        isOn = NSEvent.modifierFlags.contains(.capsLock)
        let handler: (NSEvent) -> Void = { [weak self] e in
            MainActor.assumeIsolated {
                guard let self else { return }
                let on = e.modifierFlags.contains(.capsLock)
                if on != self.isOn { self.isOn = on; self.onChange(on) }
            }
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handler) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { e in handler(e); return e }) { monitors.append(l) }
    }
}

// MARK: - Captures d'écran

/// Nouvelles captures d'écran (Spotlight les marque comme telles, quel que soit le dossier d'enregistrement).
@MainActor
final class ScreenshotMonitor {
    static let shared = ScreenshotMonitor()
    var onScreenshot: (URL) -> Void = { _ in }

    private var query: NSMetadataQuery?
    private var seen = Set<String>()
    private var startedAt = Date()

    /// Dossier où macOS enregistre les captures (Bureau par défaut).
    static var captureFolder: URL {
        if let loc = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !loc.isEmpty {
            return URL(fileURLWithPath: (loc as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
    }

    func start() {
        guard query == nil else { return }
        startedAt = Date()
        // macOS ne montre à l'app que les fichiers des dossiers auxquels elle a accès : ce premier accès
        // déclenche (une seule fois) la demande d'autorisation du dossier des captures.
        let folder = Self.captureFolder
        DispatchQueue.global(qos: .utility).async { _ = try? FileManager.default.contentsOfDirectory(atPath: folder.path) }
        let q = NSMetadataQuery()
        q.predicate = NSPredicate(format: "kMDItemIsScreenCapture == 1")
        q.searchScopes = [NSMetadataQueryUserHomeScope]
        q.notificationBatchingInterval = 0.3
        NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidUpdate, object: q, queue: .main) { [weak self] note in
            let added = (note.userInfo?[NSMetadataQueryUpdateAddedItemsKey] as? [NSMetadataItem]) ?? []
            // Date fournie par Spotlight (lire le fichier demanderait l'accès au dossier).
            let items = added.compactMap { item -> (String, Date)? in
                guard let p = item.value(forAttribute: NSMetadataItemPathKey) as? String else { return nil }
                let d = (item.value(forAttribute: NSMetadataItemFSCreationDateKey) as? Date) ?? Date()
                return (p, d)
            }
            MainActor.assumeIsolated { self?.handle(items) }
        }
        NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { _ in
            Self.log("gathered \(q.resultCount)")
        }
        Self.log("start \(q.start())")
        query = q
    }

    func stop() { query?.stop(); query = nil }

    static func log(_ line: String) {
        DebugLog.debug("Captures", line)
    }

    private func handle(_ items: [(String, Date)]) {
        for (p, created) in items where !seen.contains(p) {
            seen.insert(p)
            let url = URL(fileURLWithPath: p)
            // Seulement les captures toutes récentes (pas l'historique indexé au démarrage).
            guard created > startedAt.addingTimeInterval(-2), Date().timeIntervalSince(created) < 30 else { continue }
            onScreenshot(url)
        }
    }
}
