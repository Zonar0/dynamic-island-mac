import AppKit
import SwiftUI

extension Color {
    static let spotifyGreen = Color(red: 0.12, green: 0.84, blue: 0.38)
    static let youtubeRed = Color(red: 1.0, green: 0.0, blue: 0.2)
}

/// Remplace @State (macro absente des Command Line Tools sur ce SDK).
final class UIBox<T>: ObservableObject {
    @Published var value: T
    init(_ value: T) { self.value = value }
}

// MARK: - Formes

/// Encoche : bords supérieurs évasés (concaves) et coins inférieurs arrondis.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let rt = min(topRadius, w / 4, h / 2)
        let rb = max(0, min(bottomRadius, (w - 2 * rt) / 2, h - rt))
        var p = Path()
        p.move(to: CGPoint(x: S(0), y: S(0)))
        p.addQuadCurve(to: CGPoint(x: rt, y: rt), control: CGPoint(x: rt, y: S(0)))
        p.addLine(to: CGPoint(x: rt, y: h - rb))
        p.addQuadCurve(to: CGPoint(x: rt + rb, y: h), control: CGPoint(x: rt, y: h))
        p.addLine(to: CGPoint(x: w - rt - rb, y: h))
        p.addQuadCurve(to: CGPoint(x: w - rt, y: h - rb), control: CGPoint(x: w - rt, y: h))
        p.addLine(to: CGPoint(x: w - rt, y: rt))
        p.addQuadCurve(to: CGPoint(x: w, y: S(0)), control: CGPoint(x: w - rt, y: S(0)))
        p.closeSubpath()
        return p
    }
}

/// Silhouette unique pour les deux styles, ce qui permet un morphing continu encoche ↔ bulle :
/// - `flare` : évasement concave vers les bords en haut (encoche) ;
/// - `topCorner` : coins supérieurs arrondis convexes (bulle) ;
/// - `bottomCorner` : coins inférieurs.
struct IslandShape: Shape {
    var flare: CGFloat
    var topCorner: CGFloat
    var bottomCorner: CGFloat

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { AnimatablePair(AnimatablePair(flare, topCorner), bottomCorner) }
        set {
            flare = newValue.first.first
            topCorner = newValue.first.second
            bottomCorner = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        guard w > 0, h > 0 else { return Path() }
        let f = max(0, min(flare, w / 4, h / 2))
        let bodyW = w - 2 * f
        let tc = max(0, min(topCorner, bodyW / 2, h / 2))
        let bc = max(0, min(bottomCorner, bodyW / 2, h - f - tc))
        var p = Path()
        // Bord supérieur (de gauche à droite).
        p.move(to: CGPoint(x: tc, y: S(0)))
        p.addLine(to: CGPoint(x: w - tc, y: S(0)))
        // Coin haut-droit : évasement concave (f) et/ou arrondi convexe (tc) — même courbe, contrôle partagé.
        p.addQuadCurve(to: CGPoint(x: w - f, y: f + tc), control: CGPoint(x: w - f, y: S(0)))
        p.addLine(to: CGPoint(x: w - f, y: h - bc))
        p.addQuadCurve(to: CGPoint(x: w - f - bc, y: h), control: CGPoint(x: w - f, y: h))
        p.addLine(to: CGPoint(x: f + bc, y: h))
        p.addQuadCurve(to: CGPoint(x: f, y: h - bc), control: CGPoint(x: f, y: h))
        p.addLine(to: CGPoint(x: f, y: f + tc))
        p.addQuadCurve(to: CGPoint(x: tc, y: S(0)), control: CGPoint(x: f, y: S(0)))
        p.closeSubpath()
        return p
    }
}

// MARK: - Égaliseur animé (Core Animation)

/// Les barres sont animées par Core Animation dans le serveur de rendu : l'app ne se réveille
/// pas à chaque image (contrairement à un TimelineView), ce qui préserve la batterie.
struct EqualizerView: View {
    var isPlaying: Bool
    var color: Color
    var height: CGFloat
    var barCount = 4
    var barWidth: CGFloat = 3

    var body: some View {
        EqualizerBars(isPlaying: isPlaying, color: NSColor(color), barCount: barCount, barWidth: barWidth)
            .frame(width: CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barWidth * 0.75, height: height)
    }
}

private struct EqualizerBars: NSViewRepresentable {
    var isPlaying: Bool
    var color: NSColor
    var barCount: Int
    var barWidth: CGFloat

    func makeNSView(context: Context) -> EqualizerLayerView { EqualizerLayerView() }

    func updateNSView(_ view: EqualizerLayerView, context: Context) {
        view.configure(isPlaying: isPlaying, color: color, barCount: barCount, barWidth: barWidth)
    }
}

final class EqualizerLayerView: NSView {
    private var bars: [CALayer] = []
    private var isPlaying = false
    private var color: NSColor = .white
    private var barWidth: CGFloat = 3

    /// Niveaux réels du son (visualiseur) ; nil = animation simulée.
    private var live: [Float]?
    private var levelObserver: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        levelObserver = NotificationCenter.default.addObserver(forName: .audioLevels, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.applyLevels(note.object as? [Float]) }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { if let levelObserver { NotificationCenter.default.removeObserver(levelObserver) } }

    override var isFlipped: Bool { true }

    private func applyLevels(_ levels: [Float]?) {
        guard window != nil else { return }
        let wasLive = live != nil
        live = (isPlaying ? levels : nil)
        guard let live else {
            if wasLive { updateAnimations() }
            return
        }
        if !wasLive { bars.forEach { $0.removeAnimation(forKey: "eq") } }
        let h = bounds.height
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.07)
        for (i, bar) in bars.enumerated() {
            // Répartit les bandes sur les barres (ordre « graves au centre » pour un rendu plus vivant).
            let pos = bars.count > 1 ? Float(i) / Float(bars.count - 1) : 0
            let idx = min(live.count - 1, Int((pos * Float(live.count - 1)).rounded()))
            let v = CGFloat(live[idx])
            bar.bounds.size.height = minHeight + (h - minHeight) * v
        }
        CATransaction.commit()
    }

    func configure(isPlaying: Bool, color: NSColor, barCount: Int, barWidth: CGFloat) {
        guard let root = layer else { return }
        let rebuild = bars.count != barCount || self.barWidth != barWidth
        if rebuild {
            bars.forEach { $0.removeFromSuperlayer() }
            bars = (0..<barCount).map { _ in
                let l = CALayer()
                l.cornerRadius = barWidth / 2
                root.addSublayer(l)
                return l
            }
            self.barWidth = barWidth
        }
        if rebuild || color != self.color {
            self.color = color
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.4)
            bars.forEach { $0.backgroundColor = color.cgColor }
            CATransaction.commit()
        }
        layoutBars()
        if rebuild || isPlaying != self.isPlaying {
            self.isPlaying = isPlaying
            if !isPlaying { live = nil }
            updateAnimations()
        }
    }

    private var animatedHeight: CGFloat = -1

    override func layout() {
        super.layout()
        layoutBars()
        // On ne relance les animations que si la hauteur disponible a réellement changé.
        if abs(bounds.height - animatedHeight) > 0.5 { updateAnimations() }
    }

    private var minHeight: CGFloat { max(barWidth, bounds.height * 0.2) }

    private func layoutBars() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let spacing = barWidth * 0.75
        for (i, bar) in bars.enumerated() {
            let h = isPlaying ? bounds.height * 0.6 : minHeight
            bar.bounds = CGRect(x: S(0), y: S(0), width: barWidth, height: h)
            bar.position = CGPoint(x: CGFloat(i) * (barWidth + spacing) + barWidth / 2, y: bounds.midY)
        }
        CATransaction.commit()
    }

    private func updateAnimations() {
        let h = bounds.height
        guard h > 0 else { return }
        animatedHeight = h
        if live != nil && isPlaying { return }
        for (i, bar) in bars.enumerated() {
            bar.removeAnimation(forKey: "eq")
            if isPlaying {
                // Séquence pseudo-aléatoire propre à chaque barre, bouclée : rendu organique.
                var seed = UInt64(i + 1) &* 0x9E37_79B9_7F4A_7C15
                func rnd() -> CGFloat {
                    seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
                    return CGFloat(seed % 1000) / 1000
                }
                let count = 7
                var values: [CGFloat] = (0..<count).map { _ in self.minHeight + (h - self.minHeight) * (0.25 + 0.75 * rnd()) }
                values.append(values[0])
                let anim = CAKeyframeAnimation(keyPath: "bounds.size.height")
                anim.values = values
                anim.duration = 1.6 + Double(i) * 0.23
                anim.calculationMode = .cubic
                anim.repeatCount = .infinity
                anim.isRemovedOnCompletion = false
                anim.beginTime = CACurrentMediaTime() - Double(i) * 0.37
                bar.add(anim, forKey: "eq")
            } else {
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.3)
                bar.bounds.size.height = minHeight
                CATransaction.commit()
            }
        }
    }
}

// MARK: - Pochette / miniature

struct ArtworkView: View {
    var image: NSImage?
    var size: CGSize
    var corner: CGFloat
    var badge: NowPlaying.Source?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else {
                LinearGradient(colors: [Color(white: 0.25), Color(white: 0.12)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note")
                    .font(.system(size: min(size.width, size.height) * 0.42, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if let badge { SourceBadge(source: badge).offset(x: S(4), y: S(4)) }
        }
    }
}

struct SourceBadge: View {
    let source: NowPlaying.Source
    var body: some View {
        switch source {
        case .spotify:
            Image(systemName: "waveform")
                .font(.system(size: S(8), weight: .bold))
                .foregroundStyle(.black)
                .frame(width: S(17), height: S(17))
                .background(Circle().fill(Color.spotifyGreen))
                .overlay(Circle().stroke(.black, lineWidth: S(2)))
        case .youtube:
            Image(systemName: "play.fill")
                .font(.system(size: S(7), weight: .bold))
                .foregroundStyle(.white)
                .frame(width: S(19), height: S(14))
                .background(RoundedRectangle(cornerRadius: S(4)).fill(Color.youtubeRed))
                .overlay(RoundedRectangle(cornerRadius: S(4)).stroke(.black, lineWidth: S(2)))
        case .system(let bundleID, _, _):
            Image(nsImage: Self.icon(for: bundleID))
                .resizable()
                .frame(width: S(18), height: S(18))
                .shadow(color: .black.opacity(0.6), radius: S(1.5))
        }
    }

    @MainActor private static var icons: [String: NSImage] = [:]
    @MainActor static func icon(for bundleID: String) -> NSImage {
        if let i = icons[bundleID] { return i }
        let img: NSImage
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            img = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            img = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil) ?? NSImage()
        }
        icons[bundleID] = img
        return img
    }
}

// MARK: - Boutons

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 0.6), value: configuration.isPressed)
            // Retour haptique / son au moment de l'appui.
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed { Feedback.play(.tap) }
            }
    }
}

struct IconButton: View {
    let symbol: String
    var size: CGFloat = 14
    var color: Color = .white
    var help: String = ""
    let action: () -> Void
    @StateObject private var hovering = UIBox(false)

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(color)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size * 2.1, height: size * 2.1)
                .background(Circle().fill(.white.opacity(hovering.value ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering.value = $0 }
        .help(help)
    }
}

struct HeartButton: View {
    let liked: Bool?
    let enabled: Bool
    let action: () -> Void
    @StateObject private var bounce = UIBox(false)

    var body: some View {
        Button {
            action()
            withAnimation(.spring(response: 0.22, dampingFraction: 0.4)) { bounce.value = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { bounce.value = false }
            }
        } label: {
            Image(systemName: liked == true ? "heart.fill" : "heart")
                .font(.system(size: S(15), weight: .semibold))
                .foregroundStyle(liked == true ? Color.spotifyGreen : Color.white.opacity(enabled ? 0.85 : 0.35))
                .contentTransition(.symbolEffect(.replace))
                .scaleEffect(bounce.value ? 1.35 : 1)
                .frame(width: S(26), height: S(26))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(liked == true ? L("Retirer des Titres likés") : L("Ajouter aux Titres likés"))
    }
}

struct TabChip: View {
    let title: String
    let symbol: String
    let selected: Bool
    /// Onglets nombreux : seul l'onglet choisi affiche son nom.
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: S(4)) {
                Image(systemName: symbol).font(.system(size: S(10), weight: .semibold))
                if !compact || selected {
                    Text(title).font(.system(size: S(11), weight: .semibold))
                }
            }
            .foregroundStyle(selected ? .black : .white.opacity(0.75))
            .padding(.horizontal, S(9))
            .padding(.vertical, S(3))
            .background(Capsule().fill(selected ? Color.white : Color.white.opacity(0.1)))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
    }
}

struct PillButton: View {
    let title: String
    let symbol: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: S(5)) {
                Image(systemName: symbol).font(.system(size: S(11), weight: .bold))
                Text(title).font(.system(size: S(12), weight: .semibold))
            }
            .foregroundStyle(.black)
            .padding(.horizontal, S(12))
            .padding(.vertical, S(6))
            .background(Capsule().fill(color))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
    }
}

struct StepButton: View {
    let symbol: String
    var help: String = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: S(9), weight: .bold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: S(20), height: S(20))
                .background(Circle().fill(Color.white.opacity(0.12)))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .help(help)
    }
}

struct PresetChip: View {
    let minutes: Int
    let selected: Bool
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("\(minutes)")
                .font(.system(size: S(10), weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(selected ? .black : .white.opacity(0.75))
                .frame(minWidth: S(24))
                .padding(.vertical, S(3))
                .background(Capsule().fill(selected ? color : Color.white.opacity(0.1)))
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .help("\(minutes) minutes")
    }
}

// MARK: - Barre de progression média (cliquable pour avancer)

struct MediaProgressBar: View {
    let np: NowPlaying
    let tint: Color
    let onSeek: (Double) -> Void
    @StateObject private var drag = UIBox<Double?>(nil)
    private var dragFraction: Double? {
        get { drag.value }
        nonmutating set { drag.value = newValue }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { ctx in
            let pos = np.currentPosition(at: ctx.date)
            let frac = dragFraction ?? (np.duration > 0 ? min(1, pos / np.duration) : 0)
            HStack(spacing: S(8)) {
                Text(formatTime(dragFraction.map { $0 * np.duration } ?? pos))
                    .frame(width: S(34), alignment: .leading)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.18))
                        Capsule().fill(tint).frame(width: max(4, g.size.width * frac))
                    }
                    .frame(height: dragFraction == nil ? 4 : 6)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { v in dragFraction = min(max(v.location.x / max(g.size.width, 1), 0), 1) }
                            .onEnded { v in
                                let f = min(max(v.location.x / max(g.size.width, 1), 0), 1)
                                dragFraction = nil
                                onSeek(f)
                            }
                    )
                    .animation(.easeOut(duration: 0.15), value: dragFraction == nil)
                }
                .frame(height: S(12))
                Text(np.duration > 0 ? formatTime(np.duration) : "--:--")
                    .frame(width: S(34), alignment: .trailing)
            }
            .font(.system(size: S(10), weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.55))
        }
    }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let s = Int(seconds.rounded(.down))
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
    return String(format: "%d:%02d", s / 60, s % 60)
}
