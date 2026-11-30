import AppKit
import SwiftUI
import CoreAudio
import UniformTypeIdentifiers

// MARK: - Titre défilant

private struct WidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Texte qui défile horizontalement s'il est plus long que la place disponible (sinon statique).
struct MarqueeText: View {
    let text: String
    var size: CGFloat = 14
    var weight: Font.Weight = .semibold
    var color: Color = .white

    var body: some View {
        MarqueeContent(text: text, size: size, weight: weight, color: color)
            .id(text) // nouveau texte → animation reprise depuis le début
            .frame(height: size * 1.3)
    }
}

private struct MarqueeContent: View {
    let text: String
    let size: CGFloat
    let weight: Font.Weight
    let color: Color
    @StateObject private var textWidth = UIBox<CGFloat>(0)
    @StateObject private var running = UIBox(false)
    private let gap: CGFloat = 36

    var body: some View {
        GeometryReader { g in
            let overflow = textWidth.value > g.size.width + 1
            HStack(spacing: gap) {
                label.background(GeometryReader { tg in Color.clear.preference(key: WidthKey.self, value: tg.size.width) })
                if overflow { label }
            }
            .offset(x: overflow && running.value ? -(textWidth.value + gap) : 0)
            .animation(overflow && running.value
                       ? .linear(duration: Double(textWidth.value + gap) / 28).delay(1.8).repeatForever(autoreverses: false)
                       : .default, value: running.value)
            .frame(width: g.size.width, alignment: .leading)
            .clipped()
            .mask(
                HStack(spacing: S(0)) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: overflow ? 8 : 0)
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: overflow ? 12 : 0)
                }
            )
            .onPreferenceChange(WidthKey.self) { w in
                textWidth.value = w
                DispatchQueue.main.async { running.value = true }
            }
        }
    }

    private var label: some View {
        Text(text)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
    }
}

// MARK: - Barre de niveau réglable (volume…)

struct DragLevelBar: View {
    let value: Double
    let tint: Color
    let onChange: (Double) -> Void
    var onEnd: (Double) -> Void = { _ in }
    @StateObject private var drag = UIBox<Double?>(nil)

    var body: some View {
        GeometryReader { g in
            let v = drag.value ?? value
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18))
                Capsule().fill(tint).frame(width: max(5, g.size.width * v))
            }
            .frame(height: drag.value == nil ? 5 : 7)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { e in
                        let f = min(max(e.location.x / max(g.size.width, 1), 0), 1)
                        drag.value = f
                        onChange(f)
                    }
                    .onEnded { e in
                        let f = min(max(e.location.x / max(g.size.width, 1), 0), 1)
                        drag.value = nil
                        onEnd(f)
                    }
            )
            .animation(.easeOut(duration: 0.12), value: drag.value == nil)
        }
        .frame(height: S(14))
    }
}

// MARK: - Sections supplémentaires du lecteur

struct MediaExtrasView: View {
    let extra: MediaExtra
    @ObservedObject var media: MediaManager

    var body: some View {
        Group {
            switch extra {
            case .lyrics: LyricsView(media: media)
            case .queue: QueueView(media: media)
            case .sound: SoundView(media: media)
            case .playlists: PlaylistPickerView(media: media, link: SpicetifyLink.shared)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(S(10))
        .background(RoundedRectangle(cornerRadius: S(14), style: .continuous).fill(Color.white.opacity(0.06)))
    }
}

/// Paroles calées sur le son réellement entendu :
/// position du lecteur − latence de la sortie audio + décalage manuel. L'affichage se réveille
/// exactement au début de chaque ligne (pas de minuterie qui tourne entre deux lignes).
private struct LyricsView: View {
    @ObservedObject var media: MediaManager
    @ObservedObject var settings = AppSettings.shared

    var body: some View {
        Group {
            if let np = media.current {
                switch media.lyrics {
                case .synced(let lines):
                    let shift = settings.lyricsOffset - media.outputLatency
                    TimelineView(.explicit(Self.lineDates(lines, np: np, shift: shift))) { ctx in
                        let t = np.currentPosition(at: ctx.date) + shift + 0.02
                        let idx = lines.lastIndex(where: { $0.time <= t }) ?? -1
                        SyncedLines(lines: lines, index: idx)
                    }
                    .overlay(alignment: .topTrailing) { OffsetControl(settings: settings) }
                case .plain(let lines):
                    ScrollView(.vertical, showsIndicators: false) {
                        Text(lines.joined(separator: "\n"))
                            .font(.system(size: S(11)))
                            .foregroundStyle(.white.opacity(0.8))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                case .instrumental:
                    placeholder("music.note", L("Morceau instrumental"))
                case .notFound:
                    placeholder("text.badge.xmark", L("Paroles introuvables"))
                case nil:
                    if media.lyricsLoading { placeholder("ellipsis", L("Recherche des paroles…")) }
                    else { placeholder("text.quote", L("Paroles désactivées dans les réglages")) }
                }
            }
        }
        .onAppear { media.lyricsVisible = true }
        .onDisappear { media.lyricsVisible = false }
    }

    /// Instants (horloge réelle) où chaque prochaine ligne doit s'allumer.
    static func lineDates(_ lines: [LyricLine], np: NowPlaying, shift: Double) -> [Date] {
        let now = Date()
        guard np.isPlaying else { return [now] }
        let pos = np.currentPosition(at: now) + shift
        let upcoming = lines.lazy.filter { $0.time > pos }.prefix(40).map { now.addingTimeInterval($0.time - pos) }
        return [now] + upcoming
    }
}

/// Fenêtre de 4 lignes qui défile en douceur ; la ligne chantée s'allume.
private struct SyncedLines: View {
    let lines: [LyricLine]
    let index: Int
    private let lineHeight: CGFloat = 19

    var body: some View {
        let first = max(0, index - 1)
        let visible = Array(first..<min(lines.count, first + 4))
        VStack(alignment: .leading, spacing: S(0)) {
            ForEach(visible, id: \.self) { i in
                let isCurrent = i == index
                Text(lines[i].text.isEmpty ? "♪" : lines[i].text)
                    .font(.system(size: S(13), weight: .bold))
                    .foregroundStyle(.white.opacity(isCurrent ? 1 : (i < index ? 0.28 : 0.4)))
                    .shadow(color: .white.opacity(isCurrent ? 0.45 : 0), radius: isCurrent ? 6 : 0)
                    .scaleEffect(isCurrent ? 1 : 0.88, anchor: .leading)
                    .lineLimit(1)
                    .frame(height: lineHeight, alignment: .leading)
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                            removal: .move(edge: .top).combined(with: .opacity)))
            }
            Spacer(minLength: S(0))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        // Animation courte : la ligne s'allume pile au moment où elle est chantée.
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: index)
    }
}

/// Réglage fin du décalage (± 0,1 s), directement dans l'île.
private struct OffsetControl: View {
    @ObservedObject var settings: AppSettings
    var body: some View {
        HStack(spacing: S(3)) {
            StepButton(symbol: "minus", help: L("Paroles en retard sur le son ? Décaler plus tôt…")) {
                settings.lyricsOffset = max(-3, ((settings.lyricsOffset - 0.1) * 10).rounded() / 10)
            }
            Text(String(format: "%+.1f s", settings.lyricsOffset))
                .font(.system(size: S(9), weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: S(36))
            StepButton(symbol: "plus", help: L("Afficher les paroles plus tôt")) {
                settings.lyricsOffset = min(3, ((settings.lyricsOffset + 0.1) * 10).rounded() / 10)
            }
        }
        .opacity(0.85)
    }
}

private struct QueueView: View {
    @ObservedObject var media: MediaManager

    var body: some View {
        if media.upNext.isEmpty {
            placeholder("list.bullet", media.queueMessage ?? L("Chargement…"))
        } else {
            VStack(alignment: .leading, spacing: S(4)) {
                ForEach(Array(media.upNext.prefix(3).enumerated()), id: \.element.id) { i, item in
                    Button { media.skip(toQueueIndex: i) } label: {
                        HStack(spacing: S(8)) {
                            AsyncImage(url: item.imageURL) { img in img.resizable().aspectRatio(contentMode: .fill) }
                                placeholder: { Color.white.opacity(0.1) }
                                .frame(width: S(18), height: S(18))
                                .clipShape(RoundedRectangle(cornerRadius: S(4)))
                            Text(item.title).font(.system(size: S(11), weight: .semibold)).lineLimit(1)
                            Text(item.artist).font(.system(size: S(10))).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                            Spacer(minLength: S(0))
                            Image(systemName: "forward.end.fill").font(.system(size: S(8))).foregroundStyle(.white.opacity(0.4))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .help("Passer directement à ce titre")
                }
            }
        }
    }
}

private struct SoundView: View {
    @ObservedObject var media: MediaManager
    @StateObject private var outputs = UIBox<[AudioOutputDevice]>([])
    @StateObject private var currentID = UIBox<AudioDeviceID?>(nil)
    @StateObject private var softLevel = UIBox<Float>(SoftwareVolume.shared.level)

    var body: some View {
        VStack(alignment: .leading, spacing: S(6)) {
            AirPodsModeRow(airpods: AirPodsController.shared)
            if media.current?.source == .spotify, let vol = media.spotifyVolume {
                levelRow(symbol: "music.note", label: L("Spotify"), value: Double(vol) / 100, tint: .spotifyGreen) { f in
                    media.volumeDragging = true
                    media.setSpotifyVolume(Int((f * 100).rounded()))
                } end: { f in
                    media.setSpotifyVolume(Int((f * 100).rounded()))
                    media.volumeDragging = false
                }
            }
            if !SystemVolume.canSetVolume && AppSettings.shared.softwareVolumeForHDMI {
                levelRow(symbol: "tv", label: L("TV"), value: Double(softLevel.value), tint: .white) { f in
                    softLevel.value = Float(f)
                } end: { f in
                    SoftwareVolume.shared.setLevel(Float(f)) { _ in }
                }
            }
            HStack(spacing: S(6)) {
                AirPlayButton()
                    .frame(width: S(22), height: S(22))
                    .help("AirPlay : enceintes et TV")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: S(6)) {
                    ForEach(outputs.value) { d in
                        Button {
                            AudioOutputs.setDefault(d.id)
                            currentID.value = d.id
                        } label: {
                            HStack(spacing: S(4)) {
                                Image(systemName: d.symbol).font(.system(size: S(10), weight: .semibold))
                                Text(d.name).font(.system(size: S(10), weight: .semibold)).lineLimit(1)
                            }
                            .foregroundStyle(currentID.value == d.id ? .black : .white.opacity(0.8))
                            .padding(.horizontal, S(8)).padding(.vertical, S(4))
                            .background(Capsule().fill(currentID.value == d.id ? Color.white : Color.white.opacity(0.1)))
                        }
                        .buttonStyle(PressableStyle())
                    }
                }
            }
            }
        }
        .onAppear {
            outputs.value = AudioOutputs.list()
            currentID.value = AudioOutputs.defaultOutputID
            softLevel.value = SoftwareVolume.shared.level
        }
    }

    private func levelRow(symbol: String, label: String, value: Double, tint: Color,
                          change: @escaping (Double) -> Void, end: @escaping (Double) -> Void) -> some View {
        HStack(spacing: S(8)) {
            Image(systemName: symbol).font(.system(size: S(10), weight: .semibold)).frame(width: S(14))
            Text(label).font(.system(size: S(10), weight: .semibold)).foregroundStyle(.white.opacity(0.6)).frame(width: S(44), alignment: .leading)
            DragLevelBar(value: value, tint: tint, onChange: change, onEnd: end)
            Text("\(Int((value * 100).rounded()))").font(.system(size: S(10), weight: .semibold).monospacedDigit())
                .frame(width: S(24), alignment: .trailing)
        }
    }
}

private func placeholder(_ symbol: String, _ text: String) -> some View {
    HStack(spacing: S(8)) {
        Image(systemName: symbol).foregroundStyle(.white.opacity(0.4))
        Text(text).font(.system(size: S(11), weight: .medium)).foregroundStyle(.white.opacity(0.6))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// Bouton bascule des sections du lecteur (paroles, file, son).
struct ExtraToggle: View {
    let symbol: String
    let active: Bool
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: S(11), weight: .semibold))
                .foregroundStyle(active ? .black : .white.opacity(0.7))
                .frame(width: S(24), height: S(24))
                .background(Circle().fill(active ? Color.white : Color.white.opacity(0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .help(help)
    }
}

// MARK: - Étagère

struct ShelfPanel: View {
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var vm: IslandViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: S(8)) {
            HStack {
                Text(shelf.items.isEmpty ? L("Étagère") : "\(shelf.items.count) fichier\(shelf.items.count > 1 ? "s" : "")")
                    .font(.system(size: S(12), weight: .semibold))
                Spacer()
                if !shelf.items.isEmpty {
                    PillButton(title: L("AirDrop"), symbol: "airplayaudio", color: Color(red: 0.35, green: 0.65, blue: 1)) { shelf.airDrop() }
                    IconButton(symbol: "trash", size: S(11), color: .white.opacity(0.7), help: L("Vider l'étagère")) { shelf.clear() }
                }
            }
            if shelf.items.isEmpty {
                VStack(spacing: S(6)) {
                    Image(systemName: vm.dropTargeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                        .font(.system(size: S(22), weight: .semibold))
                        .foregroundStyle(.white.opacity(vm.dropTargeted ? 0.9 : 0.4))
                    Text("Glissez des fichiers sur l'île pour les garder ici")
                        .font(.system(size: S(11))).foregroundStyle(.white.opacity(0.55))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: S(14)).strokeBorder(Color.white.opacity(vm.dropTargeted ? 0.6 : 0.15),
                                                                            style: StrokeStyle(lineWidth: S(1.5), dash: [5, 4])))
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: S(10)) {
                        ForEach(shelf.items) { item in
                            ShelfTile(item: item, shelf: shelf)
                        }
                    }
                }
            }
        }
    }
}

private struct ShelfTile: View {
    let item: ShelfStore.Item
    @ObservedObject var shelf: ShelfStore

    var body: some View {
        VStack(spacing: S(3)) {
            Image(nsImage: item.icon).resizable().frame(width: S(40), height: S(40))
            Text(item.name).font(.system(size: S(9), weight: .medium)).lineLimit(2).multilineTextAlignment(.center)
                .frame(width: S(64))
        }
        .padding(S(4))
        .contentShape(Rectangle())
        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
        .onTapGesture(count: 2) { shelf.open(item) }
        .contextMenu {
            Button("Ouvrir") { shelf.open(item) }
            Button("Afficher dans le Finder") { shelf.reveal(item) }
            Button("Envoyer par AirDrop") { shelf.airDrop([item]) }
            Divider()
            Button("Retirer de l'étagère") { shelf.remove(item) }
        }
        .help("Glissez pour déposer ailleurs · double-clic pour ouvrir · clic droit pour plus d'options")
    }
}

// MARK: - Bannière « nouveau morceau »

struct TrackBannerView: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var media: MediaManager
    let title: String
    let artist: String

    var body: some View {
        HStack(spacing: S(10)) {
            ArtworkView(image: media.artwork, size: CGSize(width: S(30), height: S(30)), corner: S(7), badge: nil)
            VStack(alignment: .leading, spacing: S(1)) {
                MarqueeText(text: title, size: S(13), weight: .bold)
                Text(artist).font(.system(size: S(11))).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
            Spacer(minLength: S(4))
            EqualizerView(isPlaying: true, color: media.tint, height: S(14))
        }
        .padding(.top, vm.isNotch ? vm.compactHeight * 0.35 : 0)
    }
}


/// Choix d'une playlist pour y ajouter le titre en cours (via l'extension Spicetify).
private struct PlaylistPickerView: View {
    @ObservedObject var media: MediaManager
    @ObservedObject var link: SpicetifyLink

    var body: some View {
        if link.playlistsLoading && link.playlists.isEmpty {
            HStack(spacing: S(6)) {
                ProgressView().controlSize(.small)
                Text("Chargement des playlists…").font(.system(size: S(11), weight: .medium)).foregroundStyle(.white.opacity(0.6))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if link.playlists.isEmpty {
            Text("Aucune playlist modifiable trouvée.")
                .font(.system(size: S(11), weight: .medium)).foregroundStyle(.white.opacity(0.6))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: S(8)) {
                    ForEach(link.playlists) { p in
                        Button { media.addCurrent(toPlaylist: p) } label: {
                            VStack(spacing: S(4)) {
                                RemoteThumb(url: p.image, size: S(40))
                                Text(p.name)
                                    .font(.system(size: S(9.5), weight: .medium))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .lineLimit(1)
                                    .frame(width: S(56))
                            }
                        }
                        .buttonStyle(PressableStyle())
                        .help(L("Ajouter à « {0} »", p.name))
                    }
                }
            }
        }
    }
}

/// Petite image distante (pochette de playlist).
struct RemoteThumb: View {
    let url: URL?
    let size: CGFloat
    var body: some View {
        AsyncImage(url: url) { phase in
            if let img = phase.image {
                img.resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Color.white.opacity(0.1)
                    Image(systemName: "music.note.list").font(.system(size: size * 0.4)).foregroundStyle(.white.opacity(0.5))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: S(6), style: .continuous))
    }
}
