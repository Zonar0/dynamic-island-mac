import AppKit
import EventKit
import IOBluetooth
import IOKit.ps
import Network

// MARK: - Batterie

/// État de l'alimentation, observable par l'île (icône de charge).
@MainActor
final class PowerState: ObservableObject {
    static let shared = PowerState()
    @Published private(set) var hasBattery = false
    @Published private(set) var level = 100
    @Published private(set) var onAC = false
    @Published private(set) var charging = false
    /// Minutes avant batterie vide (sur batterie) ou avant charge complète (en charge) ; nil si en calcul.
    @Published private(set) var minutesToEmpty: Int?
    @Published private(set) var minutesToFull: Int?
    /// Santé : capacité actuelle / capacité d'origine (%), et nombre de cycles.
    @Published private(set) var health: Int?
    @Published private(set) var cycles: Int?

    func update(_ s: BatteryMonitor.State?) {
        guard let s else { hasBattery = false; return }
        if !hasBattery { hasBattery = true }
        if level != s.level { level = s.level }
        if onAC != s.onAC { onAC = s.onAC }
        if charging != s.charging { charging = s.charging }
        if minutesToEmpty != s.minutesToEmpty { minutesToEmpty = s.minutesToEmpty }
        if minutesToFull != s.minutesToFull { minutesToFull = s.minutesToFull }
        if health != s.health { health = s.health }
        if cycles != s.cycles { cycles = s.cycles }
    }

    /// « 2 h 31 » / « 45 min ».
    static func format(minutes m: Int) -> String {
        m >= 60 ? "\(m / 60) h \(String(format: "%02d", m % 60))" : "\(m) min"
    }

    /// Texte d'autonomie : « 2 h 31 restantes », « Plein dans 45 min », « Calcul… ».
    var timeText: String? {
        guard hasBattery else { return nil }
        if onAC {
            if level >= 100 || (!charging && level >= 79) { return charging ? nil : L("Charge en pause") }
            return minutesToFull.map { L("Plein dans {0}", Self.format(minutes: $0)) } ?? L("Calcul…")
        }
        return minutesToEmpty.map { "\(Self.format(minutes: $0)) restantes" } ?? L("Calcul…")
    }
}

/// Branchement / débranchement du chargeur et alertes de batterie faible (20 %, 10 %).
final class BatteryMonitor {
    enum Event {
        case plugged(level: Int, charging: Bool)
        case unplugged(level: Int)
        case low(level: Int)
        /// La charge atteint 80 % : débrancher préserve la batterie.
        case reached80(level: Int)
    }
    private var alerted80 = false

    var onEvent: ((Event) -> Void)?
    private var source: CFRunLoopSource?
    private var lastOnAC: Bool?
    private var alerted: Set<Int> = []

    struct State {
        let level: Int; let onAC: Bool; let charging: Bool
        var minutesToEmpty: Int? = nil
        var minutesToFull: Int? = nil
        var health: Int? = nil
        var cycles: Int? = nil
    }

    /// Santé et cycles lus dans le registre de la batterie.
    static func readHealth() -> (health: Int?, cycles: Int?) {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard svc != 0 else { return (nil, nil) }
        defer { IOObjectRelease(svc) }
        func prop(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(svc, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
        let data = prop("BatteryData") as? [String: Any] ?? [:]
        let design = (prop("DesignCapacity") as? Int) ?? (data["DesignCapacity"] as? Int)
        let nominal = (prop("NominalChargeCapacity") as? Int) ?? (data["NominalChargeCapacity"] as? Int)
            ?? (prop("AppleRawMaxCapacity") as? Int)
        let cycles = prop("CycleCount") as? Int
        var health: Int?
        if let design, let nominal, design > 0 { health = min(100, Int((Double(nominal) / Double(design) * 100).rounded())) }
        return (health, cycles)
    }

    static func read() -> State? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            let onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            let toEmpty = (d[kIOPSTimeToEmptyKey] as? Int).flatMap { $0 > 0 ? $0 : nil }
            let toFull = (d[kIOPSTimeToFullChargeKey] as? Int).flatMap { $0 > 0 ? $0 : nil }
            let h = readHealth()
            return State(level: max > 0 ? Int((Double(cur) / Double(max) * 100).rounded()) : cur, onAC: onAC, charging: charging,
                         minutesToEmpty: onAC ? nil : toEmpty, minutesToFull: onAC ? toFull : nil, health: h.health, cycles: h.cycles)
        }
        return nil
    }

    func start() {
        let initial = Self.read()
        lastOnAC = initial?.onAC
        DispatchQueue.main.async { MainActor.assumeIsolated { PowerState.shared.update(initial) } }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            Unmanaged<BatteryMonitor>.fromOpaque(ctx).takeUnretainedValue().check()
        }, ctx)?.takeRetainedValue() else { return }
        source = src
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
    }

    private func check() {
        let state = Self.read()
        DispatchQueue.main.async { MainActor.assumeIsolated { PowerState.shared.update(state) } }
        guard let s = state else { return }
        if let last = lastOnAC, last != s.onAC {
            onEvent?(s.onAC ? .plugged(level: s.level, charging: s.charging) : .unplugged(level: s.level))
        }
        lastOnAC = s.onAC
        if s.onAC {
            alerted.removeAll()
            if s.charging && s.level >= 80 && s.level < 95 && !alerted80 {
                alerted80 = true
                onEvent?(.reached80(level: s.level))
            }
        } else {
            alerted80 = false
            for threshold in [20, 10] where s.level <= threshold && !alerted.contains(threshold) {
                alerted.insert(threshold)
                if threshold == 10 || s.level > 10 { onEvent?(.low(level: s.level)) }
                break
            }
        }
    }
}

// MARK: - Bluetooth / AirPods

/// Connexion d'un appareil Bluetooth, avec la batterie (écouteurs gauche/droite/boîtier si disponible).
final class BluetoothMonitor: NSObject {
    struct Connection {
        let name: String
        let symbol: String
        let battery: String?
    }

    /// Écouteurs, enceintes, claviers, souris : annoncés. Téléphones, ordinateurs… : non
    /// (un iPhone se connecte aussi en Bluetooth quand on active son partage de connexion).
    enum Kind { case accessory, phone, other }

    var onConnect: ((Connection) -> Void)?
    var onDisconnect: ((String) -> Void)?
    /// Un téléphone vient de se connecter (utile pour nommer un partage de connexion).
    var onPhoneConnect: ((String) -> Void)?
    private var connectNote: IOBluetoothUserNotification?
    private var startDate = Date()

    func start() {
        startDate = Date()
        connectNote = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(connected(_:device:)))
    }

    /// Dernière annonce par appareil : une reconnexion éclair n'est pas réannoncée.
    private var lastAnnounced: [String: Date] = [:]

    @objc private func connected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        // IOBluetooth appelle ce sélecteur sur sa propre file (coordinatorQueue) : tout le reste de l'app
        // (île, réglages) vit sur le fil principal. Y appeler l'île directement faisait planter l'app.
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.connected(note, device: device) }
            return
        }
        DebugLog.info("Bluetooth", "Connecté : \(device.name ?? "?") (classe \(device.deviceClassMajor))")
        device.register(forDisconnectNotification: self, selector: #selector(disconnected(_:device:)))
        // Au lancement, macOS signale tous les appareils déjà connectés : on les ignore.
        guard Date().timeIntervalSince(startDate) > 4 else { return }
        let name = device.name ?? L("Appareil Bluetooth")
        switch Self.kind(of: device) {
        case .phone, .other:
            onPhoneConnect?(name)
            return
        case .accessory: break
        }
        // Coupures / reconnexions éclair (signal faible…) : une seule annonce par minute et par appareil.
        if let last = lastAnnounced[name], Date().timeIntervalSince(last) < 60 { return }
        lastAnnounced[name] = Date()
        let symbol = Self.symbol(for: device)
        // La batterie n'est connue qu'une à deux secondes après la connexion.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.5) {
            let battery = Self.batteryText(for: name)
            DispatchQueue.main.async { self.onConnect?(Connection(name: name, symbol: symbol, battery: battery)) }
        }
    }

    @objc private func disconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.disconnected(note, device: device) }
            return
        }
        DebugLog.info("Bluetooth", "Déconnecté : \(device.name ?? "?")")
        note.unregister()
        guard Self.kind(of: device) == .accessory else { return }
        onDisconnect?(device.name ?? L("Appareil Bluetooth"))
    }

    static func kind(of device: IOBluetoothDevice) -> Kind {
        let n = (device.name ?? "").lowercased()
        if n.contains("airpods") || n.contains("beats") || n.contains("headphone") || n.contains("casque")
            || n.contains("buds") || n.contains("speaker") || n.contains("enceinte") { return .accessory }
        if n.contains("iphone") || n.contains("ipad") || n.contains("watch") || n.contains("macbook") || n.contains("imac") { return .phone }
        switch device.deviceClassMajor {
        case 0x04, 0x05: return .accessory      // Audio/Vidéo, Périphériques (clavier, souris, trackpad)
        case 0x02: return .phone
        default:
            // Classe inconnue : c'est le cas des iPhone / iPad / Mac qui se connectent en coulisses
            // (Continuité, Handoff, partage de connexion). On ne les annonce pas.
            return .other
        }
    }

    private static func symbol(for device: IOBluetoothDevice) -> String {
        let n = (device.name ?? "").lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("beats") { return "beats.headphones" }
        switch device.deviceClassMajor {
        case 0x04: return "headphones"            // Audio/Vidéo
        case 0x05: return n.contains("mouse") || n.contains("souris") ? "magicmouse" : "keyboard"
        case 0x02: return "iphone"
        default: return "dot.radiowaves.left.and.right"
        }
    }

    /// Lit les niveaux de batterie via system_profiler (seule source publique pour les AirPods).
    private static func batteryText(for name: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        p.arguments = ["SPBluetoothDataType", "-json", "-detailLevel", "basic"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let section = (root["SPBluetoothDataType"] as? [[String: Any]])?.first,
              let connected = section["device_connected"] as? [[String: Any]] else { return nil }
        for entry in connected {
            guard let info = entry[name] as? [String: Any] else { continue }
            var parts: [String] = []
            if let l = info["device_batteryLevelLeft"] as? String { parts.append("G \(l)") }
            if let r = info["device_batteryLevelRight"] as? String { parts.append("D \(r)") }
            if let c = info["device_batteryLevelCase"] as? String { parts.append(L("Boîtier {0}", c)) }
            if parts.isEmpty, let m = info["device_batteryLevelMain"] as? String { parts.append(L("Batterie {0}", m)) }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        return nil
    }
}

// MARK: - Calendrier

/// Rappels dans l'île avant les événements du calendrier (et au moment où ils commencent).
@MainActor
final class CalendarMonitor: ObservableObject {
    static let shared = CalendarMonitor()

    @Published private(set) var authorized = false
    @Published private(set) var nextEvent: (title: String, start: Date)?

    var onReminder: ((String, Date, Int) -> Void)?

    private let store = EKEventStore()
    private var timer: Timer?
    private var notified: Set<String> = []

    private init() { refreshAuthorization() }

    func refreshAuthorization() {
        authorized = EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    func requestAccess(_ completion: @escaping (Bool) -> Void) {
        store.requestFullAccessToEvents { granted, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.refreshAuthorization()
                    if granted { self.check() }
                    completion(granted)
                }
            }
        }
    }

    func start() {
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        check()
    }

    func check() {
        refreshAuthorization()
        let settings = AppSettings.shared
        guard settings.calendarAlerts, authorized else { nextEvent = nil; return }
        let now = Date()
        let lead = max(1, settings.calendarLeadMinutes)
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-60), end: now.addingTimeInterval(12 * 3600), calendars: nil)
        let events = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.startDate > now.addingTimeInterval(-60) }
            .sorted { $0.startDate < $1.startDate }
        nextEvent = events.first.map { ($0.title ?? L("Événement"), $0.startDate) }

        for e in events {
            let minutes = e.startDate.timeIntervalSince(now) / 60
            let id = (e.eventIdentifier ?? e.title ?? "") + "\(e.startDate.timeIntervalSince1970)"
            if minutes <= Double(lead) && minutes > 1, !notified.contains(id + "lead") {
                notified.insert(id + "lead")
                onReminder?(e.title ?? L("Événement"), e.startDate, Int(minutes.rounded()))
            } else if minutes <= 1 && minutes > -1, !notified.contains(id + "now") {
                notified.insert(id + "now")
                onReminder?(e.title ?? L("Événement"), e.startDate, 0)
            }
        }
        if notified.count > 500 { notified.removeAll() }
    }
}

// MARK: - Partage de connexion (iPhone)

/// Détecte l'arrivée sur / le départ d'un partage de connexion : réseau « coûteux » (marqué ainsi par macOS
/// pour les partages iPhone) ou changement de réseau juste après la connexion Bluetooth d'un téléphone.
@MainActor
final class HotspotMonitor {
    var onChange: ((_ connected: Bool, _ name: String?) -> Void)?
    private let monitor = NWPathMonitor()
    private var onHotspot = false
    private var recentPhone: (name: String, date: Date)?
    private var pending: DispatchWorkItem?
    private var started = Date()

    func phoneConnected(_ name: String) {
        recentPhone = (name, Date())
    }

    func start() {
        started = Date()
        monitor.pathUpdateHandler = { [weak self] path in
            let expensive = path.status == .satisfied && path.isExpensive
            let wifi = path.usesInterfaceType(.wifi)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.evaluate(expensive: expensive, wifi: wifi, satisfied: path.status == .satisfied) }
            }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    private func evaluate(expensive: Bool, wifi: Bool, satisfied: Bool) {
        let phoneJustConnected = recentPhone.map { Date().timeIntervalSince($0.date) < 25 } ?? false
        let hotspot = satisfied && wifi && (expensive || (phoneJustConnected && !onHotspot))
        // Les changements de chemin réseau arrivent en rafale : on attend qu'ils se stabilisent.
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, hotspot != self.onHotspot else { return }
                self.onHotspot = hotspot
                // Pas d'annonce pour l'état initial au lancement de l'app.
                guard Date().timeIntervalSince(self.started) > 3 else { return }
                self.onChange?(hotspot, self.recentPhone?.name)
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }
}
