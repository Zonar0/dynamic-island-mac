import AppKit
import ApplicationServices

enum MediaKey { case volumeUp, volumeDown, mute, brightnessUp, brightnessDown }

struct MediaKeyEvent {
    let key: MediaKey
    let isDown: Bool
    let isRepeat: Bool
    /// ⇧⌥ maintenus : pas fins (1/4 de cran), comme macOS.
    let fine: Bool
}

/// Intercepte les touches volume / luminosité (event tap) pour remplacer le HUD système.
/// Nécessite l'autorisation « Accessibilité ».
final class MediaKeyInterceptor {
    /// Renvoie true si l'événement a été géré (il est alors supprimé et le HUD système n'apparaît pas).
    var handler: ((MediaKeyEvent) -> Bool)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var retryTimer: Timer?
    private var lastBrightnessDown = Date.distantPast

    var isActive: Bool { tap != nil }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func start(prompt: Bool) {
        guard tap == nil else { return }
        guard Self.isTrusted else {
            if prompt { Self.requestTrust() }
            scheduleRetry()
            return
        }
        let mask: CGEventMask = (1 << 14) // NX_SYSDEFINED
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: mediaKeyTapCallback, userInfo: refcon) else {
            scheduleRetry()
            return
        }
        self.tap = tap
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        source = src
        CGEvent.tapEnable(tap: tap, enable: true)
        retryTimer?.invalidate()
        retryTimer = nil
    }

    func stop() {
        retryTimer?.invalidate()
        retryTimer = nil
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    private func scheduleRetry() {
        guard retryTimer == nil else { return }
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, Self.isTrusted else { return }
            self.retryTimer?.invalidate()
            self.retryTimer = nil
            self.start(prompt: false)
        }
        RunLoop.main.add(t, forMode: .common)
        retryTimer = t
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }

        if type.rawValue == 14 {
            guard let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return pass }
            let data1 = ns.data1
            let code = (data1 & 0xFFFF_0000) >> 16
            let flags = data1 & 0xFFFF
            let isDown = ((flags & 0xFF00) >> 8) == 0xA
            let isRepeat = (flags & 0x1) == 1
            let key: MediaKey
            switch code {
            case 0: key = .volumeUp
            case 1: key = .volumeDown
            case 7: key = .mute
            case 2: key = .brightnessUp
            case 3: key = .brightnessDown
            default: return pass
            }
            if (key == .brightnessUp || key == .brightnessDown) && isDown {
                // Certains claviers envoient aussi un keyDown 144/145 pour la même pression.
                if Date().timeIntervalSince(lastBrightnessDown) < 0.06 { return nil }
                lastBrightnessDown = Date()
            }
            let fine = ns.modifierFlags.contains(.shift) && ns.modifierFlags.contains(.option)
            let ev = MediaKeyEvent(key: key, isDown: isDown, isRepeat: isRepeat, fine: fine)
            return (handler?(ev) ?? false) ? nil : pass
        }

        if type == .keyDown || type == .keyUp {
            let kc = event.getIntegerValueField(.keyboardEventKeycode)
            guard kc == 144 || kc == 145 else { return pass }
            let isDown = type == .keyDown
            if isDown {
                if Date().timeIntervalSince(lastBrightnessDown) < 0.06 { return nil }
                lastBrightnessDown = Date()
            }
            let f = event.flags
            let ev = MediaKeyEvent(key: kc == 144 ? .brightnessUp : .brightnessDown, isDown: isDown,
                                   isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                                   fine: f.contains(.maskShift) && f.contains(.maskAlternate))
            return (handler?(ev) ?? false) ? nil : pass
        }
        return pass
    }
}

private func mediaKeyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                 refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let me = Unmanaged<MediaKeyInterceptor>.fromOpaque(refcon).takeUnretainedValue()
    return me.handle(type: type, event: event)
}
