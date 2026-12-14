import AVFoundation
import Combine
import NeoAnkiApplication
import NeoAnkiCore
import Observation
import SwiftUI

package enum CardAudioSession {
    package static func preparePlayback() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        // The study recorder already configures a playback-capable route.
        if session.category != .playAndRecord && session.category != .playback {
            try session.setCategory(.playback, mode: .default, options: .mixWithOthers)
        }
        try session.setActive(true)
        #endif
    }
}

/// The first small local clip can use a buffered player. Keep one prepared
/// player for the session and leave the streaming path available for any file
/// the buffered player cannot handle.
@MainActor package final class StudyAudioPreparation {
    private var prepared: (url: URL, player: AVAudioPlayer)?
    private var started = false

    package init() {}

    package static func makePlayer(for url: URL) throws -> AVAudioPlayer? {
        guard url.isFileURL,
              let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= 2 * 1024 * 1024 else { return nil }
        return try AVAudioPlayer(contentsOf: url)
    }

    package func prepare(_ reference: MediaRef, from store: MediaStore) async {
        guard !started, let url = try? await store.resolve(reference),
              !Task.isCancelled, !started, prepared?.url != url,
              let player = try? Self.makePlayer(for: url) else { return }
        guard player.prepareToPlay() else { return }
        prepared = (url, player)
    }

    func takeFirstPlayer(for url: URL) -> AVAudioPlayer? {
        guard !started else { return nil }
        started = true
        defer { prepared = nil }
        if let prepared, prepared.url == url { return prepared.player }
        return try? Self.makePlayer(for: url)
    }

    func discardPreparedPlayer() { prepared = nil }

    package static func promptClip(for card: DueCard, sequential: Bool = false) -> MediaRef? {
        if sequential, let sequentialClip = SequentialRevealAudio.clips(for: card, answerRevealed: false).first {
            return sequentialClip
        }
        let descriptor = CardWireframeDescriptor.descriptor(for: card.template.layout)
        return descriptor.renderedComponents(from: card.studyComponents, answerRevealed: false)
            .lazy.compactMap { rendered -> MediaRef? in
                let component = rendered.component
                guard case let .media(ref) = component.value, ref.kind == .audio,
                      component.presentation.media == .autoplay,
                      ContentVisibilityPolicy.decision(
                        for: component.value, revealMode: component.presentation.reveal,
                        isAnswerRevealed: false
                      ).shouldResolveMedia else { return nil }
                return ref
            }.first
    }
}

private struct StudyAudioPreparationKey: EnvironmentKey {
    static let defaultValue: StudyAudioPreparation? = nil
}

private extension EnvironmentValues {
    var studyAudioPreparation: StudyAudioPreparation? {
        get { self[StudyAudioPreparationKey.self] }
        set { self[StudyAudioPreparationKey.self] = newValue }
    }
}

private struct StudyAudioPreparationModifier: ViewModifier {
    let current: DueCard?
    let next: DueCard?
    let store: MediaStore?
    let enabled: Bool
    let playsSequentially: @MainActor (DueCard) -> Bool
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.neoAnkiAccessibilityReduceMotionOverride) private var reduceMotionOverride
    @State private var preparation = StudyAudioPreparation()

    func body(content: Content) -> some View {
        let allowsAutoplay = enabled && !(reduceMotionOverride ?? systemReduceMotion)
        let clip = { (card: DueCard) in
            StudyAudioPreparation.promptClip(for: card, sequential: playsSequentially(card))
        }
        let reference = allowsAutoplay ? current.flatMap(clip) ?? next.flatMap(clip) : nil
        content
            .environment(\.studyAudioPreparation, allowsAutoplay ? preparation : nil)
            .task(id: reference) {
                if let reference, let store {
                    await preparation.prepare(reference, from: store)
                } else {
                    preparation.discardPreparedPlayer()
                }
            }
            .onDisappear { preparation.discardPreparedPlayer() }
    }
}

package extension View {
    /// `playsSequentially` names the cards whose course plays every clip in
    /// order, so their first clip is the one prepared.
    func preparingStudyAudio(current: DueCard?, next: DueCard?, store: MediaStore?, enabled: Bool,
                             playsSequentially: @escaping @MainActor (DueCard) -> Bool = { _ in false }) -> some View {
        modifier(StudyAudioPreparationModifier(current: current, next: next, store: store, enabled: enabled,
                                               playsSequentially: playsSequentially))
    }
}

package struct AudioPlaybackLabel: View {
    package enum ActiveAction {
        case pause, stop
    }

    let isPlaying: Bool
    let activeAction: ActiveAction
    let playTitle: String
    let activeTitle: String

    package init(isPlaying: Bool, activeAction: ActiveAction, playTitle: String = "Play Audio",
                 activeTitle: String? = nil) {
        self.isPlaying = isPlaying
        self.activeAction = activeAction
        self.playTitle = playTitle
        self.activeTitle = activeTitle ?? (activeAction == .pause ? "Pause Audio" : "Stop Playback")
    }

    package var body: some View {
        Label(isPlaying ? activeTitle : playTitle,
              systemImage: isPlaying ? (activeAction == .pause ? "pause.fill" : "stop.fill") : "play.fill")
    }
}

package struct CardAudioButton: View {
    private let description: String
    private let pause: (() -> Void)?
    private let play: () throws -> Void
    @State private var playbackFailed = false

    package init(description: String, pause: (() -> Void)? = nil, play: @escaping () throws -> Void) {
        self.description = description
        self.pause = pause
        self.play = play
    }

    package var body: some View {
        let action = pause == nil ? "Play audio" : "Pause audio"
        VStack(spacing: 4) {
            Button {
                do {
                    if let pause {
                        pause()
                    } else {
                        try play()
                    }
                    playbackFailed = false
                } catch {
                    playbackFailed = true
                }
            } label: {
                AudioPlaybackLabel(isPlaying: pause != nil, activeAction: .pause)
                    #if os(iOS)
                    .neoAnkiTouchTarget()
                    #endif
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(description == "Audio" ? action : "\(action), \(description)")
            if playbackFailed {
                Text("Couldn't play audio. Try again.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Shared audio surface for card media, previews, and lesson attachments.
package struct AudioClipView: View {
    let url: URL
    let behavior: MediaBehavior
    let description: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sequentialRevealAudioReplay) private var sequentialReplay

    package init(url: URL, behavior: MediaBehavior, description: String) {
        self.url = url
        self.behavior = behavior
        self.description = description
    }

    package var body: some View {
        if let sequentialReplay, behavior != .loop {
            CardAudioButton(description: description) { try sequentialReplay(url) }
        } else {
            StandaloneAudioClipView(url: url, behavior: behavior, description: description, reduceMotion: reduceMotion)
        }
    }
}

private struct StandaloneAudioClipView: View {
    let url: URL
    let behavior: MediaBehavior
    let description: String
    let reduceMotion: Bool
    @Environment(\.studyAudioPreparation) private var preparation
    @Environment(\.learningTimeActivity) private var learningTime
    @State private var directPlayer: AVAudioPlayer?
    @State private var directActivityID = UUID()
    @State private var player: AVPlayer?
    @State private var timeObserver: Any?
    @State private var isPlaying = false
    @State private var reachedEnd = false
    @State private var position = 0.0
    @State private var duration = 0.0
    @State private var isScrubbing = false

    private struct Configuration: Equatable {
        let url: URL
        let behavior: MediaBehavior
        let reduceMotion: Bool
    }

    var body: some View {
        Group {
            if let directPlayer {
                HStack(spacing: 12) {
                    CardAudioButton(description: description, pause: isPlaying ? {
                        directPlayer.pause()
                        isPlaying = false
                    } : nil) {
                        try CardAudioSession.preparePlayback()
                        if reachedEnd { directPlayer.currentTime = 0 }
                        reachedEnd = false
                        isPlaying = directPlayer.play()
                    }
                    Slider(value: $position, in: 0...max(1, duration), onEditingChanged: { editing in
                        isScrubbing = editing
                        if !editing {
                            reachedEnd = false
                            directPlayer.currentTime = min(position, duration)
                        }
                    })
                    .disabled(duration <= 0)
                    .accessibilityLabel("Playback position")
                }
                .task(id: isPlaying) {
                    guard isPlaying else { return }
                    while !Task.isCancelled, directPlayer.isPlaying {
                        if !isScrubbing { position = directPlayer.currentTime }
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    if !Task.isCancelled, directPlayer === self.directPlayer {
                        reachedEnd = true
                        position = duration
                        isPlaying = false
                    }
                }
                .onChange(of: isPlaying, initial: true) { _, value in
                    learningTime.changed(directActivityID, value)
                }
                .onDisappear { learningTime.changed(directActivityID, false) }
            } else if let player, let item = player.currentItem {
                HStack(spacing: 12) {
                    CardAudioButton(description: description, pause: isPlaying ? { player.pause() } : nil) {
                        try CardAudioSession.preparePlayback()
                        if reachedEnd {
                            player.seek(to: .zero)
                            reachedEnd = false
                        }
                        player.play()
                    }
                    if behavior != .playOnTap {
                        Slider(value: $position, in: 0...max(1, duration), onEditingChanged: { editing in
                            isScrubbing = editing
                            if !editing {
                                reachedEnd = false
                                player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
                            }
                        })
                        .disabled(duration <= 0)
                        .accessibilityLabel("Playback position")
                    }
                }
                .onReceive(player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main)) { status in
                    isPlaying = status != .paused
                }
                .onReceive(item.publisher(for: \.status).receive(on: RunLoop.main)) { _ in
                    let length = item.duration.seconds
                    if length.isFinite, length > 0 { duration = length }
                }
                .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
                    .receive(on: RunLoop.main)) { _ in
                    if behavior == .loop {
                        player.seek(to: .zero)
                        player.play()
                    } else {
                        reachedEnd = true
                    }
                }
            } else {
                ProgressView().accessibilityLabel("Loading audio")
            }
        }
        .trackingLearningTimePlayback(player)
        .task(id: Configuration(url: url, behavior: behavior, reduceMotion: reduceMotion)) {
            reset()
            if !reduceMotion, behavior == .autoplay, let buffered = preparation?.takeFirstPlayer(for: url),
               (try? CardAudioSession.preparePlayback()) != nil, buffered.play() {
                directPlayer = buffered
                duration = buffered.duration
                isPlaying = true
                return
            }
            let next = AVPlayer(url: url)
            player = next
            timeObserver = next.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
            ) { time in
                MainActor.assumeIsolated {
                    guard player === next, !isScrubbing, time.seconds.isFinite else { return }
                    position = min(time.seconds, duration)
                }
            }
            if !reduceMotion, behavior == .autoplay || behavior == .loop {
                if (try? CardAudioSession.preparePlayback()) != nil { next.play() }
            }
        }
        .onDisappear { reset() }
    }

    private func reset() {
        directPlayer?.stop()
        directPlayer = nil
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isPlaying = false
        reachedEnd = false
        isScrubbing = false
        position = 0
        duration = 0
    }
}

/// Practice cards of a course with `practiceAudio: .sequential` play every
/// distinct visible clip in order: prompt clips when the card appears, answer
/// clips after reveal. The study session decides which cards qualify.
package enum SequentialRevealAudio {
    package static func clips(for card: DueCard, answerRevealed: Bool) -> [MediaRef] {
        let components = card.studyComponents
        let descriptor = CardWireframeDescriptor.descriptor(for: card.template.layout)
        let visible = descriptor.renderedComponents(from: components, answerRevealed: answerRevealed)
        var hashes: Set<String> = []
        return visible.compactMap { rendered in
            let component = rendered.component
            guard case let .media(ref) = component.value, ref.kind == .audio,
                  component.presentation.media == .default || component.presentation.media == .autoplay,
                  ContentVisibilityPolicy.decision(
                      for: component.value,
                      revealMode: component.presentation.reveal,
                      isAnswerRevealed: answerRevealed
                  ).shouldResolveMedia,
                  hashes.insert(ref.assetHash).inserted
            else { return nil }
            return ref
        }
    }
}

private struct SequentialRevealAudioReplayKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (URL) throws -> Void)? = nil
}

package extension EnvironmentValues {
    var sequentialRevealAudioReplay: (@MainActor @Sendable (URL) throws -> Void)? {
        get { self[SequentialRevealAudioReplayKey.self] }
        set { self[SequentialRevealAudioReplayKey.self] = newValue }
    }
}

package extension View {
    /// Plays every visible clip of `card` in order when `enabled`, which the
    /// study session sets for practice cards of a sequential-audio course;
    /// other cards are unchanged.
    @ViewBuilder
    func playingSequentialRevealAudio(
        _ card: DueCard,
        enabled: Bool,
        answerRevealed: Bool,
        store: MediaStore?,
        allowsAutoplay: Bool
    ) -> some View {
        if enabled {
            modifier(SequentialRevealAudioModifier(
                clips: SequentialRevealAudio.clips(for: card, answerRevealed: answerRevealed),
                store: store,
                answerRevealed: answerRevealed,
                allowsAutoplay: allowsAutoplay
            ))
        } else {
            self
        }
    }
}

private struct SequentialRevealAudioModifier: ViewModifier {
    let clips: [MediaRef]
    let store: MediaStore?
    let answerRevealed: Bool
    let allowsAutoplay: Bool
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.neoAnkiAccessibilityReduceMotionOverride) private var reduceMotionOverride
    @Environment(\.studyAudioPreparation) private var preparation
    @Environment(\.learningTimeActivity) private var learningTime
    @State private var directActivityID = UUID()
    @State private var playback = SequentialRevealAudioQueue()

    func body(content: Content) -> some View {
        let autoplay = allowsAutoplay && !(reduceMotionOverride ?? systemReduceMotion)
        content
            .environment(\.sequentialRevealAudioReplay) { url in
                try playback.replay(url, replacing: clips)
            }
            .trackingLearningTimePlayback(playback.player)
            .onChange(of: playback.isPlayingDirectly, initial: true) { _, value in
                learningTime.changed(directActivityID, value)
            }
            .task(id: PlaybackRequest(clips: autoplay ? clips : nil, answerRevealed: answerRevealed)) {
                guard !Task.isCancelled else { return }
                playback.updateReveal(answerRevealed)
                if autoplay, let store {
                    await playback.enqueue(clips, from: store, preparation: preparation)
                } else {
                    playback.stop()
                }
            }
            .onDisappear {
                learningTime.changed(directActivityID, false)
                playback.reset()
            }
    }

    private struct PlaybackRequest: Equatable {
        let clips: [MediaRef]?
        let answerRevealed: Bool
    }
}

/// One queue per study card keeps clips in order and survives card layout changes.
@MainActor @Observable final class SequentialRevealAudioQueue: NSObject, AVAudioPlayerDelegate {
    let player = AVQueuePlayer()
    private let autoplay: Bool
    private var alreadyQueued: Set<String> = []
    private var answerWasRevealed = false
    private var directPlayer: AVAudioPlayer?
    var isPlayingDirectly: Bool { directPlayer != nil }

    init(autoplay: Bool = true) {
        self.autoplay = autoplay
    }

    func updateReveal(_ answerRevealed: Bool) {
        // A failed card can immediately return with the same card ID.
        if answerWasRevealed && !answerRevealed { reset() }
        answerWasRevealed = answerRevealed
    }

    func enqueue(_ references: [MediaRef], from store: MediaStore, preparation: StudyAudioPreparation? = nil) async {
        var missing: [MediaRef] = []
        for ref in references where !alreadyQueued.contains(ref.assetHash) {
            guard !Task.isCancelled else { return }
            if let url = try? await store.resolve(ref) {
                append(url, for: ref, preparation: preparation)
            } else {
                missing.append(ref)
            }
        }
        // Play locally available clips while waiting for any other attachments
        // to sync. A late clip is appended as soon as it can be played.
        await withTaskGroup(of: (MediaRef, URL)?.self) { group in
            for ref in missing {
                group.addTask {
                    guard let url = try? await store.resolveSynchronized(ref, onWaiting: {}) else { return nil }
                    return (ref, url)
                }
            }
            for await result in group {
                guard let (ref, url) = result else { continue }
                append(url, for: ref, preparation: preparation)
            }
        }
    }

    private func append(_ url: URL, for ref: MediaRef, preparation: StudyAudioPreparation?) {
        guard !Task.isCancelled, !alreadyQueued.contains(ref.assetHash) else { return }
        let startsPlayback = player.currentItem == nil && directPlayer == nil
        if startsPlayback && autoplay {
            do { try CardAudioSession.preparePlayback() }
            catch { return }
            if let buffered = preparation?.takeFirstPlayer(for: url) {
                buffered.delegate = self
                if buffered.play() {
                    alreadyQueued.insert(ref.assetHash)
                    directPlayer = buffered
                    return
                }
            }
        }
        player.insert(AVPlayerItem(url: url), after: nil)
        alreadyQueued.insert(ref.assetHash)
        if startsPlayback && autoplay { player.play() }
    }

    func replay(_ url: URL, replacing references: [MediaRef]) throws {
        if autoplay { try CardAudioSession.preparePlayback() }
        alreadyQueued.formUnion(references.map(\.assetHash))
        stop()
        player.insert(AVPlayerItem(url: url), after: nil)
        if autoplay { player.play() }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        finishDirectPlayback(ObjectIdentifier(player))
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        finishDirectPlayback(ObjectIdentifier(player))
    }

    nonisolated private func finishDirectPlayback(_ id: ObjectIdentifier) {
        Task { @MainActor [weak self] in
            guard let self, let directPlayer, ObjectIdentifier(directPlayer) == id else { return }
            self.directPlayer = nil
            if autoplay, player.currentItem != nil { player.play() }
        }
    }

    func stop() {
        directPlayer?.stop()
        directPlayer = nil
        player.pause()
        player.removeAllItems()
    }

    func reset() {
        stop()
        alreadyQueued.removeAll()
        answerWasRevealed = false
    }
}
