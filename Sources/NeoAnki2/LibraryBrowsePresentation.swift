import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

// Decisions the library window's views used to make inline. Keeping them here
// lets headless tests check what the scope home, browse mode, and the Library
// and File menus offer without rendering a window.

// MARK: - Menu commands

/// Keyboard equivalents for the library commands. macOS shows these on the
/// menu items, which are their only owners.
enum LibraryCommandShortcut {
    static let newItem = KeyboardShortcut("n", modifiers: .command)
    static let browseItems = KeyboardShortcut("b", modifiers: [.command, .option])
    static let toggleAnswerColumn = KeyboardShortcut("a", modifiers: [.command, .option])
}

/// Which library commands the window can run in its current route.
struct LibraryCommandAvailability: Equatable {
    var route: AppRoute
    var presentation: AppPresentation?
    var hasItemTypes: Bool
    var scopeItemCount: Int

    static let newItemTitle = "New Item"
    static let browseItemsTitle = "Browse Items"

    static func answerColumnTitle(isVisible: Bool) -> String {
        isVisible ? "Hide Answer Column" : "Show Answer Column"
    }

    private var isStudying: Bool {
        if case .study = route { return true }
        return false
    }

    /// Modal work that owns the window until it finishes.
    private var presentsBlockingSheet: Bool {
        switch presentation {
        case .importItems, .deckBuilder, .vocabularyPacks, .wordCapture: true
        default: false
        }
    }

    var canAddItem: Bool {
        hasItemTypes
            && !isStudying
            && route != .itemTypes
            && route != .addItem
            && !presentsBlockingSheet
    }

    /// A scope with no items has nothing to browse.
    var canBrowse: Bool {
        route != .browse
            && !isStudying
            && route != .itemTypes
            && route != .addItem
            && scopeItemCount > 0
    }

    /// The answer column exists only in browse mode.
    var canToggleAnswerColumn: Bool { route == .browse }
}

extension AppPreferences {
    /// Browse opens without answers so looking something up never spoils a
    /// card you have not been asked yet.
    static let browseShowsAnswerColumnDefault = false
}

// MARK: - Browse mode

/// Entering and leaving browse mode on the window's session.
@MainActor
enum BrowseModeNavigation {
    /// Shows browse mode with an empty search. Returns whether the scope's rows
    /// still have to be loaded; until then the browser shows its progress view.
    @discardableResult
    static func open(_ session: AppSession, itemsModel: ItemsModel) -> Bool {
        itemsModel.searchText = ""
        let needsLoad = itemsModel.needsBrowseLoad
        if needsLoad { itemsModel.beginBrowseLoad() }
        session.route = .browse
        return needsLoad
    }

    static func close(_ session: AppSession) {
        if session.route == .browse { session.route = .scopeHome }
    }

    enum ExitAction: Equatable {
        case clearSearch
        case done
    }

    /// Escape first clears a search, then leaves browse mode.
    static func exitAction(searchText: String) -> ExitAction {
        searchText.isEmpty ? .done : .clearSearch
    }
}

/// What the browse pane shows in place of, or as, its table.
enum ItemBrowserContent: Equatable {
    case loading
    case emptyScope
    case noItemsNeedingAttention
    case noSearchResults
    case table

    init(isLoading: Bool, itemCount: Int, browserItemCount: Int, filter: ItemBrowserFilter) {
        if isLoading {
            self = .loading
        } else if itemCount == 0 {
            self = .emptyScope
        } else if browserItemCount == 0, filter == .needsAttention {
            self = .noItemsNeedingAttention
        } else if browserItemCount == 0 {
            self = .noSearchResults
        } else {
            self = .table
        }
    }

    /// The empty scope reuses the scope home's identifiers, which vary by scope.
    var accessibilityIdentifier: String? {
        switch self {
        case .loading: "itemBrowserLoading"
        case .emptyScope: nil
        case .noItemsNeedingAttention: "browseNoItemsNeedingAttention"
        case .noSearchResults: "browseNoSearchResults"
        case .table: "itemBrowserTable"
        }
    }
}

enum ItemBrowserColumns {
    static let answerID = "answer"

    static func answerVisibility(showsAnswerColumn: Bool) -> Visibility {
        showsAnswerColumn ? .visible : .hidden
    }

    static func rowIdentifier(for item: SavedItemSummary) -> String {
        "itemRow-\(item.title)"
    }

    /// The answer column's text. It is the only column that reveals an answer.
    static func answerText(for item: SavedItemSummary) -> String {
        item.subtitle
    }
}

// MARK: - Scope home

/// What the scope home pane offers for one scope summary.
struct ScopeHomePresentation: Equatable {
    var summary: ScopeSummary
    var scope: DeckScope
    var isLoading: Bool
    var hasStandaloneLesson = false

    static let browseToolbarIdentifier = "browseToolbar"
    static let addItemToolbarIdentifier = "addItemToolbar"
    static let addItemEmptyStateIdentifier = "addItemEmptyState"
    static let studyIdentifier = ScopeHomeDueAction.study.accessibilityIdentifier
    static let nextDueIdentifier = ScopeHomeDueAction.nextDue.accessibilityIdentifier
    static let dueHeadlineIdentifier = "scopeHomeDueHeadline"

    enum Content: Equatable {
        case loading
        case empty
        case home
    }

    var content: Content {
        if isLoading { return .loading }
        return ScopeHomeEmptyStatePresentation.isShown(isLoading: false, itemCount: summary.itemCount) ? .empty : .home
    }

    /// The one question the pane answers. It is built from counts alone, so it
    /// never carries an item's content.
    var dueHeadline: String {
        guard summary.hasDueCards else { return hasStandaloneLesson ? "Lesson ready" : "You're caught up" }
        let noun = summary.dueNow == 1 ? "card" : "cards"
        return "\(summary.dueNow) \(noun) due"
    }

    var showsDueBreakdown: Bool { summary.hasDueCards }

    /// Study when there is something to study; otherwise the pane says when
    /// there will be, instead of showing a dead button.
    var offersStudy: Bool { dueAction == .study }

    var dueAction: ScopeHomeDueAction {
        ScopeHomeDueAction(summary: summary, hasStandaloneLesson: hasStandaloneLesson)
    }

    var isBrowseEnabled: Bool { summary.itemCount > 0 }

    /// An empty library leads with one Add Item action, in its empty state.
    var showsAddItemToolbar: Bool {
        !isLoading && (summary.itemCount > 0 || scope == .unassigned)
    }

    var emptyStateActionIdentifier: String? {
        guard content == .empty, scope != .unassigned else { return nil }
        return Self.addItemEmptyStateIdentifier
    }

    /// Every action the pane and its toolbar show, by accessibility identifier.
    var actionIdentifiers: [String] {
        var identifiers = [Self.browseToolbarIdentifier]
        if showsAddItemToolbar { identifiers.append(Self.addItemToolbarIdentifier) }
        switch content {
        case .loading:
            break
        case .empty:
            if let action = emptyStateActionIdentifier { identifiers.append(action) }
        case .home:
            identifiers.append(dueAction.accessibilityIdentifier)
        }
        return identifiers
    }
}
