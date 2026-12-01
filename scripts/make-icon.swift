// Dessine l'icône de l'app (« Minuit » : l'île noire et son halo) et produit Resources/AppIcon.icns.
//   swiftc -O -o /tmp/make-icon scripts/make-icon.swift && /tmp/make-icon Resources
//   cd Resources/AppIcon.iconset && for s in 16 32 128 256 512; do sips -z $s $s icon_512x512@2x.png --out icon_${s}x${s}.png; \
//     [ $s != 512 ] && sips -z $((s*2)) $((s*2)) icon_512x512@2x.png --out icon_${s}x${s}@2x.png; done; \
//     cd .. && iconutil -c icns AppIcon.iconset && rm -r AppIcon.iconset
import SwiftUI
import AppKit

// Grille d'icône macOS : toile 1024, corps 824 (marge 100), rayon ~185 continu.
let canvas: CGFloat = 1024
let bodySize: CGFloat = 824
let radius: CGFloat = 185

func hex(_ h: UInt32, _ a: Double = 1) -> Color {
    Color(red: Double((h >> 16) & 0xFF) / 255, green: Double((h >> 8) & 0xFF) / 255, blue: Double(h & 0xFF) / 255, opacity: a)
}

/// Squircle + ombre + liseré « verre ».
struct IconShell<Content: View>: View {
    let background: AnyView
    @ViewBuilder let content: () -> Content
    var rimTop: Double = 0.55
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            background
            content()
            // Reflet doux en haut (verre)
            LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0)], startPoint: .top, endPoint: .center)
                .blendMode(.plusLighter)
        }
        .frame(width: body_, height: body_)
        .clipShape(shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(rimTop), .white.opacity(0.08), .white.opacity(0.18)],
                                                   startPoint: .top, endPoint: .bottom), lineWidth: 3))
        .shadow(color: .black.opacity(0.28), radius: 18, y: 12)
        .frame(width: canvas, height: canvas)
    }
    private var body_: CGFloat { 824 }
}

struct Bars: View {
    var heights: [CGFloat]
    var width: CGFloat
    var spacing: CGFloat
    var fill: AnyShapeStyle
    var body: some View {
        HStack(alignment: .center, spacing: spacing) {
            ForEach(Array(heights.enumerated()), id: \.offset) { _, h in
                Capsule().fill(fill).frame(width: width, height: h)
            }
        }
    }
}

// MARK: A — Minuit : l'île noire qui rayonne (halo)

struct IconA: View {
    var body: some View {
        IconShell(background: AnyView(
            ZStack {
                LinearGradient(colors: [hex(0x232845), hex(0x0B0C16)], startPoint: .top, endPoint: .bottom)
                // Halo coloré autour de l'île
                Ellipse()
                    .fill(AngularGradient(colors: [hex(0xFF5E8A), hex(0xFF9F43), hex(0xFFD452), hex(0x5AC8FA), hex(0x8E5CFF), hex(0xFF5E8A)],
                                          center: .center))
                    .frame(width: 660, height: 300)
                    .blur(radius: 80)
                    .offset(y: 6)
                Ellipse()
                    .fill(AngularGradient(colors: [hex(0xFF5E8A), hex(0xFF9F43), hex(0xFFD452), hex(0x5AC8FA), hex(0x8E5CFF), hex(0xFF5E8A)],
                                          center: .center))
                    .frame(width: 620, height: 220)
                    .blur(radius: 34)
                    .opacity(0.85)
                    .offset(y: 6)
            }
        )) {
            ZStack {
                Capsule().fill(Color.black).frame(width: 600, height: 190)
                    .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.02)], startPoint: .top, endPoint: .bottom), lineWidth: 3))
                    .shadow(color: .black.opacity(0.6), radius: 20, y: 10)
                HStack(spacing: 0) {
                    // Pochette
                    RoundedRectangle(cornerRadius: 34, style: .continuous)
                        .fill(LinearGradient(colors: [hex(0xFFB347), hex(0xFF4F7B), hex(0x9B4DFF)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 118, height: 118)
                    Spacer()
                    Bars(heights: [44, 92, 64, 118, 76], width: 20, spacing: 15,
                         fill: AnyShapeStyle(LinearGradient(colors: [hex(0xFF9F43), hex(0xFF5E8A)], startPoint: .top, endPoint: .bottom)))
                }
                .frame(width: 600 - 72)
            }
        }
    }
}

// MARK: Rendu

@MainActor
func save<V: View>(_ view: V, size: CGSize, to path: String) {
    let r = ImageRenderer(content: view.frame(width: size.width, height: size.height))
    r.scale = 1
    guard let cg = r.cgImage else { print("échec \(path)"); return }
    let rep = NSBitmapImageRep(cgImage: cg)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    print("✓ \(path)")
}

let dir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources"
let set = "\(dir)/AppIcon.iconset"
MainActor.assumeIsolated {
    try? FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true)
    save(IconA(), size: CGSize(width: canvas, height: canvas), to: "\(set)/icon_512x512@2x.png")
}
