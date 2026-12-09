import CloudKit
import Foundation
import NeoAnkiApplication
@testable import NeoAnkiCloudSync
import NeoAnkiCore
import Testing

// Deterministic simulations of bulk CloudKit traffic. Live CloudKit with a
// Mac and an iPhone remains a manual release check; these runs use the
// production sync service, metadata store, SQLite adapter, and repository
// against a fake account-wide server with an explicit request quota.

/// Virtual time shared by both devices. Sleepers resume only when a test
/// advances the clock, so pacing and retry deadlines never depend on the host.
private final class SimulationClock: @unchecked Sendable {
    private struct Sleeper {
        let deadline: Date
        let continuation: CheckedContinuation<Void, any Error>
    }
    private let lock = NSLock()
    private var current: Date
    private var sleepers: [UUID: Sleeper] = [:]
    private var cancelled: Set<UUID> = []

    init(origin: Date) { current = origin }

    func now() -> Date {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    var timing: SyncTiming {
        SyncTiming(now: { self.now() }, sleep: { duration, _ in try await self.sleep(duration) })
    }

    private func sleep(_ duration: Duration) async throws {
        let id = UUID()
        let parts = duration.components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                lock.lock()
                if cancelled.remove(id) != nil || Task.isCancelled {
                    lock.unlock(); continuation.resume(throwing: CancellationError()); return
                }
                if seconds <= 0 { lock.unlock(); continuation.resume(); return }
                sleepers[id] = Sleeper(deadline: current.addingTimeInterval(seconds), continuation: continuation)
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            let sleeper = sleepers.removeValue(forKey: id)
            if sleeper == nil { cancelled.insert(id) }
            lock.unlock()
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        let due = sleepers.filter { $0.value.deadline <= current }
        for id in due.keys { sleepers.removeValue(forKey: id) }
        lock.unlock()
        for sleeper in due.values { sleeper.continuation.resume() }
    }
}

/// One private CloudKit database shared by both devices. Requests draw from
/// an account-wide quota; exhausting it, or reaching a scripted request
/// number, returns HTTP 429 with a retry deadline. A device that starts a new
/// call before the deadline it was given is recorded as a violation.
private actor SimulationCloud {
    struct Quota: Sendable {
        var burst: Double
        var perSecond: Double
        var retryAfter: TimeInterval
        var forcedThrottleEvery: Int
    }
    private struct Version {
        var generation: Int
        var record: SyncRecordEnvelope
        var blob: Data?
    }
    private let quota: Quota
    private var versions: [String: Version] = [:]
    private var generation = 0
    private var tokens: Double
    private var refilledAt: Date?
    private var accountThrottledUntil: Date?
    private var toldDeadline: [String: Date] = [:]
    private var toldAt: [String: Date] = [:]
    private(set) var requests: [String: Int] = [:]
    private(set) var throttles = 0
    private(set) var violations = 0
    private(set) var violationLog: [String] = []
    private(set) var cardWrites: [String: Int] = [:]
    private var requestNumber = 0

    init(quota: Quota) {
        self.quota = quota
        tokens = quota.burst
    }

    private func rateLimited(_ seconds: TimeInterval) -> NSError {
        NSError(domain: CKErrorDomain, code: CKError.Code.requestRateLimited.rawValue,
                userInfo: [CKErrorRetryAfterKey: seconds])
    }

    /// Called once when a device starts a transport call.
    func begin(_ device: String, now: Date, _ operation: String = "") {
        // Requests already racing at the instant of a throttle are not
        // violations; any later call before the deadline is.
        if let deadline = toldDeadline[device], let told = toldAt[device], now > told, now < deadline {
            violations += 1
            violationLog.append("\(device) \(operation) \(deadline.timeIntervalSince(now))s early")
        }
    }

    /// Called for every request inside a call.
    func gate(_ device: String, _ operation: String, now: Date) throws {
        requests[operation, default: 0] += 1
        requestNumber += 1
        if let refilledAt, now > refilledAt {
            tokens = min(quota.burst, tokens + now.timeIntervalSince(refilledAt) * quota.perSecond)
        }
        refilledAt = max(refilledAt ?? now, now)
        if let until = accountThrottledUntil, now < until {
            throttles += 1
            toldDeadline[device] = until
            toldAt[device] = now
            throw rateLimited(until.timeIntervalSince(now))
        }
        if tokens < 1 || (quota.forcedThrottleEvery > 0 && requestNumber % quota.forcedThrottleEvery == 0) {
            throttles += 1
            let until = now.addingTimeInterval(quota.retryAfter)
            accountThrottledUntil = until
            toldDeadline[device] = until
            toldAt[device] = now
            throw rateLimited(quota.retryAfter)
        }
        tokens -= 1
    }

    enum Commit { case accepted, conflict(SyncRecordEnvelope) }

    func commit(_ record: SyncRecordEnvelope, baseline: SyncRecordEnvelope?, blob: Data?) -> Commit {
        let key = record.syncKey
        if let current = versions[key]?.record {
            if Self.same(record, current) { return .accepted }
            if baseline == nil || !Self.same(baseline!, current) { return .conflict(current) }
        }
        generation += 1
        if record.resourceKind == "card" { cardWrites[record.id, default: 0] += 1 }
        versions[key] = Version(generation: generation, record: Self.withoutFile(record), blob: blob)
        return .accepted
    }

    func page(after token: Data?, limit: Int) -> (records: [SyncRecordEnvelope], token: Data, more: Bool) {
        let cursor = token.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
        let changed = versions.values.filter { $0.generation > cursor }.sorted { $0.generation < $1.generation }
        let selected = changed.prefix(limit)
        let next = selected.last?.generation ?? max(cursor, generation)
        return (selected.map(\.record), Data(String(next).utf8), changed.count > selected.count)
    }

    func current(_ key: String) -> SyncRecordEnvelope? { versions[key]?.record }
    func blob(_ key: String) -> Data? { versions[key]?.blob }

    static func same(_ lhs: SyncRecordEnvelope, _ rhs: SyncRecordEnvelope) -> Bool {
        lhs.id == rhs.id && lhs.resourceKind == rhs.resourceKind && lhs.isTombstone == rhs.isTombstone
            && lhs.payload == rhs.payload && lhs.asset == rhs.asset
    }

    static func withoutFile(_ record: SyncRecordEnvelope) -> SyncRecordEnvelope {
        SyncRecordEnvelope(id: record.id, resourceKind: record.resourceKind, revision: record.revision,
                           deviceID: record.deviceID, order: record.order, isTombstone: record.isTombstone,
                           payload: record.payload, asset: record.asset)
    }
}

/// An incremental transport with the production request shape: one lookup
/// plus one send per record batch, paged zone reads without asset bytes,
/// confirmation reads, and separate attachment transfers.
private actor SimulationTransport: IncrementalLibraryTransport {
    let device: String
    private let cloud: SimulationCloud
    private let metadata: SyncMetadataStore
    private let now: @Sendable () -> Date
    private let leases: URL
    private var prefetched: Set<String> = []
    private(set) var mediaLookups = 0

    init(device: String, cloud: SimulationCloud, metadata: SyncMetadataStore,
         leases: URL, now: @escaping @Sendable () -> Date) {
        self.device = device
        self.cloud = cloud
        self.metadata = metadata
        self.leases = leases
        self.now = now
    }

    func start() async throws {}
    func stop() async { prefetched.removeAll() }
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] { [] }

    private func commit(_ records: [SyncRecordEnvelope], blobs: [String: Data] = [:]) async throws {
        var accepted: [SyncRecordEnvelope] = []
        var conflicts: [SyncMetadataStore.Conflict] = []
        let baseline = try await metadata.load().serverBaseline ?? [:]
        for record in records {
            let prior = baseline[record.syncKey]
            switch await cloud.commit(record, baseline: prior, blob: blobs[record.syncKey]) {
            case .accepted: accepted.append(record)
            case let .conflict(server):
                let local = prior.map { SyncMetadataStore.sameContent($0, record) } == true ? nil : record
                conflicts.append((local: local, server: server))
            }
        }
        try await metadata.receiveConflicts(conflicts)
        try await metadata.acknowledge(accepted)
    }

    func enqueue(_ records: [SyncRecordEnvelope]) async throws {
        await cloud.begin(device, now: now(), "enqueue")
        try await cloud.gate(device, "lookup", now: now())
        try await cloud.gate(device, "modify", now: now())
        try await commit(records)
    }

    func fetchLibraryChanges(didStagePage: @escaping @Sendable () async throws -> Void) async throws {
        await cloud.begin(device, now: now(), "fetch")
        let (cloud, device, now) = (cloud, device, now)
        _ = try await LibraryZoneChangeFetcher(metadataStore: metadata).fetch(
            persistEmptyFinalPage: false, collectRecords: false, didStagePage: didStagePage
        ) { token in
            try await cloud.gate(device, "fetch", now: now())
            let page = await cloud.page(after: token, limit: 200)
            return LibraryZoneChangeFetcher.Page(records: page.records, token: page.token, moreComing: page.more)
        }
    }

    func confirmLibraryChanges(_ records: [SyncRecordEnvelope]) async throws -> [SyncRecordEnvelope] {
        await cloud.begin(device, now: now(), "confirm")
        var confirmed: [SyncRecordEnvelope] = []
        for offset in stride(from: 0, to: records.count, by: 200) {
            try await cloud.gate(device, "confirm", now: now())
            for record in records[offset..<min(offset + 200, records.count)] {
                confirmed.append(await cloud.current(record.syncKey) ?? SyncRecordEnvelope(
                    id: record.id, resourceKind: record.resourceKind, revision: 0, deviceID: "cloud",
                    order: 0, isTombstone: true, payload: Data()))
            }
        }
        return confirmed
    }

    func prefetchMediaRecords(_ records: [SyncRecordEnvelope]) async throws -> Int {
        await cloud.begin(device, now: now(), "prefetch")
        try await cloud.gate(device, "mediaLookup", now: now())
        mediaLookups += 1
        prefetched.formUnion(records.map(\.syncKey))
        return records.count
    }

    func enqueueMedia(_ record: SyncRecordEnvelope) async throws {
        await cloud.begin(device, now: now(), "media")
        if prefetched.remove(record.syncKey) == nil {
            try await cloud.gate(device, "mediaLookup", now: now())
            mediaLookups += 1
        }
        try await cloud.gate(device, "mediaModify", now: now())
        let blob = try record.stagedFileURL.map { try Data(contentsOf: $0) }
        try await commit([record], blobs: blob.map { [record.syncKey: $0] } ?? [:])
    }

    func fetchMediaAsset(_ record: SyncRecordEnvelope) async throws -> SyncRecordEnvelope? {
        await cloud.begin(device, now: now(), "mediaFetch")
        try await cloud.gate(device, "mediaFetch", now: now())
        guard let server = await cloud.current(record.syncKey), server.isSameVersion(as: record),
              let blob = await cloud.blob(record.syncKey) else { return nil }
        try FileManager.default.createDirectory(at: leases, withIntermediateDirectories: true)
        let lease = leases.appendingPathComponent(UUID().uuidString)
        try blob.write(to: lease)
        return SyncRecordEnvelope(id: server.id, resourceKind: server.resourceKind, revision: server.revision,
                                  deviceID: server.deviceID, order: server.order, isTombstone: false,
                                  payload: server.payload, asset: server.asset, stagedFileURL: lease)
    }
}

private struct SimulatedDevice {
    let name: String
    let directory: URL
    let repository: SQLiteLibraryRepository
    var metadata: SyncMetadataStore
    var transport: SimulationTransport
    var service: OfflineFirstSyncService

    static func make(_ name: String, root: URL, cloud: SimulationCloud, clock: SimulationClock,
                     pacing: CloudRequestPacingPolicy,
                     repository existing: SQLiteLibraryRepository? = nil) async throws -> SimulatedDevice {
        let directory = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let repository: SQLiteLibraryRepository
        if let existing { repository = existing } else {
            repository = try SQLiteLibraryRepository(databaseURL: directory.appendingPathComponent("library.sqlite"))
            try await repository.bootstrap()
        }
        let metadata = SyncMetadataStore(directory: directory.appendingPathComponent("sync"))
        let transport = SimulationTransport(device: name, cloud: cloud, metadata: metadata,
            leases: directory.appendingPathComponent("leases"), now: { clock.now() })
        let service = OfflineFirstSyncService(repository: repository,
            adapter: SQLiteLibrarySyncAdapter(repository: repository), transport: transport,
            metadataStore: metadata, timing: clock.timing, pacing: pacing,
            backupURL: { directory.appendingPathComponent("backup.sqlite") })
        return SimulatedDevice(name: name, directory: directory, repository: repository, metadata: metadata,
                               transport: transport, service: service)
    }

    /// Quit and relaunch: a new service, metadata store, and transport read
    /// only what was saved to disk.
    mutating func relaunch(root: URL, cloud: SimulationCloud, clock: SimulationClock,
                           pacing: CloudRequestPacingPolicy) async throws {
        await service.stop()
        self = try await Self.make(name, root: root, cloud: cloud, clock: clock, pacing: pacing,
                                   repository: repository)
        await service.start()
    }

    func queueIsEmpty() async throws -> Bool {
        let saved = try await metadata.load()
        return (saved.pendingOutbound ?? []).isEmpty && saved.stagedInbound.isEmpty
    }
}

/// Library content compared across devices. Library identities and type
/// aliases are intentionally local.
private func librarySnapshot(_ repository: SQLiteLibraryRepository) async throws -> [String: Data] {
    let changes = try await repository.resourceRevisionSnapshot().enumerated().map { index, resource in
        LibraryChange(cursor: Int64(index + 1), transactionID: UUID(), sequence: index, eventType: "snapshot",
            resourceType: resource.resourceType, resourceID: resource.resourceID, revision: resource.revision,
            isTombstone: resource.isDeleted, occurredAt: resource.updatedAt)
    }
    let records = try await SQLiteLibrarySyncAdapter(repository: repository).encode(changes: changes, deviceID: "snapshot")
    // A review's `sequence` is its local journal position on each device.
    let localSequence = /"sequence":[0-9]+/
    return Dictionary(records.filter { !$0.isTombstone && $0.resourceKind != "library"
        && $0.resourceKind != "portableTypeMapping" }.map { record in
            guard record.resourceKind == "review" else { return (record.syncKey, record.payload) }
            let text = String(decoding: record.payload, as: UTF8.self).replacing(localSequence, with: "")
            return (record.syncKey, Data(text.utf8))
        }, uniquingKeysWith: { _, last in last })
}

private func basicItem(_ text: String, deckID: UUID?) -> Item {
    Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
        FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Q \(text)")),
        FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("A \(text)")),
    ], deckID: deckID)
}

/// A content-unique PNG: valid magic bytes followed by an index.
private func uniquePNG(_ index: Int) -> Data {
    Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        + Data("neoanki-simulation-\(index)".utf8)
}

private struct ImportCampaign {
    var cards: Int
    var media: Int
    var pacing: CloudRequestPacingPolicy
    var quota: SimulationCloud.Quota
    var studyRounds: Int
    var interruptRound: Int
    var deliveryBound: Int
    var maxRounds: Int
}

private struct PendingDelivery {
    let cardID: UUID
    let from: String
    let round: Int
}

private func runImportCampaign(_ campaign: ImportCampaign) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("bulk-sync-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    // Media reservations expire against wall time, so start the virtual clock now.
    let clock = SimulationClock(origin: Date())
    let cloud = SimulationCloud(quota: campaign.quota)
    var mac = try await SimulatedDevice.make("mac", root: root, cloud: cloud, clock: clock, pacing: campaign.pacing)
    let phone = try await SimulatedDevice.make("phone", root: root, cloud: cloud, clock: clock, pacing: campaign.pacing)

    // Six cards both devices study during the import: the phone owns three
    // and the Mac owns three, so each card has one expected final state.
    let studyDeck = try await mac.repository.createDeck(Deck(name: "Daily study"))
    for index in 0..<6 {
        _ = try await mac.repository.createItem(basicItem("study \(index)", deckID: studyDeck.id), asOf: clock.now())
    }
    let studyCards = try await mac.repository.cards().map(\.id).sorted { $0.uuidString < $1.uuidString }
    await mac.service.start()
    await phone.service.start()

    func round(_ macService: OfflineFirstSyncService, _ phoneService: OfflineFirstSyncService) async {
        clock.advance(by: 1)
        async let macRound: Void = macService.synchronizeAndWait()
        async let phoneRound: Void = phoneService.synchronizeAndWait()
        _ = await (macRound, phoneRound)
    }
    for _ in 0..<30 where (try? await phone.repository.cards().count) != studyCards.count {
        await round(mac.service, phone.service)
    }
    #expect(try await phone.repository.cards().count == studyCards.count)

    // Import on the Mac: text cards in bulk plus image items with attachments.
    let importDeck = try await mac.repository.createDeck(Deck(name: "Imported course"))
    let occlusion = try ItemTypeStudioDraft.newImageOcclusion().candidateItemType()
    _ = try await mac.repository.createItemType(occlusion)
    var mediaHashes: [String] = []
    for index in 0..<campaign.media {
        let image = try await mac.repository.reserveMedia(data: uniquePNG(index), kind: .image,
            altText: "Diagram \(index)", reservationID: UUID(), asOf: clock.now()).reference
        mediaHashes.append(image.assetHash)
        var content = ImageOcclusionContent(image: image)
        content.addMask(rect: .init(x: 0.1, y: 0.1, width: 0.3, height: 0.2))
        _ = try await mac.repository.createItem(Item(itemTypeID: occlusion.id,
            fields: [.init(fieldID: occlusion.fields[0].id, value: .imageOcclusion(content))], deckID: importDeck.id),
            asOf: clock.now())
    }
    let textCards = max(0, campaign.cards - campaign.media)
    for chunk in stride(from: 0, to: textCards, by: 500) {
        let operations = (chunk..<min(chunk + 500, textCards)).map {
            ItemBulkOperation(operationID: "import-\($0)", action: .create(basicItem("import \($0)", deckID: importDeck.id)))
        }
        _ = try await mac.repository.performBulkItemOperations(operations, asOf: clock.now())
    }

    var pending: [PendingDelivery] = []
    var deliveryRounds: [Int] = []
    var phoneOrMac = false
    var completedRound: Int?
    for number in 1...campaign.maxRounds {
        if number <= campaign.studyRounds {
            // Alternate devices; every third action is an undo of a fresh grade.
            phoneOrMac.toggle()
            let source = phoneOrMac ? phone : mac
            let owned = phoneOrMac ? Array(studyCards.prefix(3)) : Array(studyCards.suffix(3))
            let cardID = owned[number % owned.count]
            let review = try await source.repository.submitReview(cardID: cardID, rating: number % 2 == 0 ? .good : .hard,
                asOf: clock.now(), durationMilliseconds: 800)
            if number % 3 == 0 { try await source.repository.revertReview(id: review.reviewLogID, asOf: clock.now()) }
            pending.append(PendingDelivery(cardID: cardID, from: source.name, round: number))
        }
        if number == campaign.interruptRound {
            try await mac.relaunch(root: root, cloud: cloud, clock: clock, pacing: campaign.pacing)
        }
        await round(mac.service, phone.service)

        var stillPending: [PendingDelivery] = []
        for delivery in pending {
            let (source, destination) = delivery.from == "phone" ? (phone, mac) : (mac, phone)
            let expected = try await source.repository.card(id: delivery.cardID).memory
            let received = try? await destination.repository.card(id: delivery.cardID).memory
            if received == expected { deliveryRounds.append(number - delivery.round) }
            else { stillPending.append(delivery) }
        }
        pending = stillPending
        for delivery in pending {
            try #require(number - delivery.round <= campaign.deliveryBound,
                "SYNC_BULK_REVIEW_DELIVERY: a \(delivery.from) review waited more than \(campaign.deliveryBound) rounds")
        }
        if number > campaign.studyRounds, pending.isEmpty, try await mac.queueIsEmpty(), try await phone.queueIsEmpty(),
           try await phone.repository.cards().count == mac.repository.cards().count {
            completedRound = number
            break
        }
    }

    let finished = try #require(completedRound, "SYNC_BULK_IMPORT_INCOMPLETE: queues did not drain")
    #expect(deliveryRounds.count >= campaign.studyRounds)
    let violationLog = await cloud.violationLog
    #expect(violationLog.isEmpty, "Devices must not call CloudKit before its retry deadline: \(violationLog.prefix(5))")
    #expect(await cloud.throttles > 0, "The campaign must exercise CloudKit throttling")
    let macSnapshot = try await librarySnapshot(mac.repository)
    let phoneSnapshot = try await librarySnapshot(phone.repository)
    let differing = Set(macSnapshot.keys).symmetricDifference(phoneSnapshot.keys)
        .union(macSnapshot.keys.filter { phoneSnapshot[$0] != nil && phoneSnapshot[$0] != macSnapshot[$0] })
    #expect(differing.isEmpty, "SYNC_BULK_LIBRARY_MISMATCH: \(differing.sorted().prefix(8)) of \(differing.count)")
    #expect(macSnapshot.keys.filter { $0.hasPrefix("review:") }.count >= campaign.studyRounds)
    let phoneMedia = try #require(await phone.repository.mediaStore())
    for hash in mediaHashes {
        let reference = MediaRef(kind: .image, assetHash: hash, fileExtension: "png")
        let file = try await phoneMedia.resolve(reference)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
    #expect(await mac.service.issues().isEmpty)
    #expect(await phone.service.issues().isEmpty)

    // Metrics stay local, aggregate, and include the paced bulk work.
    let report = try #require(await mac.service.diagnosticsReport())
    #expect(report.contains("upload:"))
    #expect(report.contains("Review delivery:"))
    #expect(report.contains("Last bulk transfer: finished"))
    #expect(!report.contains(studyCards[0].uuidString))
    let metrics = try #require(await mac.metadata.loadTransferMetrics())
    #expect((metrics.operations["upload"]?.deferrals ?? 0) > 0, "Bulk uploads must be paced")
    #expect(metrics.lastBulkTransfer?.finishedAt != nil)
    #expect(metrics.reviewDelivery.count > 0)
    if campaign.media > 1 { #expect(await mac.transport.mediaLookups < campaign.media) }
    print("SYNC_BULK_IMPORT_ROUNDS: \(campaign.cards) cards finished in \(finished) rounds")
    await mac.service.stop()
    await phone.service.stop()
}

// MARK: Scheduler migration

/// A journal the test can append to while the service runs.
private actor MigrationJournal: LibraryChangePersisting {
    private var values: [LibraryChange] = []
    func append(kind: String, ids: [String], revision: Int) {
        let base = values.last?.cursor ?? 0
        values += ids.enumerated().map { index, id in
            LibraryChange(cursor: base + Int64(index + 1), transactionID: UUID(), sequence: index,
                eventType: "update", resourceType: kind, resourceID: id, revision: revision,
                isTombstone: false, occurredAt: .now)
        }
    }
    func currentChangeCursor() async throws -> Int64 { values.last?.cursor ?? 0 }
    func changes(after cursor: Int64, limit: Int) async throws -> [LibraryChange] {
        // Cursors are dense and start at one.
        let start = Int(max(cursor, 0))
        guard start < values.count else { return [] }
        return Array(values[start..<min(start + limit, values.count)])
    }
    func createBackup(at destination: URL) async throws { try Data("backup".utf8).write(to: destination) }
}

/// Encodes each version's revision in the payload, so the server can tell
/// which snapshot of a card arrived.
private actor MigrationAdapter: LibrarySyncAdapter {
    func encode(changes: [LibraryChange], deviceID: String) async throws -> [SyncRecordEnvelope] {
        changes.map {
            SyncRecordEnvelope(id: $0.resourceID, resourceKind: $0.resourceType, revision: $0.revision,
                deviceID: deviceID, order: $0.cursor, isTombstone: false, payload: Data("v\($0.revision)".utf8))
        }
    }
    func applyRemote(_ records: [SyncRecordEnvelope], origin: LibraryChangeOrigin) async throws {}
    func initialMerge(remote: [SyncRecordEnvelope], deviceID: String) async throws -> [SyncRecordEnvelope] { remote }
}

private actor MigrationServer: CloudSyncTransport {
    private(set) var batches: [[SyncRecordEnvelope]] = []
    private var latest: [String: SyncRecordEnvelope] = [:]
    private var throttled = false
    private let metadata: SyncMetadataStore
    init(metadata: SyncMetadataStore) { self.metadata = metadata }
    func setThrottled(_ value: Bool) { throttled = value }
    func start() async throws {}
    func stop() async {}
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] { [] }
    func enqueue(_ records: [SyncRecordEnvelope]) async throws {
        if throttled {
            throw NSError(domain: CKErrorDomain, code: CKError.Code.requestRateLimited.rawValue,
                          userInfo: [CKErrorRetryAfterKey: 30.0])
        }
        batches.append(records)
        for record in records { latest[record.syncKey] = record }
        try await metadata.acknowledge(records)
    }
    func payload(_ key: String) -> Data? { latest[key]?.payload }
    func resetBatches() { batches = [] }
}

private func runMigrationCampaign(cards: Int) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("bulk-migration-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let clock = SimulationClock(origin: Date(timeIntervalSince1970: 1_800_000_000))
    let journal = MigrationJournal()
    let metadata = SyncMetadataStore(directory: root)
    try await metadata.save(SyncMetadata(didCreateInitialBackup: true, didCompleteInitialMerge: true))
    let server = MigrationServer(metadata: metadata)
    let service = OfflineFirstSyncService(repository: journal, adapter: MigrationAdapter(), transport: server,
        metadataStore: metadata, timing: clock.timing, pacing: .standard, backupURL: { root.appendingPathComponent("b") })
    let ids = (0..<cards).map { String(format: "card-%06d", $0) }

    func drain() async throws {
        for _ in 0..<(cards / 100 + 50) {
            clock.advance(by: 5)
            await service.synchronizeAndWait()
            if (try await metadata.load().pendingOutbound ?? []).isEmpty { return }
        }
        Issue.record("SYNC_BULK_MIGRATION_INCOMPLETE")
    }

    // The cards are already in iCloud before the migration.
    await journal.append(kind: "card", ids: ids, revision: 1)
    try await drain()
    await server.resetBatches()

    // First replay pass while CloudKit throttles the upload queue.
    await server.setThrottled(true)
    clock.advance(by: 60)
    await journal.append(kind: "card", ids: ids, revision: 2)
    await service.synchronizeAndWait()
    let throttledStatus = await service.status()
    let waitingUntil: Date? = switch throttledStatus {
    case let .waitingForCloud(retryAt): retryAt
    case let .reconcilingCardUpdates(_, _, retryAt): retryAt
    default: nil
    }
    guard let retryAt = waitingUntil else {
        let observed = throttledStatus
        let details = await service.diagnosticsReport() ?? ""
        Issue.record("The migration upload must wait for CloudKit: \(observed)\n\(details)")
        return
    }
    // The second pass and new study history are staged by the retry, which
    // CloudKit throttles again.
    await journal.append(kind: "card", ids: ids, revision: 3)
    let reviews = (0..<5).map { "review-\($0)" }
    await journal.append(kind: "review", ids: reviews, revision: 1)
    clock.advance(by: retryAt.timeIntervalSince(clock.now()) + 1)
    await service.synchronizeAndWait()
    let queued = try await metadata.load().pendingOutbound ?? []
    #expect(queued.count == cards + reviews.count, "SYNC_BULK_COALESCING: one snapshot per card")
    #expect(Set(queued.filter { $0.resourceKind == "card" }.map(\.revision)) == [3])

    await server.setThrottled(false)
    try await drain()
    let batches = await server.batches
    let sent = batches.flatMap { $0 }
    #expect(sent.filter { $0.resourceKind == "card" }.count == cards, "Superseded snapshots must not be sent")
    #expect(batches.count == (cards + reviews.count + 199) / 200)
    #expect(batches.first.map { Array($0.prefix(reviews.count)).allSatisfy(\.isReviewHistory) } == true,
            "Study history goes ahead of migrated snapshots")
    for id in [ids[0], ids[cards / 2], ids[cards - 1]] {
        #expect(await server.payload("card:\(id)") == Data("v3".utf8))
    }
    let metrics = try #require(await metadata.loadTransferMetrics())
    #expect(metrics.supersededCardSnapshots == cards)
    #expect(metrics.operations["upload"]?.throttles == 2)
    await service.stop()
}

struct BulkSyncSimulationTests {
    /// PR-lane scale: a few hundred cards, enough batches to exercise pacing.
    @Test(.timeLimit(.minutes(5)))
    func bulkImportKeepsReviewsAndUndosFlowingUnderThrottling() async throws {
        try await runImportCampaign(ImportCampaign(
            cards: 1_000, media: 12,
            pacing: CloudRequestPacingPolicy(burst: 6, requestsPerSecond: 2, priorityReserve: 3,
                                             bulkBackoffBase: 2, bulkBackoffLimit: 20, successesPerRecovery: 5),
            quota: .init(burst: 20, perSecond: 6, retryAfter: 5, forcedThrottleEvery: 41),
            studyRounds: 12, interruptRound: 5, deliveryBound: 12, maxRounds: 200))
    }

    @Test(.timeLimit(.minutes(5)))
    func schedulerMigrationCoalescesSupersededSnapshots() async throws {
        try await runMigrationCampaign(cards: 2_010)
    }

    /// Full scale from the December 2026 investigation. Extended lane only.
    @Test(.timeLimit(.minutes(30)))
    func fullScaleBulkImportCampaign() async throws {
        try await runImportCampaign(ImportCampaign(
            cards: 20_000, media: 60, pacing: .standard,
            quota: .init(burst: 60, perSecond: 10, retryAfter: 10, forcedThrottleEvery: 97),
            studyRounds: 40, interruptRound: 25, deliveryBound: 25, maxRounds: 2_000))
    }

    @Test(.timeLimit(.minutes(30)))
    func fullScaleBulkMigrationCampaign() async throws {
        try await runMigrationCampaign(cards: 20_100)
    }
}
