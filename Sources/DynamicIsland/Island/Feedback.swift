import AppKit
import SwiftUI

/// Retour haptique (trackpad Force Touch) et sons d'interface.
@MainActor
enum Feedback {
    enum Kind { case tap, open, close }

    static let soundNames = ["Pop", "Tink", "Purr", "Bottle", "Morse", "Glass", "Frog", "Submarine"]
    private static var cache: [String: NSSound] = [:]

    static func play(_ kind: Kind) {
        let s = AppSettings.shared
        if s.haptics {
            NSHapticFeedbackManager.defaultPerformer.perform(kind == .tap ? .generic : .levelChange, performanceTime: .now)
        }
        guard s.uiSounds else { return }
        let base = Float(s.uiSoundVolume)
        sound(s.uiSoundName, volume: kind == .tap ? base * 0.45 : base)
    }

    static func sound(_ name: String, volume: Float) {
        let snd: NSSound?
        if let c = cache[name] { snd = c } else {
            snd = NSSound(named: NSSound.Name(name))
            cache[name] = snd
        }
        guard let snd else { return }
        snd.stop()
        snd.volume = volume
        snd.play()
    }
}

extension Color {
    init?(hex: String) {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    var hexString: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .white
        return String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }

    /// Mélange avec du noir (fond lisible quelle que soit la couleur).
    func darkened(_ amount: Double) -> Color {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .black
        let k = 1 - amount
        return Color(red: c.redComponent * k, green: c.greenComponent * k, blue: c.blueComponent * k)
    }
}
