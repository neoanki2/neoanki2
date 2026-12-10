import Foundation
import NeoAnkiTestSupport
import SQLite3
import Testing
@testable import NeoAnkiCore

// The study-relation projection (sibling families and ordered works) used to
// be rebuilt from every item after any content change, which made each save
// on a 17,000-item library take about two seconds. Edits now refresh only the
// changed items and the ordered works they touch.

private let relationNow = Date(timeIntervalSince1970: 1_900_000_000)

private func relationFixture() async throws -> (ItemStore, URL) {
    let url = TestTemporaryDirectory.url.appendingPathComponent("relations-\(UUID())/library.sqlite")
    let store = try ItemStore(databaseURL: url)
    try await store.bootstrap()
    return (store, url)
}

private func proseType(in store: ItemStore) async throws -> (ItemType, order: FieldDef) {
    let basic = try await store.defaultItemType()
    let order = FieldDef(name: "Order", type: .text)
    let extra = [FieldDef(name: "Attribution", type: .text), order, FieldDef(name: "Separator", type: .text)]
    let type = try await store.createItemType(ItemType(name: "Prose Unit", fields: basic.fields + extra,
                                                       templates: basic.templates))
    return (type, order)
}

private func item(_ typeID: UUID, _ front: String, deck: UUID?, extra: [FieldValue] = []) -> Item {
    Item(itemTypeID: typeID, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text(front)),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer \(front)")),
    ] + extra, deckID: deck)
}

/// Everything the projection holds, read after the pending refresh.
private func projection(_ store: ItemStore) async throws -> [String] {
    let ids = Set(try await store.database.fetchItems().map(\.item.id))
    let relations = try await store.database.studyRelations(itemIDs: ids)
    return relations.map { "\($0.key)|\($0.value.family)|\($0.value.work ?? "-")|\($0.value.ordinal ?? -1)" }.sorted()
}

private func fullRebuildProjection(_ store: ItemStore) async throws -> [String] {
    try await store.database.execute("UPDATE study_relation_state SET dirty = 1 WHERE singleton = 1;")
    return try await projection(store)
}

@Test func incrementalStudyRelationsMatchAFullRebuildAcrossEditsMovesAndDeletes() async throws {
    let (store, url) = try await relationFixture()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let basic = try await store.defaultItemType()
    let (prose, order) = try await proseType(in: store)
    let first = try await store.createDeck(Deck(name: "First"))
    let second = try await store.createDeck(Deck(name: "Second"))
    var proseItems: [Item] = []
    for index in 0..<6 {
        let unit = item(prose.id, "Unit \(index)", deck: first.id, extra: [.init(fieldID: order.id, value: .text("\(index)"))])
        _ = try await store.createItem(unit, now: relationNow.addingTimeInterval(Double(index)))
        proseItems.append(unit)
    }
    var basics: [Item] = []
    for index in 0..<10 {
        let card = item(basic.id, "Basic \(index)", deck: index.isMultiple(of: 2) ? first.id : nil)
        _ = try await store.createItem(card, now: relationNow.addingTimeInterval(Double(10 + index)))
        basics.append(card)
    }
    #expect(try await projection(store) == (try await fullRebuildProjection(store)))

    // Reorder one prose unit: the whole work's ordinals change.
    var moved = proseItems[0]
    moved.fields[2].value = .text("9")
    _ = try await store.updateItem(moved, now: relationNow.addingTimeInterval(100))
    let afterReorder = try await projection(store)
    #expect(afterReorder == (try await fullRebuildProjection(store)))
    #expect(afterReorder.contains { $0.hasPrefix(moved.id.uuidString) && $0.hasSuffix("|5") })

    // Duplicate an ordinal: the work no longer resolves and members fall back to families.
    var duplicate = proseItems[1]
    duplicate.fields[2].value = .text("2")
    _ = try await store.updateItem(duplicate, now: relationNow.addingTimeInterval(101))
    #expect(try await projection(store) == (try await fullRebuildProjection(store)))

    // Move a prose unit to another deck (it leaves one work and starts another),
    // edit a basic item, delete another, and add one.
    _ = try await store.updateItemDeck(itemID: proseItems[1].id, deckID: second.id)
    #expect(try await projection(store) == (try await fullRebuildProjection(store)))
    var edited = basics[3]
    edited.fields[0].value = .text("Edited basic")
    _ = try await store.updateItem(edited, now: relationNow.addingTimeInterval(102))
    _ = try await store.deleteItem(id: basics[4].id)
    _ = try await store.createItem(item(basic.id, "Added", deck: second.id), now: relationNow.addingTimeInterval(103))
    let final = try await projection(store)
    #expect(final == (try await fullRebuildProjection(store)))
    #expect(!final.contains { $0.hasPrefix(basics[4].id.uuidString) })
}

@Test func savingOneItemRefreshesOnlyThatItemsRelations() async throws {
    let (store, url) = try await relationFixture()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let basic = try await store.defaultItemType()
    var items: [Item] = []
    for index in 0..<200 {
        let value = item(basic.id, "Question \(index)", deck: nil)
        _ = try await store.createItem(value, now: relationNow)
        items.append(value)
    }
    _ = try await projection(store)
    let rebuilds = await store.database.studyRelationFullRebuildCount

    var edited = items[17]
    edited.fields[0].value = .text("Changed")
    _ = try await store.updateItem(edited, now: relationNow.addingTimeInterval(1))
    _ = try await projection(store)
    #expect(await store.database.studyRelationFullRebuildCount == rebuilds, "An edit must not rebuild every relation")
    #expect(await store.database.lastStudyRelationRefreshItemCount == 1)

    // An item-type change still rebuilds, because it can affect every item.
    var type = basic
    type.name = "Basic renamed"
    _ = try await store.updateItemType(type)
    _ = try await projection(store)
    #expect(await store.database.studyRelationFullRebuildCount == rebuilds + 1)
}

@Test func versionFortyLibrariesMoveToPerItemRelationTracking() async throws {
    let url = TestTemporaryDirectory.url.appendingPathComponent("relations-v40-\(UUID())/library.sqlite")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    do {
        let database = try SQLiteDatabase(path: url)
        try await database.migrate()
        for operation in ["insert", "update", "delete"] {
            try await database.execute("DROP TRIGGER study_relation_changed_item_\(operation);")
            try await database.execute("""
                CREATE TRIGGER study_relation_items_\(operation) AFTER \(operation.uppercased()) ON items
                BEGIN UPDATE study_relation_state SET dirty = 1 WHERE singleton = 1 AND dirty = 0; END;
                """)
        }
        try await database.execute("DROP TABLE study_relation_dirty_items;")
        try await database.execute("UPDATE schema_version SET version = 40;")
    }
    let store = try ItemStore(databaseURL: url)
    try await store.bootstrap()
    let triggers = relationTriggerNames(at: url)
    #expect(triggers.filter { $0.hasPrefix("study_relation_items_") }.isEmpty)
    #expect(triggers.filter { $0.hasPrefix("study_relation_changed_item_") }.count == 3)
    #expect(triggers.filter { $0.hasPrefix("study_relation_item_types_") }.count == 3)
    #expect(schemaObjectNames(at: url, type: "index").contains("idx_items_created_at_id"))
    let basic = try await store.defaultItemType()
    let created = item(basic.id, "After migration", deck: nil)
    _ = try await store.createItem(created, now: relationNow)
    #expect(try await projection(store).contains { $0.hasPrefix(created.id.uuidString) })
}

private func relationTriggerNames(at url: URL) -> [String] {
    schemaObjectNames(at: url, type: "trigger").filter { $0.hasPrefix("study_relation_") }
}

private func schemaObjectNames(at url: URL, type: String) -> [String] {
    var handle: OpaquePointer?
    guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_close(handle) }
    var statement: OpaquePointer?
    let sql = "SELECT name FROM sqlite_master WHERE type = '\(type)';"
    guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_finalize(statement) }
    var names: [String] = []
    while sqlite3_step(statement) == SQLITE_ROW { names.append(String(cString: sqlite3_column_text(statement, 0))) }
    return names
}
