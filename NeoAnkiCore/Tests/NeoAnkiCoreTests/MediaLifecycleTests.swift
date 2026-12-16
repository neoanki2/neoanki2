import CryptoKit
import Foundation
import NeoAnkiTestSupport
import SQLite3
import Testing
@testable import NeoAnkiCore

private let pngBytes = Data([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    0x00, 0x00, 0x00, 0x0D,
] + Array(repeating: UInt8(0), count: 8))

private func makeMediaStore() async throws -> (
    store: ItemStore,
    media: MediaStore,
    type: ItemType,
    firstImage: FieldDef,
    secondImage: FieldDef
) {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-media-lifecycle-\(UUID().uuidString)", isDirectory: true)
    let databaseURL = root.appendingPathComponent("test.sqlite")
    let store = try ItemStore(databaseURL: databaseURL)
    try await store.bootstrap()
    let media = try #require(await store.media)

    let front = FieldDef(name: "Front", type: .text, isRequired: true)
    let back = FieldDef(name: "Back", type: .text, isRequired: true)
    let firstImage = FieldDef(name: "Image 1", type: .image)
    let secondImage = FieldDef(name: "Image 2", type: .image)
    let type = try ItemTypeBuilder.makeItemType(
        name: "Media lifecycle",
        fields: [front, back, firstImage, secondImage]
    )
    _ = try await store.createItemType(type)
    return (store, media, type, firstImage, secondImage)
}

private func item(
    id: UUID = UUID(),
    type: ItemType,
    mediaFields: [(FieldDef, MediaRef)]
) -> Item {
    var fields = [
        FieldValue(fieldID: type.fields[0].id, value: .text("Front")),
        FieldValue(fieldID: type.fields[1].id, value: .text("Back")),
    ]
    fields.append(contentsOf: mediaFields.map {
        FieldValue(fieldID: $0.0.id, value: .media($0.1))
    })
    return Item(id: id, itemTypeID: type.id, fields: fields)
}

@Test func duplicateIngestRegistersOneUnreferencedAsset() async throws {
    let context = try await makeMediaStore()
    let first = try await context.media.ingest(data: pngBytes, kind: .image, fileExtension: "png")
    let second = try await context.media.ingest(data: pngBytes, kind: .image, fileExtension: "png")

    #expect(first.assetHash == second.assetHash)
    #expect(try await context.store.mediaAsset(hash: first.assetHash)?.refCount == 0)
    let mediaRoot = await context.media.rootDirectory
    let mediaDirectory = mediaRoot.appendingPathComponent("media")
    #expect(try FileManager.default.contentsOfDirectory(atPath: mediaDirectory.path).count == 1)
}

@Test func duplicateReferencesEditsAndDeletesApplyExactDeltas() async throws {
    let context = try await makeMediaStore()
    let first = try await context.media.ingest(data: pngBytes, kind: .image, fileExtension: "png")
    var otherBytes = pngBytes
    otherBytes.append(0x01)
    let second = try await context.media.ingest(data: otherBytes, kind: .image, fileExtension: "png")
    var saved = item(
        type: context.type,
        mediaFields: [(context.firstImage, first), (context.secondImage, first)]
    )

    _ = try await context.store.createItem(saved)
    #expect(try await context.store.mediaAsset(hash: first.assetHash)?.refCount == 2)

    saved.fields = saved.fields.filter { $0.fieldID != context.secondImage.id }
    saved.fields.append(FieldValue(fieldID: context.secondImage.id, value: .media(second)))
    _ = try await context.store.updateItem(saved)
    #expect(try await context.store.mediaAsset(hash: first.assetHash)?.refCount == 1)
    #expect(try await context.store.mediaAsset(hash: second.assetHash)?.refCount == 1)

    #expect(try await context.store.deleteItem(id: saved.id))
    #expect(try await context.store.mediaAsset(hash: first.assetHash) == nil)
    #expect(try await context.store.mediaAsset(hash: second.assetHash) == nil)
    await #expect(throws: MediaError.readFailed) {
        _ = try await context.media.resolve(first)
    }
    await #expect(throws: MediaError.readFailed) {
        _ = try await context.media.resolve(second)
    }
}

@Test func failedItemCreateRollsBackReferenceDeltas() async throws {
    let context = try await makeMediaStore()
    let first = try await context.media.ingest(data: pngBytes, kind: .image, fileExtension: "png")
    var otherBytes = pngBytes
    otherBytes.append(0x02)
    let second = try await context.media.ingest(data: otherBytes, kind: .image, fileExtension: "png")
    let duplicateID = UUID()

    _ = try await context.store.createItem(
        item(id: duplicateID, type: context.type, mediaFields: [(context.firstImage, first)])
    )
    await #expect(throws: DatabaseError.self) {
        _ = try await context.store.createItem(
            item(id: duplicateID, type: context.type, mediaFields: [(context.firstImage, second)])
        )
    }

    #expect(try await context.store.mediaAsset(hash: first.assetHash)?.refCount == 1)
    #expect(try await context.store.mediaAsset(hash: second.assetHash)?.refCount == 0)
}

@Test func sharedAssetSurvivesUntilLastItemIsDeleted() async throws {
    let context = try await makeMediaStore()
    let firstRef = try await context.media.ingest(
        data: pngBytes, kind: .image, fileExtension: "png"
    )
    let secondRef = try await context.media.ingest(
        data: pngBytes, kind: .image, fileExtension: "png"
    )
    let first = item(type: context.type, mediaFields: [(context.firstImage, firstRef)])
    let second = item(type: context.type, mediaFields: [(context.firstImage, secondRef)])
    _ = try await context.store.createItem(first)
    _ = try await context.store.createItem(second)

    #expect(try await context.store.deleteItem(id: first.id))
    #expect(try await context.store.mediaAsset(hash: firstRef.assetHash)?.refCount == 1)
    _ = try await context.media.resolve(firstRef)

    #expect(try await context.store.deleteItem(id: second.id))
    #expect(try await context.store.mediaAsset(hash: firstRef.assetHash) == nil)
    await #expect(throws: MediaError.readFailed) {
        _ = try await context.media.resolve(firstRef)
    }
}

@Test func garbageCollectionHandlesMissingFiles() async throws {
    let context = try await makeMediaStore()
    let ref = try await context.media.ingest(data: pngBytes, kind: .image, fileExtension: "png")
    let saved = item(type: context.type, mediaFields: [(context.firstImage, ref)])
    _ = try await context.store.createItem(saved)
    let resolved = try await context.media.resolve(ref)
    try FileManager.default.removeItem(at: resolved)

    #expect(try await context.store.deleteItem(id: saved.id))
    #expect(try await context.store.mediaAsset(hash: ref.assetHash) == nil)
}

@Test func orphanDeletionRejectsTraversalComponents() async throws {
    let context = try await makeMediaStore()
    let mediaRoot = await context.media.rootDirectory
    let sentinel = mediaRoot.appendingPathComponent("sentinel.png")
    try pngBytes.write(to: sentinel)
    let hostile = MediaAsset(
        hash: "../../sentinel",
        kind: .image,
        byteSize: pngBytes.count,
        fileExtension: "png",
        createdAt: .now,
        refCount: 0
    )

    await #expect(throws: MediaError.sandboxViolation) {
        _ = try await context.media.collectOrphan(hostile)
    }
    #expect(FileManager.default.fileExists(atPath: sentinel.path))
}

@Test func freshIngestReservationSurvivesGCUntilItemCommit() async throws {
    let context = try await makeMediaStore()
    let ref = try await context.media.ingest(data: pngBytes, kind: .image, fileExtension: "png")

    #expect(try await context.store.collectMediaGarbage() == 0)
    _ = try await context.media.resolve(ref)

    let saved = item(
        type: context.type,
        mediaFields: [(context.firstImage, ref)]
    )
    _ = try await context.store.createItem(saved)
    #expect(try await context.store.deleteItem(id: saved.id))
    #expect(try await context.store.mediaAsset(hash: ref.assetHash) == nil)
    await #expect(throws: MediaError.readFailed) {
        _ = try await context.media.resolve(ref)
    }
}

@Test func staleIngestReservationIsCleanedAndCollected() async throws {
    let context = try await makeMediaStore()
    let ref = try await context.media.ingest(data: pngBytes, kind: .image, fileExtension: "png")
    let afterExpiry = Date.now.addingTimeInterval(MediaStore.reservationLifetime + 1)

    #expect(try await context.store.collectMediaGarbage(asOf: afterExpiry) == 1)
    #expect(try await context.store.mediaAsset(hash: ref.assetHash) == nil)
    await #expect(throws: MediaError.readFailed) {
        _ = try await context.media.resolve(ref)
    }
}

@Test func failedLaterImportRowRemovesOnlyAssetsCreatedByImport() async throws {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-import-rollback-\(UUID().uuidString)", isDirectory: true)
    let store = try ItemStore(databaseURL: root.appendingPathComponent("test.sqlite"))
    try await store.bootstrap()
    let media = try #require(await store.media)
    let image = FieldDef(name: "Image", type: .image, isRequired: true)
    let caption = FieldDef(name: "Caption", type: .text, isRequired: true)
    let template = Template(
        name: "Card",
        prompt: Side(slots: [Slot(source: .field(image.id))]),
        answer: Side(slots: [Slot(source: .field(caption.id))]),
        interaction: .reveal,
        skill: Skill(input: .image, output: .text, operation: .recognize)
    )
    let type = ItemType(name: "Rollback Media", fields: [image, caption], templates: [template])
    _ = try await store.createItemType(type)

    let existingRef = try await media.ingest(data: pngBytes, kind: .image, fileExtension: "png")
    let existingItem = Item(
        itemTypeID: type.id,
        fields: [
            FieldValue(fieldID: image.id, value: .media(existingRef)),
            FieldValue(fieldID: caption.id, value: .text("Existing")),
        ]
    )
    _ = try await store.createItem(existingItem)
    var newBytes = pngBytes
    newBytes.append(0x7F)
    let newHash = SHA256.hash(data: newBytes).map { String(format: "%02x", $0) }.joined()
    let json = """
    {
      "itemType": "Rollback Media",
      "rows": [
        {
          "Image": {
            "base64": "\(pngBytes.base64EncodedString())",
            "fileExtension": "png"
          },
          "Caption": "Deduplicated"
        },
        {
          "Image": {
            "base64": "\(newBytes.base64EncodedString())",
            "fileExtension": "png"
          }
        }
      ]
    }
    """.data(using: .utf8)!

    await #expect(throws: DatabaseError.requiredFieldEmpty("Caption")) {
        try await store.importItems(from: json, adapter: JSONImportAdapter())
    }

    #expect(try await store.listItems().map(\.id) == [existingItem.id])
    #expect(try await store.mediaAsset(hash: existingRef.assetHash)?.refCount == 1)
    _ = try await media.resolve(existingRef)
    #expect(try await store.mediaAsset(hash: newHash) == nil)
    let rolledBack = MediaRef(kind: .image, assetHash: newHash, fileExtension: "png")
    await #expect(throws: MediaError.readFailed) {
        _ = try await media.resolve(rolledBack)
    }
}

@Test(arguments: [false, true])
func cleanupRepairsLegacyZeroCountsBeforeDeletingLiveMedia(cancelDraft: Bool) async throws {
    let context = try await makeMediaStore()
    let root = await context.media.rootDirectory
    defer { try? FileManager.default.removeItem(at: root) }
    let ref = try await context.media.ingest(data: pngBytes, kind: .image, fileExtension: "png")
    _ = try await context.store.createItem(item(type: context.type, mediaFields: [(context.firstImage, ref)]))
    // Reproduce an older sync client's stale bookkeeping, with a live item
    // reference and a draft reservation for the same content-addressed bytes.
    let draft = try await context.media.ingest(data: pngBytes, kind: .image, fileExtension: "png")
    var handle: OpaquePointer?
    #expect(sqlite3_open(root.appendingPathComponent("test.sqlite").path, &handle) == SQLITE_OK)
    let database = try #require(handle)
    defer { sqlite3_close(database) }
    #expect(sqlite3_exec(database, "UPDATE media_assets SET ref_count = 0;", nil, nil, nil) == SQLITE_OK)
    if cancelDraft {
        try await context.media.discardDraftReference(draft)
    } else {
        #expect(try await context.store.collectMediaGarbage(asOf: .now.addingTimeInterval(48 * 60 * 60)) == 0)
    }
    #expect(try await context.store.mediaAsset(hash: ref.assetHash)?.refCount == 1)
    _ = try await context.media.resolve(ref)
}

@Test func staleGarbageCandidateCannotDeleteAnAdoptedAsset() async throws {
    let context = try await makeMediaStore()
    let root = await context.media.rootDirectory
    defer { try? FileManager.default.removeItem(at: root) }
    let ref = try await context.media.ingest(data: pngBytes, kind: .image, fileExtension: "png")
    let candidate = try #require(try await context.store.mediaAsset(hash: ref.assetHash))
    #expect(candidate.refCount == 0)
    _ = try await context.store.createItem(item(type: context.type, mediaFields: [(context.firstImage, ref)]))
    #expect(try await context.media.collectOrphan(candidate) == false)
    _ = try await context.media.resolve(ref)
    #expect(try await context.store.mediaAsset(hash: ref.assetHash)?.refCount == 1)
}
