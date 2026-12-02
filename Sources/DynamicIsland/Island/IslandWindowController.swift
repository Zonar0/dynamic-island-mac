import AppKit
import Combine
import SwiftUI

/// Panneau transparent, sans bordure, au-dessus de la barre des menus.
final class IslandPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Permet aux boutons de réagir dès le premier clic, sans activer l'app.
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        CGDirectDisplayID((deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0)
    }
}

/// Une île, sur un écran donné. `IslandHub` en crée une par écran.
@MainActor
final class IslandWindowController {
    /// Taille du canevas transparent qui contient l'île, en unités de l'île (avant le zoom propre à l'écran).
    static func baseWindowSize(screenWidth: CGFloat, factor: CGFloat = 1) -> NSSize {
        let w = max(560 * IslandMetrics.scale, 520 * IslandMetrics.widthScale * factor + 40)
        return NSSize(width: min(w, max(screenWidth, 400)).rounded(), height: (440 * IslandMetrics.scale).rounded())
    }

    /// Marge par rapport au bord de l'écran quand l'île est à gauche ou à droite.
    static let edgeMargin: CGFloat = 10

    let panel: IslandPanel
    let vm: IslandViewModel
    let settings: AppSettings
    let displayID: CGDirectDisplayID
    private(set) var screen: NSScreen?
    let fullscreen = FullscreenDetector()

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var expandWork: DispatchWorkItem?
    private var collapseWork: DispatchWorkItem?
    private var cancellables = Set<AnyCancellable>()

    init(vm: IslandViewModel, settings: AppSettings, screen: NSScreen) {
        self.vm = vm
        self.settings = settings
        self.displayID = screen.displayID
        self.screen = screen
        panel = IslandPanel(contentRect: NSRect(origin: .zero, size: NSSize(width: 560, height: 440)))

        let hosting = IslandHostingView(rootView: ZoomedIslandRoot(vm: vm, settings: settings))
        hosting.sizingOptions = []
        panel.contentView = hosting

        // Espace libre de la barre des menus (change avec l'app au premier plan).
        MenuBarSpace.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.applyMenuBarLimit() } }
            .store(in: &cancellables)

        // Suivi de la souris par événements (aucun minuteur qui tourne en permanence : économie de batterie).
        panel.acceptsMouseMovedEvents = true
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackMouse() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.trackMouse() }
            return event
        }
        vm.onEndEditing = { [weak self] in
            guard let self else { return }
            self.panel.makeFirstResponder(nil)
            // On rend le clavier à l'app qui était au premier plan.
            NSWorkspace.shared.frontmostApplication?.activate()
            self.trackMouse()
        }
        // La taille de l'île change aussi sans que la souris bouge (HUD, nouvelle musique…).
        vm.$presentation.combineLatest(vm.$hud)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.trackMouse() }
            .store(in: &cancellables)

        // Masquage en plein écran, écran par écran.
        fullscreen.screenProvider = { [weak self] in self?.screen }
        fullscreen.onChange = { [weak self] fs in self?.vm.setFullscreen(fs) }

        reposition()
        panel.orderFrontRegardless()
        fullscreen.start()
    }

    /// Retire l'île (écran débranché ou réglage changé).
    func tearDown() {
        if let m = globalMonitor { NSEvent.removeMonitor(m) }
        if let m = localMonitor { NSEvent.removeMonitor(m) }
        globalMonitor = nil; localMonitor = nil
        expandWork?.cancel(); collapseWork?.cancel()
        cancellables.removeAll()
        fullscreen.stop()
        panel.orderOut(nil)
    }

    // MARK: - Écran

    /// Encoche simulée pour tester sans MacBook à encoche (« largeur×hauteur » en points).
    static var debugFakeNotch: CGSize? {
        guard let s = UserDefaults.standard.string(forKey: "debugFakeNotch") else { return nil }
        let p = s.lowercased().split(separator: "x").compactMap { Double($0) }
        return p.count == 2 && p[0] > 0 && p[1] > 0 ? CGSize(width: p[0], height: p[1]) : nil
    }

    static func builtInScreen() -> NSScreen? {
        NSScreen.screens.first { CGDisplayIsBuiltin($0.displayID) != 0 }
    }

    /// Replace l'île en haut de son écran, à l'échelle de cet écran.
    func reposition() {
        guard let screen = NSScreen.screens.first(where: { $0.displayID == displayID }) else { return }
        self.screen = screen
        let f = screen.frame

        // Agrandissement propre à l'écran : l'échelle de base est celle de l'écran principal (cf. IslandHub).
        vm.screenName = screen.localizedName
        var zoom: CGFloat = 1
        var widthFactor: CGFloat = 1
        var offset: CGFloat?
        let baseScale = max(0.01, IslandMetrics.scale)
        if let p = settings.preset(forScreen: screen.localizedName) {
            // Préréglage choisi pour cet écran : hauteur, largeur et distance du haut qui lui sont propres.
            zoom = CGFloat(p.height) / baseScale
            widthFactor = CGFloat(p.width) / (max(0.01, IslandMetrics.widthScale) * zoom)
            offset = CGFloat(p.topOffset) / zoom
        } else if settings.islandSizeMode == .auto {
            zoom = IslandMetrics.autoScale(for: screen) / baseScale
        }
        if abs(zoom - vm.zoom) > 0.001 { vm.zoom = zoom }
        if abs(widthFactor - vm.widthFactor) > 0.001 { vm.widthFactor = widthFactor }
        if offset != vm.topOffsetOverride { vm.topOffsetOverride = offset }

        // Hauteur de la barre des menus (ou de l'encoche physique si présente).
        var barHeight = screen.safeAreaInsets.top
        if barHeight <= 0 { barHeight = f.maxY - screen.visibleFrame.maxY }
        if barHeight < 20 { barHeight = 24 }
        vm.compactHeight = min(max(barHeight, 24), 40) / zoom

        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea, screen.safeAreaInsets.top > 0 {
            vm.physicalNotchWidth = max(0, right.minX - left.maxX) / zoom
        } else if let fake = Self.debugFakeNotch {
            // Diagnostic : simule une encoche matérielle (« defaults write com.dynamicisland.mac debugFakeNotch 185x32 »).
            vm.physicalNotchWidth = fake.width / zoom
            vm.compactHeight = fake.height / zoom
        } else {
            vm.physicalNotchWidth = 0
        }
        if vm.physicalNotchWidth > 0 {
            DebugLog.debug("Écrans", "\(screen.localizedName) : encoche \(Int(vm.physicalNotchWidth * zoom))×\(Int(vm.compactHeight * zoom)) pt")
        }
        vm.screenWidth = f.width / zoom
        vm.objectWillChange.send()
        applyMenuBarLimit(notify: false)

        let base = Self.baseWindowSize(screenWidth: vm.screenWidth, factor: vm.widthFactor)
        let size = NSSize(width: (base.width * zoom).rounded(), height: (base.height * zoom).rounded())
        let x: CGFloat
        switch settings.islandPosition {
        case .center: x = f.midX - size.width / 2
        case .left: x = f.minX
        case .right: x = f.maxX - size.width
        }
        let origin = NSPoint(x: x, y: f.maxY - size.height)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.contentView?.frame = NSRect(origin: .zero, size: size)
        fullscreen.check()
    }

    /// Limite la largeur de l'île compacte à l'espace libre entre les menus et les icônes de la barre des menus.
    private func applyMenuBarLimit(notify: Bool = true) {
        var limit = CGFloat.infinity
        if settings.avoidMenuBarItems, settings.islandPosition == .center, let screen, let half = MenuBarSpace.shared.freeHalfWidth(on: screen.frame) {
            limit = max(0, half * 2 - 4) / vm.zoom
        }
        guard limit != vm.maxCompactWidth else { return }
        if notify {
            withAnimation(IslandViewModel.spring) { vm.maxCompactWidth = limit }
            trackMouse()
        } else {
            vm.maxCompactWidth = limit
        }
    }

    // MARK: - Survol / clics traversants

    /// Rectangle (coordonnées écran) occupé actuellement par l'île.
    func islandRect() -> NSRect? {
        guard let screen else { return nil }
        let z = vm.zoom
        let s = vm.size
        let h = max(s.height, 6) * z
        let w = s.width * z
        let top = screen.frame.maxY - vm.topOffset * z
        let m = Self.edgeMargin * z
        let x: CGFloat
        switch settings.islandPosition {
        case .center: x = screen.frame.midX - w / 2
        case .left: x = screen.frame.minX + m
        case .right: x = screen.frame.maxX - m - w
        }
        var rect = NSRect(x: x, y: top - h, width: w, height: h)
        // On inclut le tout haut de l'écran pour que le survol au bord fonctionne.
        rect.size.height += vm.topOffset * z + 2
        return rect
    }

    private func isMouseInside() -> Bool {
        guard let rect = islandRect() else { return false }
        return vm.isVisible && rect.insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation)
    }

    private func trackMouse() {
        let inside = isMouseInside()
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        // Alerte interactive : elle reste affichée tant que la souris est dessus.
        if case .alert = vm.hud?.kind {
            let editing = (panel.firstResponder as? NSTextView)?.isFieldEditor == true
            if vm.holdHUD != (inside || editing) { vm.holdHUD = inside || editing }
        }

        if inside {
            collapseWork?.cancel(); collapseWork = nil
            if settings.expandOnHover, vm.presentation == .compact, vm.hud == nil, expandWork == nil {
                // Petit délai pour ne pas ouvrir l'île quand la souris ne fait que passer.
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.expandWork = nil
                        if self.isMouseInside(), self.vm.hud == nil { self.vm.expand() }
                    }
                }
                expandWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
            }
        } else {
            expandWork?.cancel(); expandWork = nil
            if vm.presentation == .expanded, collapseWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.collapseWork = nil
                        // Pas de repli pendant la saisie d'un texte (nom de tâche).
                        if (self.panel.firstResponder as? NSTextView)?.isFieldEditor == true { return }
                        if !self.isMouseInside() {
                            self.vm.collapse()
                            self.trackMouse()
                        }
                    }
                }
                collapseWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
            }
        }
    }
}
