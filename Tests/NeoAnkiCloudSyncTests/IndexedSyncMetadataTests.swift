import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiTestSupport
import Testing
import os

@testable import NeoAnkiCloudSync

private struct InjectedWriteFailure: Error {}

/// Everything a store holds except the device identity, comparable across
/// store instances and storage formats.
private struct StoreContents: Equatable {
    var token: Data?
    var cursor: Int64
    var staged: [SyncRecordEnvelope]
    var pending: [SyncRecordEnvelope]?
    var baseline: [String: SyncRecordEnvelope]
    /// Issues and copies without their generated identifiers and dates, so
    /// independent runs of the same steps compare equal.
    var issues: [String]
    var copies: [String]?
    var backup: Bool?
    var merge: Bool?
    var confirmation: Set<String>?
    var prioritized: Set<String>?

    init(_ store: SyncMetadataStore) async throws {
        let metadata = try await store.load()
        self.init(metadata, baseline: try await store.allBaseline())
    }

    init(_ metadata: SyncMetadata, baseline: [String: SyncRecordEnvelope]) {
        token = metadata.libraryZoneChangeToken
        cursor = metadata.outboundCursor
        staged = metadata.stagedInbound
        pending = metadata.pendingOutbound
        self.baseline = baseline
        func describe(_ copy: SyncConflictCopy?) -> String {
            guard let copy else { return "-" }
            return "\(copy.resourceKind)/\(copy.originalResourceID)/\(copy.sourceDeviceID)/\(copy.payload.base64EncodedString())"
                + "/\(copy.wasTombstone)/\(copy.acceptedWasTombstone)"
        }
        issues = metadata.issues.map {
            "\($0.kind)|\($0.resourceID)|\($0.summary)|\($0.detail ?? "")|\(String(describing: $0.cause))|\(describe($0.conflictCopy))"
        }
        copies = metadata.resolvedConflictCopies?.map { describe($0) }
        backup = metadata.didCreateInitialBackup
        merge = metadata.didCompleteInitialMerge
        confirmation = metadata.inboundNeedingConfirmation
        prioritized = metadata.prioritizedCardKeys
    }
}

/// Collects every durable metadata write and can fail a chosen one.
private final class WriteLog: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (writes: [SyncMetadataWrite](), failAt: Int?.none,
                                                              cancelAfterChunk: Int?.none))

    var writes: [SyncMetadataWrite] { state.withLock { $0.writes } }
    func failWrite(number: Int?) { state.withLock { $0.failAt = number } }
    func cancelAfterChunk(_ number: Int?) { state.withLock { $0.cancelAfterChunk = number } }
    func reset() { state.withLock { $0.writes = [] } }

    @Sendable func observe(_ write: SyncMetadataWrite) throws {
        let (fail, cancel) = state.withLock { state -> (Bool, Bool) in
            state.writes.append(write)
            let chunks = state.writes.filter { $0.kind == .migrationChunk }.count
            return (state.failAt == state.writes.count,
                    write.kind == .migrationChunk && state.cancelAfterChunk == chunks)
        }
        if fail { throw InjectedWriteFailure() }
        // Simulates an iOS background expiry arriving while a chunk commits.
        if cancel { withUnsafeCurrentTask { $0?.cancel() } }
    }
}

private func record(_ kind: String, _ id: String, order: Int64, revision: Int = 1, device: String = "mac",
                    tombstone: Bool = false, bytes: Int = 24, file: URL? = nil) -> SyncRecordEnvelope {
    let asset = file.map { _ in
        SyncAssetDescriptor(hash: id, byteSize: 5, signature: id, fileExtension: "png", contentType: "image")
    }
    return SyncRecordEnvelope(id: id, resourceKind: kind, revision: revision, deviceID: device, order: order,
        // Distinct bodies: a binary property list stores identical values once.
        isTombstone: tombstone, payload: tombstone ? Data()
            : Data("\(kind):\(id):\(revision):".utf8) + Data(repeating: UInt8(truncatingIfNeeded: order), count: bytes),
        asset: asset, stagedFileURL: file)
}

/// A legacy file with every field populated, including assets saved with
/// the absolute paths that releases before 1.0.3xx wrote.
private func legacyFixture(in directory: URL, baselineCount: Int, prioritized: Set<String>?) throws -> SyncMetadata {
    let inbound = directory.appendingPathComponent("inbound-assets")
    let outbound = directory.appendingPathComponent("outbound-assets")
    try FileManager.default.createDirectory(at: inbound, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outbound, withIntermediateDirectories: true)
    let inboundFile = inbound.appendingPathComponent(UUID().uuidString)
    let outboundFile = outbound.appendingPathComponent(UUID().uuidString)
    try Data("image".utf8).write(to: inboundFile)
    try Data("image".utf8).write(to: outboundFile)
    var baseline: [String: SyncRecordEnvelope] = [:]
    for index in 0..<baselineCount {
        let kind = ["card", "review", "item", "media"][index % 4]
        let value = record(kind, "id-\(index)", order: Int64(index), tombstone: index % 97 == 0, bytes: 64)
        baseline[value.syncKey] = value
    }
    let staged = (0..<300).map { record("card", "staged-\($0)", order: Int64($0), device: "phone") }
        + [record("media", "inbound-image", order: 301, file: inboundFile)]
    // Two versions of one deck and an undo after its review keep their order.
    let pending = [record("deck", "deck", order: 1), record("deck", "deck", order: 2, revision: 2)]
        + (0..<400).map { record("review", "review-\($0)", order: Int64(3 + $0)) }
        + [record("reviewRevert", "undo", order: 500), record("media", "outbound-image", order: 501, file: outboundFile)]
    let copy = SyncConflictCopy(resourceKind: "item", originalResourceID: "item-1", sourceDeviceID: "mac",
                                payload: Data([1, 2, 3]))
    var metadata = SyncMetadata(
        libraryZoneChangeToken: Data([9, 9]), deviceID: "legacy-device", outboundCursor: 12_345,
        stagedInbound: staged, pendingOutbound: pending, serverBaseline: baseline,
        issues: [SyncIssue(kind: .itemConflict, resourceID: "item-1", summary: "Preserved", conflictCopy: copy),
                 SyncIssue(kind: .invalidRemoteChange, resourceID: "sync-batch", summary: "Failed", cause: .invalidData)],
        resolvedConflictCopies: [SyncConflictCopy(resourceKind: "deck", originalResourceID: "deck-0",
                                                  sourceDeviceID: "phone", payload: Data([4]))],
        didCreateInitialBackup: true, didCompleteInitialMerge: true)
    metadata.inboundNeedingConfirmation = Set(staged.prefix(17).map(\.syncKey))
    metadata.prioritizedCardKeys = prioritized
    try writeLegacySyncMetadata(metadata, in: directory)
    return metadata
}

/// Writes `metadata` exactly as releases through 1.0.708 stored it.
func writeLegacySyncMetadata(_ metadata: SyncMetadata, in directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try PropertyListEncoder().encode(metadata)
        .write(to: directory.appendingPathComponent("cloud-sync-metadata.plist"), options: .atomic)
}

private func temporaryDirectory() -> URL {
    TestTemporaryDirectory.url.appendingPathComponent("indexed-sync-\(UUID().uuidString)")
}

struct IndexedSyncMetadataMigrationTests {
    @Test(arguments: [Set<String>?.none, Set(["card:staged-1"])])
    func migratedStoreEqualsTheLegacyFileReadByTheLegacyReader(prioritized: Set<String>?) async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try legacyFixture(in: directory, baselineCount: 5_000, prioritized: prioritized)
        let legacyFile = directory.appendingPathComponent("cloud-sync-metadata.plist")
        // The oracle is the unchanged property-list reader of earlier releases.
        let reference = SyncMetadataStore(directory: directory, format: .propertyList)
        let expected = try await StoreContents(reference)
        let legacyDevice = try await reference.load().deviceID
        #expect(expected.baseline.count == 5_000)

        let log = WriteLog()
        let indexed = SyncMetadataStore(directory: directory, observeWrite: log.observe)
        let migrated = try await StoreContents(indexed)
        #expect(migrated == expected)
        #expect(try await indexed.load().deviceID == legacyDevice)
        #expect(try await indexed.load().serverBaseline == nil)
        #expect(!FileManager.default.fileExists(atPath: legacyFile.path), "The original is removed after commit")
        #expect(log.writes.last?.kind == .migrationFinish)
        // Staged files resolve into this installation and still exist.
        for file in (migrated.staged + (migrated.pending ?? [])).compactMap(\.stagedFileURL) {
            #expect(file.path.hasPrefix(directory.path))
            #expect(FileManager.default.fileExists(atPath: file.path))
        }

        // A second instance reads the same content from the rows alone.
        let reopened = SyncMetadataStore(directory: directory)
        #expect(try await StoreContents(reopened) == expected)
        #expect(try await reopened.baseline(for: ["card:id-0", "review:id-1", "missing"])
                == ["card:id-0": try #require(expected.baseline["card:id-0"]),
                    "review:id-1": try #require(expected.baseline["review:id-1"])])
    }

    @Test func interruptedMigrationResumesAfterItsLastCommittedChunk() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try legacyFixture(in: directory, baselineCount: 5_000, prioritized: nil)
        let legacyFile = directory.appendingPathComponent("cloud-sync-metadata.plist")
        let original = try Data(contentsOf: legacyFile)
        let expected = try await StoreContents(SyncMetadataStore(directory: directory, format: .propertyList))
        let rows = 5_000 + 301 + 404 + 2 + 1 + 17
        let chunks = (rows + SyncMetadataStore.migrationChunkRows - 1) / SyncMetadataStore.migrationChunkRows
        #expect(chunks >= 3)

        // An iOS background expiry cancels the work after the first chunk.
        let log = WriteLog()
        log.cancelAfterChunk(1)
        let expiring = SyncMetadataStore(directory: directory, observeWrite: log.observe)
        await #expect(throws: CancellationError.self) {
            try await Task { try await expiring.load() }.value
        }
        #expect(log.writes.map(\.kind) == [.migrationChunk])
        #expect(try Data(contentsOf: legacyFile) == original, "The original stays until the migration commits")

        // The next wake resumes, re-encoding and writing only the rest.
        let resumedLog = WriteLog()
        let resumed = SyncMetadataStore(directory: directory, observeWrite: resumedLog.observe)
        #expect(try await StoreContents(resumed) == expected)
        #expect(resumedLog.writes.filter { $0.kind == .migrationChunk }.count == chunks - 1)
        #expect(resumedLog.writes.last?.kind == .migrationFinish)
        #expect(!FileManager.default.fileExists(atPath: legacyFile.path))
    }

    @Test func aFailedMigrationWriteFallsBackToTheIntactLegacyFileAndRetriesLater() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try legacyFixture(in: directory, baselineCount: 5_000, prioritized: nil)
        let legacyFile = directory.appendingPathComponent("cloud-sync-metadata.plist")
        let expected = try await StoreContents(SyncMetadataStore(directory: directory, format: .propertyList))

        // The second chunk cannot commit (for example, the disk is full).
        let log = WriteLog()
        log.failWrite(number: 2)
        let failing = SyncMetadataStore(directory: directory, observeWrite: log.observe)
        #expect(try await StoreContents(failing) == expected, "Sync keeps working from the original file")
        #expect(FileManager.default.fileExists(atPath: legacyFile.path))
        // Changes in this session go to the original file, never lost.
        try await failing.advanceCursor(to: 20_000)
        #expect(try PropertyListDecoder().decode(SyncMetadata.self, from: Data(contentsOf: legacyFile))
                .outboundCursor == 20_000)

        // The next launch converts the changed file from the start.
        var updated = expected
        updated.cursor = 20_000
        let retried = SyncMetadataStore(directory: directory)
        #expect(try await StoreContents(retried) == updated)
        #expect(!FileManager.default.fileExists(atPath: legacyFile.path))
    }

    @Test func aChangedLegacyFileRestartsAPartialMigrationWithoutLeftovers() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try legacyFixture(in: directory, baselineCount: 5_000, prioritized: nil)
        let log = WriteLog()
        log.cancelAfterChunk(1)
        let expiring = SyncMetadataStore(directory: directory, observeWrite: log.observe)
        await #expect(throws: CancellationError.self) { try await Task { try await expiring.load() }.value }

        // An older release ran in between and rewrote the file smaller.
        let replacement = SyncMetadata(deviceID: "older", outboundCursor: 7,
            serverBaseline: ["card:only": record("card", "only", order: 1)])
        try writeLegacySyncMetadata(replacement, in: directory)
        let restarted = SyncMetadataStore(directory: directory)
        #expect(try await StoreContents(restarted) == StoreContents(replacement, baseline: replacement.serverBaseline!))
    }

    @Test func unreadableLegacyMetadataIsKeptAndNeverReplacedByAnEmptyStore() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacyFile = directory.appendingPathComponent("cloud-sync-metadata.plist")
        try Data("truncated".utf8).write(to: legacyFile)
        let store = SyncMetadataStore(directory: directory)
        await #expect(throws: DecodingError.self) { try await store.load() }
        await #expect(throws: DecodingError.self) { try await store.advanceCursor(to: 1) }
        #expect(try Data(contentsOf: legacyFile) == Data("truncated".utf8))
    }

    @Test func aLegacyFileSavedAfterTheConversionWinsAfterADowngrade() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try legacyFixture(in: directory, baselineCount: 100, prioritized: nil)
        // Stays open, so closing it cannot touch the database after the older file.
        let converted = SyncMetadataStore(directory: directory)
        _ = try await converted.load()
        // An older release ran afterwards, started from its own file, and saved.
        try await Task.sleep(for: .milliseconds(20))
        let older = SyncMetadata(deviceID: "older", outboundCursor: 99,
            serverBaseline: ["card:after": record("card", "after", order: 1)])
        try writeLegacySyncMetadata(older, in: directory)
        let upgraded = SyncMetadataStore(directory: directory)
        let contents = try await StoreContents(upgraded)
        #expect(contents == StoreContents(older, baseline: older.serverBaseline!))
        // Ordinary relaunches keep the converted store.
        try await upgraded.advanceCursor(to: 100)
        let relaunched = try await SyncMetadataStore(directory: directory).load()
        #expect(relaunched.outboundCursor == 100)
        withExtendedLifetime(converted) {}
    }

    @Test func exportRestoresTheLegacyFormatForOlderReleases() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try legacyFixture(in: directory, baselineCount: 200, prioritized: ["card:staged-2"])
        let store = SyncMetadataStore(directory: directory)
        let migrated = try await StoreContents(store)
        try await store.exportLegacyPropertyList()
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("cloud-sync-metadata.sqlite").path))
        let legacy = SyncMetadataStore(directory: directory, format: .propertyList)
        #expect(try await StoreContents(legacy) == migrated)
    }
}

struct IndexedSyncMetadataWriteTests {
    /// The same history-growing sequence in both formats. The legacy format
    /// rewrites everything each time; indexed writes stay proportional to
    /// the change.
    @Test func eachChangeWritesOnlyItsRowsAsTheHistoryGrows() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        func run(_ format: SyncMetadataStore.Format) async throws -> [SyncMetadataWrite] {
            let log = WriteLog()
            let store = SyncMetadataStore(directory: directory.appendingPathComponent("\(format)"), format: format,
                                          observeWrite: log.observe)
            try await store.save(SyncMetadata(deviceID: "mac", didCreateInitialBackup: true, didCompleteInitialMerge: true))
            for page in 0..<40 {
                let base = Int64(page * 500)
                // A review cycle: queue, upload, acknowledge.
                let reviews = (0..<500).map { record("review", "r-\(base + Int64($0))", order: base + Int64($0), bytes: 256) }
                try await store.appendOutgoing(reviews, cursor: base + 500)
                try await store.acknowledge(reviews, outgoing: reviews)
                // A received page staged and applied.
                let incoming = [record("card", "c-\(page)", order: base, device: "phone", bytes: 256)]
                try await store.receiveZonePage(incoming, token: Data([UInt8(page)]))
                _ = try await store.completeIncoming(incoming, metadata: try await store.load())
            }
            #expect(try await store.allBaseline().count == 40 * 501)
            return log.writes
        }
        let legacy = try await run(.propertyList)
        let indexed = try await run(.indexed)
        #expect(legacy.count == indexed.count)
        print("SYNC_METADATA_WRITES legacy=\(legacy.prefix(6).map(\.bytes)) … \(legacy.suffix(4).map(\.bytes))"
              + " indexed=\(indexed.prefix(6).map(\.bytes)) … \(indexed.suffix(4).map(\.bytes))")
        // History grew 40-fold. The legacy file grew with it ...
        #expect(try #require(legacy.last).bytes > 20 * legacy[1].bytes)
        // ... while an indexed change writes the same amount on the last page
        // as on the first, and its checkpoint stays tiny.
        let firstPage = indexed[1...4].map(\.bytes), lastPage = indexed.suffix(4).map(\.bytes)
        // (Identifiers grow by a few characters; the bodies do not.)
        for (first, last) in zip(firstPage, lastPage) { #expect(Double(last) <= Double(first) * 1.1 + 512) }
        #expect(indexed.allSatisfy { $0.checkpointBytes < 2_048 })
        #expect(indexed.reduce(0) { $0 + $1.bytes } * 10 < legacy.reduce(0) { $0 + $1.bytes })
        print("SYNC_METADATA_BYTES legacy=\(legacy.reduce(0) { $0 + $1.bytes }) indexed=\(indexed.reduce(0) { $0 + $1.bytes })")
    }

    @Test func repeatedLoadsAndStatusSummariesReadNothingFromDisk() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = WriteLog()
        let store = SyncMetadataStore(directory: directory, observeWrite: log.observe)
        let cards = (0..<2_000).map { record("card", "card-\($0)", order: Int64($0)) }
        try await store.appendOutgoing(cards, cursor: 2_000)
        try await store.acknowledge(cards, outgoing: [])
        let reads = await store.fullReads
        let writes = log.writes.count
        for _ in 0..<500 {
            _ = try await store.load()
            let summary = try await store.queueSummary()
            #expect(summary.cardUpdateBacklog?.uploads == 2_000)
        }
        #expect(await store.fullReads == reads, "Status polling must not decode stored queues")
        #expect(log.writes.count == writes, "Status polling must not write")
        // Another connection's commit is still noticed.
        try await SyncMetadataStore(directory: directory).advanceCursor(to: 3_000)
        #expect(try await store.load().outboundCursor == 3_000)
        #expect(await store.fullReads == reads + 1)
    }

    /// Kills each change at every one of its writes. The committed state never
    /// diverges from memory, a fault in a single-write step leaves the
    /// previous state, and retrying converges on the fault-free result.
    @Test func everyFailedWriteRollsBackAtomicallyAndRetryConverges() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let card = record("card", "card", order: 2)
        let remote = record("card", "card", order: 9, revision: 3, device: "phone")
        let confirmed = record("card", "card", order: 10, revision: 4, device: "phone")
        let deck = record("deck", "deck", order: 1)
        let review = record("review", "review", order: 3)
        let newerCard = record("card", "card", order: 4, revision: 2)
        let conflictServer = record("item", "item", order: 11, revision: 5, device: "phone")
        let conflictLocal = record("item", "item", order: 5, revision: 2)
        let steps: [(String, @Sendable (SyncMetadataStore) async throws -> Void)] = [
            ("save", { try await $0.save(SyncMetadata(deviceID: "mac", didCreateInitialBackup: true, didCompleteInitialMerge: true)) }),
            ("append", { try await $0.appendOutgoing([deck, card, review], cursor: 3) }),
            ("receive page", { try await $0.receiveZonePage([remote], token: Data([1])) }),
            ("begin upload", { _ = try await $0.beginUpload([card]) }),
            ("acknowledge", { try await $0.acknowledge([card, review], outgoing: [card, review]) }),
            ("end upload", { await $0.endUpload([card]) }),
            ("confirm", { try await $0.confirmIncoming([remote], current: [confirmed]) }),
            ("complete", { store in _ = try await store.completeIncoming([confirmed], metadata: try await store.load()) }),
            ("append newer", { try await $0.appendOutgoing([newerCard, conflictLocal], cursor: 5) }),
            ("compact", { _ = try await $0.compactPendingCardUpdates() }),
            ("finish outgoing", { try await $0.finishOutgoing([deck]) }),
            ("conflict", { try await $0.receiveConflicts([(local: conflictLocal, server: conflictServer)]) }),
            ("apply", { try await $0.finishApplying([conflictServer], journalCursor: 6) }),
            ("issue", { _ = try await $0.updateIssues { $0.append(SyncIssue(kind: .mediaFailure, resourceID: "m", summary: "x")) } }),
            ("activity stage", { try await $0.stageUpload([review]) }),
            ("activity finish", { try await $0.finishUpload([review], through: 7) }),
        ]
        func run(_ directory: URL, failing write: Int?) async throws -> (StoreContents, failures: Int) {
            let log = WriteLog()
            log.failWrite(number: write)
            let store = SyncMetadataStore(directory: directory, observeWrite: log.observe)
            var failures = 0
            for (name, step) in steps {
                let before = try await StoreContents(store)
                let writesBefore = log.writes.count
                do { try await step(store) }
                catch is InjectedWriteFailure {
                    failures += 1
                    let inMemory = try await StoreContents(store)
                    // A process killed here relaunches into exactly this state.
                    let relaunched = try await StoreContents(SyncMetadataStore(directory: directory))
                    #expect(relaunched == inMemory, "\(name): memory and disk diverged")
                    if log.writes.count == writesBefore + 1 { #expect(inMemory == before, "\(name): partial write") }
                    log.failWrite(number: nil)
                    try await step(store)
                }
            }
            return (try await StoreContents(store), failures)
        }
        let (reference, _) = try await run(root.appendingPathComponent("reference"), failing: nil)
        let referenceWrites = try await {
            let log = WriteLog()
            let store = SyncMetadataStore(directory: root.appendingPathComponent("count"), observeWrite: log.observe)
            for (_, step) in steps { try await step(store) }
            return log.writes.count
        }()
        #expect(referenceWrites >= 12)
        #expect(reference.cursor == 7)
        #expect(reference.baseline["card:card"] == confirmed)
        var write = 1
        while true {
            let (result, failures) = try await run(root.appendingPathComponent("fault-\(write)"), failing: write)
            if failures == 0 { break }
            #expect(result == reference, "Retry after a failure at write \(write) diverged")
            write += 1
        }
        #expect(write > referenceWrites, "A failure must have been injected at every write")
    }

    @Test func queueOrderIsPreservedAcrossMiddleRemovalsAndReplacements() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SyncMetadataStore(directory: directory)
        var expected = (0..<50).map { record("deck", "d\($0)", order: Int64($0)) }
        var metadata = SyncMetadata(deviceID: "mac", pendingOutbound: expected)
        try await store.save(metadata)
        // Remove from the middle, replace in place, insert at the front.
        expected.remove(at: 10)
        expected[20] = record("deck", "replacement", order: 99)
        expected.insert(record("deck", "front", order: -1), at: 0)
        expected.append(record("deck", "tail", order: 100))
        metadata = try await store.load()
        metadata.pendingOutbound = expected
        try await store.save(metadata)
        #expect(try await SyncMetadataStore(directory: directory).load().pendingOutbound == expected)
        // Many inserts into the same gap fall back to renumbering.
        for round in 0..<70 {
            expected.insert(record("deck", "squeeze-\(round)", order: 0), at: 1)
            metadata.pendingOutbound = expected
            try await store.save(metadata)
        }
        #expect(try await SyncMetadataStore(directory: directory).load().pendingOutbound == expected)
    }

    /// A change is a diff against the rows it read. If another connection
    /// to the same file commits first, that diff must not be written.
    @Test func aChangeComputedBeforeAnotherConnectionCommittedIsNotWritten() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("cloud-sync-metadata.sqlite")
        let first = try IndexedSyncMetadata(url: url)
        let second = try IndexedSyncMetadata(url: url)
        let read = try first.dataVersion()
        try second.apply(IndexedSyncMetadata.Commit(insertedRows: [(.pending, 1, Data([1]))]), beforeCommit: {})
        #expect(throws: IndexedSyncMetadata.ConcurrentChange.self) {
            try first.apply(IndexedSyncMetadata.Commit(insertedRows: [(.pending, 2, Data([2]))]),
                            expectedDataVersion: read, beforeCommit: {})
        }
        #expect(try first.count("entries") == 1, "The stale change was rolled back")
        // Recomputed against the current rows, it commits.
        let current = try first.dataVersion()
        #expect(current != read)
        try first.apply(IndexedSyncMetadata.Commit(insertedRows: [(.pending, 2, Data([2]))]),
                        expectedDataVersion: current, beforeCommit: {})
        #expect(try second.count("entries") == 2)
        // A connection's own commits do not count as another connection's.
        try first.apply(IndexedSyncMetadata.Commit(insertedRows: [(.pending, 3, Data([3]))]),
                        expectedDataVersion: current, beforeCommit: {})
        #expect(try first.count("entries") == 3)
    }

    /// Two stores on one directory (for example, a sync service restarted
    /// while the previous one finishes a write) keep each other's changes.
    @Test func twoStoresOnOneDirectoryKeepEachOthersChanges() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = SyncMetadataStore(directory: directory)
        let second = SyncMetadataStore(directory: directory)
        try await first.save(SyncMetadata(deviceID: "mac", pendingOutbound: []))
        var expected: [SyncRecordEnvelope] = []
        for index in 0..<20 {
            let value = record("review", "r\(index)", order: Int64(index))
            try await (index.isMultiple(of: 2) ? first : second).appendOutgoing([value], cursor: Int64(index + 1))
            expected.append(value)
        }
        for store in [first, second, SyncMetadataStore(directory: directory)] {
            let metadata = try await store.load()
            #expect(metadata.pendingOutbound == expected)
            #expect(metadata.outboundCursor == 20)
        }
    }
}
