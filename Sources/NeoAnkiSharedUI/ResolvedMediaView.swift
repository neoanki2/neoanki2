import AVFoundation
import AVKit
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiPlatformViews
import Observation
import SwiftUI

/// When study media plays, loops, or animates. Reduce Motion always wins.
public enum MediaPlaybackPolicy {
    public static func shouldAutoplay(kind: MediaKind, behavior: MediaBehavior, reduceMotion: Bool) -> Bool {
        !reduceMotion && behavior == .autoplay && [.audio, .gif, .video].contains(kind)
    }

    public static func shouldLoop(kind: MediaKind, behavior: MediaBehavior) -> Bool {
        behavior == .loop && [.audio, .gif, .video].contains(kind)
    }

    public static func gifAnimates(behavior: MediaBehavior, reduceMotion: Bool, playOnTapActive: Bool) -> Bool {
        guard !reduceMotion else { return false }
        switch behavior {
        case .autoplay, .loop: return true
        case .playOnTap: return playOnTapActive
        case .default: return false
        }
    }
}

/// Size limits for media inside cards and lessons. A Mac window keeps media in
/// the reading column; a phone lets media use the full column width.
public enum SharedMediaMetrics {
    #if os(macOS)
    public static let imageMaxWidth: CGFloat = SharedDesignSystem.readingColumnMax
    public static let imageMaxHeight: CGFloat = 320
    public static let videoHeight: CGFloat = 240
    #else
    public static let imageMaxWidth: CGFloat = .infinity
    public static let imageMaxHeight: CGFloat = 420
    public static let videoHeight: CGFloat = 220
    #endif
    /// Thumbnails are decoded no larger than this many pixels on their long edge.
    public static let decodedPixelSize = 1_280
}

/// Owns a single mounted media surface. Replacing a card must replace its player too.
@MainActor @Observable public final class ReviewMediaPlayer {
    public private(set) var player: AVPlayer?
    private var loopObserver: NSObjectProtocol?

    public init() {}

    public func configure(url: URL, kind: MediaKind, behavior: MediaBehavior, reduceMotion: Bool) {
        reset()
        let next = AVPlayer(url: url)
        if MediaPlaybackPolicy.shouldLoop(kind: kind, behavior: behavior) {
            loopObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: next.currentItem, queue: .main
            ) { _ in next.seek(to: .zero); next.play() }
        }
        player = next
        if MediaPlaybackPolicy.shouldAutoplay(kind: kind, behavior: behavior, reduceMotion: reduceMotion) { next.play() }
    }

    public func replay() { player?.seek(to: .zero); player?.play() }

    public func reset() {
        if let loopObserver { NotificationCenter.default.removeObserver(loopObserver) }
        loopObserver = nil
        player?.pause(); player?.replaceCurrentItem(with: nil); player = nil
    }
}

/// Shown where content stays hidden until the answer is revealed.
public struct ConcealedContentPlaceholder: View {
    let accessibilityLabel: String

    public init(accessibilityLabel: String) {
        self.accessibilityLabel = accessibilityLabel
    }

    public var body: some View {
        Label(accessibilityLabel, systemImage: "eye.slash")
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
    }
}

/// Resolves a media reference, waiting for a synced file when needed, and
/// shows it with the template's media behavior. Concealment is decided by the
/// caller through `SharedStudyContentVisibilityPolicy`.
public struct ResolvedMediaView: View {
    let reference: MediaRef
    let behavior: MediaBehavior
    let isAnswerRevealed: Bool
    let store: MediaStore?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var resolvedURL: URL?
    @State private var failure: String?
    @State private var waitingForFile = false

    public init(reference: MediaRef, behavior: MediaBehavior = .default, isAnswerRevealed: Bool = true,
                store: MediaStore?) {
        self.reference = reference
        self.behavior = behavior
        self.isAnswerRevealed = isAnswerRevealed
        self.store = store
    }

    private var description: String {
        ReviewMediaAccessibility.description(for: reference, isAnswerRevealed: isAnswerRevealed)
    }

    public var body: some View {
        Group {
            if let resolvedURL {
                mediaBody(url: resolvedURL)
            } else if waitingForFile {
                MissingMediaPlaceholder(reference: reference)
            } else if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().accessibilityLabel("Loading media")
            }
        }
        .task(id: reference) { await resolve() }
    }

    private func resolve() async {
        resolvedURL = nil
        failure = nil
        waitingForFile = false
        guard let store else {
            failure = "\(reference.kind.displayName) unavailable"
            return
        }
        do {
            let url = try await store.resolveSynchronized(reference) { @MainActor in
                if !Task.isCancelled { waitingForFile = true }
            }
            try Task.checkCancellation()
            waitingForFile = false
            resolvedURL = url
        } catch {
            if !Task.isCancelled { failure = UserFacingErrorMessages.message(from: error) }
        }
    }

    @ViewBuilder
    private func mediaBody(url: URL) -> some View {
        switch reference.kind {
        case .audio:
            AudioClipView(url: url, behavior: behavior, description: description)
        case .image, .gif:
            ImageMediaView(url: url, kind: reference.kind, behavior: behavior, description: description)
        case .video:
            VideoMediaView(url: url, behavior: behavior, description: description, reduceMotion: reduceMotion)
        }
    }
}

public extension MediaKind {
    /// The kind's name for messages such as "Image unavailable".
    var displayName: String {
        switch self {
        case .audio: "Audio"
        case .image: "Image"
        case .gif: "GIF"
        case .video: "Video"
        }
    }
}

struct ImageMediaView: View {
    let url: URL
    let kind: MediaKind
    let behavior: MediaBehavior
    let description: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playOnTapActive = false
    @State private var loadedImage: PlatformImage?
    @State private var imageLoadFailed = false

    var body: some View {
        Group {
            if let image = loadedImage {
                if kind == .gif {
                    gifView(image)
                } else {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: SharedMediaMetrics.imageMaxWidth, maxHeight: SharedMediaMetrics.imageMaxHeight)
                }
            } else if imageLoadFailed {
                Label("Image can’t be shown", systemImage: "photo.badge.exclamationmark")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 80)
            } else {
                ProgressView()
                    .frame(minHeight: 80)
                    .accessibilityLabel("Loading \(description)")
            }
        }
        .accessibilityLabel(description)
        .task(id: url) {
            loadedImage = nil
            imageLoadFailed = false
            let image = await MediaImageLoader.shared.image(
                for: url, kind: kind, maxPixelSize: SharedMediaMetrics.decodedPixelSize
            )
            guard !Task.isCancelled else { return }
            loadedImage = image
            imageLoadFailed = image == nil
        }
    }

    @ViewBuilder
    private func gifView(_ image: PlatformImage) -> some View {
        let animated = AnimatedPlatformImageView(
            image: image,
            animates: MediaPlaybackPolicy.gifAnimates(
                behavior: behavior, reduceMotion: reduceMotion, playOnTapActive: playOnTapActive
            )
        )
        .frame(maxWidth: SharedMediaMetrics.imageMaxWidth, maxHeight: SharedMediaMetrics.imageMaxHeight)

        if behavior == .playOnTap {
            Button { playOnTapActive.toggle() } label: { animated }
                .buttonStyle(.plain)
                .accessibilityLabel(playOnTapActive ? "Pause animation" : "Play animation")
        } else {
            animated
        }
    }
}

struct VideoMediaView: View {
    let url: URL
    let behavior: MediaBehavior
    let description: String
    let reduceMotion: Bool
    @State private var playback = ReviewMediaPlayer()

    private struct Configuration: Equatable {
        let url: URL
        let behavior: MediaBehavior
        let reduceMotion: Bool
    }

    var body: some View {
        Group {
            if let player = playback.player {
                PlatformVideoSurface(player: player)
                    .frame(maxWidth: SharedMediaMetrics.imageMaxWidth, minHeight: SharedMediaMetrics.videoHeight,
                           maxHeight: SharedMediaMetrics.videoHeight)
            } else {
                ProgressView().frame(height: SharedMediaMetrics.videoHeight / 2)
            }
        }
        .trackingLearningTimePlayback(playback.player)
        .task(id: Configuration(url: url, behavior: behavior, reduceMotion: reduceMotion)) {
            playback.configure(url: url, kind: .video, behavior: behavior, reduceMotion: reduceMotion)
        }
        .onDisappear { playback.reset() }
        .accessibilityLabel(description)
    }
}
