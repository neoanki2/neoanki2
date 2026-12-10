import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCloudSync
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

/// The iOS "mobile-sync-recovery" fixture (`MobileSyncRecoveryUITestService` in
/// `Platforms/iOS/IOSPlatformServices.swift`), which lives in the app target. It
/// is repeated here step for step: one valid preserved deck copy and one copy
/// that cannot be verified, both restored through the real sync adapter.
private actor SyncRecoveryFixtureService: SyncService {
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
            pending = [SyncIssue(kind: .invalidRemoteChange, resourceID: "visual-fixture", summary: error.localizedDescription)]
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
    func diagnosticsReport() async -> String? { nil }
}

private final class NoSampleDeckMarkers: SampleDeckMarkerStoring, @unchecked Sendable {
    var sampleDeckID: UUID?
}

/// Sync part of `testSyncConflictRecoveryAndImportFailure`: Settings lists two
/// Sync Issues; restoring the unverifiable copy fails, restoring the valid one
/// adds the recovered deck beside the synced one, and Dismiss clears the rest.
@MainActor
@Test func iosSyncConflictRecoveryRestoresValidCopyAndDismissesTheRest() async throws {
    let root = TestTemporaryDirectory.url.appendingPathComponent("ios-sync-recovery-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
    let service = SyncRecoveryFixtureService(repository: repository)
    let model = LibraryFeatureModel(library: repository, syncService: service, sampleDeckMarkers: NoSampleDeckMarkers())
    await model.bootstrap(startSync: false)
    await service.start()
    await model.refreshSyncStatus()

    // Settings › Sync Issues (2).
    #expect(model.syncIssues.count == 2)
    let valid = try #require(model.syncIssues.first { $0.kind == .deckConflict })
    let invalid = try #require(model.syncIssues.first { $0.kind == .invalidRemoteChange })

    // Restoring the unverifiable copy fails (Could Not Restore Copy) and keeps both issues.
    await #expect(throws: (any Error).self) { try await model.restoreSyncConflict(id: invalid.id) }
    await model.refreshSyncStatus()
    #expect(model.syncIssues.count == 2)

    // Restoring the valid copy leaves one issue and adds the recovered deck.
    try await model.restoreSyncConflict(id: valid.id)
    #expect(model.syncIssues.map(\.id) == [invalid.id])
    await model.refresh()
    let names = model.decks.map(\.name)
    #expect(names.contains("Preserved reading deck (Recovered)"))
    #expect(names.contains("Synced reading deck"))

    // Dismiss clears the last issue: No Sync Issues.
    await model.dismissSyncIssue(id: invalid.id)
    #expect(model.syncIssues.isEmpty)
}
