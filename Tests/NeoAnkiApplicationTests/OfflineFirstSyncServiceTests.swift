import CloudKit
import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
@testable import NeoAnkiCloudSync
import NeoAnkiCore
import os
import Testing

private actor ChangeRepositoryStub: LibraryChangePersisting {
    let values: [LibraryChange]
    init(values: [LibraryChange]) { self.values = values }
    func currentChangeCursor() async throws -> Int64 { values.last?.cursor ?? 0 }
    func changes(after cursor: Int64, limit: Int) async throws -> [LibraryChange] {
        Array(values.filter { $0.cursor > cursor }.prefix(limit))
    }
    func createBackup(at destination: URL) async throws {
        try Data("backup".utf8).write(to: destination)
    }
}

private actor SyncAdapterStub: LibrarySyncAdapter {
    private var initialMergeCalls = 0
    private var applyCalls = 0
    private var failsNextMerge: Bool
    private var mergedIDs: Set<String> = []
    init(failsNextMerge: Bool = false) { self.failsNextMerge = failsNextMerge }
    func encode(changes: [LibraryChange], deviceID: String) async throws -> [SyncRecordEnvelope] {
        changes.map {
            SyncRecordEnvelope(
                id: $0.resourceID,
                resourceKind: $0.resourceType,
                revision: $0.revision,
                deviceID: deviceID,
                order: $0.cursor,
                isTombstone: $0.isTombstone,
                payload: Data()
            )
        }
    }
    func applyRemote(_ records: [SyncRecordEnvelope], origin: LibraryChangeOrigin) async throws {
        applyCalls += 1
    }
    func initialMerge(remote: [SyncRecordEnvelope], deviceID: String) async throws -> [SyncRecordEnvelope] {
        initialMergeCalls += 1
        mergedIDs = Set(remote.map(\.id))
        if failsNextMerge {
            failsNextMerge = false
            throw NSError(domain: "SyncRecoveryTest", code: 1)
        }
        return remote
    }
    func counts() -> (initial: Int, apply: Int) { (initialMergeCalls, applyCalls) }
    func lastMergedIDs() -> Set<String> { mergedIDs }
}

private actor TransportStub: CloudSyncTransport {
    var sent: [SyncRecordEnvelope] = []
    var received: [SyncRecordEnvelope]
    init(received: [SyncRecordEnvelope] = []) { self.received = received }
    func start() async throws {}
    func stop() async {}
    func enqueue(_ records: [SyncRecordEnvelope]) async throws { sent.append(contentsOf: records) }
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] { received }
    func sentCount() -> Int { sent.count }
    func receive(_ records: [SyncRecordEnvelope]) { received = records }
}

private actor FailingTransportStub: CloudSyncTransport {
    enum FailurePoint { case start, fetch }
    let failurePoint: FailurePoint
    private var sent: [SyncRecordEnvelope] = []
    init(_ failurePoint: FailurePoint) { self.failurePoint = failurePoint }
    func start() async throws {
        if failurePoint == .start {
            throw NSError(domain: CKErrorDomain, code: CKError.Code.notAuthenticated.rawValue)
        }
    }
    func stop() async {}
    func enqueue(_ records: [SyncRecordEnvelope]) async throws { sent.append(contentsOf: records) }
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] {
        if failurePoint == .fetch {
            throw NSError(domain: CKErrorDomain, code: CKError.Code.networkUnavailable.rawValue)
        }
        return []
    }
    func sentCount() -> Int { sent.count }
}

private actor SuspendedUploadTransport: CloudSyncTransport {
    private var entered = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var release: CheckedContinuation<Void, Never>?
    var calls = 0
    func start() async throws {}
    func stop() async {}
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] { [] }
    func enqueue(_ records: [SyncRecordEnvelope]) async throws {
        calls += 1
        await withCheckedContinuation { continuation in
            release = continuation
            entered = true
            for waiter in waiters { waiter.resume() }
            waiters = []
        }
    }
    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func finish() { release?.resume(); release = nil }
}

/// Models the observed CloudKit 1/2005 "Client went away" failure: another
/// request on the same client fails until stop/start replaces that client.
private actor InvalidatedClientTransport: CloudSyncTransport {
    let failDuringSend: Bool
    private var stopObserver: CheckedContinuation<Void, Never>?
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var sent: [SyncRecordEnvelope] = []

    init(failDuringSend: Bool) { self.failDuringSend = failDuringSend }
    func start() async throws { starts += 1 }
    func stop() async {
        stops += 1
        stopObserver?.resume()
        stopObserver = nil
    }

    private var clientInvalidated: NSError {
        NSError(domain: CKErrorDomain, code: CKError.Code.internalError.rawValue,
                userInfo: [NSLocalizedDescriptionKey: "Client went away before operation could be validated; failing"])
    }

    // The chosen operation reports the invalidation. Its concurrent peer
    // belongs to the same client and must wait for that client to be stopped.
    private func waitForInvalidatedClientToStop() async throws -> Never {
        if stops == 0 {
            await withCheckedContinuation { stopObserver = $0 }
        }
        throw CancellationError()
    }

    func enqueue(_ records: [SyncRecordEnvelope]) async throws {
        if starts == 1 {
            if failDuringSend { throw clientInvalidated }
            try await waitForInvalidatedClientToStop()
        }
        sent += records
    }

    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] {
        if starts == 1 {
            if !failDuringSend { throw clientInvalidated }
            try await waitForInvalidatedClientToStop()
        }
        return []
    }
}

private actor SuspendedFetchTransport: CloudSyncTransport {
    private var entered = false
    private var observer: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?
    private(set) var fetches = 0
    func start() async throws {}
    func stop() async {}
    func enqueue(_ records: [SyncRecordEnvelope]) async throws {}
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] {
        fetches += 1
        if fetches == 1 {
            await withCheckedContinuation { continuation in
                release = continuation
                entered = true
                observer?.resume(); observer = nil
            }
        }
        return []
    }
    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { observer = $0 }
    }
    func finish() { release?.resume(); release = nil }
}

private actor ThrottledTransport: CloudSyncTransport {
    private(set) var fetches = 0
    func start() async throws {}
    func stop() async {}
    func enqueue(_ records: [SyncRecordEnvelope]) async throws {}
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] {
        fetches += 1
        throw NSError(domain: CKErrorDomain, code: CKError.Code.requestRateLimited.rawValue,
            userInfo: [CKErrorRetryAfterKey: 60.0])
    }
}

private actor ThrottledUploadTransport: CloudSyncTransport {
    private var incoming: [SyncRecordEnvelope] = []
    private(set) var uploadAttempts = 0

    func start() async throws {}
    func stop() async {}
    func enqueue(_ records: [SyncRecordEnvelope]) async throws {
        uploadAttempts += 1
        throw NSError(domain: CKErrorDomain, code: CKError.Code.serviceUnavailable.rawValue,
            userInfo: [CKErrorRetryAfterKey: 30.0])
    }

    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] { incoming }
    func receive(_ record: SyncRecordEnvelope) { incoming = [record] }
}

private actor ThrottledConfirmationTransport: IncrementalLibraryTransport {
    private(set) var confirmationSizes: [Int] = []

    func start() async throws {}
    func stop() async {}
    func enqueue(_ records: [SyncRecordEnvelope]) async throws {}
    func enqueueMedia(_ record: SyncRecordEnvelope) async throws {}
    func fetchMediaAsset(_ record: SyncRecordEnvelope) async throws -> SyncRecordEnvelope? { nil }
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] { [] }
    func fetchLibraryChanges(didStagePage: @escaping @Sendable () async throws -> Void) async throws {}

    func confirmLibraryChanges(_ records: [SyncRecordEnvelope]) async throws -> [SyncRecordEnvelope] {
        confirmationSizes.append(records.count)
        if confirmationSizes.count > 1 {
            throw NSError(domain: CKErrorDomain, code: CKError.Code.serviceUnavailable.rawValue,
                userInfo: [CKErrorRetryAfterKey: 30.0])
        }
        return records
    }
}

/// Records a newer server card as a conflict before the send, as
/// `CKSyncEngineTransport.prepareOutgoing` does, then throttles the send. The
/// zone read waits for that upload and is throttled too.
private actor ConflictThenThrottleTransport: IncrementalLibraryTransport {
    private let metadata: SyncMetadataStore
    private let server: SyncRecordEnvelope
    private var uploaded = false
    private var readers: [CheckedContinuation<Void, Never>] = []
    private(set) var fetches = 0

    init(metadata: SyncMetadataStore, server: SyncRecordEnvelope) {
        self.metadata = metadata
        self.server = server
    }

    private static var throttle: NSError {
        NSError(domain: CKErrorDomain, code: CKError.Code.serviceUnavailable.rawValue,
                userInfo: [CKErrorRetryAfterKey: 30.0])
    }

    func start() async throws {}
    func stop() async {}
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] { [] }
    func enqueueMedia(_ record: SyncRecordEnvelope) async throws {}
    func fetchMediaAsset(_ record: SyncRecordEnvelope) async throws -> SyncRecordEnvelope? { nil }
    func confirmLibraryChanges(_ records: [SyncRecordEnvelope]) async throws -> [SyncRecordEnvelope] { records }

    func enqueue(_ records: [SyncRecordEnvelope]) async throws {
        try await metadata.receiveConflicts(records.map { (local: $0, server: server) })
        uploaded = true
        for reader in readers { reader.resume() }
        readers.removeAll()
        throw Self.throttle
    }

    func fetchLibraryChanges(didStagePage: @escaping @Sendable () async throws -> Void) async throws {
        fetches += 1
        if !uploaded { await withCheckedContinuation { readers.append($0) } }
        throw Self.throttle
    }
}

struct OfflineFirstSyncServiceTests {
    @Test func aThrottledUploadLetsQueuedDownloadsProbeCloudKitAfterTheDeadline() async throws {
        let directory = TestTemporaryDirectory.url.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outgoing = SyncRecordEnvelope(id: "outgoing-card", resourceKind: "card", revision: 1,
            deviceID: "mac", order: 1, isTombstone: false, payload: Data())
        let review = SyncRecordEnvelope(id: "incoming-review", resourceKind: "review", revision: 1,
            deviceID: "phone", order: 1, isTombstone: false, payload: Data())
        let metadata = SyncMetadataStore(directory: directory)
        try await metadata.save(SyncMetadata(pendingOutbound: [outgoing], didCreateInitialBackup: true,
            didCompleteInitialMerge: true))
        let transport = ThrottledUploadTransport()
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_790_000_000))
        let service = OfflineFirstSyncService(repository: ChangeRepositoryStub(values: []),
            adapter: SyncAdapterStub(), transport: transport, metadataStore: metadata,
            timing: SyncTiming(now: { clock.withLock { $0 } }, sleep: { _, _ in
                try await Task.sleep(for: .seconds(86_400))
            }), backupURL: { directory.appendingPathComponent("backup.sqlite") })

        await service.synchronizeAndWait()
        guard case let .waitingForCloud(retryAt) = await service.status() else {
            Issue.record("The upload must enter CloudKit backoff")
            return
        }
        await transport.receive(review)
        await service.synchronizeAndWait()
        #expect(await transport.uploadAttempts == 1)
        #expect(try await metadata.baseline(for: [review.syncKey])[review.syncKey] == nil)

        clock.withLock { $0 = retryAt }
        await service.synchronizeAndWait()
        let recovered = try await metadata.load()
        #expect(try await metadata.baseline(for: [review.syncKey])[review.syncKey] == review)
        #expect(recovered.pendingOutbound == [outgoing])
        await service.stop()
    }

    @Test func conflictReplacementsStagedByAThrottledUploadApplyWithoutAZoneRead() async throws {
        let directory = TestTemporaryDirectory.url.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let synced = SyncRecordEnvelope(id: "card", resourceKind: "card", revision: 1,
            deviceID: "mac", order: 1, isTombstone: false, payload: Data([1]))
        let newer = SyncRecordEnvelope(id: "card", resourceKind: "card", revision: 3,
            deviceID: "mac", order: 3, isTombstone: false, payload: Data([3]))
        let metadata = SyncMetadataStore(directory: directory)
        var saved = SyncMetadata(serverBaseline: [synced.syncKey: synced], didCreateInitialBackup: true,
            didCompleteInitialMerge: true)
        saved.pendingOutbound = [SyncRecordEnvelope(id: "card", resourceKind: "card", revision: 2,
            deviceID: saved.deviceID, order: 2, isTombstone: false, payload: Data([2]))]
        try await metadata.save(saved)
        let transport = ConflictThenThrottleTransport(metadata: metadata, server: newer)
        let adapter = SyncAdapterStub()
        let service = OfflineFirstSyncService(repository: ChangeRepositoryStub(values: []),
            adapter: adapter, transport: transport, metadataStore: metadata,
            backupURL: { directory.appendingPathComponent("backup.sqlite") })

        await service.synchronizeAndWait()
        let settled = try await metadata.load()
        #expect(await transport.fetches == 1)
        #expect(settled.stagedInbound.isEmpty)
        #expect(try await metadata.baseline(for: [newer.syncKey])[newer.syncKey] == newer)
        #expect(await adapter.counts().apply == 1)
        guard case .waitingForCloud = await service.status() else {
            Issue.record("Both CloudKit requests were throttled")
            return
        }
        await service.stop()
    }

    @Test func confirmedProgressAndReadyReviewsSurviveThrottlingPartwayThroughConfirmation() async throws {
        let directory = TestTemporaryDirectory.url.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let limit = CKSyncEngineTransport.confirmationBatchLimit
        let cards = (0...limit).map { index in
            SyncRecordEnvelope(id: "card-\(index)", resourceKind: "card", revision: 1,
                deviceID: "phone", order: Int64(index), isTombstone: false, payload: Data())
        }
        let review = SyncRecordEnvelope(id: "incoming-review", resourceKind: "review", revision: 1,
            deviceID: "phone", order: 1, isTombstone: false, payload: Data())
        let metadata = SyncMetadataStore(directory: directory)
        var saved = SyncMetadata(stagedInbound: cards + [review], didCreateInitialBackup: true,
            didCompleteInitialMerge: true)
        saved.inboundNeedingConfirmation = Set(cards.map(\.syncKey))
        try await metadata.save(saved)
        let transport = ThrottledConfirmationTransport()
        let service = OfflineFirstSyncService(repository: ChangeRepositoryStub(values: []),
            adapter: SyncAdapterStub(), transport: transport, metadataStore: metadata,
            backupURL: { directory.appendingPathComponent("backup.sqlite") })

        await service.synchronizeAndWait()
        let restarted = SyncMetadataStore(directory: directory)
        let checkpoint = try await restarted.load()
        #expect(await transport.confirmationSizes == [limit, 1])
        #expect(try await restarted.baseline(for: [review.syncKey])[review.syncKey] == review)
        #expect(checkpoint.stagedInbound == cards)
        #expect(checkpoint.inboundNeedingConfirmation == Set([try #require(cards.last).syncKey]))
        await service.stop()
    }

    @Test func pushesRespectCloudKitRetryAfterInsteadOfRepeatingAThrottledRequest() async throws {
        let directory = TestTemporaryDirectory.url.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let metadata = SyncMetadataStore(directory: directory)
        try await metadata.save(SyncMetadata(didCreateInitialBackup: true, didCompleteInitialMerge: true))
        let transport = ThrottledTransport()
        let service = OfflineFirstSyncService(repository: ChangeRepositoryStub(values: []),
            adapter: SyncAdapterStub(), transport: transport, metadataStore: metadata,
            backupURL: { directory.appendingPathComponent("backup.sqlite") })
        let startedAt = Date.now
        await service.synchronize()
        for _ in 0..<10 { await service.synchronize() }
        #expect(await transport.fetches == 1)
        guard case let .waitingForCloud(retryAt) = await service.status() else {
            Issue.record("CloudKit backoff should have its own status")
            return
        }
        #expect(retryAt >= startedAt.addingTimeInterval(60))
        await service.stop()
    }

    @Test func reviewsAndNewDeckRecordsCanAdvanceAheadOfOldCardSnapshots() {
        func envelope(_ id: String, kind: String, version: Int = 1) -> SyncRecordEnvelope {
            SyncRecordEnvelope(id: id, resourceKind: kind, revision: version,
                deviceID: "mac", order: Int64(version), isTombstone: false, payload: Data())
        }
        let oldCards = (0..<250).map { envelope("existing-\($0)", kind: "card") }
        let newer = envelope("existing-0", kind: "card", version: 2)
        let review = envelope("review", kind: "review")
        let item = envelope("new-item", kind: "item")
        let card = envelope("new-card", kind: "card")
        let baseline = Dictionary(uniqueKeysWithValues: oldCards.map { ("card:\($0.id)", $0) })

        let batch = OfflineFirstSyncService.uploadBatch(oldCards + [newer, item, card, review], baseline: baseline)
        #expect(batch.count == 200)
        #expect(Array(batch.prefix(4)) == [review, item, card, oldCards[0]])
        #expect(!batch.contains(newer))
    }

    @Test func cardsForUnpublishedItemsAdvanceAheadOfOtherUnknownCards() throws {
        enum WirePayload: Encodable { case card(Card) }
        let item = SyncRecordEnvelope(id: UUID().uuidString, resourceKind: "item", revision: 1,
            deviceID: "mac", order: 1, isTombstone: false, payload: Data())
        let card = Card(itemID: try #require(UUID(uuidString: item.id)), templateID: UUID(),
            skill: Skill(input: .text, output: .freeResponse, operation: .recall))
        let dependent = SyncRecordEnvelope(id: card.id.uuidString, resourceKind: "card", revision: 1,
            deviceID: "mac", order: 2, isTombstone: false,
            payload: try JSONEncoder().encode(WirePayload.card(card)))
        let backlog = (0..<200).map { index in
            SyncRecordEnvelope(id: "card-\(index)", resourceKind: "card", revision: 1,
                deviceID: "mac", order: 0, isTombstone: false, payload: Data())
        }

        let batch = OfflineFirstSyncService.uploadBatch(backlog + [item, dependent], baseline: [:])
        #expect(Array(batch.prefix(2)) == [item, dependent])
        #expect(batch.count == 200)
    }

    @Test func cancelingABackgroundPushWaitDoesNotCancelTheActiveSync() async throws {
        let directory = TestTemporaryDirectory.url.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let metadata = SyncMetadataStore(directory: directory)
        try await metadata.save(SyncMetadata(didCreateInitialBackup: true, didCompleteInitialMerge: true))
        let transport = SuspendedFetchTransport()
        let service = OfflineFirstSyncService(repository: ChangeRepositoryStub(values: []),
            adapter: SyncAdapterStub(), transport: transport, metadataStore: metadata,
            backupURL: { directory.appendingPathComponent("backup.sqlite") })
        let active = Task { await service.synchronize() }
        await transport.waitUntilEntered()
        let background = Task { await service.synchronizeAndWait() }
        background.cancel()
        await background.value
        await transport.finish()
        await active.value
        guard case .current = await service.status() else {
            Issue.record("The active sync must survive a canceled background observer")
            return
        }
    }

    @Test func pushDuringAnInFlightFetchSchedulesOneFollowUpCycle() async throws {
        let directory = TestTemporaryDirectory.url.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let metadata = SyncMetadataStore(directory: directory)
        try await metadata.save(SyncMetadata(didCreateInitialBackup: true, didCompleteInitialMerge: true))
        let transport = SuspendedFetchTransport()
        let service = OfflineFirstSyncService(repository: ChangeRepositoryStub(values: []),
            adapter: SyncAdapterStub(), transport: transport, metadataStore: metadata,
            backupURL: { directory.appendingPathComponent("backup.sqlite") })
        let cycle = Task { await service.synchronize() }
        await transport.waitUntilEntered()
        for _ in 0..<10 { await service.synchronize() }
        await transport.finish()
        await cycle.value
        #expect(await transport.fetches == 2)
    }

    @Test(arguments: [false, true])
    func invalidatedCloudClientRestartsWithoutLosingQueuedChanges(failDuringSend: Bool) async throws {
        let directory = TestTemporaryDirectory.url.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outgoing = SyncRecordEnvelope(id: "local", resourceKind: "deck", revision: 1,
            deviceID: "mac", order: 1, isTombstone: false, payload: Data())
        let incoming = SyncRecordEnvelope(id: "remote", resourceKind: "deck", revision: 1,
            deviceID: "phone", order: 1, isTombstone: false, payload: Data())
        let metadata = SyncMetadataStore(directory: directory)
        try await metadata.save(SyncMetadata(stagedInbound: [incoming], pendingOutbound: [outgoing],
            didCreateInitialBackup: true, didCompleteInitialMerge: true))
        let transport = InvalidatedClientTransport(failDuringSend: failDuringSend)
        let adapter = SyncAdapterStub()
        let service = OfflineFirstSyncService(repository: ChangeRepositoryStub(values: []),
            adapter: adapter, transport: transport, metadataStore: metadata,
            backupURL: { directory.appendingPathComponent("backup.sqlite") })

        await service.synchronize()
        #expect(await transport.starts == 1)
        #expect(await transport.stops == 1)
        #expect(try await metadata.load().stagedInbound == [incoming])
        if failDuringSend { #expect(try await metadata.load().pendingOutbound == [outgoing]) }
        #expect(await service.status() == .needsAttention(issueCount: 1))

        await service.synchronize()
        #expect(await transport.starts == 2)
        #expect(await transport.sent == [outgoing])
        #expect(await adapter.counts().apply == 1)
        #expect(try await metadata.load().stagedInbound.isEmpty)
        #expect(try await metadata.load().pendingOutbound?.isEmpty == true)
        #expect(await service.issues().isEmpty)
        guard case .current = await service.status() else {
            Issue.record("Expected recovery through a fresh CloudKit client")
            return
        }
    }

    @Test func stopWinsOverAnInFlightUploadAndOverlappingSyncIsCoalesced() async throws {
        let directory = TestTemporaryDirectory.url.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let change = LibraryChange(cursor: 1, transactionID: UUID(), sequence: 0, eventType: "updated",
            resourceType: "deck", resourceID: "deck", revision: 1, isTombstone: false, occurredAt: .now)
        let metadata = SyncMetadataStore(directory: directory)
        try await metadata.save(SyncMetadata(didCreateInitialBackup: true, didCompleteInitialMerge: true))
        let transport = SuspendedUploadTransport()
        let service = OfflineFirstSyncService(repository: ChangeRepositoryStub(values: [change]),
            adapter: SyncAdapterStub(), transport: transport, metadataStore: metadata,
            backupURL: { directory.appendingPathComponent("backup.sqlite") })
        let running = Task { await service.start() }
        await transport.waitUntilEntered()
        await service.synchronize()
        #expect(await transport.calls == 1)
        await service.stop()
        await transport.finish()
        await running.value
        #expect(await service.status() == .offline)
        #expect(await service.issues().isEmpty)
        #expect(try await metadata.load().pendingOutbound?.count == 1)
    }

    @Test func retriesPreservedMergeBeforeReportingCurrentWithoutRestart() async throws {
        let directory = TestTemporaryDirectory.url
            .appendingPathComponent("neoanki-sync-retry-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let metadata = SyncMetadataStore(directory: directory)
        let incoming = SyncRecordEnvelope(
            id: "deck", resourceKind: "deck", revision: 1, deviceID: "cloud",
            order: 1, isTombstone: false, payload: Data()
        )
        try await metadata.save(SyncMetadata(stagedInbound: [incoming], didCreateInitialBackup: true))
        let adapter = SyncAdapterStub(failsNextMerge: true)
        let transport = TransportStub()
        let service = OfflineFirstSyncService(
            repository: ChangeRepositoryStub(values: []), adapter: adapter,
            transport: transport, metadataStore: metadata,
            backupURL: { directory.appendingPathComponent("backup.sqlite") }
        )
        await service.synchronize()
        #expect(try await metadata.load().stagedInbound.count == 1)
        if case .needsAttention = await service.status() {} else {
            Issue.record("A failed preserved merge must not report current")
        }
        await transport.receive([SyncRecordEnvelope(
            id: "later-dependency", resourceKind: "deck", revision: 1, deviceID: "cloud",
            order: 2, isTombstone: false, payload: Data()
        )])
        await service.synchronize()
        #expect(await adapter.counts().initial == 2)
        #expect(await adapter.lastMergedIDs() == ["deck", "later-dependency"])
        #expect(try await metadata.load().stagedInbound.isEmpty)
        #expect(try await metadata.load().didCompleteInitialMerge == true)
        #expect(await service.issues().isEmpty)
        if case .current = await service.status() {} else { Issue.record("Expected recovered sync") }
    }

    @Test func drainsAndCoalescesChangesAcrossJournalPages() async throws {
        let directory = TestTemporaryDirectory.url
            .appendingPathComponent("neoanki-sync-pages-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let changes = (1...1_002).map { cursor in
            LibraryChange(
                cursor: Int64(cursor), transactionID: UUID(), sequence: 0,
                eventType: cursor == 1_002 ? "deleted" : "updated",
                resourceType: "deck", resourceID: "later-deleted-deck",
                revision: cursor, isTombstone: cursor == 1_002, occurredAt: .now
            )
        }
        let transport = TransportStub()
        let metadata = SyncMetadataStore(directory: directory)
        try await metadata.save(SyncMetadata(didCompleteInitialMerge: true))
        let service = OfflineFirstSyncService(
            repository: ChangeRepositoryStub(values: changes), adapter: SyncAdapterStub(),
            transport: transport, metadataStore: metadata,
            backupURL: { directory.appendingPathComponent("backup.sqlite") }
        )
        await service.synchronize()
        #expect(await transport.sentCount() == 1)
        #expect(try await metadata.load().outboundCursor == 1_002)
        #expect(await transport.sent.first?.isTombstone == true)
    }

    @Test func advancesDurableCursorAfterSendingLocalChanges() async throws {
        let directory = TestTemporaryDirectory.url
            .appendingPathComponent("neoanki-sync-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let change = LibraryChange(
            cursor: 7,
            transactionID: UUID(),
            sequence: 0,
            eventType: "updated",
            resourceType: "item",
            resourceID: "item-1",
            revision: 2,
            isTombstone: false,
            occurredAt: .now
        )
        let repository = ChangeRepositoryStub(values: [change])
        let transport = TransportStub()
        let metadataStore = SyncMetadataStore(directory: directory)
        try await metadataStore.save(SyncMetadata(didCompleteInitialMerge: true))
        let service = OfflineFirstSyncService(
            repository: repository,
            adapter: SyncAdapterStub(),
            transport: transport,
            metadataStore: metadataStore,
            backupURL: { directory.appendingPathComponent("backup.sqlite") }
        )

        await service.synchronize()

        #expect(await transport.sentCount() == 1)
        #expect(try await metadataStore.load().outboundCursor == 7)
        if case .current = await service.status() {} else {
            Issue.record("Expected current sync status")
        }
    }

    @Test func networkFailureKeepsOfflineStatusAndDoesNotResendAfterRestart() async throws {
        let directory = TestTemporaryDirectory.url
            .appendingPathComponent("neoanki-sync-network-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let change = LibraryChange(
            cursor: 7,
            transactionID: UUID(),
            sequence: 0,
            eventType: "updated",
            resourceType: "item",
            resourceID: "item-1",
            revision: 2,
            isTombstone: false,
            occurredAt: .now
        )
        let repository = ChangeRepositoryStub(values: [change])
        let metadataStore = SyncMetadataStore(directory: directory)
        try await metadataStore.save(SyncMetadata(didCompleteInitialMerge: true))
        let failing = FailingTransportStub(.fetch)
        let first = OfflineFirstSyncService(
            repository: repository,
            adapter: SyncAdapterStub(),
            transport: failing,
            metadataStore: metadataStore,
            backupURL: { directory.appendingPathComponent("backup.sqlite") }
        )
        await first.synchronize()
        #expect(await failing.sentCount() == 1)
        #expect(try await metadataStore.load().outboundCursor == 7)
        #expect(await first.issues().isEmpty)
        #expect(await first.status() == .offline)

        let succeeding = TransportStub()
        let restarted = OfflineFirstSyncService(
            repository: repository,
            adapter: SyncAdapterStub(),
            transport: succeeding,
            metadataStore: metadataStore,
            backupURL: { directory.appendingPathComponent("backup.sqlite") }
        )
        await restarted.synchronize()
        #expect(await succeeding.sentCount() == 0)
    }

    @Test func restartResumesStagedFirstMergeInsteadOfApplyingItAsOrdinaryPull() async throws {
        let directory = TestTemporaryDirectory.url
            .appendingPathComponent("neoanki-sync-recovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let incoming = SyncRecordEnvelope(
            id: UUID().uuidString,
            resourceKind: "deck",
            revision: 1,
            deviceID: "cloud",
            order: 1,
            isTombstone: false,
            payload: Data("payload".utf8)
        )
        let metadataStore = SyncMetadataStore(directory: directory)
        try await metadataStore.save(SyncMetadata(
            stagedInbound: [incoming],
            didCreateInitialBackup: true,
            didCompleteInitialMerge: false
        ))
        let adapter = SyncAdapterStub()
        let service = OfflineFirstSyncService(
            repository: ChangeRepositoryStub(values: []),
            adapter: adapter,
            transport: TransportStub(),
            metadataStore: metadataStore,
            backupURL: { directory.appendingPathComponent("backup.sqlite") }
        )
        await service.start()
        let counts = await adapter.counts()
        #expect(counts.initial == 1)
        #expect(counts.apply == 0)
        let recovered = try await metadataStore.load()
        #expect(recovered.didCompleteInitialMerge == true)
        #expect(recovered.stagedInbound.isEmpty)
    }

    @Test func accountFailureIsReportedWithoutCreatingRecoveryIssue() async throws {
        let directory = TestTemporaryDirectory.url
            .appendingPathComponent("neoanki-sync-account-\(UUID().uuidString)", isDirectory: true)
        let service = OfflineFirstSyncService(
            repository: ChangeRepositoryStub(values: []),
            adapter: SyncAdapterStub(),
            transport: FailingTransportStub(.start),
            metadataStore: SyncMetadataStore(directory: directory),
            backupURL: { directory.appendingPathComponent("backup.sqlite") }
        )
        await service.start()
        #expect(await service.status() == .accountUnavailable)
        #expect(await service.issues().isEmpty)
    }
}

private actor ConflictRecoveryAdapter: LibrarySyncAdapter {
    let fails: Bool
    private(set) var restored: [UUID] = []
    init(fails: Bool = false) { self.fails = fails }
    func encode(changes: [LibraryChange], deviceID: String) async throws -> [SyncRecordEnvelope] { [] }
    func applyRemote(_ records: [SyncRecordEnvelope], origin: LibraryChangeOrigin) async throws {}
    func initialMerge(remote: [SyncRecordEnvelope], deviceID: String) async throws -> [SyncRecordEnvelope] { [] }
    func restoreConflictCopy(_ copy: SyncConflictCopy) async throws {
        if fails { throw SQLiteLibrarySyncError.invalidPayload(copy.originalResourceID) }
        restored.append(copy.id)
    }
}

@Test func oldCardConflictAutomaticallyArchivesWithoutDuplicatingAnItem() async throws {
    let directory = TestTemporaryDirectory.url.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let copy = SyncConflictCopy(resourceKind: "card", originalResourceID: "card", sourceDeviceID: "local", payload: Data("preserved state".utf8))
    let issue = SyncIssue(kind: .itemConflict, resourceID: "card", summary: "Old conflict", conflictCopy: copy)
    let metadata = SyncMetadataStore(directory: directory)
    try await metadata.save(SyncMetadata(issues: [issue], didCreateInitialBackup: true, didCompleteInitialMerge: true))
    let adapter = ConflictRecoveryAdapter()
    let service = OfflineFirstSyncService(repository: ChangeRepositoryStub(values: []), adapter: adapter,
        transport: TransportStub(), metadataStore: metadata, backupURL: { directory.appendingPathComponent("backup") })
    await service.synchronize()
    #expect(await service.issues().isEmpty)
    #expect(await adapter.restored.isEmpty)
    #expect(try await metadata.load().resolvedConflictCopies == [copy])
    if case .current = await service.status() {} else { Issue.record("Automatically resolved conflict should be Current") }
    await service.synchronize()
    #expect(try await metadata.load().resolvedConflictCopies == [copy])
}

@Test func failedAutomaticRecoveryRetainsOriginalConflictAndPayloadForRetry() async throws {
    let directory = TestTemporaryDirectory.url.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let copy = SyncConflictCopy(resourceKind: "item", originalResourceID: "item", sourceDeviceID: "local", payload: Data("preserved content".utf8))
    let issue = SyncIssue(kind: .itemConflict, resourceID: "item", summary: "Old conflict", conflictCopy: copy)
    let metadata = SyncMetadataStore(directory: directory)
    try await metadata.save(SyncMetadata(issues: [issue], didCreateInitialBackup: true, didCompleteInitialMerge: true))
    let service = OfflineFirstSyncService(repository: ChangeRepositoryStub(values: []), adapter: ConflictRecoveryAdapter(fails: true),
        transport: TransportStub(), metadataStore: metadata, backupURL: { directory.appendingPathComponent("backup") })
    await service.synchronize()
    let retained = try await metadata.load()
    #expect(retained.issues.contains(issue))
    #expect(retained.resolvedConflictCopies?.isEmpty != false)
    #expect(await service.issues().contains(issue))
    // A subsequent automatic retry can finish the preserved work.
    let recovered = OfflineFirstSyncService(repository: ChangeRepositoryStub(values: []), adapter: ConflictRecoveryAdapter(),
        transport: TransportStub(), metadataStore: metadata, backupURL: { directory.appendingPathComponent("backup") })
    await recovered.synchronize()
    #expect(await recovered.issues().isEmpty)
    #expect(try await metadata.load().resolvedConflictCopies == [copy])
}

/// A journal that commits reviews while the service runs, like a study session.
private actor CommittingRepository: LibraryChangePersisting {
    private var values: [LibraryChange] = []
    private var observers: [AsyncStream<Int64>.Continuation] = []
    func changeNotifications() async -> AsyncStream<Int64> {
        let (stream, continuation) = AsyncStream.makeStream(of: Int64.self)
        observers.append(continuation)
        return stream
    }
    func currentChangeCursor() async throws -> Int64 { values.last?.cursor ?? 0 }
    func changes(after cursor: Int64, limit: Int) async throws -> [LibraryChange] {
        Array(values.filter { $0.cursor > cursor }.prefix(limit))
    }
    func createBackup(at destination: URL) async throws { try Data("backup".utf8).write(to: destination) }
    func commitReview(_ id: String) {
        let cursor = (values.last?.cursor ?? 0) + 1
        values.append(LibraryChange(cursor: cursor, transactionID: UUID(), sequence: 0, eventType: "created",
            resourceType: "review", resourceID: id, revision: 1, isTombstone: false, occurredAt: .now))
        for observer in observers { observer.yield(cursor) }
    }
}

/// Holds the first upload in flight and the zone read until released.
private actor InFlightUploadSlowReadTransport: CloudSyncTransport {
    private(set) var sent: [String] = []
    private(set) var readFinished = false
    private var uploads = 0
    private var reads = 0
    private var uploadGate: CheckedContinuation<Void, Never>?
    private var readGate: CheckedContinuation<Void, Never>?
    private var uploadObservers: [CheckedContinuation<Void, Never>] = []
    private var readObservers: [CheckedContinuation<Void, Never>] = []

    func start() async throws {}
    func stop() async {}
    func enqueue(_ records: [SyncRecordEnvelope]) async throws {
        uploads += 1
        if uploads == 1 {
            await withCheckedContinuation { continuation in
                uploadGate = continuation
                for observer in uploadObservers { observer.resume() }
                uploadObservers = []
            }
        }
        sent += records.map(\.id)
    }
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] {
        reads += 1
        guard reads == 1 else { return [] }
        await withCheckedContinuation { continuation in
            readGate = continuation
            for observer in readObservers { observer.resume() }
            readObservers = []
        }
        readFinished = true
        return []
    }
    func waitUntilUploading() async {
        if uploadGate != nil { return }
        await withCheckedContinuation { uploadObservers.append($0) }
    }
    func waitUntilReading() async {
        if readGate != nil { return }
        await withCheckedContinuation { readObservers.append($0) }
    }
    func releaseUpload() { uploadGate?.resume(); uploadGate = nil }
    func releaseRead() { readGate?.resume(); readGate = nil }
}

/// Rejects the first upload, then accepts everything.
private actor FailFirstUploadTransport: CloudSyncTransport {
    let throttles: Bool
    private(set) var attempts = 0
    private(set) var sent: [String] = []
    init(throttles: Bool) { self.throttles = throttles }
    func start() async throws {}
    func stop() async {}
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] { [] }
    func enqueue(_ records: [SyncRecordEnvelope]) async throws {
        attempts += 1
        if attempts == 1 {
            throw throttles
                ? NSError(domain: CKErrorDomain, code: CKError.Code.serviceUnavailable.rawValue,
                          userInfo: [CKErrorRetryAfterKey: 20.0])
                : NSError(domain: CKErrorDomain, code: CKError.Code.networkFailure.rawValue)
        }
        sent += records.map(\.id)
    }
}

/// Leaving the foreground right after the last grade: iOS suspends the app
/// when its background time ends, and no window or retry timer fires then.
struct BackgroundUploadFlushTests {
    @Test func theLastReviewIsSentWithoutTheLocalWindowOrAPendingZoneRead() async throws {
        let directory = TestTemporaryDirectory.url.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let metadata = SyncMetadataStore(directory: directory)
        try await metadata.save(SyncMetadata(didCreateInitialBackup: true, didCompleteInitialMerge: true))
        let repository = CommittingRepository()
        let transport = InFlightUploadSlowReadTransport()
        let service = OfflineFirstSyncService(repository: repository, adapter: SyncAdapterStub(),
            transport: transport, metadataStore: metadata,
            timing: SyncTiming(now: { Date(timeIntervalSince1970: 1_790_000_000) }, sleep: { _, reason in
                // The local-change window never elapses: a suspended app's timers do not fire.
                if reason == .recoveryPoll || reason == .activityPoll { throw CancellationError() }
                try await Task.sleep(for: .seconds(86_400))
            }), backupURL: { directory.appendingPathComponent("backup.sqlite") })

        await repository.commitReview("review-1")
        let foreground = Task { await service.synchronize() }
        await transport.waitUntilUploading()
        await transport.waitUntilReading()
        // The final grade commits while the previous review is still in flight.
        await repository.commitReview("review-2")
        let flush = Task { await service.finishLocalChanges() }
        await transport.releaseUpload()

        #expect(await flush.value)
        #expect(await transport.sent == ["review-1", "review-2"])
        #expect(await transport.readFinished == false)
        let settled = try await metadata.load()
        #expect(settled.outboundCursor == 2)
        #expect(settled.pendingOutbound?.isEmpty != false)

        await transport.releaseRead()
        await foreground.value
        await service.stop()
    }

    @Test(arguments: [true, false])
    func theFlushWaitsOutARetryInsteadOfReleasingTheAppEarly(throttles: Bool) async throws {
        let directory = TestTemporaryDirectory.url.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let metadata = SyncMetadataStore(directory: directory)
        try await metadata.save(SyncMetadata(didCreateInitialBackup: true, didCompleteInitialMerge: true))
        let repository = CommittingRepository()
        let transport = FailFirstUploadTransport(throttles: throttles)
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_790_000_000))
        let service = OfflineFirstSyncService(repository: repository, adapter: SyncAdapterStub(),
            transport: transport, metadataStore: metadata,
            timing: SyncTiming(now: { clock.withLock { $0 } }, sleep: { duration, reason in
                switch reason {
                case .recoveryPoll, .activityPoll: throw CancellationError()
                case .localChange: try await Task.sleep(for: .seconds(86_400))
                case .retry, .pacing:
                    // Virtual time: a deadline passes as soon as it is awaited.
                    let seconds = Double(duration.components.seconds)
                        + Double(duration.components.attoseconds) / 1e18
                    clock.withLock { $0 = $0.addingTimeInterval(seconds) }
                    try Task.checkCancellation()
                }
            }), backupURL: { directory.appendingPathComponent("backup.sqlite") })

        await repository.commitReview("final-review")
        #expect(await service.finishLocalChanges())
        #expect(await transport.attempts == 2)
        #expect(await transport.sent == ["final-review"])
        #expect(try await metadata.load().pendingOutbound?.isEmpty != false)
        await service.stop()
    }
}
