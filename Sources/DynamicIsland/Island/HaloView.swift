import AppKit
import SwiftUI

/// Halo lumineux autour de l'île, aux couleurs de la pochette : il pulse au rythme du son réel
/// (niveaux de l'égaliseur) ou « respire » doucement. Entièrement en Core Animation : l'interface
/// SwiftUI n'est pas recalculée à chaque battement.
struct HaloView: NSViewRepresentable {
    var color: Color
    var cornerRadius: CGFloat
    var intensity: Double
    var active: Bool

    func makeNSView(context: Context) -> HaloLayerView { HaloLayerView() }

    func updateNSView(_ v: HaloLayerView, context: Context) {
        v.configure(color: NSColor(color), corner: cornerRadius, intensity: intensity, active: active)
    }
}

final class HaloLayerView: NSView {
    private let glow = CALayer()
    private var color: NSColor = .white
    private var corner: CGFloat = 12
    private var intensity: Double = 0.7
    private var active = false
    private var live = false
    private var observer: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        glow.shadowOffset = .zero
        glow.shadowOpacity = 0
        glow.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(glow)
        observer = NotificationCenter.default.addObserver(forName: .audioLevels, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.pulse(note.object as? [Float]) }
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(color: NSColor, corner: CGFloat, intensity: Double, active: Bool) {
        let changed = active != self.active
        self.color = color; self.corner = corner; self.intensity = intensity; self.active = active
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.6)
        glow.shadowColor = color.cgColor
        CATransaction.commit()
        layoutGlow()
        if changed || glow.animation(forKey: "breathe") == nil { updateAnimation() }
    }

    override func layout() {
        super.layout()
        layoutGlow()
    }

    private func layoutGlow() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        glow.frame = bounds
        glow.shadowPath = CGPath(roundedRect: bounds, cornerWidth: min(corner, bounds.height / 2), cornerHeight: min(corner, bounds.height / 2), transform: nil)
        glow.shadowRadius = 10 + 10 * intensity
        CATransaction.commit()
    }

    private func updateAnimation() {
        glow.removeAnimation(forKey: "breathe")
        guard active else {
            CATransaction.begin(); CATransaction.setAnimationDuration(0.6)
            glow.shadowOpacity = 0
            CATransaction.commit()
            return
        }
        guard !live else { return }
        // Respiration douce (pas de niveaux audio disponibles).
        let a = CABasicAnimation(keyPath: "shadowOpacity")
        a.fromValue = Float(0.25 * intensity); a.toValue = Float(0.75 * intensity)
        a.duration = 2.2; a.autoreverses = true; a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        glow.add(a, forKey: "breathe")
        glow.shadowOpacity = Float(0.5 * intensity)
    }

    /// Battement au rythme du son (graves surtout).
    private func pulse(_ levels: [Float]?) {
        guard active, window != nil else { return }
        guard let levels, !levels.isEmpty else {
            if live { live = false; updateAnimation() }
            return
        }
        if !live { live = true; glow.removeAnimation(forKey: "breathe") }
        let bass = levels.prefix(2).reduce(0, +) / 2
        let energy = Double(max(bass, (levels.reduce(0, +) / Float(levels.count))))
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        glow.shadowOpacity = Float(min(1, (0.2 + 0.8 * energy) * intensity))
        glow.shadowRadius = CGFloat(8 + 16 * energy * intensity)
        CATransaction.commit()
    }
}
