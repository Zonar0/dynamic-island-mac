import AVFoundation
import SwiftUI

/// Pochette animée Spotify (Canvas) : courte vidéo en boucle, sans son.
struct CanvasVideoView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> CanvasPlayerView { CanvasPlayerView() }
    func updateNSView(_ view: CanvasPlayerView, context: Context) { view.play(url) }
    static func dismantleNSView(_ view: CanvasPlayerView, coordinator: ()) { view.stop() }
}

final class CanvasPlayerView: NSView {
    private let playerLayer = AVPlayerLayer()
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var current: URL?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    func play(_ url: URL) {
        guard url != current else { return }
        current = url
        let item = AVPlayerItem(url: url)
        let p = AVQueuePlayer()
        p.isMuted = true
        p.preventsDisplaySleepDuringVideoPlayback = false
        looper = AVPlayerLooper(player: p, templateItem: item)
        player = p
        playerLayer.player = p
        p.play()
    }

    func stop() {
        player?.pause()
        looper = nil
        player = nil
        playerLayer.player = nil
        current = nil
    }
}
