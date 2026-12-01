import AppKit
import Combine
import SwiftUI

/// Gère une île par écran (ou une seule, selon le réglage « Écran »). Musique, minuteur et réglages sont partagés ;
/// chaque île a son propre état (ouverte / fermée, survol, plein écran).
@MainActor
final class IslandHub {
    let settings: AppSettings
    let media: MediaManager
    let pomodoro: PomodoroTimer
    var openSettings: (SettingsTab?) -> Void = { _ in }

    private(set) var islands: [IslandWindowController] = []
    private var cancellables = Set<AnyCancellable>()
    private var rebuildWork: DispatchWorkItem?

    init(settings: AppSettings, media: MediaManager, pomodoro: PomodoroTimer) {
        self.settings = settings
        self.media = media
        self.pomodoro = pomodoro
    }

    var viewModels: [IslandViewModel] { islands.map(\.vm) }

    func start() {
        MenuBarSpace.shared.start()
        rebuild()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            // Les écrans arrivent / partent par à-coups (Sidecar, recopie…) : on regroupe.
            MainActor.assumeIsolated { self?.scheduleRebuild() }
        }
        settings.$screenChoice.dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.scheduleRebuild() }
            .store(in: &cancellables)
        settings.$style.combineLatest(settings.$bubbleTopOffset, settings.$islandPosition).dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.repositionAll() } }
            .store(in: &cancellables)
        settings.$sizePresets.combineLatest(settings.$screenPresets).dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in DispatchQueue.main.async { withAnimation(IslandViewModel.spring) { self?.repositionAll() } } }
            .store(in: &cancellables)
        settings.$islandSizeMode.combineLatest(settings.$islandScale, settings.$islandWidthScale, settings.$avoidMenuBarItems)
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.repositionAll() } }
            .store(in: &cancellables)
    }

    private func scheduleRebuild() {
        rebuildWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.rebuild() } }
        rebuildWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// Écrans qui reçoivent une île.
    private func targetScreens() -> [NSScreen] {
        let all = NSScreen.screens
        guard let main = all.first else { return [] }
        switch settings.screenChoice {
        case .main: return [main]
        case .builtIn: return [IslandWindowController.builtInScreen() ?? main]
        case .all:
            // Écrans en recopie : une seule île par zone d'affichage.
            var seen: [CGRect] = []
            return all.filter { s in
                if seen.contains(s.frame) { return false }
                seen.append(s.frame)
                return true
            }
        }
    }

    /// Échelle de base (celle de l'écran principal, ou la valeur manuelle) ; chaque île applique ensuite son zoom.
    private func updateBaseMetrics() {
        let manual = settings.islandSizeMode == .manual
        let auto = NSScreen.screens.first.map(IslandMetrics.autoScale(for:)) ?? 1
        IslandMetrics.scale = manual ? CGFloat(settings.islandScale) : auto
        IslandMetrics.widthScale = manual ? CGFloat(settings.islandWidthScale) : auto
    }

    func rebuild() {
        updateBaseMetrics()
        let screens = targetScreens()
        DebugLog.info("Écrans", "Îles sur : " + screens.map { "\($0.localizedName) \(Int($0.frame.width))×\(Int($0.frame.height))" }.joined(separator: ", "))
        let wanted = Set(screens.map(\.displayID))
        // Retire les îles des écrans disparus.
        for c in islands where !wanted.contains(c.displayID) { c.tearDown() }
        islands.removeAll { !wanted.contains($0.displayID) }
        // Ajoute les nouveaux écrans (dans l'ordre des écrans).
        let firstBuild = islands.isEmpty
        for screen in screens where !islands.contains(where: { $0.displayID == screen.displayID }) {
            let vm = IslandViewModel(settings: settings, media: media, pomodoro: pomodoro)
            vm.openSettings = { [weak self] tab in self?.openSettings(tab) }
            islands.append(IslandWindowController(vm: vm, settings: settings, screen: screen))
            // Écran branché : on rappelle la taille utilisée (changeable d'un clic droit).
            let name = screen.localizedName
            if !settings.knownScreens.contains(name) { settings.knownScreens.append(name) }
            if !firstBuild {
                let preset = settings.preset(forScreen: name)?.name ?? "automatique"
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    vm.showHUD(.message(title: L("{0} connecté", name), subtitle: L("Taille : {0} · clic droit pour changer", preset),
                                        symbol: "display", color: .blue), value: 0, duration: 3.5)
                }
            }
        }
        repositionAll(updateMetrics: false)
        MenuBarSpace.shared.schedule(delay: 0.2, rescanStatus: true)
    }

    private func repositionAll(updateMetrics: Bool = true) {
        if updateMetrics { updateBaseMetrics() }
        islands.forEach { $0.reposition() }
    }

    // MARK: - Relais vers toutes les îles

    func showHUD(_ kind: HUDContent.Kind, value: Double, duration: Double? = nil) {
        for vm in viewModels { vm.showHUD(kind, value: value, duration: duration) }
    }

    /// Bannière « nouveau morceau » sur les îles fermées et visibles uniquement.
    func showTrackBanner(title: String, artist: String) {
        for vm in viewModels where !vm.isExpanded && !vm.hiddenForFullscreen && (vm.hud == nil || vm.hud?.isMessage == true) {
            vm.showHUD(.track(title: title, artist: artist), value: 0, duration: 2.6)
        }
    }

    func collapseAll() { viewModels.forEach { $0.collapse() } }

    /// Réapplique l'état plein écran (le réglage « masquer en plein écran » a pu changer).
    func refreshFullscreen() {
        for c in islands { c.vm.setFullscreen(c.fullscreen.isFullscreen) }
    }
}
