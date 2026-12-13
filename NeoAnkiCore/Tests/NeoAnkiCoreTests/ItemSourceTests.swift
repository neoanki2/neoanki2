import Foundation
import NeoAnkiTestSupport
import SQLite3
import Testing
@testable import NeoAnkiCore

/// Source provenance: an item remembers where its content came from, through
/// edits, sync, backup, and migration, without affecting its cards.
private func sourceTestRoot() -> URL {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("item-source-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func makeSourceStore(root: URL = sourceTestRoot()) async throws -> ItemStore {
    let media = try MediaStore(rootDirectory: root)
    let store = try ItemStore(databaseURL: root.appendingPathComponent("neoanki2.sqlite"), mediaStore: media)
    try await store.bootstrap()
    return store
}

private func basicItem(_ front: String, _ back: String, source: ItemSource? = nil) -> Item {
    Item(
        itemTypeID: BuiltInItemTypes.basicID,
        fields: [
            FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text(front)),
            FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text(back)),
        ],
        source: source
    )
}

private let photosynthesisSource = ItemSource(
    title: "Photosynthesis — Biology Notes",
    url: URL(string: "https://example.org/biology/photosynthesis"),
    excerpt: "Chlorophyll absorbs mostly blue and red light.",
    locator: .textQuote(
        prefix: "In the thylakoid membrane, ",
        exact: "Chlorophyll absorbs mostly blue and red light.",
        suffix: " Green light is reflected."
    ),
    capturedAt: Date(timeIntervalSince1970: 1_765_000_000)
)

@Test func createdItemKeepsItsSourceWithoutChangingCards() async throws {
    let store = try await makeSourceStore()
    let item = basicItem("Which light does chlorophyll absorb?", "Mostly blue and red", source: photosynthesisSource)

    let saved = try await store.createItem(item)
    let fetched = try #require(try await store.fetchItem(id: item.id))

    #expect(fetched.item.source == photosynthesisSource)
    #expect(saved.cardCount == 1)
}

@Test func ordinaryEditsKeepTheStoredSourceAndExplicitClearRemovesIt() async throws {
    let store = try await makeSourceStore()
    let item = basicItem("Front", "Back", source: photosynthesisSource)
    _ = try await store.createItem(item)

    // Editors rebuild items from fields and may not carry the source along.
    var edited = basicItem("Edited front", "Back")
    edited = Item(id: item.id, itemTypeID: edited.itemTypeID, fields: edited.fields)
    _ = try await store.updateItem(edited)
    #expect(try await store.fetchItem(id: item.id)?.item.source == photosynthesisSource)

    var replacement = photosynthesisSource
    replacement.title = "Renamed page"
    var withNewSource = edited
    withNewSource.source = replacement
    _ = try await store.updateItem(withNewSource)
    #expect(try await store.fetchItem(id: item.id)?.item.source?.title == "Renamed page")

    #expect(try await store.setItemSource(nil, itemID: item.id))
    #expect(try await store.fetchItem(id: item.id)?.item.source == nil)
    #expect(try await store.fetchItem(id: item.id)?.item.fields == edited.fields)
    #expect(try await !store.setItemSource(photosynthesisSource, itemID: UUID()))
}

@Test func invalidSourcesAreRejectedBeforeAnyWrite() async throws {
    let store = try await makeSourceStore()
    let invalid: [ItemSource] = [
        ItemSource(url: URL(string: "javascript:alert(1)")),
        ItemSource(url: URL(string: "file:///etc/passwd")),
        ItemSource(excerpt: String(repeating: "a", count: ItemSource.maximumExcerptLength + 1)),
        ItemSource(title: String(repeating: "t", count: ItemSource.maximumTitleLength + 1)),
        ItemSource(locator: .textQuote(prefix: String(repeating: "p", count: 257), exact: "x", suffix: "")),
        ItemSource(locator: .page(0)),
        ItemSource(locator: .timestamp(seconds: -1)),
        ItemSource(),
    ]
    for source in invalid {
        await #expect(throws: DatabaseError.self) {
            _ = try await store.createItem(basicItem("Q", "A", source: source))
        }
    }
    #expect(try await store.listItems().isEmpty)

    let valid = basicItem("Q", "A")
    _ = try await store.createItem(valid)
    await #expect(throws: DatabaseError.self) {
        _ = try await store.setItemSource(ItemSource(url: URL(string: "ftp://example.org")), itemID: valid.id)
    }
}

@Test func sourceLimitsMatchDocumentation() {
    #expect(ItemSource.maximumExcerptLength == 10_000)
    #expect(ItemSource.maximumTitleLength == 1_000)
    #expect(ItemSource.maximumURLLength == 2_048)
    #expect(ItemSource.maximumQuoteContextLength == 256)
    #expect(ItemSource(url: URL(string: "https://example.org/" + String(repeating: "a", count: 2_048))).validationFailure != nil)
}

@Test func locatorsUseStableTaggedJSON() throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let locators: [ItemSourceLocator] = [
        .textQuote(prefix: "a ", exact: "b", suffix: " c"),
        .page(12),
        .timestamp(seconds: 83.5),
    ]
    let encoded = try locators.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
    #expect(encoded == [
        #"{"exact":"b","kind":"textQuote","prefix":"a ","suffix":" c"}"#,
        #"{"kind":"page","page":12}"#,
        #"{"kind":"timestamp","seconds":83.5}"#,
    ])
    for (locator, json) in zip(locators, encoded) {
        #expect(try JSONDecoder().decode(ItemSourceLocator.self, from: Data(json.utf8)) == locator)
    }
}

@Test func itemsEncodedWithoutSourceStillDecode() throws {
    let item = basicItem("Q", "A")
    let legacy = try JSONEncoder().encode(item)
    #expect(!String(decoding: legacy, as: UTF8.self).contains("source"))
    #expect(try JSONDecoder().decode(Item.self, from: legacy) == item)

    let withSource = basicItem("Q", "A", source: photosynthesisSource)
    #expect(try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(withSource)) == withSource)
}

@Test func synchronizedItemsCarryTheirSourceAndRemoteClearsApply() async throws {
    let sender = try await makeSourceStore()
    let receiver = try await makeSourceStore()
    let item = basicItem("Q", "A", source: photosynthesisSource)
    _ = try await sender.createItem(item)
    let record = try await sender.synchronizedItemRecord(id: item.id)
    #expect(record.item.source == photosynthesisSource)

    try await receiver.applySynchronizedBatch([.item(record.item, createdAt: record.createdAt, updatedAt: record.updatedAt)])
    #expect(try await receiver.fetchItem(id: item.id)?.item.source == photosynthesisSource)

    // The remote record is authoritative: a cleared source clears locally.
    var cleared = record.item
    cleared.source = nil
    try await receiver.applySynchronizedBatch([.item(cleared, createdAt: record.createdAt, updatedAt: .now)])
    #expect(try await receiver.fetchItem(id: item.id)?.item.source == nil)
}

@Test func sourceChangesAreTrackedForSync() async throws {
    let store = try await makeSourceStore()
    let item = basicItem("Q", "A")
    _ = try await store.createItem(item)
    let before = try await store.currentChangeCursor()

    #expect(try await store.setItemSource(photosynthesisSource, itemID: item.id))

    let changes = try await store.libraryChanges(after: before)
    #expect(changes.contains {
        $0.resourceKind == .item && $0.resourceID.caseInsensitiveCompare(item.id.uuidString) == .orderedSame
    })
}

@Test func backupAndRestoreKeepSources() async throws {
    let root = sourceTestRoot()
    let store = try await makeSourceStore(root: root)
    let item = basicItem("Q", "A", source: photosynthesisSource)
    _ = try await store.createItem(item)
    let archive = root.appendingPathComponent("Sources.neobackup")
    _ = try await store.createLibraryBackup(at: archive)

    #expect(try await store.setItemSource(nil, itemID: item.id))
    _ = try await store.restoreLibraryBackup(
        from: archive,
        safetyCopy: root.appendingPathComponent("Safety/Before restore.neobackup")
    )

    #expect(try await store.fetchItem(id: item.id)?.item.source == photosynthesisSource)
}

@Test func versionFortyOneMigrationAddsTheSourceColumnAndKeepsItems() async throws {
    let root = sourceTestRoot()
    let url = root.appendingPathComponent("neoanki2.sqlite")
    let item = basicItem("Before migration", "Still here")
    do {
        let store = try await makeSourceStore(root: root)
        _ = try await store.createItem(item)
    }
    try rewriteAsVersionFortyOne(url)

    let migrated = try await makeSourceStore(root: root)

    let fetched = try #require(try await migrated.fetchItem(id: item.id))
    #expect(fetched.item.fields == item.fields)
    #expect(fetched.item.source == nil)
    #expect(try await migrated.setItemSource(photosynthesisSource, itemID: item.id))
    #expect(try await migrated.fetchItem(id: item.id)?.item.source == photosynthesisSource)
}

private func rewriteAsVersionFortyOne(_ url: URL) throws {
    var handle: OpaquePointer?
    guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
        throw DatabaseError.queryFailed("Could not open the migration fixture.")
    }
    defer { sqlite3_close(handle) }
    let sql = """
        ALTER TABLE items DROP COLUMN source;
        UPDATE schema_version SET version = 41;
        """
    guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
        throw DatabaseError.queryFailed(String(cString: sqlite3_errmsg(handle)))
    }
}

@Test func replacingSourceEditClearsTheSourceInTheSameSave() async throws {
    let store = try await makeSourceStore()
    let item = basicItem("Front", "Back", source: photosynthesisSource)
    _ = try await store.createItem(item)

    let edited = Item(id: item.id, itemTypeID: item.itemTypeID, fields: basicItem("New front", "Back").fields)
    _ = try await store.updateItem(edited, replacingSource: true)

    let fetched = try #require(try await store.fetchItem(id: item.id)?.item)
    #expect(fetched.source == nil)
    #expect(fetched.fields == edited.fields)
}

@Test func expectedSnapshotsWithoutSourceStillMatchSourcedItems() async throws {
    let store = try await makeSourceStore()
    let item = basicItem("Q", "A", source: photosynthesisSource)
    _ = try await store.createItem(item)
    var snapshot = item
    snapshot.source = nil

    // Undoing an added batch compares stored items to the caller's snapshot.
    let results = try await store.deleteUnchangedUnreviewedItems([snapshot])

    #expect(results.count == 1)
    #expect(try await store.fetchItem(id: item.id) == nil)
}

@Test func expectedSnapshotsWithADifferentSourceAreStale() async throws {
    let store = try await makeSourceStore()
    let item = basicItem("Q", "A", source: photosynthesisSource)
    _ = try await store.createItem(item)
    var snapshot = item
    snapshot.source = ItemSource(title: "Another page")

    await #expect(throws: DatabaseError.self) {
        _ = try await store.deleteUnchangedUnreviewedItems([snapshot])
    }
    #expect(try await store.fetchItem(id: item.id) != nil)
}

@Test func itemTextHelpersKeepLanguageAndRemoveEmptyText() {
    let field = FieldDef(name: "Front", type: .text)
    let count = FieldDef(name: "Count", type: .number)
    var item = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
        FieldValue(fieldID: field.id, value: .text("old", lang: "uk")),
        FieldValue(fieldID: count.id, value: .number(3)),
    ])
    item.setText("new", for: field)
    #expect(item.value(for: field.id) == .text("new", lang: "uk"))
    #expect(item.text(for: field.id) == "new")
    #expect(item.text(for: count.id) == nil)
    item.setText("", for: field)
    #expect(item.value(for: field.id) == nil)
    #expect(item.text(for: field.id) == nil)
    item.setText("added", for: field)
    #expect(item.value(for: field.id) == .text("added", lang: nil))
}
