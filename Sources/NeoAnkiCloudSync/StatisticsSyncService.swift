import Foundation
import NeoAnkiApplication
import NeoAnkiCore

/// Independent immutable activity stream. Nothing enters the legacy library zone.
public actor StatisticsSyncService {
    private let repository: any LibraryStatistics
    private let transport: any CloudSyncTransport
    private let metadataStore: SyncMetadataStore
    private var started = false
    private var lifecycle = 0
    private var appliedSinceLastSync = false
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    private let decoder = JSONDecoder()

    public init(
        repository: any LibraryStatistics, transport: any CloudSyncTransport, metadataStore: SyncMetadataStore
    ) {
        self.repository = repository
        self.transport = transport
        self.metadataStore = metadataStore
    }
    public static func make(repository: any LibraryStatistics, directory: URL) async throws
        -> StatisticsSyncService
    {
        let metadata = SyncMetadataStore(statisticsDirectory: directory)
        let transport = try await CKSyncEngineTransport.make(
            metadataStore: metadata, zoneName: CKSyncEngineTransport.statisticsZoneName)
        return StatisticsSyncService(repository: repository, transport: transport, metadataStore: metadata)
    }
    public func stop() async {
        lifecycle += 1
        started = false
        await transport.stop()
    }

    @discardableResult
    public func synchronize() async throws -> Bool {
        let generation = lifecycle
        if !started {
            try await transport.start()
            try check(generation)
            started = true
        }
        try await applyStaged(generation: generation)
        if let stagedTransport = transport as? any StagedZoneTransport {
            try await stagedTransport.fetchStagedZoneChanges {
                try await self.applyStaged(generation: generation)
            }
        } else {
            let incoming = try await transport.fetchPendingChanges()
            try check(generation)
            if !incoming.isEmpty {
                try await metadataStore.receive(incoming)
                try await applyStaged(generation: generation)
            }
        }
        try check(generation)
        var metadata = try await metadataStore.load()
        if let pending = metadata.pendingOutbound, !pending.isEmpty {
            let remaining = try await unsent(pending)
            if remaining.isEmpty {
                try await metadataStore.finishOutgoing(pending)
            } else {
                try await send(remaining, generation: generation)
            }
            metadata = try await metadataStore.load()
        }
        var committedCursor = metadata.outboundCursor
        var scannedCursor = committedCursor
        while true {
            try check(generation)
            let page = try await repository.statisticsEvents(after: scannedCursor, limit: 500)
            try check(generation)
            guard let last = page.last else { break }
            let records = try page.map { row in
                SyncRecordEnvelope(
                    id: row.event.id, resourceKind: "statistics", revision: 1,
                    deviceID: metadata.deviceID, order: row.sequence,
                    isTombstone: false, payload: try encoder.encode(row.event))
            }
            let remaining = try await unsent(records)
            if !remaining.isEmpty {
                try await send(remaining, generation: generation, through: last.sequence)
                committedCursor = last.sequence
            }
            scannedCursor = last.sequence
        }
        // A catch-up can scan many pages of received history without a single
        // upload. Save their progress together instead of rewriting the baseline per page.
        if scannedCursor > committedCursor {
            try check(generation)
            try await metadataStore.advanceStatisticsCursor(to: scannedCursor)
        }
        let applied = appliedSinceLastSync
        appliedSinceLastSync = false
        return applied
    }

    private func applyStaged(generation: Int) async throws {
        try check(generation)
        let staged = try await metadataStore.load().stagedInbound
        guard !staged.isEmpty else { return }
        let events = try staged.map { record in
            guard !record.isTombstone, record.revision == 1, record.resourceKind == "statistics" else {
                throw SQLiteLibrarySyncError.invalidPayload(record.id)
            }
            let value = try decoder.decode(StatisticsEvent.self, from: record.payload)
            guard value.id == record.id else { throw SQLiteLibrarySyncError.invalidPayload(record.id) }
            return value
        }
        try await repository.recordStatisticsEvents(events)
        try check(generation)
        try await metadataStore.finishApplying(staged)
        appliedSinceLastSync = true
    }

    private func unsent(_ records: [SyncRecordEnvelope]) async throws -> [SyncRecordEnvelope] {
        let baseline = try await metadataStore.baseline(for: Set(records.map(\.syncKey)))
        return records.filter { !isKnownOnServer($0, baseline: baseline) }
    }

    private func isKnownOnServer(_ record: SyncRecordEnvelope, baseline: [String: SyncRecordEnvelope]) -> Bool {
        guard let known = baseline[record.syncKey],
              known.revision == record.revision, known.isTombstone == record.isTombstone,
              known.asset == record.asset else { return false }
        if known.payload == record.payload { return true }
        // JSON key order can differ across clients. Compare the facts so a
        // review with genuinely new context still goes through upload preflight.
        guard let remote = try? decoder.decode(StatisticsEvent.self, from: known.payload) else { return false }
        return (try? decoder.decode(StatisticsEvent.self, from: record.payload)) == remote
    }

    private func send(_ records: [SyncRecordEnvelope], generation: Int, through cursor: Int64? = nil) async throws {
        try check(generation)
        try await metadataStore.stageStatisticsUpload(records)
        try await transport.enqueue(records)
        try check(generation)
        try await metadataStore.finishStatisticsUpload(records, through: cursor)
    }
    private func check(_ generation: Int) throws {
        guard generation == lifecycle, !Task.isCancelled else { throw CancellationError() }
    }
}
