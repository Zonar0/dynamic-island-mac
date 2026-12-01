import AppKit
import Darwin

/// Journal de débogage : fichier texte dans ~/Library/Logs/DynamicIsland, suivi des sessions
/// (pour savoir au lancement si la précédente s'est mal terminée) et surveillance des blocages.
enum DebugLog {
    enum Level: String, CaseIterable { case debug = "DEBUG", info = "INFO", warning = "WARN", error = "ERROR" }

    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DynamicIsland")
    static let fileURL = folder.appendingPathComponent("DynamicIsland.log")
    static let previousURL = folder.appendingPathComponent("DynamicIsland.1.log")
    private static let maxSize: UInt64 = 2_000_000

    private static let queue = DispatchQueue(label: "dynamicisland.log", qos: .utility)
    nonisolated(unsafe) private static var handle: FileHandle?
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    /// Journal détaillé (niveau DEBUG) : activable dans Réglages › Journal.
    static var verbose: Bool { UserDefaults.standard.bool(forKey: "debugLogVerbose") }

    static func debug(_ category: String, _ message: @autoclosure () -> String) {
        guard verbose else { return }
        write(.debug, category, message())
    }
    static func info(_ category: String, _ message: String) { write(.info, category, message) }
    static func warn(_ category: String, _ message: String) { write(.warning, category, message) }
    static func error(_ category: String, _ message: String) { write(.error, category, message) }

    /// `sync` : écrit immédiatement (avant un arrêt de l'app).
    static func write(_ level: Level, _ category: String, _ message: String, sync: Bool = false) {
        let date = Date()
        let work = {
            let line = "\(formatter.string(from: date)) [\(level.rawValue)] [\(category)] \(message.replacingOccurrences(of: "\n", with: "\n    "))\n"
            append(line)
        }
        if sync { queue.sync(execute: work) } else { queue.async(execute: work) }
    }

    private static func append(_ line: String) {
        if handle == nil {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // O_APPEND : chaque ligne va à la fin du fichier, même si deux instances de l'app écrivent en même temps.
            let fd = open(fileURL.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
            if fd >= 0 { handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true) }
        }
        guard let h = handle else { return }
        h.write(Data(line.utf8))
        var st = stat()
        if fstat(h.fileDescriptor, &st) == 0, UInt64(st.st_size) > maxSize {
            try? h.close(); handle = nil
            try? FileManager.default.removeItem(at: previousURL)
            try? FileManager.default.moveItem(at: fileURL, to: previousURL)
        }
    }

    /// Dernières lignes du journal (fichier précédent inclus si besoin).
    static func tail(_ count: Int) -> [String] {
        queue.sync {}  // attend les écritures en cours
        // Lecture tolérante : un octet invalide ne doit pas rendre tout le journal illisible.
        func read(_ url: URL) -> [String] {
            guard let data = try? Data(contentsOf: url) else { return [] }
            return String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        }
        var lines = read(fileURL)
        if lines.count < count { lines = read(previousURL) + lines }
        return Array(lines.suffix(count))
    }

    /// Lignes écrites dans une fenêtre de temps (ex. juste avant un plantage).
    static func lines(from start: Date, to end: Date, limit: Int = 40) -> [String] {
        let s = formatter.string(from: start), e = formatter.string(from: end)
        return Array(tail(6000).filter { l in
            let stamp = String(l.prefix(23))
            return stamp.count == 23 && stamp >= s && stamp <= e
        }.suffix(limit))
    }

    static func clear() {
        queue.sync {
            try? handle?.close(); handle = nil
            try? FileManager.default.removeItem(at: fileURL)
            try? FileManager.default.removeItem(at: previousURL)
        }
    }

    // MARK: - Sessions

    /// État d'une exécution de l'app, réécrit au lancement et à la fermeture.
    struct Session: Codable {
        var pid: Int32
        var start: Date
        var version: String
        var build: String
        var clean = false
        var endReason: String?
        /// L'interface est bloquée depuis cette date (effacé dès qu'elle répond à nouveau).
        var hangSince: Date?
        var hangStack: [String]?
    }

    static let sessionURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DynamicIsland")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("session.plist")
    }()

    nonisolated(unsafe) private(set) static var previousSession: Session?
    nonisolated(unsafe) private static var current: Session?
    private static let sessionLock = NSLock()

    static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    static var appBuild: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?" }

    /// À appeler au tout début du lancement.
    static func beginSession() {
        if let data = try? Data(contentsOf: sessionURL) {
            previousSession = try? PropertyListDecoder().decode(Session.self, from: data)
        }
        let s = Session(pid: getpid(), start: Date(), version: appVersion, build: appBuild)
        saveSession(s)
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        write(.info, "App", "══════ Lancement v\(appVersion) (build \(appBuild)) · pid \(getpid()) · macOS \(os) ══════")
        if let p = previousSession {
            write(.info, "App", p.clean
                  ? "Session précédente terminée normalement (\(p.endReason ?? "quitter"))."
                  : "⚠️ La session précédente (pid \(p.pid), build \(p.build)) ne s'est pas terminée normalement.")
        }
        installSignalHandlers()
        NSSetUncaughtExceptionHandler { e in
            DebugLog.write(.error, "Exception", "\(e.name.rawValue) : \(e.reason ?? "?")\n" + e.callStackSymbols.prefix(25).joined(separator: "\n"), sync: true)
        }
        HangWatchdog.start()
    }

    /// Marque la session comme terminée proprement. Seul le premier appel compte
    /// (un SIGTERM passe ensuite par applicationWillTerminate).
    static func endSession(reason: String) {
        var first = false
        updateSession { s in
            guard !s.clean else { return }
            first = true
            s.clean = true; s.endReason = reason; s.hangSince = nil; s.hangStack = nil
        }
        if first { write(.info, "App", "Fermeture : \(reason).", sync: true) }
    }

    static func updateSession(_ change: (inout Session) -> Void) {
        sessionLock.lock(); defer { sessionLock.unlock() }
        guard var s = current else { return }
        change(&s)
        current = s
        if let data = try? PropertyListEncoder().encode(s) { try? data.write(to: sessionURL, options: .atomic) }
    }

    private static func saveSession(_ s: Session) {
        sessionLock.lock(); defer { sessionLock.unlock() }
        current = s
        if let data = try? PropertyListEncoder().encode(s) { try? data.write(to: sessionURL, options: .atomic) }
    }

    nonisolated(unsafe) private static var signalSources: [DispatchSourceSignal] = []

    /// SIGTERM (pkill, mise à jour, déconnexion) : fermeture propre, même si l'interface est bloquée.
    private static func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .global(qos: .userInitiated))
            src.setEventHandler {
                let name = sig == SIGTERM ? "SIGTERM" : (sig == SIGINT ? "SIGINT" : "SIGHUP")
                endSession(reason: L("arrêtée par un autre programme ({0})", name))
                DispatchQueue.main.async { NSApp.terminate(nil) }
                // Interface bloquée : on quitte quand même.
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { exit(0) }
            }
            src.resume()
            signalSources.append(src)
        }
    }
}

// MARK: - Blocages de l'interface

/// Surveille le fil principal : s'il ne répond plus pendant quelques secondes, on capture sa pile
/// d'appels (où l'app est coincée) et on la note dans le journal et dans la session.
enum HangWatchdog {
    struct Hang: Codable, Identifiable {
        var id: Date { date }
        let date: Date
        let duration: Double
        let stack: [String]
        let build: String
        /// L'app a été fermée pendant le blocage.
        var killed = false
    }

    private static let queue = DispatchQueue(label: "dynamicisland.watchdog", qos: .utility)
    private static let threshold: Double = 5
    nonisolated(unsafe) private static var timer: DispatchSourceTimer?
    nonisolated(unsafe) private static var mainThread: mach_port_t = 0
    nonisolated(unsafe) private static var waitingSince: UInt64?
    nonisolated(unsafe) private static var hangStart: (uptime: UInt64, date: Date)?
    nonisolated(unsafe) private static var hangStack: [String] = []
    private static let frames = UnsafeMutablePointer<UInt>.allocate(capacity: 64)

    static let hangsURL = DebugLog.sessionURL.deletingLastPathComponent().appendingPathComponent("hangs.json")

    static func start() {
        guard Thread.isMainThread, timer == nil else { return }
        mainThread = pthread_mach_thread_np(pthread_self())
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 3, repeating: 1.5, leeway: .milliseconds(500))
        t.setEventHandler { tick() }
        t.resume()
        timer = t
    }

    private static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    private static func tick() {
        if let since = waitingSince {
            let waited = Double(now() - since) / 1e9
            if waited > threshold, hangStart == nil {
                hangStart = (since, Date().addingTimeInterval(-waited))
                hangStack = captureMainStack()
                DebugLog.warn("Blocage", "L'interface ne répond plus depuis \(Int(waited)) s. Pile du fil principal :\n" + hangStack.joined(separator: "\n"))
                let stack = hangStack, date = hangStart!.date
                DebugLog.updateSession { $0.hangSince = date; $0.hangStack = stack }
            }
            return
        }
        waitingSince = now()
        DispatchQueue.main.async {
            queue.async {
                if let h = hangStart {
                    let duration = Double(now() - h.uptime) / 1e9
                    DebugLog.warn("Blocage", "L'interface répond à nouveau après \(String(format: "%.1f", duration)) s.")
                    record(Hang(date: h.date, duration: duration, stack: hangStack, build: DebugLog.appBuild))
                    DebugLog.updateSession { $0.hangSince = nil; $0.hangStack = nil }
                    hangStart = nil
                    hangStack = []
                }
                waitingSince = nil
            }
        }
    }

    static func load() -> [Hang] {
        guard let data = try? Data(contentsOf: hangsURL) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([Hang].self, from: data)) ?? []
    }

    static func record(_ hang: Hang) {
        var all = load()
        all.insert(hang, at: 0)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(Array(all.prefix(30))) { try? data.write(to: hangsURL, options: .atomic) }
    }

    static func clear() { try? FileManager.default.removeItem(at: hangsURL) }

    /// Pile d'appels du fil principal : on le suspend un instant et on remonte la chaîne des frame pointers.
    /// Rien n'est alloué pendant la suspension (le fil principal peut détenir le verrou de malloc).
    private static func captureMainStack() -> [String] {
        let thread = mainThread
        guard thread != 0, thread_suspend(thread) == KERN_SUCCESS else { return [] }
        var n = 0
        var state = arm_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) { thread_get_state(thread, ARM_THREAD_STATE64, $0, &count) }
        }
        if kr == KERN_SUCCESS {
            frames[0] = UInt(state.__pc); frames[1] = UInt(state.__lr); n = 2
            var fp = UInt(state.__fp)
            var pair: (UInt, UInt) = (0, 0)
            while fp != 0, n < 64 {
                var size: vm_size_t = 0
                let r = withUnsafeMutablePointer(to: &pair) { p in
                    vm_read_overwrite(mach_task_self_, vm_address_t(fp), 16, vm_address_t(UInt(bitPattern: p)), &size)
                }
                guard r == KERN_SUCCESS, pair.1 != 0 else { break }
                frames[n] = pair.1; n += 1
                guard pair.0 > fp else { break }
                fp = pair.0
            }
        }
        thread_resume(thread)
        var out: [String] = []
        var last: UInt = 0
        for i in 0..<n {
            let addr = frames[i] & 0x0000_7FFF_FFFF_FFFF
            guard addr != 0, addr != last else { continue }
            last = addr
            out.append(Symbolizer.describe(i < 1 ? addr : addr - 1))
        }
        return out
    }
}

/// Noms lisibles des adresses de code (dladdr + démangleur Swift).
enum Symbolizer {
    @_silgen_name("swift_demangle")
    private static func _demangle(_ name: UnsafePointer<CChar>?, _ length: Int, _ out: UnsafeMutablePointer<CChar>?,
                                  _ outSize: UnsafeMutablePointer<Int>?, _ flags: UInt32) -> UnsafeMutablePointer<CChar>?

    static func demangle(_ name: String) -> String {
        guard name.hasPrefix("$s") || name.hasPrefix("_$s") else { return name }
        return name.withCString { p in
            guard let r = _demangle(p, strlen(p), nil, nil, 0) else { return name }
            defer { free(r) }
            return String(cString: r)
        }
    }

    static func describe(_ addr: UInt) -> String {
        var info = Dl_info()
        guard dladdr(UnsafeRawPointer(bitPattern: addr), &info) != 0 else { return String(format: "??? 0x%lx", addr) }
        let image = info.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
        if let s = info.dli_sname, let base = info.dli_saddr {
            return "\(image)  \(demangle(String(cString: s))) + \(addr - UInt(bitPattern: base))"
        }
        let base = info.dli_fbase.map { UInt(bitPattern: $0) } ?? 0
        return String(format: "%@ + 0x%lx", image, addr - base)
    }
}
