import Foundation
import NeoAnkiTestSupport
import SQLite3
import Testing
@testable import NeoAnkiCore

// Decks exported by earlier builds carry the schema digest their exporter
// computed. Format 8 added `fitStudyArea` to the canonical template, and
// format 5 replaced prompt/answer sides with compositions, so these files are
// verified with the canonicalization of the format that wrote them. The
// fixtures are the unmodified files the Mac import journey tests read.

private let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

private func appFixture(_ name: String) -> URL {
    repositoryRoot.appendingPathComponent("Tests/NeoAnki2Tests/Fixtures/\(name).neodeck")
}

private let formatOneFixture = repositoryRoot
    .appendingPathComponent("NeoAnkiCore/Tests/Fixtures/PortableDeck/minimal-format1.neodeck")

private func legacyTestDirectory() throws -> URL {
    let url = TestTemporaryDirectory.url
        .appendingPathComponent("portable-legacy-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func legacyStore(in directory: URL, name: String = "library") async throws -> ItemStore {
    let root = directory.appendingPathComponent(name, isDirectory: true)
    let store = try ItemStore(
        databaseURL: root.appendingPathComponent("library.sqlite"),
        mediaStore: try MediaStore(rootDirectory: root)
    )
    try await store.bootstrap()
    return store
}

private func manifestVersion(of url: URL) throws -> Int {
    var database: OpaquePointer?
    guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
        throw PortableDeckError.invalidPackage("open")
    }
    defer { sqlite3_close(database) }
    var statement: OpaquePointer?
    sqlite3_prepare_v2(database, "SELECT format_version FROM manifest", -1, &statement, nil)
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { throw PortableDeckError.invalidPackage("manifest") }
    return Int(sqlite3_column_int(statement, 0))
}

/// Copies a package and edits its schema without updating the stored digest.
private func tamperedCopy(of url: URL, in directory: URL, sql: String) throws -> URL {
    let copy = directory.appendingPathComponent("tampered-\(UUID().uuidString).neodeck")
    try FileManager.default.copyItem(at: url, to: copy)
    var database: OpaquePointer?
    guard sqlite3_open(copy.path, &database) == SQLITE_OK else {
        throw PortableDeckError.invalidPackage("open")
    }
    defer { sqlite3_close(database) }
    guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK, sqlite3_changes(database) > 0 else {
        throw PortableDeckError.invalidPackage("tamper")
    }
    return copy
}

private func importedFields(_ store: ItemStore) async throws -> [String] {
    var values: [String] = []
    for summary in try await store.listItems() {
        let record = try #require(try await store.fetchItem(id: summary.id))
        for field in record.itemType.fields {
            if case let .text(text, _) = record.item.value(for: field.id) { values.append(text) }
        }
    }
    return values
}

private let invalidDigest = PortableDeckError.invalidPackage("An item type digest is invalid.")

@Test func checkedInMinimalPortableDeckFromFormatFiveImports() async throws {
    #expect(try manifestVersion(of: appFixture("minimal")) == 5)
    let directory = try legacyTestDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try await legacyStore(in: directory)

    let result = try await PortableDeck.importDeck(from: appFixture("minimal"), into: store)

    #expect(result.itemCount == 1)
    #expect(try await store.listDecks().map(\.name) == ["Portable Import"])
    #expect(try await importedFields(store) == ["Imported Front", "Imported Back"])
    let summary = try #require(try await store.listItems().first)
    let record = try #require(try await store.fetchItem(id: summary.id))
    #expect(record.itemType.fields.map(\.name) == ["Front", "Back"])
    #expect(record.itemType.templates.map(\.name) == ["Card"])
    #expect(record.itemType.templates.allSatisfy { !$0.fitStudyArea })
}

@Test func checkedInConflictPortableDecksImportAndStillDetectTheRevisedType() async throws {
    let directory = try legacyTestDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try await legacyStore(in: directory)

    let first = try await PortableDeck.importDeck(from: appFixture("conflict-first"), into: store)
    #expect(first.itemCount == 1)
    #expect(first.createdItemTypeCount == 1)
    #expect(try await store.listDecks().map(\.name) == ["Conflict Deck"])
    #expect(try await importedFields(store) == ["Conflict Q", "Conflict A"])
    let firstItem = try #require(try await store.listItems().first)
    #expect(try await store.fetchItem(id: firstItem.id)?.itemType.name == "Portable Custom")

    // Re-importing the same legacy file reuses the mapped type.
    let repeated = try await PortableDeck.importDeck(from: appFixture("conflict-first"), into: store)
    #expect(repeated.createdItemTypeCount == 0)
    #expect(repeated.reusedItemTypeCount == 1)

    // Same origin, revised schema: the conflict must still be reported.
    await #expect {
        try await PortableDeck.importDeck(from: appFixture("conflict"), into: store)
    } throws: { error in
        if case .typeConflict = error as? PortableDeckError { return true }
        return false
    }
    #expect(try await store.listItems().count == 2)

    let revised = try await PortableDeck.importDeck(
        from: appFixture("conflict"), into: store, conflictResolution: .importAsDistinctRevision
    )
    #expect(revised.createdItemTypeCount == 1)
    var typeNames: Set<String> = []
    for item in try await store.listItems() {
        if let name = try await store.fetchItem(id: item.id)?.itemType.name { typeNames.insert(name) }
    }
    #expect(typeNames == ["Portable Custom", "Portable Custom Revised"])
}

@Test func portableDeckFromFormatOneVerifiesItsPromptAnswerDigest() async throws {
    #expect(try manifestVersion(of: formatOneFixture) == 1)
    let directory = try legacyTestDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try await legacyStore(in: directory)

    let result = try await PortableDeck.importDeck(from: formatOneFixture, into: store)

    #expect(result.itemCount == 1)
    #expect(try await store.listDecks().map(\.name) == ["Portable Import"])
    #expect(try await importedFields(store) == ["Imported Front", "Imported Back"])
}

@Test func legacyPortableDecksWithAnEditedSchemaAreRejected() async throws {
    let directory = try legacyTestDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try await legacyStore(in: directory)
    let edits = [
        (appFixture("minimal"), "UPDATE fields SET name = 'Fronts' WHERE name = 'Front'"),
        (appFixture("minimal"), "UPDATE templates SET fit_study_area = 1"),
        (appFixture("conflict-first"), "UPDATE item_types SET name = 'Portable Custom Revised'"),
        (formatOneFixture, "UPDATE fields SET name = 'Fronts' WHERE name = 'Front'"),
        (formatOneFixture, "UPDATE templates SET name = 'Other'"),
    ]
    for (fixture, sql) in edits {
        // Column absent in old formats: such an edit cannot be expressed there.
        guard let tampered = try? tamperedCopy(of: fixture, in: directory, sql: sql) else { continue }
        await #expect(throws: invalidDigest) {
            try await PortableDeck.importDeck(from: tampered, into: store)
        }
    }
    #expect(try await store.listItems().isEmpty)
    #expect(try await store.listDecks().isEmpty)
}

@Test func currentFormatPortableDeckWithAnEditedSchemaIsRejected() async throws {
    let directory = try legacyTestDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try await legacyStore(in: directory, name: "source")
    let deck = try await source.createDeck(Deck(name: "Current"))
    _ = try await source.createItem(Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Q")),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("A")),
    ], deckID: deck.id))
    let package = directory.appendingPathComponent("current.neodeck")
    try await PortableDeck.export(deckID: deck.id, from: source, to: package)
    #expect(try manifestVersion(of: package) >= 8)

    let target = try await legacyStore(in: directory, name: "target")
    for sql in [
        "UPDATE fields SET name = 'Fronts' WHERE name = 'Front'",
        // A current file that omits fitStudyArea's effect must not pass as legacy.
        "UPDATE templates SET fit_study_area = 1 - fit_study_area",
    ] {
        let tampered = try tamperedCopy(of: package, in: directory, sql: sql)
        await #expect(throws: invalidDigest) {
            try await PortableDeck.importDeck(from: tampered, into: target)
        }
    }
    #expect(try await PortableDeck.importDeck(from: package, into: target).itemCount == 1)
}

@Test func legacyDigestIsOnlyDefinedForFormatsBeforeFitStudyArea() throws {
    let basic = BuiltInItemTypes.basic
    #expect(try PortableItemTypeIdentity.legacySchemaDigest(of: basic, formatVersion: 8) == nil)
    let formatFive = try #require(try PortableItemTypeIdentity.legacySchemaDigest(of: basic, formatVersion: 7))
    #expect(formatFive != (try PortableItemTypeIdentity.schemaDigest(of: basic)))
    var fitting = basic
    fitting.templates[0].fitStudyArea = true
    #expect(try PortableItemTypeIdentity.legacySchemaDigest(of: fitting, formatVersion: 7) != formatFive)
}
