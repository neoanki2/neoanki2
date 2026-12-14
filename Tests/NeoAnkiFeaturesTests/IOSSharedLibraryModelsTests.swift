import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import Observation
import Testing
@testable import NeoAnkiFeatures

/// The iOS library composition runs on the deck list and item browser the
/// Mac uses. These cover what moved: the deck list's iOS configuration, the
/// per-list browser with the shared library query search, and the one New
/// Item input shape (an `ItemEditorDraft`) both shells save.
/// Each test waits on observed changes; a bound names a missed one instead of stalling the run.
@Suite(.timeLimit(.minutes(1))) @MainActor struct IOSSharedLibraryModelsTests {
    private func makeRepository(_ label: String) throws -> (SQLiteLibraryRepository, URL) {
        let root = TestTemporaryDirectory.url.appendingPathComponent("\(label)-\(UUID())")
        return (try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite")), root)
    }

    private func basicItem(_ front: String, back: String = "Answer", deckID: UUID? = nil, tags: [String] = []) -> Item {
        Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text(front)),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text(back)),
        ], tags: tags, deckID: deckID)
    }

    private func basicDraft(_ front: String, back: String, deckID: UUID?, tags: [String] = []) -> ItemEditorDraft {
        var draft = ItemEditorDraft(newItemOf: BuiltInItemTypes.basic, deckID: deckID, tags: tags)
        draft.snapshot.fieldSpans[BuiltInItemTypes.frontFieldID] = [Span(front)]
        draft.snapshot.fieldSpans[BuiltInItemTypes.backFieldID] = [Span(back)]
        return draft
    }

    /// Resumes once `condition` holds, re-checking on each observed change.
    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        while !condition() {
            await withCheckedContinuation { continuation in
                withObservationTracking { _ = condition() } onChange: { continuation.resume() }
            }
        }
    }

    // MARK: - Deck list

    @Test func homeProjectionsAreTheSharedDeckListConfiguredToUnassign() async throws {
        let (repository, root) = try makeRepository("ios-deck-list")
        defer { try? FileManager.default.removeItem(at: root) }
        try await repository.bootstrap()
        let parent = try await repository.createDeck(Deck(name: "Languages"))
        _ = try await repository.createDeck(Deck(name: "Spanish", parentID: parent.id))
        _ = try await repository.createItem(basicItem("Loose"))
        let model = LibraryFeatureModel(library: repository)
        await model.bootstrap(startSync: false)

        #expect(model.deckList.deckRemoval == .policy(.unassignItems))
        #expect(model.decks == model.deckList.summaries)
        #expect(Set(model.decks.map(\.name)) == ["Languages", "Spanish"])
        #expect(model.deckList.deckTree.map(\.summary.name) == ["Languages"])
        #expect(model.allDecksSummary == model.deckList.allDecksSummary)
        #expect(model.allDecksSummary.itemCount == 1)
        #expect(model.unassignedSummary.itemCount == 1)
        #expect(model.deckList.unassignedItemCount == 1)
        #expect(model.deckList.libraryItemCount == 1)
        #expect(!model.deckList.isLoading)
    }

    @Test func iOSDeckCommandsRecordReceiptsAndRefreshThroughTheComposition() async throws {
        let (repository, root) = try makeRepository("ios-deck-commands")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryFeatureModel(library: repository)
        await model.bootstrap(startSync: false)
        await model.awaitReadModels()

        await #expect(throws: DeckCommandError.emptyName) { try await model.deckList.addDeck(name: "  ") }
        #expect(model.lastCommandReceipt == nil)

        let deck = try await model.deckList.addDeck(name: "  Spanish ", newCardsPerDay: 5)
        #expect(deck.name == "Spanish")
        #expect(model.lastCommandReceipt != nil)
        await model.awaitReadModels()
        #expect(model.decks.map(\.name) == ["Spanish"])

        try await model.deckList.saveDeck(id: deck.id, name: " Español ", parentID: nil, newCardsPerDay: nil,
                                          includeInAllDecksStudy: false)
        var saved = try await repository.deck(id: deck.id)
        #expect(saved.name == "Español" && saved.newCardsPerDay == nil && !saved.includeInAllDecksStudy)
        // Leaving the study toggle out keeps its stored value.
        try await model.deckList.saveDeck(id: deck.id, name: "Español", parentID: nil, newCardsPerDay: 3)
        saved = try await repository.deck(id: deck.id)
        #expect(saved.newCardsPerDay == 3 && !saved.includeInAllDecksStudy)
        await model.awaitReadModels()
        #expect(model.decks.map(\.name) == ["Español"])
    }

    @Test func deletingAnIOSDeckUnassignsItsItemsAndNestedDecksItems() async throws {
        let (repository, root) = try makeRepository("ios-deck-delete")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryFeatureModel(library: repository)
        await model.bootstrap(startSync: false)
        let parent = try await model.deckList.addDeck(name: "Parent")
        let child = try await model.deckList.addDeck(name: "Child", parentID: parent.id)
        _ = try await repository.createItem(basicItem("In parent", deckID: parent.id))
        _ = try await repository.createItem(basicItem("In child", deckID: child.id))
        await model.awaitReadModels()

        let impact = try await model.deckList.deckDeletionImpact(id: parent.id)
        #expect(impact.itemCount == 2)
        #expect(try await model.deckList.removeDeck(id: parent.id))
        await model.awaitReadModels()

        #expect(model.decks.isEmpty)
        #expect(model.allDecksSummary.itemCount == 2)
        #expect(model.unassignedSummary.itemCount == 2)
        let rows = try await repository.items(scope: .allDecks, sort: .createdAscending, search: "")
        #expect(rows.count == 2 && rows.allSatisfy { $0.deckID == nil })
    }

    /// Without `onCommit` the list reloads itself after a command, which is
    /// what the Mac navigator relies on; deletion there removes the items.
    @Test func macConfiguredDeckListReloadsItselfAndDeletesItems() async throws {
        let (repository, root) = try makeRepository("mac-deck-list")
        defer { try? FileManager.default.removeItem(at: root) }
        try await repository.bootstrap()
        var receipts = 0
        let list = DeckListFeatureModel(library: repository, deckRemoval: .deleteSubtreeAndItems,
                                        commandFinished: { _, _ in receipts += 1 })
        await list.load()
        let deck = try await list.addDeck(name: "Deck")
        #expect(list.summaries.map(\.name) == ["Deck"])
        #expect(receipts == 1)
        _ = try await repository.createItem(basicItem("Doomed", deckID: deck.id))
        await list.load()
        #expect(list.allDecksSummary.itemCount == 1)
        list.selectedScope = .deck(deck.id)

        #expect(try await list.removeDeck(id: deck.id))
        #expect(list.selectedScope == .allDecks)
        #expect(list.summaries.isEmpty)
        #expect(list.allDecksSummary.itemCount == 0)
        #expect(try await repository.items(scope: .allDecks, sort: .createdAscending, search: "").isEmpty)
    }

    /// A home snapshot equal to the current one changes nothing observable,
    /// so the composition's frequent refreshes cost the deck list no updates.
    @Test func applyingAnUnchangedHomeSnapshotPublishesNothing() async throws {
        let (repository, root) = try makeRepository("deck-list-unchanged")
        defer { try? FileManager.default.removeItem(at: root) }
        try await repository.bootstrap()
        _ = try await repository.createDeck(Deck(name: "Stable"))
        let list = DeckListFeatureModel(library: repository, deckRemoval: .policy(.unassignItems), onCommit: {})
        let snapshot = try await NativeLibraryReadCoordinator(library: repository)
            .load(scope: .allDecks, demand: [.home], asOf: .now)
        let home = try #require(snapshot.home)
        list.applyColdHomeSnapshot(home)
        #expect(list.summaries.map(\.name) == ["Stable"])

        final class Flag: @unchecked Sendable { var raised = false }
        let changed = Flag()
        withObservationTracking {
            _ = list.summaries; _ = list.deckTree; _ = list.allDecksSummary; _ = list.unassignedSummary
            _ = list.allDecksDueCount; _ = list.libraryItemCount; _ = list.isLoading; _ = list.errorMessage
        } onChange: { changed.raised = true }
        list.applyColdHomeSnapshot(home)
        #expect(!changed.raised)
    }

    // MARK: - Item browser

    @Test func libraryListsUseTheSharedQuerySearch() async throws {
        let (repository, root) = try makeRepository("ios-browser-search")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryFeatureModel(library: repository)
        await model.bootstrap(startSync: false)
        let deck = try await model.deckList.addDeck(name: "Phrases")
        _ = try await repository.createItem(basicItem("Hola", back: "Hello", deckID: deck.id, tags: ["greeting"]))
        _ = try await repository.createItem(basicItem("Adiós", back: "Goodbye", deckID: deck.id))
        _ = try await repository.createItem(basicItem("Gato", back: "Cat"))

        let browser = model.makeItemBrowser()
        await browser.load(scope: StudyScope(filter: .deck(deck.id), label: "Phrases"))
        #expect(browser.items.map(\.title) == ["Hola", "Adiós"])
        #expect(browser.visibleItems == browser.items)
        #expect(browser.loadFailure == nil)

        // Answer text is matched through the content index, not row titles.
        browser.searchText = "goodbye"
        await browser.waitForPendingSearch()
        #expect(browser.visibleItems.map(\.title) == ["Adiós"])
        browser.searchText = "tag:greeting"
        await browser.waitForPendingSearch()
        #expect(browser.visibleItems.map(\.title) == ["Hola"])
        browser.searchText = ""
        #expect(browser.visibleItems.map(\.title) == ["Hola", "Adiós"])
    }

    @Test func browserSkipsCommittedRefreshesWhileAskedToWait() async throws {
        let (repository, root) = try makeRepository("browser-paused")
        defer { try? FileManager.default.removeItem(at: root) }
        try await repository.bootstrap()
        _ = try await repository.createItem(basicItem("First"))
        @MainActor final class Gate { var paused = false }
        let gate = Gate()
        let browser = ItemBrowserFeatureModel(library: repository, mediaStore: nil,
                                              refreshesAutomatically: { !gate.paused })
        await browser.load(scope: .allDecks)
        #expect(browser.items.map(\.title) == ["First"])
        #expect(!browser.needsBrowseLoad)

        gate.paused = true
        _ = try await repository.createItem(basicItem("While studying"))
        // The change has been received once the rows are marked stale.
        await waitUntil { browser.needsBrowseLoad }
        await browser.awaitReadModels()
        #expect(browser.items.map(\.title) == ["First"])

        gate.paused = false
        await browser.load(scope: .allDecks)
        #expect(browser.items.map(\.title) == ["First", "While studying"])

        _ = try await repository.createItem(basicItem("After studying"))
        await waitUntil { browser.items.count == 3 }
        #expect(browser.items.last?.title == "After studying")
    }

    @Test func iOSBrowsersWaitForStudyToClose() async throws {
        let (repository, root) = try makeRepository("ios-browser-study")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryFeatureModel(library: repository)
        await model.bootstrap(startSync: false)
        let browser = model.makeItemBrowser()
        await browser.load(scope: .allDecks)
        #expect(browser.items.isEmpty)

        model.activeStudy = StudyFeatureModel(library: repository, scope: .allDecks, title: "All Decks")
        _ = try await repository.createItem(basicItem("During study"))
        await waitUntil { browser.needsBrowseLoad }
        await browser.awaitReadModels()
        #expect(browser.items.isEmpty)

        await model.endStudy()
        await browser.load(scope: .allDecks)
        #expect(browser.items.map(\.title) == ["During study"])
    }

    // MARK: - One New Item input

    @Test func bothShellsSaveTheSameItemFromTheSameDraft() async throws {
        let (repository, root) = try makeRepository("draft-create")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryFeatureModel(library: repository)
        await model.bootstrap(startSync: false)
        let deck = try await model.deckList.addDeck(name: "Deck")

        // iOS: the New Item form saves its draft.
        try await model.createItem(basicDraft("Hola", back: "Hello", deckID: deck.id, tags: ["es"]))
        // Mac: the New Item form saves its snapshot as a draft of the selected type.
        let browser = ItemBrowserFeatureModel(library: repository, mediaStore: nil)
        await browser.load(scope: .allDecks)
        browser.addItemTypeID = BuiltInItemTypes.basicID
        let mac = basicDraft("Hola", back: "Hello", deckID: nil, tags: ["es"])
        #expect(await browser.addItem(mac.snapshot, deckID: deck.id))

        let rows = try await repository.items(scope: .deck(deck.id), sort: .createdAscending, search: "")
        #expect(rows.count == 2)
        var saved: [Item] = []
        for row in rows { saved.append(try #require(try await repository.item(id: row.id)).item) }
        #expect(saved[0].fields == saved[1].fields)
        #expect(saved.allSatisfy { $0.tags == ["es"] && $0.deckID == deck.id })
        await model.awaitReadModels()
        #expect(model.allDecksSummary.itemCount == 2)
    }

    @Test func anInvalidDraftWritesNothing() async throws {
        let (repository, root) = try makeRepository("draft-invalid")
        defer { try? FileManager.default.removeItem(at: root) }
        try await repository.bootstrap()
        var receipts = 0
        let commands = LibraryItemCommands(library: repository, commandFinished: { _, _ in receipts += 1 })
        let empty = ItemEditorDraft(newItemOf: BuiltInItemTypes.basic)
        await #expect(throws: (any Error).self) { _ = try await commands.create(empty) }
        #expect(receipts == 0)
        #expect(try await repository.items(scope: .allDecks, sort: .createdAscending, search: "").isEmpty)

        let saved = try await commands.create(basicDraft("Front", back: "Back", deckID: nil))
        #expect(saved?.title == "Front")
        #expect(receipts == 1)
    }
}
