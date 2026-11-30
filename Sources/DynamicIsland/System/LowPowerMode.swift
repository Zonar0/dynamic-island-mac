import AppKit
import AVKit
import SwiftUI

/// Mode économie d'énergie de macOS (lecture + bascule avec la demande de mot de passe du système).
@MainActor
final class LowPowerMode: ObservableObject {
    static let shared = LowPowerMode()
    @Published private(set) var isOn = ProcessInfo.processInfo.isLowPowerModeEnabled

    private init() {
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isOn = ProcessInfo.processInfo.isLowPowerModeEnabled }
        }
    }

    @Published private(set) var busy = false

    /// Bascule par l'interrupteur « Économie d'énergie » du menu Batterie : aucun mot de passe demandé.
    func toggle() {
        guard !busy else { return }
        let target = !isOn
        busy = true
        isOn = target
        DispatchQueue.global(qos: .userInitiated).async {
            let result = ControlCenterBridge.setLowPowerMode(target)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                MainActor.assumeIsolated {
                    self.busy = false
                    self.isOn = ProcessInfo.processInfo.isLowPowerModeEnabled
                    // Menu inaccessible (Accessibilité refusée…) : on ouvre les réglages Batterie.
                    if result == nil, let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }
}

/// Bouton AirPlay du système (choix d'une enceinte ou d'une TV AirPlay).
struct AirPlayButton: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.isRoutePickerButtonBordered = false
        v.setRoutePickerButtonColor(.white, for: .normal)
        v.setRoutePickerButtonColor(.systemBlue, for: .active)
        return v
    }
    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {}
}
