import AppKit
import CoreGraphics
import IOKit

/// DDC/CI sur Apple Silicon (IOAVService, symboles privés d'IOKit chargés dynamiquement).
/// Permet de régler la luminosité (VCP 0x10) et le volume (VCP 0x62) d'un écran externe compatible.
final class DDCService: @unchecked Sendable {
    private typealias CreateFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias I2CFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    private static let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
    private static let create: CreateFn? = sym("IOAVServiceCreateWithService")
    private static let readI2C: I2CFn? = sym("IOAVServiceReadI2C")
    private static let writeI2C: I2CFn? = sym("IOAVServiceWriteI2C")

    private static func sym<T>(_ name: String) -> T? {
        guard let iokit, let p = dlsym(iokit, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }

    private let service: CFTypeRef

    private init(service: CFTypeRef) { self.service = service }

    /// Tous les services AV des ports externes (un par port ; seul celui branché répond).
    static func externalServices() -> [DDCService] {
        guard let create else { return [] }
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [DDCService] = []
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            defer { IOObjectRelease(entry) }
            let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            guard location == "External", let svc = create(kCFAllocatorDefault, entry)?.takeRetainedValue() else { continue }
            result.append(DDCService(service: svc))
        }
        return result
    }

    private static func checksum(_ initial: UInt8, _ data: [UInt8], upTo end: Int) -> UInt8 {
        var c = initial
        for i in 0...end { c ^= data[i] }
        return c
    }

    private func communicate(send: [UInt8], replyLength: Int) -> [UInt8]? {
        guard let writeI2C = Self.writeI2C, let readI2C = Self.readI2C else { return nil }
        var packet: [UInt8] = [UInt8(0x80 | (send.count + 1)), UInt8(send.count)] + send + [0]
        packet[packet.count - 1] = Self.checksum(send.count == 1 ? 0x6E : 0x6E ^ 0x51, packet, upTo: packet.count - 2)
        for _ in 0..<3 {
            var wrote = false
            for _ in 0..<2 {
                usleep(10_000)
                if writeI2C(service, 0x37, 0x51, &packet, UInt32(packet.count)) == 0 { wrote = true }
            }
            if replyLength == 0 { if wrote { return [] } else { continue } }
            usleep(50_000)
            var reply = [UInt8](repeating: 0, count: replyLength)
            if readI2C(service, 0x37, 0x51, &reply, UInt32(reply.count)) == 0,
               Self.checksum(0x50, reply, upTo: reply.count - 2) == reply[reply.count - 1] {
                return reply
            }
            usleep(20_000)
        }
        return nil
    }

    /// Lit une valeur VCP : (courante, maximum).
    func read(_ vcp: UInt8) -> (current: UInt16, max: UInt16)? {
        guard let r = communicate(send: [vcp], replyLength: 11), r[2] == 0x02, r[3] == 0x00 else { return nil }
        let maxV = UInt16(r[6]) << 8 | UInt16(r[7])
        let cur = UInt16(r[8]) << 8 | UInt16(r[9])
        return maxV > 0 ? (cur, maxV) : nil
    }

    @discardableResult
    func write(_ vcp: UInt8, value: UInt16) -> Bool {
        // Paquet « Set VCP » : 0x84 0x03 vcp hi lo chk (0x03 = opcode = longueur utile).
        communicate(send: [vcp, UInt8(value >> 8), UInt8(value & 0xFF)], replyLength: 0) != nil
    }
}

/// Luminosité et volume d'un écran externe : DDC si l'écran le gère, sinon atténuation logicielle (gamma).
final class ExternalDisplayControl: @unchecked Sendable {
    static let shared = ExternalDisplayControl()

    enum BrightnessMode: Equatable { case unknown, ddc, software }

    private let queue = DispatchQueue(label: "dynamicisland.ddc", qos: .userInitiated)
    private var brightnessService: DDCService?
    private var brightnessMax: UInt16 = 100
    private var volumeService: DDCService?
    private var volumeMax: UInt16 = 100
    private var probedVolume = false
    private var pendingBrightness: Float?
    private var writingBrightness = false

    /// Lus depuis le fil principal.
    private(set) var brightnessMode: BrightnessMode = .unknown
    private(set) var brightness: Float = 1
    private(set) var ddcVolume: Float?

    private init() {}

    /// Sonde DDC en arrière-plan (au lancement), pour que les touches réagissent instantanément ensuite.
    func probe(completion: (@MainActor () -> Void)? = nil) {
        queue.async {
            var mode: BrightnessMode = .software
            var level: Float = 1
            for svc in DDCService.externalServices() {
                if let r = svc.read(0x10) {
                    self.brightnessService = svc
                    self.brightnessMax = r.max
                    level = Float(r.current) / Float(r.max)
                    mode = .ddc
                    break
                }
            }
            DispatchQueue.main.async {
                self.brightnessMode = mode
                if mode == .ddc { self.brightness = level }
                if let completion { MainActor.assumeIsolated { completion() } }
            }
        }
    }

    /// Applique une luminosité 0…1 (appelé depuis le fil principal).
    func setBrightness(_ value: Float) {
        brightness = max(0, min(1, value))
        switch brightnessMode {
        case .ddc:
            // On ne garde que la dernière valeur demandée : les écritures DDC sont lentes.
            pendingBrightness = brightness
            guard !writingBrightness else { return }
            writingBrightness = true
            queue.async { self.flushBrightness() }
        case .software, .unknown:
            Self.applyGamma(brightness)
        }
    }

    private func flushBrightness() {
        while true {
            var target: Float?
            DispatchQueue.main.sync {
                target = self.pendingBrightness
                self.pendingBrightness = nil
                if target == nil { self.writingBrightness = false }
            }
            guard let target, let svc = brightnessService else { return }
            svc.write(0x10, value: UInt16((target * Float(brightnessMax)).rounded()))
        }
    }

    /// Volume via DDC (écran avec haut-parleurs compatibles). Renvoie nil si non géré.
    func setVolume(_ value: Float, completion: @escaping @MainActor (Bool) -> Void) {
        queue.async {
            if !self.probedVolume {
                self.probedVolume = true
                for svc in DDCService.externalServices() {
                    if let r = svc.read(0x62) {
                        self.volumeService = svc
                        self.volumeMax = r.max
                        break
                    }
                }
            }
            guard let svc = self.volumeService else {
                DispatchQueue.main.async { MainActor.assumeIsolated { completion(false) } }
                return
            }
            let ok = svc.write(0x62, value: UInt16((max(0, min(1, value)) * Float(self.volumeMax)).rounded()))
            DispatchQueue.main.async {
                if ok { self.ddcVolume = value }
                MainActor.assumeIsolated { completion(ok) }
            }
        }
    }

    var hasDDCVolume: Bool { volumeService != nil }

    // MARK: - Atténuation logicielle

    static func externalDisplays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        return ids.filter { CGDisplayIsBuiltin($0) == 0 && CGDisplayIsActive($0) != 0 }
    }

    static func applyGamma(_ value: Float) {
        // 0 → 12 % de luminosité, pour ne jamais obtenir un écran noir.
        let m = CGGammaValue(0.12 + 0.88 * max(0, min(1, value)))
        for d in externalDisplays() {
            CGSetDisplayTransferByFormula(d, 0, m, 1, 0, m, 1, 0, m, 1)
        }
    }

    /// Réapplique l'atténuation (macOS la réinitialise parfois lors d'un changement d'écran).
    func reapplyIfNeeded() {
        if brightnessMode == .software && brightness < 0.999 { Self.applyGamma(brightness) }
    }

    static func restore() { CGDisplayRestoreColorSyncSettings() }
}
