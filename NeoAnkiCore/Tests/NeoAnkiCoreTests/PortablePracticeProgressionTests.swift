import Foundation
import NeoAnkiTestSupport
import SQLite3
import Testing
@testable import NeoAnkiCore

// Portable format 13 carries a Card Setup's practice progression and its
// New cards from one item allowance. Schemas without them keep their earlier
// identity and an older format version.

private func progressionDeckDirectory() throws -> URL {
    let url = TestTemporaryDirectory.url
        .appendingPathComponent("portable-progression-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func progressionStore(in directory: URL, name: String) async throws -> ItemStore {
    let root = directory.appendingPathComponent(name, isDirectory: true)
    let store = try ItemStore(databaseURL: root.appendingPathComponent("library.sqlite"),
                              mediaStore: try MediaStore(rootDirectory: root))
    try await store.bootstrap()
    return store
}

private func userVersion(of url: URL) throws -> Int32 {
    var handle: OpaquePointer?
    guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle else {
        throw PortableDeckError.ioFailure("open")
    }
    defer { sqlite3_close(handle) }
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, "PRAGMA user_version;", -1, &statement, nil) == SQLITE_OK else {
        throw PortableDeckError.ioFailure("prepare")
    }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { throw PortableDeckError.ioFailure("step") }
    return sqlite3_column_int(statement, 0)
}

private func downgrade(_ url: URL, to version: Int) {
    var handle: OpaquePointer?
    #expect(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
    for sql in ["PRAGMA ignore_check_constraints = ON;", "UPDATE manifest SET format_version = \(version);",
                "PRAGMA user_version = \(version);"] {
        #expect(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
    }
    sqlite3_close(handle)
}

/// A Key × Hand × Tempo ladder whose lists carry shared rows.
private func ladderType(progression: PracticeProgressionSettings?? = nil,
                        limit: ItemIntroductionLimit? = nil) -> ItemType {
    func list(_ name: String, _ values: [String]) -> ItemList {
        let column = FieldDef(name: name, type: .text, isRequired: true)
        return ItemList(name: name, columns: [column], sharedRows: values.map {
            ItemListRow(values: [FieldValue(fieldID: column.id, value: .text($0))])
        })
    }
    var type = BuiltInItemTypes.basic.duplicated(name: "Ladder")
    let key = list("Key", ["C major", "G major"])
    let hand = list("Hand", ["Right hand", "Left hand"])
    let tempo = list("Tempo", ["60 BPM", "63 BPM"])
    type.lists = [key, hand, tempo]
    let settings = progression ?? PracticeProgressionSettings(
        listID: tempo.id, sharedProgressListIDs: [hand.id], cleanAttempt: "Even pulse."
    )
    type.templates[0].cardCreation = CardCreation(listIDs: [key.id, hand.id, tempo.id],
                                                  progression: settings, newCardsFromOneItem: limit)
    return type
}

private func list(named name: String, in type: ItemType) throws -> UUID {
    try #require(type.lists.first { $0.name == name }).id
}

@Test func portableIdentityOmitsUnsetProgressionAndAllowance() throws {
    var plain = ladderType(progression: .some(nil))
    let canonical = String(decoding: try PortableItemTypeIdentity.canonicalData(of: plain), as: UTF8.self)
    #expect(canonical.contains(#""cardCreation":{"checkedColumns":[],"lists":[0,1,2],"startSuspended":false}"#))
    #expect(!canonical.contains("progression"))
    #expect(!canonical.contains("newCardsFromOneItem"))
    // An explicitly stored default is the same schema as an omitted one.
    let digest = try plain.portableSchemaDigest()
    plain.templates[0].cardCreation?.newCardsFromOneItem = .onePerStudyDay
    #expect(try plain.portableSchemaDigest() == digest)
}

@Test func portableIdentityIncludesProgressionByListOrdinal() throws {
    let ladder = ladderType(limit: .perStudyDay(6))
    let canonical = String(decoding: try PortableItemTypeIdentity.canonicalData(of: ladder), as: UTF8.self)
    #expect(canonical.contains(
        #""newCardsFromOneItem":6,"progression":{"cleanAttempt":"Even pulse.","list":2,"sharedProgressLists":[1]}"#
    ))
    // Fresh UUIDs keep the identity; a different role or allowance changes it.
    let copy = ladder.duplicated(name: "Ladder")
    #expect(try copy.portableSchemaDigest() == ladder.portableSchemaDigest())
    var separate = ladder
    separate.templates[0].cardCreation?.progression?.sharedProgressListIDs = []
    #expect(try separate.portableSchemaDigest() != ladder.portableSchemaDigest())
    var deckOnly = ladder
    deckOnly.templates[0].cardCreation?.newCardsFromOneItem = .deckLimitOnly
    #expect(try deckOnly.portableSchemaDigest() != ladder.portableSchemaDigest())
    #expect(try ladderType(progression: .some(nil)).portableSchemaDigest() != ladder.portableSchemaDigest())
}

@Test func duplicatingAnItemTypeRemapsProgressionLists() throws {
    let ladder = ladderType(limit: .deckLimitOnly)
    let copy = ladder.duplicated(name: "Copy")
    let creation = try #require(copy.templates.first?.cardCreation)
    #expect(creation.progression?.listID == (try list(named: "Tempo", in: copy)))
    #expect(creation.progression?.sharedProgressListIDs == [try list(named: "Hand", in: copy)])
    #expect(creation.progression?.cleanAttempt == "Even pulse.")
    #expect(creation.newCardsFromOneItem == .deckLimitOnly)
    #expect(creation.progression?.listID != (try list(named: "Tempo", in: ladder)))
    try ItemTypeValidation.validate(copy)
}

@Test func portableDeckRoundTripsPracticeProgressionInVersionThirteen() async throws {
    let directory = try progressionDeckDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try await progressionStore(in: directory, name: "source")
    let deck = try await source.createDeck(Deck(name: "Scales"))
    let ladder = ladderType(limit: .perStudyDay(6))
    _ = try await source.createItemType(ladder)
    _ = try await source.createItem(Item(itemTypeID: ladder.id, fields: [
        .init(fieldID: ladder.fields[0].id, value: .text("Play the major scale.")),
        .init(fieldID: ladder.fields[1].id, value: .text("Even pulse.")),
    ], deckID: deck.id))

    let file = directory.appendingPathComponent("scales.neodeck")
    try await PortableDeck.export(deckID: deck.id, from: source, to: file)
    #expect(try userVersion(of: file) == 13)

    let destination = try await progressionStore(in: directory, name: "destination")
    let first = try await PortableDeck.importDeck(from: file, into: destination)
    #expect(first.createdItemTypeCount == 1)
    let imported = try #require(try await destination.listItemTypes().first { $0.name == "Ladder" })
    #expect(imported.id != ladder.id)
    let creation = try #require(imported.templates.first?.cardCreation)
    #expect(creation.listIDs == imported.lists.map(\.id))
    #expect(creation.progression == PracticeProgressionSettings(
        listID: try list(named: "Tempo", in: imported),
        sharedProgressListIDs: [try list(named: "Hand", in: imported)],
        cleanAttempt: "Even pulse."
    ))
    #expect(creation.newCardsFromOneItem == .perStudyDay(6))
    #expect(try imported.portableSchemaDigest() == ladder.portableSchemaDigest())

    // Importing again reuses the remapped type, because the identity matches.
    let second = try await PortableDeck.importDeck(from: file, into: destination)
    #expect(second.createdItemTypeCount == 0)
    #expect(second.reusedItemTypeCount == 1)

    // A version 12 file cannot carry the settings, so an older claim is rejected.
    downgrade(file, to: 12)
    let older = try await progressionStore(in: directory, name: "older")
    await #expect(throws: PortableDeckError.self) { _ = try await PortableDeck.importDeck(from: file, into: older) }
}

@Test func portableDeckKeepsOlderVersionForListSetupsWithoutProgression() async throws {
    let directory = try progressionDeckDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try await progressionStore(in: directory, name: "source")
    let deck = try await source.createDeck(Deck(name: "Flat"))
    var flat = ladderType(progression: .some(nil))
    flat.templates[0].cardCreation?.newCardsFromOneItem = .onePerStudyDay
    _ = try await source.createItemType(flat)
    _ = try await source.createItem(Item(itemTypeID: flat.id, fields: [
        .init(fieldID: flat.fields[0].id, value: .text("Front")),
        .init(fieldID: flat.fields[1].id, value: .text("Back")),
    ], deckID: deck.id))
    let file = directory.appendingPathComponent("flat.neodeck")
    try await PortableDeck.export(deckID: deck.id, from: source, to: file)
    #expect(try userVersion(of: file) == 9)
    let destination = try await progressionStore(in: directory, name: "destination")
    _ = try await PortableDeck.importDeck(from: file, into: destination)
    let imported = try #require(try await destination.listItemTypes().first { $0.name == "Ladder" })
    #expect(imported.templates.first?.cardCreation?.progression == nil)
    #expect(imported.templates.first?.cardCreation?.introductionLimit == .onePerStudyDay)
}

/// Sync and library storage carry item types as their Codable JSON, so the
/// settings travel with the type and unset ones add no members.
@Test func itemTypeJSONCarriesProgressionOnlyWhenSet() throws {
    let ladder = ladderType(limit: .perStudyDay(6))
    let decoded = try JSONDecoder().decode(ItemType.self, from: try JSONEncoder().encode(ladder))
    #expect(decoded == ladder)
    let plain = ladderType(progression: .some(nil))
    let json = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
    #expect(!json.contains("progression"))
    #expect(!json.contains("newCardsFromOneItem"))
}
