import CloudKit
import Foundation
import NeoAnkiVocabularyKit

/// A separate private zone keeps large dictionary assets out of library sync batches.
public actor CKVocabularyPackCloudTransport: VocabularyPackCloudTransport {
    public static let zoneName = "NeoAnkiVocabulary"
    public static let packResourceKind = "vocabularyPack"
    public static let chunkResourceKind = "vocabularyPackChunk"
    /// Tombstones are ignored by older app versions, which only read `vocabularyPack` records.
    public static let deletionResourceKind = "vocabularyPackDeletion"
    static let deletionRecordPrefix = "deleted-"
    // CloudKit accepts at most 400 records per modify operation.
    static let deletionBatchSize = 200
    static let catalogKeys = [LibraryResourceField.resourceKind, .payload].map(\.rawValue)
    static let chunkMetadataKeys = [LibraryResourceField.resourceKind, .assetHash, .assetByteSize].map(\.rawValue)
    private let zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
    private var preparedAccount: String?
    private var catalogToken: CKServerChangeToken?
    private var catalogPacks: [String: CloudVocabularyPack] = [:]
    private var catalogDeletions: Set<String> = []
    private var catalogUnreadable: [String: String] = [:]
    private typealias CatalogPage = (
        modificationResultsByID: [CKRecord.ID: Result<CKDatabase.RecordZoneChange.Modification, Error>],
        deletions: [CKDatabase.RecordZoneChange.Deletion], changeToken: CKServerChangeToken, moreComing: Bool
    )

    public init() {}

    private func database() throws -> CKDatabase {
        try CKSyncEngineTransport.validateCurrentProcessEntitlements()
        return CKContainer(identifier: CKSyncEngineTransport.containerIdentifier).privateCloudDatabase
    }

    public func accountIdentifier() async throws -> String {
        try CKSyncEngineTransport.validateCurrentProcessEntitlements()
        let container = CKContainer(identifier: CKSyncEngineTransport.containerIdentifier)
        guard try await container.accountStatus() == .available else { throw CKError(.notAuthenticated) }
        return try await container.userRecordID().recordName
    }

    private func prepare() async throws -> CKDatabase {
        try Task.checkCancellation()
        let account = try await accountIdentifier()
        let database = try database()
        if let previous = preparedAccount, previous != account {
            preparedAccount = nil
            catalogToken = nil; catalogPacks = [:]; catalogDeletions = []; catalogUnreadable = [:]
            throw VocabularyPackError.ioFailure("The iCloud account changed. Retry the dictionary transfer.")
        }
        if preparedAccount != account {
            _ = try await database.save(CKRecordZone(zoneID: zoneID))
            preparedAccount = account
        }
        return database
    }

    public func catalog() async throws -> VocabularyPackCloudCatalog {
        let database = try await prepare()
        var packs = catalogPacks
        var deletions = catalogDeletions
        var unreadable = catalogUnreadable
        var token = catalogToken
        var more = true
        while more {
            try Task.checkCancellation()
            // Exclude "asset" explicitly: listing a catalog must not download any dictionary bytes.
            let page: CatalogPage
            do {
                page = try await database.recordZoneChanges(inZoneWith: zoneID, since: token, desiredKeys: Self.catalogKeys, resultsLimit: 200)
            } catch let error as CKError where error.code == .changeTokenExpired && token != nil {
                token = nil; packs = [:]; deletions = []; unreadable = [:]
                catalogToken = nil; catalogPacks = [:]; catalogDeletions = []; catalogUnreadable = [:]
                continue
            }
            for (_, result) in page.modificationResultsByID {
                let record = try result.get().record
                if record.recordType == LibraryResourceField.recordType,
                   record[.resourceKind] as? String == Self.deletionResourceKind,
                   let packID = Self.deletedPackID(recordName: record.recordID.recordName) {
                    deletions.insert(packID)
                    continue
                }
                guard record.recordType == LibraryResourceField.recordType, record[.resourceKind] as? String == Self.packResourceKind else { continue }
                let name = record.recordID.recordName
                // One entry this version cannot read (a newer format, a damaged record) is left
                // out and reported; the rest of the catalog stays usable.
                do {
                    packs[name] = try Self.catalogPack(record[.payload] as? Data, recordName: name)
                    unreadable[name] = nil
                } catch {
                    packs[name] = nil
                    unreadable[name] = error.localizedDescription
                }
            }
            for deletion in page.deletions {
                let name = deletion.recordID.recordName
                packs[name] = nil
                unreadable[name] = nil
                if let packID = Self.deletedPackID(recordName: name) { deletions.remove(packID) }
            }
            token = page.changeToken; more = page.moreComing
        }
        // Commit only complete fetches, so a failed page is retried without losing entries.
        catalogPacks = packs; catalogDeletions = deletions; catalogToken = token; catalogUnreadable = unreadable
        return VocabularyPackCloudCatalog(packs: Array(packs.values), deletedPackIDs: deletions, unreadableEntries: unreadable)
    }

    /// The catalog entry a record's payload describes, verified against its record name.
    static func catalogPack(_ payload: Data?, recordName: String) throws -> CloudVocabularyPack {
        guard let payload, payload.count <= CloudVocabularyPack.maximumCatalogEntryBytes else {
            throw VocabularyPackError.invalidPackage("Invalid iCloud dictionary catalog entry.")
        }
        let pack = try JSONDecoder().decode(CloudVocabularyPack.self, from: payload)
        try pack.validate()
        guard recordName == pack.id else {
            throw VocabularyPackError.invalidPackage("Dictionary catalog identity does not match.")
        }
        return pack
    }

    public func publish(_ pack: CloudVocabularyPack) async throws {
        try pack.validate()
        let database = try await prepare()
        let id = CKRecord.ID(recordName: pack.id, zoneID: zoneID)
        let record = try Self.catalogRecord(pack, id: id)
        // Clear any tombstone first: a crash between the steps leaves neither record, and the
        // version then uploads again normally instead of staying hidden behind a tombstone.
        let tombstone = Self.deletionRecordID(packID: pack.id, zoneID: zoneID)
        let cleared = try await database.modifyRecords(saving: [], deleting: [tombstone], savePolicy: .allKeys, atomically: false)
        try Self.acceptDeletion(cleared.deleteResults[tombstone])
        let results = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
        _ = try results.saveResults[id]?.get()
        guard results.saveResults[id] != nil else { throw CKSyncEngineTransportError.unacknowledgedUpload }
    }

    public func uploadChunk(id: String, data: Data) async throws {
        guard data.count <= CloudVocabularyPack.chunkBytes else {
            throw VocabularyPackError.invalidPackage("Dictionary transfer chunk is too large.")
        }
        let database = try await prepare()
        let recordID = CKRecord.ID(recordName: id, zoneID: zoneID)
        let hash = CloudVocabularyPack.digest(data)
        let existing = try await database.records(for: [recordID], desiredKeys: Self.chunkMetadataKeys)
        if let result = existing[recordID] {
            switch result {
            case let .success(record):
                guard record.recordType == LibraryResourceField.recordType, record[.resourceKind] as? String == Self.chunkResourceKind,
                      record[.assetHash] as? String == hash, (record[.assetByteSize] as? NSNumber)?.intValue == data.count else {
                    throw VocabularyPackError.invalidPackage("An iCloud dictionary chunk has conflicting content.")
                }
                return // Deterministic chunk records allow interrupted uploads to resume.
            case let .failure(error):
                if (error as? CKError)?.code != .unknownItem { throw error }
            }
        }
        try Task.checkCancellation()
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("neoanki-pack-chunk-\(UUID())")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary, options: .atomic)
        let record = Self.chunkRecord(id: recordID, data: data, fileURL: temporary)
        // Identical concurrent uploads are safe: an immutable chunk ID has the same validated bytes.
        let results = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
        _ = try results.saveResults[recordID]?.get()
        guard results.saveResults[recordID] != nil else { throw CKSyncEngineTransportError.unacknowledgedUpload }
    }

    public func downloadChunk(id: String, maximumBytes: Int) async throws -> Data {
        guard maximumBytes >= 0, maximumBytes <= CloudVocabularyPack.chunkBytes else {
            throw VocabularyPackError.invalidPackage("Invalid dictionary chunk size.")
        }
        let database = try await prepare()
        let record = try await database.record(for: CKRecord.ID(recordName: id, zoneID: zoneID))
        guard record.recordType == LibraryResourceField.recordType, record[.resourceKind] as? String == Self.chunkResourceKind,
              let asset = record[.asset] as? CKAsset, let url = asset.fileURL,
              let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size == maximumBytes else {
            throw VocabularyPackError.invalidPackage("Incomplete iCloud dictionary chunk.")
        }
        let bytes = try Data(contentsOf: url)
        guard record[.assetHash] as? String == CloudVocabularyPack.digest(bytes) else {
            throw VocabularyPackError.invalidPackage("iCloud dictionary chunk failed its checksum.")
        }
        return bytes
    }

    public func deletePack(_ pack: CloudVocabularyPack) async throws {
        try pack.validate()
        let database = try await prepare()
        // Chunks go first. Until the catalog entry is removed, the pack stays listed, so an
        // interrupted deletion can be retried and never leaves unreachable chunks behind.
        let chunks = pack.chunkIDs.map { CKRecord.ID(recordName: $0, zoneID: zoneID) }
        for start in stride(from: 0, to: chunks.count, by: Self.deletionBatchSize) {
            try Task.checkCancellation()
            let batch = Array(chunks[start..<min(start + Self.deletionBatchSize, chunks.count)])
            let results = try await database.modifyRecords(saving: [], deleting: batch, savePolicy: .allKeys, atomically: false)
            for id in batch { try Self.acceptDeletion(results.deleteResults[id]) }
        }
        try Task.checkCancellation()
        // The tombstone precedes removing the entry, so other devices never see the version
        // vanish without also learning not to upload their offline copy again.
        let tombstoneID = Self.deletionRecordID(packID: pack.id, zoneID: zoneID)
        let saved = try await database.modifyRecords(saving: [Self.deletionRecord(packID: pack.id, id: tombstoneID)],
                                                     deleting: [], savePolicy: .allKeys)
        _ = try saved.saveResults[tombstoneID]?.get()
        guard saved.saveResults[tombstoneID] != nil else { throw CKSyncEngineTransportError.unacknowledgedUpload }
        let catalogID = CKRecord.ID(recordName: pack.id, zoneID: zoneID)
        let removed = try await database.modifyRecords(saving: [], deleting: [catalogID], savePolicy: .allKeys, atomically: false)
        try Self.acceptDeletion(removed.deleteResults[catalogID])
        catalogPacks[pack.id] = nil
        catalogDeletions.insert(pack.id)
    }

    /// A record that is already gone counts as deleted, which makes every deletion step repeatable.
    static func acceptDeletion(_ result: Result<Void, any Error>?) throws {
        guard let result else { throw CKSyncEngineTransportError.unacknowledgedUpload }
        if case let .failure(error) = result, (error as? CKError)?.code != .unknownItem { throw error }
    }

    static func deletionRecordID(packID: String, zoneID: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: deletionRecordPrefix + packID, zoneID: zoneID)
    }

    static func deletedPackID(recordName: String) -> String? {
        guard recordName.hasPrefix(deletionRecordPrefix) else { return nil }
        let id = String(recordName.dropFirst(deletionRecordPrefix.count))
        return id.count == 64 && id.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) ? id : nil
    }

    static func deletionRecord(packID: String, id: CKRecord.ID) -> CKRecord {
        let record = CKRecord(recordType: LibraryResourceField.recordType, recordID: id)
        record[.resourceID] = packID as NSString
        record[.resourceKind] = Self.deletionResourceKind as NSString
        return record
    }

    // Reuse the production LibraryResource field types, isolated by zone and kind.
    // This does not require new record types, fields, or query indexes in CloudKit.
    static func catalogRecord(_ pack: CloudVocabularyPack, id: CKRecord.ID) throws -> CKRecord {
        let record = CKRecord(recordType: LibraryResourceField.recordType, recordID: id)
        record[.resourceID] = pack.id as NSString
        record[.resourceKind] = Self.packResourceKind as NSString
        record[.payload] = try JSONEncoder().encode(pack) as NSData
        return record
    }

    static func chunkRecord(id: CKRecord.ID, data: Data, fileURL: URL) -> CKRecord {
        let record = CKRecord(recordType: LibraryResourceField.recordType, recordID: id)
        record[.resourceID] = id.recordName as NSString
        record[.resourceKind] = Self.chunkResourceKind as NSString
        record[.asset] = CKAsset(fileURL: fileURL)
        record[.assetHash] = CloudVocabularyPack.digest(data) as NSString
        record[.assetByteSize] = NSNumber(value: data.count)
        return record
    }
}
