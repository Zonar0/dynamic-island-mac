import AppKit
import SwiftUI

// MARK: - Journal (plantages, blocages, journal de débogage)

struct JournalSettings: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var journal: CrashJournal

    var body: some View {
        Form {
            Section(header: SectionHeader(title: "Dernière fermeture")) {
                LastExitRow(journal: journal)
                Toggle("Expliquer les plantages au lancement", isOn: $settings.crashAlerts)
                Text("Si l'app s'est arrêtée brusquement, une alerte dans l'île en donne la raison au lancement suivant.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section(header: SectionHeader(title: "Plantages")) {
                if journal.crashes.isEmpty {
                    Text(journal.loading ? L("Chargement…") : L("Aucun plantage enregistré par macOS."))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(journal.crashes) { CrashRow(report: $0) }
                }
                HStack {
                    Text("Rapports écrits par macOS dans ~/Library/Logs/DiagnosticReports.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Afficher dans le Finder") { NSWorkspace.shared.open(CrashReport.folder) }
                }
            }

            Section(header: SectionHeader(title: "Blocages de l'interface")) {
                if journal.hangs.isEmpty {
                    Text("Aucun blocage détecté.").foregroundStyle(.secondary)
                } else {
                    ForEach(journal.hangs) { HangRow(hang: $0) }
                    HStack {
                        Spacer()
                        Button("Effacer les blocages") { HangWatchdog.clear(); journal.reload() }
                    }
                }
                Text("L'app note où elle était coincée quand l'interface ne répond plus pendant plus de 5 secondes.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section(header: SectionHeader(title: "Journal de débogage")) {
                Toggle("Journal détaillé", isOn: $settings.debugLogVerbose)
                Text("Ajoute les messages techniques (AirPods, lecture à voix haute, captures…). À activer pour un diagnostic, puis à couper.")
                    .font(.caption).foregroundStyle(.secondary)
                LogViewer(journal: journal)
            }
        }
        .formStyle(.grouped)
        .onAppear { journal.reload() }
    }
}

// MARK: - Dernière fermeture

private struct LastExitRow: View {
    @ObservedObject var journal: CrashJournal

    var body: some View {
        let (symbol, color, title, detail) = describe()
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).font(.system(size: 18))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func describe() -> (String, Color, String, String?) {
        guard let prev = DebugLog.previousSession else {
            return ("info.circle.fill", .secondary, L("Premier lancement suivi par le journal"), nil)
        }
        let when = L("Session lancée le {0} (build {1})", CrashReport.longDate.string(from: prev.start), prev.build)
        switch journal.lastExit {
        case .clean?:
            return ("checkmark.circle.fill", .green, LastExit.clean.title, prev.endReason.map { "\(when) · \($0)" } ?? when)
        case .crash(let r)?:
            return ("xmark.octagon.fill", .red, LastExit.crash(r).title, [r.title, r.location].compactMap { $0 }.joined(separator: " · "))
        case .hang?:
            return ("hourglass", .orange, LastExit.hang(seconds: -1).title, L("L'interface était bloquée quand l'app a été fermée"))
        case .unknown?:
            return ("exclamationmark.triangle.fill", .orange, LastExit.unknown.title, L("Aucun rapport : fermeture forcée, redémarrage ou coupure du Mac"))
        case nil:
            return prev.clean
                ? ("checkmark.circle.fill", .green, LastExit.clean.title, when)
                : ("magnifyingglass", .secondary, L("Analyse de la session précédente…"), when)
        }
    }
}

// MARK: - Plantages

private struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.18)))
            .foregroundStyle(color)
    }
}

private struct CrashRow: View {
    let report: CrashReport
    @StateObject private var logLines = UIBox<[String]?>(nil)

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                Text(report.explanation).fixedSize(horizontal: false, vertical: true)
                if let fix = report.fixNote {
                    Label(fix, systemImage: "checkmark.seal.fill").foregroundStyle(.green).font(.callout)
                }
                if !report.messages.isEmpty {
                    Text(report.messages.joined(separator: "\n")).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
                Text(L("Fil : {0} · {1} / {2} · version {3} (build {4})", report.threadName.isEmpty ? "?" : report.threadName,
                       report.exceptionType, report.signal, report.version, report.build))
                    .font(.caption).foregroundStyle(.secondary)
                MonoBlock(lines: report.frames.prefix(12).enumerated().map { i, f in
                    String(format: "%2d  %@  %@", i, f.image as NSString, f.symbol as NSString)
                })
                if let lines = logLines.value {
                    Text("Journal juste avant le plantage").font(.caption.weight(.semibold))
                    if lines.isEmpty {
                        Text("Aucune ligne du journal dans les 2 minutes précédentes.").font(.caption).foregroundStyle(.secondary)
                    } else {
                        MonoBlock(lines: lines)
                    }
                }
                HStack {
                    Button("Copier") { copy(report.summaryText) }
                    Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([report.url]) }
                    Button("Ouvrir le rapport complet") { NSWorkspace.shared.open(report.url) }
                }
            }
            .padding(.vertical, 4)
            .onAppear {
                guard logLines.value == nil else { return }
                let date = report.date
                DispatchQueue.global(qos: .utility).async {
                    let l = DebugLog.lines(from: date.addingTimeInterval(-120), to: date.addingTimeInterval(1))
                    DispatchQueue.main.async { logLines.value = l }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(report.title).fontWeight(.medium)
                        if report.fixNote != nil { Badge(text: L("Corrigé"), color: .green) }
                        else if report.isFromOlderBuild { Badge(text: L("Version précédente"), color: .secondary) }
                    }
                    Text([CrashReport.longDate.string(from: report.date), report.location].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }
}

// MARK: - Blocages

private struct HangRow: View {
    let hang: HangWatchdog.Hang

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                if hang.stack.isEmpty {
                    Text("Pile d'appels non disponible.").font(.caption).foregroundStyle(.secondary)
                } else {
                    MonoBlock(lines: hang.stack)
                }
                HStack {
                    Button("Copier") { copy(text) }
                }
            }
            .padding(.vertical, 4)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "hourglass").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(hang.killed ? L("App fermée pendant le blocage") : L("Bloquée {0} s", String(format: "%.1f", hang.duration)))
                            .fontWeight(.medium)
                        if hang.build != DebugLog.appBuild { Badge(text: L("Version précédente"), color: .secondary) }
                    }
                    Text([CrashReport.longDate.string(from: hang.date), place].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }

    /// Première fonction de l'app dans la pile, hors adaptateurs générés par le compilateur.
    private var place: String? {
        let generic = ["thunk", "reabstraction", "@objc ", "DynamicIslandMain.main"]
        return hang.stack.first { $0.hasPrefix("DynamicIsland ") && !generic.contains(where: $0.contains) }
            .map { $0.dropFirst("DynamicIsland ".count).trimmingCharacters(in: .whitespaces) }
            .map { $0.replacingOccurrences(of: "DynamicIsland.", with: "") }
    }

    private var text: String {
        "Dynamic Island — \(L("blocage du {0}", CrashReport.longDate.string(from: hang.date))) (build \(hang.build))\n"
            + hang.stack.joined(separator: "\n")
    }
}

// MARK: - Journal de débogage

private struct LogViewer: View {
    @ObservedObject var journal: CrashJournal
    @StateObject private var lines = UIBox<[String]>([])
    @StateObject private var level = UIBox(DebugLog.Level.debug)
    @StateObject private var query = UIBox("")
    @StateObject private var confirmClear = UIBox(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Niveau", selection: $level.value) {
                    Text("Tout").tag(DebugLog.Level.debug)
                    Text("Infos et plus").tag(DebugLog.Level.info)
                    Text("Avertissements et erreurs").tag(DebugLog.Level.warning)
                    Text("Erreurs").tag(DebugLog.Level.error)
                }
                .labelsHidden()
                .fixedSize()
                TextField("", text: $query.value, prompt: Text("Rechercher dans le journal"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            }
            let shown = filtered
            ScrollViewReader { proxy in
                ScrollView {
                    Text(shown.isEmpty ? L("Journal vide.") : shown.joined(separator: "\n"))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(shown.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    Color.clear.frame(height: 1).id("bottom")
                }
                .frame(height: 320)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.1)))
                .onChange(of: lines.value.count) { _ in proxy.scrollTo("bottom", anchor: .bottom) }
            }
            HStack {
                Text(L("{0} lignes · {1}", shown.count, DebugLog.fileURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
            }
            HStack {
                Button("Actualiser") { load() }
                Button("Copier") { copy(shown.joined(separator: "\n")) }
                Button("Afficher dans le Finder") {
                    if FileManager.default.fileExists(atPath: DebugLog.fileURL.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([DebugLog.fileURL])
                    } else {
                        NSWorkspace.shared.open(DebugLog.folder)
                    }
                }
                Button("Effacer…") { confirmClear.value = true }
                Spacer()
                Button("Tout copier pour le diagnostic") { copy(journal.diagnosticText()) }
                    .buttonStyle(.borderedProminent)
            }
            Text("« Tout copier pour le diagnostic » réunit la version, les derniers plantages, les blocages et la fin du journal : à coller dans un message pour obtenir de l'aide.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { load() }
        .confirmationDialog(L("Effacer le journal de débogage ?"), isPresented: $confirmClear.value) {
            Button(L("Effacer"), role: .destructive) {
                DebugLog.clear()
                DebugLog.info("App", "Journal effacé.")
                load()
            }
        } message: {
            Text("Les rapports de plantage de macOS ne sont pas supprimés.")
        }
    }

    private func load() {
        DispatchQueue.global(qos: .utility).async {
            let raw = DebugLog.tail(1500)
            // Les lignes de suite (piles d'appels…) sont rattachées à l'entrée précédente.
            var entries: [String] = []
            for l in raw {
                if l.hasPrefix("    "), !entries.isEmpty { entries[entries.count - 1] += "\n" + l } else { entries.append(l) }
            }
            DispatchQueue.main.async { lines.value = Array(entries.suffix(500)) }
        }
    }

    private static let order: [DebugLog.Level] = [.debug, .info, .warning, .error]

    private var filtered: [String] {
        let minRank = Self.order.firstIndex(of: level.value) ?? 0
        let q = query.value.trimmingCharacters(in: .whitespaces)
        return lines.value.filter { e in
            if minRank > 0 {
                let rank = Self.order.firstIndex { e.contains("[\($0.rawValue)]") } ?? 1
                if rank < minRank { return false }
            }
            return q.isEmpty || e.localizedCaseInsensitiveContains(q)
        }
    }
}

// MARK: - Outils

/// Bloc de texte à chasse fixe, sélectionnable.
private struct MonoBlock: View {
    let lines: [String]
    var body: some View {
        ScrollView(.horizontal) {
            Text(lines.joined(separator: "\n"))
                .font(.system(size: 10.5, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize()
                .padding(8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
    }
}

private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
