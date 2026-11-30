import AppKit
import ApplicationServices

/// Active « Autoriser JavaScript à partir des Apple Events » dans Safari (via ses menus, par l'Accessibilité),
/// nécessaire pour lire la progression des vidéos YouTube.
enum SafariSetup {
    private static func attr(_ e: AXUIElement, _ a: String) -> AnyObject? { ControlCenterBridge.attr(e, a) }
    private static func children(_ e: AXUIElement) -> [AXUIElement] { (attr(e, "AXChildren") as? [AXUIElement]) ?? [] }
    private static func title(_ e: AXUIElement) -> String { (attr(e, "AXTitle") as? String) ?? "" }

    private static func find(_ root: AXUIElement, depth: Int = 0, _ match: (AXUIElement) -> Bool) -> AXUIElement? {
        if match(root) { return root }
        guard depth < 12 else { return nil }
        for c in children(root) { if let f = find(c, depth: depth + 1, match) { return f } }
        return nil
    }

    private static func menuItems(_ bar: AXUIElement, menu: String) -> [AXUIElement] {
        guard let top = children(bar).first(where: { title($0) == menu }) else { return [] }
        return children(top).flatMap { children($0) }
    }

    /// Bouton « Autoriser » d'une alerte de Safari — uniquement dans ses feuilles et dialogues,
    /// jamais dans le contenu d'une page web.
    private static func confirmButton(_ app: AXUIElement) -> AXUIElement? {
        for w in (attr(app, "AXWindows") as? [AXUIElement]) ?? [] {
            let sub = (attr(w, "AXSubrole") as? String) ?? ""
            var roots: [AXUIElement] = children(w).filter { (attr($0, "AXRole") as? String) == "AXSheet" }
            if sub == "AXDialog" || sub == "AXSystemDialog" { roots.append(w) }
            for r in roots {
                if let b = find(r, { e in
                    (attr(e, "AXRole") as? String) == "AXButton" && ["Autoriser", "Allow"].contains(title(e))
                }) { return b }
            }
        }
        return nil
    }

    private static func isAppleEventsJS(_ t: String) -> Bool {
        let l = t.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return l.contains("javascript") && l.contains("apple") && (l.contains("events") || l.contains("evenements"))
    }

    /// Ouvre Réglages › Développeur et coche « Autoriser JavaScript à partir des Apple Events ».
    private static func enableInDeveloperSettings(app: AXUIElement, bar: AXUIElement, ra: NSRunningApplication) -> String {
        var log: [String] = []
        ra.activate()
        usleep(300_000)
        guard let settings = menuItems(bar, menu: "Safari").first(where: { title($0).hasPrefix("Réglages") || title($0).hasPrefix("Settings") }) else {
            return "élément « Réglages… » introuvable"
        }
        let before = Set(((attr(app, "AXWindows") as? [AXUIElement]) ?? []).map { CFHash($0) })
        AXUIElementPerformAction(settings, kAXPressAction as CFString)
        var win: AXUIElement?
        for _ in 0..<30 {
            usleep(150_000)
            let wins = (attr(app, "AXWindows") as? [AXUIElement]) ?? []
            if let w = wins.first(where: { !before.contains(CFHash($0)) && find($0) { e in (attr(e, "AXRole") as? String) == "AXWebArea" } == nil }) {
                win = w; break
            }
        }
        guard let win else { return "fenêtre des réglages introuvable" }
        defer {
            usleep(400_000)
            if let close = attr(win, "AXCloseButton") { AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString) }
        }
        guard let tab = find(win, { e in
            (attr(e, "AXRole") as? String) == "AXButton" && (title(e).hasPrefix("Développe") || title(e) == "Developer")
        }) else { return "onglet Développeur introuvable" }
        AXUIElementPerformAction(tab, kAXPressAction as CFString)
        usleep(900_000)
        guard let box = find(win, { e in
            (attr(e, "AXRole") as? String) == "AXCheckBox" && isAppleEventsJS(title(e))
        }) else {
            var out: [String] = []
            ControlCenterBridge.dump(win, depth: 0, maxDepth: 8, into: &out)
            return "case « Apple Events » introuvable :\n" + out.prefix(50).joined(separator: "\n")
        }
        if ((attr(box, "AXValue") as? NSNumber)?.intValue ?? 0) != 0 { return "déjà activé ✓" }
        AXUIElementPerformAction(box, kAXPressAction as CFString)
        log.append("case cochée")
        usleep(1_000_000)
        // Confirmation éventuelle de Safari.
        if let allow = confirmButton(app) {
            AXUIElementPerformAction(allow, kAXPressAction as CFString)
            log.append("confirmation acceptée")
            usleep(800_000)
        }
        let on = ((attr(box, "AXValue") as? NSNumber)?.intValue ?? 0) != 0
        log.append(on ? "vérifié : activé ✓" : "pas encore activé (une demande de mot de passe est peut-être affichée)")
        return log.joined(separator: "\n")
    }

    /// Renvoie un compte rendu des étapes.
    static func enableJavaScriptFromAppleEvents() -> String {
        var log: [String] = []
        guard AXIsProcessTrusted() else { return "Accessibilité non autorisée" }
        guard let ra = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").first else { return "Safari n'est pas ouvert" }
        let app = AXUIElementCreateApplication(ra.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 2)
        guard let barObj = attr(app, "AXMenuBar") else { return "menu de Safari introuvable" }
        let bar = barObj as! AXUIElement
        let devNames = ["Développement", "Develop"]

        func devMenuTitle() -> String? {
            children(bar).map(title).first { devNames.contains($0) }
        }

        // 1. Menu Développement absent : on coche « Afficher les fonctionnalités pour les développeurs web ».
        if devMenuTitle() == nil {
            log.append("menu Développement absent : activation dans Réglages › Avancées")
            ra.activate()
            usleep(300_000)
            let safariMenu = menuItems(bar, menu: "Safari")
            guard let settings = safariMenu.first(where: { title($0).hasPrefix("Réglages") || title($0).hasPrefix("Settings") || title($0).hasPrefix("Préférences") }) else {
                return (log + ["élément « Réglages… » introuvable"]).joined(separator: "\n")
            }
            let before = Set(((attr(app, "AXWindows") as? [AXUIElement]) ?? []).map { CFHash($0) })
            AXUIElementPerformAction(settings, kAXPressAction as CFString)
            // La fenêtre des réglages est celle qui vient d'apparaître (jamais une fenêtre de navigation).
            var found: AXUIElement?
            for _ in 0..<30 {
                usleep(150_000)
                let wins = (attr(app, "AXWindows") as? [AXUIElement]) ?? []
                if let w = wins.first(where: { !before.contains(CFHash($0)) && find($0) { e in (attr(e, "AXRole") as? String) == "AXWebArea" } == nil }) {
                    found = w; break
                }
            }
            guard let win = found else { return (log + ["fenêtre des réglages introuvable"]).joined(separator: "\n") }
            log.append("réglages ouverts : \(title(win))")
            if let adv = find(win, { e in
                let t = title(e) + ((attr(e, "AXDescription") as? String) ?? "") + ((attr(e, "AXIdentifier") as? String) ?? "")
                let role = (attr(e, "AXRole") as? String) ?? ""
                return (role == "AXButton" || role == "AXRadioButton" || role == "AXToolbarButton") && (t.contains("Avancé") || t.contains("Advanced"))
            }) {
                AXUIElementPerformAction(adv, kAXPressAction as CFString)
                usleep(800_000)
            } else { log.append("onglet Avancées introuvable") }
            if let box = find(win, { e in
                (attr(e, "AXRole") as? String) == "AXCheckBox" &&
                (title(e).contains("développeurs web") || title(e).contains("web developers") || title(e).contains("Développement"))
            }) {
                if ((attr(box, "AXValue") as? NSNumber)?.intValue ?? 0) == 0 {
                    AXUIElementPerformAction(box, kAXPressAction as CFString)
                    log.append("fonctionnalités développeur activées")
                    usleep(600_000)
                }
            } else {
                var out: [String] = []
                ControlCenterBridge.dump(win, depth: 0, maxDepth: 8, into: &out)
                log.append("case « développeurs web » introuvable ; arbre :\n" + out.prefix(60).joined(separator: "\n"))
            }
            // Ferme la fenêtre des réglages.
            if let close = attr(win, "AXCloseButton") { AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString) }
            usleep(500_000)
        }

        guard let dev = devMenuTitle() else { return (log + ["menu Développement toujours absent"]).joined(separator: "\n") }
        // 2. « Autoriser JavaScript à partir des Apple Events ».
        let items = menuItems(bar, menu: dev)
        guard let item = items.first(where: { t in
            isAppleEventsJS(title(t))
        }) else {
            // Safari récent : l'option est dans Réglages › Développeur.
            log.append("option absente du menu : Réglages › Développeur")
            return (log + [enableInDeveloperSettings(app: app, bar: bar, ra: ra)]).joined(separator: "\n")
        }
        let checked = !((attr(item, "AXMenuItemMarkChar") as? String) ?? "").isEmpty
        if checked {
            log.append("déjà activé ✓")
            return log.joined(separator: "\n")
        }
        ra.activate()
        usleep(250_000)
        AXUIElementPerformAction(item, kAXPressAction as CFString)
        log.append("option cochée")
        usleep(1_000_000)
        // 3. Safari peut demander confirmation : bouton « Autoriser ».
        if let allow = confirmButton(app) {
            AXUIElementPerformAction(allow, kAXPressAction as CFString)
            log.append("confirmation acceptée")
            usleep(800_000)
        }
        let after = menuItems(bar, menu: dev).first { title($0).contains("Apple Events") }
        let ok = !((after.flatMap { attr($0, "AXMenuItemMarkChar") as? String }) ?? "").isEmpty
        log.append(ok ? "vérifié : activé ✓" : "pas encore confirmé (une demande de mot de passe est peut-être affichée)")
        return log.joined(separator: "\n")
    }
}
