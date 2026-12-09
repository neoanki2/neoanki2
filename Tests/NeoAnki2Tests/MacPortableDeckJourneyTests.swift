import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

@testable import NeoAnki2

// Headless counterparts of UITests/NeoAnki2UITests/PortableDeckUITests.swift.
// Each test drives PortableDeckTransferModel over a real SQLite library seeded
// with the UI test's scenario and the same UITests/Fixtures decks, then
// refreshes the projections the way ContentView.refreshAfterPortableDeckImport
// does. The open and save panels are represented by the URL they return.

@MainActor
private extension ImportLaunchJourneyLibrary {
    func makeTransfer() -> PortableDeckTransferModel {
        PortableDeckTransferModel(library: library)
    }

    /// ContentView.refreshAfterPortableDeckImport, then the journey's
    /// selection of All Decks.
    func refresh(after result: PortableDeckImportResult) async {
        await decks.load()
        if let rootID = result.deckIDs.first, decks.summaries.contains(where: { $0.id == rootID }) {
            decks.selectedScope = .deck(rootID)
        }
        items.invalidateItemTypes()
        decks.selectedScope = .allDecks
        await items.load(scope: decks.studyScope)
    }

    func selectDeck(named name: String) throws {
        let deck = try #require(decks.summaries.first { $0.name == name })
        decks.selectedScope = .deck(deck.id)
    }
}

/// PortableDeckUITests.testImportPortableDeckSucceeds: importing
/// minimal.neodeck reports success, shows its item, and adds its deck row.
@Test @MainActor func portableDeckImportShowsItsItemAndDeck() async throws {
    let journey = try await ImportLaunchJourneyLibrary(regeneratesPortableDecks: true)
    #expect(journey.commands.canImportPortableDeck)
    let transfer = journey.makeTransfer()

    let result = try #require(await transfer.importDeck(from: journey.fixture("minimal.neodeck")))
    #expect(transfer.notice?.title == "Deck Imported")
    #expect(!transfer.isBusy)
    await journey.refresh(after: result)

    #expect(journey.items.items.map(\.title).contains("Imported Front"))
    #expect(journey.decks.summaries.contains { $0.name == "Portable Import" })
}

/// PortableDeckUITests.testExportPortableDeckSucceeds: with a deck selected,
/// Export Deck… is enabled and writes the portable deck file.
@Test @MainActor func portableDeckExportWritesTheSelectedDeck() async throws {
    let journey = try await ImportLaunchJourneyLibrary(scenario: "portable-export-source")
    try journey.selectDeck(named: "Export Deck")
    #expect(journey.commands.canExportPortableDeck)

    let destination = journey.root.appendingPathComponent("ui-export.neodeck")
    let deckID = try #require(journey.decks.selectedDeckID)
    let transfer = journey.makeTransfer()
    #expect(await transfer.exportDeck(id: deckID, to: destination))
    #expect(transfer.notice?.title == "Deck Exported")
    #expect(FileManager.default.fileExists(atPath: destination.path))

    // The written file is a complete deck: it imports into a fresh library.
    let other = try await ImportLaunchJourneyLibrary()
    let reimported = try #require(await other.makeTransfer().importDeck(from: destination))
    #expect(reimported.itemCount == 1)
    await other.refresh(after: reimported)
    #expect(other.items.items.map(\.title) == ["Export Front"])
}

/// PortableDeckUITests.testExportDisabledWithoutDeckSelection: All Decks
/// cannot be exported, and an empty Unassigned scope has no sidebar row.
@Test @MainActor func portableDeckExportIsDisabledWithoutADeckSelection() async throws {
    let journey = try await ImportLaunchJourneyLibrary(scenario: "portable-export-source")
    journey.decks.selectedScope = .allDecks

    #expect(journey.decks.selectedDeckID == nil)
    #expect(!journey.commands.canExportPortableDeck)
    #expect(journey.commands.canImportPortableDeck, "Only export needs a selected deck")
    #expect(!journey.decks.showsUnassigned)

    try journey.selectDeck(named: "Export Deck")
    #expect(journey.commands.canExportPortableDeck)
}

/// PortableDeckUITests.testImportConflictShowsResolutionDialog: a deck whose
/// item type revision differs from the local one stops for a decision instead
/// of importing; the dialog offers use-local, import-new, and cancel.
@Test @MainActor func portableDeckTypeConflictAsksForAResolution() async throws {
    let journey = try await ImportLaunchJourneyLibrary(scenario: "type-conflict-local", regeneratesPortableDecks: true)
    let transfer = journey.makeTransfer()
    let source = journey.fixture("conflict.neodeck")

    #expect(await transfer.importDeck(from: source) == nil)
    // ContentView presents the Item Type Conflict dialog exactly while this is set.
    #expect(transfer.conflictingSource == source)
    #expect(transfer.notice == nil)
    #expect(!transfer.isBusy)
    // The scenario seeded the deck's first revision; the conflicting import adds nothing.
    await journey.items.load(scope: .allDecks)
    #expect(journey.items.items.filter { $0.title == "Conflict Q" }.count == 1, "Nothing imports before a choice")
}

/// PortableDeckUITests.testImportConflictUseMatchingLocalType: choosing the
/// matching local type closes the dialog and imports the deck's item.
@Test @MainActor func portableDeckConflictUsingTheLocalTypeImportsTheItem() async throws {
    let journey = try await ImportLaunchJourneyLibrary(scenario: "type-conflict-local", regeneratesPortableDecks: true)
    let transfer = journey.makeTransfer()
    let seeded = journey.items.items.filter { $0.title == "Conflict Q" }.count
    #expect(await transfer.importDeck(from: journey.fixture("conflict.neodeck")) == nil)

    let result = try #require(await transfer.resolveConflict(using: .useMatchingSchema))
    #expect(transfer.conflictingSource == nil)
    #expect(!transfer.isBusy)
    #expect(result.reusedItemTypeCount == 1, "The matching local type is reused")
    await journey.refresh(after: result)
    #expect(journey.items.items.filter { $0.title == "Conflict Q" }.count == seeded + 1)
}

/// PortableDeckUITests.testImportConflictImportAsNewType: importing as a new
/// type closes the dialog, and Item Types lists the deck's own revision under
/// its included deck group.
@Test @MainActor func portableDeckConflictImportedAsANewTypeIsIncludedWithItsDeck() async throws {
    let journey = try await ImportLaunchJourneyLibrary(scenario: "type-conflict-local", regeneratesPortableDecks: true)
    let transfer = journey.makeTransfer()
    #expect(await transfer.importDeck(from: journey.fixture("conflict.neodeck")) == nil)

    let result = try #require(await transfer.resolveConflict(using: .importAsDistinctRevision))
    #expect(transfer.conflictingSource == nil)
    await journey.refresh(after: result)

    let itemTypes = try #require(LibraryFeatureFactory(library: journey.library).makeItemTypesModel())
    await itemTypes.load()
    #expect(result.createdItemTypeCount == 1, "The deck's revision becomes its own type")
    // The scenario's first import already owns a "Conflict Deck"; the new
    // group is the one rooted at the deck this import created.
    let importedRoot = try #require(result.deckIDs.first)
    let group = try #require(itemTypes.includedItemTypeGroups.first { $0.rootDeck.id == importedRoot })
    #expect(group.deckPath == "Conflict Deck")
    #expect(group.itemTypes.map(\.name).contains("Portable Custom Revised"))
}

/// PortableDeckUITests.testImportConflictCancel: Cancel closes the dialog,
/// imports nothing, and leaves the library ready.
@Test @MainActor func portableDeckConflictCancelImportsNothing() async throws {
    let journey = try await ImportLaunchJourneyLibrary(scenario: "type-conflict-local", regeneratesPortableDecks: true)
    let transfer = journey.makeTransfer()
    let itemsBefore = journey.items.items.map(\.title).sorted()
    let decksBefore = journey.decks.summaries.map(\.name).sorted()
    #expect(await transfer.importDeck(from: journey.fixture("conflict.neodeck")) == nil)

    transfer.cancelConflict()

    #expect(transfer.conflictingSource == nil)
    #expect(transfer.notice == nil)
    #expect(await transfer.resolveConflict(using: .useMatchingSchema) == nil, "A cancelled conflict cannot be resumed")
    await journey.decks.load()
    await journey.items.load(scope: .allDecks)
    #expect(journey.items.items.map(\.title).sorted() == itemsBefore)
    #expect(journey.decks.summaries.map(\.name).sorted() == decksBefore)
    #expect(journey.commands.canImportPortableDeck, "The library is ready for another transfer")
}
