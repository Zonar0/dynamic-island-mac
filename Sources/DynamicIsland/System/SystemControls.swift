import AppKit
import AudioToolbox
import CoreAudio
import CoreGraphics

// MARK: - Volume (CoreAudio)

enum SystemVolume {
    private static var defaultOutput: AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        let st = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return st == noErr && id != 0 ? id : nil
    }

    private static func address(_ sel: AudioObjectPropertySelector,
                                element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
    }

    private static func settable(_ dev: AudioDeviceID, _ addr: inout AudioObjectPropertyAddress) -> Bool {
        guard AudioObjectHasProperty(dev, &addr) else { return false }
        var ok: DarwinBoolean = false
        return AudioObjectIsPropertySettable(dev, &addr, &ok) == noErr && ok.boolValue
    }

    /// Nom de la sortie audio (ex. « SAMSUNG »).
    static var deviceName: String {
        guard let dev = defaultOutput else { return L("la sortie audio") }
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &name) == noErr, let n = name else { return L("la sortie audio") }
        return n.takeRetainedValue() as String
    }

    /// Vrai si macOS peut régler le volume de la sortie actuelle (faux pour la plupart des TV en HDMI).
    static var canSetVolume: Bool {
        guard let dev = defaultOutput else { return false }
        var main = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        if settable(dev, &main) { return true }
        var ch = address(kAudioDevicePropertyVolumeScalar, element: 1)
        return settable(dev, &ch)
    }

    static var canMute: Bool {
        guard let dev = defaultOutput else { return false }
        var addr = address(kAudioDevicePropertyMute)
        return settable(dev, &addr)
    }

    static func get() -> Float? {
        guard let dev = defaultOutput else { return nil }
        var v = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        var main = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        if AudioObjectHasProperty(dev, &main), AudioObjectGetPropertyData(dev, &main, 0, nil, &size, &v) == noErr {
            return v
        }
        var ch = address(kAudioDevicePropertyVolumeScalar, element: 1)
        if AudioObjectHasProperty(dev, &ch), AudioObjectGetPropertyData(dev, &ch, 0, nil, &size, &v) == noErr {
            return v
        }
        return nil
    }

    @discardableResult
    static func set(_ value: Float) -> Bool {
        guard let dev = defaultOutput else { return false }
        var v = Float32(max(0, min(1, value)))
        let size = UInt32(MemoryLayout<Float32>.size)
        var main = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        if settable(dev, &main) {
            return AudioObjectSetPropertyData(dev, &main, 0, nil, size, &v) == noErr
        }
        var any = false
        for el in [UInt32(1), 2] {
            var ch = address(kAudioDevicePropertyVolumeScalar, element: el)
            if settable(dev, &ch), AudioObjectSetPropertyData(dev, &ch, 0, nil, size, &v) == noErr { any = true }
        }
        return any
    }

    static func isMuted() -> Bool {
        guard let dev = defaultOutput else { return false }
        var m = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = address(kAudioDevicePropertyMute)
        guard AudioObjectHasProperty(dev, &addr),
              AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &m) == noErr else { return false }
        return m != 0
    }

    @discardableResult
    static func setMuted(_ muted: Bool) -> Bool {
        guard let dev = defaultOutput else { return false }
        var m = UInt32(muted ? 1 : 0)
        var addr = address(kAudioDevicePropertyMute)
        guard settable(dev, &addr) else { return false }
        return AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m) == noErr
    }
}

// MARK: - Luminosité de l'écran intégré (frameworks privés DisplayServices / CoreDisplay)

enum DisplayBrightness {
    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias CDGetFn = @convention(c) (CGDirectDisplayID) -> Double
    private typealias CDSetFn = @convention(c) (CGDirectDisplayID, Double) -> Void

    private static let displayServices = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private static let coreDisplay = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_NOW)

    private static func sym<T>(_ handle: UnsafeMutableRawPointer?, _ name: String, as: T.Type) -> T? {
        guard let handle, let p = dlsym(handle, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }

    private static let dsGet = sym(displayServices, "DisplayServicesGetBrightness", as: GetFn.self)
    private static let dsSet = sym(displayServices, "DisplayServicesSetBrightness", as: SetFn.self)
    private static let cdGet = sym(coreDisplay, "CoreDisplay_Display_GetUserBrightness", as: CDGetFn.self)
    private static let cdSet = sym(coreDisplay, "CoreDisplay_Display_SetUserBrightness", as: CDSetFn.self)

    static var builtInDisplay: CGDirectDisplayID? {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        guard count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        return ids.first { CGDisplayIsBuiltin($0) != 0 && CGDisplayIsActive($0) != 0 }
    }

    static func get() -> Float? {
        guard let d = builtInDisplay else { return nil }
        if let dsGet {
            var v: Float = 0
            if dsGet(d, &v) == 0 { return v }
        }
        if let cdGet { return Float(cdGet(d)) }
        return nil
    }

    @discardableResult
    static func set(_ value: Float) -> Bool {
        guard let d = builtInDisplay else { return false }
        let v = max(0, min(1, value))
        if let dsSet, dsSet(d, v) == 0 { return true }
        if let cdSet { cdSet(d, Double(v)); return true }
        return false
    }
}

// MARK: - Détection du plein écran

@MainActor
final class FullscreenDetector {
    var onChange: ((Bool) -> Void)?
    var screenProvider: (() -> NSScreen?)?
    private(set) var isFullscreen = false
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    func stop() {
        timer?.invalidate(); timer = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
    }

    func start() {
        // Les notifications d'espace / d'app couvrent l'essentiel ; ce filet de sécurité reste peu fréquent.
        let t = Timer(timeInterval: 6.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        t.tolerance = 2.0
        RunLoop.main.add(t, forMode: .common)
        timer = t
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.check()
                    // Les transitions d'espace sont animées : on revérifie juste après.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        MainActor.assumeIsolated { self?.check() }
                    }
                }
            })
        }
        check()
    }

    func check() {
        guard let screen = screenProvider?(),
              let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return }
        let bounds = CGDisplayBounds(CGDirectDisplayID(num.uint32Value))
        let myPID = ProcessInfo.processInfo.processIdentifier
        let ignoredOwners: Set<String> = ["Window Server", "Dock", "Control Center", "Centre de contrôle", "Notification Center"]

        var fullscreen = false
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for w in list {
                guard let layer = w[kCGWindowLayer as String] as? Int, layer == 0,
                      let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != myPID,
                      let bdict = w[kCGWindowBounds as String] as? NSDictionary,
                      let r = CGRect(dictionaryRepresentation: bdict) else { continue }
                if let owner = w[kCGWindowOwnerName as String] as? String, ignoredOwners.contains(owner) { continue }
                if let alpha = w[kCGWindowAlpha as String] as? Double, alpha < 0.1 { continue }
                if abs(r.minX - bounds.minX) < 1, abs(r.minY - bounds.minY) < 1,
                   abs(r.width - bounds.width) < 1, abs(r.height - bounds.height) < 1 {
                    fullscreen = true
                    break
                }
            }
        }
        if fullscreen != isFullscreen {
            isFullscreen = fullscreen
            onChange?(fullscreen)
        }
    }
}
