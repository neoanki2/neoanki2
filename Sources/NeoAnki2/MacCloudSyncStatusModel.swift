import Foundation
import NeoAnkiApplication
import Observation
import OSLog

/// Settings observes the service's live status, including automatic retries.
/// The service has no status stream, so sample its actor-local state without
/// performing extra network operations.
@MainActor
@Observable
final class MacCloudSyncStatusModel {
    private static let logger = Logger(subsystem: "com.neoanki2.app", category: "CloudSyncStatus")
    private(set) var status: SyncStatus = .offline
    private(set) var issues: [SyncIssue] = []
    private(set) var mediaProgress: SyncMediaProgress = .none
    var isSyncAvailable: Bool { service != nil }
    @ObservationIgnored private var service: (any SyncService)?
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var changesMonitor: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    private let interval: Duration

    init(interval: Duration = .seconds(1)) {
        self.interval = interval
    }

    deinit { monitor?.cancel(); changesMonitor?.cancel() }

    @ObservationIgnored private var onLibraryChange: @MainActor () async -> Void = {}

    func observe(_ service: any SyncService, onLibraryChange: @escaping @MainActor () async -> Void = {}) async {
        stop()
        self.service = service
        self.onLibraryChange = onLibraryChange
        let expectedGeneration = generation
        let changes = await service.libraryChanges()
        guard expectedGeneration == generation else { return }
        changesMonitor = Task { [weak self] in
            for await _ in changes {
                guard !Task.isCancelled, self?.generation == expectedGeneration else { return }
                await onLibraryChange()
            }
        }
        let interval = interval
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                await self?.refresh()
                do { try await Task.sleep(for: interval) }
                catch { return }
            }
        }
    }

    func refresh() async {
        guard let service else { return }
        let expectedGeneration = generation
        let latest = await service.status()
        let latestIssues = await service.issues()
        let latestMedia = await service.mediaProgress()
        guard expectedGeneration == generation, !Task.isCancelled else { return }
        updateStatus(latest)
        if issues != latestIssues { issues = latestIssues }
        if mediaProgress != latestMedia { mediaProgress = latestMedia }
    }

    func diagnosticsReport() async -> String? { await service?.diagnosticsReport() }

    func retryIssue(id: UUID) async {
        guard let service else { return }
        await service.retryIssue(id: id)
        await refresh()
    }

    func dismissIssue(id: UUID) async {
        guard let service else { return }
        await service.dismissIssue(id: id)
        await refresh()
    }

    func restoreConflict(id: UUID) async throws {
        guard let service else {
            throw NeoAnkiApplication.UserFacingError(title: "Conflict Can’t Be Restored", message: "Turn on iCloud sync, then try again.")
        }
        try await service.restoreConflictCopy(forIssueID: id)
        await refresh()
        // The restored copy is a local commit; refresh visible projections now.
        await onLibraryChange()
    }

    func mediaAvailability(hashes: Set<String>) async -> [String: SyncMediaAvailability] {
        guard let service else { return Dictionary(uniqueKeysWithValues: hashes.map { ($0, .syncUnavailable) }) }
        return await service.mediaAvailability(hashes: hashes)
    }

    func requestMedia(hashes: Set<String>) async -> SyncMediaRequestReport {
        guard let service else { return SyncMediaRequestReport(unavailable: hashes) }
        let report = await service.requestMedia(hashes: hashes)
        await refresh()
        return report
    }

    func stop(status: SyncStatus = .offline) {
        generation += 1
        monitor?.cancel()
        monitor = nil
        changesMonitor?.cancel()
        changesMonitor = nil
        service = nil
        onLibraryChange = {}
        updateStatus(status)
        issues = []
        mediaProgress = .none
    }

    private func updateStatus(_ latest: SyncStatus) {
        guard status != latest else { return }
        status = latest
        // Only the status enum is logged, never library records or content.
        Self.logger.notice("Cloud sync status: \(String(describing: latest), privacy: .public)")
    }
}
