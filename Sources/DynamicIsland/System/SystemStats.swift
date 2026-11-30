import AppKit
import IOBluetooth
import IOKit

/// CPU, mémoire et température (relevés seulement pendant que l'onglet Système est affiché).
@MainActor
final class SystemStats: ObservableObject {
    static let shared = SystemStats()

    @Published private(set) var cpu: Double = 0          // 0…1
    @Published private(set) var memoryUsed: Double = 0   // octets
    @Published private(set) var memoryTotal: Double = Double(ProcessInfo.processInfo.physicalMemory)
    @Published private(set) var memoryPressure: Double = 0
    @Published private(set) var cpuTemp: Double?
    @Published private(set) var batteryTemp: Double?
    @Published private(set) var accessories: [AccessoryBattery] = []

    struct AccessoryBattery: Identifiable, Equatable {
        let id: String
        let name: String
        let level: Int
        let symbol: String
    }

    private var timer: Timer?
    private var lastTicks: [UInt32]?
    private let queue = DispatchQueue(label: "dynamicisland.stats", qos: .utility)
    private var users = 0

    /// Plusieurs îles peuvent afficher l'onglet : comptage des utilisateurs.
    func setSampling(_ on: Bool) {
        users = max(0, users + (on ? 1 : -1))
        if users > 0, timer == nil {
            sample()
            let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.sample() } }
            t.tolerance = 0.5
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if users == 0 {
            timer?.invalidate(); timer = nil
        }
        NetworkMonitor.shared.setRateSampling(users > 0)
    }

    private func sample() {
        let prev = lastTicks
        queue.async {
            let ticks = Self.cpuTicks()
            let mem = Self.memory()
            let temps = Temperature.read()
            let acc = Self.accessoryBatteries()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let prev, prev.count == ticks.count, ticks.count >= 4 {
                        // user, system, idle, nice
                        let d = zip(ticks, prev).map { Double($0 &- $1) }
                        let busy = d[0] + d[1] + d[3], total = busy + d[2]
                        if total > 0 { self.cpu = busy / total }
                    }
                    self.lastTicks = ticks
                    self.memoryUsed = mem.used
                    self.memoryPressure = mem.used / max(1, self.memoryTotal)
                    self.cpuTemp = temps.cpu
                    self.batteryTemp = temps.battery
                    if acc != self.accessories { self.accessories = acc }
                }
            }
        }
    }

    private nonisolated static func cpuTicks() -> [UInt32] {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard r == KERN_SUCCESS else { return [] }
        let t = info.cpu_ticks
        return [t.0, t.1, t.2, t.3]
    }

    private nonisolated static func memory() -> (used: Double, total: Double) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard r == KERN_SUCCESS else { return (0, 0) }
        let page = Double(vm_kernel_page_size)
        // Comme le Moniteur d'activité : mémoire de l'app + câblée + compressée.
        let app = Double(stats.internal_page_count) - Double(stats.purgeable_count)
        let used = (app + Double(stats.wire_count) + Double(stats.compressor_page_count)) * page
        return (used, Double(ProcessInfo.processInfo.physicalMemory))
    }

    /// Batteries des accessoires Bluetooth (claviers / souris / trackpads Apple, AirPods…).
    nonisolated static func accessoryBatteries() -> [AccessoryBattery] {
        var out: [AccessoryBattery] = []
        // 1. Accessoires HID (Magic Keyboard / Mouse / Trackpad et compatibles).
        var iter: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleDeviceManagementHIDEventService"), &iter) == KERN_SUCCESS {
            var s = IOIteratorNext(iter)
            while s != 0 {
                let level = IORegistryEntryCreateCFProperty(s, "BatteryPercent" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int
                let name = IORegistryEntryCreateCFProperty(s, "Product" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
                if let level, let name {
                    let lower = name.lowercased()
                    let symbol = lower.contains("keyboard") || lower.contains("clavier") ? "keyboard"
                        : (lower.contains("trackpad") ? "rectangle.and.hand.point.up.left" : "magicmouse")
                    out.append(AccessoryBattery(id: "hid-\(name)", name: name, level: level, symbol: symbol))
                }
                IOObjectRelease(s)
                s = IOIteratorNext(iter)
            }
            IOObjectRelease(iter)
        }
        // 2. Écouteurs Bluetooth (AirPods, Beats…) : sélecteurs de batterie d'IOBluetooth.
        for d in (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? [] where d.isConnected() {
            let name = d.name ?? L("Appareil Bluetooth")
            func val(_ sel: String) -> Int? {
                guard d.responds(to: NSSelectorFromString(sel)) else { return nil }
                let v = (d.value(forKey: sel) as? NSNumber)?.intValue ?? 0
                return v > 0 ? v : nil
            }
            let left = val("batteryPercentLeft"), right = val("batteryPercentRight")
            if left != nil || right != nil {
                let lvl = [left, right].compactMap { $0 }.min() ?? 0
                out.append(AccessoryBattery(id: "bt-\(name)", name: name, level: lvl, symbol: "airpodspro"))
                if let c = val("batteryPercentCase") {
                    out.append(AccessoryBattery(id: "bt-\(name)-case", name: L("Boîtier"), level: c, symbol: "airpodsprochargingcase"))
                }
            } else if let single = val("batteryPercentSingle") {
                out.append(AccessoryBattery(id: "bt-\(name)", name: name, level: single, symbol: "headphones"))
            }
        }
        return out
    }
}

/// Capteurs de température (Apple Silicon) via le système d'évènements HID.
enum Temperature {
    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatchFn = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias CopyServicesFn = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyEventFn = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias GetFloatFn = @convention(c) (AnyObject, Int32) -> Double
    private typealias CopyPropFn = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?

    private struct API: @unchecked Sendable {
        let client: AnyObject
        let services: [AnyObject]
        let names: [String]
        let copyEvent: CopyEventFn
        let getFloat: GetFloatFn
    }

    private static let api: API? = {
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let c = dlsym(h, "IOHIDEventSystemClientCreate"), let m = dlsym(h, "IOHIDEventSystemClientSetMatching"),
              let cs = dlsym(h, "IOHIDEventSystemClientCopyServices"), let ce = dlsym(h, "IOHIDServiceClientCopyEvent"),
              let gf = dlsym(h, "IOHIDEventGetFloatValue"), let cp = dlsym(h, "IOHIDServiceClientCopyProperty") else { return nil }
        let create = unsafeBitCast(c, to: CreateFn.self)
        let setMatch = unsafeBitCast(m, to: SetMatchFn.self)
        let copyServices = unsafeBitCast(cs, to: CopyServicesFn.self)
        let copyProp = unsafeBitCast(cp, to: CopyPropFn.self)
        guard let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        _ = setMatch(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let services = (copyServices(client)?.takeRetainedValue() as? [AnyObject]) ?? []
        let names = services.map { (copyProp($0, "Product" as CFString)?.takeRetainedValue() as? String) ?? "" }
        return API(client: client, services: services, names: names,
                   copyEvent: unsafeBitCast(ce, to: CopyEventFn.self), getFloat: unsafeBitCast(gf, to: GetFloatFn.self))
    }()

    /// Température moyenne des cœurs CPU et de la batterie (°C).
    static func read() -> (cpu: Double?, battery: Double?) {
        guard let api else { return (nil, nil) }
        var cores: [Double] = [], dies: [Double] = [], battery: [Double] = []
        for (s, name) in zip(api.services, api.names) {
            guard let e = api.copyEvent(s, 15, 0, 0)?.takeRetainedValue() else { continue }
            let v = api.getFloat(e, 15 << 16)
            guard v > 5, v < 130 else { continue }
            if name.contains("ACC MTR") { cores.append(v) }
            else if name.contains("tdie") { dies.append(v) }
            else if name.contains("battery") { battery.append(v) }
        }
        let cpuSet = cores.isEmpty ? dies : cores
        let cpu = cpuSet.isEmpty ? nil : cpuSet.reduce(0, +) / Double(cpuSet.count)
        let bat = battery.isEmpty ? nil : battery.max()
        return (cpu, bat)
    }
}
