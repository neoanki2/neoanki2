import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

// The missing-media check decoded every item in the library to find the few
// with attachment fields, then checked each file with its own filesystem
// calls. It now pages through only attachment items and confirms files
// against one directory listing.

private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

@Test func attachmentPagesReturnExactlyTheItemsWithMediaFieldsInCreationOrder() async throws {
    let root = TestTemporaryDirectory.url.appendingPathComponent("media-pages-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try ItemStore(databaseURL: root.appendingPathComponent("library.sqlite"),
                              mediaStore: try MediaStore(rootDirectory: root))
    try await store.bootstrap()
    let caption = FieldDef(name: "Caption", type: .text, isRequired: true)
    let image = FieldDef(name: "Image", type: .image)
    let type = try await store.createItemType(ItemType(name: "Picture", fields: [caption, image], templates: [
        Template(name: "Recall", prompt: Side(slots: [.init(source: .field(caption.id))]),
                 answer: Side(slots: [.init(source: .field(image.id))]),
                 interaction: .reveal, skill: Skill(input: .text, output: .image, operation: .recall)),
    ]))
    // Media reservations expire relative to the commit time, so use today.
    let start = Date.now
    var withMedia: [UUID] = []
    for index in 0..<60 {
        let item: Item
        if index % 4 == 1 {
            let ref = try await store.media!.ingest(data: png + Data([UInt8(index)]), kind: .image, fileExtension: "png")
            item = Item(itemTypeID: type.id, fields: [
                .init(fieldID: caption.id, value: .text("Picture \(index)")),
                .init(fieldID: image.id, value: .media(ref)),
            ])
            withMedia.append(item.id)
        } else if index % 4 == 2 {
            // Mentioning the key in text is a harmless false positive.
            item = Item(itemTypeID: type.id, fields: [.init(fieldID: caption.id, value: .text("\"assetHash\" \(index)"))])
        } else {
            item = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
                .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Front \(index)")),
                .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Back \(index)")),
            ])
        }
        // Equal timestamps exercise the identifier tie-break.
        _ = try await store.createItem(item, now: start.addingTimeInterval(Double(index / 3)))
    }

    var paged: [Item] = []
    var cursor: ItemCreationCursor?
    var pages = 0
    repeat {
        let page = try await store.itemsReferencingMediaPage(after: cursor, limit: 4)
        #expect(page.items.count <= 4)
        paged += page.items
        cursor = page.next
        pages += 1
    } while cursor != nil && pages < 100

    let everything = try await store.database.fetchItemsPage(offset: 0, limit: 1_000).map(\.item)
    let expected = everything.filter { item in item.fields.contains { $0.value.mediaReference != nil } }
    #expect(expected.map(\.id).sorted { $0.uuidString < $1.uuidString } == withMedia.sorted { $0.uuidString < $1.uuidString })
    // Only attachment items (and text that spells the key) are decoded.
    let mediaPaged = paged.filter { item in item.fields.contains { $0.value.mediaReference != nil } }
    #expect(mediaPaged.map(\.id) == expected.map(\.id))
    #expect(paged.count < everything.count / 2)
    #expect(paged == everything.filter { paged.map(\.id).contains($0.id) })
}

@Test func localInventoryConfirmsExactlyTheFilesResolveFinds() async throws {
    let root = TestTemporaryDirectory.url.appendingPathComponent("media-inventory-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let media = try MediaStore(rootDirectory: root)
    var refs: [MediaRef] = []
    for index in 0..<6 {
        refs.append(try await media.ingest(data: png + Data([UInt8(index)]), kind: .image, fileExtension: "png"))
    }
    // One file is deleted, one replaced by a link out of the folder.
    try FileManager.default.removeItem(at: try await media.resolve(refs[0]))
    let outside = root.appendingPathComponent("outside.png")
    try (png + Data([9])).write(to: outside)
    let linked = try await media.resolve(refs[1])
    try FileManager.default.removeItem(at: linked)
    try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: outside)
    let invalid = MediaRef(kind: .image, assetHash: String(repeating: "A", count: 64), fileExtension: "png")

    let inventory = try await media.localInventory()
    for ref in refs + [invalid] {
        let resolves = (try? await media.resolve(ref)) != nil
        // A confirmed file always resolves; unconfirmed ones fall back to resolve.
        if inventory.confirmsPresence(of: ref) { #expect(resolves) }
    }
    #expect(!inventory.confirmsPresence(of: refs[0]))
    #expect(!inventory.confirmsPresence(of: refs[1]))
    #expect(!inventory.confirmsPresence(of: invalid))
    #expect(refs[2...].allSatisfy(inventory.confirmsPresence(of:)))
}
