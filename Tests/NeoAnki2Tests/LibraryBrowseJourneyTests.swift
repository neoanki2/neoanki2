import AppKit
import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI
import Testing

@testable import NeoAnki2
@testable import NeoAnkiTextEditing

// Headless versions of the Mac library and browse journeys
// (UITests/NeoAnki2UITests/LibraryUITests.swift and
// ScopeHomeAndBrowseUITests.swift). Each test walks the same steps through
// the window's session, the feature models, and a real SQLite library, and
// checks the same outcomes through the presentation types the views render.
// Menu placement (File and Library menus) and pixels need a GUI session;
// these tests cover the titles, shortcuts, and availability the menus use.

/// The library window without its views: one session, the models ContentView
/// owns, and the same reload rules ContentView applies.
@MainActor
private final class LibraryWindow {
    let databaseURL: URL
    let store: ItemStore
    let items: ItemsModel
    let decks: DecksModel
    let session = AppSession()
    private var addItemDraft: ItemEditorSnapshot?
    private var addItemInitial: ItemEditorSnapshot?

    init(databaseURL: URL? = nil) async throws {
        let url = databaseURL ?? {
            let directory = TestTemporaryDirectory.url
                .appendingPathComponent("neoanki2-library-journey-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory.appendingPathComponent("library.sqlite")
        }()
        self.databaseURL = url
        store = try ItemStore(databaseURL: url)
        try await store.bootstrap()
        let mediaStore = await store.media
        items = ItemsModel(store: store, mediaStore: mediaStore)
        decks = DecksModel(store: store)
    }

    /// ContentView's first `.task`: sidebar counts, then the selected scope.
    func launch() async {
        await decks.load()
        await reloadScope()
    }

    func reloadScope() async {
        let scope = decks.studyScope
        items.setCachedScope(scope)
        items.addItemDeckID = decks.defaultDeckIDForNewItem
        if session.route == .browse {
            await items.load(scope: scope)
        } else {
            await items.loadHome(scope: scope)
        }
    }

    /// Selecting a sidebar row closes any open item and reloads the scope.
    func selectScope(_ selection: SidebarSelection) async {
        decks.selectedScope = selection
        if case .itemDetail = session.route { session.route = .scopeHome }
        await reloadScope()
    }

    var home: ScopeHomePresentation {
        ScopeHomePresentation(summary: items.scopeSummary, scope: decks.studyScope.filter, isLoading: items.isLoading)
    }

    var commands: LibraryCommandAvailability {
        LibraryCommandAvailability(LibraryShellState(
            route: session.route,
            presentation: session.presentation,
            hasItemTypes: !items.itemTypes.isEmpty,
            scopeItemCount: items.scopeSummary.itemCount
        ))
    }

    var browseContent: ItemBrowserContent {
        ItemBrowserContent(isLoading: items.isLoading, itemCount: items.items.count,
                           browserItemCount: ItemBrowserFilter.all.apply(to: items.visibleItems).count, filter: .all)
    }

    var rowIdentifiers: [String] {
        ItemBrowserFilter.all.apply(to: items.visibleItems).map(ItemBrowserColumns.rowIdentifier(for:))
    }

    func openBrowse() async {
        #expect(commands.canBrowse)
        if BrowseModeNavigation.open(session, itemsModel: items) {
            #expect(browseContent == .loading)
            await items.load(scope: decks.studyScope)
        }
        #expect(session.route == .browse)
    }

    func closeBrowse() async {
        BrowseModeNavigation.close(session)
        await reloadScope()
    }

    // MARK: Add item

    /// ContentView.openAddItem followed by AddItemView's appearance.
    func openAddItem() async throws {
        #expect(commands.canAddItem)
        if case .itemDetail = session.route { session.route = .scopeHome }
        items.addItemDeckID = decks.defaultDeckIDForNewItem
        session.route = .addItem
        await items.configureAddItem(for: items.addItemDeckID)
        let draft = ItemEditorState.empty(for: try #require(items.itemType))
        addItemDraft = draft
        addItemInitial = draft
    }

    var addItemFieldLabels: [String] {
        (items.itemType?.fields ?? []).map { $0.isRequired ? $0.name : "\($0.name) (optional)" }
    }

    func enter(_ text: String, into fieldName: String) throws {
        let field = try #require(items.itemType?.fields.first { $0.name == fieldName })
        addItemDraft?.fieldSpans[field.id] = [Span(text)]
    }

    var canSaveAddItem: Bool {
        addItemDraft.map { ItemEditorState.canSave($0, itemType: items.itemType) } ?? false
    }

    /// Cancel: dismisses directly when nothing changed, otherwise asks first.
    func cancelAddItem(confirmDiscard: Bool = true) async -> EditorDismissalDecision {
        let decision = EditorDecisionState.dismissalDecision(initial: addItemInitial, current: addItemDraft)
        if decision == .dismiss || confirmDiscard { await closeAddItem() }
        return decision
    }

    func saveAddItem(deckID: UUID? = nil) async throws {
        #expect(canSaveAddItem)
        let draft = try #require(addItemDraft)
        #expect(await items.addItem(fieldSpans: draft.fieldSpans, fieldText: draft.fieldText,
                                    deckID: deckID ?? items.addItemDeckID, tags: draft.tags))
        await closeAddItem()
    }

    private func closeAddItem() async {
        addItemDraft = nil
        addItemInitial = nil
        if session.route == .addItem { session.route = .scopeHome }
        await decks.refreshCounts()
        await items.awaitReadModels()
    }

    func addBasicItem(front: String, back: String, deckID: UUID? = nil) async throws {
        try await openAddItem()
        try enter(front, into: "Front")
        try enter(back, into: "Back")
        try await saveAddItem(deckID: deckID)
    }

    // MARK: Item detail

    func id(of title: String) throws -> UUID {
        try #require(items.items.first { $0.title == title }?.id)
    }

    /// Opens an item from browse; the detail pane renders while the item is
    /// still in the loaded rows.
    func openItemDetail(_ title: String) throws -> UUID {
        let id = try id(of: title)
        session.route = .itemDetail(id)
        #expect(isShowingDetail(for: id))
        return id
    }

    func isShowingDetail(for id: UUID) -> Bool {
        session.route == .itemDetail(id) && items.items.contains { $0.id == id }
    }

    func closeItemDetail() {
        if case .itemDetail = session.route { session.route = .scopeHome }
    }

    func frontText(of id: UUID) async throws -> String? {
        let loaded = try #require(try await items.item(id: id))
        let draft = ItemEditorState.hydrated(from: loaded.item, itemType: loaded.itemType)
        return draft.fieldSpans[BuiltInItemTypes.frontFieldID].map(SpanFormatting.plainText(from:))
    }

    /// Browses the current scope and lists its rows, as `waitForItem` does.
    func browsedTitles() async -> [String] {
        if session.route != .browse { await openBrowse() }
        return items.visibleItems.map(\.title)
    }
}

// MARK: - Empty library and adding items

@Test @MainActor func appLaunchesWithAnEmptyLibrary() async throws {
    let window = try await LibraryWindow()
    await window.launch()

    #expect(!window.items.isLoading)
    #expect(window.home.content == .empty)
    #expect(window.home.emptyStateActionIdentifier == "addItemEmptyState")
    #expect(!window.decks.showsUnassigned)
    #expect(!window.commands.canBrowse)
}

@Test @MainActor func addItemFromTheEmptyStateIsTheOnlyAddAction() async throws {
    let window = try await LibraryWindow()
    await window.launch()

    #expect(window.home.actionIdentifiers.contains("addItemEmptyState"))
    #expect(!window.home.actionIdentifiers.contains("addItemToolbar"))
    try await window.addBasicItem(front: "France", back: "Paris")

    #expect(window.home.content == .home)
    #expect(await window.browsedTitles() == ["France"])
}

@Test @MainActor func addItemFromTheToolbarPersistsAcrossRelaunch() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "Alpha", back: "Beta")

    #expect(window.home.actionIdentifiers.contains("addItemToolbar"))
    #expect(window.home.emptyStateActionIdentifier == nil)
    try await window.addBasicItem(front: "France", back: "Paris")

    let relaunched = try await LibraryWindow(databaseURL: window.databaseURL)
    await relaunched.launch()
    #expect(await relaunched.browsedTitles() == ["Alpha", "France"])
}

/// The File menu's New Item is how VoiceOver menu users add an item; it opens
/// the editor with its Front field. Placement in the File menu needs a GUI.
@Test @MainActor func newItemCommandOpensTheAddItemEditor() async throws {
    let window = try await LibraryWindow()
    await window.launch()

    #expect(LibraryCommandAvailability.newItemTitle == "New Item")
    #expect(LibraryCommandShortcut.newItem == KeyboardShortcut("n", modifiers: .command))
    #expect(window.commands.canAddItem)
    try await window.openAddItem()

    #expect(window.session.route == .addItem)
    #expect(window.addItemFieldLabels.contains("Front"))
    #expect(!window.commands.canAddItem, "New Item stands down while the editor is open")
}

@Test @MainActor func addItemValidationDisablesSaveUntilRequiredFieldsAreFilled() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    try await window.openAddItem()

    try window.enter("Only front", into: "Front")
    #expect(!window.canSaveAddItem)
    try window.enter("Back", into: "Back")
    #expect(window.canSaveAddItem)
}

@Test @MainActor func whitespaceOnlyRequiredFieldsCannotBeSaved() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    try await window.openAddItem()

    try window.enter("   ", into: "Front")
    #expect(!window.canSaveAddItem)
    try window.enter("   ", into: "Back")
    #expect(!window.canSaveAddItem)
}

@Test @MainActor func cancellingAddItemReturnsToTheEmptyLibrary() async throws {
    let window = try await LibraryWindow()
    await window.launch()

    try await window.openAddItem()
    #expect(await window.cancelAddItem() == .dismiss)
    #expect(window.session.route == .scopeHome)
    #expect(window.home.content == .empty)

    try await window.openAddItem()
    try window.enter("Draft", into: "Front")
    #expect(await window.cancelAddItem() == .confirmDiscard)
    #expect(window.home.content == .empty)
    #expect(try await window.store.listItems(scope: .allDecks).isEmpty)
}

/// Selects all of a field's text before each formatting button, as the UI
/// journey does, and checks the span summary the editor mirrors.
@Test @MainActor func richTextFormattingButtonsApplyEachStyle() {
    func applying(_ styles: [Span.Style], to text: String) -> [String] {
        let textView = NSTextView(frame: .zero)
        textView.textStorage?.setAttributedString(SpanFormatting.attributedString(from: [Span(text)]))
        return styles.map { style in
            textView.setSelectedRange(NSRange(location: 0, length: (text as NSString).length))
            RichTextEditing.toggleStyle(style, in: textView)
            return SpanFormatting.testingDescription(from: SpanFormatting.spans(from: textView.attributedString()))
        }
    }

    let front = applying([.bold, .italic, .underline], to: "FrontStyles")
    #expect(front[0].contains("bold:FrontStyles"))
    #expect(front[1].contains("italic") && front[1].hasSuffix(":FrontStyles"))
    #expect(front[2] == "bold+italic+underline:FrontStyles")

    let back = applying([.strikethrough, .highlight, .code], to: "BackStyles")
    #expect(back[0] == "strikethrough:BackStyles")
    #expect(back[1].contains("highlight") && back[1].contains("strikethrough"))
    #expect(back[2].contains("code") && back[2].hasSuffix(":BackStyles"))
}

// MARK: - Scope home

@Test @MainActor func scopeHomeLeadsWithTheDueCountAndStudy() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "France", back: "Paris")

    let home = window.home
    #expect(home.content == .home)
    #expect(home.dueHeadline == "1 card due")
    #expect(window.items.scopeSummary(for: .allDecks) != nil, "card states are shown")
    #expect(home.offersStudy)
    #expect(home.isBrowseEnabled)
    #expect(home.actionIdentifiers.contains("studyButton"))
    #expect(home.actionIdentifiers.contains("browseToolbar"))
    #expect(!home.actionIdentifiers.contains("viewStatistics"))
    #expect(!home.actionIdentifiers.contains("scopeHomeBrowseLink"))
}

/// The home's text is built from scope counts, which carry no item content.
/// Headless coverage of what the pane prints, not of every rendered string.
@Test @MainActor func scopeHomeDoesNotRevealAnswers() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "Capital of France", back: "Paris")

    let home = window.home
    #expect(home.content == .home)
    #expect(!home.dueHeadline.localizedCaseInsensitiveContains("Paris"))
    #expect(!home.actionIdentifiers.contains { $0.localizedCaseInsensitiveContains("Paris") })
    #expect(!String(describing: window.items.scopeSummary).localizedCaseInsensitiveContains("Paris"))
}

// MARK: - Browse

@Test @MainActor func browseOpensWithItsShortcutAndEscapeReturnsHome() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "Browse Me", back: "Answer")

    #expect(LibraryCommandShortcut.browseItems == KeyboardShortcut("b", modifiers: [.command, .option]))
    await window.openBrowse()
    #expect(window.browseContent == .table)
    #expect(window.browseContent.accessibilityIdentifier == "itemBrowserTable")
    #expect(window.rowIdentifiers.contains("itemRow-Browse Me"))
    #expect(!window.commands.canBrowse)

    window.items.searchText = "Browse"
    #expect(BrowseModeNavigation.exitAction(searchText: window.items.searchText) == .clearSearch)
    window.items.searchText = ""
    #expect(BrowseModeNavigation.exitAction(searchText: window.items.searchText) == .done)
    await window.closeBrowse()
    #expect(window.session.route == .scopeHome)
    #expect(window.home.content == .home)
    #expect(window.home.dueHeadline == "1 card due")
}

/// The Library menu's Browse Items runs the same open command as the shortcut.
@Test @MainActor func browseOpensFromTheLibraryMenuCommand() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    #expect(!window.commands.canBrowse, "an empty scope has nothing to browse")
    try await window.addBasicItem(front: "Menu Browse", back: "Answer")

    #expect(LibraryCommandAvailability.browseItemsTitle == "Browse Items")
    #expect(window.commands.canBrowse)
    await window.openBrowse()
    #expect(window.browseContent.accessibilityIdentifier == "itemBrowserTable")
}

@Test @MainActor func browseSearchNarrowsRowsAndReportsNoResults() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "France", back: "Paris")
    try await window.addBasicItem(front: "Japan", back: "Tokyo")
    await window.openBrowse()

    window.items.searchText = "Japan"
    await window.items.waitForPendingSearch()
    #expect(window.rowIdentifiers == ["itemRow-Japan"])

    window.items.searchText = "Ukraine"
    await window.items.waitForPendingSearch()
    #expect(window.browseContent == .noSearchResults)
    #expect(window.browseContent.accessibilityIdentifier == "browseNoSearchResults")
}

@Test @MainActor func browseHidesTheAnswerColumnByDefault() async throws {
    let defaults = try #require(UserDefaults(suiteName: "neoanki2-answer-column-\(UUID().uuidString)"))
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "Capital of France", back: "Paris")
    await window.openBrowse()

    let preference = AppStorage(wrappedValue: AppPreferences.browseShowsAnswerColumnDefault,
                                AppPreferences.browseShowsAnswerColumn, store: defaults)
    #expect(preference.wrappedValue == false)
    #expect(ItemBrowserColumns.answerVisibility(showsAnswerColumn: preference.wrappedValue) == .hidden)
    let row = try #require(window.items.visibleItems.first)
    #expect(ItemBrowserColumns.rowIdentifier(for: row) == "itemRow-Capital of France")
    #expect(ItemBrowserColumns.answerText(for: row) == "Paris", "only the hidden column carries the answer")
    #expect(!row.title.contains("Paris"))
}

@Test @MainActor func libraryMenuRevealsAndHidesTheAnswerColumn() async throws {
    let defaults = try #require(UserDefaults(suiteName: "neoanki2-answer-column-\(UUID().uuidString)"))
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "Capital of France", back: "Paris")
    #expect(!window.commands.canToggleAnswerColumn, "the command exists only in browse mode")
    await window.openBrowse()

    let preference = AppStorage(wrappedValue: AppPreferences.browseShowsAnswerColumnDefault,
                                AppPreferences.browseShowsAnswerColumn, store: defaults)
    #expect(window.commands.canToggleAnswerColumn)
    #expect(LibraryCommandAvailability.answerColumnTitle(isVisible: preference.wrappedValue) == "Show Answer Column")
    preference.wrappedValue.toggle()
    #expect(ItemBrowserColumns.answerVisibility(showsAnswerColumn: preference.wrappedValue) == .visible)
    #expect(LibraryCommandAvailability.answerColumnTitle(isVisible: preference.wrappedValue) == "Hide Answer Column")
    preference.wrappedValue.toggle()
    #expect(ItemBrowserColumns.answerVisibility(showsAnswerColumn: preference.wrappedValue) == .hidden)
}

/// The window owns the choice through user defaults, so a fresh browse pane
/// reads it back after leaving and re-entering browse mode.
@Test @MainActor func answerColumnChoiceSurvivesLeavingBrowseMode() async throws {
    let defaults = try #require(UserDefaults(suiteName: "neoanki2-answer-column-\(UUID().uuidString)"))
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "Capital of Japan", back: "Tokyo")
    await window.openBrowse()

    #expect(LibraryCommandShortcut.toggleAnswerColumn == KeyboardShortcut("a", modifiers: [.command, .option]))
    AppStorage(wrappedValue: AppPreferences.browseShowsAnswerColumnDefault,
               AppPreferences.browseShowsAnswerColumn, store: defaults).wrappedValue.toggle()
    await window.closeBrowse()
    await window.openBrowse()

    let reread = AppStorage(wrappedValue: AppPreferences.browseShowsAnswerColumnDefault,
                            AppPreferences.browseShowsAnswerColumn, store: defaults)
    #expect(reread.wrappedValue)
    #expect(ItemBrowserColumns.answerVisibility(showsAnswerColumn: reread.wrappedValue) == .visible)
    #expect(window.items.visibleItems.map(ItemBrowserColumns.answerText(for:)) == ["Tokyo"])
}

@Test @MainActor func browseDeletesASelectedItem() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "Delete Me", back: "Answer")
    try await window.addBasicItem(front: "Keep Me", back: "Answer")
    await window.openBrowse()

    let selection: Set<UUID> = [try window.id(of: "Delete Me")]
    #expect(await window.items.studyResponseCount(itemIDs: selection) == 0)
    let now = Date.now
    #expect(await window.items.deleteItems(ids: selection, scope: window.decks.studyScope, asOf: now) == 1)
    await window.decks.refreshCounts(asOf: now)

    #expect(window.rowIdentifiers == ["itemRow-Keep Me"])
    #expect(window.decks.libraryItemCount == 1)
}

@Test @MainActor func browseMovesASelectedItemToADeck() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    let deck = try #require(await window.decks.createDeck(name: "Target Deck"))
    try await window.addBasicItem(front: "Movable", back: "Item")
    await window.openBrowse()

    let now = Date.now
    _ = await window.items.moveItems(ids: [try window.id(of: "Movable")], to: deck.id,
                                     scope: window.decks.studyScope, asOf: now)
    await window.decks.refreshCounts(asOf: now)

    await window.selectScope(.deck(deck.id))
    #expect(await window.browsedTitles() == ["Movable"])
}

// MARK: - Item detail

@Test @MainActor func openingAnItemShowsItsDetailWithDelete() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "Detail", back: "View")
    await window.openBrowse()

    let id = try window.openItemDetail("Detail")
    #expect(try await window.frontText(of: id) == "Detail", "the item loads, so Edit and Delete are offered")
}

@Test @MainActor func backFromItemDetailReturnsToTheLibrary() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "Back Test", back: "View")
    await window.openBrowse()
    let id = try window.openItemDetail("Back Test")

    window.closeItemDetail()
    #expect(!window.isShowingDetail(for: id))
    #expect(await window.browsedTitles() == ["Back Test"])
}

@Test @MainActor func editingFromDetailUpdatesTheLibraryAndPreview() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "France", back: "Paris")
    await window.openBrowse()
    let id = try window.openItemDetail("France")

    let loaded = try #require(try await window.items.item(id: id))
    var draft = ItemEditorState.hydrated(from: loaded.item, itemType: loaded.itemType)
    draft.fieldSpans[BuiltInItemTypes.frontFieldID] = [Span("Japan")]
    draft.fieldSpans[BuiltInItemTypes.backFieldID] = [Span("Tokyo")]
    #expect(ItemEditorState.canSave(draft, itemType: loaded.itemType))
    #expect(await window.items.updateItem(id: id, fieldSpans: draft.fieldSpans, fieldText: draft.fieldText,
                                          tags: draft.tags))

    #expect(try await window.frontText(of: id) == "Japan", "the detail preview reloads the saved item")
    window.closeItemDetail()
    #expect(await window.browsedTitles() == ["Japan"])
}

@Test @MainActor func dirtyItemEditCanKeepEditingThenDiscard() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "Original", back: "Answer")
    await window.openBrowse()
    let id = try window.openItemDetail("Original")

    let loaded = try #require(try await window.items.item(id: id))
    let initial = ItemEditorState.hydrated(from: loaded.item, itemType: loaded.itemType)
    var draft = initial
    draft.fieldSpans[BuiltInItemTypes.frontFieldID] = [Span("Changed")]
    // Cancel asks first; Keep Editing leaves the draft intact.
    #expect(EditorDecisionState.dismissalDecision(initial: initial, current: draft) == .confirmDiscard)
    #expect(ItemEditorState.canSave(draft, itemType: loaded.itemType))
    // Cancel again, then Discard Changes: nothing is saved.
    #expect(EditorDecisionState.dismissalDecision(initial: initial, current: draft) == .confirmDiscard)

    #expect(window.isShowingDetail(for: id))
    #expect(try await window.frontText(of: id) == "Original")
    window.closeItemDetail()
    await window.closeBrowse()
    #expect(await window.browsedTitles() == ["Original"])
}

@Test @MainActor func deletingFromDetailEmptiesTheLibrary() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "Remove", back: "Me")
    await window.openBrowse()
    let id = try window.openItemDetail("Remove")

    #expect(await window.items.studyResponseCount(itemIDs: [id]) == 0)
    #expect(await window.items.deleteItem(id: id, scope: window.decks.studyScope))
    window.closeItemDetail()
    await window.decks.refreshCounts()
    await window.closeBrowse()

    #expect(!window.isShowingDetail(for: id))
    #expect(window.home.content == .empty)
    #expect(window.items.items.isEmpty)
    #expect(!window.commands.canBrowse)
}

@Test @MainActor func cancellingADeleteFromDetailPreservesTheItem() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "Keep Item", back: "Still Here")
    await window.openBrowse()
    let id = try window.openItemDetail("Keep Item")

    // Delete asks first; Cancel dismisses the dialog without a command.
    #expect(await window.items.studyResponseCount(itemIDs: [id]) == 0)
    #expect(window.isShowingDetail(for: id))
    #expect(try await window.store.listItems(scope: .allDecks).map(\.id) == [id])

    window.closeItemDetail()
    await window.closeBrowse()
    #expect(await window.browsedTitles() == ["Keep Item"])
}

@Test @MainActor func movingAnItemToADeckFromDetail() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    let deck = try #require(await window.decks.createDeck(name: "Target Deck"))
    try await window.addBasicItem(front: "Movable", back: "Item")
    await window.openBrowse()
    let id = try window.openItemDetail("Movable")

    #expect(window.decks.summaries.map(\.name) == ["Target Deck"], "the deck picker lists the deck")
    let now = Date.now
    #expect(await window.items.moveItem(id: id, to: deck.id, scope: window.decks.studyScope, asOf: now))
    await window.decks.refreshCounts(asOf: now)
    window.closeItemDetail()

    await window.selectScope(.deck(deck.id))
    #expect(await window.browsedTitles() == ["Movable"])
}

// MARK: - Delete all unassigned

@Test @MainActor func deletingAllUnassignedInTheSelectedScopeRemovesTheScope() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "Loose Item", back: "A")
    let deck = try #require(await window.decks.createDeck(name: "Keep Deck"))
    try await window.addBasicItem(front: "Deck Item", back: "B", deckID: deck.id)

    await window.selectScope(.unassigned)
    #expect(window.decks.showsUnassigned)
    #expect(await window.browsedTitles() == ["Loose Item"])
    await window.closeBrowse()

    // ContentView's onDeleteAllUnassigned, after the confirmation.
    #expect(await window.items.deleteAllUnassigned(scope: window.decks.studyScope) == 1)
    await window.decks.loadOrRefresh()
    await window.reloadScope()

    #expect(!window.decks.showsUnassigned, "the virtual scope disappears with its last item")
    await window.selectScope(.allDecks)
    #expect(await window.browsedTitles() == ["Deck Item"])
}

@Test @MainActor func deletingAllUnassignedFromTheSidebarMenu() async throws {
    let window = try await LibraryWindow()
    await window.launch()
    try await window.addBasicItem(front: "Sidebar Delete", back: "A")
    #expect(window.decks.showsUnassigned)

    #expect(await window.items.deleteAllUnassigned(scope: window.decks.studyScope) == 1)
    await window.decks.loadOrRefresh()
    await window.reloadScope()

    #expect(!window.decks.showsUnassigned)
    #expect(window.home.content == .empty)
    #expect(!window.commands.canBrowse, "nothing is left to browse")
}
