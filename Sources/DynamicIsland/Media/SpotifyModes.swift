import AppKit
import ApplicationServices

enum ShuffleMode: Equatable {
    case off, on, smart
    var label: String {
        switch self {
        case .off: return L("Lecture aléatoire désactivée")
        case .on: return L("Lecture aléatoire")
        case .smart: return L("Lecture aléatoire intelligente")
        }
    }
}

enum RepeatMode: Equatable {
    case off, context, track
    var label: String {
        switch self {
        case .off: return L("Répétition désactivée")
        case .context: return L("Répéter la playlist / l'album")
        case .track: return L("Répéter le titre")
        }
    }
}

/// Lecture aléatoire (y compris « intelligente ») et répétition (y compris « un titre ») de Spotify.
///
/// Ni l'AppleScript ni l'API Web de Spotify n'exposent la lecture aléatoire intelligente ou la répétition
/// d'un seul titre. On lit donc les boutons de la barre de lecture de Spotify via l'Accessibilité :
/// leur libellé décrit l'action suivante (« Activer la lecture aléatoire intelligente » = aléatoire actif…),
/// et on les presse jusqu'à atteindre le mode voulu. Repli : AppleScript (`shuffling` / `repeating`).
/// À utiliser depuis une seule file série.
final class SpotifyModes: @unchecked Sendable {
    private var shuffleButton: AXUIElement?
    private var repeatButton: AXUIElement?
    private var enabledAX = false
    /// L'interface web de Spotify n'est pas exposée à l'Accessibilité (vérifié) : on passe par l'extension
    /// Spicetify (SpicetifyLink) et, à défaut, par l'AppleScript.
    private let useAX = false

    struct State: Equatable {
        var shuffle: ShuffleMode
        var repeatMode: RepeatMode
        /// Vrai si les modes viennent des boutons (smart shuffle / répéter un titre disponibles).
        var precise: Bool
    }

    // MARK: - Lecture de l'état

    func read() -> State? {
        if useAX, let s = readViaAX() { return s }
        return readViaAppleScript()
    }

    private func readViaAX() -> State? {
        guard AXIsProcessTrusted(), locateButtons(),
              let sl = label(of: shuffleButton), let rl = label(of: repeatButton),
              let shuffle = Self.shuffleState(from: sl), let rep = Self.repeatState(from: rl) else { return nil }
        return State(shuffle: shuffle, repeatMode: rep, precise: true)
    }

    private func readViaAppleScript() -> State? {
        var err: NSDictionary?
        let script = NSAppleScript(source: """
        if application id "com.spotify.client" is running then
            tell application id "com.spotify.client" to return {shuffling, repeating}
        end if
        return {}
        """)
        guard let d = script?.executeAndReturnError(&err), err == nil, d.numberOfItems >= 2 else { return nil }
        let shuffling = d.atIndex(1)?.booleanValue ?? false
        let repeating = d.atIndex(2)?.booleanValue ?? false
        return State(shuffle: shuffling ? .on : .off, repeatMode: repeating ? .context : .off, precise: false)
    }

    /// Diagnostic (`--ax-dump <fichier>`) : ce que l'app voit des boutons de Spotify.
    func debugReport() -> String {
        var out = "trusted: \(AXIsProcessTrusted())\n"
        shuffleButton = nil; repeatButton = nil
        let t0 = Date()
        let ok = locateButtons()
        out += "found both: \(ok) in \(String(format: "%.2f", Date().timeIntervalSince(t0)))s, visited: \(lastVisited)\n"
        out += "shuffle label: \(label(of: shuffleButton) ?? "nil")\n"
        out += "repeat label: \(label(of: repeatButton) ?? "nil")\n"
        out += "candidates: \(lastCandidates.joined(separator: " | "))\n"
        out += "read(): \(String(describing: read()))\n"
        out += "other buttons (\(otherLabels.count)): \(otherLabels.prefix(80).joined(separator: " | "))\n"
        out += Self.rawDump()
        return out
    }
    /// Histogramme des rôles + attributs des premiers boutons (diagnostic).
    static func rawDump() -> String {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: SpotifyBridge.bundleID).first else { return "no spotify\n" }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let enh = AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        usleep(2_500_000)
        var menuInfo = "enhanced set: \(enh.rawValue)\nMENU Lecture:\n"
        // Menu « Lecture » : titres + coche.
        var bar: AnyObject?
        AXUIElementCopyAttributeValue(root, kAXMenuBarAttribute as CFString, &bar)
        if let bar {
            var items: AnyObject?
            AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &items)
            for item in (items as? [AXUIElement]) ?? [] {
                var t: AnyObject?
                AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &t)
                guard let title = t as? String, title == "Lecture" || title == "Playback" else { continue }
                var menus: AnyObject?
                AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &menus)
                for m in (menus as? [AXUIElement]) ?? [] {
                    var mi: AnyObject?
                    AXUIElementCopyAttributeValue(m, kAXChildrenAttribute as CFString, &mi)
                    for x in (mi as? [AXUIElement]) ?? [] {
                        var xt: AnyObject?; var mark: AnyObject?; var en: AnyObject?
                        AXUIElementCopyAttributeValue(x, kAXTitleAttribute as CFString, &xt)
                        AXUIElementCopyAttributeValue(x, "AXMenuItemMarkChar" as CFString, &mark)
                        AXUIElementCopyAttributeValue(x, kAXEnabledAttribute as CFString, &en)
                        menuInfo += "  [\(xt as? String ?? "")] mark=\(mark as? String ?? "-") enabled=\(String(describing: en))\n"
                    }
                }
            }
        }
        var roles: [String: Int] = [:]
        var buttons: [String] = []
        var visited = 0
        var topLevel: [String] = []
        func attrs(_ e: AXUIElement) -> String {
            var names: CFArray?
            AXUIElementCopyAttributeNames(e, &names)
            var parts: [String] = []
            for n in (names as? [String]) ?? [] where ["AXRole","AXSubrole","AXTitle","AXDescription","AXHelp","AXValue","AXRoleDescription","AXDOMIdentifier","AXDOMClassList","AXIdentifier"].contains(n) {
                var v: AnyObject?
                AXUIElementCopyAttributeValue(e, n as CFString, &v)
                if let v { parts.append("\(n)=\(String(describing: v).prefix(80))") }
            }
            return parts.joined(separator: " ")
        }
        func walk(_ e: AXUIElement, depth: Int) {
            guard depth < 80, visited < 40000 else { return }
            visited += 1
            var r: AnyObject?
            AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &r)
            let role = r as? String ?? "?"
            roles[role, default: 0] += 1
            if depth <= 3 { topLevel.append(String(repeating: "  ", count: depth) + attrs(e)) }
            if role == "AXButton" && buttons.count < 25 { buttons.append(attrs(e)) }
            var kids: AnyObject?
            guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &kids) == .success,
                  let children = kids as? [AXUIElement] else { return }
            for c in children { walk(c, depth: depth + 1) }
        }
        walk(root, depth: 0)
        var out = menuInfo + "RAW visited=\(visited)\nroles: \(roles.sorted { $0.value > $1.value }.prefix(25).map { "\($0.key)=\($0.value)" }.joined(separator: ", "))\n"
        out += "TOP:\n" + topLevel.prefix(40).joined(separator: "\n") + "\nBUTTONS:\n" + buttons.joined(separator: "\n") + "\n"
        return out
    }

    private var lastVisited = 0
    private var lastCandidates: [String] = []
    private var otherLabels: [String] = []

    // MARK: - Commandes

    /// Applique un mode d'aléatoire ; renvoie l'état obtenu.
    func setShuffle(_ target: ShuffleMode) -> State? {
        if useAX, AXIsProcessTrusted(), locateButtons() {
            for _ in 0..<3 {
                guard let current = label(of: shuffleButton).flatMap(Self.shuffleState(from:)) else { break }
                if current == target { break }
                press(shuffleButton)
                usleep(350_000)
            }
            if let s = readViaAX() { return s }
        }
        // Repli sans Accessibilité : aléatoire simple uniquement.
        runAppleScript("set shuffling to \(target == .off ? "false" : "true")")
        return readViaAppleScript()
    }

    func setRepeat(_ target: RepeatMode) -> State? {
        if useAX, AXIsProcessTrusted(), locateButtons() {
            for _ in 0..<3 {
                guard let current = label(of: repeatButton).flatMap(Self.repeatState(from:)) else { break }
                if current == target { break }
                press(repeatButton)
                usleep(350_000)
            }
            if let s = readViaAX() { return s }
        }
        runAppleScript("set repeating to \(target == .off ? "false" : "true")")
        return readViaAppleScript()
    }

    private func runAppleScript(_ command: String) {
        var err: NSDictionary?
        NSAppleScript(source: """
        if application id "com.spotify.client" is running then
            tell application id "com.spotify.client" to \(command)
        end if
        """)?.executeAndReturnError(&err)
    }

    // MARK: - Interprétation des libellés (FR + EN)

    static func shuffleState(from raw: String) -> ShuffleMode? {
        let l = raw.lowercased()
        guard l.contains("aléatoire") || l.contains("shuffle") else { return nil }
        let smart = l.contains("intelligente") || l.contains("smart")
        if l.contains("désactiver") || l.contains("disable") { return smart ? .smart : .on }
        if l.contains("activer") || l.contains("enable") { return smart ? .on : .off }
        return nil
    }

    static func repeatState(from raw: String) -> RepeatMode? {
        let l = raw.lowercased()
        guard l.contains("répét") || l.contains("repeat") else { return nil }
        if l.contains("désactiver") || l.contains("disable") { return .track }
        if l.contains("autoriser") || l.contains("repeat one") { return .context }
        if l.contains("activer") || l.contains("enable") { return .off }
        return nil
    }

    // MARK: - Accessibilité

    private static func y(of e: AXUIElement) -> CGFloat {
        var v: AnyObject?
        guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &v) == .success, let value = v else { return 0 }
        var p = CGPoint.zero
        AXValueGetValue(value as! AXValue, .cgPoint, &p)
        return p.y
    }

    private func label(of element: AXUIElement?) -> String? {
        guard let element else { return nil }
        for attr in ["AXDescription", "AXTitle", "AXHelp"] {
            var v: AnyObject?
            if AXUIElementCopyAttributeValue(element, attr as CFString, &v) == .success, let s = v as? String, !s.isEmpty {
                return s
            }
        }
        return nil
    }

    private func press(_ element: AXUIElement?) {
        guard let element else { return }
        AXUIElementPerformAction(element, kAXPressAction as CFString)
    }

    /// Trouve (et garde en cache) les deux boutons dans l'arbre d'accessibilité de Spotify.
    private func locateButtons() -> Bool {
        if let s = shuffleButton, let r = repeatButton,
           label(of: s).flatMap(Self.shuffleState(from:)) != nil, label(of: r).flatMap(Self.repeatState(from:)) != nil {
            return true
        }
        shuffleButton = nil
        repeatButton = nil
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: SpotifyBridge.bundleID).first else { return false }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        if !enabledAX {
            // Spotify (Chromium) n'expose son interface web qu'à la demande.
            AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            enabledAX = true
            usleep(400_000)
        }
        var visited = 0
        var shuffles: [AXUIElement] = []
        var repeats: [AXUIElement] = []
        func walk(_ e: AXUIElement, depth: Int) {
            guard depth < 60, visited < 9000 else { return }
            visited += 1
            var roleV: AnyObject?
            AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &roleV)
            let role = roleV as? String ?? ""
            if role == "AXButton" || role == "AXCheckBox" || role == "AXSwitch" || role == "AXToggle" {
                if let l = label(of: e) {
                    let ll = l.lowercased()
                    if ll.contains("alé") || ll.contains("shuffle") || ll.contains("répé") || ll.contains("repeat") || ll.contains("boucle") {
                        lastCandidates.append("\(role):\(l)")
                    } else if lastCandidates.count < 400 && ll.count < 60 {
                        otherLabels.append(l)
                    }
                    if Self.shuffleState(from: l) != nil, !l.lowercased().contains("en savoir") { shuffles.append(e) }
                    else if Self.repeatState(from: l) != nil { repeats.append(e) }
                }
            }
            var kids: AnyObject?
            guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &kids) == .success,
                  let children = kids as? [AXUIElement] else { return }
            for c in children { walk(c, depth: depth + 1) }
        }
        lastCandidates = []
        otherLabels = []
        walk(root, depth: 0)
        lastVisited = visited
        // La barre de lecture est en bas de la fenêtre : on prend le bouton le plus bas
        // (un bouton « aléatoire » existe aussi en tête des playlists).
        shuffleButton = shuffles.max { Self.y(of: $0) < Self.y(of: $1) }
        repeatButton = repeats.max { Self.y(of: $0) < Self.y(of: $1) }
        return shuffleButton != nil && repeatButton != nil
    }
}
