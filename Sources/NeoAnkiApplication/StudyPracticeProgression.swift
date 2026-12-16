import Foundation
import NeoAnkiCore

/// Progression state for Study, item detail, and scope home.
public protocol LibraryPracticeProgressionReading: Sendable {
    /// The state of the Card Setup that generated `cardID`; nil when it has
    /// neither progression nor a practice allowance.
    func practiceSetupState(forCardID cardID: UUID) async throws -> PracticeSetupState?
    /// One state per applicable Card Setup of the item, in setup order.
    func practiceSetupStates(itemID: UUID) async throws -> [PracticeSetupState]
    /// Waiting and locked practice cards in a scope, for deck home.
    func practiceIntroductionCounts(scope: DeckScope, asOf: Date) async throws -> PracticeIntroductionCounts
    /// The scheduler's reason each card can or cannot enter Study in `scope`
    /// now; every requested card has an entry. `availableNow` matches
    /// `LibraryStudying.isNewStudyCardEligible`.
    func practiceAdmission(cardIDs: [UUID], scope: DeckScope,
                           asOf: Date) async throws -> [UUID: PracticeAdmissionReason]
}

public extension LibraryPracticeProgressionReading {
    func practiceIntroductionCounts(scope: DeckScope = .allDecks) async throws -> PracticeIntroductionCounts {
        try await practiceIntroductionCounts(scope: scope, asOf: .now)
    }
}

extension SQLiteLibraryRepository: LibraryPracticeProgressionReading {
    public func practiceSetupState(forCardID cardID: UUID) async throws -> PracticeSetupState? {
        try await store.practiceSetupState(forCardID: cardID)
    }

    public func practiceSetupStates(itemID: UUID) async throws -> [PracticeSetupState] {
        try await store.practiceSetupStates(itemID: itemID)
    }

    public func practiceIntroductionCounts(scope: DeckScope, asOf now: Date) async throws -> PracticeIntroductionCounts {
        try await store.practiceIntroductionCounts(scope: scope, asOf: now)
    }

    public func practiceAdmission(cardIDs: [UUID], scope: DeckScope,
                                  asOf now: Date) async throws -> [UUID: PracticeAdmissionReason] {
        try await store.practiceAdmission(cardIDs: cardIDs, scope: scope, asOf: now)
    }
}
