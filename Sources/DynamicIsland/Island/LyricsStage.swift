import AppKit
import CoreImage
import SwiftUI

// MARK: - Boutons aléatoire / répétition

struct ShuffleButton: View {
    let mode: ShuffleMode?
    let action: () -> Void

    var body: some View {
        let m = mode ?? .off
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "shuffle")
                    .font(.system(size: S(13), weight: .bold))
                    .foregroundStyle(m == .off ? Color.white.opacity(0.45) : (m == .smart ? Color.spotifyGreen : .white))
                if m == .smart {
                    Image(systemName: "sparkle")
                        .font(.system(size: S(7), weight: .black))
                        .foregroundStyle(Color.spotifyGreen)
                        .offset(x: S(5), y: S(-4))
                }
            }
            .frame(width: S(26), height: S(26))
            .overlay(alignment: .bottom) { ModeDot(visible: m != .off, color: m == .smart ? .spotifyGreen : .white) }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .help(m.label + L(" — cliquer pour changer"))
        .animation(.easeOut(duration: 0.2), value: m)
    }
}

struct RepeatButton: View {
    let mode: RepeatMode?
    let action: () -> Void

    var body: some View {
        let m = mode ?? .off
        Button(action: action) {
            Image(systemName: m == .track ? "repeat.1" : "repeat")
                .font(.system(size: S(13), weight: .bold))
                .foregroundStyle(m == .off ? Color.white.opacity(0.45) : .white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: S(26), height: S(26))
                .overlay(alignment: .bottom) { ModeDot(visible: m != .off, color: .white) }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .help(m.label + L(" — cliquer pour changer"))
    }
}

private struct ModeDot: View {
    let visible: Bool
    let color: Color
    var body: some View {
        Circle().fill(color).frame(width: S(3.5), height: S(3.5))
            .opacity(visible ? 1 : 0)
            .offset(y: S(3))
    }
}

// MARK: - Paroles façon Apple Music

/// Fond : pochette très floutée et assombrie (calculée une seule fois par pochette).
struct BlurredArtworkBackground: View {
    let image: NSImage?
    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            }
            LinearGradient(colors: [.black.opacity(0.35), .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
        }
        .animation(.easeInOut(duration: 0.4), value: image)
    }
}

extension NSImage {
    /// Version floutée (petite, peu coûteuse) pour servir de fond aux paroles.
    func blurredForBackground() -> NSImage? {
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let input = CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: 160 / CGFloat(cg.width), y: 160 / CGFloat(cg.width)))
        let blurred = input.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 18])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.4, kCIInputBrightnessKey: -0.05])
            .cropped(to: input.extent)
        let ctx = CIContext(options: [.useSoftwareRenderer: false])
        guard let out = ctx.createCGImage(blurred, from: input.extent) else { return nil }
        return NSImage(cgImage: out, size: NSSize(width: out.width, height: out.height))
    }
}

/// Vue « paroles » grand format : en-tête pochette + titre, puis les paroles qui défilent,
/// le mot chanté s'allumant au fur et à mesure.
struct LyricsStage: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var media: MediaManager
    @ObservedObject var settings = AppSettings.shared

    var body: some View {
        if let np = media.current {
            VStack(alignment: .leading, spacing: S(10)) {
                HStack(spacing: S(12)) {
                    ArtworkView(image: media.artwork, size: CGSize(width: S(46), height: S(46)), corner: S(8), badge: nil)
                        .shadow(color: .black.opacity(0.4), radius: S(6), y: S(2))
                    VStack(alignment: .leading, spacing: S(1)) {
                        MarqueeText(text: np.title, size: S(16), weight: .bold)
                        MarqueeText(text: np.artist, size: S(13), weight: .medium, color: media.tint.opacity(0.95))
                    }
                    Spacer(minLength: S(4))
                    HStack(spacing: S(2)) {
                        if np.source == .spotify {
                            ShuffleButton(mode: media.shuffle) { media.cycleShuffle() }
                        }
                        IconButton(symbol: "backward.fill", size: S(14), help: L("Précédent")) { media.previous() }
                        IconButton(symbol: np.isPlaying ? "pause.fill" : "play.fill", size: S(17),
                                   help: np.isPlaying ? L("Pause") : L("Lecture")) { media.togglePlayPause() }
                        IconButton(symbol: "forward.fill", size: S(14), help: L("Suivant")) { media.next() }
                        RepeatButton(mode: media.repeatMode) { media.cycleRepeat() }
                    }
                    .fixedSize()
                    ExtraToggle(symbol: "quote.bubble.fill", active: true, help: L("Fermer les paroles")) {
                        withAnimation(IslandViewModel.spring) { vm.mediaExtra = nil }
                    }
                }
                LyricsBody(media: media, settings: settings, np: np)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .onAppear { media.lyricsVisible = true }
            .onDisappear { media.lyricsVisible = false }
        }
    }
}

private struct LyricsBody: View {
    @ObservedObject var media: MediaManager
    @ObservedObject var settings: AppSettings
    let np: NowPlaying

    var body: some View {
        switch media.lyrics {
        case .synced(let lines):
            let shift = settings.lyricsOffset - media.outputLatency
            // 24 images/s seulement pendant la lecture, et seulement quand les paroles sont affichées.
            TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !np.isPlaying)) { ctx in
                let t = np.currentPosition(at: ctx.date) + shift
                KaraokeLines(lines: lines, time: t)
            }
            .overlay(alignment: .bottomTrailing) { LyricsOffsetControl(settings: settings) }
        case .plain(let lines):
            ScrollView(.vertical, showsIndicators: false) {
                Text(lines.joined(separator: "\n"))
                    .font(.system(size: S(15), weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .instrumental:
            stageMessage("music.note", L("Morceau instrumental"))
        case .notFound:
            stageMessage("text.badge.xmark", L("Paroles introuvables pour ce titre"))
        case nil:
            stageMessage(media.lyricsLoading ? "ellipsis" : "text.quote",
                         media.lyricsLoading ? L("Recherche des paroles…") : L("Paroles désactivées dans les réglages"))
        }
    }

    private func stageMessage(_ symbol: String, _ text: String) -> some View {
        VStack(spacing: S(8)) {
            Image(systemName: symbol).font(.system(size: S(22), weight: .semibold))
            Text(text).font(.system(size: S(13), weight: .semibold))
        }
        .foregroundStyle(.white.opacity(0.6))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Lignes de paroles : ligne précédente estompée en haut, ligne chantée remplie mot à mot,
/// lignes suivantes de plus en plus floues ; défilement en douceur à chaque nouvelle ligne.
private struct KaraokeLines: View {
    let lines: [LyricLine]
    let time: Double

    var body: some View {
        let idx = lines.lastIndex(where: { $0.time <= time }) ?? -1
        let first = max(0, idx - 1)
        let visible = Array(first..<min(lines.count, first + 6))
        // Les lignes sont posées en surimpression : elles ne peuvent jamais agrandir l'île.
        Color.clear.overlay(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: S(12)) {
                if idx < 0 {
                    Text("♪ ♪ ♪").font(.system(size: S(22), weight: .bold)).foregroundStyle(.white.opacity(0.5))
                }
                ForEach(visible, id: \.self) { i in
                    let distance = i - idx
                    Text(attributed(i, current: i == idx))
                        .font(.system(size: S(21), weight: .bold))
                        .lineSpacing(S(1))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .blur(radius: i == idx ? 0 : (distance < 0 ? 1.0 : min(1.8, Double(distance) * 0.55)))
                        .opacity(distance < 0 ? 0.5 : 1)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: S(18))),
                                                removal: .opacity.combined(with: .offset(y: S(-24)))))
                }
            }
            // La ligne précédente est à moitié coupée en haut, comme sur Apple Music.
            .offset(y: idx > 0 ? S(-14) : 0)
        }
        .clipped()
        .mask(
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                   .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        )
        .animation(.spring(response: 0.55, dampingFraction: 0.86), value: idx)
    }

    /// Ligne chantée : chaque mot s'illumine progressivement (temps réparti selon la longueur des mots).
    private func attributed(_ i: Int, current: Bool) -> AttributedString {
        let text = lines[i].text.isEmpty ? "♪" : lines[i].text
        let dim = Color.white.opacity(0.38)
        guard current else {
            var a = AttributedString(text)
            a.foregroundColor = i < 0 ? dim : dim
            return a
        }
        let start = lines[i].time
        let next = i + 1 < lines.count ? lines[i + 1].time : start + 6
        let chars = Double(max(1, text.count))
        // Durée réellement chantée : souvent plus courte que l'écart entre deux lignes.
        let duration = max(0.6, min(next - start - 0.15, max(1.2, chars * 0.075)))
        let progress = min(1, max(0, (time - start) / duration))

        var result = AttributedString()
        let words = text.split(separator: " ", omittingEmptySubsequences: false)
        var consumed = 0.0
        for (n, w) in words.enumerated() {
            let word = String(w) + (n < words.count - 1 ? " " : "")
            let a0 = consumed / chars
            consumed += Double(word.count)
            let a1 = consumed / chars
            let fill = a1 > a0 ? min(1, max(0, (progress - a0) / (a1 - a0))) : 1
            var part = AttributedString(word)
            part.foregroundColor = Color.white.opacity(0.38 + 0.62 * fill)
            result += part
        }
        return result
    }
}

/// Réglage fin du décalage (± 0,1 s), dans un coin de la vue des paroles.
struct LyricsOffsetControl: View {
    @ObservedObject var settings: AppSettings
    var body: some View {
        HStack(spacing: S(3)) {
            StepButton(symbol: "minus", help: L("Paroles en avance sur le son : les retarder")) {
                settings.lyricsOffset = max(-3, ((settings.lyricsOffset - 0.1) * 10).rounded() / 10)
            }
            Text(String(format: "%+.1f s", settings.lyricsOffset))
                .font(.system(size: S(9), weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: S(36))
            StepButton(symbol: "plus", help: L("Paroles en retard sur le son : les avancer")) {
                settings.lyricsOffset = min(3, ((settings.lyricsOffset + 0.1) * 10).rounded() / 10)
            }
        }
        .padding(.horizontal, S(4)).padding(.vertical, S(2))
        .background(Capsule().fill(Color.black.opacity(0.35)))
    }
}
