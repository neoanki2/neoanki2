import BackgroundTasks
import Foundation
import NeoAnkiApplication
import NeoAnkiCloudSync
import NeoAnkiCore
import NeoAnkiFeatures
import OSLog
import UIKit
import UserNotifications
import WidgetKit

actor IOSMobileSettingsStore: MobileSettingsStoring {
    static let syncKey = "cloud-sync-enabled-v1"
    private let defaults: UserDefaults
    private let reminderKey = "reminder-settings-v1"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func loadSyncEnabled() async -> Bool { defaults.bool(forKey: Self.syncKey) }
    func saveSyncEnabled(_ enabled: Bool) async { defaults.set(enabled, forKey: Self.syncKey) }
    func loadReminderSettings() async -> ReminderSettings {
        guard let data = defaults.data(forKey: reminderKey),
              let settings = try? JSONDecoder().decode(ReminderSettings.self, from: data)
        else { return ReminderSettings() }
        return settings
    }
    func saveReminderSettings(_ settings: ReminderSettings) async {
        defaults.set(try? JSONEncoder().encode(settings), forKey: reminderKey)
    }
}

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
        content.userInfo["url"] = reminderURL(request.scope).absoluteString
        let trigger = UNCalendarNotificationTrigger(
            dateMatching: DateComponents(hour: request.hour, minute: request.minute),
            repeats: true
        )
        try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
    private func reminderURL(_ scope: ReminderScope) -> URL {
        switch scope {
        case .allDecks: URL(string: "neoanki2://study?kind=all")!
        case let .deck(id): URL(string: "neoanki2://study?kind=deck&id=\(id.uuidString)")!
        }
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

#if targetEnvironment(simulator)
/// A deterministic slow-OS fixture for the real nested study editor journey.
/// Enabled only by the reset-only UI-test launch path in the composition root.
actor IOSItemEditBadgeUITestGate: AppIconBadgePublishing {
    private struct Receipt: Encodable {
        let version = 1
        let nonce: String
        let phase: String
        let itemID: UUID?
        let fieldID: UUID
        let originalPrompt: String
        let originalText: String
        let observedText: String?
    }
    private let library: any LibraryBrowsing
    private let publisher = IOSAppIconBadgePublisher()
    private let nonce: String
    private let originalPrompt: String
    private let originalText = "Original answer"
    private let receiptURL: URL
    private var watchedItemID: UUID?
    private var held: [CheckedContinuation<Void, Never>] = []

    init(library: any LibraryBrowsing, nonce: UUID) {
        self.library = library
        self.nonce = nonce.uuidString
        originalPrompt = "Original study question " + nonce.uuidString
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("neoanki-editor-gate", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        receiptURL = folder.appendingPathComponent(nonce.uuidString + "-held.json")
        let receipt = Receipt(nonce: nonce.uuidString, phase: "armed", itemID: nil,
            fieldID: BuiltInItemTypes.backFieldID, originalPrompt: originalPrompt, originalText: originalText, observedText: nil)
        if let bytes = try? JSONEncoder().encode(receipt) { try? bytes.write(to: folder.appendingPathComponent(nonce.uuidString + "-armed.json"), options: .atomic) }
    }

    func publish(_ badge: AppIconBadge) async throws {
        if watchedItemID == nil {
            let candidates = try await library.items(scope: .allDecks, sort: .createdAscending, search: originalPrompt)
            watchedItemID = candidates.first(where: { $0.title == originalPrompt && $0.itemTypeID == BuiltInItemTypes.basicID })?.id
        }
        if let id = watchedItemID, let item = try await library.item(id: id)?.item,
           case let .text(observed, _)? = item.value(for: BuiltInItemTypes.backFieldID), observed != originalText {
            // Exact watched item + field transition, never a broad content search.
            let receipt = Receipt(nonce: nonce, phase: "held", itemID: id,
                fieldID: BuiltInItemTypes.backFieldID, originalPrompt: originalPrompt, originalText: originalText, observedText: observed)
            try JSONEncoder().encode(receipt).write(to: receiptURL, options: .atomic)
            await withCheckedContinuation { held.append($0) }
        }
        try await publisher.publish(badge)
    }
}
#endif

actor AppGroupWidgetPublisher: WidgetSnapshotPublishing {
    private let suite = UserDefaults(suiteName: "group.com.neoanki2.shared")
    private var published: DueWidgetSnapshot?
    func publish(_ snapshot: DueWidgetSnapshot) async throws {
        // Every review and sync refresh republishes. The widget does not show
        // `updatedAt`, so an unchanged count, date, and deck list needs no
        // write or timeline reload (each reload launches the extension and
        // spends WidgetKit's daily reload budget).
        if let published, published.hasSameDisplay(as: snapshot) { return }
        suite?.set(try JSONEncoder().encode(snapshot), forKey: "due-widget-snapshot-v1")
        WidgetCenter.shared.reloadTimelines(ofKind: "NeoAnkiDueWidget")
        published = snapshot
    }
}

actor MobileSyncCoordinator: SyncService {
    private let repository: SQLiteLibraryRepository
    private let paths: MobilePaths
    private var service: OfflineFirstSyncService?
    private var preparation: Task<OfflineFirstSyncService?, Never>?
    private var fallbackStatus: SyncStatus = .offline
    private let libraryChangeEvents = SyncLibraryChanges()
    private var changesMonitor: Task<Void, Never>?
    private var mediaPriority: DeckScope?
    private var foreground = false
    private var lifecycle = 0

    init(repository: SQLiteLibraryRepository, paths: MobilePaths) {
        self.repository = repository
        self.paths = paths
    }

    func start() async {
        await prepareService()?.start()
    }

    private func prepareService() async -> OfflineFirstSyncService? {
        let generation = lifecycle
        let task: Task<OfflineFirstSyncService?, Never>
        if let preparation {
            task = preparation
        } else if let service {
            return service
        } else {
            task = Task {
                let prepared = await makeService(generation: generation)
                if generation == lifecycle { preparation = nil }
                return prepared
            }
            preparation = task
        }
        let prepared = await task.value
        return generation == lifecycle && !Task.isCancelled ? prepared : nil
    }

    private func makeService(generation: Int) async -> OfflineFirstSyncService? {
        do {
            let metadata = SyncMetadataStore(directory: paths.syncMetadataDirectory)
            let transport = try await CKSyncEngineTransport.make(metadataStore: metadata)
            let adapter = SQLiteLibrarySyncAdapter(repository: repository)
            let service = OfflineFirstSyncService(
                repository: repository,
                adapter: adapter,
                transport: transport,
                metadataStore: metadata,
                learningTime: try await LearningTimeSyncService.make(repository: repository,
                    directory: paths.syncMetadataDirectory.appendingPathComponent("Learning Time", isDirectory: true)),
                statistics: try await StatisticsSyncService.make(repository: repository,
                    directory: paths.syncMetadataDirectory.appendingPathComponent("Statistics", isDirectory: true)),
                knownWords: try await VocabularyJudgmentSyncService.make(repository: repository,
                    directory: paths.syncMetadataDirectory.appendingPathComponent("Known Words", isDirectory: true)),
                backupURL: { [paths] in paths.backupURL }
            )
            guard generation == lifecycle, !Task.isCancelled else { return nil }
            await service.prioritizeMedia(in: mediaPriority)
            let changes = await service.libraryChanges()
            guard generation == lifecycle, !Task.isCancelled else { return nil }
            self.service = service
            changesMonitor = Task { [libraryChangeEvents] in
                for await _ in changes {
                    guard !Task.isCancelled else { return }
                    await libraryChangeEvents.publish()
                }
            }
            await service.setForeground(foreground)
            return generation == lifecycle ? service : nil
        } catch {
            if generation == lifecycle, !Task.isCancelled { fallbackStatus = .accountUnavailable }
            return nil
        }
    }
    func synchronize() async { await service?.synchronize() }
    func synchronizeAndWait() async {
        _ = await synchronizeInBackground(includeMedia: true)
    }
    func synchronizeInBackground(includeMedia: Bool) async -> Bool {
        guard !Task.isCancelled, let service = await prepareService() else { return false }
        return await service.synchronizeInBackground(includeMedia: includeMedia)
    }
    func finishLocalChanges() async -> Bool {
        guard !Task.isCancelled, let service = await prepareService() else { return false }
        return await service.finishLocalChanges()
    }
    func setForeground(_ foreground: Bool) async {
        self.foreground = foreground
        await service?.setForeground(foreground)
    }
    func needsBackgroundProcessing() async -> Bool {
        // A service not started yet may have a saved queue to resume.
        guard let service else { return true }
        return await service.needsBackgroundProcessing()
    }
    func receiveRemoteChanges(_ scope: SyncRemoteScope) async -> SyncRemoteResult {
        guard let service = await prepareService() else { return .failed }
        switch scope {
        case .library, .statistics:
            // iOS can coalesce pushes from the two zones. A review changes
            // scheduling in the library and activity in the statistics zone.
            async let library = service.receiveRemoteChanges(.library)
            async let statistics = service.receiveRemoteChanges(.statistics)
            switch await (library, statistics) {
            case (.changed, _), (_, .changed): return .changed
            case (.failed, _), (_, .failed): return .failed
            default: return .noData
            }
        case .learningTime, .knownWords:
            return await service.receiveRemoteChanges(scope)
        }
    }
    func prioritizeMedia(in scope: DeckScope?) async {
        mediaPriority = scope
        await service?.prioritizeMedia(in: scope)
    }
    func stop() async {
        lifecycle += 1
        preparation?.cancel()
        preparation = nil
        let previous = service
        changesMonitor?.cancel()
        changesMonitor = nil
        service = nil
        fallbackStatus = .offline
        await previous?.stop()
    }
    func libraryChanges() async -> AsyncStream<Void> { await libraryChangeEvents.stream() }
    func status() async -> SyncStatus { if let service { return await service.status() }; return fallbackStatus }
    func issues() async -> [SyncIssue] { await service?.issues() ?? [] }
    func mediaProgress() async -> SyncMediaProgress { await service?.mediaProgress() ?? .none }
    func mediaAvailability(hashes: Set<String>) async -> [String: SyncMediaAvailability] {
        guard let service else { return Dictionary(uniqueKeysWithValues: hashes.map { ($0, .syncUnavailable) }) }
        return await service.mediaAvailability(hashes: hashes)
    }
    func requestMedia(hashes: Set<String>) async -> SyncMediaRequestReport {
        guard let service = await prepareService() else { return SyncMediaRequestReport(unavailable: hashes) }
        return await service.requestMedia(hashes: hashes)
    }
    func diagnosticsReport() async -> String? { await service?.diagnosticsReport() }
    func retryIssue(id: UUID) async { await service?.retryIssue(id: id) }
    func dismissIssue(id: UUID) async { await service?.dismissIssue(id: id) }
    func restoreConflictCopy(forIssueID id: UUID) async throws {
        guard let service else { throw UserFacingError(title: "Sync Is Offline", message: "Reconnect to iCloud and try again.") }
        try await service.restoreConflictCopy(forIssueID: id)
    }
}

/// Reset-only Simulator fixture. Uses the production codec and restore adapter
/// while keeping visual recovery acceptance independent of a signed account.
actor MobileSyncRecoveryUITestService: SyncService {
    private let repository: SQLiteLibraryRepository
    private let adapter: SQLiteLibrarySyncAdapter
    private var seeded = false
    private var pending: [SyncIssue] = []

    init(repository: SQLiteLibraryRepository) {
        self.repository = repository
        adapter = SQLiteLibrarySyncAdapter(repository: repository)
    }
    func start() async {
        guard !seeded else { return }
        seeded = true
        do {
            let deck = Deck(name: "Preserved reading deck")
            _ = try await repository.createDeck(deck)
            let records = try await adapter.encode(
                changes: repository.changes(after: 0, limit: 1_000), deviceID: "visual-fixture")
            guard let record = records.first(where: { $0.id == deck.id.uuidString && $0.resourceKind == "deck" }) else { return }
            let copy = SyncConflictCopy(resourceKind: "deck", originalResourceID: record.id,
                                        sourceDeviceID: "another-device", payload: record.payload)
            // The accepted version must differ from the preserved payload.
            // Identical content is intentionally acknowledged without a copy.
            _ = try await repository.updateDeck(Deck(id: deck.id, name: "Synced reading deck"))
            let invalid = SyncConflictCopy(resourceKind: "deck", originalResourceID: UUID().uuidString,
                                           sourceDeviceID: "another-device", payload: Data("invalid".utf8))
            pending = [
                SyncIssue(kind: .deckConflict, resourceID: record.id,
                          summary: "Another device changed this deck. Your earlier version is preserved.", conflictCopy: copy),
                SyncIssue(kind: .invalidRemoteChange, resourceID: invalid.originalResourceID,
                          summary: "This preserved copy could not be verified. Retry or dismiss this issue.", conflictCopy: invalid),
            ]
        } catch {
            pending = [SyncIssue(kind: .invalidRemoteChange, resourceID: "visual-fixture",
                                 summary: error.localizedDescription)]
        }
    }
    func synchronize() async {}
    func stop() async {}
    func status() async -> SyncStatus { pending.isEmpty ? .current(lastSync: .now) : .needsAttention(issueCount: pending.count) }
    func issues() async -> [SyncIssue] { pending }
    func retryIssue(id: UUID) async {}
    func dismissIssue(id: UUID) async { pending.removeAll { $0.id == id } }
    func restoreConflictCopy(forIssueID id: UUID) async throws {
        guard let copy = pending.first(where: { $0.id == id })?.conflictCopy else { return }
        try await adapter.restoreConflictCopy(copy)
        pending.removeAll { $0.id == id }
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
