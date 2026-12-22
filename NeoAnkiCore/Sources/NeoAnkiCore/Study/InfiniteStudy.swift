import Foundation

/// Rules and results of Infinite Study's Extra Study layer, which runs once a
/// scope has no due cards and no regular new cards left.
public enum InfiniteStudy {
    /// Earned slots that one extra introduction costs unless the learner
    /// chooses another price in Settings.
    public static let defaultSlotsPerIntroduction = 3
    public static let slotPriceRange = 1...10
    /// The share of its interval a review must have waited before it is pulled forward.
    public static let pullForwardMinimum = 0.9

    public enum Next<Card: Sendable & Equatable>: Sendable, Equatable {
        /// A review due after today, pulled forward.
        case review(Card)
        /// A new card paid for with earned slots.
        case introduction(Card)
        /// Nothing can be shown before this time.
        case wait(until: Date)
    }

    public struct Step: Sendable, Equatable {
        public let next: Next<DueCard>
        /// Slots earned today and not yet spent, across the whole library.
        public let slots: Int

        public init(next: Next<DueCard>, slots: Int) {
            self.next = next
            self.slots = slots
        }
    }
}

extension ItemStore {
    /// The next Extra Study card for a scope whose regular queue is empty.
    /// `afterIntroduction` keeps extra introductions from coming back to back;
    /// an introduction needs at least `price` slots.
    public func infiniteStudyStep(
        scope: DeckScope, asOf now: Date, afterIntroduction: Bool,
        price: Int = InfiniteStudy.defaultSlotsPerIntroduction
    ) async throws -> InfiniteStudy.Step {
        let (next, slots) = try await database.infiniteStudyNext(
            scope: scope, asOf: now, afterIntroduction: afterIntroduction, price: price)
        func hydrated(_ card: Card) async throws -> DueCard? { try await hydrateDueCards([card]).first }
        switch next {
        case let .review(card):
            if let card = try await hydrated(card) { return .init(next: .review(card), slots: slots) }
        case let .introduction(card):
            if let card = try await hydrated(card) { return .init(next: .introduction(card), slots: slots) }
        case let .wait(until):
            return .init(next: .wait(until: until), slots: slots)
        }
        // A card that cannot be shown is retried later rather than immediately.
        return .init(next: .wait(until: now.addingTimeInterval(60)), slots: slots)
    }
}
