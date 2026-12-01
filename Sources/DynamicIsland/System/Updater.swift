import AppKit
import Combine

/// Mise à jour automatique locale : l'app connaît son dossier source (inscrit au build) et surveille
/// `build/DynamicIsland.app`. Dès qu'un build plus récent y apparaît, elle l'installe à sa place et redémarre.
/// Elle peut aussi recompiler elle-même les sources (bouton dans les réglages).
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    @Published private(set) var status = ""
    @Published private(set) var isBuilding = false
    @Published private(set) var availableBuild: String?

    var onWillRestart: (() -> Void)?

    private var timer: Timer?

    var sourceDirectory: String? { Bundle.main.object(forInfoDictionaryKey: "DISourceDirectory") as? String }
    var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    var currentBuild: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }

    private var candidateURL: URL? {
        sourceDirectory.map { URL(fileURLWithPath: $0).appendingPathComponent("build/DynamicIsland.app") }
    }

    func start() {
        check(autoInstall: AppSettings.shared.autoUpdate)
        let t = Timer(timeInterval: 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check(autoInstall: AppSettings.shared.autoUpdate) }
        }
        t.tolerance = 30
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Lit le numéro de build disponible dans le dossier source.
    @discardableResult
    func check(autoInstall: Bool) -> Bool {
        guard let url = candidateURL,
              let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
              let build = info["CFBundleVersion"] as? String else {
            availableBuild = nil
            return false
        }
        let newer = (Int64(build) ?? 0) > (Int64(currentBuild) ?? 0)
        availableBuild = newer ? build : nil
        status = newer ? L("Build {0} disponible.", build) : L("À jour (build {0}).", currentBuild)
        if newer && autoInstall { installAvailable() }
        return newer
    }

    func installAvailable() {
        guard let source = candidateURL else { return }
        let destination = URL(fileURLWithPath: Bundle.main.bundlePath)
        status = L("Installation et redémarrage…")
        DebugLog.info("Mise à jour", "Installation du nouveau build depuis \(source.path).")
        onWillRestart?()
        // Script détaché : attend la fermeture de l'app, remplace le bundle puis relance.
        let pid = ProcessInfo.processInfo.processIdentifier
        let same = source.standardizedFileURL.path == destination.standardizedFileURL.path
        let copy = same ? "" : "rm -rf \(Self.q(destination.path)); cp -R \(Self.q(source.path)) \(Self.q(destination.path));"
        let script = "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; \(copy) open \(Self.q(destination.path))"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-c", script]
        try? p.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
    }

    /// Recompile depuis les sources (`build.sh`), puis installe le résultat.
    func rebuildFromSources() {
        guard let dir = sourceDirectory, !isBuilding else { return }
        isBuilding = true
        status = L("Compilation en cours… (1 à 2 min)")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "cd \(Self.q(dir)) && ./build.sh"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.terminationHandler = { proc in
            let ok = proc.terminationStatus == 0
            let log = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            Task { @MainActor in
                self.isBuilding = false
                if ok {
                    if !self.check(autoInstall: true) { self.status = L("Compilé — déjà à jour.") }
                } else {
                    let tail = log.split(separator: "\n").suffix(3).joined(separator: " ")
                    self.status = L("Échec de compilation : {0}", tail)
                }
            }
        }
        do { try p.run() } catch {
            isBuilding = false
            status = L("Impossible de lancer build.sh : {0}", error.localizedDescription)
        }
    }

    private static func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
