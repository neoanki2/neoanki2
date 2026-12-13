import AVFoundation
import AppKit
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiSharedUI
import Observation
import SwiftUI

enum MediaPlaybackPolicy {
    static func shouldAutoplay(
        kind: MediaKind,
        behavior: MediaBehavior,
        reduceMotion: Bool
    ) -> Bool {
        !reduceMotion
            && behavior == .autoplay
            && [.audio, .gif, .video].contains(kind)
    }

    static func shouldLoop(kind: MediaKind, behavior: MediaBehavior) -> Bool {
        behavior == .loop && [.audio, .gif, .video].contains(kind)
    }

    static func gifAnimates(
        behavior: MediaBehavior,
        reduceMotion: Bool,
        playOnTapActive: Bool
    ) -> Bool {
        guard !reduceMotion else { return false }
        switch behavior {
        case .autoplay, .loop:
            return true
        case .playOnTap:
            return playOnTapActive
        case .default:
            return false
        }
    }
}

/// Owns a single mounted media surface. Replacing a card must replace its player too.
@MainActor @Observable final class ReviewMediaPlayer {
    private(set) var player: AVPlayer?
    private var loopObserver: NSObjectProtocol?

    func configure(url: URL, kind: MediaKind, behavior: MediaBehavior, reduceMotion: Bool) {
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

    func replay() { player?.seek(to: .zero); player?.play() }

    func reset() {
        if let loopObserver { NotificationCenter.default.removeObserver(loopObserver) }
        loopObserver = nil
        player?.pause(); player?.replaceCurrentItem(with: nil); player = nil
    }
}

private struct ReviewMediaConfiguration: Equatable {
    let url: URL
    let behavior: MediaBehavior
    let reduceMotion: Bool
}

struct ImageMediaView: View {
    let url: URL
    let kind: MediaKind
    let behavior: MediaBehavior
    let revealMode: RevealMode
    let isAnswerRevealed: Bool
    let altText: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playOnTapActive = false
    @State private var loadedImage: NSImage?
    @State private var imageLoadFailed = false

    var body: some View {
        Group {
            if shouldHide {
                placeholder
            } else if let image = loadedImage {
                if kind == .gif {
                    gifView(image)
                } else {
                    imageView(image)
                }
            } else if imageLoadFailed {
                unavailablePlaceholder
            } else {
                ProgressView()
                    .frame(minHeight: 80)
                    .accessibilityLabel("Loading \(altText ?? "image")")
            }
        }
        .accessibilityLabel(accessibilityDescription)
        .task(id: ImageLoadTaskID(url: url, shouldLoad: !shouldHide)) {
            guard !shouldHide else {
                loadedImage = nil
                imageLoadFailed = false
                return
            }
            loadedImage = nil
            imageLoadFailed = false
            let image = await MediaImageLoader.shared.image(
                for: url,
                kind: kind,
                maxPixelSize: 1_280
            )
            guard !Task.isCancelled else { return }
            loadedImage = image
            imageLoadFailed = image == nil
        }
    }

    private var shouldHide: Bool {
        revealMode == .hiddenUntilAnswer && !isAnswerRevealed
    }

    private var placeholder: some View {
        Text(shouldHide ? "Image hidden until answer" : (altText ?? "Image"))
            .font(DesignSystem.Typography.uiSecondary)
            .foregroundStyle(.secondary)
            .frame(minHeight: 80)
    }

    private var unavailablePlaceholder: some View {
        Label("Image can’t be shown", systemImage: "photo.badge.exclamationmark")
            .font(DesignSystem.Typography.uiSecondary)
            .foregroundStyle(.secondary)
            .frame(minHeight: 80)
    }

    private var accessibilityDescription: String {
        guard isAnswerRevealed || revealMode == .always else {
            return revealMode == .blurred ? "Blurred image" : "Image hidden until answer"
        }
        return altText ?? "Image"
    }

    @ViewBuilder
    private func imageView(_ image: NSImage) -> some View {
        let view = Image(nsImage: image)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: DesignSystem.readingColumnMaxWidth, maxHeight: 320)

        if revealMode == .blurred && !isAnswerRevealed {
            view.blur(radius: 12)
        } else {
            view
        }
    }

    @ViewBuilder
    private func gifView(_ image: NSImage) -> some View {
        let animated = AnimatedGIFView(
            image: image,
            animates: MediaPlaybackPolicy.gifAnimates(
                behavior: behavior,
                reduceMotion: reduceMotion,
                playOnTapActive: playOnTapActive
            )
        )
        .frame(maxWidth: DesignSystem.readingColumnMaxWidth, maxHeight: 320)

        if behavior == .playOnTap {
            Button {
                playOnTapActive.toggle()
            } label: {
                animated
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playOnTapActive ? "Pause animation" : "Play animation")
        } else {
            animated
        }
    }

    private struct ImageLoadTaskID: Equatable {
        let url: URL
        let shouldLoad: Bool
    }
}

private struct AnimatedGIFView: NSViewRepresentable {
    let image: NSImage
    let animates: Bool

    func makeNSView(context: Context) -> NSImageView {
        let imageView = NSImageView()
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.image = image
        imageView.animates = animates
        return imageView
    }

    func updateNSView(_ imageView: NSImageView, context: Context) {
        imageView.image = image
        imageView.animates = animates
    }
}

struct VideoPlayerView: View {
    let url: URL
    let behavior: MediaBehavior
    let altText: String?
    let reduceMotion: Bool
    @State private var playback = ReviewMediaPlayer()

    var body: some View {
        Group {
            if let player = playback.player {
                MacMediaPlayerView(player: player)
                    .frame(maxWidth: DesignSystem.readingColumnMaxWidth, maxHeight: 240)
            } else {
                ProgressView().frame(height: 120)
            }
        }
        .trackingLearningTimePlayback(playback.player)
        .task(id: ReviewMediaConfiguration(url: url, behavior: behavior, reduceMotion: reduceMotion)) {
            playback.configure(url: url, kind: .video, behavior: behavior, reduceMotion: reduceMotion)
        }
        .onDisappear { playback.reset() }
        .accessibilityLabel(altText ?? "Video")
    }
}

struct ResolvedMediaView: View {
    let ref: MediaRef
    let presentation: Presentation
    let isAnswerRevealed: Bool
    let store: MediaStore?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var resolvedURL: URL?
    @State private var resolutionError: String?
    @State private var waitingForFile = false

    var body: some View {
        let decision = SharedStudyContentVisibilityPolicy.decision(
            for: .media(ref),
            revealMode: presentation.reveal,
            isAnswerRevealed: isAnswerRevealed
        )

        Group {
            if decision.rendering == .placeholder {
                ConcealedContentPlaceholder(
                    accessibilityLabel: decision.accessibilityLabel ?? "Media concealed until answer"
                )
            } else if let resolvedURL {
                mediaBody(url: resolvedURL)
            } else if waitingForFile {
                MissingMediaPlaceholder(reference: ref)
            } else if let resolutionError {
                ErrorBanner(message: resolutionError)
            } else {
                ProgressView()
                    .accessibilityLabel("Loading media")
            }
        }
        .task(id: ResolutionTaskID(reference: ref, shouldResolve: decision.shouldResolveMedia)) {
            guard decision.shouldResolveMedia else {
                resolvedURL = nil
                resolutionError = nil
                waitingForFile = false
                return
            }
            resolvedURL = nil
            resolutionError = nil
            waitingForFile = false
            guard let store else { return }
            do {
                let url = try await store.resolveSynchronized(ref) { @MainActor in
                    waitingForFile = true
                }
                try Task.checkCancellation()
                resolutionError = nil
                waitingForFile = false
                resolvedURL = url
            } catch {
                if !Task.isCancelled { resolutionError = UserFacingErrorMessages.message(from: error) }
            }
        }
    }

    @ViewBuilder
    private func mediaBody(url: URL) -> some View {
        switch ref.kind {
        case .audio:
            let description = ReviewMediaAccessibility.description(for: ref, isAnswerRevealed: isAnswerRevealed)
            AudioClipView(url: url, behavior: presentation.media, description: description)
        case .image, .gif:
            ImageMediaView(
                url: url,
                kind: ref.kind,
                behavior: presentation.media,
                revealMode: presentation.reveal,
                isAnswerRevealed: isAnswerRevealed,
                altText: ref.altText
            )
        case .video:
            VideoPlayerView(
                url: url,
                behavior: presentation.media,
                altText: ReviewMediaAccessibility.description(for: ref, isAnswerRevealed: isAnswerRevealed),
                reduceMotion: reduceMotion
            )
        }
    }

    private struct ResolutionTaskID: Equatable {
        let reference: MediaRef
        let shouldResolve: Bool
    }
}
