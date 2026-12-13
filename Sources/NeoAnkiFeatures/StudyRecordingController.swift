import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Observation

/// Asks the platform for microphone access and explains a refusal in the
/// platform's own settings vocabulary.
@MainActor
public protocol RecordingPermissionProviding {
    func requestPermission() async -> Bool
    func deniedMessage(persistentSubmission: Bool) -> String
}

public extension RecordingPermissionProviding {
    func deniedMessage(persistentSubmission: Bool) -> String {
        StudyRecordingPermission.deniedMessage(persistentSubmission: persistentSubmission)
    }
}

@MainActor
public protocol AudioRecording: AnyObject {
    var url: URL { get }
    /// Seconds of audio captured so far, or nil when the recorder cannot say.
    /// Recorded time excludes interruptions, so it is preferred to wall time.
    var currentTime: TimeInterval? { get }
    /// Starts capturing for at most `maximumDuration`. `onFinish` reports a
    /// recorder that stopped by itself: at the limit, or after an
    /// interruption or encoding failure.
    func start(maximumDuration: TimeInterval, onFinish: @escaping @MainActor (Bool) -> Void) -> Bool
    func stop()
}

public extension AudioRecording {
    var currentTime: TimeInterval? { nil }
}

@MainActor
public protocol AudioPlayback: AnyObject {
    func play() -> Bool
    func stop()
}

@MainActor
public protocol StudyAudioFactory {
    func makeRecorder(url: URL) throws -> any AudioRecording
    func makeSubmissionRecorder(url: URL) throws -> any AudioRecording
    func makePlayer(url: URL, onFinish: @escaping (Bool) -> Void) throws -> any AudioPlayback
}

public extension StudyAudioFactory {
    func makeSubmissionRecorder(url: URL) throws -> any AudioRecording {
        try makeRecorder(url: url)
    }
}

/// Record-and-compare practice and private audio submissions for one study
/// card, on every platform. Shells inject the microphone permission and the
/// audio engine; file naming, the length and size limits, and the saved
/// response draft are decided here once.
@MainActor
@Observable
public final class StudyRecordingController {
    public enum State: Equatable, Sendable {
        case idle
        case requestingPermission
        case recording
        case recorded
        case playing
        case failed(String)
    }

    /// A saved response is at most 30 minutes long.
    public static let maximumSubmissionDuration: TimeInterval = 30 * 60
    /// Practice recordings are discarded after comparison; the cap only bounds
    /// a forgotten recorder's temporary file.
    public static let maximumPracticeDuration: TimeInterval = 12 * 60 * 60

    public private(set) var state: State = .idle
    public private(set) var recordingURL: URL?
    public private(set) var elapsedSeconds: TimeInterval = 0
    public private(set) var capturedAt: Date?
    public private(set) var responseID: UUID?
    private var recorder: (any AudioRecording)?
    private var player: (any AudioPlayback)?
    private let permission: any RecordingPermissionProviding
    private let audioFactory: any StudyAudioFactory
    private let temporaryDirectory: URL
    private var elapsedTask: Task<Void, Never>?
    private var recordingStartedAt: Date?
    private var isPersistentSubmission = false
    private var permissionRequest: UUID?

    public init(
        permission: any RecordingPermissionProviding,
        audioFactory: any StudyAudioFactory,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) {
        self.permission = permission
        self.audioFactory = audioFactory
        self.temporaryDirectory = temporaryDirectory
    }

    public var hasRecording: Bool { recordingURL != nil }
    public var isRecording: Bool { state == .recording }
    public var isPlaying: Bool { state == .playing }
    public var isRequestingPermission: Bool { state == .requestingPermission }
    public var durationText: String { ResponseDurationText.text(seconds: elapsedSeconds) }

    public var failureMessage: String? {
        if case let .failed(message) = state { return message }
        return nil
    }

    /// A finished recording exists, so it can be played or compared.
    public var isReadyForComparison: Bool {
        guard hasRecording else { return false }
        return switch state {
        case .recording, .requestingPermission, .idle:
            false
        case .recorded, .playing, .failed:
            true
        }
    }

    public func start(persistentSubmission: Bool = false) async {
        guard state != .requestingPermission else { return }
        stopPlayback()
        stopRecorder()
        state = .requestingPermission
        let request = UUID()
        permissionRequest = request

        let granted = await permission.requestPermission()
        // Reset (a new card, End, or Skip) while the system prompt was open.
        guard permissionRequest == request else { return }
        permissionRequest = nil
        guard granted else {
            state = .failed(permission.deniedMessage(persistentSubmission: persistentSubmission))
            return
        }

        // A refused microphone keeps the previous draft; a new take replaces it.
        discardRecording()
        let responseID = UUID()
        let stem = persistentSubmission ? "neoanki-audio-submission" : "neoanki-recording"
        let url = temporaryDirectory.appendingPathComponent("\(stem)-\(responseID.uuidString).m4a")
        let limit = persistentSubmission ? Self.maximumSubmissionDuration : Self.maximumPracticeDuration
        do {
            let recorder = try persistentSubmission
                ? audioFactory.makeSubmissionRecorder(url: url)
                : audioFactory.makeRecorder(url: url)
            let started = recorder.start(maximumDuration: limit) { [weak self, weak recorder] succeeded in
                guard let self, let recorder else { return }
                self.recorderFinished(recorder, successfully: succeeded)
            }
            guard started else { throw RecordingError.couldNotStart }
            self.recorder = recorder
            recordingURL = url
            self.responseID = responseID
            capturedAt = .now
            recordingStartedAt = capturedAt
            elapsedSeconds = 0
            isPersistentSubmission = persistentSubmission
            startElapsedUpdates()
            state = .recording
        } catch {
            try? FileManager.default.removeItem(at: url)
            discardRecording()
            state = .failed("Recording couldn't start. Check your microphone and try again.")
        }
    }

    public func stop() {
        guard state == .recording else { return }
        updateElapsed()
        stopRecorder()
        state = recordingURL == nil ? .failed("No recording was saved. Try again.") : .recorded
    }

    public func togglePlayback() {
        if state == .playing {
            stopPlayback()
            state = .recorded
            return
        }
        guard state != .recording, let recordingURL else {
            state = .failed("Make a recording before playing it.")
            return
        }
        do {
            let player = try audioFactory.makePlayer(url: recordingURL) { [weak self] succeeded in
                self?.playbackFinished(successfully: succeeded)
            }
            guard player.play() else { throw RecordingError.couldNotStart }
            self.player = player
            state = .playing
        } catch {
            state = .failed("The recording couldn't be played. Make a new recording and try again.")
        }
    }

    /// Stops everything and deletes any unsaved recording.
    public func reset() {
        permissionRequest = nil
        stopRecorder()
        stopPlayback()
        discardRecording()
        elapsedSeconds = 0
        capturedAt = nil
        responseID = nil
        recordingStartedAt = nil
        isPersistentSubmission = false
        state = .idle
    }

    /// The saved-response draft for a finished audio submission.
    public func submissionDraft(cardID: UUID) -> StudyResponseDraft? {
        guard isPersistentSubmission,
              state != .recording,
              let responseID,
              let recordingURL,
              let capturedAt,
              FileManager.default.fileExists(atPath: recordingURL.path)
        else { return nil }
        return StudyResponseDraft(
            id: responseID,
            cardID: cardID,
            fileURL: recordingURL,
            durationMilliseconds: max(1, Int(elapsedSeconds * 1_000)),
            capturedAt: capturedAt
        )
    }

    /// The draft to save, with playback stopped so the file is not in use.
    public func takeSubmissionDraft(cardID: UUID) -> StudyResponseDraft? {
        guard let draft = submissionDraft(cardID: cardID) else { return nil }
        if state == .playing { togglePlayback() }
        return draft
    }

    public func playbackFinished(successfully: Bool) {
        guard state == .playing else { return }
        player = nil
        state = successfully
            ? .recorded
            : .failed("The recording couldn't finish playing. Make a new recording and try again.")
    }

    /// The recorder stopped by itself: at its length limit (success) or after
    /// an interruption or encoding failure.
    func recorderFinished(_ finished: any AudioRecording, successfully: Bool) {
        guard state == .recording, recorder === finished else { return }
        updateElapsed()
        stopRecorder()
        if successfully, recordingURL != nil {
            state = .recorded
        } else {
            discardRecording()
            state = .failed("The recording stopped before it could be saved. Please try again.")
        }
    }

    /// One elapsed-time and size check, as the 250 ms ticker performs it.
    func checkLimits() {
        guard state == .recording else { return }
        updateElapsed()
        let limit = isPersistentSubmission ? Self.maximumSubmissionDuration : Self.maximumPracticeDuration
        if elapsedSeconds >= limit {
            stop()
        } else if isPersistentSubmission, let url = recordingURL,
                  (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    >= MediaValidation.maxBytes(for: .audio) {
            stop()
            state = .failed("Recording stopped at the 20 MB limit. You can play it or save it.")
        }
    }

    private func stopRecorder() {
        recorder?.stop()
        recorder = nil
        elapsedTask?.cancel()
        elapsedTask = nil
    }

    private func stopPlayback() {
        player?.stop()
        player = nil
    }

    private func discardRecording() {
        if let recordingURL {
            try? FileManager.default.removeItem(at: recordingURL)
        }
        recordingURL = nil
    }

    private func startElapsedUpdates() {
        elapsedTask?.cancel()
        elapsedTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, self.state == .recording else { return }
                self.checkLimits()
            }
        }
    }

    private func updateElapsed() {
        let measured: TimeInterval
        if let time = recorder?.currentTime {
            measured = time
        } else if let recordingStartedAt {
            measured = Date.now.timeIntervalSince(recordingStartedAt)
        } else {
            return
        }
        let limit = isPersistentSubmission ? Self.maximumSubmissionDuration : Self.maximumPracticeDuration
        // A stopped recorder reports zero; the duration never shrinks.
        elapsedSeconds = min(limit, max(elapsedSeconds, measured))
    }
}

/// What a refused microphone means for the card in front of the learner.
public enum StudyRecordingPermission {
    /// iPhone and iPad: the Settings app.
    public static func deniedMessage(persistentSubmission: Bool) -> String {
        persistentSubmission
            ? "Microphone access was denied. Allow it in Settings to record this response."
            : "Microphone access was denied. You can reveal and self-grade without recording."
    }

    /// Mac: the System Settings privacy pane.
    public static let systemSettingsDeniedMessage =
        "Microphone access is off. Allow it in System Settings → Privacy & Security → Microphone."
}

private enum RecordingError: Error {
    case couldNotStart
}
