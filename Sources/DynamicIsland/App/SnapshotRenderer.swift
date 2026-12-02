import AppKit
import SwiftUI

/// `DynamicIsland --snapshot <dossier>` : rend les différents états de l'île en PNG (vérification visuelle).
@MainActor
enum SnapshotRenderer {
    static func run(outputDir: String) {
        try? FileManager.default.createDirectory(atPath: outputDir, withIntermediateDirectories: true)
        let settings = AppSettings.shared
        let media = MediaManager(settings: settings)
        let pomodoro = PomodoroTimer(settings: settings)
        let vm = IslandViewModel(settings: settings, media: media, pomodoro: pomodoro)
        vm.compactHeight = 30
        // Encoche simulée (defaults debugFakeNotch) : rend les états comme sur un MacBook à encoche.
        if let fake = IslandWindowController.debugFakeNotch {
            vm.physicalNotchWidth = fake.width
            vm.compactHeight = fake.height
        }
        let savedStyle = settings.style
        // Mode « images propres » (README) : sans les vues AppKit (halo, égaliseur), que ImageRenderer ne sait pas dessiner.
        let clean = ProcessInfo.processInfo.environment["DI_CLEAN_SNAPSHOTS"] == "1" || CommandLine.arguments.contains("--clean")
        let savedHalo = settings.haloEnabled, savedEq = settings.showEqualizer
        if clean { settings.haloEnabled = false; settings.showEqualizer = false }
        vm.isSnapshot = clean


        let art = NSImage(size: NSSize(width: 300, height: 300), flipped: false) { r in
            NSGradient(colors: [.systemPink, .systemOrange])!.draw(in: r, angle: 45)
            return true
        }
        let song = NowPlaying(source: .spotify, id: "spotify:track:abc", title: "Blinding Lights",
                              artist: "The Weeknd", artworkURL: nil, isPlaying: true,
                              duration: 200, position: 74, fetchedAt: Date())

        func shot(_ name: String) {
            let base = IslandRootView(vm: vm, settings: settings)
                .frame(width: vm.canvasSize.width, height: vm.canvasSize.height)
            let view: AnyView
            if clean {
                // Cadrage serré sur l'île, sur un fond de bureau coloré.
                let w = vm.size.width + 90, h = vm.size.height + vm.topOffset + 46
                view = AnyView(base
                    .frame(width: w, height: h, alignment: .top)
                    .clipped()
                    .background(LinearGradient(colors: [Color(red: 0.36, green: 0.42, blue: 0.95), Color(red: 0.72, green: 0.36, blue: 0.88)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing))
                    .environment(\.colorScheme, .dark))
            } else {
                view = AnyView(base
                    .background(LinearGradient(colors: [Color(white: 0.85), Color(white: 0.6)], startPoint: .top, endPoint: .bottom))
                    .environment(\.colorScheme, .dark))
            }
            let r = ImageRenderer(content: view)
            r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: "\(outputDir)/\(name).png"))
            }
        }

        func zoomShot(_ name: String, zoom: CGFloat) {
            vm.zoom = zoom
            let c = vm.canvasSize
            let view = ZoomedIslandRoot(vm: vm, settings: settings)
                .frame(width: c.width * zoom, height: c.height * zoom)
                .background(Color(white: 0.7))
                .environment(\.colorScheme, .dark)
            let r = ImageRenderer(content: view)
            r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: "\(outputDir)/\(name).png"))
            }
            vm.zoom = 1
        }

        media.debugExtras(
            lyrics: .synced([LyricLine(time: 50, text: "And did it my way"),
                             LyricLine(time: 60, text: "I've been tryna call, I've been on my own for long enough"),
                             LyricLine(time: 70, text: "Maybe you can show me how to love, maybe"),
                             LyricLine(time: 80, text: "I'm going through withdrawals"),
                             LyricLine(time: 88, text: "You don't even have to do too much"),
                             LyricLine(time: 95, text: "You can turn me on with just a touch, baby")]),
            queue: [SpotifyAPI.QueueItem(id: "a", title: "Save Your Tears", artist: "The Weeknd", imageURL: nil),
                    SpotifyAPI.QueueItem(id: "b", title: "Levitating", artist: "Dua Lipa", imageURL: nil),
                    SpotifyAPI.QueueItem(id: "c", title: "As It Was", artist: "Harry Styles", imageURL: nil)],
            volume: 72)
        media.debugModes(shuffle: .smart, repeatMode: .track)
        let configs: [(CGFloat, CGFloat, CGFloat, String)] = [(1.0, 1.0, .infinity, ""), (1.3, 1.3, .infinity, "-x130"),
                                                               (0.7, 0.6, 150, "-small")]
        for (scale, widthScale, maxCompact, suffix) in configs {
        IslandMetrics.scale = scale
        IslandMetrics.widthScale = widthScale
        vm.maxCompactWidth = maxCompact
        for style in IslandStyle.allCases {
            settings.style = style
            let p = style.rawValue + suffix
            media.debugInject(nil, artwork: nil, liked: nil)
            vm.collapse(); shot("\(p)-1-idle")
            vm.presentation = .expanded; vm.tab = .media; shot("\(p)-1b-expanded-empty"); vm.presentation = .compact
            media.debugInject(song, artwork: art, liked: true)
            shot("\(p)-2-compact-media")
            zoomShot("\(p)-2z-compact-media-zoom067", zoom: 0.667)
            zoomShot("\(p)-2z-compact-media-zoom150", zoom: 1.5)
            pomodoro.debugSet(remaining: 17 * 60 + 42, running: true, sessions: 2)
            shot("\(p)-3-compact-media-timer")
            vm.presentation = .expanded; vm.tab = .media; shot("\(p)-4-expanded-media")
            media.debugInject(song, artwork: art, liked: false)
            shot("\(p)-5-expanded-media-notliked")
            vm.mediaExtra = .lyrics; shot("\(p)-5b-lyrics")
            media.debugInject(NowPlaying(source: .spotify, id: "spotify:track:abc", title: "Blinding Lights", artist: "The Weeknd",
                                         artworkURL: nil, isPlaying: false, duration: 200, position: 61.9, fetchedAt: Date()),
                              artwork: art, liked: false)
            shot("\(p)-5b2-lyrics-midline")
            media.debugInject(song, artwork: art, liked: false)
            vm.mediaExtra = .queue; shot("\(p)-5c-queue")
            vm.mediaExtra = .sound; shot("\(p)-5d-sound")
            vm.mediaExtra = nil
            vm.tab = .shelf; shot("\(p)-5e-shelf")
            vm.tab = .system; shot("\(p)-5f-system")
            vm.tab = .media
            let savedTheme = settings.islandTheme
            settings.islandTheme = .artwork; shot("\(p)-5g-theme-artwork")
            settings.islandTheme = savedTheme
            vm.tab = .timer; shot("\(p)-6-expanded-timer")
            pomodoro.reset(); pomodoro.reset(); shot("\(p)-6b-expanded-timer-idle")
            pomodoro.setMode(.countdown); shot("\(p)-6c-countdown")
            pomodoro.setMode(.stopwatch); shot("\(p)-6d-stopwatch")
            pomodoro.setMode(.pomodoro)
            media.debugInject(nil, artwork: nil, liked: nil)
            vm.presentation = .compact
            settings.hideWhenIdle = true; shot("\(p)-0-hidden-idle"); settings.hideWhenIdle = false
            media.debugInject(song, artwork: art, liked: false)
            vm.presentation = .compact
            vm.showHUD(.volume(muted: false), value: 0.62, duration: 60); shot("\(p)-7-hud-volume")
            vm.showHUD(.brightness, value: 0.35, duration: 60); shot("\(p)-8-hud-brightness")
            vm.showHUD(.message(title: "Session terminée 🎉", subtitle: "Pause courte : 5 min",
                                symbol: "cup.and.saucer.fill", color: .green), value: 0, duration: 60)
            shot("\(p)-9-hud-message")
            vm.showHUD(.track(title: "Save Your Tears (Remix) with Ariana Grande", artist: "The Weeknd"), value: 0, duration: 60)
            shot("\(p)-9b-track-banner")
            var msg = IslandAlert(id: "m1", title: "Léa", subtitle: "Messages · On se retrouve à 19 h ?", appName: "Messages")
            msg.onReply = { _ in }
            vm.showHUD(.alert(msg), value: 0, duration: 60); shot("\(p)-9c-alert-message")
            vm.showHUD(.alert(IslandAlert(id: "c1", title: "Maman", subtitle: "Appel audio iPhone", symbol: "phone.fill", color: .green,
                                          actions: [AlertAction(id: "d", title: "Refuser", symbol: "phone.down.fill", role: .decline) {},
                                                    AlertAction(id: "a", title: "Accepter", symbol: "phone.fill", role: .accept) {}])),
                       value: 0, duration: 60); shot("\(p)-9d-alert-call")
            vm.showHUD(.alert(IslandAlert(id: "s1", title: "Capture d'écran", subtitle: "Glissez la vignette vers une app",
                                          symbol: "camera.viewfinder", color: .white,
                                          actions: [AlertAction(id: "o", title: "Ouvrir", symbol: "eye") {},
                                                    AlertAction(id: "c", title: "Copier", symbol: "doc.on.doc") {},
                                                    AlertAction(id: "s", title: "Étagère", symbol: "tray.and.arrow.down") {},
                                                    AlertAction(id: "f", title: "Finder", symbol: "folder") {}])),
                       value: 0, duration: 60); shot("\(p)-9e-alert-screenshot")
            pomodoro.debugSet(remaining: 25 * 60, running: false, sessions: 0)
            vm.hideHUD()
            // Indicateur de charge
            PowerState.shared.update(BatteryMonitor.State(level: 64, onAC: true, charging: true))
            media.debugInject(nil, artwork: nil, liked: nil)
            vm.presentation = .compact; shot("\(p)-c1-charging-idle")
            media.debugInject(song, artwork: art, liked: true)
            shot("\(p)-c2-charging-media")
            vm.presentation = .expanded; vm.tab = .media; vm.mediaExtra = .lyrics; shot("\(p)-c3-charging-expanded-lyrics")
            vm.mediaExtra = nil; vm.presentation = .compact
            PowerState.shared.update(BatteryMonitor.State(level: 64, onAC: false, charging: false))
        }
        }
        IslandMetrics.scale = 1; IslandMetrics.widthScale = 1; vm.maxCompactWidth = .infinity
        settings.style = savedStyle
        settings.haloEnabled = savedHalo
        settings.showEqualizer = savedEq
        // Le processus s'arrête juste après : on force l'écriture des réglages rétablis.
        UserDefaults.standard.synchronize()
    }
}
