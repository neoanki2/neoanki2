#!/usr/bin/env python3
"""Exercise the production refresh callbacks with Swift 6 executor checking.

BackgroundTasks is unavailable on macOS, so lightweight stand-ins deliver its
callbacks on dispatch queues. Compile the actual iOS coordinator unchanged;
this catches inherited actor isolation in both launch and expiration handlers.
No app, Simulator, or physical device is launched.
"""

from pathlib import Path
import resource
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parent.parent
STAND_INS = r"""
import Foundation
import OSLog

enum UIBackgroundTaskIdentifier: Equatable { case invalid, sync }

@MainActor final class UIApplication {
    static let shared = UIApplication()
    private(set) var expirationHandler: (() -> Void)?
    private(set) var tasksEnded = 0
    func beginBackgroundTask(withName: String, expirationHandler: @escaping () -> Void) -> UIBackgroundTaskIdentifier {
        precondition(self.expirationHandler == nil)
        self.expirationHandler = expirationHandler
        return .sync
    }
    func endBackgroundTask(_ task: UIBackgroundTaskIdentifier) {
        precondition(task == .sync && expirationHandler != nil)
        expirationHandler = nil
        tasksEnded += 1
    }
}

final class Callback: @unchecked Sendable {
    let body: () -> Void
    init(_ body: @escaping () -> Void) { self.body = body }
}

class BGTask: NSObject, @unchecked Sendable {
    var expirationHandler: (@convention(block) () -> Void)?
    private let lock = NSLock()
    private var results: [Bool] = []
    func setTaskCompleted(success: Bool) {
        lock.withLock { results.append(success) }
    }
    var completions: [Bool] { lock.withLock { results } }
}
final class BGAppRefreshTask: BGTask, @unchecked Sendable {}
final class BGProcessingTask: BGTask, @unchecked Sendable {}
class BGTaskRequest {
    let identifier: String
    var earliestBeginDate: Date?
    init(identifier: String) { self.identifier = identifier }
}
final class BGAppRefreshTaskRequest: BGTaskRequest {}
final class BGProcessingTaskRequest: BGTaskRequest { var requiresNetworkConnectivity = false }

@MainActor final class BGTaskScheduler {
    static let shared = BGTaskScheduler()
    private var registrations: [String: (queue: DispatchQueue?, handler: (BGTask) -> Void)] = [:]
    private(set) var requests: [BGTaskRequest] = []
    func register(forTaskWithIdentifier: String, using queue: DispatchQueue?,
                  launchHandler: @escaping @convention(block) (BGTask) -> Void) -> Bool {
        registrations[forTaskWithIdentifier] = (queue, launchHandler)
        return true
    }
    func submit(_ request: BGTaskRequest) throws { requests.append(request) }
    func cancel(taskRequestWithIdentifier identifier: String) {
        requests.removeAll { $0.identifier == identifier }
    }
    func deliver(_ task: BGTask, identifier: String) async {
        let (queue, handler) = registrations[identifier]!
        let callback = Callback { handler(task) }
        await withCheckedContinuation { continuation in
            (queue ?? DispatchQueue(label: "com.apple.BGTaskScheduler.test")).async {
                callback.body()
                continuation.resume()
            }
        }
    }
}

@MainActor final class LibraryFeatureModel {
    enum LoadState { case loading, ready, failed }
    var loadState = LoadState.loading
    var failBootstrap = false
    var bootstrapCount = 0
    var syncEnabled = true
    var refreshCount = 0
    var syncRequests: [Bool] = []
    var syncSucceeds = true
    var holdBootstrap = false
    var holdSync = false
    var continuation: CheckedContinuation<Void, Never>?
    var finishedCanceledSync = false
    func bootstrap(startSync: Bool? = nil) async {
        precondition(startSync == false, "The background task must own its sync lifetime")
        bootstrapCount += 1
        loadState = failBootstrap ? .failed : .ready
        if holdBootstrap { await withCheckedContinuation { continuation = $0 } }
    }
    func refresh() async {
        precondition(loadState == .ready, "Background refresh must initialize the library first")
        refreshCount += 1
    }
    func synchronizeInBackground(includeMedia: Bool) async -> Bool {
        precondition(loadState == .ready, "Background sync must initialize the library first")
        syncRequests.append(includeMedia)
        if holdSync { await withCheckedContinuation { continuation = $0 } }
        finishedCanceledSync = Task.isCancelled
        return syncSucceeds
    }
    var workRemains = false
    var processingChecks = 0
    func needsBackgroundProcessing() async -> Bool {
        precondition(loadState == .ready, "The queue check must not open the library")
        processingChecks += 1
        return workRemains
    }
    var uploadRequests = 0
    func finishLocalChangesInBackground() async -> Bool {
        precondition(loadState == .ready, "Leaving the app must not open the library")
        uploadRequests += 1
        if holdSync { await withCheckedContinuation { continuation = $0 } }
        finishedCanceledSync = Task.isCancelled
        return syncSucceeds
    }
}
"""

HARNESS = r"""
@main struct Regression {
    @MainActor static func main() async throws {
        let expires = CommandLine.arguments.contains("expire")
        let fails = CommandLine.arguments.contains("fail-startup")
        let processing = CommandLine.arguments.contains("processing")
        let disabled = CommandLine.arguments.contains("disabled")
        let failedSync = CommandLine.arguments.contains("fail-sync")
        let transition = CommandLine.arguments.contains("transition")
        let remaining = CommandLine.arguments.contains("remaining")
        let model = LibraryFeatureModel()
        model.workRemains = remaining
        model.failBootstrap = fails
        model.holdBootstrap = expires && !processing
        model.holdSync = expires && (processing || transition)
        model.syncEnabled = !disabled
        model.syncSucceeds = !failedSync
        let background = IOSBackgroundRefresh.shared
        background.model = model
        background.register()
        let scheduler = BGTaskScheduler.shared
        if transition {
            model.loadState = .ready
            background.finishSyncOnBackgrounding()
            background.finishSyncOnBackgrounding()
            let application = UIApplication.shared
            precondition((application.expirationHandler != nil) == !disabled)
            if expires {
                for _ in 0..<1_000 {
                    if model.continuation != nil { break }
                    try await Task.sleep(for: .milliseconds(1))
                }
                guard let continuation = model.continuation else { fatalError("No sync to cancel") }
                application.expirationHandler?()
                continuation.resume()
            }
            for _ in 0..<1_000 {
                if disabled || (application.tasksEnded == 1 && (!expires || model.finishedCanceledSync)) { break }
                try await Task.sleep(for: .milliseconds(1))
            }
            // Leaving the app sends local changes only; it never waits for a
            // full background sync's downloads.
            precondition(model.syncRequests.isEmpty)
            precondition(model.uploadRequests == (disabled ? 0 : 1))
            precondition(model.finishedCanceledSync == expires)
            precondition(application.tasksEnded == (disabled ? 0 : 1))
            // The processing task is requested only when work remains after
            // the upload, or when background time expired before it finished.
            let processingRequests = BGTaskScheduler.shared.requests.filter { $0 is BGProcessingTaskRequest }.count
            precondition(processingRequests == (!disabled && (expires || remaining) ? 1 : 0))
            precondition(model.processingChecks == (disabled || expires ? 0 : 1))
            return
        }
        background.schedule()
        background.schedule()
        precondition(scheduler.requests.filter { $0 is BGAppRefreshTaskRequest }.count == 1)
        let task: BGTask = processing ? BGProcessingTask() : BGAppRefreshTask()
        let identifier = processing ? "com.neoanki2.ios.library-processing" : "com.neoanki2.ios.refresh"
        await scheduler.deliver(task, identifier: identifier)
        if expires {
            for _ in 0..<1_000 {
                if model.continuation != nil { break }
                try await Task.sleep(for: .milliseconds(1))
            }
            guard let continuation = model.continuation,
                  let expiration = task.expirationHandler else {
                fatalError("Refresh did not start or expiration was not installed")
            }
            let callback = Callback(expiration)
            await withCheckedContinuation { expired in
                DispatchQueue.global().async {
                    callback.body()
                    expired.resume()
                }
            }
            continuation.resume()
        }
        for _ in 0..<1_000 {
            let rescheduled = scheduler.requests.contains { $0 is BGProcessingTaskRequest }
            if !task.completions.isEmpty, !model.holdSync || (model.finishedCanceledSync && rescheduled) { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        precondition(model.bootstrapCount == 1)
        precondition(model.refreshCount == (!expires && !fails && disabled && !processing ? 1 : 0))
        precondition(model.syncRequests == (!fails && !disabled && !model.holdBootstrap ? [processing] : []))
        precondition(model.finishedCanceledSync == model.holdSync)
        precondition(task.completions == [!expires && !fails && !failedSync])
        precondition(scheduler.requests.filter { $0 is BGAppRefreshTaskRequest }.count == (processing ? 1 : 2))
        // Either kind of wake requests the processing task when it expires,
        // fails, or ends with work remaining; an idle finished wake does not.
        let requests = scheduler.requests.compactMap { $0 as? BGProcessingTaskRequest }
        precondition(requests.count == (!disabled && (expires || (!fails && (failedSync || remaining))) ? 1 : 0))
        precondition(model.processingChecks == (!disabled && !fails && !expires ? 1 : 0))
        precondition(requests.allSatisfy { $0.identifier == "com.neoanki2.ios.library-processing"
            && $0.requiresNetworkConnectivity })
        print(expires ? "expired refresh completed unsuccessfully" : "refresh and sync completed")
    }
}
"""


def disable_core_dump():
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))


class BackgroundRefreshRegressionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.directory = tempfile.TemporaryDirectory(prefix="neoanki-background-refresh-")
        cls.addClassCleanup(cls.directory.cleanup)
        folder = Path(cls.directory.name)
        source = (ROOT / "Platforms/iOS/IOSPlatformServices.swift").read_text()
        coordinator = source[source.index("@MainActor final class IOSBackgroundRefresh") :]
        swift = folder / "Regression.swift"
        swift.write_text(STAND_INS + coordinator + HARNESS)
        cls.binary = folder / "Regression"
        sdk = subprocess.check_output(
            ["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True,
        ).strip()
        result = subprocess.run(
            ["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-O",
             "-Xfrontend", "-enable-actor-data-race-checks",
             "-sdk", sdk, str(swift), "-o", str(cls.binary)],
            capture_output=True, text=True,
        )
        if result.returncode:
            raise RuntimeError(result.stdout + result.stderr)

    def run_scenario(self, *args):
        result = subprocess.run(
            [str(self.binary), *args], capture_output=True, text=True, timeout=10,
            preexec_fn=disable_core_dump,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_cold_background_launch_opens_library_on_main_actor(self):
        self.run_scenario()

    def test_background_expiration_cancels_before_sync(self):
        self.run_scenario("expire")

    def test_initial_open_failure_does_not_start_refresh_or_sync(self):
        self.run_scenario("fail-startup")

    def test_refresh_still_updates_local_state_when_sync_is_disabled(self):
        self.run_scenario("disabled")

    def test_media_processing_wakes_a_cold_app(self):
        self.run_scenario("processing")

    def test_expired_media_processing_requeues_the_background_task(self):
        self.run_scenario("processing", "expire")

    def test_failed_background_sync_is_reported_to_ios(self):
        self.run_scenario("fail-sync")

    def test_leaving_the_app_keeps_sync_alive_until_it_finishes(self):
        self.run_scenario("transition")

    def test_leaving_the_app_with_sync_disabled_uses_no_background_time(self):
        self.run_scenario("transition", "disabled")

    def test_expired_transition_ends_background_time_once(self):
        self.run_scenario("transition", "expire")

    def test_refresh_with_work_remaining_requests_processing(self):
        self.run_scenario("remaining")

    def test_processing_with_work_remaining_requests_another(self):
        self.run_scenario("processing", "remaining")

    def test_failed_processing_requests_another(self):
        self.run_scenario("processing", "fail-sync")

    def test_leaving_the_app_with_work_remaining_requests_processing(self):
        self.run_scenario("transition", "remaining")


if __name__ == "__main__":
    unittest.main()
