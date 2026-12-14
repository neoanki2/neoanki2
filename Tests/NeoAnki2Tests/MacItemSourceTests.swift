import Foundation
import NeoAnkiTestSupport
@testable import NeoAnki2
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

/// Mac item detail removes a source through the native command path.
@MainActor
@Test func macItemsModelRemovesASourceWithoutTouchingContent() async throws {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki2-mac-source-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("test.sqlite"))
    try await store.bootstrap()
    let model = ItemBrowserFeatureModel(store: store, mediaStore: await store.media)
    await model.load()
    let item = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Cue")),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
    ], source: ItemSource(title: "Article", url: URL(string: "https://example.org/a")))
    _ = try await store.createItem(item)

    #expect(await model.removeSource(itemID: item.id))
    let stored = try #require(try await store.fetchItem(id: item.id)?.item)
    #expect(stored.source == nil)
    #expect(stored.fields == item.fields)

    #expect(await !model.removeSource(itemID: UUID()))
    #expect(model.errorMessage == "This item no longer exists.")
}
