import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

/// Home and deck summaries read maturity from a projection that follows the
/// change journal. Writes outside the journal must keep it, and the kept
/// projection must equal a fresh computation.
@Suite struct MaturityProjectionRefreshTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func fixture() async throws -> (ItemStore, URL, [UUID]) {
        let root = TestTemporaryDirectory.url
            .appendingPathComponent("neoanki2-maturity-refresh-\(UUID().uuidString)", isDirectory: true)
        let url = root.appendingPathComponent("test.sqlite")
        let store = try ItemStore(databaseURL: url)
        try await store.bootstrap()
        let deck = Deck(name: "Deck")
        _ = try await store.createDeck(deck)
        var items: [UUID] = []
        for index in 0 ..< 6 {
            let saved = try await store.createItem(Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
                FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Prompt \(index)")),
                FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
            ], deckID: index.isMultiple(of: 2) ? deck.id : nil), now: start)
            items.append(saved.id)
        }
        // Spaced recalls make some cards mature; a lapse keeps one learning.
        let cards = try await store.database.cardIDsForMaturityTests()
        for (offset, card) in cards.enumerated() {
            for day in [0.0, 8, 20] {
                let rating: ReviewRating = offset == 1 && day == 20 ? .again : .good
                _ = try await store.submitReviewWithReceipt(cardID: card, rating: rating,
                                                            now: start.addingTimeInterval(day * 86_400 + Double(offset)))
            }
        }
        return (store, url, items)
    }

    /// A full rebuild on a scratch copy of the projection, leaving the
    /// connection's own projection and counters untouched.
    private func fresh(_ store: ItemStore) async throws -> [UUID?: MaturitySummary] {
        try await store.database.rebuiltMaturityTotalsForTests()
    }

    @Test func unjournaledWritesKeepTheProjection() async throws {
        let (store, url, _) = try await fixture()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let database = await store.database
        let initial = try await database.maturityTotals().directCounts
        let before = await database.maturityStatistics
        #expect(before.aggregateRebuilds == 1)
        #expect(initial == (try await fresh(store)))

        // Scheduler bookkeeping and maintenance metadata are not journaled.
        let card = try #require(try await database.cardIDsForMaturityTests().first)
        try await database.markSchedulerCohortsDirty(cardID: card, now: start.addingTimeInterval(30 * 86_400))
        try await database.execute("UPDATE scheduler_cohorts SET updated_at = updated_at + 1;")
        let kept = try await database.maturityTotals().directCounts
        let after = await database.maturityStatistics
        #expect(kept == initial)
        #expect(after.aggregateRebuilds == before.aggregateRebuilds)
        #expect(after.decodedReviews == before.decodedReviews)
    }

    @Test func journaledChangesAfterKeptTokensStillApply() async throws {
        let (store, url, items) = try await fixture()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let database = await store.database
        _ = try await database.maturityTotals()
        let card = try #require(try await database.cardIDsForMaturityTests().last)
        try await database.markSchedulerCohortsDirty(cardID: card, now: start)
        _ = try await database.maturityTotals()

        // A review, its undo, a forget (history origin), and an edit follow.
        let receipt = try await store.submitReviewWithReceipt(cardID: card, rating: .again,
                                                              now: start.addingTimeInterval(40 * 86_400))
        #expect(try await database.maturityTotals().directCounts == (try await fresh(store)))
        try await store.revertReview(reviewLogID: receipt.reviewLogID, now: start.addingTimeInterval(40 * 86_400 + 5))
        #expect(try await database.maturityTotals().directCounts == (try await fresh(store)))
        _ = try await store.forgetItems([items[0]], now: start.addingTimeInterval(41 * 86_400))
        #expect(try await database.maturityTotals().directCounts == (try await fresh(store)))
        let rebuilds = await database.maturityStatistics.aggregateRebuilds
        #expect(rebuilds == 1)
    }
}

extension SQLiteDatabase {
    fileprivate func rebuiltMaturityTotalsForTests() throws -> [UUID?: MaturitySummary] {
        let kept = (maturityProjection, maturityStatistics)
        defer { (maturityProjection, maturityStatistics) = kept }
        maturityProjection = MaturityProjection()
        return try maturityTotals().directCounts
    }

    fileprivate func cardIDsForMaturityTests() throws -> [UUID] {
        try query("SELECT id FROM cards ORDER BY id;")
            .compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) }
    }
}
