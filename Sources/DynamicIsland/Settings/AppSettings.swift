import Foundation
import ServiceManagement
import SwiftUI

enum IslandStyle: String, CaseIterable, Identifiable {
    case notch, bubble
    var id: String { rawValue }
    var label: String { self == .notch ? L("Encoche") : L("Bulle") }
    var detail: String {
        self == .notch
            ? L("Collée au bord supérieur, comme l'encoche des MacBook Pro.")
            : L("Pilule flottante arrondie, comme la Dynamic Island de l'iPhone.")
    }
}

enum ScreenChoice: String, CaseIterable, Identifiable {
    case all, main, builtIn
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return L("Tous les écrans")
        case .main: return L("Écran principal (barre des menus)")
        case .builtIn: return L("Écran intégré du MacBook")
        }
    }
}

enum IslandTheme: String, CaseIterable, Identifiable {
    case black, artwork, graphite, midnight, custom
    var id: String { rawValue }
    var label: String {
        switch self {
        case .black: return L("Noir")
        case .artwork: return L("Couleur de la pochette")
        case .graphite: return L("Graphite")
        case .midnight: return L("Bleu nuit")
        case .custom: return L("Personnalisée")
        }
    }
}

enum IdleAnimation: String, CaseIterable, Identifiable {
    case none, breathing, clock, wave
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return L("Aucune")
        case .breathing: return L("Respiration (lueur douce)")
        case .clock: return L("Heure")
        case .wave: return L("Onde")
        }
    }
}

enum IslandPosition: String, CaseIterable, Identifiable {
    case left, center, right
    var id: String { rawValue }
    var label: String { self == .left ? L("Gauche") : (self == .center ? L("Centre") : L("Droite")) }
}

/// Préréglage de taille de l'île (applicable écran par écran).
struct SizePreset: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    /// Hauteur et taille du contenu (1 = MacBook Air 13").
    var height: Double
    var width: Double
    /// Distance du haut de l'écran (style bulle), en points.
    var topOffset: Double
    var builtIn = false

    static let defaults: [SizePreset] = [
        SizePreset(id: "compact", name: L("Compacte (iPad, petit écran)"), height: 0.75, width: 0.65, topOffset: 2, builtIn: true),
        SizePreset(id: "small", name: L("Petite"), height: 0.85, width: 0.85, topOffset: 3, builtIn: true),
        SizePreset(id: "normal", name: L("Normale"), height: 1.0, width: 1.0, topOffset: 4, builtIn: true),
        SizePreset(id: "large", name: L("Grande (TV, grand écran)"), height: 1.3, width: 1.3, topOffset: 6, builtIn: true),
    ]
}

enum IslandSizeMode: String, CaseIterable, Identifiable {
    case auto, manual
    var id: String { rawValue }
    var label: String { self == .auto ? L("Automatique (selon l'écran)") : L("Manuel") }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, media, timer, stats, notifications, hud, journal, about
    var id: String { rawValue }
}

/// Réglages persistés dans UserDefaults et observables par SwiftUI.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    // Général
    @Published var style: IslandStyle { didSet { d.set(style.rawValue, forKey: "style") } }
    @Published var screenChoice: ScreenChoice { didSet { d.set(screenChoice.rawValue, forKey: "screenChoice") } }
    @Published var expandOnHover: Bool { didSet { d.set(expandOnHover, forKey: "expandOnHover") } }
    @Published var hideInFullscreen: Bool { didSet { d.set(hideInFullscreen, forKey: "hideInFullscreen") } }
    @Published var hideWhenIdle: Bool { didSet { d.set(hideWhenIdle, forKey: "hideWhenIdle") } }
    @Published var showMenuBarIcon: Bool { didSet { d.set(showMenuBarIcon, forKey: "showMenuBarIcon") } }
    @Published var bubbleTopOffset: Double { didSet { d.set(bubbleTopOffset, forKey: "bubbleTopOffset") } }

    // Média
    @Published var spotifyEnabled: Bool { didSet { d.set(spotifyEnabled, forKey: "spotifyEnabled") } }
    @Published var youtubeEnabled: Bool { didSet { d.set(youtubeEnabled, forKey: "youtubeEnabled") } }
    @Published var showEqualizer: Bool { didSet { d.set(showEqualizer, forKey: "showEqualizer") } }
    @Published var tintFromArtwork: Bool { didSet { d.set(tintFromArtwork, forKey: "tintFromArtwork") } }
    @Published var spotifyClientID: String { didSet { d.set(spotifyClientID, forKey: "spotifyClientID") } }

    // Minuteur
    @Published var workMinutes: Int { didSet { d.set(workMinutes, forKey: "workMinutes") } }
    @Published var shortBreakMinutes: Int { didSet { d.set(shortBreakMinutes, forKey: "shortBreakMinutes") } }
    @Published var longBreakMinutes: Int { didSet { d.set(longBreakMinutes, forKey: "longBreakMinutes") } }
    @Published var sessionsBeforeLongBreak: Int { didSet { d.set(sessionsBeforeLongBreak, forKey: "sessionsBeforeLongBreak") } }
    @Published var autoStartNext: Bool { didSet { d.set(autoStartNext, forKey: "autoStartNext") } }
    @Published var timerSound: Bool { didSet { d.set(timerSound, forKey: "timerSound") } }
    @Published var showTimerInCompact: Bool { didSet { d.set(showTimerInCompact, forKey: "showTimerInCompact") } }

    // HUD
    @Published var replaceSystemHUD: Bool { didSet { d.set(replaceSystemHUD, forKey: "replaceSystemHUD") } }
    @Published var hudDuration: Double { didSet { d.set(hudDuration, forKey: "hudDuration") } }


    // Fonctions ajoutées en 1.2
    @Published var autoUpdate: Bool { didSet { d.set(autoUpdate, forKey: "autoUpdate") } }
    @Published var notifyTrackChange: Bool { didSet { d.set(notifyTrackChange, forKey: "notifyTrackChange") } }
    @Published var lyricsEnabled: Bool { didSet { d.set(lyricsEnabled, forKey: "lyricsEnabled") } }
    @Published var softwareVolumeForHDMI: Bool { didSet { d.set(softwareVolumeForHDMI, forKey: "softwareVolumeForHDMI") } }
    @Published var focusAutomation: Bool { didSet { d.set(focusAutomation, forKey: "focusAutomation") } }
    @Published var focusOnShortcut: String { didSet { d.set(focusOnShortcut, forKey: "focusOnShortcut") } }
    @Published var focusOffShortcut: String { didSet { d.set(focusOffShortcut, forKey: "focusOffShortcut") } }
    @Published var countdownMinutes: Int { didSet { d.set(countdownMinutes, forKey: "countdownMinutes") } }
    @Published var batteryAlerts: Bool { didSet { d.set(batteryAlerts, forKey: "batteryAlerts") } }
    @Published var bluetoothAlerts: Bool { didSet { d.set(bluetoothAlerts, forKey: "bluetoothAlerts") } }
    @Published var calendarAlerts: Bool { didSet { d.set(calendarAlerts, forKey: "calendarAlerts") } }
    @Published var calendarLeadMinutes: Int { didSet { d.set(calendarLeadMinutes, forKey: "calendarLeadMinutes") } }
    @Published var shelfEnabled: Bool { didSet { d.set(shelfEnabled, forKey: "shelfEnabled") } }

    /// Décalage manuel des paroles (secondes, + = afficher plus tôt).
    @Published var lyricsOffset: Double { didSet { d.set(lyricsOffset, forKey: "lyricsOffset") } }
    @Published var showChargingIndicator: Bool { didSet { d.set(showChargingIndicator, forKey: "showChargingIndicator") } }

    @Published var islandSizeMode: IslandSizeMode { didSet { d.set(islandSizeMode.rawValue, forKey: "islandSizeMode") } }
    @Published var islandScale: Double { didSet { d.set(islandScale, forKey: "islandScale") } }
    @Published var islandWidthScale: Double { didSet { d.set(islandWidthScale, forKey: "islandWidthScale") } }
    @Published var avoidMenuBarItems: Bool { didSet { d.set(avoidMenuBarItems, forKey: "avoidMenuBarItems") } }
    @Published var haptics: Bool { didSet { d.set(haptics, forKey: "haptics") } }
    @Published var uiSounds: Bool { didSet { d.set(uiSounds, forKey: "uiSounds") } }
    @Published var uiSoundName: String { didSet { d.set(uiSoundName, forKey: "uiSoundName") } }
    @Published var uiSoundVolume: Double { didSet { d.set(uiSoundVolume, forKey: "uiSoundVolume") } }
    @Published var islandTheme: IslandTheme { didSet { d.set(islandTheme.rawValue, forKey: "islandTheme") } }
    @Published var themeColorHex: String { didSet { d.set(themeColorHex, forKey: "themeColorHex") } }
    @Published var accentHex: String { didSet { d.set(accentHex, forKey: "accentHex") } }
    @Published var islandPosition: IslandPosition { didSet { d.set(islandPosition.rawValue, forKey: "islandPosition") } }
    @Published var mirrorNotifications: Bool { didSet { d.set(mirrorNotifications, forKey: "mirrorNotifications") } }
    @Published var privacyIndicators: Bool { didSet { d.set(privacyIndicators, forKey: "privacyIndicators") } }
    @Published var downloadsActivity: Bool { didSet { d.set(downloadsActivity, forKey: "downloadsActivity") } }
    @Published var networkAlerts: Bool { didSet { d.set(networkAlerts, forKey: "networkAlerts") } }
    @Published var focusIndicator: Bool { didSet { d.set(focusIndicator, forKey: "focusIndicator") } }
    @Published var liveActivities: Bool { didSet { d.set(liveActivities, forKey: "liveActivities") } }
    @Published var systemTab: Bool { didSet { d.set(systemTab, forKey: "systemTab") } }
    @Published var hideSystemBanners: Bool { didSet { d.set(hideSystemBanners, forKey: "hideSystemBanners") } }
    @Published var readNotificationsAloud: Bool { didSet { d.set(readNotificationsAloud, forKey: "readNotificationsAloud") } }
    @Published var readAloudMessagesOnly: Bool { didSet { d.set(readAloudMessagesOnly, forKey: "readAloudMessagesOnly") } }
    @Published var readAloudRate: Double { didSet { d.set(readAloudRate, forKey: "readAloudRate") } }
    @Published var duckDuringSpeech: Bool { didSet { d.set(duckDuringSpeech, forKey: "duckDuringSpeech") } }
    @Published var duckLevel: Double { didSet { d.set(duckLevel, forKey: "duckLevel") } }
    @Published var screenshotPreview: Bool { didSet { d.set(screenshotPreview, forKey: "screenshotPreview") } }
    @Published var recordingIndicator: Bool { didSet { d.set(recordingIndicator, forKey: "recordingIndicator") } }
    @Published var airdropAlerts: Bool { didSet { d.set(airdropAlerts, forKey: "airdropAlerts") } }
    @Published var capsLockIndicator: Bool { didSet { d.set(capsLockIndicator, forKey: "capsLockIndicator") } }
    @Published var listeningStats: Bool { didSet { d.set(listeningStats, forKey: "listeningStats") } }
    @Published var idleAnimation: IdleAnimation { didSet { d.set(idleAnimation.rawValue, forKey: "idleAnimation") } }
    @Published var chargeLimitAlert: Bool { didSet { d.set(chargeLimitAlert, forKey: "chargeLimitAlert") } }
    /// Au lancement, explique dans l'île pourquoi la session précédente s'est arrêtée.
    @Published var crashAlerts: Bool { didSet { d.set(crashAlerts, forKey: "crashAlerts") } }
    @Published var debugLogVerbose: Bool { didSet { d.set(debugLogVerbose, forKey: "debugLogVerbose") } }
    @Published var haloEnabled: Bool { didSet { d.set(haloEnabled, forKey: "haloEnabled") } }
    @Published var haloIntensity: Double { didSet { d.set(haloIntensity, forKey: "haloIntensity") } }
    @Published var hideScreenshotThumbnail: Bool { didSet { d.set(hideScreenshotThumbnail, forKey: "hideScreenshotThumbnail") } }
    @Published var otherAppsEnabled: Bool { didSet { d.set(otherAppsEnabled, forKey: "otherAppsEnabled") } }
    @Published var showCanvas: Bool { didSet { d.set(showCanvas, forKey: "showCanvas") } }
    @Published var liveVisualizer: Bool { didSet { d.set(liveVisualizer, forKey: "liveVisualizer") } }

    // Préréglages de taille et attribution par écran (nom de l'écran → identifiant du préréglage).
    @Published var sizePresets: [SizePreset] {
        didSet { if let data = try? JSONEncoder().encode(sizePresets) { d.set(data, forKey: "sizePresets") } }
    }
    @Published var screenPresets: [String: String] {
        didSet { d.set(screenPresets, forKey: "screenPresets") }
    }
    /// Écrans déjà vus (pour les régler même débranchés).
    @Published var knownScreens: [String] {
        didSet { d.set(knownScreens, forKey: "knownScreens") }
    }

    func preset(forScreen name: String) -> SizePreset? {
        guard let id = screenPresets[name] else { return nil }
        return sizePresets.first { $0.id == id }
    }

    /// Couleur d'accent fixe (quand la teinte ne suit pas la pochette).
    var accentColor: Color { Color(hex: accentHex) ?? .white }

    private init() {
        if let data = UserDefaults.standard.data(forKey: "sizePresets"),
           let saved = try? JSONDecoder().decode([SizePreset].self, from: data), !saved.isEmpty {
            // Préréglages intégrés toujours présents (mis à jour), puis ceux de l'utilisateur.
            sizePresets = SizePreset.defaults + saved.filter { !$0.builtIn }
        } else {
            sizePresets = SizePreset.defaults
        }
        screenPresets = (UserDefaults.standard.dictionary(forKey: "screenPresets") as? [String: String]) ?? [:]
        knownScreens = UserDefaults.standard.stringArray(forKey: "knownScreens") ?? []
        d.register(defaults: [
            "style": IslandStyle.notch.rawValue,
            "screenChoice": ScreenChoice.all.rawValue,
            "expandOnHover": true,
            "hideInFullscreen": true,
            "hideWhenIdle": false,
            "showMenuBarIcon": true,
            "bubbleTopOffset": 4.0,
            "spotifyEnabled": true,
            "youtubeEnabled": true,
            "showEqualizer": true,
            "tintFromArtwork": true,
            "spotifyClientID": "",
            "workMinutes": 25,
            "shortBreakMinutes": 5,
            "longBreakMinutes": 15,
            "sessionsBeforeLongBreak": 4,
            "autoStartNext": false,
            "timerSound": true,
            "showTimerInCompact": true,
            "replaceSystemHUD": true,
            "hudDuration": 1.6,
            "islandSizeMode": "auto",
            "islandScale": 1.0,
            "islandWidthScale": 1.0,
            "avoidMenuBarItems": true,
            "otherAppsEnabled": true,
            "chargeLimitAlert": true,
            "crashAlerts": true,
            "haloEnabled": true,
            "haloIntensity": 0.7,
            "hideScreenshotThumbnail": true,
            "screenshotPreview": true,
            "recordingIndicator": true,
            "airdropAlerts": true,
            "capsLockIndicator": true,
            "listeningStats": true,
            "idleAnimation": IdleAnimation.breathing.rawValue,
            "duckDuringSpeech": true,
            "duckLevel": 0.25,
            "hideSystemBanners": true,
            "readNotificationsAloud": false,
            "readAloudMessagesOnly": false,
            "readAloudRate": 0.5,
            "systemTab": true,
            "mirrorNotifications": true,
            "privacyIndicators": true,
            "downloadsActivity": true,
            "networkAlerts": true,
            "focusIndicator": true,
            "liveActivities": true,
            "haptics": true,
            "uiSounds": false,
            "uiSoundName": "Pop",
            "uiSoundVolume": 0.35,
            "islandTheme": IslandTheme.black.rawValue,
            "themeColorHex": "#1C1C2E",
            "accentHex": "#FFFFFF",
            "islandPosition": IslandPosition.center.rawValue,
            "showCanvas": true,
            "liveVisualizer": true,
            "lyricsOffset": 0.0,
            "showChargingIndicator": true,
            "autoUpdate": true,
            "notifyTrackChange": true,
            "lyricsEnabled": true,
            "softwareVolumeForHDMI": true,
            "focusAutomation": false,
            "focusOnShortcut": "Concentration ON",
            "focusOffShortcut": "Concentration OFF",
            "countdownMinutes": 10,
            "batteryAlerts": true,
            "bluetoothAlerts": true,
            "calendarAlerts": false,
            "calendarLeadMinutes": 10,
            "shelfEnabled": true,
        ])
        style = IslandStyle(rawValue: d.string(forKey: "style") ?? "") ?? .notch
        screenChoice = ScreenChoice(rawValue: d.string(forKey: "screenChoice") ?? "") ?? .all
        expandOnHover = d.bool(forKey: "expandOnHover")
        hideInFullscreen = d.bool(forKey: "hideInFullscreen")
        hideWhenIdle = d.bool(forKey: "hideWhenIdle")
        showMenuBarIcon = d.bool(forKey: "showMenuBarIcon")
        bubbleTopOffset = d.double(forKey: "bubbleTopOffset")
        spotifyEnabled = d.bool(forKey: "spotifyEnabled")
        youtubeEnabled = d.bool(forKey: "youtubeEnabled")
        showEqualizer = d.bool(forKey: "showEqualizer")
        tintFromArtwork = d.bool(forKey: "tintFromArtwork")
        spotifyClientID = d.string(forKey: "spotifyClientID") ?? ""
        workMinutes = d.integer(forKey: "workMinutes")
        shortBreakMinutes = d.integer(forKey: "shortBreakMinutes")
        longBreakMinutes = d.integer(forKey: "longBreakMinutes")
        sessionsBeforeLongBreak = d.integer(forKey: "sessionsBeforeLongBreak")
        autoStartNext = d.bool(forKey: "autoStartNext")
        timerSound = d.bool(forKey: "timerSound")
        showTimerInCompact = d.bool(forKey: "showTimerInCompact")
        replaceSystemHUD = d.bool(forKey: "replaceSystemHUD")
        hudDuration = d.double(forKey: "hudDuration")
        islandSizeMode = IslandSizeMode(rawValue: d.string(forKey: "islandSizeMode") ?? "") ?? .auto
        islandScale = d.double(forKey: "islandScale")
        islandWidthScale = d.double(forKey: "islandWidthScale")
        avoidMenuBarItems = d.bool(forKey: "avoidMenuBarItems")
        otherAppsEnabled = d.bool(forKey: "otherAppsEnabled")
        chargeLimitAlert = d.bool(forKey: "chargeLimitAlert")
        crashAlerts = d.bool(forKey: "crashAlerts")
        debugLogVerbose = d.bool(forKey: "debugLogVerbose")
        haloEnabled = d.bool(forKey: "haloEnabled")
        haloIntensity = d.double(forKey: "haloIntensity")
        hideScreenshotThumbnail = d.bool(forKey: "hideScreenshotThumbnail")
        screenshotPreview = d.bool(forKey: "screenshotPreview")
        recordingIndicator = d.bool(forKey: "recordingIndicator")
        airdropAlerts = d.bool(forKey: "airdropAlerts")
        capsLockIndicator = d.bool(forKey: "capsLockIndicator")
        listeningStats = d.bool(forKey: "listeningStats")
        idleAnimation = IdleAnimation(rawValue: d.string(forKey: "idleAnimation") ?? "") ?? .breathing
        duckDuringSpeech = d.bool(forKey: "duckDuringSpeech")
        duckLevel = d.double(forKey: "duckLevel")
        hideSystemBanners = d.bool(forKey: "hideSystemBanners")
        readNotificationsAloud = d.bool(forKey: "readNotificationsAloud")
        readAloudMessagesOnly = d.bool(forKey: "readAloudMessagesOnly")
        readAloudRate = d.double(forKey: "readAloudRate")
        systemTab = d.bool(forKey: "systemTab")
        mirrorNotifications = d.bool(forKey: "mirrorNotifications")
        privacyIndicators = d.bool(forKey: "privacyIndicators")
        downloadsActivity = d.bool(forKey: "downloadsActivity")
        networkAlerts = d.bool(forKey: "networkAlerts")
        focusIndicator = d.bool(forKey: "focusIndicator")
        liveActivities = d.bool(forKey: "liveActivities")
        haptics = d.bool(forKey: "haptics")
        uiSounds = d.bool(forKey: "uiSounds")
        uiSoundName = d.string(forKey: "uiSoundName") ?? ""
        uiSoundVolume = d.double(forKey: "uiSoundVolume")
        islandTheme = IslandTheme(rawValue: d.string(forKey: "islandTheme") ?? "") ?? .black
        themeColorHex = d.string(forKey: "themeColorHex") ?? ""
        accentHex = d.string(forKey: "accentHex") ?? ""
        islandPosition = IslandPosition(rawValue: d.string(forKey: "islandPosition") ?? "") ?? .center
        showCanvas = d.bool(forKey: "showCanvas")
        liveVisualizer = d.bool(forKey: "liveVisualizer")
        lyricsOffset = d.double(forKey: "lyricsOffset")
        showChargingIndicator = d.bool(forKey: "showChargingIndicator")
        autoUpdate = d.bool(forKey: "autoUpdate")
        notifyTrackChange = d.bool(forKey: "notifyTrackChange")
        lyricsEnabled = d.bool(forKey: "lyricsEnabled")
        softwareVolumeForHDMI = d.bool(forKey: "softwareVolumeForHDMI")
        focusAutomation = d.bool(forKey: "focusAutomation")
        focusOnShortcut = d.string(forKey: "focusOnShortcut") ?? ""
        focusOffShortcut = d.string(forKey: "focusOffShortcut") ?? ""
        countdownMinutes = d.integer(forKey: "countdownMinutes")
        batteryAlerts = d.bool(forKey: "batteryAlerts")
        bluetoothAlerts = d.bool(forKey: "bluetoothAlerts")
        calendarAlerts = d.bool(forKey: "calendarAlerts")
        calendarLeadMinutes = d.integer(forKey: "calendarLeadMinutes")
        shelfEnabled = d.bool(forKey: "shelfEnabled")
    }

    // Lancement au démarrage (SMAppService, macOS 13+)
    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                DebugLog.error("Réglages", "Ouverture au démarrage : \(error)")
            }
        }
    }
}
