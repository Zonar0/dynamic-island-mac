import AppKit
import CoreAudio
import Combine
import SwiftUI

@main
struct DynamicIslandMain {
    @MainActor static var delegate: AppDelegate?

    @MainActor static func main() {
        let app = NSApplication.shared
        if let i = CommandLine.arguments.firstIndex(of: "--airpods-test"), i + 1 < CommandLine.arguments.count {
            let out = CommandLine.arguments[i + 1]
            let name = AudioOutputs.defaultOutputID.flatMap { AudioOutputs.string($0, kAudioObjectPropertyName) }
            var log = "output: \(name ?? "nil")\n"
            let before = ControlCenterBridge.listeningMode(device: name, set: nil)
            log += "before: \(String(describing: before?.current)) available: \(before?.available ?? [])\n"
            if let original = before?.current {
                let target: ListeningMode = original == .noiseCancellation ? .transparency : .noiseCancellation
                usleep(500_000)
                let after = ControlCenterBridge.listeningMode(device: name, set: target)
                log += "set \(target) -> \(String(describing: after?.current))\n"
                usleep(800_000)
                let check = ControlCenterBridge.listeningMode(device: name, set: nil)
                log += "read back -> \(String(describing: check?.current))\n"
                usleep(500_000)
                let restored = ControlCenterBridge.listeningMode(device: name, set: original)
                log += "restore \(original) -> \(String(describing: restored?.current))\n"
            }
            log += ControlCenterBridge.timing.joined(separator: "\n")
            try? log.write(toFile: out, atomically: true, encoding: .utf8)
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--menubar-dump"), i + 1 < CommandLine.arguments.count {
            let scr = NSScreen.screens.first?.frame ?? .zero
            let t0 = Date()
            let m = MenuBarSpace.measure(screens: NSScreen.screens.map(\.frame),
                                         apps: NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0.bundleIdentifier ?? "?") },
                                         frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier, statusInset: nil)
            let out = "screen=\(scr) took=\(Date().timeIntervalSince(t0))s\n" + m.report
            try? out.write(toFile: CommandLine.arguments[i + 1], atomically: true, encoding: .utf8)
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--notif-dump"), i + 1 < CommandLine.arguments.count {
            try? NotificationMirror.dump().write(toFile: CommandLine.arguments[i + 1], atomically: true, encoding: .utf8)
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--safari-js"), i + 1 < CommandLine.arguments.count {
            try? SafariSetup.enableJavaScriptFromAppleEvents().write(toFile: CommandLine.arguments[i + 1], atomically: true, encoding: .utf8)
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--lowpower-test"), i + 1 < CommandLine.arguments.count {
            let before = ProcessInfo.processInfo.isLowPowerModeEnabled
            let t0 = Date()
            let r1 = ControlCenterBridge.setLowPowerMode(!before)
            let d1 = Date().timeIntervalSince(t0)
            usleep(1_500_000)
            let mid = ProcessInfo.processInfo.isLowPowerModeEnabled
            let r2 = ControlCenterBridge.setLowPowerMode(before)
            usleep(1_500_000)
            let after = ProcessInfo.processInfo.isLowPowerModeEnabled
            let log = "before=\(before) set=\(String(describing: r1)) in \(String(format: "%.2f", d1))s mid=\(mid) restore=\(String(describing: r2)) after=\(after)"
            try? log.write(toFile: CommandLine.arguments[i + 1], atomically: true, encoding: .utf8)
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--battery-dump"), i + 1 < CommandLine.arguments.count {
            try? ControlCenterBridge.batteryMenuDump().write(toFile: CommandLine.arguments[i + 1], atomically: true, encoding: .utf8)
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--cc-dump"), i + 2 < CommandLine.arguments.count {
            let report = ControlCenterBridge.diagnostics(press: CommandLine.arguments[i + 2] == "press")
            try? report.write(toFile: CommandLine.arguments[i + 1], atomically: true, encoding: .utf8)
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--ax-dump"), i + 1 < CommandLine.arguments.count {
            var report = SpotifyModes().debugReport()
            report += "\n=== AIRPODS ===\n" + AirPodsController.diagnostics()
            try? report.write(toFile: CommandLine.arguments[i + 1], atomically: true, encoding: .utf8)
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            SnapshotRenderer.run(outputDir: CommandLine.arguments[i + 1])
            return
        }
        DebugLog.beginSession()
        let d = AppDelegate()
        delegate = d
        app.delegate = d
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var selection: SettingsTab = .general
    /// Section à faire défiler puis surligner (résultat de recherche).
    @Published var target: String?
    @Published var highlighted: String?
    @Published var searchQuery = ""
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let settings = AppSettings.shared
    private(set) lazy var media = MediaManager(settings: settings)
    private(set) lazy var pomodoro = PomodoroTimer(settings: settings)
    /// Une île par écran : les notifications sont relayées à toutes.
    private(set) lazy var vm = IslandHub(settings: settings, media: media, pomodoro: pomodoro)
    private let keys = MediaKeyInterceptor()
    private let battery = BatteryMonitor()
    private let bluetooth = BluetoothMonitor()
    private let hotspot = HotspotMonitor()
    private let nav = SettingsNavigation()
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        vm.openSettings = { [weak self] tab in self?.openSettings(tab) }
        vm.start()
        for (name, label) in [(NSWorkspace.willSleepNotification, "Mise en veille"), (NSWorkspace.didWakeNotification, "Réveil")] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: nil) { _ in DebugLog.info("Système", label) }
        }
        DebugLog.info("App", "Accessibilité : \(AXIsProcessTrusted() ? "autorisée" : "non autorisée")")
        DebugLog.info("App", "Écrans : " + NSScreen.screens.map { "\($0.localizedName) \(Int($0.frame.width))×\(Int($0.frame.height))" }.joined(separator: ", "))
        // Session précédente mal terminée : on l'explique dans l'île.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            CrashJournal.shared.checkPreviousSession { exit in self?.showLastExitAlert(exit) }
        }
        // Tests du journal : « --crash-test trap|exception|hang » (après 5 s).
        if let i = CommandLine.arguments.firstIndex(of: "--crash-test"), i + 1 < CommandLine.arguments.count {
            let kind = CommandLine.arguments[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                DebugLog.warn("Test", "Test du journal : \(kind)")
                switch kind {
                case "hang": Thread.sleep(forTimeInterval: 9)
                case "exception": NSException(name: .invalidArgumentException, reason: "Test de plantage (exception)", userInfo: nil).raise()
                case "background":
                    DispatchQueue.global().async { MainActor.assumeIsolated { _ = 1 } }
                default: fatalError("Test de plantage")
                }
            }
        }
        // Diagnostic local : « com.dynamicisland.debug.expand » ouvre l'île (onglet donné) ou la referme (« close »).
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.dynamicisland.debug.expand"), object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                let arg = note.object as? String ?? "media"
                for vm in self?.vm.viewModels ?? [] {
                    if arg == "close" { vm.collapse(); continue }
                    vm.tab = IslandTab(rawValue: arg) ?? .media
                    vm.expand()
                }
            }
        }
        // Diagnostic local : « com.dynamicisland.debug.settings » ouvre les réglages sur une page.
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.dynamicisland.debug.settings"), object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                // « page », « page:section » (défilement) ou « ?texte » (recherche).
                let arg = note.object as? String ?? ""
                if arg.hasPrefix("?") {
                    self?.openSettings(nil)
                    self?.nav.searchQuery = String(arg.dropFirst())
                    return
                }
                let parts = arg.split(separator: ":", maxSplits: 1).map(String.init)
                self?.openSettings(SettingsTab(rawValue: parts.first ?? "") ?? .general)
                if parts.count == 2 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        self?.nav.target = parts[1]
                        self?.nav.highlighted = parts[1]
                    }
                }
            }
        }
        media.onNeedsSpotifyLogin = { [weak self] in self?.openSettings(.media) }
        pomodoro.onPhaseComplete = { [weak self] old, new in self?.phaseCompleted(old, next: new) }
        media.onTrackChange = { [weak self] np in self?.trackChanged(np) }
        pomodoro.onCountdownComplete = { [weak self] minutes in self?.countdownCompleted(minutes) }
        media.start()
        startMonitors()
        Updater.shared.onWillRestart = { ExternalDisplayControl.restore(); SoftwareVolume.shared.stop() }
        Updater.shared.start()


        keys.handler = { [weak self] ev in
            MainActor.assumeIsolated { self?.handleMediaKey(ev) ?? false }
        }
        if settings.replaceSystemHUD { keys.start(prompt: true) }
        ExternalDisplayControl.shared.probe()
        SoftwareVolume.shared.refresh()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { _ in
            ExternalDisplayControl.shared.reapplyIfNeeded()
        }

        updateStatusItem()

        settings.objectWillChange
            .debounce(for: .milliseconds(60), scheduler: RunLoop.main)
            .sink { [weak self] in self?.settingsDidChange() }
            .store(in: &cancellables)
    }

    func applicationWillTerminate(_ notification: Notification) {
        DebugLog.endSession(reason: L("quitter"))
        ListeningStats.shared.save()
        // Retire l'atténuation logicielle éventuelle de l'écran externe.
        ExternalDisplayControl.restore()
        SoftwareVolume.shared.stop()
    }

    /// Micro / caméra, téléchargements, réseau, Concentration, notifications des apps.
    private func startActivityMonitors() {
        PrivacyMonitor.shared.start()
        FocusMonitor.shared.start()
        NetworkMonitor.shared.start()
        if settings.downloadsActivity { DownloadMonitor.shared.start() }
        NotificationMirror.shared.startIfEnabled()
        _ = Speaker.shared
        if settings.screenshotPreview { ScreenshotMonitor.shared.start() }
        Self.applyScreenshotThumbnail(hidden: settings.screenshotPreview && settings.hideScreenshotThumbnail)
        settings.$hideScreenshotThumbnail.combineLatest(settings.$screenshotPreview).dropFirst()
            .sink { hide, preview in Self.applyScreenshotThumbnail(hidden: hide && preview) }
            .store(in: &cancellables)
        if settings.recordingIndicator { RecordingMonitor.shared.start() }
        if settings.airdropAlerts && !settings.downloadsActivity { DownloadMonitor.shared.start() }
        if settings.capsLockIndicator { CapsLockMonitor.shared.start() }

        ScreenshotMonitor.shared.onScreenshot = { [weak self] url in
            guard let self, self.settings.screenshotPreview else { return }
            var a = IslandAlert(id: "shot-\(url.path)", title: L("Capture d'écran"), subtitle: L("Glissez la vignette vers une app"),
                                symbol: "camera.viewfinder", color: .white, fileURL: url,
                                actions: [
                                    AlertAction(id: "open", title: L("Ouvrir"), symbol: "eye") { NSWorkspace.shared.open(url) },
                                    AlertAction(id: "copy", title: L("Copier"), symbol: "doc.on.doc") {
                                        if let img = NSImage(contentsOf: url) {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.writeObjects([img])
                                        }
                                    },
                                    AlertAction(id: "shelf", title: L("Étagère"), symbol: "tray.and.arrow.down") { ShelfStore.shared.add([url]) },
                                    AlertAction(id: "finder", title: L("Finder"), symbol: "folder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    },
                                ])
            a.onTap = { NSWorkspace.shared.open(url) }
            self.vm.showHUD(.alert(a), value: 0, duration: 7)
        }
        DownloadMonitor.shared.onAirDrop = { [weak self] url in
            guard let self, self.settings.airdropAlerts else { return }
            var a = IslandAlert(id: "airdrop-\(url.path)", title: L("Reçu par AirDrop"), subtitle: url.lastPathComponent,
                                symbol: "airplayaudio", color: .blue,
                                actions: [
                                    AlertAction(id: "open", title: L("Ouvrir"), symbol: "arrow.up.forward.app", role: .primary) { NSWorkspace.shared.open(url) },
                                    AlertAction(id: "finder", title: L("Afficher dans le Finder"), symbol: "folder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    },
                                ])
            a.onTap = { NSWorkspace.shared.open(url) }
            self.vm.showHUD(.alert(a), value: 0, duration: 7)
        }
        CapsLockMonitor.shared.onChange = { [weak self] on in
            guard let self, self.settings.capsLockIndicator else { return }
            self.vm.showHUD(.message(title: on ? L("Verrouillage majuscule activé") : L("Verrouillage majuscule désactivé"),
                                     subtitle: on ? L("LES LETTRES SONT EN MAJUSCULES") : L("Minuscules"),
                                     symbol: on ? "capslock.fill" : "capslock", color: on ? .green : .white), value: 0, duration: 1.6)
        }
        settings.$screenshotPreview.dropFirst().sink { on in
            if on { ScreenshotMonitor.shared.start() } else { ScreenshotMonitor.shared.stop() }
        }.store(in: &cancellables)
        settings.$recordingIndicator.dropFirst().sink { on in
            if on { RecordingMonitor.shared.start() } else { RecordingMonitor.shared.stop() }
        }.store(in: &cancellables)
        settings.$capsLockIndicator.dropFirst().sink { on in if on { CapsLockMonitor.shared.start() } }.store(in: &cancellables)
        settings.$airdropAlerts.dropFirst().sink { on in if on { DownloadMonitor.shared.start() } }.store(in: &cancellables)

        DownloadMonitor.shared.onFinished = { [weak self] name in
            guard let self, self.settings.downloadsActivity else { return }
            self.vm.showHUD(.message(title: L("Téléchargement terminé"), subtitle: name,
                                     symbol: "arrow.down.circle.fill", color: .blue), value: 0, duration: 3)
        }
        NetworkMonitor.shared.onEvent = { [weak self] event in
            guard let self, self.settings.networkAlerts else { return }
            switch event {
            case .wifi(let name):
                self.vm.showHUD(.message(title: L("Wi-Fi connecté"), subtitle: name ?? L("Réseau Wi-Fi"),
                                         symbol: "wifi", color: .blue), value: 0, duration: 2.5)
            case .vpn(let on):
                self.vm.showHUD(.message(title: on ? L("VPN connecté") : L("VPN déconnecté"),
                                         subtitle: on ? L("Connexion chiffrée active") : L("Connexion directe"),
                                         symbol: on ? "lock.shield.fill" : "lock.open.fill", color: on ? .green : .orange),
                                value: 0, duration: 2.5)
            case .offline:
                self.vm.showHUD(.message(title: L("Hors ligne"), subtitle: L("Aucune connexion Internet"),
                                         symbol: "wifi.slash", color: .red), value: 0, duration: 2.5)
            }
        }
        FocusMonitor.shared.$activeName.removeDuplicates().dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] name in
                guard let self, self.settings.focusIndicator else { return }
                self.vm.showHUD(.message(title: name == nil ? L("Concentration désactivée") : L("Concentration activée"),
                                         subtitle: name ?? L("Notifications réactivées"),
                                         symbol: name == nil ? "moon" : "moon.fill",
                                         color: Color(red: 0.62, green: 0.52, blue: 1)), value: 0, duration: 2.5)
            }
            .store(in: &cancellables)
        NotificationMirror.shared.onBanner = { [weak self] b in
            guard let self, self.settings.mirrorNotifications else { return }
            self.showNotificationAlert(b)
            if !b.isCall { Speaker.shared.speak(app: b.app, title: b.title, body: b.body) }
        }
        NotificationMirror.shared.onBannerGone = { [weak self] id in
            self?.vm.viewModels.forEach { $0.dismissAlert(id: id) }
        }
        settings.$downloadsActivity.dropFirst().sink { on in
            if on { DownloadMonitor.shared.start() } else { DownloadMonitor.shared.stop() }
        }.store(in: &cancellables)
        settings.$mirrorNotifications.dropFirst().sink { on in
            if on { NotificationMirror.shared.start() } else { NotificationMirror.shared.stop() }
        }.store(in: &cancellables)
    }

    /// Notification d'app dans l'île : clic = ouvrir l'app, « Répondre » pour Messages, Accepter / Refuser pour un appel.
    private func showNotificationAlert(_ b: NotificationMirror.Banner) {
        let appName = b.app.isEmpty ? nil : b.app
        if b.isCall {
            let id = b.id
            let alert = IslandAlert(
                id: id, title: b.title.isEmpty ? L("Appel entrant") : b.title,
                subtitle: b.body.isEmpty ? (b.app.isEmpty ? L("Appel") : b.app) : b.body,
                symbol: "phone.fill", color: .green, appName: appName,
                actions: [
                    AlertAction(id: "decline", title: L("Refuser"), symbol: "phone.down.fill", role: .decline) {
                        NotificationMirror.shared.performCallAction(id: id, matching: ["refuser", "decline", "raccrocher"])
                    },
                    AlertAction(id: "accept", title: L("Accepter"), symbol: "phone.fill", role: .accept) {
                        NotificationMirror.shared.performCallAction(id: id, matching: ["accepter", "accept", L("décrocher"), "answer"])
                    },
                ])
            vm.showHUD(.alert(alert), value: 0, duration: 40)
            return
        }
        let sender = b.title
        var alert = IslandAlert(id: b.id, title: b.title.isEmpty ? b.app : b.title,
                                subtitle: [b.app, b.body].filter { !$0.isEmpty }.joined(separator: " · "),
                                appName: appName)
        alert.onTap = { AppIcon.open(named: appName) }
        if b.app == "Messages" && !sender.isEmpty {
            alert.onReply = { [weak self] text in
                MessagesBridge.reply(to: sender, text: text) { ok, error in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self?.vm.showHUD(.message(title: ok ? L("Message envoyé") : L("Message non envoyé"),
                                                      subtitle: ok ? "À \(sender)" : (error ?? ""),
                                                      symbol: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                                      color: ok ? .green : .orange), value: 0, duration: 2.5)
                        }
                    }
                }
            }
        }
        vm.showHUD(.alert(alert), value: 0, duration: alert.isRich ? 7 : 5)
    }

    /// Vignette flottante de macOS après une capture (en bas à droite) : masquée quand l'île sert d'aperçu.
    static func applyScreenshotThumbnail(hidden: Bool) {
        let d = UserDefaults(suiteName: "com.apple.screencapture")
        let current = d?.object(forKey: "show-thumbnail") as? Bool ?? true
        guard current == hidden else { return }
        d?.set(!hidden, forKey: "show-thumbnail")
        d?.synchronize()
    }

    private func settingsDidChange() {
        updateStatusItem()
        pomodoro.settingsChanged()
        CalendarMonitor.shared.check()
        SoftwareVolume.shared.refresh()
        if settings.replaceSystemHUD { keys.start(prompt: false) } else { keys.stop() }
        vm.refreshFullscreen()
    }

    // MARK: - Touches volume / luminosité

    private func handleMediaKey(_ ev: MediaKeyEvent) -> Bool {
        guard settings.replaceSystemHUD else { return false }
        // Les relâchements sont simplement absorbés pour que macOS n'affiche rien.
        guard ev.isDown else { return true }
        let steps: Float = ev.fine ? 64 : 16

        func stepped(_ current: Float, up: Bool) -> Float {
            max(0, min(1, ((current * steps).rounded() + (up ? 1 : -1)) / steps))
        }

        switch ev.key {
        case .volumeUp, .volumeDown, .mute:
            if SystemVolume.canSetVolume {
                handleSystemVolume(ev.key, stepped: stepped)
            } else {
                // Sortie HDMI (TV, écran) : macOS ne peut pas régler le volume. On tente le DDC de l'écran.
                handleExternalVolume(ev.key, stepped: stepped)
            }
        case .brightnessUp, .brightnessDown:
            let up = ev.key == .brightnessUp
            if let current = DisplayBrightness.get() {
                let b = stepped(current, up: up)
                guard DisplayBrightness.set(b) else { return false }
                vm.showHUD(.brightness, value: Double(b))
            } else {
                // Pas d'écran intégré actif : écran externe (DDC ou atténuation logicielle).
                let ext = ExternalDisplayControl.shared
                guard !ExternalDisplayControl.externalDisplays().isEmpty else { return false }
                let b = stepped(ext.brightness, up: up)
                ext.setBrightness(b)
                vm.showHUD(.brightness, value: Double(b))
            }
        }
        return true
    }

    private func handleSystemVolume(_ key: MediaKey, stepped: (Float, Bool) -> Float) {
        if key == .mute {
            let muted = !SystemVolume.isMuted()
            SystemVolume.setMuted(muted)
            vm.showHUD(.volume(muted: muted), value: Double(SystemVolume.get() ?? 0))
            return
        }
        let current = SystemVolume.get() ?? 0
        let v = stepped(current, key == .volumeUp)
        SystemVolume.set(v)
        if SystemVolume.canMute { SystemVolume.setMuted(v == 0) }
        vm.showHUD(.volume(muted: v == 0), value: Double(v))
    }

    private var externalVolume: Float = 0.5
    private var externalVolumeBeforeMute: Float?

    private func handleExternalVolume(_ key: MediaKey, stepped: (Float, Bool) -> Float) {
        // 1) Écran compatible DDC/CI avec haut-parleurs : volume matériel.
        let ext = ExternalDisplayControl.shared
        if ext.hasDDCVolume || !settings.softwareVolumeForHDMI {
            let target = nextLevel(key, current: externalVolume, stepped: stepped)
            ext.setVolume(target) { [weak self] ok in
                guard let self else { return }
                if ok {
                    self.externalVolume = target
                    self.vm.showHUD(.volume(muted: target == 0), value: Double(target))
                } else {
                    self.showVolumeUnavailable()
                }
            }
            return
        }
        // 2) Sinon (TV Samsung en HDMI…) : volume logiciel appliqué au son envoyé par le Mac.
        let soft = SoftwareVolume.shared
        let target = nextLevel(key, current: soft.level, stepped: stepped)
        vm.showHUD(.volume(muted: target == 0), value: Double(target))
        soft.setLevel(target) { [weak self] ok in
            guard let self, !ok else { return }
            self.vm.showHUD(.message(title: L("Volume logiciel indisponible"),
                                     subtitle: soft.lastError ?? L("Autorisez « Enregistrement audio » dans Réglages Système"),
                                     symbol: "speaker.slash.fill", color: .orange),
                            value: 0, duration: 3)
        }
    }

    private func nextLevel(_ key: MediaKey, current: Float, stepped: (Float, Bool) -> Float) -> Float {
        switch key {
        case .mute:
            if let before = externalVolumeBeforeMute {
                externalVolumeBeforeMute = nil
                return before
            }
            externalVolumeBeforeMute = current
            return 0
        default:
            externalVolumeBeforeMute = nil
            return stepped(current, key == .volumeUp)
        }
    }

    private func showVolumeUnavailable() {
        vm.showHUD(.message(title: L("Volume non réglable depuis le Mac"),
                            subtitle: L("{0} (HDMI) : utilisez sa télécommande", SystemVolume.deviceName),
                            symbol: "speaker.slash.fill", color: .orange),
                   value: 0, duration: 2.2)
    }

    // MARK: - Notifications (titre, batterie, Bluetooth, calendrier)

    private func trackChanged(_ np: NowPlaying) {
        guard settings.notifyTrackChange else { return }
        vm.showTrackBanner(title: np.title, artist: np.artist)
    }

    private func startMonitors() {
        startActivityMonitors()
        battery.onEvent = { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.settings.batteryAlerts else { return }
                switch event {
                case let .reached80(level):
                    guard self.settings.chargeLimitAlert else { return }
                    self.vm.showHUD(.message(title: L("Batterie à {0} %", level),
                                             subtitle: L("Vous pouvez débrancher : rester entre 20 et 80 % préserve la batterie"),
                                             symbol: "battery.75percent", color: .green), value: 0, duration: 4.5)
                case let .plugged(level, charging):
                    // L'estimation « plein dans … » n'est disponible qu'après quelques secondes.
                    let eta = PowerState.shared.minutesToFull.map { L(" · plein dans {0}", PowerState.format(minutes: $0)) } ?? ""
                    self.vm.showHUD(.message(title: charging ? L("En charge") : L("Branché"), subtitle: L("Batterie à {0} %{1}", level, eta),
                                             symbol: "battery.100percent.bolt", color: .green), value: 0, duration: 2.5)
                case let .unplugged(level):
                    let left = PowerState.shared.minutesToEmpty.map { L(" · environ {0}", PowerState.format(minutes: $0)) } ?? ""
                    self.vm.showHUD(.message(title: L("Sur batterie"), subtitle: "\(level) % restants\(left)",
                                             symbol: Self.batterySymbol(level), color: .white), value: 0, duration: 2.5)
                case let .low(level):
                    self.vm.showHUD(.message(title: L("Batterie faible"),
                                             subtitle: LowPowerMode.shared.isOn ? "\(level) % — branchez le chargeur"
                                                 : "\(level) % — branchez le chargeur ou activez l'économie (onglet Système)",
                                             symbol: level <= 10 ? "battery.0percent" : "battery.25percent",
                                             color: level <= 10 ? .red : .orange), value: 0, duration: 4.5)
                    if self.settings.timerSound { NSSound(named: "Funk")?.play() }
                }
            }
        }
        battery.start()

        bluetooth.onConnect = { [weak self] c in
            MainActor.assumeIsolated {
                AirPodsController.shared.refresh()
                guard let self, self.settings.bluetoothAlerts else { return }
                var subtitle = c.battery ?? L("Bluetooth")
                if let mode = AirPodsController.shared.mode, AirPodsController.shared.deviceName == c.name {
                    subtitle += " · \(mode.label)"
                }
                self.vm.showHUD(.message(title: L("{0} connecté", c.name), subtitle: subtitle,
                                         symbol: c.symbol, color: .white), value: 0, duration: 3.5)
            }
        }
        bluetooth.onDisconnect = { [weak self] name in
            MainActor.assumeIsolated {
                AirPodsController.shared.refresh()
                guard let self, self.settings.bluetoothAlerts else { return }
                self.vm.showHUD(.message(title: L("{0} déconnecté", name), subtitle: L("Bluetooth"),
                                         symbol: "antenna.radiowaves.left.and.right.slash", color: .white.opacity(0.7)), value: 0, duration: 2)
            }
        }
        bluetooth.onPhoneConnect = { [weak self] name in
            MainActor.assumeIsolated { self?.hotspot.phoneConnected(name) }
        }
        bluetooth.start()
        AirPodsController.shared.installDebugTrigger()
        AirPodsController.shared.refresh()

        hotspot.onChange = { [weak self] connected, name in
            guard let self, self.settings.bluetoothAlerts else { return }
            if connected {
                self.vm.showHUD(.message(title: L("Partage de connexion"),
                                         subtitle: name.map { L("Connecté à « {0} »", $0) } ?? L("Connecté au partage de connexion de l'iPhone"),
                                         symbol: "personalhotspot", color: Color(red: 0.3, green: 0.85, blue: 0.45)),
                                value: 0, duration: 3)
            } else {
                self.vm.showHUD(.message(title: L("Partage de connexion terminé"), subtitle: name ?? L("Wi-Fi"),
                                         symbol: "personalhotspot.slash", color: .white.opacity(0.7)),
                                value: 0, duration: 2.2)
            }
        }
        hotspot.start()
        SpicetifyLink.shared.start()

        let calendar = CalendarMonitor.shared
        calendar.onReminder = { [weak self] title, start, minutes in
            guard let self else { return }
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            self.vm.showHUD(.message(title: title,
                                     subtitle: minutes > 0 ? L("Dans {0} min · {1}", minutes, f.string(from: start)) : L("Commence maintenant"),
                                     symbol: "calendar", color: Color(red: 1, green: 0.35, blue: 0.35)),
                            value: 0, duration: 5)
            if minutes == 0, self.settings.timerSound { NSSound(named: "Ping")?.play() }
        }
        calendar.start()
    }

    private static func batterySymbol(_ level: Int) -> String {
        switch level {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private func countdownCompleted(_ minutes: Int) {
        if settings.timerSound { NSSound(named: "Glass")?.play() }
        vm.showHUD(.message(title: L("Minuteur terminé ⏰"), subtitle: L("{0} min écoulée{1}", minutes, minutes > 1 ? "s" : ""),
                            symbol: "hourglass", color: PomodoroTimer.countdownColor), value: 0, duration: 6)
    }

    // MARK: - Pomodoro

    private func phaseCompleted(_ old: PomodoroTimer.Phase, next: PomodoroTimer.Phase) {
        if settings.timerSound { NSSound(named: old == .work ? "Glass" : "Hero")?.play() }
        let minutes = pomodoro.duration(for: next) / 60
        let task = pomodoro.taskName.trimmingCharacters(in: .whitespaces)
        let title = old == .work ? (task.isEmpty ? L("Session terminée 🎉") : L("« {0} » : session terminée 🎉", task)) : L("Pause terminée")
        let subtitle = next == .work
            ? L("Au travail : {0} min de concentration", minutes)
            : L("{0} : {1} min", next.label, minutes)
        vm.showHUD(.message(title: title, subtitle: subtitle, symbol: next.symbol, color: next.color), value: 0, duration: 5)
    }

    // MARK: - Barre des menus

    private func updateStatusItem() {
        if settings.showMenuBarIcon {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                item.button?.image = NSImage(systemSymbolName: "capsule.fill", accessibilityDescription: L("Dynamic Island"))
                let menu = NSMenu()
                menu.delegate = self
                item.menu = menu
                statusItem = item
            }
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let header = NSMenuItem(title: L("Dynamic Island"), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        for style in IslandStyle.allCases {
            let item = NSMenuItem(title: L("Style {0}", style.label), action: #selector(selectStyle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = style.rawValue
            item.state = settings.style == style ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())

        let timer = NSMenuItem(title: pomodoro.isRunning ? L("Mettre le minuteur en pause") : L("Démarrer le minuteur"),
                               action: #selector(toggleTimer), keyEquivalent: "")
        timer.target = self
        menu.addItem(timer)
        menu.addItem(.separator())

        let prefs = NSMenuItem(title: L("Réglages…"), action: #selector(openSettingsAction), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)
        let quit = NSMenuItem(title: L("Quitter Dynamic Island"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    @objc private func selectStyle(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let s = IslandStyle(rawValue: raw) { settings.style = s }
    }

    @objc private func toggleTimer() { pomodoro.toggle() }
    /// Explique dans l'île pourquoi la session précédente s'est arrêtée.
    private func showLastExitAlert(_ exit: LastExit) {
        guard settings.crashAlerts else { return }
        let subtitle: String
        switch exit {
        case .clean: return
        case .crash(let r):
            subtitle = r.fixNote ?? [r.title, r.location].compactMap { $0 }.joined(separator: " · ")
        case .hang:
            subtitle = L("L'interface était bloquée quand l'app a été fermée")
        case .unknown:
            subtitle = L("Aucun rapport : fermeture forcée, redémarrage ou coupure du Mac")
        }
        let alert = IslandAlert(
            id: "last-exit", title: exit.title, subtitle: subtitle,
            symbol: "exclamationmark.triangle.fill", color: .orange,
            actions: [
                AlertAction(id: "details", title: L("Voir le journal"), symbol: "stethoscope", role: .primary) { [weak self] in
                    self?.openSettings(.journal)
                },
                AlertAction(id: "ok", title: L("OK")) {},
            ])
        vm.showHUD(.alert(alert), value: 0, duration: 12)
    }

    @objc private func openSettingsAction() { openSettings(nil) }

    // MARK: - Fenêtre de réglages

    func openSettings(_ tab: SettingsTab?) {
        if let tab { nav.selection = tab }
        if settingsWindow == nil {
            let view = SettingsView(settings: settings, api: SpotifyAPI.shared, media: media, nav: nav,
                                    keysActive: { [weak self] in self?.keys.isActive ?? false })
            let hc = NSHostingController(rootView: view)
            let w = NSWindow(contentViewController: hc)
            w.title = L("Réglages — Dynamic Island")
            // Barre de titre intégrée : la barre latérale monte jusqu'en haut (comme les Réglages Système).
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.setContentSize(NSSize(width: 900, height: 680))
            w.minSize = NSSize(width: 860, height: 600)
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        vm.collapseAll()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings(nil)
        return true
    }
}
