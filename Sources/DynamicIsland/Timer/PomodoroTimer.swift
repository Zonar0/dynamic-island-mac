import AppKit
import SwiftUI

/// Minuteur de l'île : Pomodoro, compte à rebours libre ou chronomètre.
@MainActor
final class PomodoroTimer: ObservableObject {
    enum Mode: String, CaseIterable {
        case pomodoro, countdown, stopwatch
        var label: String {
            switch self {
            case .pomodoro: return L("Pomodoro")
            case .countdown: return L("Minuteur")
            case .stopwatch: return L("Chrono")
            }
        }
        var symbol: String {
            switch self {
            case .pomodoro: return "brain.head.profile"
            case .countdown: return "hourglass"
            case .stopwatch: return "stopwatch"
            }
        }
    }

    enum Phase: String {
        case work, shortBreak, longBreak

        var label: String {
            switch self {
            case .work: return L("Concentration")
            case .shortBreak: return L("Pause courte")
            case .longBreak: return L("Pause longue")
            }
        }
        var symbol: String {
            switch self {
            case .work: return "brain.head.profile"
            case .shortBreak: return "cup.and.saucer.fill"
            case .longBreak: return "figure.walk"
            }
        }
        var color: Color {
            switch self {
            case .work: return Color(red: 1.0, green: 0.42, blue: 0.36)
            case .shortBreak: return Color(red: 0.35, green: 0.85, blue: 0.55)
            case .longBreak: return Color(red: 0.4, green: 0.7, blue: 1.0)
            }
        }
    }

    static let countdownColor = Color(red: 1.0, green: 0.75, blue: 0.3)
    static let stopwatchColor = Color(red: 0.55, green: 0.75, blue: 1.0)

    @Published private(set) var mode: Mode = .pomodoro
    @Published private(set) var phase: Phase = .work
    @Published private(set) var isRunning = false
    /// Secondes restantes (compte à rebours) ou écoulées (chrono).
    @Published private(set) var remaining: Int = 25 * 60
    @Published private(set) var completedWorkSessions = 0
    /// Durée totale de la phase en cours (durée réglée + ajustements ±).
    @Published private(set) var runTotal: Int = 25 * 60
    /// Phase entamée (en cours ou en pause en cours de route).
    @Published private(set) var started = false
    /// Tâche en cours (affichée dans l'île et enregistrée dans les statistiques).
    @Published var taskName: String {
        didSet { UserDefaults.standard.set(taskName, forKey: "pomodoroTaskName") }
    }

    /// (phase terminée, phase suivante)
    var onPhaseComplete: ((Phase, Phase) -> Void)?
    var onCountdownComplete: ((Int) -> Void)?

    private let settings: AppSettings
    private var endDate: Date?
    private var stopwatchStart: Date?
    private var timer: Timer?

    init(settings: AppSettings) {
        self.settings = settings
        taskName = UserDefaults.standard.string(forKey: "pomodoroTaskName") ?? ""
        remaining = duration(for: .work)
        runTotal = remaining
    }

    func duration(for p: Phase) -> Int {
        switch p {
        case .work: return max(1, settings.workMinutes) * 60
        case .shortBreak: return max(1, settings.shortBreakMinutes) * 60
        case .longBreak: return max(1, settings.longBreakMinutes) * 60
        }
    }

    private var configuredDuration: Int {
        switch mode {
        case .pomodoro: return duration(for: phase)
        case .countdown: return max(1, settings.countdownMinutes) * 60
        case .stopwatch: return 0
        }
    }

    var total: Int { runTotal }
    var progress: Double {
        if mode == .stopwatch { return Double(remaining % 60) / 60 }
        return runTotal > 0 ? max(0, min(1, 1 - Double(remaining) / Double(runTotal))) : 0
    }
    /// Minuteur démarré (en cours ou en pause au milieu d'une phase).
    var isActive: Bool { isRunning || started }
    /// Durée réglée (minutes) pour le mode / la phase en cours.
    var phaseMinutes: Int { configuredDuration / 60 }

    var color: Color {
        switch mode {
        case .pomodoro: return phase.color
        case .countdown: return Self.countdownColor
        case .stopwatch: return Self.stopwatchColor
        }
    }
    var symbol: String { mode == .pomodoro ? phase.symbol : mode.symbol }
    var label: String { mode == .pomodoro ? phase.label : mode.label }

    /// Préréglages proposés dans l'île.
    var presets: [Int] {
        switch mode {
        case .pomodoro: return phase == .work ? [15, 25, 45, 60] : [5, 10, 15, 20]
        case .countdown: return [3, 5, 10, 30]
        case .stopwatch: return []
        }
    }

    var remainingText: String {
        let s = remaining
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    func debugSet(remaining r: Int, running: Bool, sessions: Int) {
        remaining = r; isRunning = running; completedWorkSessions = sessions
        started = r < runTotal || running
    }

    // MARK: - Mode

    func setMode(_ m: Mode) {
        guard m != mode else { return }
        stopTicker()
        FocusController.shared.set(false)
        mode = m
        started = false
        runTotal = configuredDuration
        remaining = runTotal
    }

    // MARK: - Commandes

    func toggle() { isRunning ? pause() : start() }

    func start() {
        guard !isRunning else { return }
        if mode == .stopwatch {
            stopwatchStart = Date().addingTimeInterval(-TimeInterval(remaining))
        } else {
            endDate = Date().addingTimeInterval(TimeInterval(remaining))
        }
        isRunning = true
        started = true
        if mode == .pomodoro && phase == .work { FocusController.shared.set(true) }
        // Un tic par seconde, calé sur le changement de seconde (économe et sans à-coups).
        let t = Timer(fire: Date().addingTimeInterval(1.0), interval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// − / + : avant le départ, change la durée (mémorisée) ; en cours, ajoute ou retire du temps.
    func adjust(minutes delta: Int) {
        guard mode != .stopwatch else { return }
        if started {
            let newRemaining = max(60, remaining + delta * 60)
            let applied = newRemaining - remaining
            remaining = newRemaining
            runTotal = max(remaining, runTotal + applied)
            if let endDate { self.endDate = endDate.addingTimeInterval(TimeInterval(applied)) }
        } else {
            setPhaseMinutes(phaseMinutes + delta)
        }
    }

    /// Fixe la durée du mode / de la phase courante (hors session en cours).
    func setPhaseMinutes(_ minutes: Int) {
        let m = max(1, min(180, minutes))
        switch mode {
        case .pomodoro:
            switch phase {
            case .work: settings.workMinutes = m
            case .shortBreak: settings.shortBreakMinutes = m
            case .longBreak: settings.longBreakMinutes = m
            }
        case .countdown: settings.countdownMinutes = m
        case .stopwatch: return
        }
        if !started {
            runTotal = m * 60
            remaining = runTotal
        }
    }

    func pause() {
        update()
        stopTicker()
        FocusController.shared.set(false)
    }

    /// Remet à zéro ; un deuxième appui (Pomodoro) recommence tout le cycle.
    func reset() {
        stopTicker()
        FocusController.shared.set(false)
        if !started && mode == .pomodoro {
            phase = .work
            completedWorkSessions = 0
        }
        started = false
        runTotal = configuredDuration
        remaining = runTotal
    }

    func skip() {
        switch mode {
        case .pomodoro: advance(completed: false)
        case .countdown, .stopwatch: reset()
        }
    }

    /// Appelé quand les durées changent dans les réglages.
    func settingsChanged() {
        guard !started else { return }
        runTotal = configuredDuration
        remaining = runTotal
    }

    private func stopTicker() {
        timer?.invalidate()
        timer = nil
        isRunning = false
        endDate = nil
        stopwatchStart = nil
    }

    private func setRemaining(_ value: Int) {
        guard value != remaining else { return }
        // Mise à jour sans aucune animation héritée : seuls les chiffres changent.
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { remaining = value }
    }

    private func update() {
        if mode == .stopwatch {
            if let stopwatchStart { setRemaining(Int(Date().timeIntervalSince(stopwatchStart))) }
            return
        }
        guard let endDate else { return }
        setRemaining(max(0, Int(endDate.timeIntervalSinceNow.rounded(.up))))
        guard endDate.timeIntervalSinceNow <= 0 else { return }
        if mode == .countdown {
            let minutes = runTotal / 60
            stopTicker()
            started = false
            runTotal = configuredDuration
            remaining = runTotal
            onCountdownComplete?(minutes)
        } else {
            advance(completed: true)
        }
    }

    private func advance(completed: Bool) {
        let old = phase
        let wasRunning = isRunning
        let finishedMinutes = runTotal / 60
        stopTicker()
        let next: Phase
        if old == .work {
            if completed {
                completedWorkSessions += 1
                StatsStore.shared.record(minutes: finishedMinutes, task: taskName)
            }
            let n = max(1, settings.sessionsBeforeLongBreak)
            next = (completed && completedWorkSessions % n == 0) ? .longBreak : .shortBreak
        } else {
            next = .work
        }
        phase = next
        started = false
        runTotal = duration(for: next)
        remaining = runTotal
        if next != .work { FocusController.shared.set(false) }
        if completed {
            onPhaseComplete?(old, next)
            if settings.autoStartNext { start() }
        } else if wasRunning {
            start()
        }
    }
}

// MARK: - Statistiques

struct FocusSession: Codable, Equatable {
    let date: Date
    let minutes: Int
    let task: String
}

@MainActor
final class StatsStore: ObservableObject {
    static let shared = StatsStore()
    @Published private(set) var sessions: [FocusSession] = []
    private let key = "focusSessions"

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let s = try? JSONDecoder().decode([FocusSession].self, from: data) {
            sessions = s
        }
    }

    func record(minutes: Int, task: String) {
        sessions.append(FocusSession(date: Date(), minutes: minutes, task: task.trimmingCharacters(in: .whitespaces)))
        // On garde un an d'historique.
        let limit = Date().addingTimeInterval(-366 * 86400)
        sessions.removeAll { $0.date < limit }
        if let data = try? JSONEncoder().encode(sessions) { UserDefaults.standard.set(data, forKey: key) }
    }

    func reset() {
        sessions = []
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// Minutes et sessions par jour sur les `days` derniers jours (le plus ancien en premier).
    func daily(days: Int) -> [(day: Date, minutes: Int, sessions: Int)] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        return (0..<days).reversed().map { offset in
            let day = cal.date(byAdding: .day, value: -offset, to: today)!
            let items = sessions.filter { cal.isDate($0.date, inSameDayAs: day) }
            return (day, items.reduce(0) { $0 + $1.minutes }, items.count)
        }
    }

    /// Jours consécutifs avec au moins une session (jusqu'à aujourd'hui ou hier).
    var streak: Int {
        let cal = Calendar.current
        var day = cal.startOfDay(for: Date())
        if !sessions.contains(where: { cal.isDate($0.date, inSameDayAs: day) }) {
            day = cal.date(byAdding: .day, value: -1, to: day)!
        }
        var count = 0
        while sessions.contains(where: { cal.isDate($0.date, inSameDayAs: day) }) {
            count += 1
            day = cal.date(byAdding: .day, value: -1, to: day)!
        }
        return count
    }

    /// Tâches les plus travaillées (minutes cumulées).
    func topTasks(limit: Int = 4) -> [(task: String, minutes: Int)] {
        var dict: [String: Int] = [:]
        for s in sessions where !s.task.isEmpty { dict[s.task, default: 0] += s.minutes }
        return dict.sorted { $0.value > $1.value }.prefix(limit).map { ($0.key, $0.value) }
    }
}

// MARK: - Mode Concentration (via Raccourcis)

/// macOS n'offre pas d'API publique pour activer un mode de concentration : on lance deux raccourcis
/// créés par l'utilisateur (action « Activer/Désactiver la concentration »).
@MainActor
final class FocusController {
    static let shared = FocusController()
    private var isOn = false

    func set(_ on: Bool) {
        let s = AppSettings.shared
        guard s.focusAutomation, on != isOn else { return }
        isOn = on
        let name = on ? s.focusOnShortcut : s.focusOffShortcut
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        p.arguments = ["run", name]
        try? p.run()
    }
}
