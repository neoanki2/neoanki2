import Foundation
import NeoAnkiApplication
import NeoAnkiCore

// Presentation decisions for the iPhone and iPad shell. The SwiftUI views in
// NeoAnkiIOS render these values; keeping the decisions here lets headless
// tests cover which controls, labels, and layouts a state exposes.

public extension AppSection {
    /// Tab, sidebar, and screen title for the iPhone and iPad shell.
    var mobileTitle: String {
        switch self {
        case .home: "Home"
        case .library: "Library"
        case .create: "Create"
        case .statistics: "Statistics"
        case .settings: "Settings"
        }
    }

    var mobileSymbol: String {
        switch self {
        case .home: "house"
        case .library: "rectangle.stack"
        case .create: "plus.square"
        case .statistics: "chart.bar.xaxis"
        case .settings: "gearshape"
        }
    }
}

/// The headline and Study action of a scope's due-now card.
public struct DueNowPresentation: Equatable, Sendable {
    public let headline: String?
    public let showsStudyButton: Bool
    public let showsRetry: Bool
    /// Regular study is available, so the deck offers Study instead of extra cards.
    public let isRegularStudyReady: Bool

    public init(itemCount: Int, dueCount: Int?, loadState: DueCountLoadState, hasStandaloneLesson: Bool = false) {
        isRegularStudyReady = (dueCount ?? 0) > 0 || hasStandaloneLesson
        if case .failed = loadState {
            headline = "Could Not Check Due Cards"
            showsStudyButton = false
            showsRetry = true
        } else if hasStandaloneLesson, (dueCount ?? 0) == 0 {
            headline = "Lesson ready"
            showsStudyButton = true
            showsRetry = false
        } else if let dueCount {
            headline = dueCount > 0 ? "\(dueCount) \(dueCount == 1 ? "card" : "cards") due"
                : itemCount == 0 ? "No cards yet" : "You're caught up"
            showsStudyButton = dueCount > 0
            showsRetry = false
        } else {
            headline = nil
            showsStudyButton = false
            showsRetry = false
        }
    }
}

/// Library empty state, toolbar, and row concealment.
public struct MobileLibraryPresentation: Equatable, Sendable {
    public let showsAddFirstItem: Bool
    public let showsAddItemToolbarButton: Bool
    public let concealsAnswers: Bool

    public init(itemCount: Int, concealsAnswers: Bool) {
        showsAddFirstItem = itemCount == 0
        showsAddItemToolbarButton = itemCount > 0
        self.concealsAnswers = concealsAnswers
    }

    public func title(for item: SavedItemSummary) -> String {
        item.title.isEmpty ? "Untitled Item" : item.title
    }

    /// The answer line, or nil while browsing conceals answers.
    public func subtitle(for item: SavedItemSummary) -> String? {
        guard !concealsAnswers, !item.subtitle.isEmpty else { return nil }
        return item.subtitle
    }
}

public enum WordCaptureLayout {
    /// Large text and short landscape screens scroll the header with the
    /// fields so content remains reachable above the Add button. Normal
    /// capture keeps the query and pair controls fixed.
    public static func scrollsHeader(isAccessibilitySize: Bool, isVerticallyCompact: Bool) -> Bool {
        isAccessibilitySize || isVerticallyCompact
    }
}

public enum StatisticsDeckActivityLayout: Equatable, Sendable {
    /// Charts and legend stack in one column.
    case stacked
    /// Charts sit side by side when they fit, with a tabular legend.
    case adaptive

    public init(isAccessibilitySize: Bool) {
        self = isAccessibilitySize ? .stacked : .adaptive
    }
}

/// What Home shows, in order. Home is a launch point for study; learning
/// time and card progress live in Statistics instead.
public struct MobileHomePresentation: Equatable, Sendable {
    public enum Element: String, CaseIterable, Sendable {
        /// The due-now card, identified as "mobileHome" because Home has no title.
        case dueNow = "mobileHome"
        case addFirstItem
        case trySampleDeck
        case firstStudyGuide
        /// All Decks, each top-level deck, and Unassigned.
        case scopes
    }

    public let elements: [Element]
    public let scopes: [DeckScope]

    public init(itemCount: Int, topLevelDeckIDs: [UUID]) {
        let first = MobileLibraryPresentation(itemCount: itemCount, concealsAnswers: true).showsAddFirstItem
        elements = [.dueNow] + (first ? [.addFirstItem, .trySampleDeck] : []) + [.firstStudyGuide, .scopes]
        scopes = [.allDecks] + topLevelDeckIDs.map { .deck($0) } + [.unassigned]
    }

    public var controlIdentifiers: [String] { elements.map(\.rawValue) }
}

/// Learning summaries that Statistics owns, and where each one appears.
public enum StatisticsScreenElement: String, CaseIterable, Sendable {
    /// Active study time, a row of the Overview totals.
    case learningTime = "Active time"
    /// Card progress by learning phase, a Memory chart.
    case cardProgress = "Card progress"

    public var title: String { rawValue }

    public var section: StatisticsSection {
        switch self {
        case .learningTime: .overview
        case .cardProgress: .memory
        }
    }

    /// The Overview totals that include learning time.
    public static let totalsIdentifier = "statisticsTotals"
}
