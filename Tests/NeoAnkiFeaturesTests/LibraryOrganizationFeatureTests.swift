import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

@Suite @MainActor struct LibraryOrganizationFeatureTests {
    private func makeModel() async throws -> (LibraryFeatureModel, SQLiteLibraryRepository, URL) {
        let root = TestTemporaryDirectory.url.appendingPathComponent("organization-\(UUID())")
        let repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
        let model = LibraryFeatureModel(library: repository)
        await model.bootstrap()
        return (model, repository, root)
    }

    private func create(_ model: LibraryFeatureModel, _ title: String, tags: [String] = []) async throws {
        let type = try #require(model.itemTypes.first { $0.id == BuiltInItemTypes.basicID })
        try await model.createItem(itemType: type, deckID: nil, values: [
            BuiltInItemTypes.frontFieldID: .text(title), BuiltInItemTypes.backFieldID: .text("Answer"),
        ], tags: tags)
    }

    @Test func createdTagsAppearInBrowseRowsAndUsage() async throws {
        let (model, _, root) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        try await create(model, "One", tags: ["verbs", " verbs ", "irregular"])
        let rows = try await model.loadBrowse(scope: .allDecks)
        #expect(rows.first?.tags == ["verbs", "irregular"])
        #expect(try await model.tagUsage().map(\.name) == ["irregular", "verbs"])
    }

    @Test func bulkTagSuspendAndMoveOfferOneUndoPerBatch() async throws {
        let (model, repository, root) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        try await create(model, "One")
        try await create(model, "Two")
        var rows = try await model.loadBrowse(scope: .allDecks)
        let ids = Set(rows.map(\.id))

        try await model.changeTag("unit 1", adding: true, itemIDs: ids)
        #expect(model.organizationMessage == "Added “unit 1” to 2 items.")
        #expect(model.lastOrganizationBatch?.changedItemCount == 2)
        rows = try await model.loadBrowse(scope: .allDecks)
        #expect(rows.allSatisfy { $0.tags == ["unit 1"] })

        try await model.setItemsSuspended(ids, isSuspended: true)
        rows = try await model.loadBrowse(scope: .allDecks)
        #expect(rows.allSatisfy { $0.schedule?.suspendedCardCount == $0.cardCount })
        // Undo reverses only the latest batch; the earlier tag batch stays.
        try await model.undoLastOrganizationBatch()
        #expect(model.lastOrganizationBatch == nil)
        rows = try await model.loadBrowse(scope: .allDecks)
        #expect(rows.allSatisfy { $0.schedule?.suspendedCardCount == 0 && $0.tags == ["unit 1"] })

        let deck = try await repository.createDeck(Deck(name: "Target"))
        try await model.moveItems(ids, to: deck.id, rows: rows)
        #expect(model.lastOrganizationBatch?.kind == .move)
        try await model.undoLastOrganizationBatch()
        rows = try await model.loadBrowse(scope: .allDecks)
        #expect(rows.allSatisfy { $0.deckID == nil })
    }

    @Test func tagManagementRenamesMergesAndUndoes() async throws {
        let (model, _, root) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        try await create(model, "One", tags: ["noun"])
        try await create(model, "Two", tags: ["nouns"])
        try await model.renameTag("nouns", to: "noun")
        #expect(try await model.tagUsage() == [TagUsage(name: "noun", itemCount: 2)])
        try await model.undoLastOrganizationBatch()
        #expect(try await model.tagUsage().map(\.name) == ["noun", "nouns"])
        try await model.removeTag("noun")
        #expect(try await model.tagUsage().map(\.name) == ["nouns"])
    }
}

@Suite struct TagPresentationTests {
    @Test func suggestionsPreferPrefixesAndSkipCurrentTags() {
        let usage = [TagUsage(name: "Verbs", itemCount: 3), TagUsage(name: "adverbs", itemCount: 9),
                     TagUsage(name: "nouns", itemCount: 1)]
        #expect(TagSuggestions.matches(for: "verb", in: usage, excluding: []) == ["Verbs", "adverbs"])
        #expect(TagSuggestions.matches(for: "verb", in: usage, excluding: ["Verbs"]) == ["adverbs"])
        #expect(TagSuggestions.matches(for: "", in: usage, excluding: []) == ["adverbs", "Verbs", "nouns"])
        #expect(TagSuggestions.adding(" a, b ,a,, ", to: ["b"]) == ["b", "a"])
    }

    @Test func forgetConfirmationStatesHistoryImpact() {
        let message = ItemBatchPresentation.forgetMessage(
            ItemForgetImpact(itemCount: 2, cardCount: 3, studiedCardCount: 2, reviewCount: 5))
        #expect(message.contains("2 studied cards return to New"))
        #expect(message.contains("5 reviews stay in your history"))
        #expect(message.contains("no longer affect scheduling"))
    }

    private func summary(cards: Int, suspended: Int?, tags: [String] = []) -> SavedItemSummary {
        SavedItemSummary(id: UUID(), itemTypeID: BuiltInItemTypes.basicID, itemTypeName: "Basic", title: "T",
                         subtitle: "", cardCount: cards, createdAt: Date(timeIntervalSince1970: 0),
                         schedule: suspended.map { ItemScheduleSummary(dueAt: nil, phase: nil, lapses: 0, suspendedCardCount: $0) },
                         tags: tags)
    }

    @Test func anItemIsSuspendedOnlyWhenEveryCardIs() {
        #expect(ItemBatchPresentation.isFullySuspended(summary(cards: 2, suspended: 2)))
        #expect(ItemBatchPresentation.isFullySuspended(summary(cards: 2, suspended: 3)))
        #expect(!ItemBatchPresentation.isFullySuspended(summary(cards: 2, suspended: 1)))
        #expect(!ItemBatchPresentation.isFullySuspended(summary(cards: 0, suspended: 0)), "an item without cards")
        #expect(!ItemBatchPresentation.isFullySuspended(summary(cards: 2, suspended: nil)), "an item without a schedule")
    }

    @Test func selectedTagsAreDistinctAndInFinderOrder() {
        let first = summary(cards: 1, suspended: 0, tags: ["verb10", "Noun", "verb2"])
        let second = summary(cards: 1, suspended: 0, tags: ["noun", "verb2", "adjective"])
        let unselected = summary(cards: 1, suspended: 0, tags: ["zebra", "aardvark"])
        let items = [first, second, unselected]
        #expect(ItemBatchPresentation.sortedTags(of: [first.id, second.id], in: items)
            == ["adjective", "noun", "Noun", "verb2", "verb10"])
        #expect(ItemBatchPresentation.sortedTags(of: [unselected.id], in: items) == ["aardvark", "zebra"])
        #expect(ItemBatchPresentation.sortedTags(of: [], in: items).isEmpty)
        #expect(ItemBatchPresentation.sortedTags(of: [UUID()], in: items).isEmpty)
    }

    @Test func editorDraftRoundTripsTags() throws {
        let item = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Q")),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("A")),
        ], tags: ["kept"])
        var draft = ItemEditorDraft(item: item, itemType: BuiltInItemTypes.basic)
        #expect(!draft.hasChanges)
        draft.snapshot.tags.append("new")
        #expect(draft.hasChanges)
        #expect(try draft.item().tags == ["kept", "new"])
    }
}
