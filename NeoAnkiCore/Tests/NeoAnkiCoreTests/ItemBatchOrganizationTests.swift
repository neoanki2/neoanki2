import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

private struct BatchFixture {
    let directory: URL
    let store: ItemStore

    init() async throws {
        directory = TestTemporaryDirectory.url.appendingPathComponent("item-batches-\(UUID())")
        store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
        try await store.bootstrap()
    }
    func cleanup() { try? FileManager.default.removeItem(at: directory) }

    func add(_ title: String, tags: [String] = [], deckID: UUID? = nil) async throws -> Item {
        let item = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text(title)),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
        ], tags: tags, deckID: deckID)
        _ = try await store.createItem(item)
        return item
    }
    func tags(_ id: UUID) async throws -> [String] { try #require(await store.fetchItem(id: id)).item.tags }
    func cards(_ id: UUID) async throws -> [Card] { try await store.cards().filter { $0.itemID == id } }
}

@Suite struct ItemBatchOrganizationTests {
    @Test func addAndRemoveTagRecordOnlyChangedItemsAndUndo() async throws {
        let f = try await BatchFixture()
        defer { f.cleanup() }
        let tagged = try await f.add("One", tags: ["verbs"])
        let plain = try await f.add("Two")

        let added = try await f.store.changeTag(" verbs ", adding: true, itemIDs: [tagged.id, plain.id])
        #expect(added.kind == .addTag)
        #expect(added.tag == "verbs")
        #expect(added.changedItemCount == 1)
        #expect(try await f.tags(plain.id) == ["verbs"])

        let undo = try await f.store.undoItemBatch(added)
        #expect(undo == ItemBatchUndoResult(restored: 1, skipped: 0))
        #expect(try await f.tags(plain.id) == [])
        #expect(try await f.tags(tagged.id) == ["verbs"])
        // A second undo finds nothing still holding the batch's value.
        #expect(try await f.store.undoItemBatch(added) == ItemBatchUndoResult(restored: 0, skipped: 1))

        let removed = try await f.store.changeTag("verbs", adding: false, itemIDs: [tagged.id, plain.id])
        #expect(removed.changedItemCount == 1)
        #expect(try await f.tags(tagged.id) == [])
    }

    @Test func undoDoesNotOverrideALaterEdit() async throws {
        let f = try await BatchFixture()
        defer { f.cleanup() }
        var item = try await f.add("One")
        let batch = try await f.store.changeTag("later", adding: true, itemIDs: [item.id])
        item.tags = ["later", "edited"]
        _ = try await f.store.updateItem(item)

        #expect(try await f.store.undoItemBatch(batch) == ItemBatchUndoResult(restored: 0, skipped: 1))
        #expect(try await f.tags(item.id) == ["later", "edited"])
    }

    @Test func tagBatchFailsAtomicallyForAMissingItem() async throws {
        let f = try await BatchFixture()
        defer { f.cleanup() }
        let item = try await f.add("One")
        await #expect(throws: (any Error).self) {
            try await f.store.changeTag("x", adding: true, itemIDs: [item.id, UUID()])
        }
        #expect(try await f.tags(item.id) == [])
    }

    @Test func renameMergesAndReportsUsage() async throws {
        let f = try await BatchFixture()
        defer { f.cleanup() }
        let a = try await f.add("A", tags: ["noun", "food"])
        let b = try await f.add("B", tags: ["nouns"])
        _ = try await f.add("C", tags: ["food"])
        #expect(try await f.store.tagUsage() == [
            TagUsage(name: "food", itemCount: 2), TagUsage(name: "noun", itemCount: 1),
            TagUsage(name: "nouns", itemCount: 1),
        ])

        let merged = try await f.store.renameTagInBatch(from: "nouns", to: "noun")
        #expect(merged.changedItemCount == 1)
        #expect(try await f.tags(b.id) == ["noun"])
        #expect(try await f.store.tagUsage().first { $0.name == "noun" }?.itemCount == 2)

        let removal = try await f.store.removeTagInBatch("food")
        #expect(removal.changedItemCount == 2)
        #expect(try await f.tags(a.id) == ["noun"])

        _ = try await f.store.undoItemBatch(removal)
        _ = try await f.store.undoItemBatch(merged)
        #expect(try await f.tags(a.id) == ["noun", "food"])
        #expect(try await f.tags(b.id) == ["nouns"])
    }

    @Test func browseRowsCarryTagsAndSuspension() async throws {
        let f = try await BatchFixture()
        defer { f.cleanup() }
        let item = try await f.add("One", tags: ["t"])
        let batch = try await f.store.setItemsSuspended([item.id], isSuspended: true)
        #expect(batch.changedCardCount == 1)
        let row = try #require(await f.store.listItems().first { $0.id == item.id })
        #expect(row.tags == ["t"])
        #expect(row.schedule?.suspendedCardCount == row.cardCount)
        #expect(row.schedule?.dueAt == nil)

        // Suspending again changes nothing and produces no undo work.
        #expect(try await f.store.setItemsSuspended([item.id], isSuspended: true).isEmpty)

        #expect(try await f.store.undoItemBatch(batch).restored == 1)
        #expect(try await f.cards(item.id).allSatisfy { !$0.isSuspended })
    }

    @Test func moveBatchUndoSkipsItemsMovedAgain() async throws {
        let f = try await BatchFixture()
        defer { f.cleanup() }
        let first = try await f.add("First")
        let second = try await f.add("Second")
        let target = try await f.store.createDeck(Deck(name: "Target"))
        let other = try await f.store.createDeck(Deck(name: "Other"))

        let batch = try await f.store.moveItemsInBatch(
            [.init(itemID: first.id, expectedDeckID: nil), .init(itemID: second.id, expectedDeckID: nil)],
            to: target.id
        )
        #expect(batch.changedItemCount == 2)
        _ = try await f.store.moveItems([.init(itemID: second.id, expectedDeckID: target.id)], to: other.id)

        #expect(try await f.store.undoItemBatch(batch) == ItemBatchUndoResult(restored: 1, skipped: 1))
        #expect(try await f.store.fetchItem(id: first.id)?.item.deckID == nil)
        #expect(try await f.cards(first.id).allSatisfy { $0.deckID == nil })
        #expect(try await f.store.fetchItem(id: second.id)?.item.deckID == other.id)
    }

    @Test func forgetResetsProgressKeepsHistoryAndUndoRestoresIt() async throws {
        let f = try await BatchFixture()
        defer { f.cleanup() }
        let deck = try await f.store.createDeck(Deck(name: "Deck"))
        let item = try await f.add("One", deckID: deck.id)
        let card = try #require(await f.cards(item.id).first)
        let reviewedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let submission = try await f.store.submitReviewWithReceipt(cardID: card.id, rating: .good, now: reviewedAt)
        let studied = try #require(await f.cards(item.id).first)
        #expect(studied.memory.reps == 1)

        let impact = try await f.store.forgetImpact([item.id])
        #expect(impact == ItemForgetImpact(itemCount: 1, cardCount: 1, studiedCardCount: 1, reviewCount: 1))

        let forgetAt = reviewedAt.addingTimeInterval(3_600)
        let batch = try await f.store.forgetItems([item.id], now: forgetAt)
        #expect(batch.changedCardCount == 1)
        let reset = try #require(await f.cards(item.id).first)
        #expect(reset.memory.phase == .new)
        #expect(reset.memory.reps == 0)
        #expect(reset.schedulingHistoryOrigin == forgetAt)
        #expect(try await f.store.reviewLog(id: submission.reviewLogID).cardID == card.id)
        // Nothing left to forget.
        #expect(try await f.store.forgetItems([item.id], now: forgetAt).isEmpty)

        #expect(try await f.store.undoItemBatch(batch, now: forgetAt) == ItemBatchUndoResult(restored: 1, skipped: 0))
        let restored = try #require(await f.cards(item.id).first)
        #expect(restored.memory == studied.memory)
        #expect(restored.schedulingHistoryOrigin == studied.schedulingHistoryOrigin)
    }

    @Test func forgetUndoYieldsToAReviewAfterTheForget() async throws {
        let f = try await BatchFixture()
        defer { f.cleanup() }
        let item = try await f.add("One")
        let card = try #require(await f.cards(item.id).first)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try await f.store.submitReview(cardID: card.id, rating: .good, now: start)
        let batch = try await f.store.forgetItems([item.id], now: start.addingTimeInterval(60))
        _ = try await f.store.submitReview(cardID: card.id, rating: .easy, now: start.addingTimeInterval(120))
        let afterReview = try #require(await f.cards(item.id).first)

        #expect(try await f.store.undoItemBatch(batch).skipped == 1)
        #expect(try await f.cards(item.id).first?.memory == afterReview.memory)
    }

    @Test func repeatedNativeCommandRecoversTheSameReceipt() async throws {
        let f = try await BatchFixture()
        defer { f.cleanup() }
        let item = try await f.add("One")
        let context = NativeCommandContext(operation: "add-tag", input: Data(item.id.uuidString.utf8))
        let first = try await NativeCommandContext.$current.withValue(context) {
            try await f.store.changeTag("x", adding: true, itemIDs: [item.id])
        }
        let repeated = try await NativeCommandContext.$current.withValue(context) {
            try await f.store.changeTag("x", adding: true, itemIDs: [item.id])
        }
        #expect(repeated == first)
        let receipt = try #require(await f.store.nativeCommandReceipt(context))
        #expect(try JSONDecoder().decode(ItemBatchReceipt.self, from: #require(receipt.resultData)) == first)
    }

    @Test func batchesAndUndoAreJournaledAsOneTransactionEachForSync() async throws {
        let f = try await BatchFixture()
        defer { f.cleanup() }
        let items = [try await f.add("One"), try await f.add("Two")]
        let ids = Set(items.map(\.id))

        var cursor = try await f.store.currentChangeCursor()
        let tagged = try await f.store.changeTag("synced", adding: true, itemIDs: ids)
        var changes = try await f.store.libraryChanges(after: cursor)
        #expect(Set(changes.map(\.transactionID)).count == 1)
        #expect(changes.filter { $0.resourceType == "item" }.count == 2)

        cursor = try await f.store.currentChangeCursor()
        _ = try await f.store.setItemsSuspended(ids, isSuspended: true)
        changes = try await f.store.libraryChanges(after: cursor)
        #expect(Set(changes.map(\.transactionID)).count == 1)
        #expect(changes.filter { $0.resourceType == "card" }.count == 2)

        cursor = try await f.store.currentChangeCursor()
        _ = try await f.store.undoItemBatch(tagged)
        changes = try await f.store.libraryChanges(after: cursor)
        #expect(Set(changes.map(\.transactionID)).count == 1)
        #expect(changes.filter { $0.resourceType == "item" }.count == 2)
    }
}
