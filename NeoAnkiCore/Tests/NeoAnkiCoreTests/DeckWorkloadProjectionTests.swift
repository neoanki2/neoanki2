import Foundation
import Testing

@testable import NeoAnkiCore

private func workloadCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    return calendar
}

private let workloadNow = workloadCalendar().date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12))!

private func workloadSnapshot(newCards: Int, timedReviews: Int) -> (StatisticsSnapshot, Deck) {
    let deck = Deck(name: "Workload")
    let item = UUID()
    var source = StatisticsSource(
        events: [], segments: [], cards: [], decks: [deck], itemDecks: [item: deck.id], liveItems: [item],
        deletedItems: [], aliases: [], trackingStartedAt: workloadNow.addingTimeInterval(-90 * 86_400),
        rollover: 240, itemTypeNames: [:], templateNames: [:])
    source.cards = (0..<newCards).map { _ in
        StatisticsCard(
            card: Card(
                itemID: item, templateID: UUID(),
                skill: .init(input: .text, output: .text, operation: .recall), memory: .new(due: workloadNow),
                deckID: deck.id), itemTypeID: UUID(), interaction: "reveal", maintaining: false,
            parameters: .init(), newCardsPerDay: nil)
    }
    source.events = (0..<timedReviews).map { index in
        let date = workloadNow.addingTimeInterval(Double(-index - 1) * 3_600)
        let log = ReviewLog(
            cardID: UUID(), reviewedAt: date, rating: .good, elapsedDays: 2, scheduledDays: 2,
            phaseBefore: .review, durationMs: 12_000)
        return StatisticsEvent(
            id: "review:" + log.id.uuidString, kind: "review", occurredAt: date, cardID: log.cardID,
            itemID: item, log: log, memoryBefore: .init(due: date.addingTimeInterval(-3_600)))
    }
    let snapshot = StatisticsEngine.snapshot(
        source: source, query: .init(), now: workloadNow, calendar: workloadCalendar())
    return (snapshot, deck)
}

@Test func workloadPreviewSummarizesWeeksAndGrowsWithTheNewCardLimit() throws {
    let (snapshot, deck) = workloadSnapshot(newCards: 60, timedReviews: 10)
    func preview(_ limit: Int?) throws -> DeckWorkloadPreview {
        try DeckWorkloadProjection.project(
            snapshot: snapshot, decks: [deck], deckID: deck.id, newCardsPerDay: limit, rollover: 240,
            calendar: workloadCalendar())
    }
    let paused = try preview(0)
    #expect(paused.weeks.count == DeckWorkloadProjection.weekCount)
    #expect(paused.weeks.allSatisfy { $0.reviews == 0 })
    #expect(paused.unintroducedCards == 60)
    #expect(paused.secondsPerReview == 12)

    let slow = try preview(2)
    let fast = try preview(8)
    #expect(slow.weeks[0].reviews > 0)
    #expect(slow.weeks.allSatisfy { $0.reviewsLower <= $0.reviews && $0.reviews <= $0.reviewsUpper })
    #expect(try #require(fast.peakMinutes) > (slow.peakMinutes ?? 0))
    #expect(try preview(8) == fast)
    // The preview is read-only; the snapshot's cards stay new.
    #expect(snapshot.cards.allSatisfy { $0.card.memory.reps == 0 })
}

@Test func workloadSuggestionFitsTheDailyBudget() throws {
    let (snapshot, deck) = workloadSnapshot(newCards: 60, timedReviews: 10)
    func suggest(_ budget: Double) throws -> DeckWorkloadSuggestion {
        try DeckWorkloadProjection.suggestLimit(
            snapshot: snapshot, decks: [deck], deckID: deck.id, budgetMinutes: budget, rollover: 240,
            calendar: workloadCalendar())
    }
    func peak(_ limit: Int) throws -> Double {
        try #require(DeckWorkloadProjection.project(
            snapshot: snapshot, decks: [deck], deckID: deck.id, newCardsPerDay: limit, rollover: 240,
            calendar: workloadCalendar()).peakMinutes)
    }
    let unlimited = try peak(60)
    #expect(try suggest(unlimited + 1) == .limit(60, peakMinutes: unlimited))
    let budget = try peak(3)
    #expect(budget < unlimited)
    guard case let .limit(limit, fitted) = try suggest(budget) else { Issue.record("Expected a limit"); return }
    #expect(limit >= 3 && limit < 60)
    #expect(fitted <= budget)
    #expect(try peak(limit + 1) > budget)
}

@Test func workloadSuggestionNeedsTimingHistory() throws {
    let (snapshot, deck) = workloadSnapshot(newCards: 5, timedReviews: 0)
    #expect(try DeckWorkloadProjection.suggestLimit(
        snapshot: snapshot, decks: [deck], deckID: deck.id, budgetMinutes: 10, rollover: 240,
        calendar: workloadCalendar()) == .needsTimingHistory)
}
