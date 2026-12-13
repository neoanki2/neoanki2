import Foundation
import NeoAnkiApplication
import Observation

/// The sync status, issues, and attachment progress both shells show, plus
/// the issue and media-recovery actions that act on them.
///
/// `SyncService` has no status stream, so the model samples the service's
/// actor-local state. Configure `pollingInterval` to observe automatic retries
/// continuously (the Mac Settings pane); without polling, the status refreshes
/// after each committed library change and after every action (iOS, which also
/// refreshes at its own lifecycle points). Sampling never performs network
/// operations. Words and symbols for a status come from `SyncStatusPresentation`.
@MainActor @Observable
public final class SyncStatusFeatureModel {
    public private(set) var status: SyncStatus = .offline
    public private(set) var issues: [SyncIssue] = []
    public private(set) var mediaProgress: SyncMediaProgress = .none
    public var isSyncAvailable: Bool { service != nil }
    public var isObservingChanges: Bool { changesMonitor != nil }

    /// Refreshes the shell's read models after sync committed library changes,
    /// and after a conflict copy is restored locally.
    @ObservationIgnored public var onLibraryChange: @MainActor () async -> Void = {}
    @ObservationIgnored private var service: (any SyncService)?
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var changesMonitor: Task<Void, Never>?
    /// Changes whenever the service is replaced or detached, so a sample from
    /// an obsolete service never reaches the screen.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var changesGeneration = 0
    @ObservationIgnored private let pollingInterval: Duration?
    @ObservationIgnored private let onStatusChange: @MainActor (SyncStatus) -> Void

    /// - Parameters:
    ///   - service: The service to sample. Attach one later with `observe`.
    ///   - pollingInterval: Sampling cadence while observing, or `nil` to
    ///     refresh only after library changes and actions.
    ///   - onStatusChange: Runs when the published status changes, for
    ///     content-free diagnostics logging.
    public init(service: (any SyncService)? = nil, pollingInterval: Duration?,
                onStatusChange: @escaping @MainActor (SyncStatus) -> Void = { _ in }) {
        self.service = service
        self.pollingInterval = pollingInterval
        self.onStatusChange = onStatusChange
    }

    deinit { monitor?.cancel(); changesMonitor?.cancel() }

    /// Replaces the observed service: stops the previous one's updates, then
    /// observes the new service's library changes and, if configured, polls it.
    public func observe(_ service: any SyncService, onLibraryChange: @escaping @MainActor () async -> Void = {}) async {
        stop()
        self.service = service
        self.onLibraryChange = onLibraryChange
        let expectedGeneration = generation
        await observeChanges()
        guard expectedGeneration == generation, let pollingInterval else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                await self?.refresh()
                do { try await Task.sleep(for: pollingInterval) }
                catch { return }
            }
        }
    }

    /// Observes the current service's committed library changes, replacing
    /// any previous observation. Each change runs `onLibraryChange`; without
    /// polling it also refreshes the status.
    public func observeChanges() async {
        stopObservingChanges()
        guard let service else { return }
        let expected = (generation, changesGeneration)
        let changes = await service.libraryChanges()
        guard expected == (generation, changesGeneration) else { return }
        let refreshesStatus = pollingInterval == nil
        changesMonitor = Task { [weak self] in
            for await _ in changes {
                guard !Task.isCancelled, let self, expected == (generation, changesGeneration) else { return }
                await onLibraryChange()
                if refreshesStatus { await refresh() }
            }
        }
    }

    /// Stops observing library changes but keeps sampling the service, so a
    /// paused service can still report its state.
    public func stopObservingChanges() {
        changesGeneration += 1
        changesMonitor?.cancel()
        changesMonitor = nil
    }

    public func refresh() async {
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

    public func diagnosticsReport() async -> String? { await service?.diagnosticsReport() }

    public func retryIssue(id: UUID) async {
        guard let service else { return }
        await service.retryIssue(id: id)
        await refresh()
    }

    public func dismissIssue(id: UUID) async {
        guard let service else { return }
        await service.dismissIssue(id: id)
        await refresh()
    }

    public func restoreConflict(id: UUID) async throws {
        guard let service else {
            throw UserFacingError(title: "Conflict Can’t Be Restored", message: "Turn on iCloud sync, then try again.")
        }
        try await service.restoreConflictCopy(forIssueID: id)
        await refresh()
        // The restored copy is a local commit; refresh visible projections now.
        await onLibraryChange()
    }

    public func mediaAvailability(hashes: Set<String>) async -> [String: SyncMediaAvailability] {
        guard let service else { return Dictionary(uniqueKeysWithValues: hashes.map { ($0, .syncUnavailable) }) }
        return await service.mediaAvailability(hashes: hashes)
    }

    public func requestMedia(hashes: Set<String>) async -> SyncMediaRequestReport {
        guard let service else { return SyncMediaRequestReport(unavailable: hashes) }
        let report = await service.requestMedia(hashes: hashes)
        await refresh()
        return report
    }

    /// Detaches the service and shows `status` until another is observed.
    public func stop(status: SyncStatus = .offline) {
        generation += 1
        monitor?.cancel()
        monitor = nil
        stopObservingChanges()
        service = nil
        onLibraryChange = {}
        updateStatus(status)
        issues = []
        mediaProgress = .none
    }

    private func updateStatus(_ latest: SyncStatus) {
        guard status != latest else { return }
        status = latest
        onStatusChange(latest)
    }
}
