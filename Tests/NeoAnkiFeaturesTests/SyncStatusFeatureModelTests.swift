import Foundation
import NeoAnkiApplication
import NeoAnkiFeatures
import Observation
import Testing

/// The sync status model both shells share. Mac polling is covered by
/// `MacCloudSyncStatusModelTests`; these cover the refresh-point configuration
/// the iOS library model uses.
private actor ScriptedSyncService: SyncService {
    private var value: SyncStatus = .offline
    private var observers: [AsyncStream<Void>.Continuation] = []
    private(set) var restored: [UUID] = []

    func libraryChanges() async -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observers.append(continuation)
        return stream
    }
    func commitIncomingChanges() { for observer in observers { observer.yield(()) } }
    func start() async {}
    func synchronize() async {}
    func stop() async {}
    func status() async -> SyncStatus { value }
    func issues() async -> [SyncIssue] { [] }
    func setStatus(_ status: SyncStatus) { value = status }
    func restoreConflictCopy(forIssueID id: UUID) async throws { restored.append(id) }
}

@MainActor @Observable
private final class Probe {
    var events: [String] = []
}

@MainActor
private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
    for _ in 0..<2_000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
    #expect(condition())
}

@MainActor
@Suite struct SyncStatusFeatureModelTests {
    @Test func withoutPollingALibraryChangeRefreshesTheLibraryThenTheStatus() async throws {
        let service = ScriptedSyncService()
        let model = SyncStatusFeatureModel(service: service, pollingInterval: nil)
        let probe = Probe()
        model.onLibraryChange = { probe.events.append("library:\(model.status == .syncing)") }
        #expect(model.isSyncAvailable)
        await model.observeChanges()
        #expect(model.isObservingChanges)

        await service.setStatus(.syncing)
        await service.commitIncomingChanges()
        try await waitUntil { model.status == .syncing }
        #expect(probe.events == ["library:false"], "The library refresh runs before the status sample")
    }

    @Test func pausingChangeObservationKeepsSamplingTheService() async throws {
        let service = ScriptedSyncService()
        let model = SyncStatusFeatureModel(service: service, pollingInterval: nil)
        let probe = Probe()
        model.onLibraryChange = { probe.events.append("library") }
        await model.observeChanges()
        model.stopObservingChanges()
        #expect(!model.isObservingChanges)
        await service.commitIncomingChanges()

        let current = SyncStatus.current(lastSync: Date(timeIntervalSince1970: 100))
        await service.setStatus(current)
        await model.refresh()
        #expect(model.status == current)
        #expect(probe.events.isEmpty)
    }

    @Test func restoringAConflictRefreshesTheLibraryAndDetachedRestoreFails() async throws {
        let service = ScriptedSyncService()
        let model = SyncStatusFeatureModel(service: service, pollingInterval: nil)
        let probe = Probe()
        model.onLibraryChange = { probe.events.append("library") }
        let issue = UUID()
        try await model.restoreConflict(id: issue)
        #expect(await service.restored == [issue])
        #expect(probe.events == ["library"])

        model.stop(status: .accountUnavailable)
        #expect(model.status == .accountUnavailable)
        #expect(!model.isSyncAvailable)
        await #expect(throws: UserFacingError.self) { try await model.restoreConflict(id: issue) }
        #expect(await model.mediaAvailability(hashes: ["h"]) == ["h": .syncUnavailable])
    }

    @Test func statusChangesAreReportedOnce() async {
        let service = ScriptedSyncService()
        var reported: [SyncStatus] = []
        let model = SyncStatusFeatureModel(service: service, pollingInterval: nil) { reported.append($0) }
        await service.setStatus(.syncing)
        await model.refresh()
        await model.refresh()
        #expect(reported == [.syncing])
    }
}
