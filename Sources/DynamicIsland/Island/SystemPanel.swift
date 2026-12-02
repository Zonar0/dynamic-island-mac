import AppKit
import SwiftUI

/// Indicateurs d'activités en direct dans l'île compacte (comme les Live Activities de l'iPhone).
struct LiveActivityIcons: View {
    let items: [IslandViewModel.LiveActivity]
    let height: CGFloat
    @ObservedObject var downloads = DownloadMonitor.shared

    var body: some View {
        HStack(spacing: S(5)) {
            ForEach(items, id: \.self) { item in
                switch item {
                case .camera:
                    Circle().fill(Color.green).frame(width: S(7), height: S(7))
                        .help("Caméra utilisée")
                case .mic:
                    Circle().fill(Color.orange).frame(width: S(7), height: S(7))
                        .help("Micro utilisé")
                case .download:
                    // même taille que l'anneau de charge (ChargingBadge .bolt) pour qu'ils s'alignent côte à côte
                    DownloadRing(fraction: downloads.overallFraction, diameter: max(14, height * 0.6))
                        .help(downloads.items.map(\.name).joined(separator: ", "))
                case .recording:
                    RecordingBadge(startedAt: RecordingMonitor.shared.startedAt ?? Date(), height: height)
                case .capsLock:
                    Image(systemName: "capslock.fill")
                        .font(.system(size: max(10, height * 0.4), weight: .semibold))
                        .foregroundStyle(.green)
                        .help("Verrouillage majuscule activé")
                case .focus:
                    Image(systemName: "moon.fill")
                        .font(.system(size: max(10, height * 0.38), weight: .semibold))
                        .foregroundStyle(Color(red: 0.62, green: 0.52, blue: 1))
                        .help(L("Concentration : {0}", FocusMonitor.shared.activeName ?? "active"))
                }
            }
        }
        .frame(height: height)
    }
}

/// Point rouge + durée de l'enregistrement d'écran.
struct RecordingBadge: View {
    let startedAt: Date
    let height: CGFloat
    var body: some View {
        HStack(spacing: S(4)) {
            Circle().fill(Color.red).frame(width: S(7), height: S(7))
            TimelineView(.periodic(from: startedAt, by: 1)) { ctx in
                let t = Int(ctx.date.timeIntervalSince(startedAt))
                StableTimeText(text: String(format: "%d:%02d", t / 60, t % 60), fontSize: max(10, height * 0.38), color: .red)
            }
        }
        .help("Enregistrement de l'écran en cours")
    }
}

/// Anneau de progression d'un téléchargement (indéterminé : arc qui tourne).
struct DownloadRing: View {
    let fraction: Double?
    let diameter: CGFloat
    @StateObject private var spin = UIBox(false)

    var body: some View {
        let line = max(1.8, diameter * 0.11)      // mêmes proportions que ChargingRing
        ZStack {
            Circle().stroke(Color.blue.opacity(0.25), lineWidth: line)
            Circle()
                .trim(from: 0, to: fraction.map { max(0.04, $0) } ?? 0.28)
                .stroke(Color.blue, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(fraction == nil ? (spin.value ? 270 : -90) : -90))
                .animation(fraction == nil ? .linear(duration: 1).repeatForever(autoreverses: false) : .easeInOut(duration: 0.4),
                           value: fraction == nil ? (spin.value ? 1 : 0) : fraction ?? 0)
            Image(systemName: "arrow.down")
                .font(.system(size: diameter * 0.5, weight: .bold))
                .foregroundStyle(Color.blue)
        }
        .frame(width: diameter, height: diameter)
        .onAppear { spin.value = true }
    }
}

/// Onglet « Système » : CPU, mémoire, température, réseau, Concentration, batteries, téléchargements.
struct SystemPanel: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var stats = SystemStats.shared
    @ObservedObject var net = NetworkMonitor.shared
    @ObservedObject var focus = FocusMonitor.shared
    @ObservedObject var privacy = PrivacyMonitor.shared
    @ObservedObject var downloads = DownloadMonitor.shared
    @ObservedObject var power = PowerState.shared
    @ObservedObject var lowPower = LowPowerMode.shared

    var body: some View {
        VStack(spacing: S(8)) {
            HStack(spacing: S(8)) {
                Gauge(title: L("CPU"), value: stats.cpu, text: "\(Int((stats.cpu * 100).rounded())) %", color: .cyan, symbol: "cpu")
                Gauge(title: L("Mémoire"), value: stats.memoryPressure,
                      text: L("{0} Go", String(format: "%.1f", stats.memoryUsed / 1_073_741_824)), color: .purple, symbol: "memorychip")
                Gauge(title: L("Temp."), value: min(1, max(0, ((stats.cpuTemp ?? 0) - 30) / 70)),
                      text: stats.cpuTemp.map { "\(Int($0.rounded())) °C" } ?? "—", color: tempColor, symbol: "thermometer.medium")
                if power.hasBattery {
                    Gauge(title: batteryHelp, value: Double(power.level) / 100, text: batteryText,
                          color: power.onAC ? .green : (power.level <= 20 ? .red : (power.level <= 40 ? .orange : .green)),
                          symbol: power.onAC ? "bolt.fill" : "battery.75percent",
                          detail: power.health.map { L("Santé {0} %", $0) })
                }
                VStack(alignment: .leading, spacing: S(3)) {
                    Label(NetworkMonitor.format(net.downBps), systemImage: "arrow.down")
                    Label(NetworkMonitor.format(net.upBps), systemImage: "arrow.up")
                    Label(net.vpnActive ? L("VPN actif") : (net.wifiName ?? L("Réseau")),
                          systemImage: net.vpnActive ? "lock.shield.fill" : "wifi")
                        .foregroundStyle(net.vpnActive ? Color.green : .white.opacity(0.6))
                }
                .font(.system(size: S(10), weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .fixedSize()
                .frame(maxWidth: .infinity)
            }
            .frame(height: S(54))

            HStack(spacing: S(6)) {
                Button { focus.openMenu() } label: {
                    Label(focus.activeName ?? L("Concentration"), systemImage: focus.activeName == nil ? "moon" : "moon.fill")
                        .font(.system(size: S(10.5), weight: .semibold))
                        .foregroundStyle(focus.activeName == nil ? .white.opacity(0.75) : Color(red: 0.62, green: 0.52, blue: 1))
                        .padding(.horizontal, S(8)).padding(.vertical, S(4))
                        .background(Capsule().fill(Color.white.opacity(0.1)))
                        .lineLimit(1)
                }
                .buttonStyle(PressableStyle())
                .help("Changer de mode Concentration")
                if power.hasBattery {
                    Button { lowPower.toggle() } label: {
                        Label(lowPower.isOn ? L("Économie : oui") : L("Économie"), systemImage: lowPower.isOn ? "leaf.fill" : "leaf")
                            .font(.system(size: S(10.5), weight: .semibold))
                            .foregroundStyle(lowPower.isOn ? Color.yellow : .white.opacity(0.75))
                            .padding(.horizontal, S(8)).padding(.vertical, S(4))
                            .background(Capsule().fill(lowPower.isOn ? Color.yellow.opacity(0.18) : Color.white.opacity(0.1)))
                            .lineLimit(1)
                    }
                    .buttonStyle(PressableStyle())
                    .help(lowPower.isOn ? L("Désactiver le mode économie d'énergie") : L("Activer le mode économie d'énergie"))
                }
                if privacy.cameraActive { chip(L("Caméra"), "video.fill", .green) }
                if privacy.micActive { chip(L("Micro"), "mic.fill", .orange) }
                Spacer(minLength: S(2))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: S(8)) {
                        ForEach(stats.accessories) { a in
                            battery(name: a.name, level: a.level, symbol: a.symbol, charging: false)
                        }
                    }
                }
                .fixedSize(horizontal: stats.accessories.count < 3, vertical: false)
            }
            .frame(height: S(22))

            if !downloads.items.isEmpty {
                VStack(spacing: S(4)) {
                    ForEach(downloads.items.prefix(1)) { d in
                        HStack(spacing: S(6)) {
                            DownloadRing(fraction: d.fraction, diameter: S(16))
                            Text(d.name).font(.system(size: S(10.5), weight: .semibold)).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: S(4))
                            Text(d.fraction.map { "\(Int(($0 * 100).rounded())) %" } ?? ByteCountFormatter.string(fromByteCount: d.bytes, countStyle: .file))
                                .font(.system(size: S(10), weight: .medium).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.6))
                            if downloads.items.count > 1 {
                                Text("+\(downloads.items.count - 1)").font(.system(size: S(10), weight: .bold)).foregroundStyle(.white.opacity(0.5))
                            }
                        }
                    }
                }
                .foregroundStyle(.white)
                .frame(height: S(18))
            }
        }
        .onAppear { stats.setSampling(true); FocusMonitor.shared.check() }
        .onDisappear { stats.setSampling(false) }
    }

    /// « 69 % · 2 h 31 » sur batterie, « 69 % · 45 min » en charge.
    private var batteryText: String {
        let t = power.onAC ? power.minutesToFull : power.minutesToEmpty
        return t.map { "\(power.level) % · \(PowerState.format(minutes: $0))" } ?? "\(power.level) %"
    }

    private var batteryHelp: String {
        var parts = ["Batterie \(power.level) %"]
        if let t = power.timeText { parts.append(t) }
        if let h = power.health { parts.append(L("santé {0} %", h)) }
        if let c = power.cycles { parts.append("\(c) cycles") }
        return parts.joined(separator: " · ")
    }

    private var tempColor: Color {
        guard let t = stats.cpuTemp else { return .gray }
        return t > 85 ? .red : (t > 70 ? .orange : .green)
    }

    private func chip(_ title: String, _ symbol: String, _ color: Color) -> some View {
        Label(title, systemImage: symbol)
            .font(.system(size: S(10), weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, S(7)).padding(.vertical, S(4))
            .background(Capsule().fill(color.opacity(0.15)))
    }

    private func battery(name: String, level: Int, symbol: String, charging: Bool) -> some View {
        HStack(spacing: S(3)) {
            Image(systemName: symbol).font(.system(size: S(10), weight: .semibold))
            Text("\(level) %").font(.system(size: S(10), weight: .semibold).monospacedDigit())
            if charging { Image(systemName: "bolt.fill").font(.system(size: S(8))).foregroundStyle(.green) }
        }
        .foregroundStyle(level <= 20 ? Color.red : .white.opacity(0.85))
        .help(name)
    }
}

private struct Gauge: View {
    let title: String
    let value: Double
    let text: String
    let color: Color
    let symbol: String
    var detail: String? = nil

    var body: some View {
        VStack(spacing: S(2)) {
            ZStack {
                Circle().stroke(color.opacity(0.18), lineWidth: S(3.5))
                Circle().trim(from: 0, to: min(1, max(0.001, value)))
                    .stroke(color, style: StrokeStyle(lineWidth: S(3.5), lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.6), value: value)
                Image(systemName: symbol).font(.system(size: S(10), weight: .semibold)).foregroundStyle(color)
            }
            .frame(width: S(28), height: S(28))
            Text(text).font(.system(size: S(9.5), weight: .semibold).monospacedDigit()).foregroundStyle(.white.opacity(0.85))
                .lineLimit(1).fixedSize()
            if let detail {
                Text(detail).font(.system(size: S(8), weight: .medium)).foregroundStyle(.white.opacity(0.5)).lineLimit(1).fixedSize()
            }
        }
        .frame(maxWidth: .infinity)
        .help(title)
    }
}
