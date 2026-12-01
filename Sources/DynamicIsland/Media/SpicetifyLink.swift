import AppKit
import Network

/// Lien avec l'extension Spicetify « Dynamic Island » installée dans Spotify.
///
/// Spotify n'expose la lecture aléatoire intelligente et la répétition d'un titre ni en AppleScript, ni dans
/// son API Web, ni à l'Accessibilité. L'extension, qui tourne dans Spotify, lit et actionne directement ses
/// boutons, et dialogue avec l'app par un WebSocket local (127.0.0.1:8976 uniquement).
@MainActor
final class SpicetifyLink: ObservableObject {
    static let shared = SpicetifyLink()
    static let port: UInt16 = 8976

    @Published private(set) var connected = false
    @Published private(set) var shuffle: ShuffleMode?
    @Published private(set) var repeatMode: RepeatMode?
    @Published private(set) var smartAvailable = false
    @Published private(set) var installStatus = ""
    @Published private(set) var installing = false
    /// Pochette animée (Canvas) du titre en cours : (URI du titre, URL de la vidéo).
    @Published private(set) var canvas: (track: String, url: URL)?
    @Published private(set) var playlists: [PlaylistItem] = []
    /// Version de l'extension installée dans Spotify (2 = playlists et Canvas).
    @Published private(set) var extensionVersion = 0
    static let currentExtensionVersion = 2
    var needsExtensionUpdate: Bool { connected && extensionVersion < Self.currentExtensionVersion }
    @Published private(set) var playlistsLoading = false
    /// Résultat du dernier ajout à une playlist.
    var onAdded: (Bool, String?) -> Void = { _, _ in }

    struct PlaylistItem: Identifiable, Equatable {
        let id: String   // URI
        let name: String
        let image: URL?
    }

    private var listener: NWListener?
    private var connection: NWConnection?

    // MARK: - Serveur WebSocket

    func start() {
        // Déclencheur de test local (diagnostic) : notification distribuée « com.dynamicisland.debug.shuffle ».
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.dynamicisland.debug.cmd"), object: nil, queue: .main) { [weak self] note in
            let parts = (note.object as? String ?? "").split(separator: ":").map(String.init)
            guard parts.count == 2 else { return }
            MainActor.assumeIsolated {
                self?.debugLog("debug trigger \(parts)")
                if parts[0] == "shuffle" { self?.setShuffle(parts[1] == "smart" ? .smart : (parts[1] == "on" ? .on : .off)) }
                if parts[0] == "playlists" { self?.loadPlaylists() }
                if parts[0] == "repeat" { self?.setRepeat(parts[1] == "track" ? .track : (parts[1] == "context" ? .context : .off)) }
            }
        }
        guard listener == nil else { return }
        let params = NWParameters.tcp
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params) else { return }
        l.newConnectionHandler = { [weak self] conn in
            Task { @MainActor in self?.accept(conn) }
        }
        l.start(queue: .main)
        listener = l
    }

    private func accept(_ conn: NWConnection) {
        debugLog("accept new connection (previous: \(connection != nil))")
        connection?.cancel()
        connection = conn
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            Task { @MainActor in
                guard let self, let conn, conn === self.connection else { return }
                switch state {
                case .ready:
                    self.connected = true
                    DebugLog.info("Spicetify", "Extension Spotify connectée.")
                case .failed, .cancelled:
                    if self.connected { DebugLog.info("Spicetify", "Extension Spotify déconnectée.") }
                    self.connected = false
                    self.connection = nil
                default: break
                }
            }
        }
        conn.start(queue: .main)
        receive(on: conn)
    }

    private func receive(on conn: NWConnection) {
        conn.receiveMessage { [weak self] data, _, _, error in
            Task { @MainActor in
                guard let self else { return }
                if let data, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    self.handle(obj)
                }
                if error == nil, conn === self.connection { self.receive(on: conn) }
            }
        }
    }

    private func handle(_ obj: [String: Any]) {
        switch obj["type"] as? String {
        case "playlists":
            playlistsLoading = false
            debugLog("playlists received: \((obj["items"] as? [Any])?.count ?? -1)")
            playlists = ((obj["items"] as? [[String: Any]]) ?? []).compactMap { d in
                guard let uri = d["uri"] as? String else { return nil }
                return PlaylistItem(id: uri, name: d["name"] as? String ?? L("Playlist"),
                                    image: (d["image"] as? String).flatMap(URL.init(string:)))
            }
            return
        case "added":
            onAdded((obj["ok"] as? Bool) ?? false, obj["playlist"] as? String)
            return
        case "state": break
        default: return
        }
        if let t = obj["canvasTrack"] as? String, let u = (obj["canvas"] as? String).flatMap(URL.init(string:)) {
            if canvas?.url != u { canvas = (t, u) }
        } else if canvas != nil {
            canvas = nil
        }
        // Journal de diagnostic (dernier état reçu de l'extension).
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]) {
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DynamicIsland")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: dir.appendingPathComponent("spicetify-state.json"))
        }
        connected = true
        let v = (obj["version"] as? Int) ?? 1
        if v != extensionVersion { extensionVersion = v }
        switch obj["shuffle"] as? String {
        case "smart": shuffle = .smart
        case "on": shuffle = .on
        case "off": shuffle = .off
        default: break
        }
        switch obj["repeat"] as? String {
        case "track": repeatMode = .track
        case "context": repeatMode = .context
        case "off": repeatMode = .off
        default: break
        }
        smartAvailable = (obj["smartAvailable"] as? Bool) ?? false
    }

    func debugLog(_ line: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DynamicIsland/link.log")
        let entry = "\(Date()) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(entry.utf8)); try? h.close() }
        else { try? entry.write(to: url, atomically: true, encoding: .utf8) }
    }

    private func send(_ obj: [String: Any]) {
        debugLog("send \(obj) connection=\(connection != nil) state=\(String(describing: connection?.state))")
        guard let conn = connection, let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "cmd", metadata: [meta])
        conn.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { [weak self] err in
            if let err { Task { @MainActor in self?.debugLog("send error \(err)") } }
        })
    }

    func setShuffle(_ mode: ShuffleMode) {
        shuffle = mode
        send(["cmd": "shuffle", "mode": mode == .smart ? "smart" : (mode == .on ? "on" : "off")])
    }

    func setRepeat(_ mode: RepeatMode) {
        repeatMode = mode
        send(["cmd": "repeat", "mode": mode == .track ? "track" : (mode == .context ? "context" : "off")])
    }

    func requestState() { send(["cmd": "get"]) }

    func loadPlaylists() {
        guard connected else { return }
        playlistsLoading = true
        send(["cmd": "playlists"])
    }

    func add(track: String, toPlaylist playlist: String) {
        send(["cmd": "addToPlaylist", "track": track, "playlist": playlist])
    }

    // MARK: - Installation de l'extension

    static var spicetifyBinary: String? {
        let candidates = ["\(NSHomeDirectory())/.spicetify/spicetify", "/opt/homebrew/bin/spicetify", "/usr/local/bin/spicetify"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var isSpicetifyInstalled: Bool { spicetifyBinary != nil }

    static func stripANSI(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
    }

    /// Copie l'extension, l'ajoute à la config Spicetify et réapplique Spicetify (Spotify redémarre).
    func installExtension() {
        guard let bin = Self.spicetifyBinary else {
            installStatus = L("Spicetify introuvable (attendu dans ~/.spicetify).")
            return
        }
        guard let ext = Bundle.main.path(forResource: "dynamicIsland", ofType: "js") else {
            installStatus = L("Fichier de l'extension absent de l'app.")
            return
        }
        installing = true
        installStatus = L("Installation… Spotify va redémarrer.")
        let dir = "\(NSHomeDirectory())/.config/spicetify/Extensions"
        let q = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        // Après une mise à jour de Spotify, Spicetify doit refaire sa sauvegarde : on enchaîne les variantes.
        let script = """
        mkdir -p \(q(dir)) && cp \(q(ext)) \(q(dir))/dynamicIsland.js || exit 1
        S=\(q(bin))
        $S config extensions 2>/dev/null | grep -q dynamicIsland.js || $S -q config extensions dynamicIsland.js
        $S backup apply </dev/null 2>&1 | tr '\\r' '\\n' | grep -iE "error|success.*Applied|backup" | tail -3
        $S path >/dev/null 2>&1; [ -d /Applications/Spotify.app/Contents/Resources/Apps/xpui ] || { echo "Spicetify n'a pas pu modifier Spotify : autorisez DynamicIsland dans Réglages Système › Confidentialité et sécurité › Gestion des apps."; exit 2; }
        sleep 2; pgrep -x Spotify >/dev/null || open -a Spotify
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-c", script]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.terminationHandler = { proc in
            let log = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let ok = proc.terminationStatus == 0
            Task { @MainActor in
                self.installing = false
                self.installStatus = ok
                    ? L("Extension installée ✓ — elle se connecte dès que Spotify a redémarré.")
                    : L("Échec : ") + Self.stripANSI(log).split(separator: "\n").suffix(2).joined(separator: " ")
            }
        }
        do { try p.run() } catch {
            installing = false
            installStatus = L("Impossible de lancer Spicetify : {0}", error.localizedDescription)
        }
    }
}
