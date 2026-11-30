import AppKit

/// Lit les onglets YouTube / YouTube Music des navigateurs via AppleScript (+ JavaScript si autorisé).
/// À utiliser depuis une seule file série.
final class YouTubeBridge: @unchecked Sendable {
    enum Kind { case safari, chromium, arc }

    struct Browser: Equatable {
        let bundleID: String
        let name: String
        let kind: Kind
    }

    static let browsers: [Browser] = [
        Browser(bundleID: "com.apple.Safari", name: "Safari", kind: .safari),
        Browser(bundleID: "com.google.Chrome", name: "Chrome", kind: .chromium),
        Browser(bundleID: "company.thebrowser.Browser", name: "Arc", kind: .arc),
        Browser(bundleID: "com.brave.Browser", name: "Brave", kind: .chromium),
        Browser(bundleID: "com.microsoft.edgemac", name: "Edge", kind: .chromium),
        Browser(bundleID: "com.vivaldi.Vivaldi", name: "Vivaldi", kind: .chromium),
    ]

    static func runningBrowsers() -> [Browser] {
        browsers.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty }
    }

    // JavaScript exécuté dans l'onglet : uniquement des guillemets simples (inséré dans une chaîne AppleScript).
    static let probeJS = """
    (function(){var v=document.querySelector('ytd-reel-video-renderer[is-active] video')||document.querySelector('video.html5-main-video')||document.querySelector('video');if(!v)return '';var q=function(s){var e=document.querySelector(s);return e?(e.innerText||e.textContent||'').trim():'';};var m=location.host.indexOf('music.')===0;var ti=m?q('ytmusic-player-bar .title'):(q('h1.ytd-watch-metadata yt-formatted-string')||q('h1.title'));var ch=m?q('ytmusic-player-bar .byline'):(q('ytd-watch-metadata #owner #channel-name a')||q('#owner #channel-name a')||q('ytd-channel-name a'));var a='';if(m){var i=document.querySelector('ytmusic-player-bar img.image')||document.querySelector('ytmusic-player-bar img');if(i&&i.src)a=i.src;}return JSON.stringify({p:!v.paused&&!v.ended,l:!!v.loop,t:v.currentTime||0,d:isFinite(v.duration)?v.duration:0,ti:ti,ch:ch,a:a});})()
    """

    static let videoExpr = "(document.querySelector('ytd-reel-video-renderer[is-active] video')||document.querySelector('video.html5-main-video')||document.querySelector('video'))"
    static let toggleJS = "(function(){var v=\(videoExpr);if(v){if(v.paused){v.play();}else{v.pause();}}})()"
    static let nextJS = "(function(){var b=document.querySelector('.ytp-next-button')||document.querySelector('ytmusic-player-bar .next-button');if(b)b.click();})()"
    static let previousJS = "(function(){var v=\(videoExpr);if(v&&v.currentTime>3){v.currentTime=0;return;}var b=document.querySelector('ytmusic-player-bar .previous-button');if(b){b.click();}else{history.back();}})()"
    static let toggleLoopJS = "(function(){var v=\(videoExpr);if(v){v.loop=!v.loop;}})()"
    static func seekJS(_ s: Double) -> String {
        "(function(){var v=\(videoExpr);if(v)v.currentTime=\(String(format: "%.2f", s));})()"
    }

    private var scripts: [String: NSAppleScript] = [:]

    func fetch(browsers: [Browser]) -> [YouTubeTab] {
        var result: [YouTubeTab] = []
        for b in browsers {
            let script: NSAppleScript?
            if let s = scripts[b.bundleID] { script = s } else {
                script = NSAppleScript(source: Self.fetchSource(b))
                scripts[b.bundleID] = script
            }
            var err: NSDictionary?
            guard let d = script?.executeAndReturnError(&err), err == nil else { continue }
            guard d.numberOfItems > 0 else { continue }
            for i in 1...d.numberOfItems {
                guard let item = d.atIndex(i), item.numberOfItems >= 5 else { continue }
                let url = item.atIndex(1)?.stringValue ?? ""
                let title = item.atIndex(2)?.stringValue ?? ""
                let js = item.atIndex(3)?.stringValue ?? ""
                let jsFailed = item.atIndex(4)?.booleanValue ?? false
                let active = item.atIndex(5)?.booleanValue ?? false
                if let tab = Self.makeTab(browser: b, url: url, title: title, js: js, jsFailed: jsFailed, active: active) {
                    result.append(tab)
                }
            }
        }
        return result
    }

    /// Exécute du JS dans l'onglet ayant cette URL. Renvoie false si impossible (JS désactivé…).
    @discardableResult
    func run(js: String, on tab: YouTubeTab) -> Bool {
        let url = tab.url.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let exec: String
        switch tab.browser.kind {
        case .safari: exec = "do JavaScript \"\(js)\" in t"
        case .chromium: exec = "execute t javascript \"\(js)\""
        case .arc: exec = "tell t to execute javascript \"\(js)\""
        }
        let source = """
        tell application id "\(tab.browser.bundleID)"
            repeat with w in windows
                try
                    repeat with t in tabs of w
                        if (URL of t) is "\(url)" then
                            \(exec)
                            return true
                        end if
                    end repeat
                end try
            end repeat
        end tell
        return false
        """
        var err: NSDictionary?
        let d = NSAppleScript(source: source)?.executeAndReturnError(&err)
        return err == nil && (d?.booleanValue ?? false)
    }

    // MARK: - Construction

    private static func fetchSource(_ b: Browser) -> String {
        let titleProp = b.kind == .safari ? "name" : "title"
        let activeSetup: String
        let activeTest: String
        let exec: String
        switch b.kind {
        case .safari:
            activeSetup = "set activeKey to index of current tab of w"
            activeTest = "(index of t) is activeKey"
            exec = "set js to do JavaScript \"\(probeJS)\" in t"
        case .chromium:
            activeSetup = "set activeKey to id of active tab of w"
            activeTest = "(id of t) is activeKey"
            exec = "set js to execute t javascript \"\(probeJS)\""
        case .arc:
            activeSetup = "set activeKey to id of active tab of w"
            activeTest = "(id of t) is activeKey"
            exec = "tell t to set js to execute javascript \"\(probeJS)\""
        }
        return """
        if application id "\(b.bundleID)" is running then
            tell application id "\(b.bundleID)"
                set out to {}
                set wi to 0
                repeat with w in windows
                    set wi to wi + 1
                    try
                        set activeKey to missing value
                        try
                            \(activeSetup)
                        end try
                        repeat with t in tabs of w
                            set u to URL of t
                            if u is missing value then set u to ""
                            if (u contains "youtube.com/watch") or (u contains "youtube.com/shorts/") or (u contains "music.youtube.com") then
                                set js to ""
                                set jsFailed to false
                                try
                                    \(exec)
                                    if js is missing value then set js to ""
                                on error
                                    set jsFailed to true
                                end try
                                set isActive to false
                                try
                                    set isActive to ((wi is 1) and (\(activeTest)))
                                end try
                                set tt to \(titleProp) of t
                                if tt is missing value then set tt to ""
                                set end of out to {u, tt, js, jsFailed, isActive}
                            end if
                        end repeat
                    end try
                end repeat
                return out
            end tell
        end if
        return {}
        """
    }

    static func videoID(from url: String) -> String? {
        guard let comps = URLComponents(string: url) else { return nil }
        if let v = comps.queryItems?.first(where: { $0.name == "v" })?.value, !v.isEmpty { return v }
        let parts = comps.path.split(separator: "/")
        if let i = parts.firstIndex(of: "shorts"), i + 1 < parts.count { return String(parts[i + 1]) }
        return nil
    }

    private static func cleanTitle(_ t: String) -> String {
        var s = t
        if let r = s.range(of: #"^\(\d+\)\s*"#, options: .regularExpression) { s.removeSubrange(r) }
        for suffix in [" - YouTube Music", " - YouTube"] where s.hasSuffix(suffix) {
            s.removeLast(suffix.count)
        }
        return s.isEmpty ? "YouTube" : s
    }

    private static func makeTab(browser: Browser, url: String, title: String, js: String,
                                jsFailed: Bool, active: Bool) -> YouTubeTab? {
        var info: [String: Any] = [:]
        if !js.isEmpty, let data = js.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            info = obj
        }
        let jsOK = !jsFailed
        if jsOK && info.isEmpty { return nil } // pas de lecteur vidéo sur la page
        let isMusic = url.contains("music.youtube.com")
        let vid = videoID(from: url)

        let jsTitle = (info["ti"] as? String) ?? ""
        let name = jsTitle.isEmpty ? cleanTitle(title) : jsTitle
        var artist = (info["ch"] as? String) ?? ""
        if let first = artist.components(separatedBy: " • ").first { artist = first }
        if artist.isEmpty { artist = isMusic ? "YouTube Music" : "YouTube" }

        var art: URL?
        if let a = info["a"] as? String, !a.isEmpty { art = URL(string: a) }
        if art == nil, let vid { art = URL(string: "https://i.ytimg.com/vi/\(vid)/mqdefault.jpg") }

        let np = NowPlaying(
            source: .youtube(browser: browser.name),
            id: vid ?? url,
            title: name,
            artist: artist,
            artworkURL: art,
            isPlaying: jsOK ? ((info["p"] as? Bool) ?? false) : true,
            duration: (info["d"] as? Double) ?? 0,
            position: (info["t"] as? Double) ?? 0,
            fetchedAt: Date()
        )
        return YouTubeTab(info: np, browser: browser, url: url, jsAvailable: jsOK, isFrontActive: active,
                          loop: (info["l"] as? Bool) ?? false)
    }
}

/// Envoie une touche média système (lecture/suivant/précédent) — repli si le JS est désactivé.
enum SystemMediaKey {
    static let play: Int32 = 16, next: Int32 = 17, previous: Int32 = 18

    static func post(_ key: Int32) {
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = Int((key << 16) | ((down ? 0xA : 0xB) << 8))
            let ev = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags,
                                        timestamp: 0, windowNumber: 0, context: nil,
                                        subtype: 8, data1: data1, data2: -1)
            ev?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}
