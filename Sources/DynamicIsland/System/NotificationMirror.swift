import AppKit
import ApplicationServices

/// Relaie dans l'île les notifications des apps (Messages, Mail, WhatsApp…) : la bannière système est
/// lue par l'Accessibilité au moment où elle apparaît (aucun accès à la base des notifications).
@MainActor
final class NotificationMirror {
    static let shared = NotificationMirror()

    struct Banner: Equatable {
        var id: String = ""
        var bundleHint: String = ""
        var app: String
        var title: String
        var body: String
        /// Actions proposées par la bannière (« Accepter », « Refuser », « Répondre »…).
        var actions: [String] = []

        /// Appel entrant (FaceTime, iPhone via Continuité) : la bannière reste, l'île sert de télécommande.
        var isCall: Bool {
            let a = actions.map { $0.lowercased() }
            return a.contains { $0.contains("accepter") || $0 == "accept" || $0.contains("décrocher") || $0 == "answer" }
                && a.contains { $0.contains("refuser") || $0 == "decline" || $0.contains("raccrocher") }
        }
    }

    var onBanner: (Banner) -> Void = { _ in }
    /// La bannière `id` a disparu (appel décroché ailleurs, terminé…).
    var onBannerGone: (String) -> Void = { _ in }

    /// Bannières d'appel encore affichées (pour Accepter / Refuser depuis l'île).
    private var callElements: [String: AXUIElement] = [:]

    private var observer: AXObserver?
    private var observedPID: pid_t = 0
    private var seen = Set<String>()
    private var pending: DispatchWorkItem?
    private let queue = DispatchQueue(label: "dynamicisland.notifications", qos: .utility)
    nonisolated static let bundleID = "com.apple.notificationcenterui"

    func start() {
        guard observer == nil, AXIsProcessTrusted(),
              let ra = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first else {
            // Réessaie plus tard (Centre de notifications relancé, Accessibilité accordée…).
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in MainActor.assumeIsolated { self?.startIfEnabled() } }
            return
        }
        let pid = ra.processIdentifier
        var obs: AXObserver?
        let cb: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let me = Unmanaged<NotificationMirror>.fromOpaque(refcon).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated { me.scheduleScan() } }
        }
        guard AXObserverCreate(pid, cb, &obs) == .success, let obs else { return }
        let app = AXUIElementCreateApplication(pid)
        let ref = Unmanaged.passUnretained(self).toOpaque()
        for n in [kAXWindowCreatedNotification, kAXCreatedNotification, kAXLayoutChangedNotification] {
            AXObserverAddNotification(obs, app, n as CFString, ref)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
        observedPID = pid
        // Le Centre de notifications peut redémarrer : on se réabonne.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let launched = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard launched?.bundleIdentifier == Self.bundleID else { return }
            MainActor.assumeIsolated {
                self?.stop()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.startIfEnabled() }
            }
        }
    }

    func startIfEnabled() {
        if AppSettings.shared.mirrorNotifications { start() }
    }

    func stop() {
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode) }
        observer = nil
    }

    private func scheduleScan() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.scan() } }
        pending = w
        // Très court : la bannière système doit disparaître avant même d'être vraiment vue.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: w)
    }

    private func scan() {
        let pid = observedPID
        let dismiss = AppSettings.shared.hideSystemBanners
        queue.async {
            var elements: [String: AXUIElement] = [:]
            let banners = Self.readBanners(pid: pid, dismiss: dismiss, elements: &elements)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Appels : on garde la bannière pour pouvoir y répondre ; on signale celles qui ont disparu.
                    let calls = banners.filter(\.isCall)
                    for (id, _) in self.callElements where !calls.contains(where: { $0.id == id }) {
                        self.callElements.removeValue(forKey: id)
                        self.onBannerGone(id)
                    }
                    for c in calls { self.callElements[c.id] = elements[c.id] }
                    // Nouvelles bannières seulement (chacune a un identifiant unique).
                    for b in banners where !self.seen.contains(b.id) {
                        self.seen.insert(b.id)
                        if self.seen.count > 200 { self.seen.removeAll() }
                        self.onBanner(b)
                        break
                    }
                }
            }
        }
    }

    // MARK: - Lecture des bannières

    private nonisolated static func attr(_ e: AXUIElement, _ a: String) -> AnyObject? { ControlCenterBridge.attr(e, a) }

    /// Bannières affichées (éléments dont le sous-rôle contient « Notification »).
    nonisolated static func readBanners(pid: pid_t, dismiss: Bool = false) -> [Banner] {
        var e: [String: AXUIElement] = [:]
        return readBanners(pid: pid, dismiss: dismiss, elements: &e)
    }

    nonisolated static func readBanners(pid: pid_t, dismiss: Bool, elements: inout [String: AXUIElement]) -> [Banner] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var out: [Banner] = []
        let roots = ((attr(app, "AXWindows") as? [AXUIElement]) ?? []) + ((attr(app, "AXChildren") as? [AXUIElement]) ?? [])
        for w in roots {
            var stack: [AXUIElement] = [w]
            var visited = 0
            while let e = stack.popLast(), visited < 300 {
                visited += 1
                let sub = attr(e, "AXSubrole") as? String ?? ""
                if sub.contains("Notification") && !sub.contains("Center") || sub == "AXNotificationCenterBanner" {
                    if var b = banner(from: e) {
                        b.id = attr(e, "AXIdentifier") as? String ?? "\(b.app)|\(b.title)|\(b.body)"
                        b.actions = actionNames(e)
                        if !out.contains(where: { $0.id == b.id }) { out.append(b) }
                        elements[b.id] = e
                        // La notification ne s'affiche que dans l'île : on ferme la bannière système
                        // (sauf les appels, qu'on pilote depuis l'île).
                        if dismiss && !b.isCall { close(e) }
                    }
                    continue
                }
                stack += (attr(e, "AXChildren") as? [AXUIElement]) ?? []
            }
        }
        return out
    }

    /// Noms lisibles des actions de la bannière (« Name:Accepter\nTarget:… » → « Accepter »).
    private nonisolated static func actionNames(_ e: AXUIElement) -> [String] {
        var names: CFArray?
        AXUIElementCopyActionNames(e, &names)
        return ((names as? [String]) ?? []).compactMap { raw in
            guard raw.hasPrefix("Name:") else { return nil }
            return raw.dropFirst(5).components(separatedBy: "\n").first
        }
    }

    /// Déclenche une action de la bannière d'appel `id` (« Accepter », « Refuser »…).
    func performCallAction(id: String, matching keywords: [String]) {
        guard let e = callElements[id] else { return }
        queue.async {
            var names: CFArray?
            AXUIElementCopyActionNames(e, &names)
            let raw = (names as? [String]) ?? []
            if let a = raw.first(where: { r in keywords.contains { r.lowercased().contains($0) } }) {
                AXUIElementPerformAction(e, a as CFString)
            }
        }
    }

    /// Action « Fermer » de la bannière (nom localisé, fourni par le système).
    private nonisolated static func close(_ e: AXUIElement) {
        var names: CFArray?
        AXUIElementCopyActionNames(e, &names)
        let actions = (names as? [String]) ?? []
        if let a = actions.first(where: { $0.contains("Name:Fermer") || $0.contains("Name:Close") || $0.contains("Name:Effacer") || $0.contains("Name:Clear") }) {
            AXUIElementPerformAction(e, a as CFString)
        }
    }

    private nonisolated static func banner(from e: AXUIElement) -> Banner? {
        // Textes de la bannière, dans l'ordre : app (parfois), titre, sous-titre, corps.
        var texts: [String] = []
        var stack: [AXUIElement] = [e]
        while let x = stack.popLast(), texts.count < 6 {
            if (attr(x, "AXRole") as? String) == "AXStaticText", let v = attr(x, "AXValue") as? String, !v.isEmpty {
                texts.append(v)
            }
            stack.insert(contentsOf: ((attr(x, "AXChildren") as? [AXUIElement]) ?? []).reversed(), at: 0)
            if stack.count > 60 { break }
        }
        let desc = attr(e, "AXDescription") as? String ?? ""
        if texts.isEmpty {
            // Repli : description « App, Titre, Corps ».
            let parts = desc.components(separatedBy: ", ")
            guard parts.count >= 2 else { return nil }
            return Banner(app: parts[0], title: parts[1], body: parts.dropFirst(2).joined(separator: ", "))
        }
        let appFromDesc = desc.components(separatedBy: ", ").first ?? ""
        let app = appFromDesc != texts.first ? appFromDesc : ""
        return Banner(app: app, title: texts.first ?? "", body: texts.dropFirst().joined(separator: " — "))
    }

    /// Diagnostic : arbre AX du Centre de notifications.
    nonisolated static func dump() -> String {
        guard let ra = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return "no NC" }
        let app = AXUIElementCreateApplication(ra.processIdentifier)
        var lines: [String] = ["trusted=\(AXIsProcessTrusted())"]
        var out: [String] = []
        ControlCenterBridge.dump(app, depth: 0, maxDepth: 14, into: &out)
        lines += out
        lines.append("BANNERS: \(readBanners(pid: ra.processIdentifier))")
        // Test : élément sous la zone des bannières (coin supérieur droit de l'écran principal).
        let sys = AXUIElementCreateSystemWide()
        let f = NSScreen.screens.first?.frame ?? .zero
        for (dx, dy) in [(200.0, 60.0), (250.0, 75.0), (150.0, 90.0)] {
            var el: AXUIElement?
            AXUIElementCopyElementAtPosition(sys, Float(f.maxX - dx), Float(dy), &el)
            guard var e = el else { lines.append("hit nil"); continue }
            lines.append("HIT \(ControlCenterBridge.describe(e))")
            var names: CFArray?
            AXUIElementCopyActionNames(e, &names)
            lines.append("  actions: \((names as? [String]) ?? [])")
            if let p = ControlCenterBridge.attr(e, "AXParent") {
                var n2: CFArray?
                AXUIElementCopyActionNames(p as! AXUIElement, &n2)
                lines.append("  parent actions: \((n2 as? [String]) ?? [])")
            }
            for _ in 0..<8 {
                guard let p = ControlCenterBridge.attr(e, "AXParent") else { break }
                e = p as! AXUIElement
                lines.append("  parent \(ControlCenterBridge.describe(e))")
            }
            var pid: pid_t = 0
            AXUIElementGetPid(e, &pid)
            lines.append("  pid \(pid) \(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "?")")
            var out: [String] = []
            ControlCenterBridge.dump(e, depth: 1, maxDepth: 10, into: &out)
            lines += out.prefix(40)
        }
        return lines.joined(separator: "\n")
    }
}
