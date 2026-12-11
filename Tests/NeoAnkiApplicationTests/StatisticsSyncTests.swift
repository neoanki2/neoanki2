import CloudKit
import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import Testing

@testable import NeoAnkiCloudSync

private enum StatisticsSyncFailure: Error { case offline }
private actor StatisticsTransport: CloudSyncTransport {
    var incoming: [SyncRecordEnvelope] = [], sent: [SyncRecordEnvelope] = []
    var failing = false
    var rateLimited = false
    private(set) var fetchCount = 0
    func start() async throws {}
    func stop() async {}
    func enqueue(_ records: [SyncRecordEnvelope]) async throws {
        if failing { throw StatisticsSyncFailure.offline }
        sent += records
    }
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] {
        fetchCount += 1
        if rateLimited {
            throw NSError(domain: CKErrorDomain, code: CKError.Code.serviceUnavailable.rawValue,
                userInfo: [CKErrorRetryAfterKey: 60.0])
        }
        let rows = incoming
        incoming = []
        return rows
    }
    func receive(_ rows: [SyncRecordEnvelope]) { incoming += rows }
    func setFailing(_ value: Bool) { failing = value }
    func rateLimitFetches() { rateLimited = true }
    func sentRecords() -> [SyncRecordEnvelope] { sent }
}

private actor PagedStatisticsTransport: StagedZoneTransport {
    let fetcher: LibraryZoneChangeFetcher
    let records: [SyncRecordEnvelope]
    private var failAfterSecondPage = true
    private(set) var sent: [SyncRecordEnvelope] = []

    init(metadata: SyncMetadataStore, records: [SyncRecordEnvelope]) {
        fetcher = LibraryZoneChangeFetcher(metadataStore: metadata)
        self.records = records
    }

    func start() async throws {}
    func stop() async {}
    func enqueue(_ records: [SyncRecordEnvelope]) async throws { sent += records }
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] {
        Issue.record("Statistics sync should consume each staged page before fetching the next")
        return []
    }

    func fetchStagedZoneChanges(didStagePage: @escaping @Sendable () async throws -> Void) async throws {
        _ = try await fetcher.fetch(collectRecords: false, didStagePage: didStagePage) { token in
            try await self.page(after: token)
        }
    }

    private func page(after token: Data?) throws -> LibraryZoneChangeFetcher.Page {
        let next = Int(token?.first ?? 0)
        if next == 2, failAfterSecondPage {
            failAfterSecondPage = false
            throw StatisticsSyncFailure.offline
        }
        let page = next < records.count ? [records[next]] : []
        return LibraryZoneChangeFetcher.Page(records: page, token: Data([UInt8(next + page.count)]),
                                             moreComing: next + page.count < records.count)
    }
}

@Test func throttledStatisticsBacksOffWithoutHoldingLibraryRequests() async throws {
    let (library, folder) = try await statisticsSyncFixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let mainTransport = StatisticsTransport()
    let statisticsTransport = StatisticsTransport()
    await statisticsTransport.rateLimitFetches()
    let service = OfflineFirstSyncService(repository: library, adapter: SQLiteLibrarySyncAdapter(repository: library),
        transport: mainTransport, metadataStore: SyncMetadataStore(directory: folder.appendingPathComponent("main")),
        statistics: StatisticsSyncService(repository: library, transport: statisticsTransport,
            metadataStore: SyncMetadataStore(directory: folder.appendingPathComponent("statistics"))),
        recoveryPollInterval: .seconds(3_600), backupURL: { folder.appendingPathComponent("backup.sqlite") })

    _ = await service.receiveRemoteChanges(.statistics)
    await service.synchronizeAndWait()
    // The statistics zone waits for its own deadline; the library does not.
    #expect(await statisticsTransport.fetchCount == 1)
    #expect(await mainTransport.fetchCount >= 1)
    if case .waitingForCloud = await service.status() {
        Issue.record("An activity-zone throttle must not hold the library")
    }
    await service.stop()
}

private func statisticsSyncFixture() async throws -> (SQLiteLibraryRepository, URL) {
    let folder = TestTemporaryDirectory.url.appendingPathComponent("statistics-sync-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let library = try SQLiteLibraryRepository(databaseURL: folder.appendingPathComponent("library.sqlite"))
    try await library.bootstrap()
    return (library, folder)
}

@Test func coldBackgroundSyncTransfersLibraryChangesAndReviews() async throws {
    let (source, sourceFolder) = try await statisticsSyncFixture()
    let (destination, destinationFolder) = try await statisticsSyncFixture()
    defer {
        try? FileManager.default.removeItem(at: sourceFolder)
        try? FileManager.default.removeItem(at: destinationFolder)
    }
    let now = Date.now
    let deck = try await source.createDeck(Deck(name: "Background study"))
    let item = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Question")),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
    ], deckID: deck.id)
    _ = try await source.createItem(item, asOf: now)
    let card = try #require(try await source.cards().first { $0.itemID == item.id })
    let review = try await source.submitReview(cardID: card.id, rating: .good, asOf: now, durationMilliseconds: 800)
    let mainTransport = StatisticsTransport()
    let statisticsTransport = StatisticsTransport()

    func service(for library: SQLiteLibraryRepository, in folder: URL) -> OfflineFirstSyncService {
        OfflineFirstSyncService(repository: library, adapter: SQLiteLibrarySyncAdapter(repository: library),
            transport: mainTransport, metadataStore: SyncMetadataStore(directory: folder.appendingPathComponent("main")),
            statistics: StatisticsSyncService(repository: library, transport: statisticsTransport,
                metadataStore: SyncMetadataStore(directory: folder.appendingPathComponent("statistics"))),
            backupURL: { folder.appendingPathComponent("backup.sqlite") })
    }

    let sender = service(for: source, in: sourceFolder)
    await sender.setForeground(false)
    #expect(await sender.synchronizeInBackground(includeMedia: false))
    let reviewEventID = "review:" + review.reviewLogID.uuidString
    let libraryRecords = await mainTransport.sentRecords()
    let statisticsRecords = await statisticsTransport.sentRecords()
    #expect(libraryRecords.contains { $0.resourceKind == "review" && $0.id == review.reviewLogID.uuidString })
    #expect(statisticsRecords.contains { $0.id == reviewEventID })
    await sender.stop()

    await mainTransport.receive(libraryRecords)
    await statisticsTransport.receive(statisticsRecords)
    let receiver = service(for: destination, in: destinationFolder)
    await receiver.setForeground(false)
    #expect(await receiver.synchronizeInBackground(includeMedia: false))
    #expect(try await destination.deck(id: deck.id).name == deck.name)
    #expect(try await destination.reviewLog(id: review.reviewLogID).rating == .good)
    #expect(try await destination.statisticsSource().events.contains { $0.id == reviewEventID })
    await receiver.stop()
}

@Test func statisticsSyncSurvivesRestartAndDuplicateDelivery() async throws {
    let (library, folder) = try await statisticsSyncFixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let card = UUID()
    let now = Date.now
    let log = ReviewLog(
        cardID: card, reviewedAt: now, rating: .good, elapsedDays: 2, scheduledDays: 2, phaseBefore: .review,
        durationMs: 1000)
    let event = StatisticsEvent(
        id: "review:" + log.id.uuidString, kind: "review", occurredAt: now, cardID: card, log: log)
    try await library.recordStatisticsEvents([event])
    let transport = StatisticsTransport()
    let metadata = SyncMetadataStore(directory: folder.appendingPathComponent("sync"))
    await transport.setFailing(true)
    let first = StatisticsSyncService(repository: library, transport: transport, metadataStore: metadata)
    await #expect(throws: StatisticsSyncFailure.self) { try await first.synchronize() }
    #expect(try await metadata.load().outboundCursor == 0)
    await first.stop()
    await transport.setFailing(false)
    let recovered = StatisticsSyncService(repository: library, transport: transport, metadataStore: metadata)
    try await recovered.synchronize()
    let records = await transport.sentRecords()
    await transport.receive(records + records)
    try await recovered.synchronize()
    #expect(try await library.statisticsSource().events.filter { $0.id == event.id }.count == 1)
    #expect(try await metadata.load().pendingOutbound?.isEmpty == true)
}
@Test func statisticsSyncAcceptsUndoBeforeReviewWithoutContent() async throws {
    let (library, folder) = try await statisticsSyncFixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let card = UUID()
    let now = Date.now
    let log = ReviewLog(
        cardID: card, reviewedAt: now, rating: .again, elapsedDays: 2, scheduledDays: 2, phaseBefore: .review,
        durationMs: 1000)
    let events = [
        StatisticsEvent(
            id: "undo:" + log.id.uuidString, kind: "undo", occurredAt: now, cardID: card, templateID: log.id),
        StatisticsEvent(
            id: "review:" + log.id.uuidString, kind: "review", occurredAt: now, cardID: card, log: log),
    ]
    let envelopes = try events.map {
        SyncRecordEnvelope(
            id: $0.id, resourceKind: "statistics", revision: 1, deviceID: "other", order: 0,
            isTombstone: false, payload: try JSONEncoder().encode($0))
    }
    let transport = StatisticsTransport()
    await transport.receive(envelopes)
    let sync = StatisticsSyncService(
        repository: library, transport: transport,
        metadataStore: SyncMetadataStore(directory: folder.appendingPathComponent("sync")))
    try await sync.synchronize()
    let s = StatisticsEngine.snapshot(
        source: try await library.statisticsSource(), query: .init(), now: now.addingTimeInterval(1))
    #expect(s.reviewCount == 0)
    #expect(await transport.sentRecords().isEmpty)
}

@Test func statisticsSyncSkipsKnownPagesAndSendsNewReviewContext() async throws {
    let (library, folder) = try await statisticsSyncFixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let card = UUID()
    let now = Date.now
    let reviews = (0...500).map { _ in
        let log = ReviewLog(
            cardID: card, reviewedAt: now, rating: .good, elapsedDays: 2, scheduledDays: 2, phaseBefore: .review,
            durationMs: 1000)
        return StatisticsEvent(
            id: "review:" + log.id.uuidString, kind: "review", occurredAt: now, cardID: card, log: log)
    }
    var enriched = try #require(reviews.last)
    enriched.sessionID = UUID()
    enriched.answerMilliseconds = 700
    try await library.recordStatisticsEvents(Array(reviews.dropLast()) + [enriched])

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted]
    let envelopes = try reviews.map {
        SyncRecordEnvelope(
            id: $0.id, resourceKind: "statistics", revision: 1, deviceID: "other", order: 0,
            isTombstone: false, payload: try encoder.encode($0))
    }
    let transport = StatisticsTransport()
    await transport.receive(envelopes)
    let metadata = SyncMetadataStore(statisticsDirectory: folder.appendingPathComponent("stats-sync"))
    let sync = StatisticsSyncService(repository: library, transport: transport, metadataStore: metadata)
    try await sync.synchronize()

    let sent = await transport.sentRecords()
    #expect(sent.map(\.id) == [enriched.id])
    let payload = try #require(sent.last?.payload)
    #expect(try JSONDecoder().decode(StatisticsEvent.self, from: payload) == enriched)
    let last = try #require(try await library.statisticsEvents(after: 0, limit: 1_000).last)
    #expect(try await metadata.load().outboundCursor == last.sequence)
}

@Test func statisticsSyncDropsRetryOnceTheServerSuppliesTheSameReview() async throws {
    let (library, folder) = try await statisticsSyncFixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let card = UUID()
    let now = Date.now
    let log = ReviewLog(
        cardID: card, reviewedAt: now, rating: .good, elapsedDays: 2, scheduledDays: 2, phaseBefore: .review,
        durationMs: 1000)
    let event = StatisticsEvent(
        id: "review:" + log.id.uuidString, kind: "review", occurredAt: now, cardID: card, log: log)
    try await library.recordStatisticsEvents([event])
    let transport = StatisticsTransport()
    let directory = folder.appendingPathComponent("stats-sync")
    let metadata = SyncMetadataStore(statisticsDirectory: directory)
    let sync = StatisticsSyncService(repository: library, transport: transport, metadataStore: metadata)
    await transport.setFailing(true)
    await #expect(throws: StatisticsSyncFailure.self) { try await sync.synchronize() }
    let queued = try #require(try await metadata.load().pendingOutbound?.first)
    await sync.stop()

    await transport.setFailing(false)
    await transport.receive([queued])
    let reopenedMetadata = SyncMetadataStore(statisticsDirectory: directory)
    let restarted = StatisticsSyncService(repository: library, transport: transport, metadataStore: reopenedMetadata)
    try await restarted.synchronize()

    #expect(await transport.sentRecords().isEmpty)
    let checkpoint = try await reopenedMetadata.load()
    #expect(checkpoint.pendingOutbound?.isEmpty == true)
    #expect(checkpoint.outboundCursor == queued.order)
}

@Test func statisticsSyncAppliesEachReceivedPageAndResumesFromItsDurableToken() async throws {
    let (library, folder) = try await statisticsSyncFixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let card = UUID()
    let records = try (1...3).map { number in
        let event = StatisticsEvent(id: "created:\(UUID())", kind: "created", occurredAt: .now, cardID: card)
        return SyncRecordEnvelope(id: event.id, resourceKind: "statistics", revision: 1, deviceID: "other",
            order: Int64(number), isTombstone: false, payload: try JSONEncoder().encode(event))
    }
    let directory = folder.appendingPathComponent("stats-sync")
    let metadata = SyncMetadataStore(statisticsDirectory: directory)
    let transport = PagedStatisticsTransport(metadata: metadata, records: records)
    let sync = StatisticsSyncService(repository: library, transport: transport, metadataStore: metadata)

    await #expect(throws: StatisticsSyncFailure.self) { try await sync.synchronize() }
    let checkpoint = try await SyncMetadataStore(statisticsDirectory: directory).load()
    #expect(checkpoint.libraryZoneChangeToken == Data([2]))
    #expect(checkpoint.stagedInbound.isEmpty)
    #expect(try await library.statisticsEvents(after: 0, limit: 3).map(\.event.id) == records.prefix(2).map(\.id))

    #expect(try await sync.synchronize())
    #expect(try await library.statisticsEvents(after: 0, limit: 3).map(\.event.id) == records.map(\.id))
    #expect(await transport.sent.isEmpty)
}

@Test func statisticsMetadataMigratesLegacyCheckpointAndKeepsHistoryOutOfIt() async throws {
    let (_, folder) = try await statisticsSyncFixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let directory = folder.appendingPathComponent("stats-sync")
    let records = (1...1_000).map { number in
        SyncRecordEnvelope(id: "review:\(number)", resourceKind: "statistics", revision: 1, deviceID: "original",
            order: Int64(number), isTombstone: false, payload: Data(repeating: 1, count: 512))
    }
    let staged = try #require(records.first)
    let pending = try #require(records.last)
    let checkpoint = SyncMetadata(libraryZoneChangeToken: Data([3]), deviceID: "original", outboundCursor: 999,
        stagedInbound: [staged], pendingOutbound: [pending],
        serverBaseline: Dictionary(uniqueKeysWithValues: records.dropLast().map { ($0.syncKey, $0) }))
    try SyncMetadataStore.writeLegacyPropertyList(checkpoint, in: directory)

    let indexed = SyncMetadataStore(statisticsDirectory: directory)
    let migrated = try await indexed.load()
    #expect(migrated.libraryZoneChangeToken == checkpoint.libraryZoneChangeToken)
    #expect(migrated.deviceID == checkpoint.deviceID)
    #expect(migrated.outboundCursor == checkpoint.outboundCursor)
    #expect(migrated.stagedInbound == [staged])
    #expect(migrated.pendingOutbound == [pending])
    #expect(migrated.serverBaseline == nil)
    #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("cloud-sync-metadata.plist").path))
    #expect(try await indexed.baseline(for: [staged.syncKey, pending.syncKey]) == [staged.syncKey: staged])

    try await indexed.finishStatisticsUpload([pending], through: 1_000)
    let reopened = SyncMetadataStore(statisticsDirectory: directory)
    #expect(try await reopened.baseline(for: [staged.syncKey, pending.syncKey]) == [
        staged.syncKey: staged, pending.syncKey: pending,
    ])
    let saved = try await reopened.load()
    #expect(saved.outboundCursor == 1_000)
    #expect(saved.pendingOutbound == [])
    #expect(saved.stagedInbound == [staged])
    #expect(saved.serverBaseline == nil)
}

@Test func failedStatisticsMetadataMigrationKeepsTheLegacyFileForRetry() async throws {
    let (_, directory) = try await statisticsSyncFixture()
    defer { try? FileManager.default.removeItem(at: directory) }
    let legacyURL = directory.appendingPathComponent("cloud-sync-metadata.plist")
    let invalid = Data("invalid plist".utf8)
    try invalid.write(to: legacyURL)
    let indexed = SyncMetadataStore(statisticsDirectory: directory)
    await #expect(throws: DecodingError.self) { try await indexed.load() }
    #expect(try Data(contentsOf: legacyURL) == invalid)

    try PropertyListEncoder().encode(SyncMetadata(outboundCursor: 92)).write(to: legacyURL, options: .atomic)
    #expect(try await indexed.load().outboundCursor == 92)
}

@Test func statisticsUsesAnIndependentPrivateZone() {
    #expect(CKSyncEngineTransport.statisticsZoneName != CKSyncEngineTransport.zoneName)
    #expect(CKSyncEngineTransport.statisticsZoneName != CKSyncEngineTransport.learningTimeZoneName)
}

@Test func statisticsFailureDoesNotPreventIndependentLearningTimeSync() async throws {
    let (library, folder) = try await statisticsSyncFixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let now = Date.now
    let card = UUID()
    let review = ReviewLog(
        cardID: card, reviewedAt: now, rating: .good, elapsedDays: 2, scheduledDays: 2, phaseBefore: .review,
        durationMs: 1000)
    try await library.recordStatisticsEvents([
        .init(
            id: "review:" + review.id.uuidString, kind: "review", occurredAt: now, cardID: card, log: review)
    ])
    let segment = LearningTimeSegment(
        sessionID: UUID(), deviceID: UUID(), sourceLibraryID: try await library.libraryID(), itemID: UUID(),
        cardID: card, startedAt: now.addingTimeInterval(-10), endedAt: now, durationMilliseconds: 10000)
    try await library.recordLearningTime([segment])
    let statisticsTransport = StatisticsTransport()
    let timeTransport = StatisticsTransport()
    let mainTransport = StatisticsTransport()
    await statisticsTransport.setFailing(true)
    let service = OfflineFirstSyncService(
        repository: library, adapter: SQLiteLibrarySyncAdapter(repository: library), transport: mainTransport,
        metadataStore: SyncMetadataStore(directory: folder.appendingPathComponent("main-sync")),
        learningTime: LearningTimeSyncService(
            repository: library, transport: timeTransport,
            metadataStore: SyncMetadataStore(directory: folder.appendingPathComponent("time-sync"))),
        statistics: StatisticsSyncService(
            repository: library, transport: statisticsTransport,
            metadataStore: SyncMetadataStore(directory: folder.appendingPathComponent("stats-sync"))),
        backupURL: { folder.appendingPathComponent("backup.sqlite") })
    await service.setForeground(false)
    #expect(await service.synchronizeInBackground(includeMedia: false) == false)
    #expect(await timeTransport.sentRecords().contains { $0.id == segment.id.uuidString })
    await service.stop()
}

@Test func statisticsCheckpointStaysSmallAsAcknowledgedHistoryGrows() async throws {
    let (_, folder) = try await statisticsSyncFixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = SyncMetadataStore(statisticsDirectory: folder.appendingPathComponent("stats-sync"))
    let records = (1...5_000).map { n in
        SyncRecordEnvelope(id: "review:\(n)", resourceKind: "statistics", revision: 1, deviceID: "d",
            order: Int64(n), isTombstone: false, payload: Data(repeating: 1, count: 512))
    }
    for page in stride(from: 0, to: records.count, by: 500) {
        try await store.finishStatisticsUpload(Array(records[page..<page + 500]), through: Int64(page + 500))
    }
    let checkpoint = try await store.load()
    // The acknowledged history lives in the indexed table, not the rewritten checkpoint.
    #expect(checkpoint.serverBaseline == nil)
    #expect(try PropertyListEncoder().encode(checkpoint).count < 4_096)
    #expect(try await store.baseline(for: [records[0].syncKey, records[4_999].syncKey]).count == 2)
}
