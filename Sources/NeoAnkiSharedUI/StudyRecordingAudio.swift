import AVFoundation
import Foundation
import NeoAnkiFeatures

/// The system microphone permission for study recording.
@MainActor
public struct SystemRecordingPermission: RecordingPermissionProviding {
    public init() {}

    public func requestPermission() async -> Bool {
        #if os(iOS)
        await AVAudioApplication.requestRecordPermission()
        #else
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted: false
        @unknown default: false
        }
        #endif
    }

    public func deniedMessage(persistentSubmission: Bool) -> String {
        #if os(iOS)
        StudyRecordingPermission.deniedMessage(persistentSubmission: persistentSubmission)
        #else
        StudyRecordingPermission.systemSettingsDeniedMessage
        #endif
    }
}

/// AAC mono at 44.1 kHz; saved responses use a 64 kbit/s ceiling so a
/// 30-minute answer stays well under the 20 MB audio limit.
@MainActor
private final class SystemAudioRecorder: NSObject, AudioRecording, AVAudioRecorderDelegate {
    private let recorder: AVAudioRecorder
    private var onFinish: (@MainActor (Bool) -> Void)?
    var url: URL { recorder.url }
    var currentTime: TimeInterval? { recorder.isRecording ? recorder.currentTime : nil }

    init(url: URL, bitRate: Int? = nil) throws {
        var settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        if let bitRate { settings[AVEncoderBitRateKey] = bitRate }
        recorder = try AVAudioRecorder(url: url, settings: settings)
        super.init()
        recorder.delegate = self
    }

    func start(maximumDuration: TimeInterval, onFinish: @escaping @MainActor (Bool) -> Void) -> Bool {
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker])
            try session.setActive(true)
        } catch {
            return false
        }
        #endif
        self.onFinish = onFinish
        return recorder.prepareToRecord() && recorder.record(forDuration: maximumDuration)
    }

    func stop() {
        onFinish = nil
        recorder.stop()
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor [weak self] in self?.finish(flag) }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        Task { @MainActor [weak self] in self?.finish(false) }
    }

    private func finish(_ succeeded: Bool) {
        guard let onFinish else { return }
        self.onFinish = nil
        onFinish(succeeded)
    }
}

extension RecordedAudioPlayback: AudioPlayback {}

@MainActor
public struct SystemStudyAudioFactory: StudyAudioFactory {
    public init() {}

    public func makeRecorder(url: URL) throws -> any AudioRecording {
        try SystemAudioRecorder(url: url)
    }

    public func makeSubmissionRecorder(url: URL) throws -> any AudioRecording {
        try SystemAudioRecorder(url: url, bitRate: 64_000)
    }

    public func makePlayer(url: URL, onFinish: @escaping (Bool) -> Void) throws -> any AudioPlayback {
        try RecordedAudioPlayback(url: url, onFinish: onFinish)
    }
}

public extension StudyRecordingController {
    /// A controller over the system microphone and audio engine.
    convenience init() {
        self.init(permission: SystemRecordingPermission(), audioFactory: SystemStudyAudioFactory())
    }
}
