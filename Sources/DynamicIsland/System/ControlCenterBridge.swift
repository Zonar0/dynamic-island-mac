import AppKit
import ApplicationServices

/// Pilote les modes d'écoute des AirPods via le menu « Son » du Centre de contrôle (Accessibilité),
/// la méthode IOBluetooth n'ayant aucun effet sur les versions récentes de macOS.
enum ControlCenterBridge {
    static func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
        var v: AnyObject?
        AXUIElementCopyAttributeValue(e, a as CFString, &v)
        return v
    }

    static func describe(_ e: AXUIElement) -> String {
        var parts: [String] = []
        for a in ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXIdentifier", "AXValue", "AXHelp"] {
            if let v = attr(e, a) { parts.append("\(a)=\(String(describing: v).prefix(70))") }
        }
        return parts.joined(separator: " ")
    }

    static var app: AXUIElement? {
        guard let cc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first else { return nil }
        return AXUIElementCreateApplication(cc.processIdentifier)
    }

    /// Icône « Son » de la barre des menus (hébergée par MenuBarAgent sur macOS 27, Centre de contrôle avant).
    static func soundExtra() -> AXUIElement? {
        for bid in ["com.apple.MenuBarAgent", "com.apple.controlcenter"] {
            guard let ra = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first else { continue }
            let el = AXUIElementCreateApplication(ra.processIdentifier)
            guard let bar = attr(el, "AXExtrasMenuBar") else { continue }
            var stack = (attr(bar as! AXUIElement, "AXChildren") as? [AXUIElement]) ?? []
            while let e = stack.popLast() {
                if (attr(e, "AXIdentifier") as? String) == "com.apple.menuextra.sound" { return e }
                stack += (attr(e, "AXChildren") as? [AXUIElement]) ?? []
            }
        }
        return nil
    }

    /// Icônes de la barre des menus gérées par le Centre de contrôle.
    static func menuExtras() -> [AXUIElement] {
        guard let app else { return [] }
        var out: [AXUIElement] = []
        if let bar = attr(app, "AXExtrasMenuBar") {
            out += (attr(bar as! AXUIElement, "AXChildren") as? [AXUIElement]) ?? []
        }
        if out.isEmpty {
            // Selon les versions : barre des menus enfant directe de l'app.
            for c in (attr(app, "AXChildren") as? [AXUIElement]) ?? [] {
                let role = attr(c, "AXRole") as? String
                if role == "AXMenuBar" { out += (attr(c, "AXChildren") as? [AXUIElement]) ?? [] }
            }
        }
        return out
    }

    static func dump(_ e: AXUIElement, depth: Int, maxDepth: Int, into out: inout [String]) {
        guard depth <= maxDepth, out.count < 400 else { return }
        out.append(String(repeating: "  ", count: depth) + describe(e))
        for c in (attr(e, "AXChildren") as? [AXUIElement]) ?? [] { dump(c, depth: depth + 1, maxDepth: maxDepth, into: &out) }
    }

    static func diagnostics(press: Bool) -> String {
        var lines = ["trusted=\(AXIsProcessTrusted())", "APP TREE:"]
        if let app {
            var names: CFArray?
            AXUIElementCopyAttributeNames(app, &names)
            lines.append("attrs: \((names as? [String]) ?? [])")
            var out: [String] = []
            dump(app, depth: 0, maxDepth: 3, into: &out)
            lines += out
        }
        lines.append("ALL APPS EXTRAS:")
        for ra in NSWorkspace.shared.runningApplications {
            let el = AXUIElementCreateApplication(ra.processIdentifier)
            guard let bar = attr(el, "AXExtrasMenuBar") else { continue }
            let kids = (attr(bar as! AXUIElement, "AXChildren") as? [AXUIElement]) ?? []
            guard !kids.isEmpty else { continue }
            lines.append("[\(ra.bundleIdentifier ?? ra.localizedName ?? "?")] \(kids.count) items")
            for k in kids {
                var out: [String] = []
                dump(k, depth: 2, maxDepth: 6, into: &out)
                lines += out
            }
        }
        lines.append("EXTRAS:")
        let extras = menuExtras()
        for e in extras { lines.append("  " + describe(e)) }
        guard press else { return lines.joined(separator: "\n") }
        guard let sound = soundExtra() else { lines.append("no sound extra"); return lines.joined(separator: "\n") }
        AXUIElementPerformAction(sound, kAXPressAction as CFString)
        usleep(1_000_000)
        for bid in ["com.apple.controlcenter", "com.apple.MenuBarAgent"] {
            guard let ra = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first else { continue }
            let el = AXUIElementCreateApplication(ra.processIdentifier)
            let wins = (attr(el, "AXWindows") as? [AXUIElement]) ?? []
            lines.append("WINDOWS of \(bid): \(wins.count)")
            for w in wins {
                var out: [String] = []
                dump(w, depth: 1, maxDepth: 14, into: &out)
                lines += out
            }
        }
        AXUIElementPerformAction(sound, kAXPressAction as CFString)
        return lines.joined(separator: "\n")
    }

    // MARK: - Modes d'écoute (menu Son)

    private static let labels: [(ListeningMode, [String])] = [
        (.off, ["non", "off", "désactivé"]),
        (.transparency, ["transparence", "transparency"]),
        (.adaptive, ["adaptatif", "adaptive"]),
        (.noiseCancellation, ["réduction du bruit", "noise cancellation", "réduction de bruit"]),
    ]

    private static func mode(forLabel raw: String) -> ListeningMode? {
        let l = raw.lowercased().trimmingCharacters(in: .whitespaces)
        return labels.first { $0.1.contains(l) }?.0
    }

    private static func ccWindowItems() -> [AXUIElement] {
        guard let ra = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first else { return [] }
        let app = AXUIElementCreateApplication(ra.processIdentifier)
        var items: [AXUIElement] = []
        for w in (attr(app, "AXWindows") as? [AXUIElement]) ?? [] {
            var stack: [AXUIElement] = [w]
            // Parcours en profondeur dans l'ordre d'affichage.
            while !stack.isEmpty {
                let e = stack.removeFirst()
                items.append(e)
                stack.insert(contentsOf: (attr(e, "AXChildren") as? [AXUIElement]) ?? [], at: 0)
            }
        }
        return items
    }

    /// Lit plusieurs attributs en un seul aller-retour (le menu étant en pleine animation, chaque appel coûte cher).
    private static func attrs(_ e: AXUIElement) -> (role: String, desc: String, ident: String, value: AnyObject?, children: [AXUIElement]) {
        let names = ["AXRole", "AXDescription", "AXIdentifier", "AXValue", "AXChildren"] as CFArray
        var out: CFArray?
        AXUIElementCopyMultipleAttributeValues(e, names, AXCopyMultipleAttributeOptions(rawValue: 0), &out)
        let v = (out as? [AnyObject]) ?? []
        func get(_ k: Int) -> AnyObject? {
            guard k < v.count else { return nil }
            // Les attributs absents sont renvoyés sous forme d'AXValue d'erreur.
            if CFGetTypeID(v[k]) == AXValueGetTypeID(), AXValueGetType(v[k] as! AXValue) == .axError { return nil }
            return v[k]
        }
        return (get(0) as? String ?? "", get(1) as? String ?? "", get(2) as? String ?? "", get(3),
                (get(4) as? [AXUIElement]) ?? [])
    }

    /// Cases « Mode d'écoute » de l'appareil (dans l'ordre), ou vide si la section n'est pas affichée.
    /// Parcours en profondeur dans l'ordre d'affichage, arrêté dès la fin de la section.
    private static func listeningSection(device: String?) -> [(ListeningMode, AXUIElement, Bool)] {
        var stack = Array(ccWindows().reversed())
        var inSection = false
        var out: [(ListeningMode, AXUIElement, Bool)] = []
        while let e = stack.popLast() {
            let a = attrs(e)
            if a.role == "AXHeading" {
                if inSection { break }
                let d = a.desc.lowercased()
                let forDevice = device.map { a.ident.isEmpty || a.ident.contains($0) } ?? true
                if forDevice, (d.contains("mode d") && d.contains("écoute")) || d.contains("listening mode") || d.contains("noise control") {
                    inSection = true
                }
                continue
            }
            if inSection, a.role == "AXCheckBox", let m = mode(forLabel: a.desc) {
                out.append((m, e, (a.value as? NSNumber)?.boolValue ?? false))
                if out.count == labels.count { break }
                continue
            }
            stack.append(contentsOf: a.children.reversed())
        }
        return out
    }

    /// Déplie la section de l'appareil si elle est repliée.
    private static func expandDevice(_ device: String) -> Bool {
        for e in ccWindowItems() where (attr(e, "AXRole") as? String) == "AXDisclosureTriangle" {
            let ident = attr(e, "AXIdentifier") as? String ?? ""
            guard ident.contains(device) else { continue }
            if ((attr(e, "AXValue") as? NSNumber)?.intValue ?? 0) == 0 {
                AXUIElementPerformAction(e, kAXPressAction as CFString)
                return true
            }
        }
        return false
    }

    struct ListeningResult {
        let current: ListeningMode?
        let available: [ListeningMode]
    }

    /// Fenêtre(s) du menu Son ouvertes par le Centre de contrôle.
    private static func ccWindows() -> [AXUIElement] {
        guard let ra = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first else { return [] }
        return (attr(AXUIElementCreateApplication(ra.processIdentifier), "AXWindows") as? [AXUIElement]) ?? []
    }

    /// Referme le menu immédiatement (re-clic sur l'icône Son), puis attend brièvement sa disparition.
    private static func closeMenu(_ sound: AXUIElement) {
        guard !ccWindows().isEmpty else { return }
        AXUIElementPerformAction(sound, kAXPressAction as CFString)
    }

    nonisolated(unsafe) static var timing: [String] = []

    /// Ouvre brièvement le menu Son, lit (et règle si `target` est donné) le mode d'écoute, puis le referme.
    /// Bloquant (≈ 0,2–0,4 s) : à appeler hors du fil principal.
    static func listeningMode(device: String?, set target: ListeningMode?) -> ListeningResult? {
        // Aucun appel d'Accessibilité ne doit bloquer plus de 0,25 s (sinon le menu reste visible des secondes).
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
        guard AXIsProcessTrusted(), let sound = soundExtra() else { return nil }
        let t0 = Date()
        if timing.count > 40 { timing.removeAll() }
        func mark(_ s: String) { timing.append(String(format: "%@ %.0f ms", s, Date().timeIntervalSince(t0) * 1000)) }
        AXUIElementPerformAction(sound, kAXPressAction as CFString)
        mark("open")
        defer { closeMenu(sound); mark("closed") }
        var section: [(ListeningMode, AXUIElement, Bool)] = []
        var expanded = false
        for _ in 0..<80 {
            section = listeningSection(device: device)
            if !section.isEmpty { break }
            if !expanded, let device, !ccWindows().isEmpty { expanded = expandDevice(device) }
            usleep(15_000)
        }
        mark("section \(section.count)")
        guard !section.isEmpty else { return nil }
        if let target, let item = section.first(where: { $0.0 == target }), !item.2 {
            AXUIElementPerformAction(item.1, kAXPressAction as CFString)
            mark("pressed")
            // L'appui suffit : on referme tout de suite (le défer) sans attendre que le menu se mette à jour.
            return ListeningResult(current: target, available: section.map(\.0))
        }
        return ListeningResult(current: section.first(where: { $0.2 })?.0, available: section.map(\.0))
    }

    /// Icône d'un menu de la barre des menus, d'après son identifiant.
    static func menuExtra(_ identifier: String) -> AXUIElement? {
        for bid in ["com.apple.MenuBarAgent", "com.apple.controlcenter"] {
            guard let ra = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first else { continue }
            let el = AXUIElementCreateApplication(ra.processIdentifier)
            guard let bar = attr(el, "AXExtrasMenuBar") else { continue }
            var stack = (attr(bar as! AXUIElement, "AXChildren") as? [AXUIElement]) ?? []
            while let e = stack.popLast() {
                if (attr(e, "AXIdentifier") as? String) == identifier { return e }
                stack += (attr(e, "AXChildren") as? [AXUIElement]) ?? []
            }
        }
        return nil
    }

    /// Bascule « Économie d'énergie » dans le menu Batterie (aucun mot de passe : c'est l'interrupteur du système).
    /// Renvoie l'état final, ou nil si le menu est inaccessible. Bloquant (≈ 0,2–0,6 s) : hors fil principal.
    static func setLowPowerMode(_ on: Bool) -> Bool? {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
        guard AXIsProcessTrusted(), let battery = menuExtra("com.apple.menuextra.battery") else { return nil }
        AXUIElementPerformAction(battery, kAXPressAction as CFString)
        defer { if !ccWindows().isEmpty { AXUIElementPerformAction(battery, kAXPressAction as CFString) } }
        var toggle: AXUIElement?
        for _ in 0..<60 {
            for w in ccWindows() {
                var stack: [AXUIElement] = [w]
                while let e = stack.popLast() {
                    if (attr(e, "AXIdentifier") as? String) == "energy-mode-low" { toggle = e; break }
                    stack += (attr(e, "AXChildren") as? [AXUIElement]) ?? []
                }
                if toggle != nil { break }
            }
            if toggle != nil { break }
            usleep(15_000)
        }
        guard let toggle else { return nil }
        let current = ((attr(toggle, "AXValue") as? NSNumber)?.intValue ?? 0) != 0
        if current != on { AXUIElementPerformAction(toggle, kAXPressAction as CFString) }
        return on
    }

    static func batteryMenuDump() -> String {
        guard let b = menuExtra("com.apple.menuextra.battery") else { return "no battery extra" }
        AXUIElementPerformAction(b, kAXPressAction as CFString)
        usleep(900_000)
        var lines: [String] = []
        for w in ccWindows() {
            var out: [String] = []
            dump(w, depth: 0, maxDepth: 14, into: &out)
            lines += out
        }
        AXUIElementPerformAction(b, kAXPressAction as CFString)
        return lines.joined(separator: "\n")
    }
}
