import Foundation

struct LyricLine: Equatable {
    let time: Double
    let text: String
}

enum LyricsResult: Equatable {
    case synced([LyricLine])
    case plain([String])
    case instrumental
    case notFound
}

/// Paroles via LRCLIB (base libre et gratuite, sans clé). Résultats mis en cache par morceau.
actor LyricsService {
    static let shared = LyricsService()
    private var cache: [String: LyricsResult] = [:]

    func lyrics(title: String, artist: String, duration: Double) async -> LyricsResult {
        let key = "\(artist.lowercased())|\(title.lowercased())"
        if let c = cache[key] { return c }

        // 1) Correspondance exacte (titre + artiste + durée), 2) recherche plus souple.
        var result = await fetchExact(title: title, artist: artist, duration: duration)
        if result == nil { result = await search(title: Self.clean(title), artist: artist) }
        let final = result ?? .notFound
        if cache.count > 200 { cache.removeAll() }
        cache[key] = final
        return final
    }

    private func fetchExact(title: String, artist: String, duration: Double) async -> LyricsResult? {
        var c = URLComponents(string: "https://lrclib.net/api/get")!
        c.queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist),
        ]
        if duration > 0 { c.queryItems?.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded())))) }
        guard let obj = await getJSON(c.url!) as? [String: Any] else { return nil }
        return Self.parse(obj)
    }

    private func search(title: String, artist: String) async -> LyricsResult? {
        var c = URLComponents(string: "https://lrclib.net/api/search")!
        c.queryItems = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        guard let arr = await getJSON(c.url!) as? [[String: Any]] else { return nil }
        // On privilégie un résultat avec paroles synchronisées.
        if let synced = arr.first(where: { ($0["syncedLyrics"] as? String)?.isEmpty == false }) { return Self.parse(synced) }
        return arr.first.flatMap(Self.parse)
    }

    private func getJSON(_ url: URL) async -> Any? {
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("DynamicIsland-mac/1.2 (personal app)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static func parse(_ obj: [String: Any]) -> LyricsResult? {
        if obj["instrumental"] as? Bool == true { return .instrumental }
        if let synced = obj["syncedLyrics"] as? String, !synced.isEmpty {
            let lines = parseLRC(synced)
            if !lines.isEmpty { return .synced(lines) }
        }
        if let plain = obj["plainLyrics"] as? String, !plain.isEmpty {
            return .plain(plain.split(separator: "\n").map(String.init))
        }
        return nil
    }

    /// Format LRC : « [mm:ss.xx] texte ».
    static func parseLRC(_ text: String) -> [LyricLine] {
        var out: [LyricLine] = []
        for raw in text.split(separator: "\n") {
            let line = String(raw)
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { continue }
            let stamp = line[line.index(after: line.startIndex)..<close]
            let parts = stamp.split(separator: ":")
            guard parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) else { continue }
            let content = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
            out.append(LyricLine(time: m * 60 + s, text: content))
        }
        return out.sorted { $0.time < $1.time }
    }

    /// Retire « - Remastered 2011 », « (feat. …) » etc. pour la recherche souple.
    private static func clean(_ title: String) -> String {
        var t = title
        for sep in [" - ", " (", " ["] {
            if let r = t.range(of: sep) { t = String(t[..<r.lowerBound]) }
        }
        return t.trimmingCharacters(in: .whitespaces)
    }
}
