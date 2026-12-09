import Foundation

/// A resolved deck filter for aggregate queries. `DeckScope` describes what the
/// caller asked for; this describes the deck identifiers that request became
/// once descendants were expanded.
enum CardScope: Sendable, Equatable {
    case all
    /// The study queue excludes opted-out deck branches and includes unassigned cards.
    case allDecksStudy
    case unassigned
    case decks(Set<UUID>)
}

/// One item's cards, folded down to what a list row needs.
struct ItemCardState: Sendable, Equatable {
    var cardCount: Int = 0
    var dueAt: Date?
    var phase: Phase?
    var lapses: Int = 0
    var needsAttention = false
    var suspendedCardCount = 0

    var scheduleSummary: ItemScheduleSummary {
        ItemScheduleSummary(
            dueAt: dueAt,
            phase: phase,
            lapses: lapses,
            needsAttention: needsAttention,
            suspendedCardCount: suspendedCardCount
        )
    }
}

/// Raw card aggregates for one scope, read in a single pass.
struct CardScheduleTotals: Sendable, Equatable {
    var cardCount: Int = 0
    var dueNow: Int = 0
    var newCount: Int = 0
    var availableNewCount: Int = 0
    /// New cards the next study day would introduce, nonzero only when a
    /// daily limit has exhausted today's new-card allowance.
    var newCardsTomorrowCount: Int = 0
    /// Due-now partitions of `dueNow`. Review cards whose due date precedes
    /// the current study day are overdue; the rest became due today.
    var dueLearningCount: Int = 0
    var overdueReviewCount: Int = 0
    var dueTodayReviewCount: Int = 0
    var oldestOverdueAt: Date?
    var learningCount: Int = 0
    var relearningCount: Int = 0
    var reviewCount: Int = 0
    var leechCount: Int = 0
    var nextDueAt: Date?
}
