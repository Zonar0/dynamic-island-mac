import AppKit

/// Rapport de plantage écrit par macOS (~/Library/Logs/DiagnosticReports/DynamicIsland-*.ips),
/// résumé et expliqué en langage clair.
struct CrashReport: Identifiable, Equatable {
    struct Frame: Equatable {
        let image: String
        let symbol: String
        var isApp: Bool { image == "DynamicIsland" }
    }

    let id: String          // nom du fichier
    let url: URL
    let date: Date
    let pid: Int32
    let version: String
    let build: String
    let exceptionType: String
    let signal: String
    let namespace: String
    let indicator: String
    let threadName: String
    let frames: [Frame]
    let messages: [String]

    // MARK: Explication

    /// Première fonction de l'app dans la pile, hors outils génériques (assertions, assumeIsolated…).
    var location: String? {
        let generic = ["assumeIsolated", "_assertionFailure", "fatalError", "thunk for", "reabstraction", "@objc "]
        let app = frames.filter(\.isApp)
        let f = app.first { f in !generic.contains { f.symbol.contains($0) } } ?? app.first
        return f.map { Self.shorten($0.symbol) }
    }

    private static func shorten(_ s: String) -> String {
        s.replacingOccurrences(of: "specialized ", with: "")
            .replacingOccurrences(of: "DynamicIsland.", with: "")
    }

    private var symbols: [String] { frames.map(\.symbol) }
    private func has(_ needle: String) -> Bool { symbols.contains { $0.contains(needle) } }

    var title: String {
        if namespace == "TCC" { return L("Autorisation de confidentialité manquante") }
        if namespace == "CODESIGNING" { return L("Signature de l'app invalide") }
        if namespace == "JETSAM" || exceptionType == "EXC_RESOURCE" { return L("Trop de mémoire ou de processeur utilisés") }
        if has("assumeIsolated") || has("checkIsolated") { return L("Interface appelée depuis un autre fil d'exécution") }
        if has("objc_exception_throw") { return L("Exception non interceptée") }
        if exceptionType == "EXC_BAD_ACCESS" || signal == "SIGSEGV" || signal == "SIGBUS" { return L("Accès à une mémoire invalide") }
        if exceptionType == "EXC_BREAKPOINT" || signal == "SIGTRAP" { return L("Erreur de sécurité Swift") }
        if signal.hasPrefix("SIGKILL") { return L("L'app a été tuée par macOS") }
        if signal == "SIGABRT" { return L("Arrêt d'urgence (abort)") }
        return L("Plantage ({0})", [exceptionType, signal].filter { !$0.isEmpty }.joined(separator: " / "))
    }

    var explanation: String {
        let thread = threadName.isEmpty ? L("un fil secondaire") : "« \(threadName) »"
        if namespace == "TCC" {
            return L("macOS a fermé l'app parce qu'elle a utilisé une ressource protégée (micro, Bluetooth, dossiers…) sans l'autorisation ou la description requise.")
        }
        if namespace == "CODESIGNING" {
            return L("La signature de l'app ne correspondait plus au moment du lancement. Ça arrive quand l'app est remplacée pendant qu'elle démarre (mise à jour, compilation) : relancez-la.")
        }
        if namespace == "JETSAM" || exceptionType == "EXC_RESOURCE" {
            return L("macOS a arrêté l'app parce qu'elle consommait trop de ressources.")
        }
        if has("assumeIsolated") || has("checkIsolated") {
            return L("Du code qui doit tourner sur le fil principal (l'île, les réglages) a été appelé depuis {0}. Swift arrête l'app par sécurité dans ce cas.", thread)
        }
        if has("objc_exception_throw") {
            return L("Une fonction d'un framework Apple a refusé une valeur (couleur, texte, tableau…) et a levé une exception que l'app n'a pas gérée.")
        }
        if exceptionType == "EXC_BAD_ACCESS" || signal == "SIGSEGV" || signal == "SIGBUS" {
            return L("L'app a lu ou écrit dans une zone de mémoire qui n'existait plus (objet libéré, pointeur invalide).")
        }
        if exceptionType == "EXC_BREAKPOINT" || signal == "SIGTRAP" {
            return L("Swift a détecté une situation impossible (valeur vide inattendue, index hors limites, calcul qui déborde…) et a arrêté l'app.")
        }
        if signal.hasPrefix("SIGKILL") {
            return indicator.isEmpty ? L("macOS a forcé l'arrêt de l'app.") : L("macOS a forcé l'arrêt de l'app : {0}.", indicator)
        }
        return indicator
    }

    /// Plantages déjà corrigés dans une version plus récente.
    private static let knownFixes: [(pattern: String, fixedFrom: String, note: String)] = [
        ("BluetoothMonitor.connected", "202612011000",
         "Corrigé : les connexions Bluetooth (ex. iPhone en arrière-plan) sont désormais traitées sur le fil principal."),
        ("BluetoothMonitor.disconnected", "202612011000",
         "Corrigé : les connexions Bluetooth (ex. iPhone en arrière-plan) sont désormais traitées sur le fil principal."),
        ("extractPalette", "2", "Corrigé : ce code a été réécrit depuis."),
    ]

    var fixNote: String? {
        let current = DebugLog.appBuild
        for f in Self.knownFixes where has(f.pattern) {
            if build.compare(f.fixedFrom, options: .numeric) == .orderedAscending, current.compare(f.fixedFrom, options: .numeric) != .orderedAscending {
                return L(f.note)
            }
        }
        return nil
    }

    var isFromOlderBuild: Bool { build != DebugLog.appBuild }

    /// Texte complet à copier (pour le support ou pour Claude).
    var summaryText: String {
        var t = "Dynamic Island — \(L("plantage du {0}", Self.longDate.string(from: date)))\n"
        t += "Version \(version) (build \(build)), pid \(pid)\n"
        t += "\(title)\n\(explanation)\n"
        if let location { t += "\(L("Où : {0}", location))\n" }
        if let fixNote { t += "\(fixNote)\n" }
        t += "Exception : \(exceptionType) / \(signal)\(namespace.isEmpty ? "" : " — \(namespace)") \(indicator)\n"
        if !messages.isEmpty { t += "Message : \(messages.joined(separator: " | "))\n" }
        t += "Thread : \(threadName)\n"
        for (i, f) in frames.prefix(30).enumerated() { t += String(format: "%2d  %-24@ %@\n", i, f.image as NSString, f.symbol as NSString) }
        return t
    }

    static let longDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = AppLanguage.locale
        f.dateStyle = .medium
        f.timeStyle = .medium
        return f
    }()

    // MARK: Lecture

    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")

    /// Rapports de l'app, du plus récent au plus ancien.
    static func loadAll(limit: Int = 40) -> [CrashReport] {
        let fm = FileManager.default
        var urls: [URL] = []
        for dir in [folder, folder.appendingPathComponent("Retired")] {
            let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            urls += names.filter { $0.hasPrefix("DynamicIsland") && $0.hasSuffix(".ips") }.map { dir.appendingPathComponent($0) }
        }
        return urls.compactMap(parse).sorted { $0.date > $1.date }.prefix(limit).map { $0 }
    }

    static func parse(_ url: URL) -> CrashReport? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8),
              let nl = raw.firstIndex(of: "\n"),
              let header = try? JSONSerialization.jsonObject(with: Data(raw[..<nl].utf8)) as? [String: Any],
              let body = try? JSONSerialization.jsonObject(with: Data(raw[raw.index(after: nl)...].utf8)) as? [String: Any]
        else { return nil }
        let exc = body["exception"] as? [String: Any] ?? [:]
        let term = body["termination"] as? [String: Any] ?? [:]
        let images = (body["usedImages"] as? [[String: Any]]) ?? []
        let threads = (body["threads"] as? [[String: Any]]) ?? []
        let ft = body["faultingThread"] as? Int ?? 0
        let thread = ft < threads.count ? threads[ft] : [:]
        let frames: [Frame] = ((thread["frames"] as? [[String: Any]]) ?? []).map { f in
            let idx = f["imageIndex"] as? Int ?? -1
            let image = idx >= 0 && idx < images.count ? (images[idx]["name"] as? String ?? "?") : "?"
            let sym = f["symbol"] as? String ?? String(format: "0x%lx", f["imageOffset"] as? Int ?? 0)
            return Frame(image: image, symbol: sym)
        }
        var messages: [String] = []
        if let asi = body["asi"] as? [String: [String]] { messages = asi.values.flatMap { $0 }.filter { $0 != "abort() called" } }
        let captured = (body["captureTime"] as? String).flatMap(Self.parseDate)
        let fileDate = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
        return CrashReport(
            id: url.lastPathComponent, url: url, date: captured ?? fileDate,
            pid: Int32(body["pid"] as? Int ?? 0),
            version: header["app_version"] as? String ?? "?", build: header["build_version"] as? String ?? "?",
            exceptionType: exc["type"] as? String ?? "", signal: exc["signal"] as? String ?? "",
            namespace: term["namespace"] as? String ?? "", indicator: term["indicator"] as? String ?? "",
            threadName: (thread["name"] as? String) ?? (thread["queue"] as? String) ?? "",
            frames: frames, messages: messages)
    }

    private static func parseDate(_ s: String) -> Date? {
        // « 2026-12-01 09:26:38.8145 +0100 »
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["yyyy-MM-dd HH:mm:ss.SSSS Z", "yyyy-MM-dd HH:mm:ss.SS Z", "yyyy-MM-dd HH:mm:ss Z"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        return nil
    }
}

/// Ce qui s'est passé à la fin de la session précédente.
enum LastExit: Equatable {
    case clean
    case crash(CrashReport)
    case hang(seconds: Double)
    case unknown

    var title: String {
        switch self {
        case .clean: return L("Fermée normalement")
        case .crash: return L("Dynamic Island a planté")
        case .hang: return L("Dynamic Island ne répondait plus")
        case .unknown: return L("Dynamic Island s'est arrêtée brusquement")
        }
    }
}

/// Données de la page Journal et détection au lancement.
@MainActor
final class CrashJournal: ObservableObject {
    static let shared = CrashJournal()

    @Published private(set) var crashes: [CrashReport] = []
    @Published private(set) var hangs: [HangWatchdog.Hang] = []
    @Published private(set) var lastExit: LastExit?
    @Published private(set) var loading = false

    func reload() {
        loading = true
        DispatchQueue.global(qos: .utility).async {
            let c = CrashReport.loadAll()
            let h = HangWatchdog.load()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.crashes = c
                    self.hangs = h
                    self.loading = false
                }
            }
        }
    }

    /// Analyse la fin de la session précédente. Le rapport de macOS peut mettre quelques secondes
    /// à être écrit : on réessaie une fois s'il manque.
    func checkPreviousSession(retry: Bool = true, completion: @escaping (LastExit) -> Void) {
        guard let prev = DebugLog.previousSession else { return }
        guard !prev.clean else { lastExit = .clean; return }
        DispatchQueue.global(qos: .utility).async {
            let report = CrashReport.loadAll(limit: 10).first { r in
                (r.pid == prev.pid || prev.pid == 0) && r.date >= prev.start.addingTimeInterval(-1)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let report {
                        self.finish(.crash(report), prev: prev, completion: completion)
                    } else if retry {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                            self.checkPreviousSession(retry: false, completion: completion)
                        }
                    } else if let since = prev.hangSince {
                        let hang = HangWatchdog.Hang(date: since, duration: -1, stack: prev.hangStack ?? [], build: prev.build, killed: true)
                        HangWatchdog.record(hang)
                        self.finish(.hang(seconds: -1), prev: prev, completion: completion)
                    } else {
                        self.finish(.unknown, prev: prev, completion: completion)
                    }
                }
            }
        }
    }

    private func finish(_ exit: LastExit, prev: DebugLog.Session, completion: (LastExit) -> Void) {
        lastExit = exit
        switch exit {
        case .crash(let r):
            DebugLog.error("Plantage", "Session précédente (pid \(prev.pid)) : \(r.title) — \(r.location ?? "?") [\(r.id)]")
        case .hang:
            DebugLog.error("Plantage", "Session précédente (pid \(prev.pid)) fermée pendant un blocage de l'interface.")
        case .unknown:
            DebugLog.warn("Plantage", "Session précédente (pid \(prev.pid)) arrêtée sans rapport de plantage (fermeture forcée, redémarrage, coupure…).")
        case .clean: break
        }
        reload()
        completion(exit)
    }

    /// Texte de diagnostic complet à copier (version, système, derniers plantages, fin du journal).
    func diagnosticText() -> String {
        var t = "Dynamic Island \(DebugLog.appVersion) (build \(DebugLog.appBuild)) — macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        t += "Écrans : \(NSScreen.screens.map { $0.localizedName }.joined(separator: ", "))\n\n"
        for c in crashes.prefix(3) { t += c.summaryText + "\n" }
        for h in hangs.prefix(3) {
            t += "Blocage du \(CrashReport.longDate.string(from: h.date)) (\(h.killed ? "app fermée pendant le blocage" : String(format: "%.1f s", h.duration))), build \(h.build)\n"
            t += h.stack.prefix(20).joined(separator: "\n") + "\n\n"
        }
        t += "── Journal (200 dernières lignes) ──\n" + DebugLog.tail(200).joined(separator: "\n")
        return t
    }
}
