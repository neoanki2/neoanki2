import Foundation
import NeoAnkiApplication
import NeoAnkiCloudSync
import NeoAnkiCore
import NeoAnkiTestSupport
import Testing

private actor RecordingSyncService: SyncService {
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var foregroundChanges: [Bool] = []
    private(set) var mediaPriorities: [DeckScope?] = []
    private(set) var receivedScopes: [SyncRemoteScope] = []
    private(set) var backgroundRequests: [Bool] = []
    private let changes = SyncLibraryChanges()
    private let results: [SyncRemoteScope: SyncRemoteResult]

    init(results: [SyncRemoteScope: SyncRemoteResult] = [:]) { self.results = results }

    func start() async { starts += 1 }
    func stop() async { stops += 1 }
    func synchronize() async {}
    func status() async -> SyncStatus { .syncing }
    func issues() async -> [SyncIssue] { [] }
    func setForeground(_ foreground: Bool) async { foregroundChanges.append(foreground) }
    func prioritizeMedia(in scope: DeckScope?) async { mediaPriorities.append(scope) }
    func synchronizeInBackground(includeMedia: Bool) async -> Bool {
        backgroundRequests.append(includeMedia)
        return true
    }
    func needsBackgroundProcessing() async -> Bool { false }
    func receiveRemoteChanges(_ scope: SyncRemoteScope) async -> SyncRemoteResult {
        receivedScopes.append(scope)
        return results[scope] ?? .noData
    }
    func libraryChanges() async -> AsyncStream<Void> { await changes.stream() }
    func emitLibraryChange() async { await changes.publish() }
}

private struct PreparationFailed: Error {}

/// Builds services on request, optionally holding each build until released
/// so a test can act while a preparation is in flight.
private actor ServiceFactory {
    private(set) var built: [RecordingSyncService] = []
    private(set) var arrivals = 0
    private var holds: Bool
    private var fails: Bool
    private var held: [CheckedContinuation<Void, Never>] = []
    private let results: [SyncRemoteScope: SyncRemoteResult]

    init(holds: Bool = false, fails: Bool = false, results: [SyncRemoteScope: SyncRemoteResult] = [:]) {
        self.holds = holds
        self.fails = fails
        self.results = results
    }

    func make() async throws -> any SyncService {
        arrivals += 1
        if holds { await withCheckedContinuation { held.append($0) } }
        if fails { throw PreparationFailed() }
        let service = RecordingSyncService(results: results)
        built.append(service)
        return service
    }

    func release(holdingLater: Bool = false, failingLater: Bool = false) {
        holds = holdingLater
        fails = failingLater
        let waiting = held
        held = []
        for continuation in waiting { continuation.resume() }
    }

    func waitForArrivals(_ count: Int) async {
        while arrivals < count { await Task.yield() }
    }
}

private func coordinator(_ factory: ServiceFactory) -> LazySyncCoordinator {
    LazySyncCoordinator { try await factory.make() }
}

@Test func concurrentCallersShareOnePreparation() async throws {
    let factory = ServiceFactory(holds: true)
    let sync = coordinator(factory)
    let start = Task { await sync.start() }
    await factory.waitForArrivals(1)
    let background = Task { await sync.synchronizeInBackground(includeMedia: true) }
    let push = Task { await sync.receiveRemoteChanges(.learningTime) }
    await factory.release()
    await start.value
    #expect(await background.value)
    #expect(await push.value == .noData)
    #expect(await factory.arrivals == 1)
    let service = try #require(await factory.built.first)
    #expect(await service.starts == 1)
    #expect(await service.backgroundRequests == [true])
    #expect(await sync.status() == .syncing)
}

@Test func stopDuringPreparationDiscardsTheStaleService() async throws {
    let factory = ServiceFactory(holds: true)
    let sync = coordinator(factory)
    let start = Task { await sync.start() }
    await factory.waitForArrivals(1)
    await sync.stop()
    await factory.release()
    await start.value
    // The service built for the stopped session is never started or adopted.
    let stale = try #require(await factory.built.first)
    #expect(await stale.starts == 0)
    #expect(await sync.status() == .offline)
    #expect(await sync.needsBackgroundProcessing())

    await sync.start()
    #expect(await factory.arrivals == 2)
    let current = try #require(await factory.built.last)
    #expect(await current.starts == 1)
    #expect(await stale.starts == 0)
    #expect(await sync.status() == .syncing)
}

@Test func restartWhilePreviousPreparationIsHeldUsesOnlyTheNewSession() async throws {
    let factory = ServiceFactory(holds: true)
    let sync = coordinator(factory)
    let first = Task { await sync.start() }
    await factory.waitForArrivals(1)
    await sync.stop()
    let second = Task { await sync.start() }
    await factory.waitForArrivals(2)
    await factory.release()
    await first.value
    await second.value
    let built = await factory.built
    #expect(built.count == 2)
    var starts = 0
    for service in built { starts += await service.starts }
    #expect(starts == 1)
    #expect(await sync.status() == .syncing)
}

@Test func failedPreparationReportsAccountUnavailableUntilStopped() async {
    let factory = ServiceFactory(fails: true)
    let sync = coordinator(factory)
    await sync.start()
    #expect(await sync.status() == .accountUnavailable)
    #expect(await sync.synchronizeInBackground(includeMedia: false) == false)
    #expect(await sync.receiveRemoteChanges(.library) == .failed)
    // Each request retries rather than caching the failure.
    #expect(await factory.arrivals == 3)
    await sync.stop()
    #expect(await sync.status() == .offline)
}

@Test func foregroundAndMediaPriorityApplyToTheNextPreparedService() async throws {
    let factory = ServiceFactory()
    let sync = coordinator(factory)
    let deck = UUID()
    await sync.setForeground(true)
    await sync.prioritizeMedia(in: .deck(deck))
    #expect(await factory.arrivals == 0)
    await sync.start()
    let service = try #require(await factory.built.first)
    #expect(await service.foregroundChanges == [true])
    #expect(await service.mediaPriorities == [.deck(deck)])
    await sync.setForeground(false)
    #expect(await service.foregroundChanges == [true, false])

    await sync.stop()
    #expect(await service.stops == 1)
    await sync.start()
    let next = try #require(await factory.built.last)
    #expect(await next.foregroundChanges == [false])
    #expect(await next.mediaPriorities == [.deck(deck)])
}

@Test func readsNeverPrepareAService() async {
    let factory = ServiceFactory()
    let sync = coordinator(factory)
    await sync.synchronize()
    #expect(await sync.status() == .offline)
    #expect(await sync.issues().isEmpty)
    #expect(await sync.mediaProgress() == SyncMediaProgress.none)
    #expect(await sync.mediaAvailability(hashes: ["a"]) == ["a": .syncUnavailable])
    #expect(await sync.needsBackgroundProcessing())
    #expect(await sync.diagnosticsReport() == nil)
    await #expect(throws: UserFacingError.self) { try await sync.restoreConflictCopy(forIssueID: UUID()) }
    #expect(await factory.arrivals == 0)
}

@Test func coalescedPushesReadBothLibraryAndStatisticsZones() async throws {
    let factory = ServiceFactory(results: [.library: .noData, .statistics: .changed, .knownWords: .failed])
    let sync = coordinator(factory)
    #expect(await sync.receiveRemoteChanges(.library) == .changed)
    let service = try #require(await factory.built.first)
    #expect(Set(await service.receivedScopes.map(String.init(describing:))) == ["library", "statistics"])
    #expect(await sync.receiveRemoteChanges(.knownWords) == .failed)
    #expect(await service.receivedScopes.count == 3)
}

@Test func libraryChangesAreForwardedAcrossPreparation() async throws {
    let factory = ServiceFactory()
    let sync = coordinator(factory)
    // Observers subscribe at launch, before any service exists.
    let changes = await sync.libraryChanges()
    await sync.start()
    let service = try #require(await factory.built.first)
    await service.emitLibraryChange()
    var iterator = changes.makeAsyncIterator()
    #expect(await iterator.next() != nil)
}

@Test func productionCoordinatorWithoutCloudKitReportsUnavailableAndWritesNothing() async throws {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-lazy-sync-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let layout = LibraryStorageLayout.iOS(libraryDirectory: directory)
    let repository = try SQLiteLibraryRepository(databaseURL: layout.databaseURL)
    // The test process has no iCloud container entitlement.
    guard !CKSyncEngineTransport.isAvailable else { return }
    let sync = LazySyncCoordinator(repository: repository, layout: layout)
    await sync.start()
    #expect(await sync.status() == .accountUnavailable)
    for location in layout.restorePlan.syncStateDirectories {
        #expect(!FileManager.default.fileExists(atPath: location.path))
    }
}
