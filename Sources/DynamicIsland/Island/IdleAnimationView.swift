import AppKit
import SwiftUI

/// Petite animation quand rien n'est en cours (Core Animation : l'app ne se réveille pas à chaque image).
struct IdleAnimationView: View {
    let style: IdleAnimation
    let height: CGFloat
    let color: Color

    var body: some View {
        switch style {
        case .none:
            EmptyView()
        case .clock:
            TimelineView(.everyMinute) { ctx in
                Text(ctx.date, format: .dateTime.hour().minute())
                    .font(.system(size: max(10, height * 0.42), weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
            }
        case .breathing, .wave:
            IdleLayer(style: style, color: NSColor(color))
                .frame(width: style == .wave ? height * 1.6 : height * 2.2, height: height * 0.5)
        }
    }
}

private struct IdleLayer: NSViewRepresentable {
    let style: IdleAnimation
    let color: NSColor
    func makeNSView(context: Context) -> IdleLayerView { IdleLayerView() }
    func updateNSView(_ v: IdleLayerView, context: Context) { v.configure(style: style, color: color) }
}

final class IdleLayerView: NSView {
    private var style: IdleAnimation?
    private var color: NSColor = .white
    private var built: CGSize = .zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(style: IdleAnimation, color: NSColor) {
        guard style != self.style || color != self.color else { return }
        self.style = style
        self.color = color
        rebuild()
    }

    override func layout() {
        super.layout()
        if bounds.size != built { rebuild() }
    }

    private func rebuild() {
        guard let root = layer, bounds.width > 0 else { return }
        built = bounds.size
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        switch style {
        case .breathing:
            // Lueur douce qui « respire ».
            let g = CAGradientLayer()
            g.frame = bounds.insetBy(dx: 0, dy: bounds.height * 0.3)
            g.cornerRadius = g.frame.height / 2
            g.startPoint = CGPoint(x: 0, y: 0.5); g.endPoint = CGPoint(x: 1, y: 0.5)
            g.colors = [color.withAlphaComponent(0).cgColor, color.cgColor, color.withAlphaComponent(0).cgColor]
            root.addSublayer(g)
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 0.15; a.toValue = 0.85
            a.duration = 2.4; a.autoreverses = true; a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            g.add(a, forKey: "breathe")
            let sc = CABasicAnimation(keyPath: "transform.scale.x")
            sc.fromValue = 0.7; sc.toValue = 1
            sc.duration = 2.4; sc.autoreverses = true; sc.repeatCount = .infinity
            sc.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            g.add(sc, forKey: "stretch")
        case .wave:
            // Points qui ondulent.
            let n = 5
            let d = min(bounds.height * 0.45, bounds.width / CGFloat(n * 2))
            let gap = (bounds.width - CGFloat(n) * d) / CGFloat(n - 1)
            for i in 0..<n {
                let dot = CALayer()
                dot.backgroundColor = color.cgColor
                dot.frame = CGRect(x: CGFloat(i) * (d + gap), y: (bounds.height - d) / 2, width: d, height: d)
                dot.cornerRadius = d / 2
                root.addSublayer(dot)
                let a = CABasicAnimation(keyPath: "transform.translation.y")
                a.fromValue = -bounds.height * 0.22; a.toValue = bounds.height * 0.22
                a.duration = 0.9; a.autoreverses = true; a.repeatCount = .infinity
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                a.beginTime = CACurrentMediaTime() + Double(i) * 0.14
                dot.add(a, forKey: "wave")
                let o = CABasicAnimation(keyPath: "opacity")
                o.fromValue = 0.35; o.toValue = 1
                o.duration = 0.9; o.autoreverses = true; o.repeatCount = .infinity
                o.beginTime = a.beginTime
                dot.add(o, forKey: "fade")
            }
        default:
            break
        }
    }
}
