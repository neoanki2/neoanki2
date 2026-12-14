#if os(iOS)
import BackgroundTasks
import NeoAnkiFeatures
import NeoAnkiVocabularyKit
import UIKit

@MainActor
final class MobileVocabularyDownloadActivity: VocabularyPackDownloadActivity {
    private let pack: CloudVocabularyPack
    private let onExpiration: @MainActor () -> Void
    private var requestIdentifier: String?
    private var continuedTask: BGTask?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var completedBytes: Int64 = 0
    private var isFinished = false

    init(pack: CloudVocabularyPack, onExpiration: @escaping @MainActor () -> Void) {
        self.pack = pack
        self.onExpiration = onExpiration
    }

    func begin() {
        guard !ProcessInfo.processInfo.arguments.contains("-NeoAnkiUITestingReset") else { return }
        // Start the foreground transfer even if the scheduler can't grant the
        // longer lease or hasn't delivered its launch callback yet.
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Dictionary download") { [weak self] in
            guard let self, self.backgroundTask != .invalid else { return }
            self.expire()
        }
        if #available(iOS 26, *) { submitContinuedTask() }
    }

    @available(iOS 26, *)
    private func submitContinuedTask() {
        let identifier = "com.neoanki2.ios.vocabulary-download.\(UUID().uuidString)"
        let scheduler = BGTaskScheduler.shared
        // Continued tasks are registered at the user's action. Deliver the
        // handler on the main queue to match its actor isolation.
        guard scheduler.register(forTaskWithIdentifier: identifier, using: .main, launchHandler: { [weak self] task in
            guard let self, self.requestIdentifier == identifier, let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.requestIdentifier = nil
            self.continuedTask = task
            // Reserve a final unit for the local validation and installation.
            task.progress.totalUnitCount = self.pack.byteCount + 1
            task.expirationHandler = { @Sendable [weak self] in
                Task { @MainActor in self?.expire() }
            }
            self.update(completedBytes: self.completedBytes, totalBytes: self.pack.byteCount)
            self.endUIKitTask()
        }) else { return }

        let request = BGContinuedProcessingTaskRequest(identifier: identifier,
            title: String(localized: "Downloading Dictionary"), subtitle: pack.manifest.title)
        request.strategy = .fail
        do {
            requestIdentifier = identifier
            try scheduler.submit(request)
        } catch {
            requestIdentifier = nil
        }
    }

    func update(completedBytes: Int64, totalBytes: Int64) {
        self.completedBytes = completedBytes
        if #available(iOS 26, *), let task = continuedTask as? BGContinuedProcessingTask {
            task.progress.completedUnitCount = min(completedBytes, totalBytes)
            if completedBytes == totalBytes {
                task.updateTitle(task.title, subtitle: String(localized: "Verifying Dictionary"))
            }
        }
    }

    func finish(success: Bool) {
        guard !isFinished else { return }
        isFinished = true
        if let identifier = requestIdentifier {
            requestIdentifier = nil
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
        if let task = continuedTask {
            continuedTask = nil
            if #available(iOS 26, *), success, let continued = task as? BGContinuedProcessingTask {
                continued.progress.completedUnitCount = continued.progress.totalUnitCount
            }
            task.expirationHandler = nil
            task.setTaskCompleted(success: success)
        }
        endUIKitTask()
    }

    private func endUIKitTask() {
        guard backgroundTask != .invalid else { return }
        let task = backgroundTask
        backgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }

    private func expire() {
        guard !isFinished else { return }
        onExpiration()
        finish(success: false)
    }
}
#endif
