import AppKit

/// « À l'écoute » de macOS (toutes les apps : Apple Music, Podcasts, VLC, Deezer / SoundCloud / Twitch dans
/// le navigateur…). Depuis macOS 15.4, seul un binaire Apple peut lire MediaRemote : on charge donc un petit
/// module (libDINowPlaying.dylib) dans /usr/bin/perl, qui nous écrit l'état en JSON et reçoit nos commandes.
@MainActor
final class SystemNowPlaying {
    static let shared = SystemNowPlaying()

    struct Info: Equatable {
        var bundleID: String
        var appName: String
        var title: String
        var artist: String
        var album: String
        var duration: Double
        var elapsed: Double
        var timestamp: Date
        var isPlaying: Bool
        var artworkID: String
        var isVideo: Bool
    }

    private(set) var info: Info?
    /// Le pont tourne et a déjà répondu : on peut se fier à lui pour savoir quelle app joue.
    private(set) var isReliable = false
    private(set) var artwork: (key: String, image: NSImage)?
    var onChange: () -> Void = {}

    private var process: Process?
    private var stdinPipe: Pipe?
    private var buffer = Data()
    private var restartDelay: Double = 1
    private var stopped = false

    func start() {
        stopped = false
        guard process == nil,
              let dylib = Bundle.main.path(forResource: "libDINowPlaying", ofType: "dylib"),
              let script = Bundle.main.path(forResource: "nowplaying", ofType: "pl") else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [script, dylib]
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardInput = inp
        p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.consume(data) } }
        }
        p.terminationHandler = { [weak self] proc in
            DebugLog.warn("ÀLécoute", "Le pont MediaRemote (perl) s'est arrêté (code \(proc.terminationStatus)).")
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.process = nil
                    self.isReliable = false
                    guard !self.stopped else { return }
                    // Relance progressive si le pont s'arrête.
                    let d = self.restartDelay
                    self.restartDelay = min(60, d * 2)
                    DispatchQueue.main.asyncAfter(deadline: .now() + d) { MainActor.assumeIsolated { self.start() } }
                }
            }
        }
        do {
            try p.run()
            process = p
            stdinPipe = inp
        } catch {
            process = nil
        }
    }

    func stop() {
        stopped = true
        process?.terminate()
        process = nil
        if info != nil { info = nil; onChange() }
    }

    func send(_ command: String) {
        guard let h = stdinPipe?.fileHandleForWriting else { return }
        try? h.write(contentsOf: Data((command + "\n").utf8))
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            handle(obj)
        }
    }

    private func handle(_ o: [String: Any]) {
        guard (o["type"] as? String) == "info" else {
            if (o["type"] as? String) == "ready" { restartDelay = 1; isReliable = true }
            return
        }
        let title = o["title"] as? String ?? ""
        guard !title.isEmpty, let bundle = o["bundle"] as? String else {
            if info != nil { info = nil; onChange() }
            return
        }
        let rate = (o["rate"] as? Double) ?? 0
        let playing = (o["playing"] as? Bool) ?? (rate > 0)
        let ts = (o["timestamp"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date()
        let artID = (o["artworkID"] as? String) ?? ""
        let new = Info(bundleID: bundle,
                       appName: o["appName"] as? String ?? bundle,
                       title: title,
                       artist: o["artist"] as? String ?? (o["album"] as? String ?? ""),
                       album: o["album"] as? String ?? "",
                       duration: (o["duration"] as? Double) ?? 0,
                       elapsed: (o["elapsed"] as? Double) ?? 0,
                       timestamp: ts,
                       isPlaying: playing,
                       artworkID: artID,
                       isVideo: ((o["mediaType"] as? String) ?? "").contains("Video"))
        if let b64 = o["artwork"] as? String, let data = Data(base64Encoded: b64), let img = NSImage(data: data) {
            artwork = (key: "\(bundle)|\(artID)|\(title)", image: img)
        } else if (o["hasArtwork"] as? Bool) == false {
            artwork = nil
        }
        if new != info {
            info = new
            onChange()
        }
    }
}
