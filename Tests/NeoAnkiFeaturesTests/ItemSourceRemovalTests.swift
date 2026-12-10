import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

/// Removing a source from item detail (iOS shared model) keeps the item's
/// fields and cards, and reports an item that no longer exists.
@Suite @MainActor struct ItemSourceRemovalTests {
    @Test func removingASourceKeepsFieldsAndCards() async throws {
        let root = TestTemporaryDirectory.url.appendingPathComponent("source-removal-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
        let model = LibraryFeatureModel(library: repository)
        await model.bootstrap()
        let item = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Cue")),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
        ], source: ItemSource(title: "Lecture notes", url: URL(string: "https://example.org/notes")))
        let saved = try await repository.createItem(item, asOf: .now)
        let cardsBefore = try await repository.cards().filter { $0.itemID == item.id }.map(\.id)

        try await model.removeItemSource(itemID: item.id)

        let stored = try #require(try await repository.item(id: item.id)?.item)
        #expect(stored.source == nil)
        #expect(stored.fields == item.fields)
        #expect(try await repository.cards().filter { $0.itemID == item.id }.map(\.id) == cardsBefore)
        #expect(saved.cardCount == cardsBefore.count)
        #expect(model.lastCommandReceipt != nil)

        await #expect(throws: (any Error).self) {
            try await model.removeItemSource(itemID: UUID())
        }
    }
}
