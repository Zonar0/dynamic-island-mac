import AppKit
import SwiftUI

extension SettingsTab {
    var title: String {
        switch self {
        case .general: return L("Général")
        case .media: return L("Média")
        case .timer: return L("Minuteur")
        case .stats: return L("Statistiques")
        case .notifications: return L("Notifications")
        case .hud: return L("Son et luminosité")
        case .journal: return L("Journal")
        case .about: return L("À propos")
        }
    }
    var subtitle: String {
        switch self {
        case .general: return L("Style, apparence, taille de l'île et comportement")
        case .media: return L("Spotify, YouTube, autres apps, paroles et égaliseur")
        case .timer: return L("Pomodoro, minuteur, chronomètre et Concentration")
        case .stats: return L("Concentration et temps d'écoute")
        case .notifications: return L("Alertes, activités en direct et notifications des apps")
        case .hud: return L("Volume et luminosité dans l'île, écran externe")
        case .journal: return L("Plantages, blocages et journal de débogage")
        case .about: return L("Version et informations")
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .media: return "music.note"
        case .timer: return "timer"
        case .stats: return "chart.bar.fill"
        case .notifications: return "bell.badge.fill"
        case .hud: return "speaker.wave.2.fill"
        case .journal: return "stethoscope"
        case .about: return "info.circle.fill"
        }
    }
    var tint: Color {
        switch self {
        case .general: return Color(white: 0.55)
        case .media: return Color(red: 0.98, green: 0.24, blue: 0.38)
        case .timer: return .orange
        case .stats: return Color(red: 0.2, green: 0.75, blue: 0.45)
        case .notifications: return Color(red: 0.95, green: 0.27, blue: 0.27)
        case .hud: return Color(red: 0.25, green: 0.5, blue: 1)
        case .journal: return Color(red: 0.4, green: 0.45, blue: 0.5)
        case .about: return Color(red: 0.45, green: 0.4, blue: 0.95)
        }
    }
}

/// Icône carrée colorée, comme dans les Réglages Système.
struct SettingsIcon: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 22
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(LinearGradient(colors: [tint.opacity(0.85), tint], startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.52, weight: .semibold)).foregroundStyle(.white))
            .shadow(color: .black.opacity(0.15), radius: 0.5, y: 0.5)
    }
}

/// Titre de section qui sert d'ancre à la recherche (défilement + surlignage).
struct SectionHeader: View {
    let title: String
    @EnvironmentObject var nav: SettingsNavigation
    var body: some View {
        let on = nav.highlighted == title
        Text(L(title))
            .padding(.horizontal, on ? 6 : 0).padding(.vertical, on ? 2 : 0)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(on ? 0.25 : 0)))
            .animation(.easeInOut(duration: 0.3), value: on)
            .id(title)
    }
}

/// Fond translucide de la barre latérale.
private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .sidebar
        v.blendingMode = .behindWindow
        v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var api: SpotifyAPI
    @ObservedObject var media: MediaManager
    @ObservedObject var nav: SettingsNavigation
    let keysActive: () -> Bool

    private let groups: [(String, [SettingsTab])] = [
        (L("L'île"), [.general, .media, .timer]),
        (L("Alertes"), [.notifications, .hud]),
        ("", [.stats, .journal, .about]),
    ]

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 230)
                .background(SidebarMaterial().ignoresSafeArea())
            Divider().ignoresSafeArea()
            VStack(spacing: 0) {
                header
                ScrollViewReader { proxy in
                    page
                        .scrollContentBackground(.hidden)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .environmentObject(nav)
                        .onChange(of: nav.target) { _, t in
                            guard let t else { return }
                            withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(t, anchor: .top) }
                            nav.target = nil
                        }
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 860, idealWidth: 900, minHeight: 600, idealHeight: 680)
    }

    // MARK: Barre latérale

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            IslandPreviewCard(settings: settings, media: media)
                .padding(.horizontal, 14)
                .padding(.top, 38)
                .padding(.bottom, 14)
            SearchField(text: $nav.searchQuery)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            if !nav.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                SearchResults(query: nav.searchQuery) { entry in
                    nav.selection = entry.tab
                    nav.searchQuery = ""
                    // Laisse la page s'afficher, puis défile jusqu'à la section et la surligne.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        nav.target = entry.section
                        nav.highlighted = entry.section
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                        if nav.highlighted == entry.section { nav.highlighted = nil }
                    }
                }
            } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(groups, id: \.0) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            if !group.0.isEmpty {
                                Text(group.0).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 10).padding(.bottom, 3)
                            }
                            ForEach(group.1) { tab in sidebarRow(tab) }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
            }
            Spacer(minLength: 0)
            Text(L("Version {0}", Bundle.main.object(forInfoDictionaryKey: L("CFBundleShortVersionString")) as? String ?? ""))
                .font(.system(size: 10)).foregroundStyle(.tertiary)
                .padding(.horizontal, 20).padding(.bottom, 12)
        }
    }

    private func sidebarRow(_ tab: SettingsTab) -> some View {
        let selected = nav.selection == tab
        return Button {
            withAnimation(.easeInOut(duration: 0.15)) { nav.selection = tab }
        } label: {
            HStack(spacing: 9) {
                SettingsIcon(symbol: tab.symbol, tint: tab.tint, size: 22)
                Text(tab.title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.white : Color.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected ? Color.accentColor : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Page

    private var header: some View {
        HStack(spacing: 14) {
            SettingsIcon(symbol: nav.selection.symbol, tint: nav.selection.tint, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(nav.selection.title).font(.system(size: 22, weight: .bold))
                Text(nav.selection.subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 28)
        .padding(.top, 34)
        .padding(.bottom, 6)
    }

    @ViewBuilder private var page: some View {
        switch nav.selection {
        case .general: GeneralSettings(settings: settings)
        case .media: MediaSettings(settings: settings, api: api, media: media)
        case .timer: TimerSettings(settings: settings)
        case .stats: StatsSettings(stats: StatsStore.shared)
        case .notifications: NotificationSettings(settings: settings, calendar: CalendarMonitor.shared)
        case .hud: HUDSettings(settings: settings, keysActive: keysActive)
        case .journal: JournalSettings(settings: settings, journal: CrashJournal.shared)
        case .about: AboutSettings()
        }
    }
}

/// Champ de recherche de la barre latérale (⌘F).
private struct SearchField: View {
    @Binding var text: String
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
            TextField("Rechercher", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.accentColor.opacity(focused ? 0.6 : 0), lineWidth: 1.5))
        .background(Button("") { focused = true }.keyboardShortcut("f", modifiers: .command).opacity(0))
    }
}

/// Résultats de recherche : options et sections correspondantes, avec leur page.
private struct SearchResults: View {
    let query: String
    let onSelect: (SettingsIndex.Entry) -> Void

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
    }

    private var results: [SettingsIndex.Entry] {
        let words = Self.fold(query).split(separator: " ").map(String.init).filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        let scored = SettingsIndex.entries.compactMap { e -> (SettingsIndex.Entry, Int)? in
            // Recherche dans la langue du Mac et en français (mots-clés).
            let hay = Self.fold([L(e.label), L(e.section), e.label, e.section, e.tab.title, L(SettingsIndex.keywords[e.section] ?? "")]
                .joined(separator: " "))
            guard words.allSatisfy({ hay.contains($0) }) else { return nil }
            let label = Self.fold(L(e.label))
            var score = 0
            if label.hasPrefix(words[0]) { score += 3 }
            if words.allSatisfy({ label.contains($0) }) { score += 2 }
            if e.isSection { score += 1 }
            return (e, score)
        }
        return scored.sorted { $0.1 > $1.1 }.prefix(40).map(\.0)
    }

    var body: some View {
        let r = results
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if r.isEmpty {
                    Text("Aucun résultat").font(.system(size: 12)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.top, 20)
                }
                ForEach(r) { e in
                    Button { onSelect(e) } label: {
                        HStack(alignment: .top, spacing: 9) {
                            SettingsIcon(symbol: e.tab.symbol, tint: e.tab.tint, size: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(L(e.label)).font(.system(size: 12, weight: e.isSection ? .semibold : .regular))
                                    .lineLimit(2).multilineTextAlignment(.leading)
                                Text(e.isSection ? e.tab.title : "\(e.tab.title) › \(L(e.section))")
                                    .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 7).padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SearchRowStyle())
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
    }
}

private struct SearchRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(configuration.isPressed ? 0.12 : 0)))
    }
}

/// Aperçu vivant de l'île en haut de la barre latérale (style, thème, titre en cours).
private struct IslandPreviewCard: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var media: MediaManager

    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.36, green: 0.42, blue: 0.95), Color(red: 0.7, green: 0.36, blue: 0.9)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            island
                .padding(.top, settings.style == .notch ? 0 : 8)
        }
        .frame(height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.white.opacity(0.15)))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
    }

    private var background: Color {
        switch settings.islandTheme {
        case .black, .artwork: return .black
        case .graphite: return Color(red: 0.13, green: 0.13, blue: 0.14)
        case .midnight: return Color(red: 0.05, green: 0.07, blue: 0.17)
        case .custom: return Color(hex: settings.themeColorHex) ?? .black
        }
    }

    private var island: some View {
        let notch = settings.style == .notch
        let shape = UnevenRoundedRectangle(topLeadingRadius: notch ? 0 : 15, bottomLeadingRadius: 15,
                                           bottomTrailingRadius: 15, topTrailingRadius: notch ? 0 : 15, style: .continuous)
        return HStack(spacing: 7) {
            if let art = media.artwork {
                Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 20, height: 20).clipShape(RoundedRectangle(cornerRadius: notch ? 4 : 10))
            } else {
                Image(systemName: "music.note").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.7))
                    .frame(width: 20, height: 20)
            }
            if let np = media.current {
                Text(np.title).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            } else {
                Text("Dynamic Island").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
            }
            Spacer(minLength: 2)
            EqualizerView(isPlaying: media.current?.isPlaying ?? false, color: media.tint, height: 11, barCount: 4, barWidth: 2)
        }
        .padding(.horizontal, 10)
        .frame(width: 180, height: 32)
        .background(background, in: shape)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: settings.style)
    }
}

// MARK: - Général

private struct GeneralSettings: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section(header: SectionHeader(title: "Style du Dynamic Island")) {
                HStack(spacing: 16) {
                    ForEach(IslandStyle.allCases) { style in
                        StylePreviewCard(style: style, selected: settings.style == style) {
                            settings.style = style
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                Text(settings.style.detail).font(.callout).foregroundStyle(.secondary)
                if settings.style == .bubble {
                    LabeledContent("Distance du haut de l'écran") {
                        HStack {
                            Slider(value: $settings.bubbleTopOffset, in: 0...40, step: 1)
                            Text("\(Int(settings.bubbleTopOffset)) pt").monospacedDigit().frame(width: 44)
                        }
                    }
                }
            }
            Section(header: SectionHeader(title: "Apparence")) {
                Picker("Thème", selection: $settings.islandTheme) {
                    ForEach(IslandTheme.allCases) { Text($0.label).tag($0) }
                }
                if settings.islandTheme == .custom {
                    ColorPicker("Couleur de l'île", selection: Binding(
                        get: { Color(hex: settings.themeColorHex) ?? .black },
                        set: { settings.themeColorHex = $0.hexString }), supportsOpacity: false)
                }
                if settings.islandTheme == .artwork {
                    Text("L'île ouverte prend une teinte sombre de la pochette en cours.").font(.caption).foregroundStyle(.secondary)
                }
                Picker("Position", selection: $settings.islandPosition) {
                    ForEach(IslandPosition.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Onglet « Système » (CPU, mémoire, température, réseau, batteries)", isOn: $settings.systemTab)
                Toggle("Halo lumineux aux couleurs de la pochette (pendant la lecture)", isOn: $settings.haloEnabled)
                if settings.haloEnabled {
                    LabeledContent("Intensité du halo") {
                        Slider(value: $settings.haloIntensity, in: 0.2...1)
                    }
                    Text(settings.liveVisualizer ? L("Le halo pulse au rythme de la musique.") : L("Activez « Égaliseur synchronisé sur le son réel » (Média) pour que le halo pulse au rythme de la musique ; sinon il respire doucement."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker("Animation au repos", selection: $settings.idleAnimation) {
                    ForEach(IdleAnimation.allCases) { Text($0.label).tag($0) }
                }
                if settings.hideWhenIdle && settings.idleAnimation != .none {
                    Text("L'île est masquée quand rien n'est en cours : désactivez « Masquer l'île quand rien n'est en cours » pour voir l'animation.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Section(header: SectionHeader(title: "Retours")) {
                Toggle("Retour haptique sur le trackpad", isOn: $settings.haptics)
                Toggle("Sons d'interface", isOn: $settings.uiSounds)
                if settings.uiSounds {
                    Picker("Son", selection: $settings.uiSoundName) {
                        ForEach(Feedback.soundNames, id: \.self) { Text($0).tag($0) }
                    }
                    LabeledContent("Volume") {
                        HStack {
                            Slider(value: $settings.uiSoundVolume, in: 0.05...1)
                            Button("Tester") { Feedback.sound(settings.uiSoundName, volume: Float(settings.uiSoundVolume)) }
                        }
                    }
                }
                Text("Le retour haptique se ressent quand un doigt est posé sur un trackpad Force Touch.").font(.caption).foregroundStyle(.secondary)
            }
            Section(header: SectionHeader(title: "Comportement")) {
                Toggle("Ouvrir au survol de la souris", isOn: $settings.expandOnHover)
                Text(settings.expandOnHover ? L("Sinon : un clic sur l'île l'ouvre.") : L("Cliquez sur l'île pour l'ouvrir."))
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Masquer quand une app est en plein écran (vidéo, app…)", isOn: $settings.hideInFullscreen)
                Toggle("Masquer l'île quand rien n'est en cours", isOn: $settings.hideWhenIdle)
                Picker("Écran", selection: $settings.screenChoice) {
                    ForEach(ScreenChoice.allCases) { Text($0.label).tag($0) }
                }
            }
            Section(header: SectionHeader(title: "Taille de l'île")) {
                Picker("Dimensions", selection: $settings.islandSizeMode) {
                    ForEach(IslandSizeMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if settings.islandSizeMode == .auto {
                    let screen = NSScreen.screens.first
                    Text("L'île s'adapte à l'écran utilisé (largeur et hauteur)\(screen.map { " : actuellement \(Int($0.frame.width)) × \(Int($0.frame.height)) pt → \(String(format: "%.0f", IslandMetrics.autoScale(for: $0) * 100)) %" } ?? ""). Elle se recalcule quand vous changez d'écran, de résolution ou branchez un iPad.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    LabeledContent("Largeur") {
                        HStack {
                            Slider(value: $settings.islandWidthScale, in: 0.6...1.6, step: 0.05)
                            Text("\(Int((settings.islandWidthScale * 100).rounded())) %").monospacedDigit().frame(width: 48)
                        }
                    }
                    LabeledContent("Hauteur") {
                        HStack {
                            Slider(value: $settings.islandScale, in: 0.6...1.6, step: 0.05)
                            Text("\(Int((settings.islandScale * 100).rounded())) %").monospacedDigit().frame(width: 48)
                        }
                    }
                    Text("La hauteur règle aussi la taille du texte et des boutons. La largeur s'applique à l'île compacte et aux notifications ; ouverte, l'île ne descend pas sous la largeur de son contenu (baissez la hauteur pour la réduire aussi).")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        Button("Reprendre les valeurs automatiques") {
                            if let s = NSScreen.screens.first {
                                let a = Double(IslandMetrics.autoScale(for: s))
                                settings.islandScale = a
                                settings.islandWidthScale = a
                            }
                        }
                    }
                }
                Toggle("Ne pas recouvrir les menus et icônes de la barre des menus", isOn: $settings.avoidMenuBarItems)
                Text(settings.avoidMenuBarItems
                     ? L("Sur les petits écrans (iPad en Sidecar…), l'île compacte se rétrécit pour laisser libres les menus de l'app et les icônes de droite. Nécessite l'autorisation Accessibilité.")
                     : L("L'île garde sa largeur, quitte à masquer des éléments de la barre des menus."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            SizePresetsSection(settings: settings)
            Section(header: SectionHeader(title: "Application")) {
                Toggle("Afficher l'icône dans la barre des menus", isOn: $settings.showMenuBarIcon)
                Toggle("Lancer au démarrage de la session", isOn: Binding(
                    get: { settings.launchAtLogin }, set: { settings.launchAtLogin = $0 }))
                if !settings.showMenuBarIcon {
                    Text("Icône masquée : rouvrez les réglages via la roue crantée de l'île déployée, ou en relançant l'app.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Quitter Dynamic Island", role: .destructive) { NSApp.terminate(nil) }
                }
            }
            UpdateSection(settings: settings, updater: Updater.shared)
        }
        .formStyle(.grouped)
    }
}

private struct StylePreviewCard: View {
    let style: IslandStyle
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack(alignment: .top) {
                    LinearGradient(colors: [Color(red: 0.35, green: 0.45, blue: 0.95), Color(red: 0.75, green: 0.4, blue: 0.85)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Rectangle().fill(.white.opacity(0.35)).frame(height: 9)
                    if style == .notch {
                        NotchShape(topRadius: 3, bottomRadius: 6)
                            .fill(.black)
                            .frame(width: 70, height: 13)
                    } else {
                        Capsule().fill(.black).frame(width: 56, height: 15).padding(.top, 3)
                    }
                }
                .frame(width: 170, height: 92)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text(style.label).font(.system(size: 12, weight: .semibold))
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: selected ? 2.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Média

private struct MediaSettings: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var api: SpotifyAPI
    @ObservedObject var media: MediaManager

    var body: some View {
        Form {
            Section(header: SectionHeader(title: "Sources")) {
                Toggle("Spotify (application de bureau)", isOn: $settings.spotifyEnabled)
                Toggle("YouTube / YouTube Music (Safari, Chrome, Arc, Brave, Edge)", isOn: $settings.youtubeEnabled)
                Toggle("Autres apps : Apple Music, Podcasts, VLC, Deezer, SoundCloud, Twitch…", isOn: $settings.otherAppsEnabled)
                Text("Utilise « À l'écoute » de macOS : toute app ou tout site qui affiche sa lecture dans le Centre de contrôle apparaît dans l'île, avec pochette et commandes.")
                    .font(.caption).foregroundStyle(.secondary)
                if media.youtubeJSBlocked {
                    Label("Pour lire l'état de lecture et piloter YouTube, activez « Autoriser JavaScript à partir des Apple Events » dans votre navigateur.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
                SafariJSButton()
                Text("Chrome/Brave/Edge : Affichage › Options pour les développeurs › Autoriser JavaScript à partir des Apple Events. Safari : le bouton ci-dessus l'active pour vous (Réglages › Développeur).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(header: SectionHeader(title: "Affichage")) {
                Toggle("Égaliseur animé pendant la lecture", isOn: $settings.showEqualizer)
                Toggle("Égaliseur synchronisé sur le son réel", isOn: $settings.liveVisualizer)
                    .disabled(!settings.showEqualizer)
                Toggle("Teinter l'égaliseur avec la couleur de la pochette", isOn: $settings.tintFromArtwork)
                if !settings.tintFromArtwork {
                    ColorPicker("Couleur d'accent", selection: Binding(
                        get: { settings.accentColor },
                        set: { settings.accentHex = $0.hexString }), supportsOpacity: false)
                }
                Toggle("Pochettes animées Spotify (Canvas, via Spicetify)", isOn: $settings.showCanvas)
                Toggle("Annoncer chaque nouveau titre (bannière dans l'île)", isOn: $settings.notifyTrackChange)
                Toggle("Paroles synchronisées (LRCLIB)", isOn: $settings.lyricsEnabled)
                LabeledContent("Décalage des paroles") {
                    HStack {
                        Slider(value: $settings.lyricsOffset, in: -2...2, step: 0.1)
                        Text(String(format: "%+.1f s", settings.lyricsOffset)).monospacedDigit().frame(width: 48)
                    }
                }
                Text("La latence de la sortie audio (TV en HDMI, AirPods…) est compensée automatiquement. Si les paroles arrivent encore un peu tôt ou tard, ajustez ici ou avec − / + dans l'île (+ = plus tôt).")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Les paroles sont cherchées sur lrclib.net à partir du titre et de l'artiste. La file d'attente demande de vous reconnecter à Spotify une fois (nouvelle autorisation « lecture en cours »).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            SpicetifySection(link: SpicetifyLink.shared)
            Section(header: SectionHeader(title: "Titres likés Spotify (cœur)")) {
                HStack {
                    Image(systemName: api.isConnected ? "checkmark.circle.fill" : "xmark.circle")
                        .foregroundStyle(api.isConnected ? .green : .secondary)
                    Text(api.isConnected ? L("Compte Spotify connecté") : L("Non connecté"))
                    Spacer()
                    if api.isConnected {
                        Button("Se déconnecter") { api.disconnect() }
                    } else if api.isAuthorizing {
                        ProgressView().controlSize(.small)
                        Button("Annuler") { api.cancelAuthorization() }
                    } else {
                        Button("Se connecter à Spotify") { api.connect() }
                            .buttonStyle(.borderedProminent)
                            .disabled(settings.spotifyClientID.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if !api.status.isEmpty {
                    Text(api.status).font(.caption).foregroundStyle(.secondary)
                }
                TextField("Client ID", text: $settings.spotifyClientID, prompt: Text("ex. 3f2a…"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                LabeledContent("Redirect URI") {
                    HStack {
                        Text(SpotifyAPI.redirectURI).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(SpotifyAPI.redirectURI, forType: .string)
                        } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless)
                            .help("Copier")
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Configuration (une seule fois) :").font(.caption.bold())
                    Text("1. Ouvrez le tableau de bord développeur Spotify et créez une app.")
                    Text("2. Ajoutez la Redirect URI ci-dessus et cochez « Web API ».")
                    Text("3. Copiez le Client ID ici, puis « Se connecter à Spotify ».")
                    Text("Note : en mode développement, Spotify exige que le propriétaire de l'app ait un compte Premium.")
                        .foregroundStyle(.orange)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Link("Ouvrir developer.spotify.com/dashboard", destination: URL(string: "https://developer.spotify.com/dashboard")!)
                    .font(.caption)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Minuteur

private struct TimerSettings: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section(header: SectionHeader(title: "Durées (minutes)")) {
                Stepper(value: $settings.workMinutes, in: 1...120) {
                    LabeledContent("Concentration", value: "\(settings.workMinutes) min")
                }
                Stepper(value: $settings.shortBreakMinutes, in: 1...60) {
                    LabeledContent("Pause courte", value: "\(settings.shortBreakMinutes) min")
                }
                Stepper(value: $settings.longBreakMinutes, in: 1...90) {
                    LabeledContent("Pause longue", value: "\(settings.longBreakMinutes) min")
                }
                Stepper(value: $settings.sessionsBeforeLongBreak, in: 1...12) {
                    LabeledContent("Sessions avant une pause longue", value: "\(settings.sessionsBeforeLongBreak)")
                }
                HStack {
                    Spacer()
                    Button("Valeurs classiques (25 / 5 / 15 / 4)") {
                        settings.workMinutes = 25
                        settings.shortBreakMinutes = 5
                        settings.longBreakMinutes = 15
                        settings.sessionsBeforeLongBreak = 4
                    }
                }
            }
            Section(header: SectionHeader(title: "Options")) {
                Toggle("Enchaîner automatiquement la phase suivante", isOn: $settings.autoStartNext)
                Toggle("Jouer un son en fin de phase", isOn: $settings.timerSound)
                Toggle("Afficher le temps restant dans l'île compacte", isOn: $settings.showTimerInCompact)
                Stepper(value: $settings.countdownMinutes, in: 1...180) {
                    LabeledContent("Minuteur simple par défaut", value: "\(settings.countdownMinutes) min")
                }
            }
            Section(header: SectionHeader(title: "Mode Concentration automatique")) {
                Toggle("Activer « Ne pas déranger » pendant les sessions", isOn: $settings.focusAutomation)
                TextField("Raccourci d'activation", text: $settings.focusOnShortcut)
                TextField("Raccourci de désactivation", text: $settings.focusOffShortcut)
                VStack(alignment: .leading, spacing: 3) {
                    Text("macOS ne permet pas aux apps d'activer un mode de concentration directement. Créez une fois deux raccourcis dans l'app Raccourcis :")
                    Text(L("• « {0} » : action « Activer/désactiver la concentration » › Activer « Ne pas déranger ».", settings.focusOnShortcut))
                    Text(L("• « {0} » : même action › Désactiver.", settings.focusOffShortcut))
                    Text("Ils sont lancés au début de chaque session de travail et à chaque pause ou arrêt.")
                }
                .font(.caption).foregroundStyle(.secondary)
                Button("Ouvrir l'app Raccourcis") {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.shortcuts") {
                        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - HUD

private struct HUDSettings: View {
    @ObservedObject var settings: AppSettings
    let keysActive: () -> Bool

    var body: some View {
        Form {
            Section(header: SectionHeader(title: "Touches du clavier")) {
                Toggle("Afficher volume et luminosité dans la Dynamic Island", isOn: $settings.replaceSystemHUD)
                Text("Remplace l'indicateur système (en haut à gauche / au centre de l'écran) par une animation dans l'île. Maintenez ⇧⌥ pour des pas plus fins.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Durée d'affichage") {
                    HStack {
                        Slider(value: $settings.hudDuration, in: 0.8...4, step: 0.1)
                        Text(String(format: "%.1f s", settings.hudDuration)).monospacedDigit().frame(width: 44)
                    }
                }
            }
            Section(header: SectionHeader(title: "Écran externe (HDMI / USB-C)")) {
                let mode = ExternalDisplayControl.shared.brightnessMode
                LabeledContent("Luminosité") {
                    Text(mode == .ddc ? L("Réglage matériel (DDC/CI)") : L("Atténuation logicielle"))
                        .foregroundStyle(.secondary)
                }
                Text("Si l'écran ou la TV ne gère pas le DDC/CI, l'image est assombrie par logiciel (jusqu'à 12 %). Le réglage est retiré à la fermeture de l'app.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Sortie audio") {
                    Text(SystemVolume.deviceName + (SystemVolume.canSetVolume ? "" : L(" — volume non réglable par macOS")))
                        .foregroundStyle(.secondary)
                }
                Toggle("Volume logiciel pour la TV / l'écran HDMI", isOn: $settings.softwareVolumeForHDMI)
                Text("macOS ne peut pas régler le volume d'une TV en HDMI. Avec cette option, les touches de volume baissent le son envoyé par le Mac (100 % = le volume réglé sur la TV). Nécessite l'autorisation « Enregistrement audio du système » (demandée au premier usage) ; à 100 % rien n'est intercepté.")
                    .font(.caption).foregroundStyle(.secondary)
                if settings.softwareVolumeForHDMI {
                    LabeledContent("Autorisation audio") {
                        Text(SoftwareVolume.permissionStatus == 0 ? L("Accordée ✓") : (SoftwareVolume.permissionStatus == 1 ? L("Refusée — Réglages Système › Confidentialité › Enregistrement audio") : L("Sera demandée au premier appui")))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section(header: SectionHeader(title: "Autorisation")) {
                TimelineView(.periodic(from: .now, by: 1.5)) { _ in
                    let trusted = MediaKeyInterceptor.isTrusted
                    let active = keysActive()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: trusted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                                .foregroundStyle(trusted ? .green : .orange)
                            Text(trusted ? L("Accessibilité autorisée") : L("Accès « Accessibilité » requis"))
                            Spacer()
                            if !trusted {
                                Button("Autoriser…") {
                                    MediaKeyInterceptor.requestTrust()
                                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                        NSWorkspace.shared.open(url)
                                    }
                                }
                            }
                        }
                        if trusted && settings.replaceSystemHUD {
                            Text(active ? L("Interception des touches active ✓") : L("Démarrage de l'interception…"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text("Réglages Système › Confidentialité et sécurité › Accessibilité › activez « DynamicIsland ». Après une recompilation, retirez puis rajoutez l'app de la liste.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - À propos

private struct AboutSettings: View {
    private let features: [(String, String, Color)] = [
        ("music.note", L("Spotify, YouTube, Apple Music…"), Color(red: 0.98, green: 0.24, blue: 0.38)),
        ("quote.bubble.fill", L("Paroles synchronisées"), .pink),
        ("timer", L("Pomodoro et minuteurs"), .orange),
        ("bell.badge.fill", L("Notifications et réponses"), .red),
        ("airpodspro", L("AirPods et Bluetooth"), .blue),
        ("speaker.wave.2.fill", L("Volume et luminosité"), Color(red: 0.25, green: 0.5, blue: 1)),
        ("camera.viewfinder", L("Captures et AirDrop"), .teal),
        ("cpu", L("CPU, mémoire, réseau"), .green),
        ("display.2", L("Tous vos écrans"), .indigo),
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(LinearGradient(colors: [.indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 100, height: 100)
                        .shadow(color: .purple.opacity(0.35), radius: 14, y: 6)
                    Capsule().fill(.black).frame(width: 64, height: 20).offset(y: -24)
                    EqualizerView(isPlaying: true, color: .white, height: 22, barCount: 5).offset(y: 12)
                }
                .padding(.top, 10)
                VStack(spacing: 4) {
                    Text("Dynamic Island pour Mac").font(.system(size: 22, weight: .bold))
                    Text(L("Version {0} · build {1}", Bundle.main.object(forInfoDictionaryKey: L("CFBundleShortVersionString")) as? String ?? "", Bundle.main.object(forInfoDictionaryKey: L("CFBundleVersion")) as? String ?? "?"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], spacing: 10) {
                    ForEach(features, id: \.1) { f in
                        HStack(spacing: 10) {
                            SettingsIcon(symbol: f.0, tint: f.2, size: 26)
                            Text(f.1).font(.system(size: 12, weight: .medium)).lineLimit(2)
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
                    }
                }
                .frame(maxWidth: 560)
                Text("Tout reste sur ce Mac : aucune donnée n'est envoyée ailleurs (hors Spotify et LRCLIB pour les paroles).")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Mises à jour

private struct UpdateSection: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var updater: Updater

    var body: some View {
        Section(header: SectionHeader(title: "Mises à jour")) {
            Toggle("Installer automatiquement les nouveaux builds", isOn: $settings.autoUpdate)
            LabeledContent("Version installée", value: L("{0} (build {1})", updater.currentVersion, updater.currentBuild))
            if !updater.status.isEmpty {
                Text(updater.status).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Rechercher") { updater.check(autoInstall: false) }
                if updater.availableBuild != nil {
                    Button("Installer et redémarrer") { updater.installAvailable() }.buttonStyle(.borderedProminent)
                }
                Spacer()
                if updater.isBuilding { ProgressView().controlSize(.small) }
                Button("Recompiler depuis les sources") { updater.rebuildFromSources() }
                    .disabled(updater.isBuilding || updater.sourceDirectory == nil)
            }
            if let dir = updater.sourceDirectory {
                Text(L("Sources : {0}", dir)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }
}

// MARK: - Statistiques

private struct StatsSettings: View {
    @ObservedObject var stats: StatsStore

    var body: some View {
        let days = stats.daily(days: 7)
        let today = days.last ?? (Date(), 0, 0)
        let week = days.reduce(0) { $0 + $1.minutes }
        Form {
            Section(header: SectionHeader(title: "Concentration")) {
                HStack(spacing: 12) {
                    StatTile(value: Self.duration(today.minutes), label: L("Aujourd'hui"), detail: "\(today.sessions) session\(today.sessions > 1 ? "s" : "")")
                    StatTile(value: Self.duration(week), label: L("7 derniers jours"), detail: "\(days.reduce(0) { $0 + $1.sessions }) sessions")
                    StatTile(value: "\(stats.streak) j", label: L("Série en cours"), detail: L("jours consécutifs"))
                }
            }
            Section(header: SectionHeader(title: "Minutes de concentration par jour")) {
                WeekBars(days: days)
                    .frame(height: 150)
                    .padding(.vertical, 6)
            }
            ListeningStatsSections(listening: ListeningStats.shared)
            Section(header: SectionHeader(title: "Tâches les plus travaillées")) {
                let top = stats.topTasks()
                if top.isEmpty {
                    Text("Nommez vos sessions dans l'onglet Minuteur de l'île pour les retrouver ici.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(top, id: \.task) { t in
                        LabeledContent(t.task, value: Self.duration(t.minutes))
                    }
                }
            }
            Section {
                HStack {
                    Spacer()
                    Button("Effacer l'historique", role: .destructive) { stats.reset() }
                        .disabled(stats.sessions.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }

    static func duration(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) h \(String(format: "%02d", minutes % 60))" : "\(minutes) min"
    }
}

private struct StatTile: View {
    let value: String
    let label: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit())
            Text(detail).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }
}

/// Histogramme sur 7 jours : une seule série (une teinte, pas de légende), barres fines arrondies
/// ancrées à la ligne de base, valeurs au survol (info-bulle).
/// Statistiques d'écoute (musique, vidéos, podcasts…).
private struct ListeningStatsSections: View {
    @ObservedObject var listening: ListeningStats
    @ObservedObject var settings = AppSettings.shared

    var body: some View {
        let days = listening.daily(7)
        Section(header: SectionHeader(title: "Écoute")) {
            Toggle("Enregistrer mes statistiques d'écoute (sur ce Mac uniquement)", isOn: $settings.listeningStats)
            HStack(spacing: 12) {
                StatTile(value: StatsSettings.duration(listening.minutes(lastDays: 1)), label: L("Aujourd'hui"), detail: L("musique et vidéos"))
                StatTile(value: StatsSettings.duration(listening.minutes(lastDays: 7)), label: L("7 derniers jours"), detail: L("toutes sources"))
                StatTile(value: StatsSettings.duration(listening.minutes(lastDays: 30)), label: L("30 derniers jours"), detail: L("toutes sources"))
            }
        }
        Section(header: SectionHeader(title: "Minutes d'écoute par jour")) {
            WeekBars(days: days)
                .frame(height: 130)
                .padding(.vertical, 6)
        }
        Section(header: SectionHeader(title: "Artistes les plus écoutés (7 jours)")) {
            let top = listening.topArtists()
            if top.isEmpty {
                Text("Écoutez de la musique : vos artistes préférés apparaîtront ici.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(Array(top.enumerated()), id: \.offset) { i, a in
                    LabeledContent("\(i + 1). \(a.name)", value: StatsSettings.duration(a.minutes))
                }
            }
        }
        Section(header: SectionHeader(title: "Titres les plus écoutés (7 jours)")) {
            let top = listening.topTracks()
            if top.isEmpty {
                Text("Aucun titre pour l'instant.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(Array(top.enumerated()), id: \.offset) { i, t in
                    LabeledContent("\(i + 1). \(t.name)", value: StatsSettings.duration(t.minutes))
                }
            }
            HStack {
                Spacer()
                Button("Effacer les statistiques d'écoute", role: .destructive) { listening.reset() }
            }
        }
    }
}

private struct WeekBars: View {
    let days: [(day: Date, minutes: Int, sessions: Int)]

    var body: some View {
        let maxV = max(30, days.map(\.minutes).max() ?? 0)
        let f: DateFormatter = {
            let f = DateFormatter()
            f.locale = AppLanguage.locale
            f.dateFormat = "EEE"
            return f
        }()
        let long: DateFormatter = {
            let f = DateFormatter()
            f.locale = AppLanguage.locale
            f.dateFormat = "EEEE d MMMM"
            return f
        }()
        GeometryReader { g in
            let chartH = g.size.height - 18
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                    VStack(spacing: 4) {
                        ZStack(alignment: .bottom) {
                            Rectangle().fill(Color.clear)
                            UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                                .fill(Color.accentColor.opacity(i == days.count - 1 ? 1 : 0.7))
                                .frame(width: 26, height: d.minutes > 0 ? max(4, chartH * CGFloat(d.minutes) / CGFloat(maxV)) : 0)
                        }
                        .frame(height: chartH)
                        .contentShape(Rectangle())
                        .help(L("{0} : {1}, {2} session{3}", long.string(from: d.day).capitalized, StatsSettings.duration(d.minutes), d.sessions, d.sessions > 1 ? "s" : ""))
                        Text(f.string(from: d.day).capitalized)
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.secondary.opacity(0.3)).frame(height: 1).offset(y: -18)
            }
        }
    }
}

// MARK: - Notifications

private struct NotificationSettings: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var calendar: CalendarMonitor

    var body: some View {
        Form {
            Section(header: SectionHeader(title: "Dans l'île")) {
                Toggle("Batterie : branchement, débranchement, alertes 20 % et 10 %", isOn: $settings.batteryAlerts)
                Toggle("Batterie : prévenir à 80 % de charge (pour la préserver)", isOn: $settings.chargeLimitAlert)
                    .disabled(!settings.batteryAlerts)
                Toggle("Icône de charge dans l'île quand le Mac est branché", isOn: $settings.showChargingIndicator)
                Toggle("AirPods et appareils Bluetooth : connexion et batterie", isOn: $settings.bluetoothAlerts)
                Text("La connexion Bluetooth peut demander une autorisation au premier usage. La batterie des AirPods (gauche, droite, boîtier) s'affiche quand macOS la connaît.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Étagère : déposer des fichiers sur l'île", isOn: $settings.shelfEnabled)
            }
            Section(header: SectionHeader(title: "Activités en direct (île compacte)")) {
                Toggle("Afficher les activités en direct", isOn: $settings.liveActivities)
                Group {
                    Toggle("Micro et caméra utilisés (points orange / vert)", isOn: $settings.privacyIndicators)
                    Toggle("Téléchargements en cours (Safari, Chrome, Firefox…)", isOn: $settings.downloadsActivity)
                    Toggle("Mode Concentration actif", isOn: $settings.focusIndicator)
                    Toggle("Enregistrement de l'écran en cours (point rouge et durée)", isOn: $settings.recordingIndicator)
                    Toggle("Verrouillage majuscule", isOn: $settings.capsLockIndicator)
                }
                .disabled(!settings.liveActivities)
                Text("Plusieurs activités s'affichent côte à côte, comme sur iPhone. Les téléchargements sont lus dans votre dossier Téléchargements (macOS peut demander l'autorisation).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(header: SectionHeader(title: "Autres alertes")) {
                Toggle("Réseau : Wi-Fi, VPN, perte de connexion", isOn: $settings.networkAlerts)
                Toggle("Captures d'écran : aperçu à glisser, copier, ouvrir", isOn: $settings.screenshotPreview)
                Toggle("Captures : aperçu uniquement dans l'île (masquer la vignette de macOS en bas à droite)", isOn: $settings.hideScreenshotThumbnail)
                    .disabled(!settings.screenshotPreview)
                Toggle("Fichiers reçus par AirDrop", isOn: $settings.airdropAlerts)
                Toggle("Notifications des apps (Messages, Mail, WhatsApp…)", isOn: $settings.mirrorNotifications)
                Toggle("Afficher les notifications uniquement dans l'île (masquer la bannière en haut à droite)", isOn: $settings.hideSystemBanners)
                    .disabled(!settings.mirrorNotifications)
                Toggle("Lire les notifications à voix haute", isOn: $settings.readNotificationsAloud)
                    .disabled(!settings.mirrorNotifications)
                if settings.readNotificationsAloud {
                    Toggle("Uniquement les messageries (Messages, WhatsApp, Telegram, Discord, Mail…)", isOn: $settings.readAloudMessagesOnly)
                    Toggle("Baisser la musique et les vidéos pendant la lecture", isOn: $settings.duckDuringSpeech)
                    if settings.duckDuringSpeech {
                        LabeledContent("Volume du média pendant la voix") {
                            HStack {
                                Slider(value: $settings.duckLevel, in: 0.05...0.6)
                                Text("\(Int((settings.duckLevel * 100).rounded())) %").monospacedDigit().frame(width: 44)
                            }
                        }
                    }
                    LabeledContent("Vitesse de lecture") {
                        HStack {
                            Slider(value: $settings.readAloudRate, in: 0.35...0.65)
                            Button("Tester") {
                                let saved = settings.readAloudMessagesOnly
                                settings.readAloudMessagesOnly = false
                                Speaker.shared.speak(app: L("Messages"), title: L("Léa"), body: L("Salut, on se retrouve à 19 heures ?"))
                                settings.readAloudMessagesOnly = saved
                            }
                        }
                    }
                }
                Text("Les bannières de notification sont recopiées dans l'île au moment où elles s'affichent (autorisation Accessibilité). Rien n'est enregistré. Masquée, la bannière système est fermée aussitôt (elle peut apparaître une fraction de seconde). Cliquez sur une notification dans l'île pour ouvrir l'app ; « Répondre » envoie une réponse dans Messages ; les appels (FaceTime, iPhone) s'acceptent ou se refusent depuis l'île.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(header: SectionHeader(title: "Calendrier")) {
                Toggle("Rappels avant mes événements", isOn: Binding(
                    get: { settings.calendarAlerts },
                    set: { on in
                        settings.calendarAlerts = on
                        if on && !calendar.authorized { calendar.requestAccess { _ in } }
                    }))
                Stepper(value: $settings.calendarLeadMinutes, in: 1...60) {
                    LabeledContent("Prévenir", value: L("{0} min avant", settings.calendarLeadMinutes))
                }
                LabeledContent("Accès au calendrier") {
                    if calendar.authorized {
                        Text("Autorisé ✓").foregroundStyle(.secondary)
                    } else {
                        Button("Autoriser…") { calendar.requestAccess { _ in } }
                    }
                }
                if let next = calendar.nextEvent {
                    LabeledContent("Prochain événement", value: "\(next.title) · \(next.start.formatted(date: .omitted, time: .shortened))")
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Spicetify

private struct SpicetifySection: View {
    @ObservedObject var link: SpicetifyLink

    var body: some View {
        Section(header: SectionHeader(title: "Extension Spotify (Spicetify) : aléatoire intelligent, répétition, playlists, Canvas")) {
            HStack {
                Image(systemName: link.connected ? "checkmark.circle.fill" : "xmark.circle")
                    .foregroundStyle(link.connected ? .green : .secondary)
                Text(link.needsExtensionUpdate ? L("Mise à jour de l'extension disponible")
                     : (link.connected ? L("Extension connectée à Spotify") : L("Extension non connectée")))
                Spacer()
                if link.installing { ProgressView().controlSize(.small) }
                Button(link.needsExtensionUpdate ? L("Mettre à jour l'extension")
                       : (link.connected ? L("Réinstaller l'extension") : L("Installer l'extension"))) { link.installExtension() }
                    .disabled(link.installing || !SpicetifyLink.isSpicetifyInstalled)
                    .buttonStyle(.borderedProminent)
            }
            if !link.installStatus.isEmpty {
                Text(link.installStatus).font(.caption).foregroundStyle(.secondary)
            }
            if link.needsExtensionUpdate {
                Text("La nouvelle version ajoute « Ajouter à une playlist » et les pochettes animées (Canvas). Spotify redémarrera quelques secondes.")
                    .font(.caption).foregroundStyle(.orange)
            }
            Text("Spotify ne permet pas aux autres apps d'activer l'aléatoire intelligent ni de répéter un seul titre. Une petite extension Spicetify, installée dans Spotify, le fait à la place de l'île (communication locale uniquement). L'installation réapplique Spicetify et redémarre Spotify. À refaire après une mise à jour de Spotify, qui efface Spicetify.")
                .font(.caption).foregroundStyle(.secondary)
            if !SpicetifyLink.isSpicetifyInstalled {
                Text("Spicetify n'est pas installé (spicetify.app).").font(.caption).foregroundStyle(.orange)
            }
        }
    }
}


/// Préréglages de taille et taille choisie pour chaque écran.
private struct SizePresetsSection: View {
    @ObservedObject var settings: AppSettings
    @StateObject private var draftName = UIBox("")
    @StateObject private var draftWidth = UIBox(1.0)
    @StateObject private var draftHeight = UIBox(1.0)
    @StateObject private var draftOffset = UIBox(4.0)
    @StateObject private var creating = UIBox(false)

    private var connected: [String] { NSScreen.screens.map(\.localizedName) }

    var body: some View {
        Section(header: SectionHeader(title: "Taille par écran")) {
            ForEach(screens, id: \.self) { name in
                Picker(selection: Binding(
                    get: { settings.screenPresets[name] ?? "auto" },
                    set: { id in
                        if id == "auto" { settings.screenPresets.removeValue(forKey: name) }
                        else { settings.screenPresets[name] = id }
                    })) {
                    Text("Automatique").tag("auto")
                    ForEach(settings.sizePresets) { Text($0.name).tag($0.id) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: connected.contains(name) ? "display" : "display.trianglebadge.exclamationmark")
                            .foregroundStyle(connected.contains(name) ? Color.accentColor : .secondary)
                        Text(name)
                        if !connected.contains(name) { Text("(débranché)").foregroundStyle(.secondary) }
                    }
                }
            }
            Text("Chaque écran garde sa taille : dès que vous le branchez (TV, iPad en Sidecar…), l'île prend le préréglage choisi. Changement rapide : clic droit sur l'île › Taille.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section(header: SectionHeader(title: "Préréglages de taille")) {
            ForEach(settings.sizePresets) { p in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.name)
                        Text(L("Largeur {0} % · Hauteur {1} % · {2} pt du haut", Int((p.width * 100).rounded()), Int((p.height * 100).rounded()), Int(p.topOffset)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !p.builtIn {
                        Button(role: .destructive) {
                            settings.sizePresets.removeAll { $0.id == p.id }
                            settings.screenPresets = settings.screenPresets.filter { $0.value != p.id }
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                    }
                }
            }
            if creating.value {
                TextField("Nom du préréglage", text: $draftName.value)
                slider(L("Largeur"), $draftWidth.value, 0.5...1.6, percent: true)
                slider(L("Hauteur"), $draftHeight.value, 0.5...1.6, percent: true)
                slider(L("Distance du haut (bulle)"), $draftOffset.value, 0...40, percent: false)
                HStack {
                    Spacer()
                    Button("Annuler") { creating.value = false }
                    Button("Enregistrer") {
                        let name = draftName.value.trimmingCharacters(in: .whitespaces)
                        settings.sizePresets.append(SizePreset(id: UUID().uuidString, name: name.isEmpty ? L("Mon préréglage") : name,
                                                               height: draftHeight.value, width: draftWidth.value, topOffset: draftOffset.value))
                        creating.value = false
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                HStack {
                    Spacer()
                    Button("Nouveau préréglage…") {
                        draftName.value = ""
                        draftWidth.value = settings.islandSizeMode == .manual ? settings.islandWidthScale : 1
                        draftHeight.value = settings.islandSizeMode == .manual ? settings.islandScale : 1
                        draftOffset.value = settings.bubbleTopOffset
                        creating.value = true
                    }
                }
            }
        }
    }

    /// Écrans branchés d'abord, puis ceux déjà vus.
    private var screens: [String] {
        var out = connected
        for n in settings.knownScreens where !out.contains(n) { out.append(n) }
        return out
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, percent: Bool) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: range, step: percent ? 0.05 : 1)
                Text(percent ? "\(Int((value.wrappedValue * 100).rounded())) %" : "\(Int(value.wrappedValue)) pt")
                    .monospacedDigit().frame(width: 48)
            }
        }
    }
}


/// Active « Autoriser JavaScript à partir des évènements Apple » dans Safari (progression YouTube).
private struct SafariJSButton: View {
    @StateObject private var status = UIBox("")
    @StateObject private var busy = UIBox(false)

    var body: some View {
        HStack {
            Button("Activer pour Safari") {
                busy.value = true
                status.value = L("Activation dans Safari…")
                DispatchQueue.global(qos: .userInitiated).async {
                    let r = SafariSetup.enableJavaScriptFromAppleEvents()
                    DispatchQueue.main.async {
                        busy.value = false
                        status.value = r.contains("✓") ? L("Activé dans Safari ✓") : (r.split(separator: "\n").last.map(String.init) ?? r)
                    }
                }
            }
            .disabled(busy.value)
            if busy.value { ProgressView().controlSize(.small) }
            Text(status.value).font(.caption).foregroundStyle(.secondary)
        }
    }
}
