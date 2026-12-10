import CryptoKit
import Foundation
import NeoAnkiTestSupport
import SQLite3
import Testing
@testable import NeoAnkiCore

/// Restore drills: a library with items, reviews, and media is backed up,
/// damaged, and restored; damaged archives are rejected before any change.
private struct BackupFixture {
    let root: URL
    let store: ItemStore
    let media: MediaStore
    let mediaType: ItemType
    let mediaRef: MediaRef
    let reviewedCardIDs: [UUID]
    let reviewedAt: Date

    static func make() async throws -> BackupFixture {
        let root = TestTemporaryDirectory.url
            .appendingPathComponent("library-backup-tests-\(UUID().uuidString)", isDirectory: true)
        let libraryRoot = root.appendingPathComponent("library", isDirectory: true)
        let media = try MediaStore(rootDirectory: libraryRoot)
        let store = try ItemStore(databaseURL: libraryRoot.appendingPathComponent("neoanki2.sqlite"), mediaStore: media)
        try await store.bootstrap()
        let start = Date(timeIntervalSince1970: 1_760_000_000)

        let caption = FieldDef(name: "Caption", type: .text, isRequired: true)
        let image = FieldDef(name: "Image", type: .image, isRequired: true)
        let mediaType = ItemType(name: "Labeled Image", fields: [caption, image], templates: [
            Template(name: "Recall", prompt: Side(slots: [.init(source: .field(image.id))]),
                     answer: Side(slots: [.init(source: .field(caption.id))]),
                     interaction: .reveal, skill: Skill(input: .image, output: .text, operation: .recall)),
        ])
        _ = try await store.createItemType(mediaType)
        let deck = try await store.createDeck(Deck(name: "Drill"))
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        png.append(Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }))
        let ref = try await media.ingest(data: png, kind: .image, fileExtension: "png", altText: "A diagram")
        _ = try await store.createItem(Item(itemTypeID: mediaType.id, fields: [
            FieldValue(fieldID: caption.id, value: .text("Femur")),
            FieldValue(fieldID: image.id, value: .media(ref)),
        ], deckID: deck.id), now: start)
        for index in 0..<4 {
            _ = try await store.createItem(Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
                FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Question \(index)")),
                FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer \(index)")),
            ], deckID: index.isMultiple(of: 2) ? deck.id : nil), now: start)
        }
        let reviewedAt = start.addingTimeInterval(60)
        let due = try await store.fetchDueCards(asOf: reviewedAt)
        let reviewed = Array(due.prefix(3).map(\.id))
        for (offset, cardID) in reviewed.enumerated() {
            try await store.submitReview(cardID: cardID, rating: offset == 0 ? .again : .good, now: reviewedAt)
        }
        return BackupFixture(root: root, store: store, media: media, mediaType: mediaType, mediaRef: ref,
                             reviewedCardIDs: reviewed, reviewedAt: reviewedAt)
    }

    var libraryRoot: URL { root.appendingPathComponent("library", isDirectory: true) }

    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

private struct LibraryObservation: Equatable {
    let items: [SavedItemSummary]
    let itemTypeNames: [String]
    let reviewCounts: [UUID: Int]
    let dueNow: Int
    let dueTomorrow: Int
    let mediaDigest: String?

    static func capture(_ fixture: BackupFixture) async throws -> LibraryObservation {
        var counts: [UUID: Int] = [:]
        for id in fixture.reviewedCardIDs { counts[id] = try await fixture.store.reviewLogCount(for: id) }
        let mediaDigest = (try? await fixture.media.resolve(fixture.mediaRef))
            .flatMap { try? Data(contentsOf: $0) }
            .map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
        let now = fixture.reviewedAt.addingTimeInterval(120)
        return LibraryObservation(
            items: try await fixture.store.listItems().sorted { $0.id.uuidString < $1.id.uuidString },
            itemTypeNames: try await fixture.store.listItemTypes().map(\.name).sorted(),
            reviewCounts: counts,
            dueNow: try await fixture.store.dueCount(scope: .allDecks, asOf: now),
            dueTomorrow: try await fixture.store.dueCount(scope: .allDecks, asOf: now.addingTimeInterval(86_400 * 3)),
            mediaDigest: mediaDigest
        )
    }
}

@Test func restoreDrillRoundTripsItemsReviewsDueCountsMediaAndItemTypes() async throws {
    let fixture = try await BackupFixture.make()
    defer { fixture.cleanup() }
    let original = try await LibraryObservation.capture(fixture)
    #expect(original.mediaDigest == fixture.mediaRef.assetHash)
    #expect(original.reviewCounts.values.allSatisfy { $0 == 1 })

    let archive = fixture.root.appendingPathComponent("Drill.neobackup")
    let manifest = try await fixture.store.createLibraryBackup(at: archive, now: fixture.reviewedAt)
    #expect(manifest.counts.items == 5)
    #expect(manifest.counts.reviews == 3)
    #expect(manifest.media.map(\.hash) == [fixture.mediaRef.assetHash])
    #expect(manifest.missingMedia.isEmpty)
    let verification = try await LibraryBackup.verify(at: archive)
    #expect(verification.manifest == manifest)
    #expect(verification.warnings.isEmpty)

    // Damage: delete and add items, grade again, and lose the media file.
    let victim = try #require(original.items.first { $0.itemTypeID == BuiltInItemTypes.basicID })
    _ = try await fixture.store.deleteItem(id: victim.id, now: fixture.reviewedAt.addingTimeInterval(10))
    _ = try await fixture.store.createItem(Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
        FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("After backup")),
        FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Lost on restore")),
    ]), now: fixture.reviewedAt.addingTimeInterval(20))
    var regraded = false
    for id in fixture.reviewedCardIDs where !regraded {
        regraded = (try? await fixture.store.submitReview(cardID: id, rating: .easy,
            now: fixture.reviewedAt.addingTimeInterval(30))) != nil
    }
    #expect(regraded)
    try FileManager.default.removeItem(at: try await fixture.media.resolve(fixture.mediaRef))
    let damaged = try await LibraryObservation.capture(fixture)
    let damagedCounts = try await fixture.store.libraryBackupCounts()
    #expect(damaged != original)
    // Review rows outlive deleted items, so the table holds the regrade too.
    #expect(damagedCounts.reviews == manifest.counts.reviews + 1)
    #expect(damaged.mediaDigest == nil)

    let syncState = fixture.libraryRoot.appendingPathComponent("Cloud Sync", isDirectory: true)
    try FileManager.default.createDirectory(at: syncState, withIntermediateDirectories: true)
    try Data("engine".utf8).write(to: syncState.appendingPathComponent("cloud-sync-metadata.plist"))
    let safetyCopy = fixture.libraryRoot.appendingPathComponent("Restore Safety Copies/Before restore.neobackup")
    let retired = fixture.libraryRoot.appendingPathComponent("Restore Safety Copies/Before restore sync state", isDirectory: true)
    let result = try await fixture.store.restoreLibraryBackup(from: archive, safetyCopy: safetyCopy,
        retiringSyncState: [syncState], retiredStateDirectory: retired)

    #expect(result.restored == manifest)
    #expect(result.previousCounts == damagedCounts)
    let restored = try await LibraryObservation.capture(fixture)
    #expect(restored == original)
    #expect(try await fixture.store.libraryBackupCounts() == manifest.counts)
    #expect(try await fixture.store.listItemTypes().contains { $0.id == fixture.mediaType.id && $0.name == fixture.mediaType.name })

    // The pre-restore library is preserved as its own verified archive.
    let safety = try await LibraryBackup.verify(at: safetyCopy)
    #expect(safety.manifest.counts == result.previousCounts)
    #expect(safety.manifest.missingMedia.map(\.hash) == [fixture.mediaRef.assetHash])
    #expect(!FileManager.default.fileExists(atPath: syncState.path))
    #expect(FileManager.default.fileExists(atPath: retired.appendingPathComponent("Cloud Sync/cloud-sync-metadata.plist").path))
    #expect(result.retiredSyncStateURLs.count == 1)
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: fixture.libraryRoot.path)
    #expect(!leftovers.contains { $0.hasPrefix(".restore-staging-") })

    // The restored library keeps working: a new review and item commit normally.
    let next = try #require(try await fixture.store.fetchDueCards(asOf: fixture.reviewedAt.addingTimeInterval(200)).first)
    try await fixture.store.submitReview(cardID: next.id, rating: .good, now: fixture.reviewedAt.addingTimeInterval(200))
    #expect(try await fixture.store.libraryBackupCounts().reviews == manifest.counts.reviews + 1)
}

@Test func damagedPartialAndForeignArchivesAreRejectedWithoutTouchingTheLibrary() async throws {
    let fixture = try await BackupFixture.make()
    defer { fixture.cleanup() }
    let archive = fixture.root.appendingPathComponent("Good.neobackup")
    try await fixture.store.createLibraryBackup(at: archive, now: fixture.reviewedAt)
    let bytes = try Data(contentsOf: archive)

    var candidates: [(String, Data)] = []
    candidates.append(("truncated", bytes.prefix(bytes.count / 2)))
    var flipped = bytes
    for offset in stride(from: bytes.count / 3, to: bytes.count * 2 / 3, by: 4_096) { flipped[offset] ^= 0xFF }
    candidates.append(("bit-flipped", flipped))
    candidates.append(("foreign", Data(#"{"itemType":"Basic","rows":[]}"#.utf8)))
    candidates.append(("empty", Data()))

    // A structurally valid archive whose manifest disagrees with its content.
    let tampered = fixture.root.appendingPathComponent("tampered.neobackup")
    try bytes.write(to: tampered)
    try tamperManifestCounts(at: tampered)
    candidates.append(("tampered-manifest", try Data(contentsOf: tampered)))

    let before = try await LibraryObservation.capture(fixture)
    let cursor = try await fixture.store.currentChangeCursor()
    for (label, data) in candidates {
        let candidate = fixture.root.appendingPathComponent("\(label).neobackup")
        try data.write(to: candidate)
        await #expect(throws: LibraryBackupError.self, "verify \(label)") {
            _ = try await LibraryBackup.verify(at: candidate)
        }
        let safetyCopy = fixture.root.appendingPathComponent("safety-\(label).neobackup")
        await #expect(throws: LibraryBackupError.self, "restore \(label)") {
            _ = try await fixture.store.restoreLibraryBackup(from: candidate, safetyCopy: safetyCopy)
        }
        #expect(!FileManager.default.fileExists(atPath: safetyCopy.path), "\(label) must fail before the safety copy")
    }
    #expect(try await LibraryObservation.capture(fixture) == before)
    #expect(try await fixture.store.currentChangeCursor() == cursor)
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: fixture.libraryRoot.path)
    #expect(!leftovers.contains { $0.hasPrefix(".restore-staging-") })
}

@Test func backupRecordsMediaThatIsNotOnThisDeviceAndStillRestores() async throws {
    let fixture = try await BackupFixture.make()
    defer { fixture.cleanup() }
    try FileManager.default.removeItem(at: try await fixture.media.resolve(fixture.mediaRef))
    let archive = fixture.root.appendingPathComponent("Partial.neobackup")
    let manifest = try await fixture.store.createLibraryBackup(at: archive)
    #expect(manifest.media.isEmpty)
    #expect(manifest.missingMedia.map(\.hash) == [fixture.mediaRef.assetHash])
    let verification = try await LibraryBackup.verify(at: archive)
    #expect(verification.warnings.count == 1)
    let result = try await fixture.store.restoreLibraryBackup(
        from: archive, safetyCopy: fixture.root.appendingPathComponent("safety.neobackup"))
    #expect(result.restored.counts == manifest.counts)
}

/// A library switches to WAL once statistics open a concurrent reader, and
/// real libraries stay in WAL. Its backup snapshot used to inherit the WAL
/// header, so the read-only inspection could not open it and verification
/// reported "The embedded library could not be read."
@Test func backupOfAWALModeLibraryVerifiesAndRestores() async throws {
    let fixture = try await BackupFixture.make()
    defer { fixture.cleanup() }
    try await fixture.store.database.enableConcurrentStatisticsReads()
    let databaseURL = fixture.libraryRoot.appendingPathComponent("neoanki2.sqlite")
    #expect(try sqliteHeaderJournalVersions(databaseURL) == [2, 2])
    let original = try await LibraryObservation.capture(fixture)

    let archive = fixture.root.appendingPathComponent("WAL.neobackup")
    let manifest = try await fixture.store.createLibraryBackup(at: archive, now: fixture.reviewedAt)
    #expect(manifest.counts.items == 5)
    let verification = try await LibraryBackup.verify(at: archive)
    #expect(verification.manifest == manifest)

    // The archived database is a single rollback-journal file.
    let extracted = fixture.root.appendingPathComponent("extracted", isDirectory: true)
    _ = try LibraryBackup.verifyAndExtract(at: archive, into: extracted)
    #expect(try sqliteHeaderJournalVersions(extracted.appendingPathComponent(LibraryBackup.databaseEntryName)) == [1, 1])

    _ = try await fixture.store.createItem(Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
        FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("After backup")),
        FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Lost on restore")),
    ]), now: fixture.reviewedAt.addingTimeInterval(20))
    let result = try await fixture.store.restoreLibraryBackup(
        from: archive, safetyCopy: fixture.root.appendingPathComponent("wal-safety.neobackup"))
    #expect(result.restored == manifest)
    #expect(try await LibraryObservation.capture(fixture) == original)
    _ = try await LibraryBackup.verify(at: fixture.root.appendingPathComponent("wal-safety.neobackup"))

    // A fresh connection reads the restored library intact.
    let reopened = try ItemStore(databaseURL: databaseURL, mediaStore: fixture.media)
    try await reopened.bootstrap()
    #expect(try await reopened.libraryBackupCounts() == manifest.counts)
    let integrity = try BackupDatabaseInspection.inspect(databaseURL)
    #expect(integrity.counts == manifest.counts)
}

private func sqliteHeaderJournalVersions(_ url: URL) throws -> [UInt8] {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    try handle.seek(toOffset: 18)
    return Array(try handle.read(upToCount: 2) ?? Data())
}

private func tamperManifestCounts(at url: URL) throws {
    let archive = try BackupArchive.openForReading(url)
    var manifest = try archive.readManifest()
    archive.close()
    manifest = LibraryBackupManifest(createdAt: manifest.createdAt, libraryID: manifest.libraryID,
        schemaVersion: manifest.schemaVersion, databaseSHA256: manifest.databaseSHA256,
        databaseByteSize: manifest.databaseByteSize,
        counts: LibraryBackupCounts(decks: 99, itemTypes: 99, items: 99, cards: 99, reviews: 99, mediaFiles: 1),
        media: manifest.media, missingMedia: manifest.missingMedia)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(manifest)
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    var handle: OpaquePointer?
    guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let handle else {
        throw LibraryBackupError.notABackup
    }
    defer { sqlite3_close(handle) }
    let connection = BackupSQLite(handle: handle, damage: "tamper")
    try connection.execute("UPDATE archive_manifest SET manifest = ?, manifest_sha256 = ?;", [.blob(data), .text(digest)])
}
