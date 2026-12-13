import Foundation
import NeoAnkiCore
@testable import NeoAnkiFeatures
import NeoAnkiTestSupport
import Testing

@MainActor
private final class PermissionStub: RecordingPermissionProviding {
    var granted: Bool
    var message = "Denied for this test."
    private var pending: CheckedContinuation<Bool, Never>?
    var holdsRequest = false

    init(granted: Bool) { self.granted = granted }

    func requestPermission() async -> Bool {
        guard holdsRequest else { return granted }
        return await withCheckedContinuation { pending = $0 }
    }

    func resolve() {
        pending?.resume(returning: granted)
        pending = nil
    }

    var isWaiting: Bool { pending != nil }

    func deniedMessage(persistentSubmission: Bool) -> String { message }
}

@MainActor
private final class RecorderStub: AudioRecording {
    let url: URL
    let starts: Bool
    var recordedTime: TimeInterval?
    private(set) var stopped = false
    private(set) var maximumDuration: TimeInterval?
    var onFinish: (@MainActor (Bool) -> Void)?

    init(url: URL, starts: Bool) {
        self.url = url
        self.starts = starts
    }

    var currentTime: TimeInterval? { recordedTime }

    func start(maximumDuration: TimeInterval, onFinish: @escaping @MainActor (Bool) -> Void) -> Bool {
        self.maximumDuration = maximumDuration
        self.onFinish = onFinish
        return starts
    }

    func stop() { stopped = true }
}

@MainActor
private final class PlayerStub: AudioPlayback {
    let starts: Bool
    private(set) var stopped = false

    init(starts: Bool) {
        self.starts = starts
    }

    func play() -> Bool { starts }
    func stop() { stopped = true }
}

@MainActor
private final class AudioFactoryStub: StudyAudioFactory {
    var recorderStarts = true
    var playerStarts = true
    var onFinish: ((Bool) -> Void)?
    private(set) var recorders: [RecorderStub] = []
    private(set) var player: PlayerStub?

    func makeRecorder(url: URL) throws -> any AudioRecording {
        try Data("temporary recording".utf8).write(to: url)
        let recorder = RecorderStub(url: url, starts: recorderStarts)
        recorders.append(recorder)
        return recorder
    }

    func makePlayer(url: URL, onFinish: @escaping (Bool) -> Void) throws -> any AudioPlayback {
        self.onFinish = onFinish
        let player = PlayerStub(starts: playerStarts)
        self.player = player
        return player
    }
}

@MainActor
private func temporaryDirectory() throws -> URL {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-recording-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

@Test @MainActor func recordingPermissionDenialFailsCalmlyWithThePlatformMessage() async {
    let permission = PermissionStub(granted: false)
    permission.message = "Allow the microphone in this platform's settings."
    let controller = StudyRecordingController(permission: permission, audioFactory: AudioFactoryStub())

    await controller.start()

    #expect(controller.state == .failed("Allow the microphone in this platform's settings."))
    #expect(controller.failureMessage == "Allow the microphone in this platform's settings.")
    #expect(controller.hasRecording == false)
}

@Test func deniedMessagesNameEachPlatformsSettings() {
    #expect(StudyRecordingPermission.deniedMessage(persistentSubmission: true)
        == "Microphone access was denied. Allow it in Settings to record this response.")
    #expect(StudyRecordingPermission.deniedMessage(persistentSubmission: false)
        == "Microphone access was denied. You can reveal and self-grade without recording.")
    #expect(StudyRecordingPermission.systemSettingsDeniedMessage.contains("Microphone access is off"))
}

@Test @MainActor func recordingStartFailureDoesNotKeepPhantomRecording() async {
    let factory = AudioFactoryStub()
    factory.recorderStarts = false
    let controller = StudyRecordingController(permission: PermissionStub(granted: true), audioFactory: factory)

    await controller.start()

    #expect(controller.hasRecording == false)
    #expect(controller.isReadyForComparison == false)
    guard case .failed = controller.state else {
        Issue.record("Expected recording failure.")
        return
    }
}

@Test @MainActor func playbackCompletionTransitionsNaturallyToRecorded() async {
    let factory = AudioFactoryStub()
    let controller = StudyRecordingController(permission: PermissionStub(granted: true), audioFactory: factory)
    await controller.start()
    #expect(controller.isRecording)
    #expect(controller.isReadyForComparison == false)
    controller.togglePlayback()
    #expect(factory.player == nil, "A recording in progress cannot be played")
    controller.stop()
    #expect(controller.isReadyForComparison)
    controller.togglePlayback()
    #expect(controller.isPlaying)
    #expect(controller.isReadyForComparison)

    factory.onFinish?(true)

    #expect(controller.state == .recorded)
}

@Test @MainActor func playbackFailureTransitionsToActionableFailure() async {
    let factory = AudioFactoryStub()
    let controller = StudyRecordingController(permission: PermissionStub(granted: true), audioFactory: factory)
    await controller.start()
    controller.stop()
    controller.togglePlayback()

    factory.onFinish?(false)

    guard case let .failed(message) = controller.state else {
        Issue.record("Expected playback failure.")
        return
    }
    #expect(message.contains("finish playing"))
}

@Test @MainActor func repeatedRecordingLifecycleDeletesSupersededAndFailedFiles() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let factory = AudioFactoryStub()
    let controller = StudyRecordingController(
        permission: PermissionStub(granted: true), audioFactory: factory, temporaryDirectory: directory
    )

    await controller.start()
    let first = try #require(controller.recordingURL)
    #expect(first.lastPathComponent.hasPrefix("neoanki-recording-"))
    #expect(first.pathExtension == "m4a")
    #expect(FileManager.default.fileExists(atPath: first.path))
    controller.stop()

    await controller.start()
    let second = try #require(controller.recordingURL)
    #expect(first != second)
    #expect(FileManager.default.fileExists(atPath: first.path) == false)
    #expect(FileManager.default.fileExists(atPath: second.path))
    controller.stop()

    factory.recorderStarts = false
    await controller.start()
    #expect(FileManager.default.fileExists(atPath: second.path) == false)
    #expect(controller.recordingURL == nil)
    #expect((try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)).isEmpty)

    factory.recorderStarts = true
    await controller.start()
    let final = try #require(controller.recordingURL)
    controller.reset()
    #expect(FileManager.default.fileExists(atPath: final.path) == false)
    #expect(controller.state == .idle)
}

@Test @MainActor func submissionDraftUsesRecordedTimeAndTheThirtyMinuteCap() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let factory = AudioFactoryStub()
    let controller = StudyRecordingController(
        permission: PermissionStub(granted: true), audioFactory: factory, temporaryDirectory: directory
    )
    let cardID = UUID()

    await controller.start(persistentSubmission: true)
    let recorder = try #require(factory.recorders.last)
    #expect(recorder.maximumDuration == StudyRecordingController.maximumSubmissionDuration)
    #expect(controller.recordingURL?.lastPathComponent.hasPrefix("neoanki-audio-submission-") == true)
    #expect(controller.submissionDraft(cardID: cardID) == nil, "No draft while recording")

    recorder.recordedTime = 65
    controller.stop()
    #expect(controller.durationText == "1:05")
    let draft = try #require(controller.submissionDraft(cardID: cardID))
    #expect(draft.cardID == cardID)
    #expect(draft.id == controller.responseID)
    #expect(draft.durationMilliseconds == 65_000)

    await controller.start(persistentSubmission: true)
    let long = try #require(factory.recorders.last)
    long.recordedTime = StudyRecordingController.maximumSubmissionDuration + 5
    controller.checkLimits()
    #expect(controller.state == .recorded)
    #expect(long.stopped)
    #expect(try #require(controller.submissionDraft(cardID: cardID)).durationMilliseconds == 30 * 60 * 1_000)
}

@Test @MainActor func practiceRecordingsAreBoundedAndNeverBecomeDrafts() async throws {
    let factory = AudioFactoryStub()
    let controller = StudyRecordingController(permission: PermissionStub(granted: true), audioFactory: factory)
    await controller.start()
    let recorder = try #require(factory.recorders.last)
    #expect(recorder.maximumDuration == StudyRecordingController.maximumPracticeDuration)
    controller.stop()
    #expect(controller.submissionDraft(cardID: UUID()) == nil)
    controller.reset()
}

@Test @MainActor func takingTheDraftStopsPlaybackFirst() async throws {
    let factory = AudioFactoryStub()
    let controller = StudyRecordingController(permission: PermissionStub(granted: true), audioFactory: factory)
    await controller.start(persistentSubmission: true)
    controller.stop()
    controller.togglePlayback()
    #expect(controller.isPlaying)

    #expect(controller.takeSubmissionDraft(cardID: UUID()) != nil)
    #expect(factory.player?.stopped == true)
    #expect(controller.state == .recorded)
    controller.reset()
}

@Test @MainActor func recorderThatStopsByItselfKeepsOnlyAGoodRecording() async throws {
    let factory = AudioFactoryStub()
    let controller = StudyRecordingController(permission: PermissionStub(granted: true), audioFactory: factory)

    await controller.start(persistentSubmission: true)
    try #require(factory.recorders.last).onFinish?(true)
    #expect(controller.state == .recorded)
    #expect(controller.submissionDraft(cardID: UUID()) != nil)

    await controller.start(persistentSubmission: true)
    let interrupted = try #require(factory.recorders.last)
    let url = try #require(controller.recordingURL)
    interrupted.onFinish?(false)
    #expect(controller.failureMessage?.contains("stopped before it could be saved") == true)
    #expect(controller.hasRecording == false)
    #expect(FileManager.default.fileExists(atPath: url.path) == false)

    // A late callback from a recorder already stopped by the learner is ignored.
    await controller.start()
    let stopped = try #require(factory.recorders.last)
    controller.stop()
    stopped.onFinish?(false)
    #expect(controller.state == .recorded)
    controller.reset()
}

@Test @MainActor func resetWhilePermissionIsPendingDoesNotStartRecordingLater() async throws {
    let permission = PermissionStub(granted: true)
    permission.holdsRequest = true
    let factory = AudioFactoryStub()
    let controller = StudyRecordingController(permission: permission, audioFactory: factory)

    let start = Task { await controller.start() }
    try await waitUntil { permission.isWaiting }
    #expect(controller.isRequestingPermission)
    await controller.start()
    #expect(controller.isRequestingPermission, "A second start while the prompt is open is ignored")

    controller.reset()
    permission.resolve()
    await start.value

    #expect(controller.state == .idle)
    #expect(factory.recorders.isEmpty)
}

@Test @MainActor func refusedRetakeKeepsThePreviousDraft() async throws {
    let permission = PermissionStub(granted: true)
    let controller = StudyRecordingController(permission: permission, audioFactory: AudioFactoryStub())
    await controller.start(persistentSubmission: true)
    controller.stop()
    let url = try #require(controller.recordingURL)

    permission.granted = false
    await controller.start(persistentSubmission: true)

    #expect(controller.failureMessage == permission.message)
    #expect(controller.recordingURL == url)
    #expect(controller.submissionDraft(cardID: UUID()) != nil)
    controller.reset()
}

@MainActor
private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0 ..< 200 where !condition() {
        await Task.yield()
    }
    try #require(condition())
}
