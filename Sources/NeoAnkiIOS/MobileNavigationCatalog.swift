import NeoAnkiApplication
import NeoAnkiCore

// Which destinations and actions each mobile hub offers. The views render
// these entries; headless tests check the same inventory without a window.

extension AppSection {
    var title: String {
        switch self { case .home: "Home"; case .library: "Library"; case .create: "Create"; case .statistics: "Statistics"; case .settings: "Settings" }
    }
    var symbol: String {
        switch self { case .home: "house"; case .library: "rectangle.stack"; case .create: "plus.square"; case .statistics: "chart.bar.xaxis"; case .settings: "gearshape" }
    }
    /// The iPad sidebar row identifier; the iPhone uses the tab title.
    var sidebarIdentifier: String { "top-level-\(title.lowercased())" }
}

/// Create tab rows, in display order. Import, vocabulary packs, and the
/// individual builders live elsewhere so Create stays about new content.
enum MobileCreateAction: CaseIterable {
    case addWord, newItem, newDeck, buildDeck, itemTypes

    var title: String {
        switch self {
        case .addWord: "Add Word"
        case .newItem: "New Item"
        case .newDeck: "New Deck"
        case .buildDeck: "Build Deck"
        case .itemTypes: "Item Types & Card Setups"
        }
    }
    var symbol: String {
        switch self {
        case .addWord: "character.book.closed"
        case .newItem: "rectangle.stack.badge.plus"
        case .newDeck: "folder.badge.plus"
        case .buildDeck: "text.book.closed"
        case .itemTypes: "square.stack.3d.up"
        }
    }
    var accessibilityIdentifier: String? { self == .addWord ? "create-add-word" : nil }
}

/// The builders listed under Create › Build Deck.
enum MobileDeckBuilder: CaseIterable {
    case poem, prose

    var title: String { self == .poem ? "Poem Deck" : "Prose Deck" }
    var symbol: String { self == .poem ? "text.quote" : "text.book.closed" }
}

/// Settings › Library rows.
enum MobileLibraryTool: CaseIterable {
    case importExport, missingMedia, vocabularyPacks

    var title: String {
        switch self {
        case .importExport: "Import or Export"
        case .missingMedia: "Check Missing Media"
        case .vocabularyPacks: "Vocabulary Packs"
        }
    }
    var symbol: String {
        switch self {
        case .importExport: "arrow.up.arrow.down.square"
        case .missingMedia: "photo.badge.exclamationmark"
        case .vocabularyPacks: "books.vertical"
        }
    }
    /// Navigation titles of the screens each row opens.
    var destinationTitle: String {
        switch self {
        case .importExport: "Transfer"
        case .missingMedia: "Missing Media"
        case .vocabularyPacks: "Vocabulary Packs"
        }
    }
}

/// Enabling sync always asks first; declining leaves sync off.
enum MobileSyncConsent {
    static let enableAction = "Enable iCloud Sync…"
    static let title = "Enable iCloud Sync?"
    static let confirm = "Create Backup & Enable"
    static let decline = "Not Now"
    static let message = "NeoAnki2 will create a verified local backup, then merge this library with your private iCloud library. Imported dictionaries upload automatically; other devices download them when you choose. Existing content is never replaced wholesale."
}

/// Install affordances on the Vocabulary Packs screen. An empty list shows a
/// single prominent install action; a populated list moves it to the toolbar.
struct MobileVocabularyPacksPresentation: Equatable {
    static let emptyInstallTitle = "Install Pack…"
    static let toolbarInstallTitle = "Install Pack"

    let isLoading: Bool
    let hasPacks: Bool

    init(isLoading: Bool, installedCount: Int, catalogCount: Int) {
        self.isLoading = isLoading
        hasPacks = installedCount > 0 || catalogCount > 0
    }

    var showsEmptyState: Bool { !isLoading && !hasPacks }
    var showsToolbarInstall: Bool { !isLoading && hasPacks }
}

/// A Library row. Concealed answers keep the answer line out of browsing.
enum MobileLibraryRowPresentation {
    static func title(_ item: SavedItemSummary) -> String { item.title.isEmpty ? "Untitled Item" : item.title }

    static func subtitle(_ item: SavedItemSummary, concealsAnswers: Bool) -> String? {
        !concealsAnswers && !item.subtitle.isEmpty ? item.subtitle : nil
    }

    /// Repeatedly Forgotten lists only items that still need attention.
    static func rows(_ items: [SavedItemSummary], attentionOnly: Bool) -> [SavedItemSummary] {
        attentionOnly ? items.filter(offersMarkOK) : items
    }

    static func offersMarkOK(_ item: SavedItemSummary) -> Bool { item.schedule?.needsAttention == true }

    static func emptyTitle(attentionOnly: Bool) -> String {
        attentionOnly ? "Nothing Needs Attention" : "No Matching Items"
    }
}
