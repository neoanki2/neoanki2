import BackgroundTasks
import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiWidgetContract
import OSLog
import UIKit
import UserNotifications
import WidgetKit

actor IOSNotificationScheduler: NotificationSchedulingService {
    private let center = UNUserNotificationCenter.current()
    func authorizationStatus() async -> NotificationAuthorizationStatus {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .authorized, .ephemeral: .authorized
        case .provisional: .provisional
        @unknown default: .denied
        }
    }
    func requestAuthorization() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound, .badge])
    }
    func replaceDailyReminder(_ request: DailyReminderRequest?) async throws {
        let id = "neoanki2.daily-reminder"
        center.removePendingNotificationRequests(withIdentifiers: [id])
        guard let request, request.dueCount > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = "Cards are ready"
        content.body = "\(request.dueCount) \(request.dueCount == 1 ? "card is" : "cards are") due."
        content.sound = .default
        content.userInfo["url"] = AppDeepLink.study(request.scope.deckScope).url.absoluteString
        let trigger = UNCalendarNotificationTrigger(
            dateMatching: DateComponents(hour: request.hour, minute: request.minute),
            repeats: true
        )
        try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}

actor IOSAppIconBadgePublisher: AppIconBadgePublishing {
    private let center = UNUserNotificationCenter.current()
    private var hasRequestedAuthorization = false
    private var publicationTask: Task<Void, Error>?

    func publish(_ badge: AppIconBadge) async throws {
        // Actor methods can interleave at awaits. Serialize system writes so
        // a slower earlier refresh cannot overwrite a newer due count.
        let previous = publicationTask
        let task = Task {
            _ = try? await previous?.value
            try await apply(badge)
        }
        publicationTask = task
        try await task.value
    }

    private func apply(_ badge: AppIconBadge) async throws {
        if badge.count > 0, !hasRequestedAuthorization {
            // Badge permission is independent of the optional daily reminder.
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus != .denied else { return }
            guard try await center.requestAuthorization(options: [.badge]) else { return }
            hasRequestedAuthorization = true
        }
        try await center.setBadgeCount(badge.count)
    }
}

actor AppGroupWidgetPublisher: WidgetSnapshotPublishing {
    private let suite = UserDefaults(suiteName: DueWidgetContract.appGroupSuiteName)
    private var published: DueWidgetSnapshot?
    func publish(_ snapshot: DueWidgetSnapshot) async throws {
        // Every review and sync refresh republishes. The widget does not show
        // `updatedAt`, so an unchanged count, date, and deck list needs no
        // write or timeline reload (each reload launches the extension and
        // spends WidgetKit's daily reload budget).
        if let published, published.hasSameDisplay(as: snapshot) { return }
        suite?.set(try DueWidgetContract.encode(snapshot), forKey: DueWidgetContract.snapshotKey)
        WidgetCenter.shared.reloadTimelines(ofKind: DueWidgetContract.widgetKind)
        published = snapshot
    }
}

@MainActor final class IOSBackgroundRefresh {
    @MainActor private final class Completion {
        private var task: BGTask?

        init(_ task: BGTask) { self.task = task }

        func finish(success: Bool) {
            guard let task else { return }
            self.task = nil
            task.expirationHandler = nil
            task.setTaskCompleted(success: success)
        }
    }

    static let shared = IOSBackgroundRefresh()
    private let identifier = "com.neoanki2.ios.refresh"
    private let processingIdentifier = "com.neoanki2.ios.library-processing"
    private let logger = Logger(subsystem: "com.neoanki2.ios", category: "BackgroundSync")
    weak var model: LibraryFeatureModel?
    private var hasScheduledRefresh = false
    private var transitionTask: UIBackgroundTaskIdentifier = .invalid
    private var transitionWork: Task<Void, Never>?

    func register() {
        // Swift inherits this callback's MainActor isolation. A nil queue makes
        // BGTaskScheduler invoke it off-main and traps before the handler runs.
        let registeredRefresh = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            guard let self else { task.setTaskCompleted(success: false); return }
            self.handle(task, processing: false)
        }
        let registeredProcessing = BGTaskScheduler.shared.register(forTaskWithIdentifier: processingIdentifier, using: .main) { [weak self] task in
            guard let self else { task.setTaskCompleted(success: false); return }
            self.handle(task, processing: true)
        }
        if !registeredRefresh || !registeredProcessing { logger.error("Background sync task registration failed") }
    }

    func schedule() {
        // A submission replaces the pending request. Repeated trips to the
        // background should leave its existing earliest start date in place.
        guard !hasScheduledRefresh else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = .now.addingTimeInterval(60 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
            hasScheduledRefresh = true
        } catch {
            logger.debug("App refresh request unavailable: \((error as NSError).code, privacy: .public)")
        }
    }

    /// The processing task is the only background path for attachments and
    /// the longest one for a backlog. It is requested when a background wake
    /// (including a processing task) ends with work remaining (see
    /// `needsBackgroundProcessing`), expires, or fails, and never otherwise. Changes not yet fetched do not depend on
    /// it: the hourly app refresh and pushes read the zones and request it
    /// when they find more to do.
    func scheduleLibraryProcessing() {
        let request = BGProcessingTaskRequest(identifier: processingIdentifier)
        request.requiresNetworkConnectivity = true
        do { try BGTaskScheduler.shared.submit(request) }
        catch { logger.debug("Library processing request unavailable: \((error as NSError).code, privacy: .public)") }
    }

    func cancelLibraryProcessing() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: processingIdentifier)
        finishTransition()
    }

    /// Called when the scene leaves `.active`. Starts sending committed changes
    /// at once and holds background time until they are sent or iOS expires it.
    /// A transition already in progress keeps its assertion: its wait rechecks
    /// for unsent changes after every upload, so later changes are included.
    /// When it ends, the processing task is requested if work remains; it is
    /// always requested if the time expires or cannot be obtained.
    func finishSyncOnBackgrounding() {
        guard let model, model.syncEnabled, transitionTask == .invalid else { return }
        // Request runtime synchronously so iOS can keep the process alive
        // through a review or edit's pending CloudKit round trip.
        transitionTask = UIApplication.shared.beginBackgroundTask(withName: "iCloud upload") { [weak self] in
            // Expired before the changes were sent: let the processing task finish.
            if self?.model?.syncEnabled == true { self?.scheduleLibraryProcessing() }
            self?.finishTransition()
        }
        guard transitionTask != .invalid else {
            scheduleLibraryProcessing()
            return
        }
        transitionWork = Task { [weak self] in
            _ = await model.finishLocalChangesInBackground()
            guard !Task.isCancelled else { return }
            // Anything still queued (attachments, a throttled upload) needs
            // the processing task.
            if await model.needsBackgroundProcessing() { self?.scheduleLibraryProcessing() }
            self?.finishTransition()
        }
    }

    private func finishTransition() {
        transitionWork?.cancel()
        transitionWork = nil
        guard transitionTask != .invalid else { return }
        let task = transitionTask
        transitionTask = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }

    private func handle(_ task: BGTask, processing: Bool) {
        if !processing {
            hasScheduledRefresh = false
            schedule()
        }
        let completion = Completion(task)
        let work = Task { [weak self] in
            guard let model = self?.model, !Task.isCancelled else { completion.finish(success: false); return }
            if model.loadState != .ready { await model.bootstrap(startSync: false) }
            guard model.loadState == .ready, !Task.isCancelled else {
                completion.finish(success: false); return
            }
            if model.syncEnabled {
                let success = await model.synchronizeInBackground(includeMedia: processing)
                // Work left by a refresh (including attachments it does not
                // transfer) or by a processing task continues in the next
                // processing task, without waiting for a refresh or push.
                // An expired task requests one below.
                if !Task.isCancelled {
                    let remaining = await model.needsBackgroundProcessing()
                    if !success || remaining { self?.scheduleLibraryProcessing() }
                }
                completion.finish(success: success && !Task.isCancelled)
            } else if !processing {
                await model.refresh()
                completion.finish(success: !Task.isCancelled)
            } else {
                completion.finish(success: true)
            }
        }
        task.expirationHandler = { @Sendable [weak self] in
            work.cancel()
            Task { @MainActor in
                // Expired with work unfinished; either kind resumes in the processing task.
                if self?.model?.syncEnabled == true { self?.scheduleLibraryProcessing() }
                completion.finish(success: false)
            }
        }
    }
}
