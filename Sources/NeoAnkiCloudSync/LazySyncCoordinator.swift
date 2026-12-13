import Foundation
import NeoAnkiApplication
import NeoAnkiCore

/// A sync service prepared on first use rather than at launch, so opening the
/// library never waits for CloudKit.
///
/// Callers that need a service (start, background sync, pushes, media
/// requests) share one preparation; status reads never start one. `stop()`
/// begins a new generation: a preparation still running for an earlier one
/// is discarded when it finishes, so a quick off-and-on never adopts a
/// service built for the previous session. Foreground state and the media
/// priority are remembered and applied to each prepared service.
public actor LazySyncCoordinator: SyncService {
    public typealias Prepare = @Sendable () async throws -> any SyncService

    private let prepare: Prepare
    private var service: (any SyncService)?
    private var preparation: Task<(any SyncService)?, Never>?
    private var fallbackStatus: SyncStatus = .offline
    private let libraryChangeEvents = SyncLibraryChanges()
    private var changesMonitor: Task<Void, Never>?
    private var mediaPriority: DeckScope?
    private var foreground = false
    private var lifecycle = 0

    /// `prepare` failing reports `.accountUnavailable` until the next `stop()`.
    public init(prepare: @escaping Prepare) {
        self.prepare = prepare
    }

    /// The production service for `layout`, built when first needed.
    public init(repository: SQLiteLibraryRepository, layout: LibraryStorageLayout,
                inactiveRecoveryPollInterval: Duration? = nil) {
        self.init {
            try await OfflineFirstSyncService.make(repository: repository, layout: layout,
                inactiveRecoveryPollInterval: inactiveRecoveryPollInterval)
        }
    }

    public func start() async {
        await prepareService()?.start()
    }

    private func prepareService() async -> (any SyncService)? {
        let generation = lifecycle
        let task: Task<(any SyncService)?, Never>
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

    private func makeService(generation: Int) async -> (any SyncService)? {
        do {
            let service = try await prepare()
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

    public func synchronize() async { await service?.synchronize() }
    public func synchronizeAndWait() async {
        _ = await synchronizeInBackground(includeMedia: true)
    }
    public func synchronizeInBackground(includeMedia: Bool) async -> Bool {
        guard !Task.isCancelled, let service = await prepareService() else { return false }
        return await service.synchronizeInBackground(includeMedia: includeMedia)
    }
    public func finishLocalChanges() async -> Bool {
        guard !Task.isCancelled, let service = await prepareService() else { return false }
        return await service.finishLocalChanges()
    }
    public func setForeground(_ foreground: Bool) async {
        self.foreground = foreground
        await service?.setForeground(foreground)
    }
    public func needsBackgroundProcessing() async -> Bool {
        // A service not started yet may have a saved queue to resume.
        guard let service else { return true }
        return await service.needsBackgroundProcessing()
    }
    public func receiveRemoteChanges(_ scope: SyncRemoteScope) async -> SyncRemoteResult {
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
    public func prioritizeMedia(in scope: DeckScope?) async {
        mediaPriority = scope
        await service?.prioritizeMedia(in: scope)
    }
    public func stop() async {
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
    public func libraryChanges() async -> AsyncStream<Void> { await libraryChangeEvents.stream() }
    public func status() async -> SyncStatus {
        if let service { return await service.status() }
        return fallbackStatus
    }
    public func issues() async -> [SyncIssue] { await service?.issues() ?? [] }
    public func mediaProgress() async -> SyncMediaProgress { await service?.mediaProgress() ?? .none }
    public func mediaAvailability(hashes: Set<String>) async -> [String: SyncMediaAvailability] {
        guard let service else { return Dictionary(uniqueKeysWithValues: hashes.map { ($0, .syncUnavailable) }) }
        return await service.mediaAvailability(hashes: hashes)
    }
    public func requestMedia(hashes: Set<String>) async -> SyncMediaRequestReport {
        guard let service = await prepareService() else { return SyncMediaRequestReport(unavailable: hashes) }
        return await service.requestMedia(hashes: hashes)
    }
    public func diagnosticsReport() async -> String? { await service?.diagnosticsReport() }
    public func retryIssue(id: UUID) async { await service?.retryIssue(id: id) }
    public func dismissIssue(id: UUID) async { await service?.dismissIssue(id: id) }
    public func restoreConflictCopy(forIssueID id: UUID) async throws {
        guard let service else { throw UserFacingError(title: "Sync Is Offline", message: "Reconnect to iCloud and try again.") }
        try await service.restoreConflictCopy(forIssueID: id)
    }
}
