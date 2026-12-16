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

public extension ItemStore {
    /// Progression and introduction state of the Card Setup that generated
    /// `cardID`, derived from the item's current cards and valid reviews.
    /// Nil when that setup has neither progression nor a practice allowance.
    func practiceSetupState(forCardID cardID: UUID) async throws -> PracticeSetupState? {
        // Implemented by the scheduler work; see PracticeProgression.evaluate.
        nil
    }

    /// One state per applicable Card Setup of the item, in setup order.
    func practiceSetupStates(itemID: UUID) async throws -> [PracticeSetupState] {
        []
    }

    /// Waiting and locked practice cards for deck home.
    func practiceIntroductionCounts(scope: DeckScope = .allDecks, asOf now: Date = .now) async throws -> PracticeIntroductionCounts {
        PracticeIntroductionCounts()
    }
}
