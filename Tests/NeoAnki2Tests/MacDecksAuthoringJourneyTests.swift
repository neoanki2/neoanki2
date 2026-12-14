import AppKit
import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import Testing

@testable import NeoAnki2
@testable import NeoAnkiTextEditing

// Headless counterparts of the deck and authoring UI journeys in
// UITests/NeoAnki2UITests/DeckUITests.swift and AuthoringUITests.swift (see
// Tests/JourneyCoverage/mac-decks-authoring.tsv). Each test walks the
// journey's steps through the models the views drive: the sidebar's
// DecksModel and dialog prompts, ItemsModel for the library and the Add Item
// form, StudyModel, and a real SQLite library seeded by the same
// UITestScenarioSeeder scenarios the UI journeys launch with.

/// The library the Mac window shows, wired as `NeoAnki2App` wires it: one
/// repository and one read coordinator shared by the sidebar and the detail
/// pane.
@MainActor
private struct MacLibrary {
    let store: ItemStore
    let library: SQLiteLibraryRepository
    let decks: DecksModel
    let items: ItemsModel
    let prompts = DeckSidebarPrompts()

    static func make(scenario: String? = nil) async throws -> MacLibrary {
        let directory = TestTemporaryDirectory.url
            .appendingPathComponent("neoanki2-decks-authoring-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try ItemStore(databaseURL: directory.appendingPathComponent("test.sqlite"))
        try await store.bootstrap()
        let library = SQLiteLibraryRepository(store: store)
        try await UITestScenarioSeeder.seed(scenario: scenario, environment: [:], store: library)
        let reads = NativeLibraryReadCoordinator(library: library)
        let items = ItemsModel(library: library, mediaStore: await store.media, reads: reads)
        let decks = DecksModel(library: library, reads: reads)
        let fixture = MacLibrary(store: store, library: library, decks: decks, items: items)
        await decks.load()
        await fixture.select(.allDecks)
        return fixture
    }

    /// A sidebar click: the selection changes and the detail pane reloads the
    /// selected scope, as `ContentView.reloadScope` does in browse mode.
    func select(_ selection: SidebarSelection) async {
        decks.selectedScope = selection
        await showSelectedScope()
    }

    func showSelectedScope() async {
        let scope = decks.studyScope
        items.setCachedScope(scope)
        items.addItemDeckID = decks.defaultDeckIDForNewItem
        await items.awaitReadModels()
        await items.load(scope: scope)
    }

    /// `ContentView.openAddItem` followed by the form's first task.
    func openAddItem() async {
        items.addItemDeckID = decks.defaultDeckIDForNewItem
        await items.configureAddItem(for: items.addItemDeckID)
    }

    /// A save from the Add Item form: the form's chosen deck and the draft.
    func save(_ draft: ItemEditorSnapshot) async -> Bool {
        await items.addItem(
            fieldSpans: draft.fieldSpans,
            fieldText: draft.fieldText,
            fieldMedia: draft.fieldMedia,
            fieldMediaAltText: draft.fieldMediaAltText,
            fieldClozeBlanks: draft.fieldClozeBlanks,
            fieldOcclusions: draft.fieldOcclusions,
            listRows: draft.listRows,
            deckID: items.addItemDeckID,
            tags: draft.tags
        )
    }

    func createDeck(named name: String) async throws -> DeckSummary {
        prompts.beginNewDeck()
        prompts.newDeckName = name
        let created = try #require(await prompts.confirmNewDeck(in: decks).value)
        return try #require(deck(id: created.id))
    }

    func createSubdeck(named name: String, in parent: DeckSummary) async throws -> DeckSummary {
        prompts.beginNewSubdeck(parentID: parent.id)
        prompts.newDeckName = name
        let created = try #require(await prompts.confirmNewDeck(in: decks).value)
        return try #require(deck(id: created.id))
    }

    func deck(named name: String) -> DeckSummary? { decks.summaries.first { $0.name == name } }
    func deck(id: UUID) -> DeckSummary? { decks.summaries.first { $0.id == id } }
    var deckNames: [String] { decks.summaries.map(\.name).sorted() }
    var itemTitles: [String] { items.items.map(\.title) }

    func itemType(named name: String) -> ItemType? { items.policyItemTypes.first { $0.name == name } }
}

/// The Add Item form's draft after the learner picks an item type with no
/// content entered: the type applies at once and the fields reset.
@MainActor
private func chooseItemType(_ type: ItemType, in items: ItemsModel, draft: ItemEditorSnapshot) -> ItemEditorSnapshot {
    #expect(AddItemDraftPolicy.typeSelection(from: items.addItemTypeID, to: type.id, draft: draft) == .apply)
    items.addItemTypeID = type.id
    return ItemEditorState.empty(for: type)
}

private func field(named name: String, in type: ItemType) throws -> FieldDef {
    try #require(type.fields.first { $0.name == name })
}

// MARK: - DeckUITests

/// DeckUITests.testCancelCreatingDeckLeavesSidebarUnchanged
@Test @MainActor func cancellingNewDeckLeavesTheSidebarUnchanged() async throws {
    let mac = try await MacLibrary.make()
    let before = mac.decks.deckTree

    mac.prompts.beginNewDeck()
    #expect(mac.prompts.isCreatingDeck)
    mac.prompts.newDeckName = "Cancelled"
    mac.prompts.cancelNewDeck()

    #expect(!mac.prompts.isCreatingDeck)
    await mac.decks.load()
    #expect(mac.decks.deckTree == before)
    #expect(mac.deck(named: "Cancelled") == nil)
    #expect(try await mac.store.listDecks().isEmpty)
    #expect(mac.decks.selectedScope == .allDecks)
}

/// DeckUITests.testCreateDeckFromSidebar
@Test @MainActor func newDeckFromTheSidebarAddsAndSelectsItsRow() async throws {
    let mac = try await MacLibrary.make()

    mac.prompts.beginNewDeck()
    #expect(mac.prompts.newDeckName.isEmpty)
    #expect(mac.prompts.createMessage == "Create a top-level deck for organizing items.")
    mac.prompts.newDeckName = "Geography"
    let created = try #require(await mac.prompts.confirmNewDeck(in: mac.decks).value)

    #expect(!mac.prompts.isCreatingDeck)
    #expect(mac.decks.deckTree.map(\.summary.name) == ["Geography"])
    #expect(mac.decks.selectedScope == .deck(created.id))
    #expect(try await mac.store.deck(id: created.id).name == "Geography")
}

/// DeckUITests.testRenameDeck
@Test @MainActor func renamingADeckReplacesItsRow() async throws {
    let mac = try await MacLibrary.make()
    let deck = try await mac.createDeck(named: "Old Name")

    mac.prompts.beginRename(deck)
    #expect(mac.prompts.isRenaming)
    #expect(mac.prompts.renameText == "Old Name")
    mac.prompts.renameText = "New Name"
    #expect(await mac.prompts.confirmRename(in: mac.decks).value)

    #expect(!mac.prompts.isRenaming)
    #expect(mac.deckNames == ["New Name"])
    #expect(try await mac.store.deck(id: deck.id).name == "New Name")
}

/// DeckUITests.testCancelRenameKeepsOriginalDeckName
@Test @MainActor func cancellingRenameKeepsTheDeckName() async throws {
    let mac = try await MacLibrary.make()
    let deck = try await mac.createDeck(named: "Keep Name")

    mac.prompts.beginRename(deck)
    mac.prompts.renameText = "Discarded"
    mac.prompts.cancelRename()

    #expect(!mac.prompts.isRenaming)
    await mac.decks.load()
    #expect(mac.deckNames == ["Keep Name"])
    #expect(try await mac.store.deck(id: deck.id).name == "Keep Name")
}

/// DeckUITests.testCancelDeleteKeepsDeck
@Test @MainActor func cancellingDeleteKeepsTheDeck() async throws {
    let mac = try await MacLibrary.make()
    let deck = try await mac.createDeck(named: "Keep Deck")

    await mac.prompts.prepareDeletion(of: deck, in: mac.decks)
    #expect(mac.prompts.isConfirmingDeletion)
    #expect(mac.prompts.deletionTitle == "Delete \"Keep Deck\"?")
    // Escape dismisses the confirmation through its presentation binding.
    mac.prompts.isConfirmingDeletion = false

    #expect(!mac.prompts.isConfirmingDeletion)
    await mac.decks.load()
    #expect(mac.deckNames == ["Keep Deck"])
    #expect(try await mac.store.deck(id: deck.id).name == "Keep Deck")
}

/// DeckUITests.testDeleteDeckWithConfirmation
@Test @MainActor func deletingADeckAfterConfirmationRemovesItsRow() async throws {
    let mac = try await MacLibrary.make()
    let deck = try await mac.createDeck(named: "Temporary")

    await mac.prompts.prepareDeletion(of: deck, in: mac.decks)
    #expect(mac.prompts.isConfirmingDeletion)
    #expect(mac.prompts.deletionMessage
        == "This permanently deletes the deck, all subdecks, and every item they contain.")
    #expect(await mac.prompts.confirmDeletion(in: mac.decks).value)

    #expect(!mac.prompts.isConfirmingDeletion)
    #expect(mac.decks.deckTree.isEmpty)
    #expect(mac.decks.selectedScope == .allDecks)
    #expect(try await mac.store.listDecks().isEmpty)
}

/// DeckUITests.testSwitchScopesFiltersItems
@Test @MainActor func switchingScopesFiltersTheItemList() async throws {
    let mac = try await MacLibrary.make(scenario: "deck-scoping")
    let scoped = try #require(mac.deck(named: "Scoped"))
    #expect(Set(mac.itemTitles) == ["Unassigned Item", "Deck Item"])
    #expect(mac.decks.showsUnassigned)

    await mac.select(.unassigned)
    #expect(mac.itemTitles == ["Unassigned Item"])

    await mac.select(.deck(scoped.id))
    #expect(mac.itemTitles == ["Deck Item"])
}

/// LibraryUITests.testAddItemWithDeckPicker
@Test @MainActor func addItemDeckPickerSavesIntoTheChosenDeck() async throws {
    let mac = try await MacLibrary.make(scenario: "authoring-fields")
    let deck = try #require(mac.deck(named: "Empty Deck"))

    // From All Decks the form starts unassigned; its picker lists every deck.
    await mac.openAddItem()
    #expect(mac.items.addItemDeckID == nil)
    #expect(["Unassigned"] + mac.decks.summaries.map(\.name) == ["Unassigned", "Empty Deck"])
    var draft = chooseItemType(try #require(mac.itemType(named: "Numeric")), in: mac.items,
                               draft: ItemEditorState.empty(for: mac.items.itemType))

    let choices = try await mac.items.authoringChoices(for: deck.id)
    let selection = AddItemDraftPolicy.deckSelection(draft: draft, currentItemTypeID: mac.items.addItemTypeID,
                                                     availableItemTypeIDs: choices.itemTypes.map(\.id))
    #expect(selection == .apply(resolvesItemType: true))
    mac.items.addItemDeckID = deck.id
    await mac.items.configureAddItem(for: deck.id, resolveSelection: false)

    let numeric = try #require(mac.items.itemType)
    #expect(numeric.name == "Numeric")
    draft.fieldSpans[try field(named: "Front", in: numeric).id] = [Span("Count")]
    draft.fieldText[try field(named: "Back", in: numeric).id] = "42"
    #expect(await mac.save(draft))

    await mac.select(.deck(deck.id))
    #expect(mac.itemTitles == ["Count"])
    #expect(!mac.decks.showsUnassigned)
}

/// DeckUITests.testScopedStudyFromDeckSelection
@Test @MainActor func studyingASelectedDeckReviewsOnlyThatDeck() async throws {
    let mac = try await MacLibrary.make(scenario: "deck-scoping")
    let scoped = try #require(mac.deck(named: "Scoped"))
    let deckItemID = try #require(mac.items.items.first { $0.title == "Deck Item" }?.id)

    await mac.select(.deck(scoped.id))
    #expect(mac.items.scopeSummary.hasDueCards)

    // ContentView.startStudy studies the sidebar's scope.
    let study = StudyModel(library: mac.library)
    await study.startSession(scope: mac.decks.studyScope)
    study.revealAnswer()
    await study.grade(.good)
    #expect(study.isFinished)
    #expect(study.reviewedItemIDs == [deckItemID])

    // Back on the deck's home: no Study button, the next due time instead.
    await mac.decks.refreshCounts()
    await mac.items.refreshSchedules(for: study.reviewedItemIDs)
    await mac.showSelectedScope()
    #expect(!mac.items.scopeSummary.hasDueCards)
    #expect(mac.items.scopeSummary.nextStudyAt != nil)
    #expect(mac.decks.unassignedDueCount == 1, "Studying a deck leaves other scopes due")
}

/// DeckUITests.testCreateSubdeckFromContextMenu
@Test @MainActor func newSubdeckFromTheContextMenuNestsUnderItsParent() async throws {
    let mac = try await MacLibrary.make()
    let parent = try await mac.createDeck(named: "Parent")

    mac.prompts.beginNewSubdeck(parentID: parent.id)
    #expect(mac.prompts.isCreatingDeck)
    #expect(mac.prompts.createMessage == "Create a subdeck inside the selected deck.")
    mac.prompts.newDeckName = "Child"
    let child = try #require(await mac.prompts.confirmNewDeck(in: mac.decks).value)

    #expect(child.parentID == parent.id)
    let parentNode = try #require(mac.decks.deckTree.first)
    #expect(parentNode.id == parent.id)
    #expect(parentNode.children.map(\.summary.name) == ["Child"])
    #expect(mac.decks.selectedScope == .deck(child.id))
}

/// DeckUITests.testSelectingParentDoesNotExpandItsSubdecks
@Test @MainActor func selectingAParentLeavesItsSubdecksCollapsed() async throws {
    let mac = try await MacLibrary.make()
    let parent = try await mac.createDeck(named: "Parent")
    let child = try await mac.createSubdeck(named: "Child", in: parent)
    let parentNode = try #require(mac.decks.deckTree.first { $0.id == parent.id })

    // The new subdeck is selected, so its parent opens to show it.
    var disclosure = DeckDisclosure()
    disclosure.reveal(mac.decks.selectedScope, in: parentNode)
    #expect(mac.decks.selectedScope == .deck(child.id))
    #expect(disclosure.isExpanded)

    disclosure.isExpanded = false
    await mac.select(.deck(parent.id))
    disclosure.reveal(mac.decks.selectedScope, in: parentNode)
    #expect(!disclosure.isExpanded, "Selecting a parent row should leave it collapsed")

    disclosure.isExpanded = true
    #expect(disclosure.isExpanded)
    #expect(DeckDisclosure.contains(child.id, below: parentNode))
}

/// DeckUITests.testDeleteDeckRemovesSubdecksAndItems
@Test @MainActor func deletingAParentRemovesItsSubdecksAndTheirItems() async throws {
    let mac = try await MacLibrary.make()
    let parent = try await mac.createDeck(named: "Parent")
    let child = try await mac.createSubdeck(named: "Child", in: parent)

    await mac.select(.deck(child.id))
    await mac.openAddItem()
    #expect(mac.items.addItemDeckID == child.id)
    let basic = try #require(mac.items.itemType)
    var draft = ItemEditorState.empty(for: basic)
    draft.fieldSpans[try field(named: "Front", in: basic).id] = [Span("Nested Item")]
    draft.fieldSpans[try field(named: "Back", in: basic).id] = [Span("Answer")]
    #expect(await mac.save(draft))

    await mac.prompts.prepareDeletion(of: try #require(mac.deck(id: parent.id)), in: mac.decks)
    #expect(await mac.prompts.confirmDeletion(in: mac.decks).value)

    #expect(mac.deck(id: parent.id) == nil)
    #expect(mac.deck(id: child.id) == nil)
    #expect(mac.decks.deckTree.isEmpty)
    await mac.select(.allDecks)
    #expect(!mac.itemTitles.contains("Nested Item"))
    #expect(mac.decks.libraryItemCount == 0)
}

// MARK: - AuthoringUITests

/// AuthoringUITests.testUnassignedScopeEmptyState
///
/// The UI journey also checks the window fits the screen; that is a measured
/// frame, which a headless test cannot take. This covers the sidebar decision.
@Test @MainActor func emptyUnassignedScopeHasNoSidebarRow() async throws {
    let mac = try await MacLibrary.make(scenario: "authoring-fields")

    #expect(mac.decks.unassignedItemCount == 0)
    #expect(!mac.decks.showsUnassigned, "An empty Unassigned scope should not occupy a sidebar row")
    // All Decks is a fixed row; it stays selectable with no items anywhere.
    #expect(mac.decks.selectedScope == .allDecks)
    #expect(mac.decks.studyScope == .allDecks)

    // Unassigned cannot stay selected once hidden.
    mac.decks.selectedScope = .unassigned
    await mac.decks.load()
    #expect(mac.decks.selectedScope == .allDecks)
}

/// AuthoringUITests.testEmptyDeckAddItem
@Test @MainActor func emptyDeckOffersAddItemIntoThatDeck() async throws {
    let mac = try await MacLibrary.make(scenario: "authoring-fields")
    let deck = try #require(mac.deck(named: "Empty Deck"))

    mac.decks.selectedScope = .deck(deck.id)
    await mac.items.loadHome(scope: mac.decks.studyScope)
    #expect(ScopeHomeEmptyStatePresentation.isShown(
        isLoading: mac.items.isLoading,
        itemCount: mac.items.scopeSummary.itemCount
    ))
    let empty = ScopeHomeEmptyStatePresentation(scope: mac.decks.studyScope.filter)
    #expect(empty.offersAddItem)
    #expect(empty.actionIdentifier == "addItemEmptyState")
    #expect(empty.title == "No Items in This Deck")

    await mac.openAddItem()
    #expect(mac.items.addItemDeckID == deck.id)
    let type = try #require(mac.items.itemType)
    let front = try field(named: "Front", in: type)
    #expect(front.supportsTextInput)

    // Cancel on an untouched form closes it without asking.
    let draft = ItemEditorState.empty(for: type)
    #expect(EditorDecisionState.dismissalDecision(initial: draft, current: draft) == .dismiss)
}

/// AuthoringUITests.testAddItemWithNumberField
@Test @MainActor func numberFieldItemSavesItsNumber() async throws {
    let mac = try await MacLibrary.make(scenario: "authoring-fields")
    let deck = try #require(mac.deck(named: "Empty Deck"))
    await mac.select(.deck(deck.id))

    await mac.openAddItem()
    let numeric = try #require(mac.itemType(named: "Numeric"))
    var draft = chooseItemType(numeric, in: mac.items, draft: ItemEditorState.empty(for: mac.items.itemType))
    let front = try field(named: "Front", in: numeric)
    let back = try field(named: "Back", in: numeric)
    #expect(back.type == .number)
    draft.fieldSpans[front.id] = [Span("Count")]
    draft.fieldText[back.id] = "42"
    #expect(ItemEditorState.canSave(draft, itemType: numeric))
    #expect(await mac.save(draft))

    await mac.showSelectedScope()
    let saved = try #require(mac.items.items.first { $0.title == "Count" })
    let stored = try #require(try await mac.items.item(id: saved.id))
    #expect(stored.item.value(for: back.id) == .number(42))
    #expect(stored.item.deckID == deck.id)
}

/// AuthoringUITests.testAddItemWithMultipleItemTypes
@Test @MainActor func addItemOffersEveryItemTypeAndSwitchesBetweenThem() async throws {
    let mac = try await MacLibrary.make(scenario: "authoring-fields")
    await mac.openAddItem()
    let names = Set(mac.items.policyItemTypes.map(\.name))
    #expect(names.isSuperset(of: ["Numeric", "Secondary", "Cloze Author"]))

    let initial = ItemEditorState.empty(for: mac.items.itemType)
    let secondary = try #require(mac.itemType(named: "Secondary"))
    let draft = chooseItemType(secondary, in: mac.items, draft: initial)
    #expect(mac.items.itemType?.id == secondary.id)
    #expect(secondary.fields.map(\.name) == ["Front", "Back"])

    // The type change reset the baseline, so Cancel closes without asking.
    #expect(EditorDecisionState.dismissalDecision(initial: draft, current: draft) == .dismiss)
    #expect(mac.decks.libraryItemCount == 0)
}

/// AuthoringUITests.testClozeAuthoringMarkBlank
@Test @MainActor func clozeFieldMarksTheSelectionBlankAndCancelAsksToDiscard() async throws {
    let mac = try await MacLibrary.make(scenario: "authoring-fields")
    await mac.openAddItem()
    let clozeType = try #require(mac.itemType(named: "Cloze Author"))
    let initial = chooseItemType(clozeType, in: mac.items, draft: ItemEditorState.empty(for: mac.items.itemType))
    let front = try field(named: "Front", in: clozeType)
    #expect(front.type == .cloze)

    let text = "The capital of France is Paris."
    #expect(ClozeBlankBuilder.canMarkBlank(in: text))
    // Select All, then Mark Blank.
    let blanks = try #require(try ClozeBlankBuilder.markingSelection(
        in: text, selectionStart: 0, selectionLength: text.count, group: nil, blanks: []
    ))
    #expect(blanks == [ClozeSpan(group: 1, start: 0, length: text.count)])
    var draft = initial
    draft.fieldText[front.id] = text
    draft.fieldClozeBlanks[front.id] = blanks

    #expect(EditorDecisionState.dismissalDecision(initial: initial, current: draft) == .confirmDiscard)
    // Discard Changes closes the form without saving.
    await mac.decks.load()
    #expect(mac.decks.libraryItemCount == 0)
}

/// AuthoringUITests.testItemPreviewRendersRichText
@Test @MainActor func boldFrontRendersBoldInTheItemPreview() async throws {
    let mac = try await MacLibrary.make(scenario: "authoring-fields")
    await mac.openAddItem()
    let basic = try #require(mac.items.policyItemTypes.first { $0.id == BuiltInItemTypes.basicID })
    var draft = mac.items.addItemTypeID == basic.id
        ? ItemEditorState.empty(for: basic)
        : chooseItemType(basic, in: mac.items, draft: ItemEditorState.empty(for: mac.items.itemType))

    // Type and select the text, then press Bold.
    let editor = NSTextView(frame: .zero)
    editor.textStorage?.setAttributedString(SpanFormatting.attributedString(from: [Span("PreviewBold")]))
    editor.setSelectedRange(NSRange(location: 0, length: 11))
    RichTextEditing.toggleStyle(.bold, in: editor)
    let frontSpans = SpanFormatting.spans(from: editor.attributedString())
    #expect(SpanFormatting.testingDescription(from: frontSpans).contains("bold:PreviewBold"))
    draft.fieldSpans[BuiltInItemTypes.frontFieldID] = frontSpans
    draft.fieldSpans[BuiltInItemTypes.backFieldID] = [Span("Preview Back")]
    #expect(await mac.save(draft))

    await mac.showSelectedScope()
    let saved = try #require(mac.items.items.first { $0.title == "PreviewBold" })
    let detail = try #require(try await mac.items.item(id: saved.id))
    let shown = ItemReadingPreview.displayFields(of: detail.item, itemType: detail.itemType)
    #expect(shown.map(\.0.name) == ["Front", "Back"])
    guard case let .rich(spans) = shown[0].1 else {
        Issue.record("Front should render as rich text")
        return
    }
    let rendered = SpanFormatting.attributedString(from: spans)
    #expect(rendered.string == "PreviewBold")
    let font = try #require(rendered.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
    #expect(font.fontDescriptor.symbolicTraits.contains(.bold))
}

/// AuthoringUITests.testMediaFieldAllowsOptionalDescription and
/// LibraryUITests.testImageEditAllowsOptionalDescription
///
/// The UI journey also counts the description text fields carrying the
/// media identifier; SwiftUI identifier propagation is not observable
/// headlessly. `MediaFieldEditor` renders one description field per media
/// field and shows Remove whenever media is attached, so this checks the
/// draft those controls bind to.
@Test @MainActor func imageSavesAndReopensWithAnEmptyOptionalDescription() async throws {
    let mac = try await MacLibrary.make(scenario: "image-missing-description")
    let summary = try #require(mac.items.items.first)
    let opened = try #require(try await mac.items.item(id: summary.id))
    let type = opened.itemType
    let image = try field(named: "Image", in: type)
    #expect(type.fields.filter { $0.type.mediaKind != nil }.map(\.id) == [image.id])
    #expect(MediaIngestPolicy.descriptionPrompt(for: MediaKind.image) == "Visual description (optional)")

    let draft = ItemEditorState.hydrated(from: opened.item, itemType: type)
    let attached = try #require(draft.fieldMedia[image.id])
    #expect(draft.fieldMediaAltText[image.id, default: ""] == "")
    #expect(ItemEditorState.canSave(draft, itemType: type), "A valid image must save without a description")
    #expect(await mac.items.updateItem(
        id: summary.id,
        fieldSpans: draft.fieldSpans,
        fieldText: draft.fieldText,
        fieldMedia: draft.fieldMedia,
        fieldMediaAltText: draft.fieldMediaAltText,
        fieldClozeBlanks: draft.fieldClozeBlanks,
        fieldOcclusions: draft.fieldOcclusions,
        listRows: draft.listRows,
        tags: draft.tags
    ))
    #expect(mac.items.errorMessage == nil)

    // Reopening the editor: Save stays enabled and the image is still attached.
    let reopened = try #require(try await mac.items.item(id: summary.id))
    let again = ItemEditorState.hydrated(from: reopened.item, itemType: reopened.itemType)
    #expect(ItemEditorState.canSave(again, itemType: reopened.itemType))
    #expect(again.fieldMedia[image.id]?.assetHash == attached.assetHash,
            "Saving an empty description must preserve the attached image")
    #expect(again.fieldMediaAltText[image.id, default: ""] == "")
}

/// AuthoringUITests.testEditItemChangeItemType
@Test func editingAnItemOffersNoItemTypePicker() {
    #expect(!ItemEditorMode.editing.showsDeckAndTypePickers,
            "Changing item type after creation is intentionally unavailable")
    #expect(ItemEditorMode.editing.saveIdentifier == "saveEditItem")
    #expect(ItemEditorMode.editing.cancelIdentifier == "cancelEditItem")
    #expect(ItemEditorMode.editing.title == "Edit Item")
    #expect(ItemEditorMode.adding.showsDeckAndTypePickers)
    #expect(ItemEditorMode.adding.saveIdentifier == "saveAddItem")
}
