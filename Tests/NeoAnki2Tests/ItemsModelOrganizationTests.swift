import Foundation
import NeoAnkiTestSupport
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

@testable import NeoAnki2

@MainActor
@Suite struct ItemsModelOrganizationTests {
    private func makeModel() async throws -> (ItemBrowserFeatureModel, ItemStore, URL) {
        let root = TestTemporaryDirectory.url.appendingPathComponent("items-organization-\(UUID())")
        let store = try ItemStore(databaseURL: root.appendingPathComponent("library.sqlite"))
        try await store.bootstrap()
        return (ItemBrowserFeatureModel(store: store, mediaStore: await store.media), store, root)
    }

    private func basic(_ title: String, tags: [String]) -> Item {
        Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text(title)),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
        ], tags: tags)
    }

    @Test func editingContentKeepsTagsAndExplicitTagsReplaceThem() async throws {
        let (model, store, root) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let item = basic("One", tags: ["kept"])
        _ = try await store.createItem(item)
        await model.load()

        let spans: [UUID: [Span]] = [
            BuiltInItemTypes.frontFieldID: [Span("Edited")], BuiltInItemTypes.backFieldID: [Span("Answer")],
        ]
        #expect(await model.updateItem(id: item.id, fieldSpans: spans))
        #expect(try await store.fetchItem(id: item.id)?.item.tags == ["kept"])
        #expect(await model.updateItem(id: item.id, fieldSpans: spans, tags: ["new"]))
        #expect(try await store.fetchItem(id: item.id)?.item.tags == ["new"])
    }

    @Test func bulkTagAndForgetPublishMessagesAndUndo() async throws {
        let (model, store, root) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let item = basic("One", tags: [])
        _ = try await store.createItem(item)
        await model.load()

        #expect(await model.changeTag("unit", adding: true, itemIDs: [item.id]))
        #expect(model.organizationMessage == "Added “unit” to 1 item.")
        await model.awaitReadModels()
        #expect(model.items.first?.tags == ["unit"])

        await model.undoLastOrganizationBatch()
        #expect(model.organizationMessage == "Undone.")
        #expect(try await store.fetchItem(id: item.id)?.item.tags == [])

        // A never-studied item has nothing to forget and offers no undo.
        #expect(await model.forgetImpact([item.id])?.studiedCardCount == 0)
        #expect(await model.forgetItems([item.id]))
        #expect(model.lastOrganizationBatch == nil)
    }
}
