import Foundation

/// Practice cards in a study scope that cannot enter Study yet.
public struct PracticeIntroductionCounts: Equatable, Sendable {
    /// Available new cards held for a later slot by their item's practice allowance.
    public var waiting: Int
    /// Progression stages that require more practice.
    public var locked: Int

    public init(waiting: Int = 0, locked: Int = 0) {
        self.waiting = waiting
        self.locked = locked
    }
}

/// Why a card can or cannot enter Study now. When several apply, the first
/// in this order wins: locked, notNew, other (suspended, not due, out of
/// scope, unusable), the item allowance, deckLimit, availableNow.
public enum PracticeAdmissionReason: Equatable, Sendable {
    /// Eligible right now in the scope.
    case availableNow
    /// Held by the item allowance while earlier-ranked cards of the same item
    /// and setup are still waiting to fill it.
    case otherVariationsFirst
    /// Held by the item allowance because today's first grades used it.
    case itemAllowanceUsed
    /// Allowed by the item rule but not admitted by a deck or ancestor
    /// new-card limit.
    case deckLimit
    case locked
    /// Already introduced, or otherwise not a new card.
    case notNew
    /// Suspended, not due, out of scope, unusable, missing, or held by the
    /// shared family rule (including one-per-day progression setups).
    case other
}

public extension ItemStore {
    /// Admission reasons for `cardIDs` in `scope`, read in a bounded number of
    /// queries per batch; every requested card has an entry.
    func practiceAdmission(cardIDs: [UUID], scope: DeckScope, asOf now: Date = .now) async throws
        -> [UUID: PracticeAdmissionReason] {
        guard !cardIDs.isEmpty else { return [:] }
        let resolved = try await practiceCardScope(scope)
        let day = try await studyDayKey(asOf: now)
        return try await database.practiceAdmission(cardIDs: cardIDs, scope: resolved, asOf: now, studyDay: day)
    }

    private func practiceCardScope(_ scope: DeckScope) async throws -> CardScope {
        switch scope {
        case .allDecks: return .allDecksStudy
        case .unassigned: return .unassigned
        case let .deck(id, includeDescendants):
            guard includeDescendants else { return .decks([id]) }
            let tree = try await deckTreeSummaries()
            return .decks(DeckTree.descendantIDs(of: id, in: tree))
        }
    }

    /// Progression and introduction state of the Card Setup that generated
    /// `cardID`, derived from the item's current cards and valid reviews.
    /// Nil when that setup has neither progression nor a practice allowance.
    func practiceSetupState(forCardID cardID: UUID) async throws -> PracticeSetupState? {
        try await database.practiceSetupState(cardID: cardID)
    }

    /// One state per applicable Card Setup of the item, in setup order.
    func practiceSetupStates(itemID: UUID) async throws -> [PracticeSetupState] {
        try await database.practiceSetupStates(itemID: itemID)
    }

    /// Waiting and locked practice cards for deck home.
    ///
    /// `locked` counts unsuspended, usable progression stages in scope that
    /// require more practice. `waiting` counts unlocked new due cards of
    /// setups with a practice allowance that today's item allowance holds
    /// back; cards held only by the deck's daily limit are not included.
    func practiceIntroductionCounts(scope: DeckScope = .allDecks, asOf now: Date = .now) async throws -> PracticeIntroductionCounts {
        let resolved = try await practiceCardScope(scope)
        let counts = try await database.practiceIntroductionCounts(scope: resolved, asOf: now)
        return PracticeIntroductionCounts(waiting: counts.waiting, locked: counts.locked)
    }
}
