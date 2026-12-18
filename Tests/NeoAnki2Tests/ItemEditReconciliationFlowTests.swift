import Foundation
import NeoAnkiTestSupport
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

@testable import NeoAnki2

@Test @MainActor func itemsModelClozeEditReconcilesCardsAndPreservesSurvivorHistory() async throws {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki2-item-edit-flow-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let store = try ItemStore(databaseURL: root.appendingPathComponent("test.sqlite"))
    try await store.bootstrap()
    let model = ItemBrowserFeatureModel(store: store, mediaStore: await store.media)
    await model.load()
    model.addItemTypeID = BuiltInItemTypes.clozeID

    let originalText = "alpha beta"
    #expect(await model.addItem(
        fieldSpans: [:],
        fieldText: [BuiltInItemTypes.clozeTextFieldID: originalText],
        fieldClozeBlanks: [
            BuiltInItemTypes.clozeTextFieldID: [
                ClozeSpan(group: 1, start: 0, length: 5, hint: "first letter"),
                ClozeSpan(group: 2, start: 6, length: 4, hint: "second letter"),
            ],
        ]
    ))
    let itemID = try #require(model.items.first?.id)
    let initialDue = try await store.fetchDueCards()
    #expect(initialDue.count == 1)
    let groupOne = try #require(try await store.cards().first { $0.clozeGroup == 1 })
    let submission = try await store.submitReviewWithReceipt(
        cardID: groupOne.id,
        rating: .good
    )

    #expect(await model.updateItem(
        id: itemID,
        fieldSpans: [:],
        fieldText: [BuiltInItemTypes.clozeTextFieldID: "alpha gamma"],
        fieldClozeBlanks: [
            BuiltInItemTypes.clozeTextFieldID: [
                ClozeSpan(group: 1, start: 0, length: 5, hint: "first letter"),
                ClozeSpan(group: 3, start: 6, length: 5, hint: "third letter"),
            ],
        ]
    ))
    #expect(model.items.first?.cardCount == 2)
    await model.awaitReadModels()
    #expect(model.dueCount == 0)
    let afterEdit = try await store.fetchDueCards()
    #expect(afterEdit.isEmpty)
    #expect(Set(try await store.cards().compactMap(\.clozeGroup)) == [1, 3])

    try await store.revertReview(reviewLogID: submission.reviewLogID)
    let restored = try await store.fetchDueCards()
    #expect(restored.compactMap(\.card.clozeGroup) == [1])
    #expect(restored.first { $0.card.clozeGroup == 1 }?.card.id == groupOne.id)
}
