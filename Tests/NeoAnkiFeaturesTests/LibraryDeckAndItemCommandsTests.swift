import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import Testing
@testable import NeoAnkiFeatures

/// The deck navigator, item browser, and command layers both library shells
/// share. Mac journeys exercise the same models through the shell's names.
@Suite @MainActor struct LibraryDeckAndItemCommandsTests {
    private func makeLibrary() async throws -> (SQLiteLibraryRepository, URL) {
        let root = TestTemporaryDirectory.url.appendingPathComponent("deck-item-commands-\(UUID())")
        let repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
        try await repository.bootstrap()
        return (repository, root)
    }

    private func basicItem(_ title: String, deckID: UUID? = nil) -> Item {
        Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text(title)),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
        ], deckID: deckID)
    }

    // MARK: - Deck commands

    @Test func deckCommandsRejectInvalidInputBeforeWriting() async throws {
        let (repository, root) = try await makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        var receipts = 0
        let commands = LibraryDeckCommands(library: repository, commandFinished: { _, _ in receipts += 1 })

        await #expect(throws: DeckCommandError.emptyName) { try await commands.create(name: "  \n", parentID: nil) }
        await #expect(throws: DeckCommandError.negativeNewCardLimit) {
            try await commands.create(name: "Deck", parentID: nil, newCardsPerDay: -1)
        }
        await #expect(throws: DeckCommandError.parentNotFound) { try await commands.create(name: "Child", parentID: UUID()) }
        #expect(receipts == 0)
        #expect(try await repository.deckSummaries().isEmpty)

        let deck = try await commands.create(name: "  Spanish  ", parentID: nil)
        #expect(deck.name == "Spanish")
        #expect(receipts == 1)
        await #expect(throws: DeckCommandError.emptyName) { try await commands.update(id: deck.id) { $0.name = " " } }
        await #expect(throws: DeckCommandError.negativeNewCardLimit) {
            try await commands.update(id: deck.id) { $0.newCardsPerDay = -5 }
        }
        try await commands.update(id: deck.id) { $0.name = " Español "; $0.newCardsPerDay = 7 }
        let saved = try await repository.deck(id: deck.id)
        #expect(saved.name == "Español")
        #expect(saved.newCardsPerDay == 7)
        #expect(DeckCommandError.emptyName.errorDescription == "Deck name can't be empty.")
    }

    @Test func deletingADeckFollowsEachPlatformsRemoval() async throws {
        let (repository, root) = try await makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let commands = LibraryDeckCommands(library: repository)
        // Mac: the subtree and every item in it go.
        let macParent = try await commands.create(name: "Mac", parentID: nil)
        let macChild = try await commands.create(name: "Mac Child", parentID: macParent.id)
        let macItem = try await repository.createItem(basicItem("Mac item", deckID: macChild.id), asOf: .now)
        let macImpact = try await commands.deletionImpact(id: macParent.id, removal: .deleteSubtreeAndItems)
        #expect(macImpact.deckCount == 2)
        #expect(macImpact.itemCount == 1)
        #expect(try await commands.delete(id: macParent.id, removal: .deleteSubtreeAndItems))
        #expect(try await repository.item(id: macItem.id) == nil)
        #expect(try await commands.delete(id: macParent.id, removal: .deleteSubtreeAndItems) == false,
                "A deck that is already gone reports false")

        // iOS: the deck goes and its items become unassigned.
        let phoneDeck = try await commands.create(name: "Phone", parentID: nil)
        let phoneItem = try await repository.createItem(basicItem("Phone item", deckID: phoneDeck.id), asOf: .now)
        #expect(try await commands.delete(id: phoneDeck.id, removal: .policy(.unassignItems)))
        let kept = try #require(try await repository.item(id: phoneItem.id))
        #expect(kept.item.deckID == nil)
        #expect(try await repository.deckSummaries().isEmpty)
        #expect(DeckRemoval.policy(.unassignItems).impactPolicy == .unassignItems)
    }

    @Test func deckListModelSelectsCreatedDecksAndFallsBackWhenTheSelectionIsDeleted() async throws {
        let (repository, root) = try await makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        var dueCounts: [Int] = []
        let model = DeckListFeatureModel(library: repository, deckRemoval: .deleteSubtreeAndItems,
                                         onDueCountChange: { dueCounts.append($0) })
        await model.load()
        #expect(model.needsInitialLoad == false)

        #expect(await model.createDeck(name: "   ") == nil)
        #expect(model.errorMessage == "Deck name can't be empty.")
        let parent = try #require(await model.createDeck(name: "Languages"))
        let child = try #require(await model.createDeck(name: "French", parentID: parent.id))
        #expect(model.selectedScope == .deck(child.id))
        #expect(model.studyScope == .deck(child.id, name: "French"))
        #expect(model.deckPath(for: child.id).contains("French"))
        #expect(model.deckTree.first?.children.map(\.id) == [child.id])

        #expect(await model.renameDeck(id: child.id, name: " Français "))
        #expect(model.deckName(for: child.id) == "Français")
        #expect(await model.updateStudySettings(id: child.id, limit: -1) == false)
        #expect(model.errorMessage == "New cards per day cannot be negative.")

        _ = try await repository.createItem(basicItem("Bonjour", deckID: child.id), asOf: .now)
        await model.refreshCounts()
        #expect(model.libraryItemCount == 1)
        #expect(dueCounts.last == 1)

        #expect(await model.deletionImpact(id: parent.id)?.itemCount == 1)
        #expect(await model.deleteDeck(id: parent.id))
        #expect(model.selectedScope == .allDecks)
        #expect(model.summaries.isEmpty)
        #expect(model.libraryItemCount == 0)
    }

    @Test func deckListModelKeepsItemsWhenThePlatformUnassignsThem() async throws {
        let (repository, root) = try await makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = DeckListFeatureModel(library: repository, deckRemoval: .policy(.unassignItems))
        await model.load()
        let deck = try #require(await model.createDeck(name: "Phone"))
        _ = try await repository.createItem(basicItem("Kept", deckID: deck.id), asOf: .now)
        #expect(await model.deleteDeck(id: deck.id))
        #expect(model.selectedScope == .allDecks)
        #expect(model.unassignedItemCount == 1)
        #expect(model.showsUnassigned)
        model.selectedScope = .unassigned
        #expect(model.studyScope == .unassigned)
    }

    // MARK: - Item commands

    @Test func itemCommandsRunInsideTheBoundaryAndReportReceipts() async throws {
        let (repository, root) = try await makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        var events: [String] = []
        let commands = LibraryItemCommands(library: repository,
            commandBoundary: { events.append("boundary") },
            commandFinished: { receipt, _ in events.append(receipt == nil ? "finished" : "receipt") })
        let deck = try await repository.createDeck(Deck(name: "Target"))

        let row = try #require(try await commands.create(basicItem("One")))
        #expect(events == ["boundary", "receipt", "boundary"])

        let stored = try await repository.item(id: row.id)
        var edited = try #require(stored).item
        edited.tags = ["edited"]
        let committed = try await commands.commitEdit(edited, stored: stored)
        #expect(committed.row?.tags == ["edited"])

        let rows = try await repository.items(scope: .allDecks, sort: .createdAscending, search: "")
        let organizer = LibraryItemOrganizer(library: repository)
        #expect(try await commands.move([row.id], rows: rows, to: deck.id, organizer: organizer) == 1)
        #expect(try await repository.item(id: row.id)?.item.deckID == deck.id)
        await #expect(throws: DatabaseError.self) {
            _ = try await commands.move([UUID()], rows: rows, to: nil, organizer: organizer)
        }

        try await commands.removeSource(itemID: row.id)
        await #expect(throws: DatabaseError.self) { try await commands.removeSource(itemID: UUID()) }

        #expect(try await commands.delete([row.id]) == 1)
        #expect(try await repository.item(id: row.id) == nil)
        #expect(try await commands.delete([]) == 0)
    }

    @Test func itemBrowserPatchesRowsByIdentityAcrossCommands() async throws {
        let (repository, root) = try await makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let deck = try await repository.createDeck(Deck(name: "Spanish"))
        let model = ItemBrowserFeatureModel(library: repository, mediaStore: nil)
        await model.load(scope: .deck(deck.id, name: "Spanish"))
        #expect(model.items.isEmpty)
        #expect(model.itemType != nil)

        let front = BuiltInItemTypes.frontFieldID
        let back = BuiltInItemTypes.backFieldID
        model.addItemTypeID = BuiltInItemTypes.basicID
        #expect(await model.addItem(fieldSpans: [front: [Span("hola")], back: [Span("hello")]],
                                    deckID: deck.id))
        #expect(model.items.map(\.title) == ["hola"])
        let id = try #require(model.items.first?.id)

        #expect(await model.updateItem(id: id, fieldSpans: [front: [Span("adiós")], back: [Span("bye")]]))
        #expect(model.items.map(\.title) == ["adiós"])
        #expect(await model.updateItem(id: UUID(), fieldSpans: [:]) == false)
        #expect(model.errorMessage == "This item no longer exists.")
        #expect(await model.removeSource(itemID: UUID()) == false)
        #expect(model.errorMessage == "This item no longer exists.")

        // Moving out of the selected deck removes the row from this browser.
        #expect(await model.moveItems(ids: [id], to: nil) == 1)
        #expect(model.items.isEmpty)
        await model.awaitReadModels()
        await model.load(scope: .unassigned)
        #expect(model.items.map(\.id) == [id])
        #expect(await model.deleteItems(ids: [id]) == 1)
        #expect(model.items.isEmpty)
        #expect(model.lastCommandReceipt != nil)
    }
}
