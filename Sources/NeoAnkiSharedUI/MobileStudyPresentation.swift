import CoreGraphics
import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures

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

/// The study controls the footer shows for the session's current state.
public enum StudyFooterControls: Equatable, Sendable {
    case none
    case savingSubmission
    case audioSubmission
    case savingReview
    case grades([StudyGradeChoice])
    case practiceRecording
    case primaryAction(String)
}

/// Titles, toolbar, footer, and completion actions of an iOS study session.
@MainActor
public struct StudySessionChrome {
    public let navigationTitle: String
    public let completionTitle: String
    /// "End" closes an unfinished session; a completed one offers Done instead.
    public let showsEndButton: Bool
    /// Undo and the More menu (Skip, Read Full Card, Edit Current Item).
    public let showsCardToolbar: Bool
    public let offersExtraStudy: Bool
    public let offersUndoLastGrade: Bool
    public let footer: StudyFooterControls
    /// A fit-to-area prompt scales to the stage until the answer is revealed.
    public let fitsPrompt: Bool
    /// Structured exercises keep their own Check controls until checked.
    public let showsFooter: Bool

    public init(session: StudyFeatureModel, gradingMode: StudyGradingMode) {
        let card = session.currentCard
        if session.currentLesson != nil {
            navigationTitle = "Lesson"
        } else if card == nil {
            navigationTitle = session.title
        } else {
            let remaining = "\(session.remainingCount) left"
            navigationTitle = session.isExtraStudy ? "Extra Study · \(remaining)" : remaining
        }
        completionTitle = session.isExtraStudy ? "Extra Session Complete" : "Session Complete"
        showsEndButton = !session.isComplete
        showsCardToolbar = card != nil && !session.isLoading
        if case .deck = session.sessionScope { offersExtraStudy = !session.isExtraStudy } else { offersExtraStudy = false }
        offersUndoLastGrade = session.pendingGradeUndo != nil
        fitsPrompt = card?.template.fitStudyArea == true && !session.isAnswerRevealed
        showsFooter = card?.standaloneStudyExercise == nil || session.isAnswerRevealed

        if let card, card.response == .audioSubmission {
            footer = session.isCompletingSubmission ? .savingSubmission : .audioSubmission
        } else if session.isAnswerRevealed {
            footer = session.isGrading ? .savingReview : .grades(gradingMode.choices)
        } else if card?.response == .record {
            footer = .practiceRecording
        } else if card?.standaloneStudyExercise == nil {
            footer = .primaryAction(Self.primaryActionTitle(for: card?.response))
        } else {
            footer = .none
        }
    }

    public static func primaryActionTitle(for response: ResponseMode?) -> String {
        switch response {
        case .type: "Check Answer"
        case .choose: "Check Choice"
        case .arrange: "Check Order"
        case .audioSubmission: "Save & Complete"
        default: "Show Answer"
        }
    }
}

/// Column count for the grade buttons, measured from the actual labels.
public enum StudyGradeGrid {
    /// Space each button adds around its label: 16-point insets on both sides
    /// plus the 8-point grid gap.
    public static let buttonChrome: CGFloat = 40

    public static func columnCount(
        choiceCount: Int, widestLabelWidth: CGFloat, footerWidth: CGFloat, isAccessibilitySize: Bool
    ) -> Int {
        // Preserve whole words at the user's text size, even on a 375-point
        // phone. Wider accessibility layouts keep the familiar two rows.
        let capacity = max(1, Int((footerWidth + 8) / (widestLabelWidth + buttonChrome)))
        let preferred = isAccessibilitySize ? min(2, choiceCount) : choiceCount
        if preferred > 2, capacity < preferred { return capacity >= 2 ? 2 : 1 }
        return min(preferred, capacity)
    }
}

/// Practice-recording footer actions before the answer is revealed.
public enum PracticeRecordingActions: Equatable, Sendable {
    case requestingPermission
    case stop
    case compare
    /// Record Answer, with Reveal & Self-Grade as the no-recording path.
    case recordOrReveal

    public init(isRequestingPermission: Bool, isRecording: Bool, hasRecording: Bool) {
        if isRequestingPermission { self = .requestingPermission }
        else if isRecording { self = .stop }
        else if hasRecording { self = .compare }
        else { self = .recordOrReveal }
    }

    public var titles: [String] {
        switch self {
        case .requestingPermission: []
        case .stop: ["Stop Recording"]
        case .compare: ["Compare Recording"]
        case .recordOrReveal: ["Record Answer", "Reveal & Self-Grade"]
        }
    }
}

public enum StudyRecordingPermission {
    public static func deniedMessage(persistentSubmission: Bool) -> String {
        persistentSubmission
            ? "Microphone access was denied. Allow it in Settings to record this response."
            : "Microphone access was denied. You can reveal and self-grade without recording."
    }
}

/// The number typed into the extra-study picker.
public struct ExtraStudyBatchCount: Equatable, Sendable {
    public let available: Int
    public var text: String
    private static let inputFormat = IntegerFormatStyle<Int>.number.grouping(.never)

    public init(available: Int) {
        self.available = available
        text = min(5, available).formatted(Self.inputFormat)
    }

    public var count: Int? {
        let digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !digits.isEmpty,
              digits.unicodeScalars.allSatisfy({ $0.properties.generalCategory == .decimalNumber }) else { return nil }
        return try? Self.inputFormat.parseStrategy.parse(digits)
    }

    /// Start is enabled only for a count between one and the available cards.
    public var validCount: Int? {
        guard let count, count >= 1, count <= available else { return nil }
        return count
    }

    public var stepperValue: Int {
        get { min(max(count ?? 1, 1), max(available, 1)) }
        set { text = newValue.formatted(Self.inputFormat) }
    }

    public static func isOffered(available: Int, regularStudyReady: Bool) -> Bool {
        available > 0 && !regularStudyReady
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
