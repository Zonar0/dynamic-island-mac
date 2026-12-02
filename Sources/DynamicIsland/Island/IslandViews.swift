import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Racine

struct IslandRootView: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var settings: AppSettings

    var body: some View {
        let g = vm.geometry
        let shape = IslandShape(flare: g.flare, topCorner: g.topCorner, bottomCorner: g.bottomCorner)
        VStack(alignment: vm.horizontalAlignment, spacing: S(0)) {
            IslandContentView(vm: vm, media: vm.media, pomodoro: vm.pomodoro, settings: settings)
                .frame(width: g.size.width, height: g.size.height)
                .background(vm.backgroundColor)
                .animation(.easeInOut(duration: 0.5), value: vm.backgroundColor)
                .clipShape(shape)
                .overlay {
                    shape.stroke(Color.white.opacity(vm.isNotch ? 0 : 0.08), lineWidth: S(1))
                }
                .shadow(color: .black.opacity(vm.isExpanded ? 0.45 : (vm.isNotch ? 0 : 0.25)),
                        radius: vm.isExpanded ? 16 : 6, y: vm.isExpanded ? 8 : 2)
                // Halo aux couleurs de la pochette, pendant la lecture.
                .background {
                    if settings.haloEnabled {
                        HaloView(color: vm.media.tint == .white ? Color(white: 0.9) : vm.media.tint,
                                 cornerRadius: g.bottomCorner, intensity: settings.haloIntensity,
                                 active: vm.media.current?.isPlaying == true && g.opacity > 0 && vm.hud == nil)
                    }
                }
                .contentShape(shape)
                .simultaneousGesture(TapGesture().onEnded {
                    if !vm.isExpanded { vm.expand() }
                })
                .modifier(IslandInteractions(vm: vm, settings: settings))
                .opacity(g.opacity)
                .scaleEffect(vm.isIdleHidden && !vm.isNotch ? 0.6 : 1, anchor: .top)
                .padding(.top, g.topOffset)
            Spacer(minLength: S(0))
        }
        .padding(.horizontal, vm.settings.islandPosition == .center ? 0 : IslandWindowController.edgeMargin)
        .frame(width: vm.canvasSize.width, height: vm.canvasSize.height,
               alignment: Alignment(horizontal: vm.horizontalAlignment, vertical: .top))
        // Une seule forme animée : taille, rayons, décalage et opacité se transforment ensemble.
        .animation(IslandViewModel.spring, value: g)
    }
}

/// Île mise à l'échelle de son écran (le contenu est conçu à l'échelle de base, puis agrandi / réduit).
struct ZoomedIslandRoot: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var settings: AppSettings

    var body: some View {
        // Le canevas (taille de base) est centré dans la fenêtre puis mis à l'échelle autour de son centre :
        // il remplit alors exactement la fenêtre, que l'écran soit plus grand ou plus petit.
        let c = vm.canvasSize
        IslandRootView(vm: vm, settings: settings)
            .scaleEffect(vm.zoom, anchor: .center)
            .frame(width: c.width * vm.zoom, height: c.height * vm.zoom)
    }
}

struct IslandContentView: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var media: MediaManager
    @ObservedObject var pomodoro: PomodoroTimer
    @ObservedObject var settings: AppSettings

    var body: some View {
        ZStack(alignment: .top) {
            if let hud = vm.hud {
                HUDView(vm: vm, hud: hud)
                    .transition(.opacity.animation(.easeInOut(duration: 0.18)))
            } else if vm.isExpanded {
                ExpandedView(vm: vm, media: media, pomodoro: pomodoro, settings: settings)
                    .transition(.asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.22).delay(0.08)),
                        removal: .opacity.animation(.easeIn(duration: 0.1))))
            } else {
                CompactView(vm: vm, media: media, pomodoro: pomodoro, settings: settings)
                    .transition(.opacity.animation(.easeInOut(duration: 0.18)))
            }
        }
        .foregroundStyle(.white)
    }
}

// MARK: - Compact

struct CompactView: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var media: MediaManager
    @ObservedObject var pomodoro: PomodoroTimer
    @ObservedObject var settings: AppSettings

    var body: some View {
        // Dimensions compactes figées : rien ne grossit pendant l'ouverture / la fermeture de l'île.
        let compact = vm.compactSize
        let h = compact.height
        let art = max(14, h - (vm.isNotch ? 7 : 9))
        HStack(spacing: S(8)) {
            if let np = media.current {
                ArtworkView(image: media.artwork, size: CGSize(width: art, height: art),
                            corner: vm.isNotch ? 5 : art / 2, badge: nil)
                    .id(np.id)
                    .transition(.scale.combined(with: .opacity))
            } else if pomodoro.isActive {
                Image(systemName: pomodoro.symbol)
                    .font(.system(size: h * 0.45, weight: .semibold))
                    .foregroundStyle(pomodoro.color)
            } else if vm.showsCharging {
                ChargingRing(power: PowerState.shared, diameter: max(16, h * 0.72))
                    .transition(.scale.combined(with: .opacity))
            }
            // Encoche matérielle : rien ne doit être dessiné dessous (le contenu reste dans les « oreilles »).
            Spacer(minLength: vm.fitsHardwareNotch ? vm.physicalNotchWidth + S(12) : S(4))
            // Rien en cours : petite animation au centre (invisible sous une encoche matérielle).
            if !vm.hasActivity && !vm.showsCharging && settings.idleAnimation != .none && !vm.fitsHardwareNotch {
                IdleAnimationView(style: settings.idleAnimation, height: h, color: settings.accentColor == .white ? Color(white: 0.85) : settings.accentColor)
                    .transition(.opacity)
                Spacer(minLength: S(4))
            }
            if pomodoro.isActive && (media.current == nil || settings.showTimerInCompact) {
                CompactTimerChip(pomodoro: pomodoro, fontSize: CompactTimerChip.fontSize)
            }
            if vm.showsCharging {
                ChargingBadge(power: PowerState.shared, style: vm.hasActivity ? .bolt : .battery, height: h)
                    .transition(.scale.combined(with: .opacity))
            }
            if !vm.liveActivities.isEmpty {
                LiveActivityIcons(items: vm.liveActivities, height: h)
                    .transition(.scale.combined(with: .opacity))
            }
            if let np = media.current, settings.showEqualizer {
                EqualizerView(isPlaying: np.isPlaying, color: media.tint, height: h * 0.5, barWidth: h > 28 ? 3 : 2.5)
            }
        }
        .padding(.horizontal, (vm.isNotch ? 6 + S(14) : h * 0.32) - (vm.isNotch ? 8 : 0))
        .frame(width: compact.width, height: h)
        .opacity(h > 4 ? 1 : 0)
    }
}

struct CompactTimerChip: View {
    /// Taille unique (île compacte et en-tête de l'île ouverte) : le temps ne change jamais d'échelle.
    static var fontSize: CGFloat { S(12) }
    @ObservedObject var pomodoro: PomodoroTimer
    let fontSize: CGFloat
    var body: some View {
        HStack(spacing: S(4)) {
            ZStack {
                Circle().stroke(pomodoro.phase.color.opacity(0.25), lineWidth: S(2))
                Circle().trim(from: 0, to: pomodoro.progress)
                    .stroke(pomodoro.phase.color, style: StrokeStyle(lineWidth: S(2), lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: fontSize, height: fontSize)
            StableTimeText(text: pomodoro.remainingText, fontSize: fontSize,
                           color: pomodoro.isRunning ? pomodoro.phase.color : .white.opacity(0.6))
        }
    }
}

/// Texte du chrono sans aucune animation héritée (évitait l'effet de « grossissement » à chaque seconde)
/// et à largeur fixe, pour que rien ne bouge autour quand les chiffres changent.
struct StableTimeText: View {
    let text: String
    let fontSize: CGFloat
    var weight: Font.Weight = .semibold
    var color: Color = .white

    var body: some View {
        Text(text)
            .font(.system(size: fontSize, weight: weight, design: .rounded).monospacedDigit())
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
            .contentTransition(.identity)
            .transaction { $0.animation = nil }
    }
}

// MARK: - Déployé

struct ExpandedView: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var media: MediaManager
    @ObservedObject var pomodoro: PomodoroTimer
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(spacing: vm.isNotch ? 6 : 10) {
            HStack(spacing: S(5)) {
                let many = settings.shelfEnabled && settings.systemTab
                TabChip(title: L("Média"), symbol: "music.note", selected: vm.tab == .media, compact: many) { vm.tab = .media }
                TabChip(title: L("Minuteur"), symbol: "timer", selected: vm.tab == .timer, compact: many) { vm.tab = .timer }
                if settings.shelfEnabled {
                    TabChip(title: L("Étagère"), symbol: "tray.full", selected: vm.tab == .shelf, compact: many) { vm.tab = .shelf }
                }
                if settings.systemTab {
                    TabChip(title: L("Système"), symbol: "cpu", selected: vm.tab == .system, compact: many) { vm.tab = .system }
                }
                Spacer(minLength: S(4))
                if pomodoro.isActive && vm.tab != .timer {
                    CompactTimerChip(pomodoro: pomodoro, fontSize: CompactTimerChip.fontSize)
                        .onTapGesture { vm.tab = .timer }
                }
                if vm.showsCharging {
                    ChargingBadge(power: PowerState.shared, style: .header, height: S(20))
                }
                AirPodsHeaderButton(vm: vm, airpods: AirPodsController.shared)
                IconButton(symbol: "gearshape.fill", size: S(11), color: .white.opacity(0.7), help: L("Réglages")) {
                    vm.openSettings(nil)
                }
            }
            // Sous une encoche matérielle, les onglets se placent en bas de la bande, juste sous l'encoche.
            .frame(height: vm.expandedHeaderHeight, alignment: vm.fitsHardwareNotch ? .bottom : .center)

            Group {
                switch vm.tab {
                case .media: MediaPanel(vm: vm, media: media, settings: settings)
                case .timer: PomodoroPanel(vm: vm, pomodoro: pomodoro, settings: settings)
                case .shelf: ShelfPanel(shelf: ShelfStore.shared, vm: vm)
                case .system: SystemPanel(vm: vm)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, vm.contentInset)
        .padding(.top, vm.isNotch ? 0 : S(12))
        .padding(.bottom, S(14))
        // Calé en haut : un éventuel dépassement part vers le bas (rogné), jamais vers le bord de l'écran.
        .frame(width: vm.size.width, height: vm.size.height, alignment: .top)
        .background {
            if vm.tab == .media && vm.mediaExtra == .lyrics && media.current != nil {
                BlurredArtworkBackground(image: media.blurredArtwork)
                    .transition(.opacity)
            }
        }
    }
}

struct MediaPanel: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var media: MediaManager
    @ObservedObject var settings: AppSettings
    @ObservedObject var airpods = AirPodsController.shared

    var body: some View {
        if media.current != nil, vm.mediaExtra == .lyrics {
            LyricsStage(vm: vm, media: media)
        } else if let np = media.current {
            VStack(spacing: S(10)) {
                HStack(spacing: S(14)) {
                    let artSize = np.isVideo ? CGSize(width: S(112), height: S(63)) : CGSize(width: S(76), height: S(76))
                    ArtworkView(image: media.artwork, size: artSize, corner: S(10), badge: media.canvasURL == nil ? np.source : nil)
                        .overlay {
                            if let canvas = media.canvasURL {
                                CanvasVideoView(url: canvas)
                                    .clipShape(RoundedRectangle(cornerRadius: S(10), style: .continuous))
                                    .allowsHitTesting(false)
                                    .transition(.opacity)
                            }
                        }
                        .onTapGesture { media.openSource() }
                        .help(L("Ouvrir {0}", np.sourceName))

                    VStack(alignment: .leading, spacing: S(6)) {
                        HStack(alignment: .center, spacing: S(6)) {
                            VStack(alignment: .leading, spacing: S(1)) {
                                MarqueeText(text: np.title, size: S(14), weight: .semibold)
                                MarqueeText(text: np.artist, size: S(12), weight: .regular, color: .white.opacity(0.6))
                            }
                            Spacer(minLength: S(4))
                            if np.source == .spotify {
                                HeartButton(liked: media.isLiked, enabled: np.canBeLiked) { media.toggleLike() }
                            }
                            if settings.showEqualizer {
                                EqualizerView(isPlaying: np.isPlaying, color: media.tint, height: S(16), barCount: 5)
                            }
                        }
                        if np.duration > 0 {
                            MediaProgressBar(np: np, tint: media.tint) { media.seek(toFraction: $0) }
                        } else if np.isVideo && media.youtubeJSBlocked {
                            Button { vm.openSettings(.media) } label: {
                                Label("Progression indisponible : autorisez JavaScript dans le navigateur", systemImage: "info.circle")
                                    .font(.system(size: S(10), weight: .medium))
                                    .foregroundStyle(.white.opacity(0.55))
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            .frame(height: S(12))
                            .help("Safari : Réglages › Avancées › « Afficher les fonctionnalités pour les développeurs web », puis menu Développement › « Autoriser JavaScript à partir des Apple Events ».")
                        } else {
                            Text("En direct")
                                .font(.system(size: S(10), weight: .semibold))
                                .foregroundStyle(.white.opacity(0.5))
                                .frame(height: S(12))
                        }
                        HStack(spacing: S(6)) {
                            if settings.lyricsEnabled {
                                ExtraToggle(symbol: "quote.bubble", active: vm.mediaExtra == .lyrics, help: L("Paroles")) { toggle(.lyrics) }
                            }
                            if np.source == .spotify {
                                ExtraToggle(symbol: "list.bullet", active: vm.mediaExtra == .queue, help: L("File d'attente")) { toggle(.queue) }
                            }
                            Spacer(minLength: S(2))
                            if np.source == .spotify {
                                ShuffleButton(mode: media.shuffle) { media.cycleShuffle() }
                            }
                            IconButton(symbol: "backward.fill", size: S(14), help: L("Précédent")) { media.previous() }
                            IconButton(symbol: np.isPlaying ? "pause.fill" : "play.fill", size: S(20),
                                       help: np.isPlaying ? L("Pause") : L("Lecture")) { media.togglePlayPause() }
                            IconButton(symbol: "forward.fill", size: S(14), help: L("Suivant")) { media.next() }
                            RepeatButton(mode: media.repeatMode) { media.cycleRepeat() }
                            Spacer(minLength: S(2))
                            ExtraToggle(symbol: airpods.deviceName.map(AirPodsModeRow.symbol(for:)) ?? "speaker.wave.2",
                                        active: vm.mediaExtra == .sound,
                                        help: airpods.deviceName == nil ? L("Volume et sortie audio") : L("AirPods (réduction du bruit, transparence…), volume et sortie audio")) { toggle(.sound) }
                        }
                        .frame(height: S(28))
                    }
                }
                if let extra = vm.mediaExtra, extra != .lyrics {
                    MediaExtrasView(extra: extra, media: media)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .top) {
                if let msg = media.likeMessage {
                    Text(msg)
                        .font(.system(size: S(10), weight: .medium))
                        .padding(.horizontal, S(8)).padding(.vertical, S(3))
                        .background(Capsule().fill(Color(white: 0.2)))
                        .offset(y: S(84))
                        .transition(.opacity)
                }
            }
        } else {
            EmptyMediaView(media: media, airpods: AirPodsController.shared)
        }
    }

    private func toggle(_ e: MediaExtra) {
        withAnimation(IslandViewModel.spring) { vm.mediaExtra = vm.mediaExtra == e ? nil : e }
        if vm.mediaExtra == .queue { media.refreshQueue() }
        if vm.mediaExtra == .playlists { SpicetifyLink.shared.loadPlaylists() }
        if vm.mediaExtra == .lyrics && media.lyrics == nil && !media.lyricsLoading { media.loadLyrics() }
    }
}

struct PomodoroPanel: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var pomodoro: PomodoroTimer
    @ObservedObject var settings: AppSettings

    var body: some View {
        let color = pomodoro.color
        VStack(alignment: .leading, spacing: S(8)) {
            // Mode : Pomodoro / Minuteur / Chrono
            HStack(spacing: S(5)) {
                ForEach(PomodoroTimer.Mode.allCases, id: \.self) { m in
                    ModeChip(mode: m, selected: pomodoro.mode == m, color: color, disabled: pomodoro.started && pomodoro.mode != m) {
                        pomodoro.setMode(m)
                    }
                }
                Spacer(minLength: S(0))
                if pomodoro.mode == .pomodoro {
                    let n = max(1, settings.sessionsBeforeLongBreak)
                    let done = pomodoro.completedWorkSessions % n
                    ForEach(0..<n, id: \.self) { i in
                        Circle().fill(i < done ? color : Color.white.opacity(0.2)).frame(width: S(6), height: S(6))
                    }
                    .help(L("{0} session(s) terminée(s)", pomodoro.completedWorkSessions))
                }
            }

            HStack(spacing: S(18)) {
                ZStack {
                    Circle().stroke(.white.opacity(0.12), lineWidth: S(6))
                    Circle()
                        .trim(from: 0, to: pomodoro.progress)
                        .stroke(color, style: StrokeStyle(lineWidth: S(6), lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.9), value: pomodoro.progress)
                    StableTimeText(text: pomodoro.remainingText, fontSize: pomodoro.remaining >= 3600 ? 15 : 19)
                }
                .frame(width: S(84), height: S(84))

                VStack(alignment: .leading, spacing: S(6)) {
                    Label(pomodoro.label, systemImage: pomodoro.symbol)
                        .font(.system(size: S(13), weight: .semibold))
                        .foregroundStyle(color)
                        .lineLimit(1)
                    if pomodoro.mode == .pomodoro {
                        TaskField(pomodoro: pomodoro, vm: vm)
                    }
                    if pomodoro.mode != .stopwatch {
                        HStack(spacing: S(4)) {
                            StepButton(symbol: "minus", help: pomodoro.started ? L("Retirer 1 min") : L("Raccourcir de 1 min")) {
                                pomodoro.adjust(minutes: -1)
                            }
                            StableTimeText(text: pomodoro.started ? L("± 1 min") : "\(pomodoro.phaseMinutes) min",
                                           fontSize: S(11), color: .white.opacity(0.85))
                                .frame(minWidth: S(44))
                            StepButton(symbol: "plus", help: pomodoro.started ? L("Ajouter 1 min") : L("Allonger de 1 min")) {
                                pomodoro.adjust(minutes: 1)
                            }
                            if !pomodoro.started {
                                Spacer(minLength: S(4))
                                ForEach(pomodoro.presets, id: \.self) { m in
                                    PresetChip(minutes: m, selected: pomodoro.phaseMinutes == m, color: color) {
                                        pomodoro.setPhaseMinutes(m)
                                    }
                                }
                            }
                        }
                    }
                    HStack(spacing: S(8)) {
                        PillButton(title: pomodoro.isRunning ? L("Pause") : (pomodoro.isActive ? L("Reprendre") : L("Démarrer")),
                                   symbol: pomodoro.isRunning ? "pause.fill" : "play.fill",
                                   color: color) { pomodoro.toggle() }
                        IconButton(symbol: "arrow.counterclockwise", size: S(12), color: .white.opacity(0.8),
                                   help: L("Réinitialiser")) { pomodoro.reset() }
                        if pomodoro.mode == .pomodoro {
                            IconButton(symbol: "forward.end.fill", size: S(12), color: .white.opacity(0.8),
                                       help: L("Passer à la phase suivante")) { pomodoro.skip() }
                        }
                    }
                }
                Spacer(minLength: S(0))
            }
        }
    }
}

private struct ModeChip: View {
    let mode: PomodoroTimer.Mode
    let selected: Bool
    let color: Color
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: S(3)) {
                Image(systemName: mode.symbol).font(.system(size: S(9), weight: .bold))
                Text(mode.label).font(.system(size: S(10), weight: .semibold))
            }
            .foregroundStyle(selected ? .black : .white.opacity(disabled ? 0.3 : 0.75))
            .padding(.horizontal, S(8)).padding(.vertical, S(3))
            .background(Capsule().fill(selected ? color : Color.white.opacity(0.08)))
        }
        .buttonStyle(PressableStyle())
        .disabled(disabled)
        .help(disabled ? L("Réinitialisez le minuteur pour changer de mode") : mode.label)
    }
}

/// Champ « tâche en cours » : l'île reste ouverte pendant la saisie.
private struct TaskField: View {
    @ObservedObject var pomodoro: PomodoroTimer
    @ObservedObject var vm: IslandViewModel

    var body: some View {
        HStack(spacing: S(5)) {
            Image(systemName: "pencil").font(.system(size: S(9), weight: .bold)).foregroundStyle(.white.opacity(0.5))
            TextField("", text: $pomodoro.taskName, prompt: Text("Sur quoi travaillez-vous ?").foregroundStyle(.white.opacity(0.35)))
                .textFieldStyle(.plain)
                .font(.system(size: S(11), weight: .medium))
                .foregroundStyle(.white)
                .onSubmit { vm.endEditing() }
        }
        .padding(.horizontal, S(7)).padding(.vertical, S(3))
        .background(RoundedRectangle(cornerRadius: S(6)).fill(Color.white.opacity(0.08)))
        .frame(maxWidth: S(230))
    }
}

// MARK: - HUD volume / luminosité / messages

struct HUDView: View {
    @ObservedObject var vm: IslandViewModel
    let hud: HUDContent

    var body: some View {
        Group {
            switch hud.kind {
            case .volume(let muted):
                bar(symbol: volumeSymbol(hud.value, muted: muted), value: muted ? 0 : hud.value, tint: .white)
            case .brightness:
                bar(symbol: hud.value < 0.5 ? "sun.min.fill" : "sun.max.fill", value: hud.value,
                    tint: Color(red: 1, green: 0.85, blue: 0.35))
            case let .track(title, artist):
                TrackBannerView(vm: vm, media: vm.media, title: title, artist: artist)
            case let .alert(a):
                AlertHUDView(vm: vm, alert: a)
                    .id(a.id)
            case let .message(title, subtitle, symbol, color):
                HStack(spacing: S(10)) {
                    Image(systemName: symbol)
                        .font(.system(size: S(18), weight: .semibold))
                        .foregroundStyle(color)
                    VStack(alignment: .leading, spacing: S(1)) {
                        Text(title).font(.system(size: S(13), weight: .bold))
                        Text(subtitle).font(.system(size: S(11))).foregroundStyle(.white.opacity(0.65))
                    }
                    Spacer(minLength: S(0))
                }
                .padding(.top, vm.hudContentTop)
            }
        }
        .padding(.horizontal, vm.contentInset)
        .frame(width: vm.size.width, height: vm.size.height)
    }

    private func bar(symbol: String, value: Double, tint: Color) -> some View {
        HStack(spacing: S(10)) {
            Image(systemName: symbol)
                .font(.system(size: S(12), weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: S(22))
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.2))
                    Capsule().fill(tint).frame(width: max(0, g.size.width * value))
                }
                .frame(height: S(6))
                .frame(maxHeight: .infinity)
            }
            .animation(.easeOut(duration: 0.15), value: value)
            Text("\(Int((value * 100).rounded()))")
                .font(.system(size: S(11), weight: .semibold).monospacedDigit())
                .frame(width: S(26), alignment: .trailing)
        }
        // Encoche matérielle : la barre s'affiche sous l'encoche, sinon son milieu serait caché.
        .padding(.top, vm.fitsHardwareNotch ? vm.hudContentTop : 0)
    }

    private func volumeSymbol(_ v: Double, muted: Bool) -> String {
        if muted || v <= 0.001 { return "speaker.slash.fill" }
        if v < 0.34 { return "speaker.wave.1.fill" }
        if v < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}

// MARK: - Indicateur de charge

/// Icône de charge : éclair seul (à côté d'une activité), batterie + pourcentage (île au repos) ou en-tête.
struct ChargingBadge: View {
    enum Style { case bolt, battery, header }
    static let green = Color(red: 0.3, green: 0.92, blue: 0.45)

    @ObservedObject var power: PowerState
    let style: Style
    let height: CGFloat

    var body: some View {
        switch style {
        case .bolt:
            ChargingRing(power: power, diameter: max(14, height * 0.6))
                .help(L("En charge · {0} %", power.level))
        case .battery, .header:
            let fontSize: CGFloat = style == .header ? 10 : max(10, height * 0.38)
            HStack(spacing: S(4)) {
                StableTimeText(text: "\(power.level) %", fontSize: fontSize, color: style == .header ? .white.opacity(0.75) : .white)
                BatteryGlyph(level: power.level, charging: power.charging || power.onAC,
                             width: fontSize * 2.3, height: fontSize * 1.1)
            }
            .help(power.charging ? L("En charge · {0} %", power.level) : L("Branché · {0} %", power.level))
        }
    }
}

/// Pile dessinée (remplissage = niveau) avec un éclair, comme dans la barre d'état de l'iPhone.
private struct BatteryGlyph: View {
    let level: Int
    let charging: Bool
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        HStack(spacing: S(1)) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height * 0.28, style: .continuous)
                    .stroke(Color.white.opacity(0.45), lineWidth: S(1))
                RoundedRectangle(cornerRadius: height * 0.18, style: .continuous)
                    .fill(ChargingBadge.green)
                    .frame(width: max(2, (width - 3) * CGFloat(min(100, max(0, level))) / 100))
                    .padding(S(1.5))
                if charging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: height * 0.75, weight: .black))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: S(1))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(width: width, height: height)
            RoundedRectangle(cornerRadius: S(1))
                .fill(Color.white.opacity(0.45))
                .frame(width: S(1.5), height: height * 0.4)
        }
    }
}

/// Raccourci vers les modes des AirPods dans l'en-tête de l'île ouverte.
struct AirPodsHeaderButton: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var airpods: AirPodsController

    var body: some View {
        if let name = airpods.deviceName {
            Button {
                withAnimation(IslandViewModel.spring) {
                    vm.tab = .media
                    vm.mediaExtra = vm.mediaExtra == .sound ? nil : .sound
                }
            } label: {
                HStack(spacing: S(3)) {
                    Image(systemName: AirPodsModeRow.symbol(for: name)).font(.system(size: S(11), weight: .semibold))
                    if let m = airpods.mode {
                        Image(systemName: m.symbol).font(.system(size: S(9), weight: .bold)).foregroundStyle(m.color)
                    }
                }
                .foregroundStyle(.white.opacity(0.8))
                .padding(.horizontal, S(6)).padding(.vertical, S(3))
                .background(Capsule().fill(Color.white.opacity(vm.mediaExtra == .sound ? 0.25 : 0.1)))
            }
            .buttonStyle(PressableStyle())
            .help(L("{0} : réduction du bruit, transparence…", name))
        }
    }
}

/// Éclair entouré d'un anneau qui se remplit avec le niveau de la batterie pendant la charge.
struct ChargingRing: View {
    @ObservedObject var power: PowerState
    let diameter: CGFloat

    var body: some View {
        let line = max(1.8, diameter * 0.11)
        ZStack {
            Circle().stroke(ChargingBadge.green.opacity(0.22), lineWidth: line)
            Circle()
                .trim(from: 0, to: CGFloat(min(100, max(0, power.level))) / 100)
                .stroke(ChargingBadge.green, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.8), value: power.level)
            Image(systemName: "bolt.fill")
                .font(.system(size: diameter * 0.5, weight: .bold))
                .foregroundStyle(ChargingBadge.green)
        }
        .frame(width: diameter, height: diameter)
        .help(power.charging ? L("En charge · {0} %", power.level) : L("Branché · {0} %", power.level))
    }
}


/// Menu du clic droit sur l'île.
struct IslandContextMenu: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var media: MediaManager
    @ObservedObject var pomodoro: PomodoroTimer
    @ObservedObject var settings: AppSettings

    var body: some View {
        if let np = media.current {
            Section(np.title) {
                Button(np.isPlaying ? L("Pause") : L("Lecture")) { media.togglePlayPause() }
                Button("Titre suivant") { media.next() }
                Button("Titre précédent") { media.previous() }
                if np.canBeLiked {
                    Button(media.isLiked == true ? L("Retirer des titres likés") : L("Ajouter aux titres likés")) { media.toggleLike() }
                }
                Button(L("Ouvrir {0}", np.sourceName)) { media.openSource() }
            }
        }
        Section("Minuteur") {
            if pomodoro.isActive {
                Button(pomodoro.isRunning ? L("Mettre en pause") : L("Reprendre")) { pomodoro.toggle() }
                Button("Arrêter") { pomodoro.reset() }
            } else {
                Button("Démarrer un Pomodoro") { pomodoro.setMode(.pomodoro); pomodoro.toggle() }
            }
        }
        Section {
            Picker("Style", selection: $settings.style) {
                ForEach(IslandStyle.allCases) { Text($0.label).tag($0) }
            }
            Picker(L("Taille sur « {0} »", vm.screenName), selection: Binding(
                get: { settings.screenPresets[vm.screenName] ?? "auto" },
                set: { id in
                    if id == "auto" { settings.screenPresets.removeValue(forKey: vm.screenName) }
                    else { settings.screenPresets[vm.screenName] = id }
                })) {
                Text("Automatique (selon les réglages)").tag("auto")
                Divider()
                ForEach(settings.sizePresets) { Text($0.name).tag($0.id) }
            }
            Picker("Position", selection: $settings.islandPosition) {
                ForEach(IslandPosition.allCases) { Text($0.label).tag($0) }
            }
            Picker("Thème", selection: $settings.islandTheme) {
                ForEach(IslandTheme.allCases) { Text($0.label).tag($0) }
            }
        }
        Section {
            Button("Réglages…") { vm.openSettings(nil) }
            Button("Quitter Dynamic Island") { NSApp.terminate(nil) }
        }
    }
}


/// Rien en lecture : une ligne compacte (icône, texte, bouton), puis les modes des AirPods s'ils sont la sortie audio.
private struct EmptyMediaView: View {
    @ObservedObject var media: MediaManager
    @ObservedObject var airpods: AirPodsController

    var body: some View {
        VStack(spacing: S(10)) {
            HStack(spacing: S(10)) {
                Image(systemName: "music.note.list")
                    .font(.system(size: S(16), weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(width: S(36), height: S(36))
                    .background(RoundedRectangle(cornerRadius: S(9), style: .continuous).fill(Color.white.opacity(0.08)))
                VStack(alignment: .leading, spacing: S(1)) {
                    Text("Rien en lecture")
                        .font(.system(size: S(13), weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Text("Lancez de la musique ou une vidéo")
                        .font(.system(size: S(10.5)))
                        .foregroundStyle(.white.opacity(0.45))
                }
                Spacer(minLength: S(6))
                PillButton(title: L("Ouvrir Spotify"), symbol: "music.note", color: .spotifyGreen) { media.launchSpotify() }
            }
            if airpods.isAvailable {
                AirPodsModeRow(airpods: airpods)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(maxHeight: .infinity, alignment: .center)
    }
}


/// Menu clic droit et dépôt de fichiers (désactivés pour les images de documentation, que le rendu hors écran ne sait pas dessiner).
private struct IslandInteractions: ViewModifier {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var settings: AppSettings

    func body(content: Content) -> some View {
        if vm.isSnapshot {
            content
        } else {
            content
                .contextMenu { IslandContextMenu(vm: vm, media: vm.media, pomodoro: vm.pomodoro, settings: settings) }
                .onDrop(of: [.fileURL], isTargeted: Binding(get: { vm.dropTargeted }, set: { vm.setDropTargeted($0) })) { providers in
                    guard settings.shelfEnabled else { return false }
                    ShelfStore.loadURLs(from: providers) { urls in ShelfStore.shared.add(urls) }
                    return true
                }
        }
    }
}
