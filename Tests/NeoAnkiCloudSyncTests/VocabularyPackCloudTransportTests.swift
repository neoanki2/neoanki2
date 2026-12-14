import CloudKit
import Foundation
import NeoAnkiTestSupport
import NeoAnkiVocabularyKit
import Testing
@testable import NeoAnkiCloudSync

@Test func packCloudCatalogExcludesAssetsAndReusesProductionSchemaInSeparateZone() throws {
    #expect(CKVocabularyPackCloudTransport.zoneName != CKSyncEngineTransport.zoneName)
    #expect(CKVocabularyPackCloudTransport.catalogKeys == ["resourceKind", "payload"])
    #expect(CKVocabularyPackCloudTransport.chunkMetadataKeys == ["resourceKind", "assetHash", "assetByteSize"])
    let manifest = VocabularyPackManifest(id: "fixture", title: "Fixture", languages: ["uk"],
        capabilities: [.lexicon, .pronunciation], entryCount: 0, databaseSHA256: CloudVocabularyPack.digest(Data()))
    let data = try CloudVocabularyPack.manifestData(manifest)
    let pack = try CloudVocabularyPack(manifest: manifest, files: [
        .init(path: "manifest.json", byteCount: Int64(data.count), sha256: CloudVocabularyPack.digest(data)),
        .init(path: "lexicon.sqlite", byteCount: 0, sha256: manifest.databaseSHA256)
    ])
    let zone = CKRecordZone.ID(zoneName: CKVocabularyPackCloudTransport.zoneName, ownerName: CKCurrentUserDefaultName)
    let record = try CKVocabularyPackCloudTransport.catalogRecord(pack, id: .init(recordName: pack.id, zoneID: zone))
    #expect(record.recordType == "LibraryResource")
    #expect(Set(record.allKeys()) == ["resourceID", "resourceKind", "payload"])
    #expect(record["resourceKind"] as? String == "vocabularyPack")
    #expect(try JSONDecoder().decode(CloudVocabularyPack.self, from: #require(record["payload"] as? Data)) == pack)
    let bytes = Data([1, 2, 3])
    let chunk = CKVocabularyPackCloudTransport.chunkRecord(id: .init(recordName: pack.chunkID(file: 1, chunk: 0), zoneID: zone),
        data: bytes, fileURL: TestTemporaryDirectory.url.appendingPathComponent("fixture"))
    #expect(chunk.recordType == "LibraryResource")
    #expect(Set(chunk.allKeys()) == ["resourceID", "resourceKind", "asset", "assetHash", "assetByteSize"])
    #expect(chunk["assetHash"] as? String == CloudVocabularyPack.digest(bytes))
    #expect((chunk["assetByteSize"] as? NSNumber)?.intValue == 3)
}

@Test func packDeletionTombstonesAreRecognizedAndMissingRecordsCountAsDeleted() throws {
    let zone = CKRecordZone.ID(zoneName: CKVocabularyPackCloudTransport.zoneName, ownerName: CKCurrentUserDefaultName)
    let packID = CloudVocabularyPack.digest(Data("pack".utf8))
    let id = CKVocabularyPackCloudTransport.deletionRecordID(packID: packID, zoneID: zone)
    #expect(id.recordName != packID, "A tombstone must never replace the catalog record name.")
    #expect(CKVocabularyPackCloudTransport.deletedPackID(recordName: id.recordName) == packID)
    #expect(CKVocabularyPackCloudTransport.deletedPackID(recordName: packID) == nil)
    #expect(CKVocabularyPackCloudTransport.deletedPackID(recordName: "deleted-\(packID)-1-0") == nil)
    #expect(CKVocabularyPackCloudTransport.deletedPackID(recordName: "deleted-\(packID.uppercased())") == nil)
    let record = CKVocabularyPackCloudTransport.deletionRecord(packID: packID, id: id)
    #expect(record.recordType == "LibraryResource")
    #expect(Set(record.allKeys()) == ["resourceID", "resourceKind"])
    #expect(record["resourceKind"] as? String == "vocabularyPackDeletion")
    #expect(CKVocabularyPackCloudTransport.deletionBatchSize <= 400)
    try CKVocabularyPackCloudTransport.acceptDeletion(.success(()))
    try CKVocabularyPackCloudTransport.acceptDeletion(.failure(CKError(.unknownItem)))
    #expect(throws: CKError.self) { try CKVocabularyPackCloudTransport.acceptDeletion(.failure(CKError(.networkFailure))) }
    #expect(throws: (any Error).self) { try CKVocabularyPackCloudTransport.acceptDeletion(nil) }
}

private func cloudFixture(_ manifestJSON: Data) throws -> CloudVocabularyPack {
    let manifest = try JSONDecoder().decode(VocabularyPackManifest.self, from: manifestJSON)
    return try CloudVocabularyPack(manifestJSON: manifestJSON, files: [
        .init(path: "manifest.json", byteCount: Int64(manifestJSON.count), sha256: CloudVocabularyPack.digest(manifestJSON)),
        .init(path: "lexicon.sqlite", byteCount: 0, sha256: manifest.databaseSHA256),
    ])
}

private func futureManifestJSON(id: String, formatVersion: Int = 1) throws -> Data {
    let object: [String: Any] = [
        "format": "neoanki-vocabulary-pack", "formatVersion": formatVersion, "id": id, "title": "Future",
        "languages": ["ja"], "targetLanguage": "ja", "hostLanguage": "en", "capabilities": ["lexicon"],
        "entryCount": 0, "databaseFile": "lexicon.sqlite", "databaseSHA256": CloudVocabularyPack.digest(Data()),
        "mediaFiles": [], "aKeyFromALaterVersion": ["nested": true],
    ]
    return try CloudVocabularyPack.canonicalManifestData(JSONSerialization.data(withJSONObject: object))
}

@Test func catalogEntriesWithKeysFromALaterVersionVerifyAgainstTheirExactBytes() throws {
    let bytes = try futureManifestJSON(id: "future")
    let pack = try cloudFixture(bytes)
    // This version drops the unknown key when it decodes the manifest, so a re-encoding differs;
    // the identity and the manifest file checksum still verify against the uploaded bytes.
    #expect(try CloudVocabularyPack.manifestData(pack.manifest) != bytes)
    #expect(pack.id == CloudVocabularyPack.digest(bytes))
    try pack.validate()
    let payload = try JSONEncoder().encode(pack)
    #expect(try CKVocabularyPackCloudTransport.catalogPack(payload, recordName: pack.id) == pack)

    // A manifest that does not match its bytes, or a record named for another pack, is rejected.
    var altered = pack
    altered.manifest.title = "Changed"
    #expect(throws: (any Error).self) { try CKVocabularyPackCloudTransport.catalogPack(JSONEncoder().encode(altered), recordName: pack.id) }
    #expect(throws: (any Error).self) { try CKVocabularyPackCloudTransport.catalogPack(payload, recordName: "another") }
    #expect(throws: (any Error).self) { try CKVocabularyPackCloudTransport.catalogPack(Data("{}".utf8), recordName: pack.id) }
}

@Test func catalogEntriesListFormatsThisVersionReadsAndRefuseLaterOnes() throws {
    let compact = try cloudFixture(futureManifestJSON(id: "compact", formatVersion: 2))
    #expect(try CKVocabularyPackCloudTransport.catalogPack(JSONEncoder().encode(compact), recordName: compact.id) == compact)
    // A later format is refused for that entry alone, which the catalog reports as unreadable.
    let later = try cloudFixture(futureManifestJSON(id: "later", formatVersion: 3))
    #expect(throws: (any Error).self) { try later.validate() }
    #expect(throws: (any Error).self) { try CKVocabularyPackCloudTransport.catalogPack(JSONEncoder().encode(later), recordName: later.id) }
}

@Test func catalogEntriesWithoutManifestBytesKeepTheirIdentity() throws {
    let manifest = VocabularyPackManifest(id: "legacy", title: "Legacy", languages: ["uk"], capabilities: [.lexicon, .corpus],
                                          entryCount: 0, databaseSHA256: CloudVocabularyPack.digest(Data()))
    let data = try CloudVocabularyPack.manifestData(manifest)
    let legacy = try CloudVocabularyPack(manifest: manifest, files: [
        .init(path: "manifest.json", byteCount: Int64(data.count), sha256: CloudVocabularyPack.digest(data)),
        .init(path: "lexicon.sqlite", byteCount: 0, sha256: manifest.databaseSHA256),
    ])
    var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
    #expect(object["manifestJSON"] == nil)
    object.removeValue(forKey: "manifestJSON")
    let published = try JSONSerialization.data(withJSONObject: object)
    let read = try CKVocabularyPackCloudTransport.catalogPack(published, recordName: legacy.id)
    #expect(read.id == legacy.id)
    // Known keys canonicalize to the same bytes, so describing the same package again finds the
    // existing upload instead of creating a second version.
    #expect(try CloudVocabularyPack.canonicalManifestData(data) == data)
    #expect(try cloudFixture(data).id == legacy.id)
}
