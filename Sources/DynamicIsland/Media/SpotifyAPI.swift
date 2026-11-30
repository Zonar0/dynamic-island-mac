import AppKit
import CryptoKit
import Foundation
import Network
import Security

extension Notification.Name {
    static let spotifyAuthChanged = Notification.Name("DynamicIsland.spotifyAuthChanged")
}

enum SpotifyAPIError: LocalizedError {
    case notConnected
    case missingClientID
    case http(Int, String?)

    var errorDescription: String? {
        switch self {
        case .notConnected: return L("Spotify non connecté")
        case .missingClientID: return L("Client ID manquant")
        case let .http(code, msg): return L("HTTP {0}{1}", code, msg.map { " – \($0)" } ?? "")
        }
    }
}

/// Web API Spotify (OAuth PKCE) — uniquement pour lire/modifier les « Titres likés ».
/// Endpoints 2026 : GET /me/library/contains, PUT /me/library, DELETE /me/library (paramètre `uris`).
@MainActor
final class SpotifyAPI: ObservableObject {
    static let shared = SpotifyAPI()
    static let port: UInt16 = 8765
    static let redirectURI = "http://127.0.0.1:8765/callback"
    static let scopes = "user-library-read user-library-modify user-read-playback-state"

    @Published private(set) var isConnected: Bool
    @Published private(set) var isAuthorizing = false
    @Published private(set) var status = ""

    private var accessToken: String?
    private var expiry = Date.distantPast
    private var refreshToken: String?
    private var server: LoopbackServer?
    private var pendingVerifier: String?
    private var pendingState: String?

    private init() {
        // Jeton dans un fichier privé (et non le trousseau) : aucune demande d'accès à chaque nouvelle version.
        refreshToken = TokenStore.get("refresh_token")
        isConnected = refreshToken != nil
        if refreshToken == nil { migrateFromKeychain() }
    }

    /// Ancien stockage : récupère le jeton du trousseau une seule fois, en arrière-plan (ne bloque jamais l'app).
    private func migrateFromKeychain() {
        guard !UserDefaults.standard.bool(forKey: "spotifyKeychainMigrated") else { return }
        Task.detached(priority: .utility) {
            // D'abord sans aucune fenêtre ; sinon une dernière demande, qui ne fige plus l'île.
            let token = Keychain.get("refresh_token", interactive: false) ?? Keychain.get("refresh_token", interactive: true)
            await MainActor.run {
                UserDefaults.standard.set(true, forKey: "spotifyKeychainMigrated")
                guard let token, self.refreshToken == nil else { return }
                TokenStore.set(token, for: "refresh_token")
                self.refreshToken = token
                self.isConnected = true
                NotificationCenter.default.post(name: .spotifyAuthChanged, object: nil)
            }
            Keychain.delete("refresh_token")
        }
    }

    private var clientID: String {
        AppSettings.shared.spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Connexion

    func connect() {
        guard !clientID.isEmpty else { status = L("Renseignez d'abord le Client ID."); return }
        let verifier = Self.randomString(64)
        let state = Self.randomString(16)
        pendingVerifier = verifier
        pendingState = state

        server?.stop()
        let s = LoopbackServer(port: Self.port) { [weak self] params in
            Task { @MainActor in self?.handleCallback(params) }
        }
        do { try s.start() } catch {
            status = L("Impossible d'ouvrir le port {0} : {1}", Self.port, error.localizedDescription)
            return
        }
        server = s
        isAuthorizing = true
        status = L("Autorisez l'accès dans votre navigateur…")

        var c = URLComponents(string: "https://accounts.spotify.com/authorize")!
        c.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: Self.challenge(for: verifier)),
            URLQueryItem(name: "scope", value: Self.scopes),
            URLQueryItem(name: "state", value: state),
        ]
        if let url = c.url { NSWorkspace.shared.open(url) }
    }

    func cancelAuthorization() {
        server?.stop(); server = nil
        isAuthorizing = false
        status = ""
    }

    func disconnect() {
        accessToken = nil
        expiry = .distantPast
        refreshToken = nil
        TokenStore.set(nil, for: "refresh_token")
        isConnected = false
        status = L("Déconnecté.")
        NotificationCenter.default.post(name: .spotifyAuthChanged, object: nil)
    }

    private func handleCallback(_ params: [String: String]) {
        server?.stop(); server = nil
        guard params["state"] == pendingState, let verifier = pendingVerifier else {
            isAuthorizing = false
            status = L("Réponse invalide (state).")
            return
        }
        if let error = params["error"] {
            isAuthorizing = false
            status = L("Autorisation refusée : {0}", error)
            return
        }
        guard let code = params["code"] else { isAuthorizing = false; return }
        Task {
            do {
                let json = try await tokenRequest([
                    "grant_type": "authorization_code",
                    "code": code,
                    "redirect_uri": Self.redirectURI,
                    "client_id": clientID,
                    "code_verifier": verifier,
                ])
                applyToken(json)
                isConnected = true
                status = L("Connecté à Spotify ✓")
                NotificationCenter.default.post(name: .spotifyAuthChanged, object: nil)
            } catch {
                status = L("Échec de connexion : {0}", error.localizedDescription)
            }
            isAuthorizing = false
            pendingVerifier = nil
            pendingState = nil
        }
    }

    // MARK: - Jetons

    private func tokenRequest(_ form: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = form.map { "\($0.key)=\(Self.formEncode($0.value))" }
            .joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let obj = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            throw SpotifyAPIError.http(code, (obj["error_description"] as? String) ?? (obj["error"] as? String))
        }
        return obj
    }

    private func applyToken(_ json: [String: Any]) {
        accessToken = json["access_token"] as? String
        let expiresIn = (json["expires_in"] as? Double) ?? 3600
        expiry = Date().addingTimeInterval(expiresIn - 60)
        if let scope = json["scope"] as? String { UserDefaults.standard.set(scope, forKey: "spotifyGrantedScopes") }
        if let rt = json["refresh_token"] as? String {
            refreshToken = rt
            TokenStore.set(rt, for: "refresh_token")
        }
    }

    private func validToken() async throws -> String {
        if let t = accessToken, Date() < expiry { return t }
        guard let rt = refreshToken else { throw SpotifyAPIError.notConnected }
        guard !clientID.isEmpty else { throw SpotifyAPIError.missingClientID }
        do {
            applyToken(try await tokenRequest([
                "grant_type": "refresh_token",
                "refresh_token": rt,
                "client_id": clientID,
            ]))
        } catch SpotifyAPIError.http(400, let msg) {
            // Jeton révoqué / expiré : on repasse à l'état déconnecté.
            disconnect()
            status = L("Session expirée, reconnectez-vous. {0}", msg ?? "")
            throw SpotifyAPIError.notConnected
        }
        guard let t = accessToken else { throw SpotifyAPIError.notConnected }
        return t
    }

    // MARK: - Bibliothèque

    func isSaved(_ uri: String) async throws -> Bool {
        do {
            let data = try await request("GET", path: "/me/library/contains", query: ["uris": uri])
            let arr = (try? JSONSerialization.jsonObject(with: data)) as? [Bool]
            return arr?.first ?? false
        } catch SpotifyAPIError.http(404, _) where uri.hasPrefix("spotify:track:") {
            // Repli sur l'ancien endpoint pour les apps encore « grandfathered ».
            let id = String(uri.dropFirst("spotify:track:".count))
            let data = try await request("GET", path: "/me/tracks/contains", query: ["ids": id])
            let arr = (try? JSONSerialization.jsonObject(with: data)) as? [Bool]
            return arr?.first ?? false
        }
    }

    struct QueueItem: Identifiable, Equatable {
        let id: String      // URI
        let title: String
        let artist: String
        let imageURL: URL?
    }

    /// File d'attente (scope user-read-playback-state).
    func queue() async throws -> [QueueItem] {
        let data = try await request("GET", path: "/me/player/queue", query: [:])
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let items = obj["queue"] as? [[String: Any]] else { return [] }
        return items.prefix(5).compactMap { item in
            guard let uri = item["uri"] as? String, let name = item["name"] as? String else { return nil }
            let artists = (item["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
            let show = (item["show"] as? [String: Any])?["name"] as? String
            let images = ((item["album"] as? [String: Any])?["images"] as? [[String: Any]])
                ?? (item["images"] as? [[String: Any]]) ?? []
            let img = (images.last?["url"] as? String).flatMap(URL.init(string:))
            return QueueItem(id: uri, title: name, artist: artists.isEmpty ? (show ?? "") : artists.joined(separator: ", "), imageURL: img)
        }
    }

    /// Vrai si le jeton actuel a été obtenu avant l'ajout du scope de la file d'attente.
    var needsReconnectForQueue: Bool {
        !(UserDefaults.standard.string(forKey: "spotifyGrantedScopes") ?? "").contains("user-read-playback-state")
    }

    func setSaved(_ uri: String, saved: Bool) async throws {
        _ = try await request(saved ? "PUT" : "DELETE", path: "/me/library", query: ["uris": uri])
    }

    private func request(_ method: String, path: String, query: [String: String], retry: Bool = true) async throws -> Data {
        let token = try await validToken()
        var c = URLComponents(string: "https://api.spotify.com/v1" + path)!
        if !query.isEmpty {
            c.percentEncodedQuery = query.map { "\($0.key)=\(Self.formEncode($0.value))" }.joined(separator: "&")
        }
        var req = URLRequest(url: c.url!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 && retry {
            accessToken = nil
            return try await request(method, path: path, query: query, retry: false)
        }
        guard (200..<300).contains(code) else {
            var msg: String?
            if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let err = obj["error"] as? [String: Any] {
                msg = err["message"] as? String
            }
            throw SpotifyAPIError.http(code, msg)
        }
        return data
    }

    // MARK: - Utilitaires PKCE

    private static func randomString(_ length: Int) -> String {
        let chars = Array(L("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"))
        var bytes = [UInt8](repeating: 0, count: length)
        _ = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        return String(bytes.map { chars[Int($0) % chars.count] })
    }

    private static func challenge(for verifier: String) -> String {
        let hash = SHA256.hash(data: Data(verifier.utf8))
        return Data(hash).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

// MARK: - Mini serveur HTTP local pour le retour OAuth

final class LoopbackServer {
    private let port: UInt16
    private let handler: ([String: String]) -> Void
    private var listener: NWListener?

    init(port: UInt16, handler: @escaping ([String: String]) -> Void) {
        self.port = port
        self.handler = handler
    }

    func start() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        let l = try NWListener(using: params)
        l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        l.start(queue: .main)
        listener = l
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: .main)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self else { conn.cancel(); return }
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let firstLine = text.components(separatedBy: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2,
                  let comps = URLComponents(string: "http://127.0.0.1" + parts[1]),
                  comps.path == "/callback" else {
                self.respond(conn, status: L("404 Not Found"), body: "")
                return
            }
            var params: [String: String] = [:]
            for q in comps.queryItems ?? [] { params[q.name] = q.value ?? "" }
            let ok = params["code"] != nil
            let body = """
            <!doctype html><html lang="fr"><meta charset="utf-8"><title>Dynamic Island</title>
            <body style="font-family:-apple-system;background:#111;color:#eee;display:flex;align-items:center;justify-content:center;height:100vh;margin:0">
            <div style="text-align:center"><div style="font-size:48px">\(ok ? "✅" : "⚠️")</div>
            <h2>\(ok ? "Spotify est connecté à Dynamic Island" : "Connexion annulée")</h2>
            <p style="opacity:.6">Vous pouvez fermer cet onglet.</p></div></body></html>
            """
            self.respond(conn, status: L("200 OK"), body: body)
            self.handler(params)
        }
    }

    private func respond(_ conn: NWConnection, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8) + bodyData, completion: .contentProcessed { _ in conn.cancel() })
    }
}

// MARK: - Trousseau

/// Jetons Spotify dans ~/Library/Application Support/DynamicIsland (fichier lisible par vous seul, 0600).
enum TokenStore {
    private static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DynamicIsland", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir.appendingPathComponent("spotify-tokens.plist")
    }

    private static func load() -> [String: String] {
        (NSDictionary(contentsOf: url) as? [String: String]) ?? [:]
    }

    static func get(_ account: String) -> String? { load()[account] }

    static func set(_ value: String?, for account: String) {
        var d = load()
        d[account] = value
        let target = url
        if d.isEmpty { try? FileManager.default.removeItem(at: target); return }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: d, format: .binary, options: 0) else { return }
        try? data.write(to: target, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }
}

/// Ancien stockage (trousseau), lu une seule fois pour la migration.
enum Keychain {
    private static let service = "DynamicIsland.Spotify"

    static func get(_ account: String, interactive: Bool) -> String? {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if !interactive { q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail }
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ account: String) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail,
        ]
        SecItemDelete(q as CFDictionary)
    }
}
