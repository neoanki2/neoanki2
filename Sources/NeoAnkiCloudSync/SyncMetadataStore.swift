import CloudKit
import Foundation
import NeoAnkiApplication
import NeoAnkiCore

public struct SyncMetadata: Codable, Sendable {
    public var engineState: CKSyncEngine.State.Serialization?
    /// Independent cursor for explicit library reads, including missed pushes.
    public var libraryZoneChangeToken: Data?
    public var deviceID: String
    public var outboundCursor: Int64
    public var stagedInbound: [SyncRecordEnvelope]
    public var pendingOutbound: [SyncRecordEnvelope]?
    /// The last version iCloud accepted for each record. `load()` leaves this
    /// `nil`: the history lives in indexed rows and is read by key with
    /// `SyncMetadataStore.baseline(for:)`. Legacy property lists carried it here.
    public var serverBaseline: [String: SyncRecordEnvelope]?
    public var issues: [SyncIssue]
    /// Losing versions remain recoverable after automatic conflict resolution.
    /// Optional for backward compatibility with metadata written by older apps.
    public var resolvedConflictCopies: [SyncConflictCopy]?
    public var didCreateInitialBackup: Bool?
    public var didCompleteInitialMerge: Bool?
    /// The receive may have overlapped an upload of this key. Recheck the
    /// current server value before applying the staged version.
    var inboundNeedingConfirmation: Set<String>?
    /// Queued card snapshots carrying a local grade or undo. They upload with
    /// the review records, ahead of any migration or import backlog. `nil` in
    /// metadata written before this field existed; the store then derives the
    /// set once from the queue (see `cardsWithNewGrades`).
    var prioritizedCardKeys: Set<String>?

    public init(
        engineState: CKSyncEngine.State.Serialization? = nil,
        libraryZoneChangeToken: Data? = nil,
        deviceID: String = UUID().uuidString,
        outboundCursor: Int64 = 0,
        stagedInbound: [SyncRecordEnvelope] = [],
        pendingOutbound: [SyncRecordEnvelope]? = nil,
        serverBaseline: [String: SyncRecordEnvelope]? = nil,
        issues: [SyncIssue] = [],
        resolvedConflictCopies: [SyncConflictCopy]? = nil,
        didCreateInitialBackup: Bool? = nil,
        didCompleteInitialMerge: Bool? = nil
    ) {
        self.engineState = engineState
        self.libraryZoneChangeToken = libraryZoneChangeToken
        self.deviceID = deviceID
        self.outboundCursor = outboundCursor
        self.stagedInbound = stagedInbound
        self.pendingOutbound = pendingOutbound
        self.serverBaseline = serverBaseline
        self.issues = issues
        self.resolvedConflictCopies = resolvedConflictCopies
        self.didCreateInitialBackup = didCreateInitialBackup
        self.didCompleteInitialMerge = didCompleteInitialMerge
    }
}

/// One durable metadata write, reported to the test and measurement seam.
struct SyncMetadataWrite: Sendable {
    enum Kind: Sendable, Equatable { case change, migrationChunk, migrationFinish, propertyList }
    let kind: Kind
    /// Encoded bytes handed to storage: the whole file for a property list,
    /// otherwise the changed rows and checkpoint.
    let bytes: Int
    /// Bytes of the rewritten checkpoint, or 0 when it did not change.
    let checkpointBytes: Int
}

/// Summary of the last accepted version of a record, without its payload.
struct SyncBaselineState: Sendable, Equatable {
    let isTombstone: Bool
    let isCardUpdate: Bool

    init(isTombstone: Bool, isCardUpdate: Bool) {
        self.isTombstone = isTombstone
        self.isCardUpdate = isCardUpdate
    }

    init(_ record: SyncRecordEnvelope) {
        self.init(isTombstone: record.isTombstone, isCardUpdate: record.isCardUpdate)
    }

    init(flags: Int64) { self.init(isTombstone: flags & 1 != 0, isCardUpdate: flags & 2 != 0) }
    var flags: Int64 { (isTombstone ? 1 : 0) | (isCardUpdate ? 2 : 0) }
}

/// Queue facts that status polling reads. Recomputed only after a change.
struct SyncQueueSummary: Sendable {
    let depth: SyncQueueDepth
    let mediaUploads: Set<String>
    let mediaDownloads: Set<String>
    let cardUpdateBacklog: (uploads: Int, incoming: Int)?
    let outboundCursor: Int64
}

/// Stores engine state and sync bookkeeping beside, never inside, domain tables.
///
/// Storage is an indexed SQLite database (`cloud-sync-metadata.sqlite`). Each
/// change commits only the rows it touches in one transaction, and `load()`
/// returns an in-memory copy without decoding anything from disk. The legacy
/// property list is converted once, in resumable chunks, and removed only
/// after the converted copy is verified and committed.
public actor SyncMetadataStore {
    typealias Conflict = (local: SyncRecordEnvelope?, server: SyncRecordEnvelope)
    typealias Row<Value> = IndexedSyncMetadata.Row<Value>

    enum Format: Sendable { case indexed, propertyList }

    private enum Storage {
        case indexed(IndexedSyncMetadata)
        /// Legacy whole-file format: tests and the fallback used when the
        /// indexed database cannot be created before a migration completes.
        case propertyList
    }

    private struct Cache {
        var dataVersion: Int64
        /// `false` until the first change commits a checkpoint row.
        var isPersisted: Bool
        var checkpointBytes: Data
        var staged: [Row<SyncRecordEnvelope>]
        var pending: [Row<SyncRecordEnvelope>]
        var issues: [Row<SyncIssue>]
        var conflictCopies: [Row<SyncConflictCopy>]
        var confirmation: Set<String>
        var prioritized: Set<String>
        /// Asset locations resolved for this installation; no baseline.
        var metadata: SyncMetadata
    }

    /// Rows per migration transaction. Small enough that an iOS background
    /// expiry loses at most one chunk of work, large enough to amortize fsync.
    static let migrationChunkRows = 2_000

    private let fileURL: URL
    private let indexedURL: URL
    private let format: Format
    private let stagedAssetDirectory: URL
    private let outboundAssetDirectory: URL
    private let writeMetadata: @Sendable (Data, URL) throws -> Void
    private let observeWrite: (@Sendable (SyncMetadataWrite) throws -> Void)?
    private let encoder = PropertyListEncoder()
    private let decoder = PropertyListDecoder()
    private struct FileVersion: Equatable {
        let inode: UInt64
        let modified: Date
        let size: UInt64
    }
    private var cached: (version: FileVersion, metadata: SyncMetadata)?
    private var storage: Storage?
    private var cache: Cache?
    private var baselineIndex: [String: SyncBaselineState]?
    private var summary: (revision: Int, value: SyncQueueSummary)?
    /// Increments with every committed change; derived values key on it.
    private var revision = 0
    /// Full reads of the stored queues (SQLite snapshot or property-list
    /// decode). Status polling must not increase it.
    private(set) var fullReads = 0
    private var activeUploads: Set<String> = []
    private var uploadsDuringRead: Set<String> = []
    private var readingZone = false
    private var supersededCardSnapshots = 0

    public init(directory: URL) {
        self.init(directory: directory, format: .indexed)
    }

    /// Kept for the statistics service; every store is indexed now.
    init(statisticsDirectory directory: URL) {
        self.init(directory: directory, format: .indexed)
    }

    init(directory: URL, format: Format = .indexed,
         writeMetadata: @escaping @Sendable (Data, URL) throws -> Void = { data, url in
             try data.write(to: url, options: .atomic)
         },
         observeWrite: (@Sendable (SyncMetadataWrite) throws -> Void)? = nil) {
        fileURL = directory.appendingPathComponent("cloud-sync-metadata.plist", isDirectory: false)
        indexedURL = directory.appendingPathComponent("cloud-sync-metadata.sqlite", isDirectory: false)
        self.format = format
        stagedAssetDirectory = directory.appendingPathComponent("inbound-assets", isDirectory: true)
        outboundAssetDirectory = directory.appendingPathComponent("outbound-assets", isDirectory: true)
        self.writeMetadata = writeMetadata
        self.observeWrite = observeWrite
    }

    public func load() throws -> SyncMetadata {
        switch try openStorage() {
        case let .indexed(database): return try current(database).metadata
        case .propertyList: return try loadPropertyList()
        }
    }

    // MARK: Storage selection and legacy migration

    private func openStorage() throws -> Storage {
        if let storage {
            // A fresh store adopts a legacy file that appears before its first
            // write, as a relaunch over an older installation would.
            if case let .indexed(database) = storage, cache?.isPersisted == false,
               FileManager.default.fileExists(atPath: fileURL.path) {
                try migrateLegacyFile(into: database)
                cache = nil
            }
            return storage
        }
        if format == .propertyList {
            storage = .propertyList
            return .propertyList
        }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existed = FileManager.default.fileExists(atPath: indexedURL.path)
        let database: IndexedSyncMetadata
        do { database = try IndexedSyncMetadata(url: indexedURL) }
        catch {
            // Nothing was converted yet: keep working from the original file.
            guard !existed, try legacyFileDecodes() else { throw error }
            storage = .propertyList
            return .propertyList
        }
        do {
            if try database.hasCheckpoint(), legacyFileIsNewerThanIndexedStore() {
                // An older release ran after this one (a local downgrade) and
                // saved its own state. That file is newer; convert it again.
                try database.discardForNewerLegacyFile()
            }
            if try !database.hasCheckpoint(), FileManager.default.fileExists(atPath: fileURL.path) {
                try migrateLegacyFile(into: database)
            }
        } catch let error as CancellationError {
            throw error
        } catch let error as DecodingError {
            // The original is unreadable too. It stays in place for a retry.
            throw error
        } catch {
            // The conversion could not commit (for example, the disk is full).
            // The original file is still complete and authoritative.
            guard try !database.hasCheckpoint(), try legacyFileDecodes() else { throw error }
            storage = .propertyList
            return .propertyList
        }
        if try database.hasCheckpoint() { removeLegacyFile() }
        storage = .indexed(database)
        return .indexed(database)
    }

    private func legacyFileIsNewerThanIndexedStore() -> Bool {
        func modified(_ path: String) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        }
        guard let legacy = modified(fileURL.path) else { return false }
        let indexed = [indexedURL.path, indexedURL.path + "-wal"].compactMap(modified).max() ?? .distantPast
        return legacy > indexed
    }

    private func legacyFileDecodes() throws -> Bool {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return false }
        _ = try decoder.decode(SyncMetadata.self, from: Data(contentsOf: fileURL, options: .mappedIfSafe))
        return true
    }

    private func removeLegacyFile() {
        // Only called after the converted checkpoint has committed.
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func legacySourceIdentity() throws -> String {
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        return "\(inode):\(size):\(modified)"
    }

    /// Converts the legacy property list. Each chunk commits with its progress
    /// marker, so cancellation (an iOS background expiry) or a crash resumes
    /// after the last committed chunk instead of starting again. The original
    /// file is removed only after the checkpoint commit verifies every row.
    private func migrateLegacyFile(into database: IndexedSyncMetadata) throws {
        let source = try legacySourceIdentity()
        let legacy = try decoder.decode(SyncMetadata.self, from: Data(contentsOf: fileURL, options: .mappedIfSafe))
        let plan = MigrationPlan(legacy: legacy, relative: relativeAssetLocation, encoder: database.encoder)
        var committed = try database.beginMigration(source: source)
        while committed < plan.count {
            try Task.checkCancellation()
            let end = min(committed + Self.migrationChunkRows, plan.count)
            let rows = try plan.rows(committed..<end)
            let bytes = rows.reduce(0) { total, row in
                switch row {
                case let .baseline(key, _, record): total + key.utf8.count + record.count
                case let .row(_, _, value): total + value.count
                case let .key(_, key): total + key.utf8.count
                }
            }
            try database.migrate(rows[...], source: source, committedRows: end) {
                try observeWrite?(SyncMetadataWrite(kind: .migrationChunk, bytes: bytes, checkpointBytes: 0))
            }
            committed = end
        }
        try Task.checkCancellation()
        let checkpoint = try database.encoder.encode(Self.checkpoint(of: plan.stored))
        try database.finishMigration(checkpoint: checkpoint, source: source, expected: plan.expected) {
            try observeWrite?(SyncMetadataWrite(kind: .migrationFinish, bytes: checkpoint.count,
                                                checkpointBytes: checkpoint.count))
        }
        removeLegacyFile()
        baselineIndex = nil
        revision += 1
    }

    /// The rows of a legacy file in a fixed order: acknowledged history by
    /// key, then each queue in order, then the confirmation sets.
    private struct MigrationPlan {
        let stored: SyncMetadata
        let baselineKeys: [String]
        let baseline: [String: SyncRecordEnvelope]
        /// Each list with its length and an encoder for one element.
        let lists: [(IndexedSyncMetadata.List, Int, (Int) throws -> Data)]
        let keys: [(IndexedSyncMetadata.KeySet, [String])]
        let encoder: PropertyListEncoder
        let count: Int
        let expected: (baseline: Int, rows: Int, keys: Int)

        init(legacy: SyncMetadata, relative: (SyncRecordEnvelope) -> SyncRecordEnvelope, encoder: PropertyListEncoder) {
            var stored = legacy
            stored.stagedInbound = legacy.stagedInbound.map(relative)
            stored.pendingOutbound = legacy.pendingOutbound?.map(relative)
            self.stored = stored
            baseline = legacy.serverBaseline ?? [:]
            baselineKeys = baseline.keys.sorted()
            let staged = stored.stagedInbound, pending = stored.pendingOutbound ?? []
            let issues = stored.issues, copies = stored.resolvedConflictCopies ?? []
            lists = [(.staged, staged.count, { try encoder.encode(staged[$0]) }),
                     (.pending, pending.count, { try encoder.encode(pending[$0]) }),
                     (.issues, issues.count, { try encoder.encode(issues[$0]) }),
                     (.conflictCopies, copies.count, { try encoder.encode(copies[$0]) })]
            keys = [(.confirmation, (stored.inboundNeedingConfirmation ?? []).sorted()),
                    (.prioritized, (stored.prioritizedCardKeys ?? []).sorted())]
            self.encoder = encoder
            let rows = lists.reduce(0) { $0 + $1.1 }
            let keyCount = keys.reduce(0) { $0 + $1.1.count }
            count = baselineKeys.count + rows + keyCount
            expected = (baselineKeys.count, rows, keyCount)
        }

        func rows(_ range: Range<Int>) throws -> [IndexedSyncMetadata.MigrationRow] {
            try range.map { index in
                var offset = index
                if offset < baselineKeys.count {
                    let key = baselineKeys[offset]
                    let record = baseline[key]!
                    return .baseline(key: key, flags: SyncBaselineState(record).flags, record: try encoder.encode(record))
                }
                offset -= baselineKeys.count
                for (list, count, encode) in lists {
                    if offset < count {
                        return .row(list, Int64(offset + 1) * IndexedSyncMetadata.positionSpacing, try encode(offset))
                    }
                    offset -= count
                }
                for (set, values) in keys {
                    if offset < values.count { return .key(set, values[offset]) }
                    offset -= values.count
                }
                preconditionFailure("Migration row out of range")
            }
        }
    }

    private static func checkpoint(of metadata: SyncMetadata) -> IndexedSyncMetadata.Checkpoint {
        .init(engineState: metadata.engineState, libraryZoneChangeToken: metadata.libraryZoneChangeToken,
              deviceID: metadata.deviceID, outboundCursor: metadata.outboundCursor,
              didCreateInitialBackup: metadata.didCreateInitialBackup,
              didCompleteInitialMerge: metadata.didCompleteInitialMerge,
              hasPendingOutbound: metadata.pendingOutbound != nil,
              hasResolvedConflictCopies: metadata.resolvedConflictCopies != nil,
              hasInboundNeedingConfirmation: metadata.inboundNeedingConfirmation != nil,
              hasPrioritizedCardKeys: metadata.prioritizedCardKeys != nil)
    }

    // MARK: Indexed reads

    /// The in-memory copy, reloaded only when another connection committed.
    private func current(_ database: IndexedSyncMetadata) throws -> Cache {
        let version = try database.dataVersion()
        if let cache, cache.dataVersion == version { return cache }
        let loaded: Cache
        fullReads += 1
        if let snapshot = try database.snapshot() {
            let checkpoint = snapshot.checkpoint
            var metadata = SyncMetadata(
                engineState: checkpoint.engineState, libraryZoneChangeToken: checkpoint.libraryZoneChangeToken,
                deviceID: checkpoint.deviceID, outboundCursor: checkpoint.outboundCursor,
                stagedInbound: snapshot.staged.map(\.value),
                pendingOutbound: checkpoint.hasPendingOutbound ? snapshot.pending.map(\.value) : nil,
                issues: snapshot.issues.map(\.value),
                resolvedConflictCopies: checkpoint.hasResolvedConflictCopies ? snapshot.conflictCopies.map(\.value) : nil,
                didCreateInitialBackup: checkpoint.didCreateInitialBackup,
                didCompleteInitialMerge: checkpoint.didCompleteInitialMerge)
            metadata.inboundNeedingConfirmation = checkpoint.hasInboundNeedingConfirmation ? snapshot.confirmation : nil
            metadata.prioritizedCardKeys = checkpoint.hasPrioritizedCardKeys ? snapshot.prioritized : nil
            loaded = Cache(dataVersion: version, isPersisted: true, checkpointBytes: snapshot.checkpointBytes,
                           staged: snapshot.staged, pending: snapshot.pending, issues: snapshot.issues,
                           conflictCopies: snapshot.conflictCopies, confirmation: snapshot.confirmation,
                           prioritized: snapshot.prioritized, metadata: resolveAssetLocations(metadata))
        } else {
            loaded = Cache(dataVersion: version, isPersisted: false, checkpointBytes: Data(), staged: [], pending: [],
                           issues: [], conflictCopies: [], confirmation: [], prioritized: [], metadata: SyncMetadata())
        }
        if cache != nil {
            // Another connection changed the history too.
            baselineIndex = nil
            revision += 1
        }
        cache = loaded
        return loaded
    }

    private func loadPropertyList() throws -> SyncMetadata {
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return SyncMetadata()
        }
        let version: FileVersion? = if let inode = attributes[.systemFileNumber] as? NSNumber,
            let modified = attributes[.modificationDate] as? Date, let size = attributes[.size] as? NSNumber {
            FileVersion(inode: inode.uint64Value, modified: modified, size: size.uint64Value)
        } else { nil }
        if let cached, version == cached.version { return cached.metadata }
        fullReads += 1
        let metadata = resolveAssetLocations(try decoder.decode(SyncMetadata.self, from: Data(contentsOf: fileURL)))
        cached = version.map { ($0, metadata) }
        return metadata
    }

    private func resolveAssetLocations(_ metadata: SyncMetadata) -> SyncMetadata {
        var metadata = metadata
        metadata.stagedInbound = metadata.stagedInbound.map(resolveAssetLocation)
        metadata.pendingOutbound = metadata.pendingOutbound?.map(resolveAssetLocation)
        return metadata
    }

    /// The last accepted versions of the given records.
    func baseline(for keys: Set<String>) throws -> [String: SyncRecordEnvelope] {
        guard !keys.isEmpty else { return [:] }
        switch try openStorage() {
        case let .indexed(database):
            // A fresh store may hold history passed to its first `save`.
            _ = try current(database)
            return try database.baseline(for: keys)
        case .propertyList:
            let baseline = try loadPropertyList().serverBaseline ?? [:]
            return keys.reduce(into: [:]) { $0[$1] = baseline[$1] }
        }
    }

    /// Acknowledged state of the given records without reading their bodies.
    func baselineStates(for keys: some Sequence<String>) throws -> [String: SyncBaselineState] {
        let index = try baselineStateIndex()
        var result: [String: SyncBaselineState] = [:]
        for key in keys { if let state = index[key] { result[key] = state } }
        return result
    }

    private func baselineStateIndex() throws -> [String: SyncBaselineState] {
        if let baselineIndex { return baselineIndex }
        let index: [String: SyncBaselineState]
        switch try openStorage() {
        case let .indexed(database):
            _ = try current(database)
            if let baselineIndex { return baselineIndex }
            index = try database.baselineFlags().mapValues(SyncBaselineState.init(flags:))
        case .propertyList:
            index = (try loadPropertyList().serverBaseline ?? [:]).mapValues(SyncBaselineState.init)
        }
        baselineIndex = index
        return index
    }

    /// Every acknowledged record. For tests, diagnostics, and the legacy
    /// export only; sync reads the history by key.
    func allBaseline() throws -> [String: SyncRecordEnvelope] {
        switch try openStorage() {
        case let .indexed(database):
            _ = try current(database)
            return try database.allBaseline()
        case .propertyList:
            return try loadPropertyList().serverBaseline ?? [:]
        }
    }

    /// Queue facts for status and progress queries. Computed from memory once
    /// per committed change; repeated status polls do no I/O beyond a cheap
    /// SQLite change-counter read.
    func queueSummary() throws -> SyncQueueSummary {
        let metadata = try load()
        if let summary, summary.revision == revision { return summary.value }
        let outgoing = metadata.pendingOutbound ?? []
        let uploads = Set(outgoing.lazy.filter { $0.isMedia && !$0.isTombstone }.map(\.id))
        let downloads = Set(metadata.stagedInbound.lazy.filter { $0.isMedia && !$0.isTombstone }.map(\.id))
        var backlog: (uploads: Int, incoming: Int)?
        if (outgoing.contains { !$0.isMedia } || metadata.stagedInbound.contains { !$0.isMedia }),
           metadata.canBeCardUpdateBacklog {
            let keys = outgoing.lazy.filter { !$0.isMedia }.map(\.syncKey)
                + metadata.stagedInbound.lazy.filter { !$0.isMedia }.map(\.syncKey)
            let states = try baselineStates(for: keys)
            backlog = metadata.cardUpdateBacklog { states[$0]?.isCardUpdate == true }
        }
        let value = SyncQueueSummary(depth: SyncQueueDepth(metadata), mediaUploads: uploads,
                                     mediaDownloads: downloads, cardUpdateBacklog: backlog,
                                     outboundCursor: metadata.outboundCursor)
        summary = (revision, value)
        return value
    }

    // MARK: Changes

    public func save(_ metadata: SyncMetadata) throws {
        var metadata = metadata
        // CKSyncEngine emits state updates while a service awaits a network
        // operation. Preserve that newer serialization during bookkeeping.
        if try hasSavedState() {
            let current = try load()
            metadata.engineState = current.engineState
            metadata.libraryZoneChangeToken = current.libraryZoneChangeToken
            // Only completeIncoming may remove delivered records. A stale
            // service snapshot cannot erase a concurrent transport callback.
            metadata.stagedInbound = current.stagedInbound
            metadata.serverBaseline = current.serverBaseline
            metadata.prioritizedCardKeys = current.prioritizedCardKeys
            metadata.resolvedConflictCopies = mergedArchive(current, metadata)
        }
        try persist(metadata, acknowledging: [], initialBaseline: metadata.serverBaseline)
    }

    private func hasSavedState() throws -> Bool {
        switch try openStorage() {
        case let .indexed(database): try current(database).isPersisted
        case .propertyList: FileManager.default.fileExists(atPath: fileURL.path)
        }
    }

    /// Finish conflicts against the latest metadata so a concurrent transport
    /// callback cannot lose another newly preserved conflict.
    func completeConflicts(_ issues: [SyncIssue]) throws -> SyncMetadata {
        var metadata = try load()
        let resolved = issues.filter { $0.conflictCopy != nil }
        guard !resolved.isEmpty else { return metadata }
        archiveConflicts(resolved, in: &metadata)
        try persist(metadata)
        return try load()
    }

    private func archiveConflicts(_ resolved: [SyncIssue], in metadata: inout SyncMetadata) {
        let resolvedIDs = Set(resolved.map(\.id))
        var archive = metadata.resolvedConflictCopies ?? []
        var archivedIDs = Set(archive.map(\.id))
        for copy in resolved.compactMap(\.conflictCopy) where archivedIDs.insert(copy.id).inserted {
            archive.append(copy)
        }
        metadata.resolvedConflictCopies = archive
        metadata.issues.removeAll { resolvedIDs.contains($0.id) }
    }

    func saveEngineState(_ state: CKSyncEngine.State.Serialization) throws {
        var metadata = try load()
        metadata.engineState = state
        try persist(metadata)
    }

    func resetLibraryZoneChangeToken() throws {
        var metadata = try load()
        metadata.libraryZoneChangeToken = nil
        try persist(metadata)
    }

    /// Commit delivered records before the engine may persist its next fetch
    /// token. On process death, the service can replay this durable inbox.
    func receive(_ records: [SyncRecordEnvelope]) throws {
        guard !records.isEmpty else { return }
        try receiveZonePage(records, token: nil)
    }

    /// Stage payloads and advance the explicit fetch cursor in the same write.
    /// A failed page (including asset staging) must leave the old cursor intact.
    func receiveZonePage(_ records: [SyncRecordEnvelope], token: Data?) throws {
        try receive(records, token: token, conflicts: [])
    }

    func beginZoneRead() {
        readingZone = true
        uploadsDuringRead = activeUploads
    }

    func endZoneRead() {
        readingZone = false
        uploadsDuringRead.removeAll()
    }

    /// Marks records as in flight and returns those still queued. A queued
    /// card snapshot can be settled against a newer remote version while the
    /// upload prepares (`settleHeldInbound`); such a snapshot must not be sent.
    @discardableResult
    func beginUpload(_ records: [SyncRecordEnvelope]) throws -> [SyncRecordEnvelope] {
        var metadata = try load()
        let queued = Dictionary(grouping: metadata.pendingOutbound ?? [], by: \.syncKey)
        let records = records.filter { queued[$0.syncKey]?.contains($0) == true }
        let keys = Set(records.map(\.syncKey))
        let overlap = keys.intersection(metadata.stagedInbound.map(\.syncKey))
        if !overlap.isEmpty {
            metadata.inboundNeedingConfirmation = (metadata.inboundNeedingConfirmation ?? []).union(overlap)
            try persist(metadata)
        }
        activeUploads.formUnion(keys)
        if readingZone { uploadsDuringRead.formUnion(keys) }
        return records
    }

    func endUpload(_ records: [SyncRecordEnvelope]) {
        activeUploads.subtract(records.map(\.syncKey))
    }

    func confirmIncoming(_ original: [SyncRecordEnvelope], current: [SyncRecordEnvelope]) throws {
        var metadata = try load()
        let confirmed = Dictionary(current.map { ($0.syncKey, $0) }, uniquingKeysWith: { _, latest in latest })
        let originals = Dictionary(original.map { ($0.syncKey, $0) }, uniquingKeysWith: { _, latest in latest })
        let replaced = metadata.stagedInbound.filter { originals[$0.syncKey] == $0 && !activeUploads.contains($0.syncKey) }
        guard !replaced.isEmpty else { return }
        let replacing = Set(replaced.map(\.syncKey))
        metadata.stagedInbound = metadata.stagedInbound.map { record in
            guard replacing.contains(record.syncKey), let newer = confirmed[record.syncKey] else { return record }
            return record.isSameVersion(as: newer) ? record : newer
        }
        metadata.inboundNeedingConfirmation?.subtract(replaced.map(\.syncKey))
        try persist(metadata)
        removeStagedAssets(in: replaced.filter { old in
            confirmed[old.syncKey].map { !old.isSameVersion(as: $0) } ?? false
        })
    }

    func appendOutgoing(_ records: [SyncRecordEnvelope], cursor: Int64) throws {
        var metadata = try load()
        guard cursor > metadata.outboundCursor else { return }
        let staged = try stageOutbound(records)
        // Coalesce while appending so a bulk schedule migration cannot grow
        // the durable queue with snapshots that will never be sent.
        let combined = (metadata.pendingOutbound ?? []) + staged
        let compacted = compactingCardUpdates(combined)
        metadata.pendingOutbound = compacted
        metadata.outboundCursor = cursor
        // A grade or undo commits its card snapshot in the same transaction,
        // so both arrive in this pass. Mark the card for the priority upload.
        var prioritized = try metadata.prioritizedCardKeys ?? cardsWithNewGrades(compacted)
        prioritized.formUnion(try Self.cardsChangedByReviewHistory(records, pending: compacted) { key in
            try self.baseline(for: [key])[key]
        })
        metadata.prioritizedCardKeys = prioritized
        do { try persist(metadata) }
        catch { removeStagedAssets(in: staged); throw error }
        supersededCardSnapshots += combined.count - compacted.count
    }

    func compactPendingCardUpdates() throws -> SyncMetadata {
        var metadata = try load()
        if metadata.prioritizedCardKeys == nil {
            // Metadata from an earlier release: find graded cards once so
            // they no longer wait behind the backlog queued before upgrade.
            metadata.prioritizedCardKeys = try cardsWithNewGrades(metadata.pendingOutbound ?? [])
            try persist(metadata)
            metadata = try load()
        }
        guard let pending = metadata.pendingOutbound, pending.count > 1 else { return metadata }
        let latest = compactingCardUpdates(pending)
        guard latest.count < pending.count else { return metadata }
        metadata.pendingOutbound = latest
        try persist(metadata)
        supersededCardSnapshots += pending.count - latest.count
        return try load()
    }

    private func cardsWithNewGrades(_ pending: [SyncRecordEnvelope]) throws -> Set<String> {
        let keys = Set(pending.lazy.filter(\.isCardUpdate).map(\.syncKey))
        return Self.cardsWithNewGrades(pending, baseline: try baseline(for: keys))
    }

    /// Queued snapshots of cards already in iCloud whose last grade differs
    /// from the server copy: a review or undo that has not reached iCloud.
    /// Schedule replays and other bulk rewrites keep the last grade.
    static func cardsWithNewGrades(_ pending: [SyncRecordEnvelope],
                                   baseline: [String: SyncRecordEnvelope]) -> Set<String> {
        let decoder = JSONDecoder()
        var keys = Set<String>()
        for record in pending where record.isCardUpdate {
            guard let server = baseline[record.syncKey], server.isCardUpdate,
                  case let .some(local) = SQLiteLibrarySyncAdapter.queuedCardLastReview(record, decoder: decoder),
                  case let .some(remote) = SQLiteLibrarySyncAdapter.queuedCardLastReview(server, decoder: decoder),
                  local != remote else { continue }
            keys.insert(record.syncKey)
        }
        return keys
    }

    /// Queued cards whose schedule the given reviews or undos changed.
    static func cardsChangedByReviewHistory(
        _ records: [SyncRecordEnvelope], pending: [SyncRecordEnvelope],
        acknowledged: (String) throws -> SyncRecordEnvelope?
    ) rethrows -> Set<String> {
        let history = records.filter(\.isReviewHistory)
        guard !history.isEmpty else { return [] }
        let decoder = JSONDecoder()
        let queuedReviews = Dictionary((records + pending).filter { $0.resourceKind == LibraryResourceKind.review.rawValue }
            .map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { _, latest in latest })
        var cardIDs = Set<String>()
        for record in history {
            let target = SQLiteLibrarySyncAdapter.reviewHistoryTarget(record, decoder: decoder)
            if let cardID = target.cardID { cardIDs.insert(cardID); continue }
            guard let reviewID = target.reviewID else { continue }
            // An undo names its review. Find the review's card in this pass,
            // the queue, or the copy iCloud already accepted.
            let review = try queuedReviews[reviewID]
                ?? acknowledged("\(LibraryResourceKind.review.rawValue):\(reviewID.uppercased())")
                ?? acknowledged("\(LibraryResourceKind.review.rawValue):\(reviewID)")
            if let review, let cardID = SQLiteLibrarySyncAdapter.reviewHistoryTarget(review, decoder: decoder).cardID {
                cardIDs.insert(cardID)
            }
        }
        guard !cardIDs.isEmpty else { return [] }
        return Set(pending.lazy.filter { $0.isCardUpdate && cardIDs.contains($0.id.lowercased()) }.map(\.syncKey))
    }

    /// Settles staged records that a queued local snapshot of the same card
    /// would otherwise hold until the whole upload backlog drains.
    ///
    /// - A staged record identical to the server copy we already have carries
    ///   no change (usually this device's own echo). It is retired without a
    ///   confirmation read.
    /// - A card snapshot from another device that differs from the server copy
    ///   is a newer server version. Uploading the local snapshot would meet
    ///   exactly this conflict and accept the server version, preserving the
    ///   local one as a conflict copy (ADR 0002). Apply that rule now: preserve
    ///   the local copy and drop the queued snapshot, so the staged version is
    ///   applied with the next inbox pass. Records still awaiting confirmation
    ///   and snapshots with an upload in flight keep the ordinary path.
    ///
    /// Returns the number of staged records retired or released.
    func settleHeldInbound(localDeviceID: String) throws -> Int {
        var metadata = try load()
        guard !metadata.stagedInbound.isEmpty else { return 0 }
        let baseline = try baseline(for: Set(metadata.stagedInbound.lazy.filter { !$0.isMedia }.map(\.syncKey)))
        let unconfirmed = metadata.inboundNeedingConfirmation ?? []
        let pending = metadata.pendingOutbound ?? []
        let queued = Dictionary(grouping: pending, by: \.syncKey)
        var retired: [SyncRecordEnvelope] = []
        var conflicts: [Conflict] = []
        var released = Set<String>()
        for record in metadata.stagedInbound where !record.isMedia {
            let key = record.syncKey
            if let server = baseline[key], Self.sameContent(server, record) {
                retired.append(record)
                continue
            }
            guard record.isCardUpdate, record.deviceID != localDeviceID, !unconfirmed.contains(key),
                  !activeUploads.contains(key), let local = queued[key], local.allSatisfy(\.isCardUpdate),
                  let server = baseline[key], server.isCardUpdate, let newest = local.last else { continue }
            conflicts.append((local: Self.sameContent(newest, record) ? nil : newest, server: record))
            released.insert(key)
        }
        guard !retired.isEmpty || !released.isEmpty else { return 0 }
        recordConflicts(conflicts, metadata: &metadata)
        if !released.isEmpty { metadata.pendingOutbound = pending.filter { !released.contains($0.syncKey) } }
        if !retired.isEmpty {
            let retiredKeys = Set(retired.map(\.syncKey))
            // One staged version per resource; this actor call holds no await.
            metadata.stagedInbound.removeAll { retiredKeys.contains($0.syncKey) }
            metadata.inboundNeedingConfirmation = metadata.inboundNeedingConfirmation?
                .intersection(metadata.stagedInbound.map(\.syncKey))
            for record in retired { try setBaseline(record, metadata: &metadata) }
        }
        try persist(metadata, acknowledging: retired)
        removeStagedAssets(in: retired)
        return retired.count + released.count
    }

    /// Superseded card snapshots dropped since the last call.
    func takeSupersededCardSnapshots() -> Int {
        defer { supersededCardSnapshots = 0 }
        return supersededCardSnapshots
    }

    /// Keeps only the newest unsent snapshot of each card.
    ///
    /// A card record is a complete, mutable state snapshot, so sending only
    /// the newest one yields the same server state as sending every version.
    /// Conflict detection compares the server against `serverBaseline`, which
    /// an unsent snapshot never changes, so the newest snapshot is checked
    /// against the same server version and becomes the preserved copy.
    /// Reviews and undos are separate immutable records and are never
    /// removed. Deletions, attachments, and the exact in-flight version of a
    /// card (whose acknowledgement and confirmation are keyed by its content)
    /// are kept, and no snapshot is coalesced across a deletion.
    private func compactingCardUpdates(_ pending: [SyncRecordEnvelope]) -> [SyncRecordEnvelope] {
        guard pending.count > 1 else { return pending }
        var seen = Set<String>()
        let latest = pending.reversed().filter { record in
            guard record.resourceKind == LibraryResourceKind.card.rawValue,
                  !activeUploads.contains(record.syncKey) else { return true }
            if !record.isCardUpdate {
                // Preserve both sides of a deletion or any other record the
                // snapshot replacement rule does not cover.
                seen.remove(record.syncKey)
                return true
            }
            return seen.insert(record.syncKey).inserted
        }
        return latest.count < pending.count ? Array(latest.reversed()) : pending
    }

    // MARK: Device-local transfer diagnostics

    private var diagnosticsURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("cloud-sync-diagnostics.plist", isDirectory: false)
    }

    /// Aggregate metrics and the pacing checkpoint. Missing or unreadable
    /// diagnostics never block sync; they restart from an empty summary.
    func loadTransferMetrics() -> SyncTransferMetrics? {
        guard let data = try? Data(contentsOf: diagnosticsURL) else { return nil }
        return try? decoder.decode(SyncTransferMetrics.self, from: data)
    }

    func saveTransferMetrics(_ metrics: SyncTransferMetrics) throws {
        try FileManager.default.createDirectory(at: diagnosticsURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try encoder.encode(metrics).write(to: diagnosticsURL, options: .atomic)
    }

    func finishOutgoing(_ records: [SyncRecordEnvelope]) throws {
        guard !records.isEmpty else { return }
        var metadata = try load()
        let sent = Dictionary(grouping: records, by: \.syncKey)
        let previousCount = metadata.pendingOutbound?.count
        metadata.pendingOutbound?.removeAll { sent[$0.syncKey]?.contains($0) == true }
        if previousCount != metadata.pendingOutbound?.count { try persist(metadata) }
        removeStagedAssets(in: records)
    }

    func finishApplying(_ records: [SyncRecordEnvelope], journalCursor: Int64? = nil) throws {
        guard !records.isEmpty else { return }
        var metadata = try load()
        if let journalCursor { metadata.outboundCursor = max(journalCursor, metadata.outboundCursor) }
        let applied = Dictionary(records.map { ($0.syncKey, $0) }, uniquingKeysWith: { _, latest in latest })
        let completed = Set(metadata.stagedInbound.filter { applied[$0.syncKey] == $0 }.map(\.syncKey))
        let archived = metadata.issues.filter { issue in
            guard let copy = issue.conflictCopy, !copy.isRestorable,
                  LibraryResourceKind(rawValue: copy.resourceKind) != nil else { return false }
            return completed.contains("\(copy.resourceKind):\(copy.originalResourceID)")
        }
        if !archived.isEmpty { archiveConflicts(archived, in: &metadata) }
        _ = try completeIncoming(records, metadata: metadata)
    }

    func stageDownloadedMedia(_ downloaded: SyncRecordEnvelope,
                              replacing original: SyncRecordEnvelope) throws -> SyncRecordEnvelope? {
        var metadata = try load()
        guard let index = metadata.stagedInbound.firstIndex(of: original) else { return nil }
        guard let staged = try stageAssets(in: [downloaded]).first else { return nil }
        metadata.stagedInbound[index] = staged
        do { try persist(metadata) }
        catch { removeStagedAssets(in: [staged]); throw error }
        return staged
    }

    func updateIssues(_ update: @Sendable (inout [SyncIssue]) -> Void) throws -> [SyncIssue] {
        var metadata = try load()
        let before = metadata.issues
        update(&metadata.issues)
        if before != metadata.issues { try persist(metadata) }
        return metadata.issues
    }

    /// Persist the losing copies and stage their server replacements together
    /// before the transport removes any corresponding outgoing records.
    func receiveConflicts(_ conflicts: [Conflict]) throws {
        guard !conflicts.isEmpty else { return }
        try receive(conflicts.map(\.server), token: nil, conflicts: conflicts)
    }

    private func receive(_ records: [SyncRecordEnvelope], token: Data?, conflicts: [Conflict]) throws {
        var metadata = try load()
        let issueCount = metadata.issues.count
        recordConflicts(conflicts, metadata: &metadata)
        var latest: [String: SyncRecordEnvelope] = [:]
        // Keep the inbox order stable: replaced records stay in place and new
        // ones follow in delivery order, so a page only writes its own rows.
        var order: [String] = []
        for record in metadata.stagedInbound {
            let key = "\(record.resourceKind):\(record.id)"
            if latest.updateValue(record, forKey: key) == nil { order.append(key) }
        }
        let delivered = Dictionary(records.map { ("\($0.resourceKind):\($0.id)", $0) },
            uniquingKeysWith: { _, newest in newest })
        if token != nil {
            let overlap = activeUploads.union(uploadsDuringRead).intersection(delivered.keys)
            if !overlap.isEmpty {
                metadata.inboundNeedingConfirmation = (metadata.inboundNeedingConfirmation ?? []).union(overlap)
            }
        }
        let recoveringMedia = metadata.issues.contains { $0.kind == .mediaFailure }
        var unstaged: [SyncRecordEnvelope] = []
        var visited = Set<String>()
        for record in records.reversed() {
            let key = "\(record.resourceKind):\(record.id)"
            guard visited.insert(key).inserted, let record = delivered[key] else { continue }
            if record.asset == nil, latest[key] == record { continue }
            if !recoveringMedia, let existing = latest[key], let asset = existing.asset,
               let file = existing.stagedFileURL, file.isFileURL,
               existing.revision == record.revision, existing.deviceID == record.deviceID,
               existing.order == record.order, Self.sameContent(existing, record),
               let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               Int64(size) == asset.byteSize { continue }
            unstaged.append(record)
        }
        unstaged.reverse()
        if unstaged.isEmpty, token == nil, metadata.issues.count == issueCount { return }
        let staged = unstaged.isEmpty ? [] : try stageAssets(in: unstaged)
        for record in staged {
            let key = "\(record.resourceKind):\(record.id)"
            if latest.updateValue(record, forKey: key) == nil { order.append(key) }
        }
        let obsolete = (metadata.stagedInbound + staged).filter { old in
            latest["\(old.resourceKind):\(old.id)"]?.stagedFileURL != old.stagedFileURL
        }
        metadata.stagedInbound = order.compactMap { latest[$0] }
        if let token { metadata.libraryZoneChangeToken = token }
        try persist(metadata)
        removeStagedAssets(in: obsolete)
    }

    func completeIncoming(_ consumed: [SyncRecordEnvelope], metadata: SyncMetadata) throws -> SyncMetadata {
        var committed = metadata
        let current = try load()
        committed.engineState = current.engineState
        committed.libraryZoneChangeToken = current.libraryZoneChangeToken
        let consumedByResource = Dictionary(grouping: consumed) { "\($0.resourceKind):\($0.id)" }
        committed.stagedInbound = current.stagedInbound.filter { record in
            consumedByResource["\(record.resourceKind):\(record.id)"]?.contains(record) != true
        }
        committed.serverBaseline = current.serverBaseline
        committed.prioritizedCardKeys = current.prioritizedCardKeys
        committed.inboundNeedingConfirmation = current.inboundNeedingConfirmation
        let remaining = Set(committed.stagedInbound.map(\.syncKey))
        committed.inboundNeedingConfirmation = committed.inboundNeedingConfirmation?.intersection(remaining)
        committed.resolvedConflictCopies = mergedArchive(current, committed)
        for record in consumed { try setBaseline(record, metadata: &committed) }
        try persist(committed, acknowledging: consumed)
        removeStagedAssets(in: consumed)
        return try load()
    }

    func stageOutbound(_ records: [SyncRecordEnvelope]) throws -> [SyncRecordEnvelope] {
        try stageAssets(in: records, directory: outboundAssetDirectory)
    }

    func acknowledge(_ records: [SyncRecordEnvelope], outgoing: [SyncRecordEnvelope] = []) throws {
        guard !records.isEmpty else { return }
        var metadata = try load()
        for record in records { try setBaseline(record, metadata: &metadata) }
        if !outgoing.isEmpty {
            let sent = Dictionary(grouping: outgoing, by: \.syncKey)
            metadata.pendingOutbound?.removeAll { sent[$0.syncKey]?.contains($0) == true }
        }
        try persist(metadata, acknowledging: records)
        removeStagedAssets(in: outgoing)
    }

    // MARK: Activity-zone uploads

    /// Durably queue an activity upload before it is sent.
    func stageUpload(_ records: [SyncRecordEnvelope]) throws {
        var metadata = try load()
        metadata.pendingOutbound = records
        try persist(metadata)
    }

    /// Record accepted activity, clear its queue, and advance its journal
    /// cursor in one transaction.
    func finishUpload(_ records: [SyncRecordEnvelope], through cursor: Int64?) throws {
        var metadata = try load()
        for record in records { try setBaseline(record, metadata: &metadata) }
        metadata.pendingOutbound = []
        if let cursor { metadata.outboundCursor = max(metadata.outboundCursor, cursor) }
        try persist(metadata, acknowledging: records)
    }

    func advanceCursor(to cursor: Int64) throws {
        var metadata = try load()
        guard cursor > metadata.outboundCursor else { return }
        metadata.outboundCursor = cursor
        try persist(metadata)
    }

    func finishStatisticsUpload(_ records: [SyncRecordEnvelope], through cursor: Int64?) throws {
        try finishUpload(records, through: cursor)
    }

    func stageStatisticsUpload(_ records: [SyncRecordEnvelope]) throws { try stageUpload(records) }

    func advanceStatisticsCursor(to cursor: Int64) throws { try advanceCursor(to: cursor) }

    /// Only the property-list format keeps history inside the metadata. The
    /// indexed format writes `acknowledging` rows in `persist` instead.
    private func setBaseline(_ record: SyncRecordEnvelope, metadata: inout SyncMetadata) throws {
        guard case .propertyList = try openStorage() else { return }
        if metadata.serverBaseline == nil { metadata.serverBaseline = [:] }
        metadata.serverBaseline?[record.syncKey] = baselineRecord(record)
    }

    private func baselineRecord(_ record: SyncRecordEnvelope) -> SyncRecordEnvelope {
        SyncRecordEnvelope(
            id: record.id, resourceKind: record.resourceKind, revision: record.revision,
            deviceID: record.deviceID, order: record.order, isTombstone: record.isTombstone,
            payload: record.payload, asset: record.asset
        )
    }

    static func sameContent(_ a: SyncRecordEnvelope, _ b: SyncRecordEnvelope) -> Bool {
        a.id == b.id && a.resourceKind == b.resourceKind && a.payload == b.payload
            && a.asset == b.asset && a.isTombstone == b.isTombstone
    }

    func preserveConflict(local: SyncRecordEnvelope, server: SyncRecordEnvelope) throws {
        var metadata = try load()
        let issueCount = metadata.issues.count
        recordConflicts([(local, server)], metadata: &metadata)
        guard metadata.issues.count != issueCount else { return }
        try persist(metadata)
    }

    private func recordConflicts(_ conflicts: [Conflict], metadata: inout SyncMetadata) {
        guard !conflicts.isEmpty else { return }
        // Retries and duplicate deliveries preserve one copy of each losing version.
        var preserved = Dictionary(grouping:
            metadata.issues.compactMap(\.conflictCopy) + (metadata.resolvedConflictCopies ?? []),
            by: \.originalResourceID)
        for (local, server) in conflicts {
            guard let local, !Self.sameContent(local, server),
                  preserved[local.id]?.contains(where: {
                      $0.resourceKind == local.resourceKind && $0.payload == local.payload
                          && $0.wasTombstone == local.isTombstone
                  }) != true else { continue }
            let kind: SyncIssueKind = local.isTombstone || server.isTombstone ? .deleteVersusEdit
                : local.resourceKind == "deck" ? .deckConflict
                : local.resourceKind == "itemType" ? .itemTypeConflict : .itemConflict
            let copy = SyncConflictCopy(resourceKind: local.resourceKind, originalResourceID: local.id,
                sourceDeviceID: local.deviceID, payload: local.payload,
                wasTombstone: local.isTombstone, acceptedWasTombstone: server.isTombstone)
            metadata.issues.append(SyncIssue(kind: kind, resourceID: local.id,
                summary: "A change from another device was accepted. Your prior version is preserved.", conflictCopy: copy))
            preserved[local.id, default: []].append(copy)
        }
    }

    private func persist(_ metadata: SyncMetadata, acknowledging records: [SyncRecordEnvelope] = [],
                         initialBaseline: [String: SyncRecordEnvelope]? = nil) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var stored = metadata
        if let prioritized = stored.prioritizedCardKeys, !prioritized.isEmpty {
            // Forget marks once the marked snapshot is no longer queued.
            stored.prioritizedCardKeys = prioritized.intersection((stored.pendingOutbound ?? []).lazy.map(\.syncKey))
        }
        // iOS can relocate the entire data container during an app update. Queue
        // owned filenames, never the installation-specific absolute sandbox URL.
        stored.stagedInbound = stored.stagedInbound.map(relativeAssetLocation)
        stored.pendingOutbound = stored.pendingOutbound?.map(relativeAssetLocation)
        switch try openStorage() {
        case let .indexed(database):
            try persistRows(stored, acknowledging: records, initialBaseline: initialBaseline, in: database)
        case .propertyList:
            let data = try encoder.encode(stored)
            try observeWrite?(SyncMetadataWrite(kind: .propertyList, bytes: data.count, checkpointBytes: data.count))
            try writeMetadata(data, fileURL)
            cached = nil
            baselineIndex = nil
            revision += 1
        }
    }

    /// Writes only what changed since the cached copy, in one transaction.
    private func persistRows(_ stored: SyncMetadata, acknowledging records: [SyncRecordEnvelope],
                             initialBaseline: [String: SyncRecordEnvelope]?,
                             in database: IndexedSyncMetadata) throws {
        let old = try current(database)
        let rowEncoder = database.encoder
        var change = IndexedSyncMetadata.Commit()
        let checkpoint = try rowEncoder.encode(Self.checkpoint(of: stored))
        if checkpoint != old.checkpointBytes || !old.isPersisted { change.checkpoint = checkpoint }

        func diff<Value: Encodable & Equatable, Key: Hashable>(
            _ list: IndexedSyncMetadata.List, _ rows: [Row<Value>], _ values: [Value], key: (Value) -> Key
        ) throws -> [Row<Value>] {
            let result = RowDiff.compute(old: rows, new: values, key: key)
            if result.renumbered {
                change.clearedLists.insert(list)
                for row in result.rows { change.insertedRows.append((list, row.position, try rowEncoder.encode(row.value))) }
            } else {
                change.deletedRows += result.deleted.map { (list, $0) }
                for index in result.inserted {
                    let row = result.rows[index]
                    change.insertedRows.append((list, row.position, try rowEncoder.encode(row.value)))
                }
            }
            return result.rows
        }
        func envelopeKey(_ record: SyncRecordEnvelope) -> EnvelopeKey {
            EnvelopeKey(kind: record.resourceKind, id: record.id, revision: record.revision, order: record.order)
        }
        let staged = try diff(.staged, old.staged, stored.stagedInbound, key: envelopeKey)
        let pending = try diff(.pending, old.pending, stored.pendingOutbound ?? [], key: envelopeKey)
        let issues = try diff(.issues, old.issues, stored.issues, key: \.id)
        let copies = try diff(.conflictCopies, old.conflictCopies, stored.resolvedConflictCopies ?? [], key: \.id)
        let confirmation = stored.inboundNeedingConfirmation ?? []
        let prioritized = stored.prioritizedCardKeys ?? []
        change.removedKeys = old.confirmation.subtracting(confirmation).map { (.confirmation, $0) }
            + old.prioritized.subtracting(prioritized).map { (.prioritized, $0) }
        change.addedKeys = confirmation.subtracting(old.confirmation).map { (.confirmation, $0) }
            + prioritized.subtracting(old.prioritized).map { (.prioritized, $0) }
        // A first save may seed history (as the property list did); later
        // saves never replace it wholesale.
        var acknowledged = old.isPersisted ? [] : (initialBaseline ?? [:]).map { baselineRecord($0.value) }
        acknowledged += records.map(baselineRecord)
        var latest: [String: SyncRecordEnvelope] = [:]
        var order: [String] = []
        for record in acknowledged where latest.updateValue(record, forKey: record.syncKey) == nil {
            order.append(record.syncKey)
        }
        change.baseline = try order.map { key in
            let record = latest[key]!
            return (key, SyncBaselineState(record).flags, try rowEncoder.encode(record))
        }
        guard !change.isEmpty else { return }
        let report = SyncMetadataWrite(kind: .change, bytes: change.payloadBytes,
                                       checkpointBytes: change.checkpoint?.count ?? 0)
        do {
            try database.apply(change, expectedDataVersion: old.dataVersion) { try observeWrite?(report) }
        } catch let error as IndexedSyncMetadata.ConcurrentChange {
            // Another store on this directory committed after this change was
            // computed. Nothing was written, as if the process had stopped
            // just before the commit; the caller retries from the fresh rows.
            cache = nil
            baselineIndex = nil
            revision += 1
            throw error
        }
        var resolved = stored
        resolved.serverBaseline = nil
        cache = Cache(dataVersion: old.dataVersion, isPersisted: true, checkpointBytes: checkpoint,
                      staged: staged, pending: pending, issues: issues, conflictCopies: copies,
                      confirmation: confirmation, prioritized: prioritized,
                      metadata: resolveAssetLocations(resolved))
        if baselineIndex != nil {
            for key in order { baselineIndex?[key] = SyncBaselineState(latest[key]!) }
        }
        revision += 1
    }

    /// Recognizes only opaque files created by this store, including absolute
    /// paths from older installations. Remote asset names never select a path.
    private func ownedAssetLocation(_ url: URL) -> (directory: URL, filename: String)? {
        let filename = url.lastPathComponent
        guard UUID(uuidString: filename) != nil else { return nil }
        let parent = url.deletingLastPathComponent().lastPathComponent
        let directory: URL
        switch parent {
        case "inbound-assets": directory = stagedAssetDirectory
        case "outbound-assets": directory = outboundAssetDirectory
        default: return nil
        }
        if url.scheme == nil {
            guard url.relativeString == "\(parent)/\(filename)" else { return nil }
        } else {
            // Legacy absolute locations must have our metadata-directory layout.
            // Do not reinterpret arbitrary external files as queue-owned assets.
            guard url.isFileURL,
                  url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
                    == fileURL.deletingLastPathComponent().lastPathComponent else { return nil }
        }
        return (directory, filename)
    }

    private func replacingAssetLocation(_ record: SyncRecordEnvelope, with url: URL) -> SyncRecordEnvelope {
        SyncRecordEnvelope(
            id: record.id, resourceKind: record.resourceKind, revision: record.revision,
            deviceID: record.deviceID, order: record.order, isTombstone: record.isTombstone,
            payload: record.payload, asset: record.asset, stagedFileURL: url
        )
    }

    private func resolveAssetLocation(_ record: SyncRecordEnvelope) -> SyncRecordEnvelope {
        guard let url = record.stagedFileURL, let location = ownedAssetLocation(url) else { return record }
        return replacingAssetLocation(record, with: location.directory.appendingPathComponent(location.filename))
    }

    private func relativeAssetLocation(_ record: SyncRecordEnvelope) -> SyncRecordEnvelope {
        guard let url = record.stagedFileURL, let location = ownedAssetLocation(url),
              let relative = URL(string: "\(location.directory.lastPathComponent)/\(location.filename)")
        else { return record }
        return replacingAssetLocation(record, with: relative)
    }

    private func mergedArchive(_ current: SyncMetadata, _ incoming: SyncMetadata) -> [SyncConflictCopy]? {
        guard current.resolvedConflictCopies != nil || incoming.resolvedConflictCopies != nil else { return nil }
        let existing = current.resolvedConflictCopies ?? []
        let ids = Set(existing.map(\.id))
        return existing + (incoming.resolvedConflictCopies ?? []).filter { !ids.contains($0.id) }
    }

    public func stageAssets(in records: [SyncRecordEnvelope]) throws -> [SyncRecordEnvelope] {
        try stageAssets(in: records, directory: stagedAssetDirectory)
    }

    private func stageAssets(in records: [SyncRecordEnvelope], directory: URL) throws -> [SyncRecordEnvelope] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var created: [URL] = []
        do { return try records.map { record in
            try Task.checkCancellation()
            guard let source = record.stagedFileURL, let asset = record.asset else { return record }
            // Remote hash/extension strings are untrusted path components.
            // Validation happens in the adapter; staging uses an opaque name.
            let destination = directory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.copyItem(at: source, to: destination)
            created.append(destination)
            #if os(iOS)
            // Like the library database, the private queue needs to remain
            // available to background sync after the first device unlock.
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: destination.path)
            #endif
            return SyncRecordEnvelope(
                id: record.id,
                resourceKind: record.resourceKind,
                revision: record.revision,
                deviceID: record.deviceID,
                order: record.order,
                isTombstone: record.isTombstone,
                payload: record.payload,
                asset: asset,
                stagedFileURL: destination
            )
        } } catch {
            for url in created { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    public func removeStagedAssets(in records: [SyncRecordEnvelope]) {
        let roots = [stagedAssetDirectory, outboundAssetDirectory].map { $0.standardizedFileURL.path + "/" }
        for record in records {
            guard let url = record.stagedFileURL,
                  roots.contains(where: { url.standardizedFileURL.path.hasPrefix($0) })
            else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Legacy format (tests and downgrade support)

    /// Writes `metadata` exactly as releases through 1.0.708 stored it.
    static func writeLegacyPropertyList(_ metadata: SyncMetadata, in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try PropertyListEncoder().encode(metadata)
            .write(to: directory.appendingPathComponent("cloud-sync-metadata.plist"), options: .atomic)
    }

    /// Converts this store back to the legacy whole-file format, as an older
    /// release would read it, then removes the indexed database. The store
    /// must not be used afterwards. `absoluteAssetURLs` reproduces releases
    /// that saved installation-specific paths.
    func exportLegacyPropertyList(absoluteAssetURLs: Bool = false) throws {
        var metadata = try load()
        metadata.serverBaseline = try allBaseline()
        if !absoluteAssetURLs {
            metadata.stagedInbound = metadata.stagedInbound.map(relativeAssetLocation)
            metadata.pendingOutbound = metadata.pendingOutbound?.map(relativeAssetLocation)
        }
        try encoder.encode(metadata).write(to: fileURL, options: .atomic)
        storage = nil
        cache = nil
        baselineIndex = nil
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: indexedURL.path + suffix)
        }
    }
}

/// Matches queue entries so a change writes only inserted and deleted rows.
private struct EnvelopeKey: Hashable {
    let kind: String
    let id: String
    let revision: Int
    let order: Int64
}

enum RowDiff {
    struct Result<Value> {
        var rows: [IndexedSyncMetadata.Row<Value>]
        /// Indices into `rows` that need inserting.
        var inserted: [Int]
        var deleted: [Int64]
        /// No position gap remained; rewrite the list with fresh positions.
        var renumbered: Bool
    }

    /// Keeps every old row that still appears in the same relative order and
    /// assigns positions to new values between their kept neighbours.
    static func compute<Value: Equatable, Key: Hashable>(
        old: [IndexedSyncMetadata.Row<Value>], new: [Value], key: (Value) -> Key
    ) -> Result<Value> {
        let spacing = IndexedSyncMetadata.positionSpacing
        if old.count == new.count, zip(old, new).allSatisfy({ $0.value == $1 }) {
            return Result(rows: old, inserted: [], deleted: [], renumbered: false)
        }
        var candidates: [Key: [Int]] = [:]
        for (index, row) in old.enumerated() { candidates[key(row.value), default: []].append(index) }
        var cursors: [Key: Int] = [:]
        var matched = [Int?](repeating: nil, count: new.count)
        var used = [Bool](repeating: false, count: old.count)
        var lastOld = -1
        for (index, value) in new.enumerated() {
            let valueKey = key(value)
            guard let list = candidates[valueKey] else { continue }
            var cursor = cursors[valueKey, default: 0]
            while cursor < list.count, list[cursor] <= lastOld { cursor += 1 }
            var probe = cursor
            while probe < list.count, old[list[probe]].value != value { probe += 1 }
            if probe < list.count {
                let oldIndex = list[probe]
                matched[index] = oldIndex
                used[oldIndex] = true
                lastOld = oldIndex
                cursor = probe + 1
            }
            cursors[valueKey] = cursor
        }
        var rows: [IndexedSyncMetadata.Row<Value>] = []
        rows.reserveCapacity(new.count)
        var inserted: [Int] = []
        var index = 0
        var previous: Int64?
        while index < new.count {
            if let oldIndex = matched[index] {
                rows.append(old[oldIndex])
                previous = old[oldIndex].position
                index += 1
                continue
            }
            var end = index
            while end < new.count, matched[end] == nil { end += 1 }
            let count = Int64(end - index)
            let next = end < new.count ? old[matched[end]!].position : nil
            let positions: [Int64]
            switch (previous, next) {
            case let (low?, high?):
                let gap = high - low
                guard gap > count else {
                    return renumber(new, spacing: spacing, deleted: old.map(\.position))
                }
                let step = gap / (count + 1)
                positions = (1...count).map { low + $0 * step }
            case let (low?, nil):
                positions = (1...count).map { low + $0 * spacing }
            case let (nil, high?):
                positions = (1...count).map { high - (count + 1 - $0) * spacing }
            case (nil, nil):
                positions = (1...count).map { $0 * spacing }
            }
            for (offset, position) in positions.enumerated() {
                inserted.append(rows.count)
                rows.append(.init(position: position, value: new[index + offset]))
            }
            previous = positions.last
            index = end
        }
        let deleted = old.indices.filter { !used[$0] }.map { old[$0].position }
        return Result(rows: rows, inserted: inserted, deleted: deleted, renumbered: false)
    }

    private static func renumber<Value>(_ values: [Value], spacing: Int64, deleted: [Int64]) -> Result<Value> {
        let rows = values.enumerated().map { IndexedSyncMetadata.Row(position: Int64($0.offset + 1) * spacing, value: $0.element) }
        return Result(rows: rows, inserted: Array(rows.indices), deleted: deleted, renumbered: true)
    }
}

extension SyncRecordEnvelope {
    var syncKey: String { "\(resourceKind):\(id)" }
    var isMedia: Bool { resourceKind == LibraryResourceKind.media.rawValue }
    var isCardUpdate: Bool {
        resourceKind == LibraryResourceKind.card.rawValue && !isTombstone && asset == nil && stagedFileURL == nil
    }

    func isSameVersion(as other: Self) -> Bool {
        revision == other.revision && deviceID == other.deviceID && order == other.order
            && SyncMetadataStore.sameContent(self, other)
    }
}

extension SyncMetadata {
    /// Only conflict copies of card updates may accompany a reconciliation.
    var canBeCardUpdateBacklog: Bool {
        issues.allSatisfy { issue in
            guard let copy = issue.conflictCopy else { return false }
            return copy.resourceKind == LibraryResourceKind.card.rawValue
                && !copy.wasTombstone && !copy.acceptedWasTombstone
        }
    }

    var cardUpdateBacklog: (uploads: Int, incoming: Int)? {
        cardUpdateBacklog { serverBaseline?[$0]?.isCardUpdate == true }
    }

    func cardUpdateBacklog(acknowledgedCardUpdate: (String) -> Bool) -> (uploads: Int, incoming: Int)? {
        // Attachments have their own transfer queue and progress, so waiting
        // files do not turn a card reconciliation into "sync issues".
        let outgoing = (pendingOutbound ?? []).filter { !$0.isMedia }
        let incoming = stagedInbound.filter { !$0.isMedia }
        func isExistingCardUpdate(_ record: SyncRecordEnvelope) -> Bool {
            record.isCardUpdate && acknowledgedCardUpdate(record.syncKey)
        }
        guard !outgoing.isEmpty || !incoming.isEmpty,
              outgoing.allSatisfy(isExistingCardUpdate),
              incoming.allSatisfy(isExistingCardUpdate),
              canBeCardUpdateBacklog else { return nil }
        return (outgoing.count, incoming.count)
    }
}
