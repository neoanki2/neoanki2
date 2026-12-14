import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

@testable import NeoAnki2

@MainActor
private func makeSearchModel() async throws -> (ItemBrowserFeatureModel, ItemStore, URL) {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki2-library-search-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("test.sqlite"))
    try await store.bootstrap()
    return (ItemBrowserFeatureModel(store: store, mediaStore: await store.media), store, directory)
}

private func basicItem(_ front: String, _ back: String, tags: [String] = [], deckID: UUID? = nil) -> Item {
    Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text(front)),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text(back)),
    ], tags: tags, deckID: deckID)
}

@Test @MainActor func browseSearchUsesFieldAwareQueries() async throws {
    let (model, store, directory) = try await makeSearchModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    let deck = try await store.createDeck(Deck(name: "Geography"))
    _ = try await store.createItem(basicItem("France", "Pâris", tags: ["europe::west"], deckID: deck.id))
    _ = try await store.createItem(basicItem("Japan", "Tokyo", tags: ["asia"]))
    await model.load()

    model.searchText = "paris"
    await model.waitForPendingSearch()
    #expect(model.visibleItems.map(\.title) == ["France"])

    model.searchText = "tag:europe"
    await model.waitForPendingSearch()
    #expect(model.visibleItems.map(\.title) == ["France"])

    model.searchText = "-deck:geography is:new"
    await model.waitForPendingSearch()
    #expect(model.visibleItems.map(\.title) == ["Japan"])

    model.searchText = ""
    #expect(model.visibleItems.count == 2)
}

@Test @MainActor func editorDuplicateLookupFindsTheSamePrompt() async throws {
    let (model, store, directory) = try await makeSearchModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    let existing = basicItem("Bonjour", "Hello")
    _ = try await store.createItem(existing)
    let matches = await model.possibleDuplicates(of: basicItem("bonjour", "Hi"))
    #expect(matches.map(\.id) == [existing.id])
    #expect(matches.first?.hasSameContent == false)
}

@Test @MainActor func importModelCanSkipExistingRowsAndReportsThem() async throws {
    let (itemsModel, store, directory) = try await makeSearchModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    _ = try await store.createItem(basicItem("Question", "Answer"))
    await itemsModel.load()
    let model = ImportModel(itemsModel: itemsModel, library: SQLiteLibraryRepository(store: store))
    let fileURL = directory.appendingPathComponent("items.json")
    try #"{"itemType":"Basic","rows":[{"Front":"question","Back":"answer"},{"Front":"New","Back":"Row"}]}"#
        .write(to: fileURL, atomically: true, encoding: .utf8)

    #expect(model.skipsExistingItems == false)
    #expect(await model.selectFile(fileURL))
    model.skipsExistingItems = true
    #expect(await model.importSelected(scope: .allDecks))
    #expect(model.importedCount == 1)
    #expect(model.skippedReport?.skippedRows.map(\.row) == [1])
    #expect(Set(itemsModel.items.map(\.title)) == ["Question", "New"])
}

@Test @MainActor func savedFiltersStayCanonicalAndDeviceLocal() throws {
    let suite = "neoanki-saved-filters-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = SavedLibraryFiltersModel(defaults: defaults)
    #expect(model.save(name: "  ", query: "tag:x") == nil)
    #expect(model.save(name: "Hard", query: "tag:hard   is:due") != nil)
    model.save(name: "hard", query: "-is:suspended")
    #expect(model.filters.map(\.query) == ["-is:suspended"])
    let reloaded = SavedLibraryFiltersModel(defaults: defaults)
    #expect(reloaded.filters.map(\.name) == ["hard"])
    reloaded.delete(reloaded.filters[0].id)
    #expect(SavedLibraryFiltersModel(defaults: defaults).filters.isEmpty)
}
