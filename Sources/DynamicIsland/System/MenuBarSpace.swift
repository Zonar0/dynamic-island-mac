import AppKit
import ApplicationServices

/// Mesure l'espace libre au centre de la barre des menus (entre les menus de l'app au premier plan
/// et les icônes de droite), pour que l'île ne recouvre jamais d'éléments sur les petits écrans (iPad en Sidecar…).
@MainActor
final class MenuBarSpace: ObservableObject {
    static let shared = MenuBarSpace()

    /// Bord droit des menus de l'app au premier plan, mesuré depuis le bord gauche de l'écran.
    @Published private(set) var menusRight: CGFloat?
    /// Bord gauche des icônes de droite, mesuré depuis le bord droit de l'écran (change rarement).
    @Published private(set) var statusInset: CGFloat?

    private let queue = DispatchQueue(label: "dynamicisland.menubar", qos: .utility)
    private var pending: DispatchWorkItem?
    private var started = false
    private var lastStatusScan = Date.distantPast

    /// Demi-largeur libre de part et d'autre du centre de cet écran (pt), ou nil si inconnue.
    func freeHalfWidth(on screen: CGRect) -> CGFloat? {
        guard menusRight != nil || statusInset != nil else { return nil }
        let left = screen.minX + (menusRight ?? 0)
        let right = screen.maxX - (statusInset ?? 0)
        return max(0, min(screen.midX - left, right - screen.midX))
    }

    func start() {
        guard !started else { return }
        started = true
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule(delay: 0.35) }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule(delay: 0.5, rescanStatus: true) }
        }
        schedule(delay: 0.1, rescanStatus: true)
    }

    func schedule(delay: Double, rescanStatus: Bool = false) {
        pending?.cancel()
        let rescan = rescanStatus || statusInset == nil || Date().timeIntervalSince(lastStatusScan) > 60
        let cachedStatus = statusInset
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let screens = NSScreen.screens.map(\.frame)
        let apps = NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0.bundleIdentifier ?? "?") }
        let work = DispatchWorkItem { [weak self] in
            let m = Self.measure(screens: screens, apps: apps, frontPID: front, statusInset: rescan ? nil : cachedStatus)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if rescan { self.lastStatusScan = Date() }
                    let r = m.menusRight.map { ($0 / 2).rounded() * 2 }
                    if r != self.menusRight { self.menusRight = r }
                    if let s = m.statusInset, s != self.statusInset { self.statusInset = s }
                }
            }
        }
        pending = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Mesure (hors fil principal)

    private nonisolated static func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
        var v: AnyObject?
        AXUIElementCopyAttributeValue(e, a as CFString, &v)
        return v
    }

    private nonisolated static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = attr(e, "AXPosition"), let s = attr(e, "AXSize") else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        AXValueGetValue(s as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    /// Mesure par l'Accessibilité (coordonnées « haut-gauche » globales ; les x sont les mêmes qu'en AppKit).
    nonisolated static func measure(screens: [CGRect], apps: [(pid_t, String)], frontPID: pid_t?,
                                    statusInset: CGFloat?) -> (menusRight: CGFloat?, statusInset: CGFloat?, report: String) {
        guard AXIsProcessTrusted() else { return (nil, nil, "not trusted") }
        var report: [String] = []

        // 1. Menus de l'app au premier plan (dessinés depuis le bord gauche de chaque écran).
        var menusRight: CGFloat?
        if let pid = frontPID {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.25)
            if let bar = attr(app, "AXMenuBar") {
                let items = ((attr(bar as! AXUIElement, "AXChildren") as? [AXUIElement]) ?? []).compactMap(frame)
                if let first = items.first, let maxX = items.map(\.maxX).max() {
                    menusRight = maxX - first.minX + 8   // relatif au bord gauche de l'écran
                    report.append("menus right=\(menusRight!) (\(items.count) items)")
                }
            }
        }

        // 2. Icônes de droite (toutes les apps), mesurées depuis le bord droit de leur écran.
        var inset = statusInset
        if inset == nil {
            var minFromRight: CGFloat?
            for (pid, bundleID) in apps {
                let el = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(el, 0.08)
                guard let bar = attr(el, "AXExtrasMenuBar") else { continue }
                for k in (attr(bar as! AXUIElement, "AXChildren") as? [AXUIElement]) ?? [] {
                    guard let f = frame(k), f.width > 0 else { continue }
                    guard let s = screens.first(where: { f.midX >= $0.minX && f.midX <= $0.maxX }) else { continue }
                    let fromRight = s.maxX - f.minX
                    if fromRight < s.width * 0.75 { minFromRight = max(minFromRight ?? 0, fromRight) }
                    report.append("extra \(bundleID) \(f)")
                }
            }
            inset = minFromRight.map { $0 + 8 }
        }
        report.append("menusRight=\(String(describing: menusRight)) statusInset=\(String(describing: inset))")
        return (menusRight, inset, report.joined(separator: "\n"))
    }
}
