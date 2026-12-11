import Foundation
import NeoAnkiApplication
import NeoAnkiCore

/// Independent immutable activity stream. Nothing enters the legacy library zone.
public actor LearningTimeSyncService {
    private let repository: any LibraryLearningTime
    private let transport: any CloudSyncTransport
    private let metadataStore: SyncMetadataStore
    private var started = false
    private var lifecycle = 0
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return encoder
    }()
    private let decoder = JSONDecoder()

    public init(repository: any LibraryLearningTime, transport: any CloudSyncTransport, metadataStore: SyncMetadataStore) {
        self.repository = repository; self.transport = transport; self.metadataStore = metadataStore
    }
    public static func make(repository: any LibraryLearningTime, directory: URL) async throws -> LearningTimeSyncService {
        let metadata = SyncMetadataStore(directory: directory)
        let transport = try await CKSyncEngineTransport.make(metadataStore: metadata, zoneName: CKSyncEngineTransport.learningTimeZoneName)
        return LearningTimeSyncService(repository: repository, transport: transport, metadataStore: metadata)
    }
    public func stop() async { lifecycle += 1; started = false; await transport.stop() }

    func committedChanges() async -> AsyncStream<Void> { await repository.learningTimeNotifications() }

    @discardableResult
    public func synchronize() async throws -> Bool {
        let generation = lifecycle
        if !started { try await transport.start(); try check(generation); started = true }
        let incoming = try await transport.fetchPendingChanges()
        try check(generation)
        if !incoming.isEmpty { try await metadataStore.receive(incoming) }
        var metadata = try await metadataStore.load()
        let staged = metadata.stagedInbound
        var segments: [LearningTimeSegment] = []
        var aliases: [LearningTimeItemAlias] = []
        for record in staged {
            guard !record.isTombstone, record.revision == 1 else { throw SQLiteLibrarySyncError.invalidPayload(record.id) }
            switch record.resourceKind {
            case "learningTime":
                let value = try decoder.decode(LearningTimeSegment.self, from: record.payload)
                guard value.id.uuidString == record.id else { throw SQLiteLibrarySyncError.invalidPayload(record.id) }
                segments.append(value)
            case "learningTimeItemAlias":
                let value = try decoder.decode(LearningTimeItemAlias.self, from: record.payload)
                guard value.id == record.id else { throw SQLiteLibrarySyncError.invalidPayload(record.id) }
                aliases.append(value)
            default: throw SQLiteLibrarySyncError.unknownResourceKind(record.resourceKind)
            }
        }
        // Events may arrive before their items. Aggregation waits for a live item
        // or explicit tombstone; an absent dependency never means deletion.
        if !staged.isEmpty {
            try await repository.recordLearningTimeAliases(aliases)
            try await repository.recordLearningTime(segments)
            try check(generation)
            metadata = try await metadataStore.completeIncoming(staged, metadata: metadata)
        }
        if let pending = metadata.pendingOutbound, !pending.isEmpty {
            // An interrupted upload resumes first. Records iCloud already
            // accepted are not sent again.
            let remaining = try await unsent(pending)
            if remaining.isEmpty { try await metadataStore.finishUpload([], through: nil) }
            else { try await send(remaining, generation: generation) }
            metadata = try await metadataStore.load()
        }
        // Collision mappings are small and immutable. Only mappings iCloud has
        // not accepted are sent; an unchanged snapshot makes no request.
        let aliasRecords = try await repository.learningTimeItemAliases().map { value in
            SyncRecordEnvelope(id: value.id, resourceKind: "learningTimeItemAlias", revision: 1,
                deviceID: metadata.deviceID, order: 0, isTombstone: false, payload: try encoder.encode(value))
        }
        let newAliases = try await unsent(aliasRecords)
        if !newAliases.isEmpty { try await send(newAliases, generation: generation) }
        var committedCursor = try await metadataStore.load().outboundCursor
        var scannedCursor = committedCursor
        while true {
            try check(generation)
            let page = try await repository.learningTimeSegments(after: scannedCursor, limit: 500)
            guard let last = page.last else { break }
            let records = try page.map { row in
                SyncRecordEnvelope(id: row.segment.id.uuidString, resourceKind: "learningTime", revision: 1,
                    deviceID: row.segment.deviceID.uuidString, order: row.sequence,
                    isTombstone: false, payload: try encoder.encode(row.segment))
            }
            // Received segments are journaled too; they need no upload.
            let remaining = try await unsent(records)
            if !remaining.isEmpty {
                try await send(remaining, generation: generation, through: last.sequence)
                committedCursor = last.sequence
            }
            scannedCursor = last.sequence
        }
        if scannedCursor > committedCursor {
            try check(generation)
            try await metadataStore.advanceCursor(to: scannedCursor)
        }
        return !staged.isEmpty
    }

    private func unsent(_ records: [SyncRecordEnvelope]) async throws -> [SyncRecordEnvelope] {
        guard !records.isEmpty else { return [] }
        let baseline = try await metadataStore.baseline(for: Set(records.map(\.syncKey)))
        return records.filter { record in
            guard let known = baseline[record.syncKey], known.revision == record.revision,
                  known.isTombstone == record.isTombstone else { return true }
            if known.payload == record.payload { return false }
            // JSON key order can differ across clients; compare the values.
            switch record.resourceKind {
            case "learningTime":
                guard let remote = try? decoder.decode(LearningTimeSegment.self, from: known.payload) else { return true }
                return (try? decoder.decode(LearningTimeSegment.self, from: record.payload)) != remote
            case "learningTimeItemAlias":
                guard let remote = try? decoder.decode(LearningTimeItemAlias.self, from: known.payload) else { return true }
                return (try? decoder.decode(LearningTimeItemAlias.self, from: record.payload)) != remote
            default: return true
            }
        }
    }

    /// Queue, send, then record the acceptance, clear the queue, and advance
    /// the cursor in one commit. A crash before that commit resends the queue,
    /// which the transport and `unsent` recognize as already accepted.
    private func send(_ records: [SyncRecordEnvelope], generation: Int, through cursor: Int64? = nil) async throws {
        try check(generation)
        try await metadataStore.stageUpload(records)
        try await transport.enqueue(records)
        try check(generation)
        try await metadataStore.finishUpload(records, through: cursor)
    }
    private func check(_ generation: Int) throws {
        guard generation == lifecycle, !Task.isCancelled else { throw CancellationError() }
    }
}
