import CoreAudio
import CoreBluetooth
import IOBluetooth
import SwiftUI

/// Méthodes non documentées d'IOBluetoothDevice (présentes dans IOBluetooth.framework de macOS) qui pilotent
/// le mode d'écoute des AirPods / Beats compatibles — les mêmes que celles utilisées par le Centre de contrôle.
@objc private protocol ListeningModeDevice {
    func listeningMode() -> UInt8
    func setListeningMode(_ mode: UInt8)
    func isANCSupported() -> Bool
    func isTransparencySupported() -> Bool
}

/// Modes d'écoute des AirPods.
enum ListeningMode: UInt8, CaseIterable, Identifiable {
    case off = 1, noiseCancellation = 2, transparency = 3, adaptive = 4
    var id: UInt8 { rawValue }

    var label: String {
        switch self {
        case .off: return L("Désactivé")
        case .noiseCancellation: return L("Réduction du bruit")
        case .transparency: return L("Transparence")
        case .adaptive: return L("Adaptatif")
        }
    }
    var shortLabel: String {
        switch self {
        case .off: return L("Off")
        case .noiseCancellation: return L("Réduction")
        case .transparency: return L("Transparence")
        case .adaptive: return L("Adaptatif")
        }
    }
    var symbol: String {
        switch self {
        case .off: return "person.wave.2"
        case .noiseCancellation: return "person.crop.circle.fill.badge.minus"
        case .transparency: return "person.crop.circle.badge.plus"
        case .adaptive: return "person.crop.circle.badge.checkmark"
        }
    }
    var color: Color {
        switch self {
        case .off: return .white
        case .noiseCancellation: return Color(red: 0.55, green: 0.7, blue: 1)
        case .transparency: return Color(red: 1, green: 0.8, blue: 0.35)
        case .adaptive: return Color(red: 0.45, green: 0.9, blue: 0.6)
        }
    }
}

@MainActor
final class AirPodsController: ObservableObject {
    static let shared = AirPodsController()

    @Published private(set) var deviceName: String?
    @Published private(set) var mode: ListeningMode?
    @Published private(set) var supported: [ListeningMode] = []
    @Published private(set) var message: String?

    var onModeChanged: ((String, ListeningMode) -> Void)?

    private var device: IOBluetoothDevice?
    private var adaptiveUnsupported = Set<String>()
    private var visibleCount = 0
    private var timer: Timer?

    var isAvailable: Bool { device != nil }

    /// Dernier mode connu par appareil (lu dans le menu Son ou choisi dans l'île).
    private var chosen: [String: ListeningMode] = [:]
    private var available: [String: [ListeningMode]] = [:]
    private var reading = false
    @Published private(set) var busy = false
    private let ccQueue = DispatchQueue(label: "dynamicisland.airpods.cc", qos: .userInitiated)
    private var listeningOutput = false

    private static func normalized(_ s: String) -> String {
        s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    private func log(_ line: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DynamicIsland/airpods.log")
        let entry = "\(Date()) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(entry.utf8)); try? h.close() }
        else { try? entry.write(to: url, atomically: true, encoding: .utf8) }
    }

    /// Cherche des écouteurs connectés à réduction de bruit / transparence **et utilisés comme sortie audio**.
    func refresh() {
        installOutputListener()
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        let outputID = AudioOutputs.defaultOutputID
        let outputName = outputID.flatMap { AudioOutputs.string($0, kAudioObjectPropertyName) } ?? ""
        let outputIsBluetooth = outputID.flatMap { id in AudioOutputs.list().first(where: { $0.id == id })?.transport }
        let btOutput = outputIsBluetooth == kAudioDeviceTransportTypeBluetooth || outputIsBluetooth == kAudioDeviceTransportTypeBluetoothLE
        let capableDevices = paired.filter { d in
            guard d.isConnected(), d.responds(to: NSSelectorFromString("isANCSupported")) else { return false }
            let p = Self.proxy(d)
            return p.isANCSupported() || (d.responds(to: NSSelectorFromString("isTransparencySupported")) && p.isTransparencySupported())
        }
        // Uniquement quand le son sort réellement par ces écouteurs (pas par le Mac ou la TV) :
        // nom identique (à la ponctuation près) ou, à défaut, sortie Bluetooth et un seul appareil compatible.
        let target = Self.normalized(outputName)
        var candidate = capableDevices.first { !target.isEmpty && Self.normalized($0.name ?? "") == target }
        if candidate == nil, btOutput, capableDevices.count == 1 { candidate = capableDevices.first }
        log("refresh output=\"\(outputName)\" bt=\(btOutput) paired=\(paired.map { "\($0.name ?? "?")[\($0.isConnected() ? "on" : "off")]" }) capable=\(capableDevices.map { $0.name ?? "?" }) -> \(candidate?.name ?? "nil")")
        device = candidate
        guard let d = candidate else {
            deviceName = nil; mode = nil; supported = []
            return
        }
        // Nom de la sortie audio (celui du menu Son), plus fiable que le nom Bluetooth mis en cache.
        let name = outputName.isEmpty ? (d.name ?? L("AirPods")) : outputName
        deviceName = name
        if let known = available[name], !known.isEmpty {
            supported = known
        } else {
            let p = Self.proxy(d)
            var modes: [ListeningMode] = [.off]
            if p.isANCSupported() { modes.append(.noiseCancellation) }
            if d.responds(to: NSSelectorFromString("isTransparencySupported")) && p.isTransparencySupported() { modes.append(.transparency) }
            supported = modes
        }
        mode = chosen[name]
    }

    /// Le menu AirPods apparaît / disparaît quand on change de sortie audio.
    private func installOutputListener() {
        guard !listeningOutput else { return }
        listeningOutput = true
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refresh()
                if self.deviceName != nil && self.mode == nil && self.visibleCount > 0 { self.readFromSystem() }
            }
        }
    }

    /// Lit le mode actuel dans le menu Son du système (ouverture éclair du menu).
    func readFromSystem() {
        guard let name = deviceName, !reading else { return }
        reading = true
        ccQueue.async {
            let r = ControlCenterBridge.listeningMode(device: name, set: nil)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.reading = false
                    guard let r else { return }
                    self.apply(r, device: name)
                }
            }
        }
    }

    private func apply(_ r: ControlCenterBridge.ListeningResult, device name: String) {
        if !r.available.isEmpty {
            // Ordre d'affichage de l'île : Off, Réduction, Adaptatif, Transparence.
            let order: [ListeningMode] = [.off, .noiseCancellation, .adaptive, .transparency]
            available[name] = order.filter { r.available.contains($0) }
            if deviceName == name { supported = available[name] ?? supported }
        }
        if let c = r.current {
            chosen[name] = c
            if deviceName == name { mode = c }
        }
    }

    func set(_ newMode: ListeningMode) {
        guard let name = deviceName else { refresh(); return }
        let previous = mode
        mode = newMode
        message = nil
        busy = true
        ccQueue.async {
            let r = ControlCenterBridge.listeningMode(device: name, set: newMode)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.busy = false
                    guard let r else {
                        self.mode = previous
                        self.message = L("Impossible d'ouvrir le menu Son (autorisation Accessibilité ?)")
                        return
                    }
                    self.apply(r, device: name)
                    if r.current != newMode {
                        self.message = L("« {0} » n'a pas pu être activé", newMode.label)
                    } else {
                        self.onModeChanged?(name, newMode)
                    }
                }
            }
        }
    }

    /// Rafraîchit le mode pendant que le contrôle est affiché (changement via la tige des AirPods).
    func installDebugTrigger() {
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.dynamicisland.debug.airpods"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func viewAppeared() {
        visibleCount += 1
        refresh()
        if deviceName != nil && mode == nil { readFromSystem() }
    }

    func viewDisappeared() {
        visibleCount = max(0, visibleCount - 1)
    }

    /// Diagnostic : autorisation Bluetooth et appareils vus.
    nonisolated static func diagnostics() -> String {
        var out = "CBManager.authorization: \(CBManager.authorization.rawValue) (3 = autorisé)\n"
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        out += "paired: \(paired.count)\n"
        for d in paired {
            let responds = d.responds(to: NSSelectorFromString("listeningMode"))
            var mode = "-"
            if responds { mode = "\(unsafeBitCast(d, to: ListeningModeDevice.self).listeningMode())" }
            out += "- \(d.name ?? "?") connected=\(d.isConnected()) respondsListeningMode=\(responds) mode=\(mode)\n"
            if d.isConnected() {
                for sel in ["isANCSupported", "isTransparencySupported", "isAdvancedAppleAudioDevice", "listeningModeConfigs", "listeningServices", "productID", "isEnhancedDoubleTapSupported"] {
                    guard d.responds(to: NSSelectorFromString(sel)) else { out += "   \(sel): n/a\n"; continue }
                    let v = d.value(forKey: sel)
                    out += "   \(sel): \(String(describing: v))\n"
                }
            }
        }
        return out
    }

    private static func proxy(_ d: IOBluetoothDevice) -> ListeningModeDevice {
        unsafeBitCast(d, to: ListeningModeDevice.self)
    }
}

/// Rangée de boutons « Désactivé / Réduction du bruit / Adaptatif / Transparence » pour l'île.
struct AirPodsModeRow: View {
    @ObservedObject var airpods: AirPodsController

    var body: some View {
        Group {
            if let name = airpods.deviceName {
                HStack(spacing: S(5)) {
                    Image(systemName: Self.symbol(for: name))
                        .font(.system(size: S(11), weight: .semibold))
                        .frame(width: S(16))
                        .help(name)
                    ForEach(airpods.supported) { m in
                        let selected = airpods.mode == m
                        Button { airpods.set(m) } label: {
                            HStack(spacing: S(3)) {
                                Image(systemName: m.symbol).font(.system(size: S(9), weight: .semibold))
                                Text(m.shortLabel).font(.system(size: S(10), weight: .semibold)).lineLimit(1)
                            }
                            .foregroundStyle(selected ? .black : .white.opacity(0.8))
                            .padding(.horizontal, S(7)).padding(.vertical, S(4))
                            .background(Capsule().fill(selected ? m.color : Color.white.opacity(0.1)))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(PressableStyle())
                        .help("\(name) : \(m.label)")
                    }
                    if let msg = airpods.message {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).help(msg)
                    }
                    Spacer(minLength: S(0))
                }
                .animation(.easeOut(duration: 0.2), value: airpods.mode)
                .opacity(airpods.busy ? 0.6 : 1)
            }
        }
        .onAppear { airpods.viewAppeared() }
        .onDisappear { airpods.viewDisappeared() }
    }

    static func symbol(for name: String) -> String {
        let n = name.lowercased()
        if n.contains("max") { return "airpodsmax" }
        if n.contains("pro") { return "airpodspro" }
        if n.contains("beats") { return "beats.headphones" }
        return "airpods"
    }
}
