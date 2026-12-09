import Foundation

/// What one sidebar scope contains and what it owes the learner right now.
///
/// This is the pre-session view of scheduling: it answers "is there anything to
/// study, and if not, when" without loading any card content. Study itself never
/// shows these numbers.
public struct ScopeSummary: Sendable, Equatable {
    /// Items assigned within the scope, including descendant decks when the
    /// scope was resolved with them.
    public let itemCount: Int
    /// Every generated card in the scope, suspended ones included.
    public let cardCount: Int
    /// Cards whose due date has arrived and that are not suspended.
    public let dueNow: Int
    public let newCount: Int
    /// Due new cards that remain inside today's per-deck budgets.
    public let availableNewCount: Int
    /// New cards Study would introduce on the next study day under its daily
    /// limits. Nonzero only while those limits have used up today's allowance
    /// and eligible new cards remain; otherwise zero.
    public let newCardsTomorrowCount: Int
    /// Learning and relearning cards inside `dueNow`.
    public let dueLearningCount: Int
    /// Review cards inside `dueNow` whose due date precedes the current study
    /// day: the backlog a missed day leaves behind.
    public let overdueReviewCount: Int
    /// Review cards inside `dueNow` that became due during the current study day.
    public let dueTodayReviewCount: Int
    /// The earliest due date among overdue reviews, used to describe backlog age.
    public let oldestOverdueAt: Date?
    public let learningCount: Int
    public let relearningCount: Int
    public let reviewCount: Int
    public let maturity: MaturitySummary
    /// Cards lapsed at least `leechThreshold` times — the ones worth rewriting
    /// rather than drilling.
    public let leechCount: Int
    /// The earliest due date strictly after the reference time, when one exists.
    /// Nil means nothing is scheduled ahead: either the scope is empty or every
    /// card is already due.
    public let nextDueAt: Date?
    /// The next rollover, when a reached daily limit is what defers
    /// `newCardsTomorrowCount` new cards to it.
    public let nextNewCardsAt: Date?

    /// Lapse count at which a card is reported as a leech.
    public static let leechThreshold = 8

    public init(
        itemCount: Int,
        cardCount: Int,
        dueNow: Int,
        newCount: Int,
        availableNewCount: Int = 0,
        newCardsTomorrowCount: Int = 0,
        dueLearningCount: Int = 0,
        overdueReviewCount: Int = 0,
        dueTodayReviewCount: Int = 0,
        oldestOverdueAt: Date? = nil,
        learningCount: Int,
        relearningCount: Int,
        reviewCount: Int,
        leechCount: Int,
        nextDueAt: Date?,
        nextNewCardsAt: Date? = nil,
        maturity: MaturitySummary = .empty
    ) {
        self.itemCount = itemCount
        self.cardCount = cardCount
        self.dueNow = dueNow
        self.newCount = newCount
        self.availableNewCount = availableNewCount
        self.newCardsTomorrowCount = newCardsTomorrowCount
        self.dueLearningCount = dueLearningCount
        self.overdueReviewCount = overdueReviewCount
        self.dueTodayReviewCount = dueTodayReviewCount
        self.oldestOverdueAt = oldestOverdueAt
        self.learningCount = learningCount
        self.relearningCount = relearningCount
        self.reviewCount = reviewCount
        self.maturity = maturity
        self.leechCount = leechCount
        self.nextDueAt = nextDueAt
        self.nextNewCardsAt = nextNewCardsAt
    }

    public static let empty = ScopeSummary(
        itemCount: 0,
        cardCount: 0,
        dueNow: 0,
        newCount: 0,
        learningCount: 0,
        relearningCount: 0,
        reviewCount: 0,
        leechCount: 0,
        nextDueAt: nil
    )

    /// Relearning is a repair round of learning, so the two read as one bucket
    /// in a three-way breakdown.
    public var inLearningCount: Int { learningCount + relearningCount }

    public var hasItems: Bool { itemCount > 0 }
    public var hasBacklog: Bool { overdueReviewCount > 0 }
    public var hasDueCards: Bool { dueNow > 0 }

    public var nextStudyAt: Date? {
        switch (nextDueAt, nextNewCardsAt) {
        case let (scheduled?, newCards?): min(scheduled, newCards)
        case let (scheduled?, nil): scheduled
        case let (nil, newCards?): newCards
        case (nil, nil): nil
        }
    }
}
