import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

private let rollover = StudyDay.defaultRolloverMinutes
private let dayStart = StudyDay.start(for: Date(timeIntervalSince1970: 1_900_000_000), rolloverMinutes: rollover)
/// Midday of the study day, well clear of rollover.
private let infiniteNow = dayStart.addingTimeInterval(10 * 3_600)
private let dayEnd = StudyDay.nextRollover(after: infiniteNow, rolloverMinutes: rollover)

private func infiniteStore() async throws -> ItemStore {
    let url = TestTemporaryDirectory.url.appendingPathComponent("infinite-\(UUID())/library.sqlite")
    let store = try ItemStore(databaseURL: url)
    try await store.bootstrap()
    return store
}

private func addCards(_ count: Int, to deck: Deck?, in store: ItemStore, prefix: String) async throws -> [UUID] {
    let type = try await store.defaultItemType()
    var ids: [UUID] = []
    for index in 0..<count {
        let item = Item(itemTypeID: type.id, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("\(prefix) \(index)")),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
        ], deckID: deck?.id)
        _ = try await store.createItem(item, now: infiniteNow.addingTimeInterval(Double(index - 100_000)))
        ids += try await store.database.fetchCards(for: item.id).map(\.id)
    }
    return ids
}

/// A review due `dueIn` from now that has waited `lateness` of its interval.
private func makeReview(_ cardID: UUID, in store: ItemStore, lateness: Double, dueIn: TimeInterval) async throws {
    let due = infiniteNow.addingTimeInterval(dueIn)
    try await store.testingScheduleReview(cardID: cardID, lastReview: due.addingTimeInterval(-dueIn / (1 - lateness)), due: due)
}

private func reviewID(_ step: InfiniteStudy.Step) -> UUID? {
    if case let .review(card) = step.next { return card.id }
    return nil
}

private func introductionID(_ step: InfiniteStudy.Step) -> UUID? {
    if case let .introduction(card) = step.next { return card.id }
    return nil
}

@Test func pullsForwardTheMostNearlyDueReviewsAfterTodayThenWaits() async throws {
    let store = try await infiniteStore()
    let deck = try await store.createDeck(Deck(name: "Reviews"))
    let cards = try await addCards(5, to: deck, in: store, prefix: "Card")
    let untilEnd = dayEnd.timeIntervalSince(infiniteNow)
    try await makeReview(cards[0], in: store, lateness: 0.91, dueIn: untilEnd + 3_600)
    try await makeReview(cards[1], in: store, lateness: 0.98, dueIn: untilEnd + 3 * 86_400)
    try await makeReview(cards[2], in: store, lateness: 0.85, dueIn: untilEnd + 86_400)
    // Due later today: it returns through the due queue, never pulled forward.
    try await makeReview(cards[3], in: store, lateness: 0.99, dueIn: untilEnd / 2)
    try await makeReview(cards[4], in: store, lateness: 0.99, dueIn: -60)
    let scope = DeckScope.deck(deck.id)

    let first = try await store.infiniteStudyStep(scope: scope, asOf: infiniteNow, afterIntroduction: false)
    #expect(reviewID(first) == cards[1])
    #expect(first.slots == 0)
    _ = try await store.submitReview(cardID: cards[1], rating: .good, now: infiniteNow)

    let second = try await store.infiniteStudyStep(scope: scope, asOf: infiniteNow, afterIntroduction: false)
    #expect(reviewID(second) == cards[0])
    #expect(second.slots == 1)
    _ = try await store.submitReview(cardID: cards[0], rating: .good, now: infiniteNow)

    // The 0.85 card reaches 0.9 after the later-today card comes due.
    let waiting = try await store.infiniteStudyStep(scope: scope, asOf: infiniteNow, afterIntroduction: false)
    #expect(waiting.next == .wait(until: infiniteNow.addingTimeInterval(untilEnd / 2)))
    #expect(waiting.slots == 2)
}

@Test func againAndAReviewThatStaysOnItsDayEarnNothing() async throws {
    let store = try await infiniteStore()
    let cards = try await addCards(2, to: nil, in: store, prefix: "Card")
    let untilEnd = dayEnd.timeIntervalSince(infiniteNow)
    try await makeReview(cards[0], in: store, lateness: 0.95, dueIn: untilEnd + 3_600)
    try await makeReview(cards[1], in: store, lateness: 0.95, dueIn: untilEnd + 7_200)
    _ = try await store.submitReview(cardID: cards[0], rating: .again, now: infiniteNow)
    #expect(try await store.database.infiniteStudySlots(asOf: infiniteNow) == 0)
    // Reverting a grade removes what it earned.
    let earning = try await store.submitReviewWithReceipt(cardID: cards[1], rating: .good, now: infiniteNow)
    #expect(try await store.database.infiniteStudySlots(asOf: infiniteNow) == 1)
    try await store.revertReview(reviewLogID: earning.reviewLogID, now: infiniteNow)
    #expect(try await store.database.infiniteStudySlots(asOf: infiniteNow) == 0)
}

@Test func threeClearedReviewsBuyOneIntroductionFromTheDeckFurthestBelowTodaysMix() async throws {
    let store = try await infiniteStore()
    let grammar = try await store.createDeck(Deck(name: "Grammar", newCardsPerDay: 2))
    let vocabulary = try await store.createDeck(Deck(name: "Vocabulary", newCardsPerDay: 1))
    let grammarNew = try await addCards(4, to: grammar, in: store, prefix: "Grammar")
    let vocabularyNew = try await addCards(3, to: vocabulary, in: store, prefix: "Vocabulary")
    let reviews = try await addCards(4, to: nil, in: store, prefix: "Review")
    let untilEnd = dayEnd.timeIntervalSince(infiniteNow)
    for card in reviews { try await makeReview(card, in: store, lateness: 0.95, dueIn: untilEnd + 86_400) }
    // Regular study used today's limits: 2 grammar cards and 1 vocabulary card.
    let earlier = infiniteNow.addingTimeInterval(-3_600)
    for card in grammarNew.prefix(2) + vocabularyNew.prefix(1) {
        _ = try await store.submitReview(cardID: card, rating: .good, now: earlier)
    }
    #expect(try await store.fetchDueCards(scope: .allDecks, asOf: infiniteNow).isEmpty)

    for card in reviews.prefix(3) { _ = try await store.submitReview(cardID: card, rating: .good, now: infiniteNow) }
    let step = try await store.infiniteStudyStep(scope: .allDecks, asOf: infiniteNow, afterIntroduction: false)
    #expect(step.slots == 3)
    let introduced = try #require(introductionID(step))
    #expect(introduced == grammarNew[2])
    // Introductions never come back to back.
    #expect(introductionID(try await store.infiniteStudyStep(
        scope: .allDecks, asOf: infiniteNow, afterIntroduction: true)) == nil)

    let spent = try await store.submitReviewWithReceipt(
        cardID: introduced, rating: .good, now: infiniteNow, extraStudyScope: .allDecks, extraStudySlotPrice: 3)
    #expect(try await store.database.infiniteStudySlots(asOf: infiniteNow) == 0)
    await #expect(throws: ExtraStudyCardUnavailable.self) {
        _ = try await store.submitReviewWithReceipt(
            cardID: vocabularyNew[1], rating: .good, now: infiniteNow,
            extraStudyScope: .allDecks, extraStudySlotPrice: 3)
    }
    _ = try await store.submitReview(cardID: reviews[3], rating: .good, now: infiniteNow)
    // Undo refunds the slots, and grammar is again furthest below its share.
    try await store.revertReview(reviewLogID: spent.reviewLogID, now: infiniteNow)
    let refunded = try await store.infiniteStudyStep(scope: .allDecks, asOf: infiniteNow, afterIntroduction: false)
    #expect(refunded.slots == 4)
    #expect(introductionID(refunded) == grammarNew[2])
}

@Test func dueReviewsForARunningSessionSkipNewCardsAndCardsAlreadyWaiting() async throws {
    let store = try await infiniteStore()
    let cards = try await addCards(3, to: nil, in: store, prefix: "Card")
    try await makeReview(cards[0], in: store, lateness: 0.5, dueIn: -600)
    try await makeReview(cards[1], in: store, lateness: 0.5, dueIn: -7_200)
    let due = try await store.fetchDueReviews(scope: .allDecks, asOf: infiniteNow, excluding: [cards[1]])
    #expect(due.map(\.id) == [cards[0]])
}

@Test func eachSpendPaysThePriceItRecordedSoDevicesWithDifferentSettingsAgree() async throws {
    let store = try await infiniteStore()
    let deck = try await store.createDeck(Deck(name: "Paused", newCardsPerDay: 0))
    let scope = DeckScope.deck(deck.id)
    let fresh = try await addCards(2, to: deck, in: store, prefix: "New")
    let reviews = try await addCards(5, to: nil, in: store, prefix: "Review")
    let untilEnd = dayEnd.timeIntervalSince(infiniteNow)
    for card in reviews { try await makeReview(card, in: store, lateness: 0.95, dueIn: untilEnd + 86_400) }
    for card in reviews.prefix(4) { _ = try await store.submitReview(cardID: card, rating: .good, now: infiniteNow) }

    // Four slots do not buy a card priced at five.
    let pricey = try await store.infiniteStudyStep(scope: scope, asOf: infiniteNow, afterIntroduction: false, price: 5)
    #expect(introductionID(pricey) == nil)
    await #expect(throws: ExtraStudyCardUnavailable.self) {
        _ = try await store.submitReviewWithReceipt(
            cardID: fresh[0], rating: .good, now: infiniteNow, extraStudyScope: scope, extraStudySlotPrice: 5)
    }
    // At two they do, and the spend records what it paid.
    let cheap = try await store.infiniteStudyStep(scope: scope, asOf: infiniteNow, afterIntroduction: false, price: 2)
    let spent = try await store.submitReviewWithReceipt(
        cardID: try #require(introductionID(cheap)), rating: .good, now: infiniteNow,
        extraStudyScope: scope, extraStudySlotPrice: 2)
    #expect(try await store.database.fetchReviewLog(id: spent.reviewLogID)?.extraStudySlotPrice == 2)
    // The recorded price stands whatever price is asked next.
    let after = try await store.infiniteStudyStep(scope: scope, asOf: infiniteNow, afterIntroduction: true, price: 7)
    #expect(after.slots == 2)
}

@Test func spendsSavedBeforeThePriceWasConfigurablePaidTheDefault() throws {
    let log = ReviewLog(cardID: UUID(), reviewedAt: infiniteNow, rating: .good, elapsedDays: 0, scheduledDays: 0,
                        phaseBefore: .new, durationMs: 0, extraStudySlotsSpent: 5)
    var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(log)) as? [String: Any])
    #expect(json["spendsExtraStudySlots"] as? Bool == true && json["extraStudySlotPrice"] as? Int == 5)
    #expect(try JSONDecoder().decode(ReviewLog.self, from: JSONEncoder().encode(log)).extraStudySlotsSpent == 5)
    json.removeValue(forKey: "extraStudySlotPrice")
    let legacy = try JSONDecoder().decode(ReviewLog.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(legacy.extraStudySlotsSpent == InfiniteStudy.defaultSlotsPerIntroduction)
    let plain = ReviewLog(cardID: UUID(), reviewedAt: infiniteNow, rating: .good, elapsedDays: 0, scheduledDays: 0,
                          phaseBefore: .review, durationMs: 0)
    let encoded = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any])
    #expect(encoded["spendsExtraStudySlots"] == nil && encoded["extraStudySlotPrice"] == nil)
}
