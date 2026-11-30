import AppKit
import SwiftUI

struct NowPlaying: Equatable {
    enum Source: Equatable {
        case spotify
        case youtube(browser: String)
        /// Toute autre app via « À l'écoute » de macOS (Apple Music, Podcasts, VLC, navigateur…).
        case system(bundleID: String, app: String, video: Bool)
    }

    var source: Source
    /// URI Spotify (spotify:track:…) ou identifiant vidéo YouTube.
    var id: String
    var title: String
    var artist: String
    var artworkURL: URL?
    var isPlaying: Bool
    var duration: Double
    var position: Double
    var fetchedAt: Date

    var isVideo: Bool {
        switch source {
        case .youtube: return true
        case .system(_, _, let video): return video
        case .spotify: return false
        }
    }

    var sourceName: String {
        switch source {
        case .spotify: return L("Spotify")
        case .youtube(let b): return L("YouTube ({0})", b)
        case .system(_, let app, _): return app
        }
    }

    /// Seuls les titres et épisodes Spotify peuvent être ajoutés à la bibliothèque.
    var canBeLiked: Bool {
        source == .spotify && (id.hasPrefix("spotify:track:") || id.hasPrefix("spotify:episode:"))
    }

    func currentPosition(at date: Date) -> Double {
        guard isPlaying else { return position }
        let p = position + date.timeIntervalSince(fetchedAt)
        return duration > 0 ? min(duration, p) : p
    }
}

struct YouTubeTab {
    var info: NowPlaying
    var browser: YouTubeBridge.Browser
    var url: String
    var jsAvailable: Bool
    var isFrontActive: Bool
    var loop: Bool = false
}

extension NSImage {
    /// Couleur vive dominante de la pochette, pour teinter l'égaliseur.
    func vibrantTint() -> Color {
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return .white }
        let w = 16, h = 16
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let raw = ctx.data else { return .white }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = raw.bindMemory(to: UInt8.self, capacity: w * h * 4)

        var best: (score: CGFloat, h: CGFloat, s: CGFloat, b: CGFloat) = (0, 0, 0, 0)
        for i in stride(from: 0, to: w * h * 4, by: 4) {
            let c = NSColor(deviceRed: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255,
                            blue: CGFloat(px[i + 2]) / 255, alpha: 1)
            var hh: CGFloat = 0, ss: CGFloat = 0, bb: CGFloat = 0, aa: CGFloat = 0
            c.getHue(&hh, saturation: &ss, brightness: &bb, alpha: &aa)
            let score = bb > 0.22 ? ss * (0.35 + bb) : 0
            if score > best.score { best = (score, hh, ss, bb) }
        }
        if best.score < 0.14 { return Color(white: 0.92) }
        return Color(hue: Double(best.h), saturation: Double(min(0.85, max(best.s, 0.45))),
                     brightness: Double(max(best.b, 0.88)))
    }
}
