import Foundation
import NeoAnkiApplication
import NeoAnkiCore

/// Explicit judgments are immutable events. The repository resolves conflicts and
/// keeps clear events so stale devices cannot resurrect a removed judgment.
/// Language-pair edits travel in the same zone as immutable events too; the latest wins.
public actor VocabularyJudgmentSyncService {
    static let languagePairsKind = "languagePairs"

    private let repository: SQLiteLibraryRepository
    private let transport: any CloudSyncTransport
    private let metadata: SyncMetadataStore
    private var started = false
    private var lifecycle = 0

    public init(repository: SQLiteLibraryRepository, transport: any CloudSyncTransport,
                metadata: SyncMetadataStore) {
        self.repository = repository
        self.transport = transport
        self.metadata = metadata
    }

    public static func make(repository: SQLiteLibraryRepository, directory: URL) async throws -> Self {
        let metadata = SyncMetadataStore(directory: directory)
        let transport = try await CKSyncEngineTransport.make(metadataStore: metadata, zoneName: CKSyncEngineTransport.knownWordsZoneName)
        return .init(repository: repository, transport: transport, metadata: metadata)
    }

    func committedChanges() async -> AsyncStream<Void> {
        await repository.vocabularyNotifications()
    }

    func stop() async {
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
        let incoming = try await transport.fetchPendingChanges()
        try check(generation)
        if !incoming.isEmpty { try await metadata.receive(incoming) }
        var state = try await metadata.load()
        let staged = state.stagedInbound
        if !staged.isEmpty {
            // Records of kinds or revisions added by newer releases are acknowledged and skipped, so
            // one newer device cannot stop every older device from syncing. Judgment values this
            // release does not understand decode as `unrecognized` and are stored unchanged.
            let payloads = try staged.compactMap { record -> Data? in
                guard record.resourceKind == "vocabularyJudgment", !record.isTombstone, record.revision == 1 else { return nil }
                guard let change = try? JSONDecoder().decode(VocabularyJudgmentChange.self, from: record.payload),
                      change.id.uuidString == record.id else { throw SQLiteLibrarySyncError.invalidPayload(record.id) }
                return record.payload
            }
            try await repository.mergeVocabularyJudgmentPayloads(payloads)
            // Language-pair edits that do not decode are skipped like other newer data.
            let pairEdits = staged.compactMap { record -> LanguagePairsChange? in
                guard record.resourceKind == Self.languagePairsKind, !record.isTombstone, record.revision == 1,
                      let change = try? JSONDecoder().decode(LanguagePairsChange.self, from: record.payload),
                      change.id.uuidString == record.id else { return nil }
                return change
            }
            if !pairEdits.isEmpty { try await repository.mergeLanguagePairsChanges(pairEdits) }
            try check(generation)
            state = try await metadata.completeIncoming(staged, metadata: state)
        }
        while true {
            try check(generation)
            let records: [SyncRecordEnvelope]
            if let pending = state.pendingOutbound, !pending.isEmpty {
                records = pending
            } else {
                let page = try await repository.vocabularyJudgments(after: state.outboundCursor, limit: 200)
                if page.isEmpty { break }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                records = try page.map { row in
                    .init(id: row.change.id.uuidString, resourceKind: "vocabularyJudgment", revision: 1,
                          deviceID: state.deviceID, order: row.sequence, isTombstone: false,
                          payload: try encoder.encode(row.change))
                }
                try await metadata.stageUpload(records)
            }
            try await transport.enqueue(records)
            try check(generation)
            // Acceptance, the cleared queue, and the cursor commit together.
            try await metadata.finishUpload(records, through: records.last?.order)
            state = try await metadata.load()
        }
        // Only the latest local edit is sent; edits it replaced offline never need to leave.
        if let change = try await repository.unsyncedLanguagePairsChange() {
            try check(generation)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            // The current cursor as the order keeps a resumed upload from moving the judgment cursor.
            let record = SyncRecordEnvelope(id: change.id.uuidString, resourceKind: Self.languagePairsKind,
                revision: 1, deviceID: state.deviceID, order: state.outboundCursor, isTombstone: false,
                payload: try encoder.encode(change))
            try await metadata.stageUpload([record])
            try await transport.enqueue([record])
            try check(generation)
            try await metadata.finishUpload([record], through: nil)
            try await repository.markLanguagePairsChangeSynced(change.id)
        }
        return !staged.isEmpty
    }

    private func check(_ generation: Int) throws {
        guard generation == lifecycle, !Task.isCancelled else { throw CancellationError() }
    }
}
