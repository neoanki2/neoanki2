import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

@Suite @MainActor struct LibrarySearchFeatureTests {
    private func makeModel() async throws -> (LibraryFeatureModel, URL) {
        let root = TestTemporaryDirectory.url.appendingPathComponent("library-search-\(UUID())")
        let repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
        let model = LibraryFeatureModel(library: repository)
        await model.bootstrap()
        return (model, root)
    }

    @Test func searchAndImportSkipShareTheContentIndex() async throws {
        let (model, root) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Data(#"{"itemType":"Basic","rows":[{"Front":"Hola","Back":"Hello"},{"Front":"Adiós","Back":"Goodbye"}]}"#.utf8)

        let first = try await model.importItems(file, format: .json, itemTypeID: nil, deckID: nil, skipsExistingItems: true)
        #expect(first == ImportReport(importedCount: 2))
        let second = try await model.importItems(file, format: .json, itemTypeID: nil, deckID: nil, skipsExistingItems: true)
        #expect(second.importedCount == 0)
        #expect(second.skippedRows.map(\.row) == [1, 2])
        #expect(second.summary == "Imported 0 items. Skipped 2 rows already in your library.")

        let rows = try await model.loadBrowse(scope: .allDecks)
        #expect(rows.count == 2)
        let found = await model.search(rows, query: LibrarySearchQuery(parsing: "goodbye"))
        #expect(found?.map(\.title) == ["Adiós"])

        let draft = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("adios")),
        ])
        #expect(await model.possibleDuplicates(of: draft).map(\.title) == ["Adiós"])
    }

    @Test func filterOptionsUseNestedDeckPaths() {
        let parent = DeckSummary(id: UUID(), name: "Languages", parentID: nil, itemCount: 0, dueCount: 0)
        let child = DeckSummary(id: UUID(), name: "Spanish", parentID: parent.id, itemCount: 0, dueCount: 0)
        let options = LibraryFilterOptions(rows: [], itemTypes: [], decks: [child, parent])
        #expect(options.decks == ["Languages", "Languages::Spanish"])
    }

    /// Library views cache the row scan per load; the menus must not change.
    @Test func cachedRowFacetsProduceTheSameFilterOptions() {
        let rows = (0..<300).map { index in
            SavedItemSummary(id: UUID(), itemTypeID: UUID(), itemTypeName: index.isMultiple(of: 3) ? "Cloze" : "Basic",
                             title: "Item \(index)", subtitle: "", cardCount: 1, createdAt: .now,
                             tags: ["tag\(index % 7)", index.isMultiple(of: 2) ? "Verb" : "noun"])
        }
        let types = [ItemType(name: "Vocabulary", fields: [], templates: []), ItemType(name: "Basic", fields: [], templates: [])]
        let deck = DeckSummary(id: UUID(), name: "Deck", parentID: nil, itemCount: 0, dueCount: 0)
        let direct = LibraryFilterOptions(rows: rows, itemTypes: types, decks: [deck])
        let cached = LibraryFilterOptions(facets: LibraryFilterRowFacets(rows: rows), itemTypes: types, decks: [deck])
        #expect(cached == direct)
        #expect(direct.tags.count == 9 && direct.itemTypes == ["Basic", "Cloze", "Vocabulary"])
    }
}
