import AVKit
import SwiftUI

/// Use the AppKit playback surface directly. The macOS SwiftUI VideoPlayer
/// bridge can abort when it tries to resolve AVPlayerView's class metadata.
struct MacMediaPlayerView: NSViewRepresentable {
    let player: AVPlayer

    init(player: AVPlayer) {
        self.player = player
    }

    func makeNSView(context: Context) -> AVPlayerView { makePlayerView() }

    func makePlayerView() -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player = nil
    }
}
