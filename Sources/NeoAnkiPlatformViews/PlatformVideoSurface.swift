import AVFoundation
import AVKit
import SwiftUI

/// The native playback surface for a player.
public struct PlatformVideoSurface: View {
    let player: AVPlayer

    public init(player: AVPlayer) { self.player = player }

    public var body: some View {
        #if os(macOS)
        AppKitPlayerView(player: player)
        #else
        VideoPlayer(player: player)
        #endif
    }
}

#if os(macOS)
/// Use the AppKit playback surface directly. The macOS SwiftUI VideoPlayer
/// bridge can abort when it tries to resolve AVPlayerView's class metadata.
struct AppKitPlayerView: NSViewRepresentable {
    let player: AVPlayer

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
#endif
