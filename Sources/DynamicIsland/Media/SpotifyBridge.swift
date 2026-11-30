import AppKit

/// Pilotage de l'app Spotify via AppleScript. À utiliser depuis une seule file série.
final class SpotifyBridge: @unchecked Sendable {
    static let bundleID = "com.spotify.client"

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Volume interne de Spotify (0…100) lu au dernier relevé.
    private(set) var lastVolume: Int?

    private lazy var stateScript: NSAppleScript? = NSAppleScript(source: """
    if application id "com.spotify.client" is running then
        tell application id "com.spotify.client"
            set pState to (player state as string)
            if pState is "stopped" then return {"stopped"}
            set curTrack to current track
            set artURL to ""
            try
                set artURL to artwork url of curTrack
            end try
            if artURL is missing value then set artURL to ""
            return {pState, (name of curTrack), (artist of curTrack), (album of curTrack), artURL, (id of curTrack), (duration of curTrack), (player position), (sound volume)}
        end tell
    end if
    return {}
    """)

    func fetch() -> NowPlaying? {
        var err: NSDictionary?
        let t0 = Date()
        guard let d = stateScript?.executeAndReturnError(&err), err == nil, d.numberOfItems >= 8 else { return nil }
        // La position a été lue pendant l'aller-retour Apple Event : on la date au milieu de celui-ci.
        let stamp = t0.addingTimeInterval(Date().timeIntervalSince(t0) / 2)
        func str(_ i: Int) -> String { d.atIndex(i)?.stringValue ?? "" }
        func num(_ i: Int) -> Double {
            guard let item = d.atIndex(i) else { return 0 }
            let v = item.doubleValue
            if v != 0 { return v }
            return Double((item.stringValue ?? "").replacingOccurrences(of: ",", with: ".")) ?? 0
        }
        let state = str(1)
        let name = str(2)
        guard !name.isEmpty else { return nil }
        let id = str(6)
        let artist = str(3).isEmpty ? str(4) : str(3)
        lastVolume = d.numberOfItems >= 9 ? Int(num(9)) : nil
        return NowPlaying(
            source: .spotify,
            id: id,
            title: name,
            artist: id.hasPrefix("spotify:ad:") ? "Publicité" : artist,
            artworkURL: URL(string: str(5)),
            isPlaying: state == "playing",
            duration: num(7) / 1000.0,
            position: num(8),
            fetchedAt: stamp
        )
    }

    @discardableResult
    func run(_ command: String) -> Bool {
        var err: NSDictionary?
        NSAppleScript(source: """
        if application id "com.spotify.client" is running then
            tell application id "com.spotify.client" to \(command)
        end if
        """)?.executeAndReturnError(&err)
        return err == nil
    }

    func playPause() { run("playpause") }
    func next() { run("next track") }
    func previous() { run("previous track") }
    func setVolume(_ v: Int) { run("set sound volume to \(max(0, min(100, v)))") }
    func seek(to seconds: Double) { run("set player position to \(String(format: "%.2f", seconds))") }
}
