import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

// The cold maturity aggregate used to decode every review log in full and let
// SQLite sort all log blobs. It now decodes only the fields maturity reads and
// orders each card's reviews in memory. The result must match evaluating each
// card from its fully decoded active review history.

@Test func coldMaturityTotalsMatchPerCardEvaluationFromFullReviewLogs() async throws {
    let directory = TestTemporaryDirectory.url.appendingPathComponent("maturity-equivalence-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("library.sqlite")
    let store = try ItemStore(databaseURL: url)
    try await store.bootstrap()
    let deck = try await store.createDeck(Deck(name: "Spaced"))
    let rows = (0..<36).map { ["Front": "Question \($0)", "Back": "Answer \($0)"] }
    let data = try JSONSerialization.data(withJSONObject: ["itemType": "Basic", "rows": rows])
    _ = try await store.importItemSummaries(from: data, adapter: JSONImportAdapter(), destinationDeckID: deck.id)
    let cards = try await store.cards()
    var now = Date(timeIntervalSince1970: 1_900_000_000)
    // Several cards reach long spaced recalls (maintaining), some lapse, some
    // stay new, and one is suspended.
    for round in 0..<9 {
        for (index, card) in cards.enumerated() where index % 4 != 3 {
            let rating: ReviewRating = (index + round) % 7 == 0 ? .again : (index % 5 == 0 ? .hard : .good)
            _ = try? await store.submitReview(cardID: card.id, rating: rating, now: now)
        }
        now = now.addingTimeInterval(Double(round + 1) * 12 * 86_400)
    }
    _ = try await store.setCardSuspended(id: cards[1].id, isSuspended: true)

    // A new connection starts with an empty projection, as at launch.
    let reopened = try ItemStore(databaseURL: url)
    try await reopened.bootstrap()
    let statuses = try await reopened.cardMaturityStatuses(ids: cards.map(\.id))
    let summary = try await reopened.scopeSummary()
    #expect(await reopened.maturityReadStatistics().aggregateRebuilds == 1)

    var expected: [UUID: CardMaturityStatus] = [:]
    for card in try await reopened.cards() {
        let logs = try await reopened.database.fetchActiveReviewLogs(cardID: card.id)
        expected[card.id] = CardMaturityStatus.evaluate(card: card, reviews: logs)
    }
    #expect(statuses == expected)
    #expect(Set(expected.values).isSuperset(of: [.maintaining, .learning, .notStarted, .inactive]))
    let active = expected.values.filter { $0 != .inactive }
    #expect(summary.maturity.activeCardCount == active.count)
    #expect(summary.maturity.maintainingCardCount == active.filter { $0 == .maintaining }.count)
    #expect(summary.maturity.notStartedCardCount == active.filter { $0 == .notStarted }.count)
}

// Launch shows Home from a projection that reads no maturity evidence, then
// fills maturity in. The launch read must not decode reviews, must say that
// maturity is missing, and must otherwise agree with the full read.
@Test func launchHomeProjectionSkipsMaturityAndAgreesWithTheFullRead() async throws {
    let directory = TestTemporaryDirectory.url.appendingPathComponent("maturity-launch-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("library.sqlite")
    let store = try ItemStore(databaseURL: url)
    try await store.bootstrap()
    let deck = try await store.createDeck(Deck(name: "Launch"))
    let rows = (0..<8).map { ["Front": "Question \($0)", "Back": "Answer \($0)"] }
    let data = try JSONSerialization.data(withJSONObject: ["itemType": "Basic", "rows": rows])
    _ = try await store.importItemSummaries(from: data, adapter: JSONImportAdapter(), destinationDeckID: deck.id)
    let now = Date(timeIntervalSince1970: 1_900_000_000)
    for card in try await store.cards().prefix(3) { try await store.submitReview(cardID: card.id, rating: .good, now: now) }

    let reopened = try ItemStore(databaseURL: url)
    try await reopened.bootstrap()
    let later = now.addingTimeInterval(60)
    let initial = try await reopened.coldLibraryHomeSnapshot(asOf: later, includingMaturity: false)
    #expect(await reopened.maturityReadStatistics().decodedReviews == 0)
    #expect(await reopened.maturityReadStatistics().aggregateRebuilds == 0)
    #expect(initial.lacksMaturity)

    let full = try await reopened.coldLibraryHomeSnapshot(asOf: later)
    #expect(await reopened.maturityReadStatistics().aggregateRebuilds == 1)
    #expect(!full.lacksMaturity)
    for (partial, complete) in [(initial.allDecksSummary, full.allDecksSummary),
                                (initial.selectedScopeSummary, full.selectedScopeSummary)] {
        #expect(partial.cardCount == complete.cardCount && partial.dueNow == complete.dueNow)
        #expect(partial.newCount == complete.newCount && partial.reviewCount == complete.reviewCount)
        #expect(partial.inLearningCount == complete.inLearningCount && partial.itemCount == complete.itemCount)
    }
    #expect(initial.deckSummaries.map(\.dueCount) == full.deckSummaries.map(\.dueCount))
    #expect(initial.deckSummaries.map(\.itemCount) == full.deckSummaries.map(\.itemCount))

    // An empty library has nothing to fill in.
    let empty = try ItemStore(databaseURL: directory.appendingPathComponent("empty.sqlite"))
    try await empty.bootstrap()
    #expect(!(try await empty.coldLibraryHomeSnapshot(includingMaturity: false)).lacksMaturity)
}
