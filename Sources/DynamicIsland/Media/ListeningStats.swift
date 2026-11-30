import Foundation

/// Statistiques d'écoute (calculées et gardées sur ce Mac uniquement).
@MainActor
final class ListeningStats: ObservableObject {
    static let shared = ListeningStats()

    /// jour (aaaa-MM-jj) → secondes d'écoute.
    @Published private(set) var days: [String: Double] = [:]
    /// jour → artiste → secondes.
    @Published private(set) var artists: [String: [String: Double]] = [:]
    /// jour → « titre — artiste » → secondes.
    @Published private(set) var tracks: [String: [String: Double]] = [:]

    private var lastTick: Date?
    private var dirty = false
    private var lastSave = Date()
    private let url: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DynamicIsland", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("listening-stats.json")
    }()
    private static let dayFormat: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()

    private struct Stored: Codable { var days: [String: Double]; var artists: [String: [String: Double]]; var tracks: [String: [String: Double]] }

    private init() {
        if let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(Stored.self, from: data) {
            days = s.days; artists = s.artists; tracks = s.tracks
        }
    }

    /// Appelé régulièrement par le lecteur : ajoute le temps écoulé si un titre est en lecture.
    func tick(_ np: NowPlaying?) {
        let now = Date()
        defer { lastTick = now }
        guard AppSettings.shared.listeningStats, let np, np.isPlaying, let last = lastTick else { return }
        let dt = min(5, max(0, now.timeIntervalSince(last)))
        guard dt > 0 else { return }
        let day = Self.dayFormat.string(from: now)
        days[day, default: 0] += dt
        let artist = np.artist.isEmpty ? np.sourceName : np.artist
        artists[day, default: [:]][artist, default: 0] += dt
        tracks[day, default: [:]]["\(np.title) — \(artist)", default: 0] += dt
        dirty = true
        if now.timeIntervalSince(lastSave) > 60 { save() }
    }

    func save() {
        guard dirty else { return }
        dirty = false
        lastSave = Date()
        // On ne garde que les 90 derniers jours.
        let cutoff = Self.dayFormat.string(from: Date().addingTimeInterval(-90 * 86400))
        days = days.filter { $0.key >= cutoff }
        artists = artists.filter { $0.key >= cutoff }
        tracks = tracks.filter { $0.key >= cutoff }
        if let data = try? JSONEncoder().encode(Stored(days: days, artists: artists, tracks: tracks)) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func reset() {
        days = [:]; artists = [:]; tracks = [:]
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Lecture

    private func lastDays(_ n: Int) -> [String] {
        (0..<n).reversed().map { Self.dayFormat.string(from: Date().addingTimeInterval(-Double($0) * 86400)) }
    }

    /// Minutes d'écoute par jour sur `n` jours (le plus ancien d'abord).
    func daily(_ n: Int) -> [(day: Date, minutes: Int, sessions: Int)] {
        lastDays(n).map { key in
            (Self.dayFormat.date(from: key) ?? Date(), Int((days[key] ?? 0) / 60), 0)
        }
    }

    func minutes(lastDays n: Int) -> Int { Int(lastDays(n).reduce(0) { $0 + (days[$1] ?? 0) } / 60) }

    private func top(_ source: [String: [String: Double]], days n: Int, limit: Int) -> [(name: String, minutes: Int)] {
        var sum: [String: Double] = [:]
        for d in lastDays(n) { for (k, v) in source[d] ?? [:] { sum[k, default: 0] += v } }
        return sum.sorted { $0.value > $1.value }.prefix(limit).map { ($0.key, Int($0.value / 60)) }
    }

    func topArtists(days n: Int = 7, limit: Int = 5) -> [(name: String, minutes: Int)] { top(artists, days: n, limit: limit) }
    func topTracks(days n: Int = 7, limit: Int = 5) -> [(name: String, minutes: Int)] { top(tracks, days: n, limit: limit) }
}
