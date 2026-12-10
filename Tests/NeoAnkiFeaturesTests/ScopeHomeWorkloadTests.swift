import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

private let breakdownNow = Date(timeIntervalSince1970: 1_800_000_000)

private func summary(
    overdue: Int = 0, today: Int = 0, learning: Int = 0, new: Int = 0, tomorrow: Int = 0, oldest: Date? = nil
) -> ScopeSummary {
    ScopeSummary(
        itemCount: 10, cardCount: 20, dueNow: overdue + today + learning + new, newCount: new + tomorrow,
        availableNewCount: new, newCardsTomorrowCount: tomorrow, dueLearningCount: learning, overdueReviewCount: overdue,
        dueTodayReviewCount: today, oldestOverdueAt: oldest, learningCount: learning, relearningCount: 0,
        reviewCount: overdue + today, leechCount: 0, nextDueAt: nil)
}

@Test func dueBreakdownNamesEachKindOfWorkInStudyOrder() {
    let breakdown = ScopeDueBreakdown(
        summary: summary(overdue: 4, today: 12, learning: 2, new: 5,
                         oldest: breakdownNow.addingTimeInterval(-9.5 * 86_400)),
        asOf: breakdownNow)
    #expect(breakdown.line == "4 overdue · 12 due today · 2 learning · 5 new")
    #expect(breakdown.newCardsTomorrowLine == nil)
    #expect(breakdown.backlogLine == "Backlog: 4 reviews are overdue, the oldest by 9 days.")
}

@Test func dueBreakdownStaysQuietForASingleKindAndNoBacklog() {
    let breakdown = ScopeDueBreakdown(summary: summary(today: 7), asOf: breakdownNow)
    #expect(breakdown.line == nil)
    #expect(breakdown.newCardsTomorrowLine == nil)
    #expect(breakdown.backlogLine == nil)
    let single = ScopeDueBreakdown(
        summary: summary(overdue: 1, tomorrow: 1, oldest: breakdownNow.addingTimeInterval(-3_600)), asOf: breakdownNow)
    #expect(single.newCardsTomorrowLine == "Up to 1 new card tomorrow.")
    let plural = ScopeDueBreakdown(summary: summary(today: 3, tomorrow: 15), asOf: breakdownNow)
    #expect(plural.newCardsTomorrowLine == "Up to 15 new cards tomorrow.")
    #expect(single.backlogLine == "Backlog: 1 review is overdue, the oldest by 1 day.")
}

@Test @MainActor func workloadPreviewModelKeepsOnlyTheLatestLimit() async throws {
    let root = TestTemporaryDirectory.url.appendingPathComponent("workload-preview-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
    try await library.bootstrap()
    let deck = try await library.createDeck(Deck(name: "Preview"))
    for index in 1...3 {
        _ = try await library.createItem(Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Question \(index)")),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
        ], deckID: deck.id), asOf: breakdownNow)
    }
    let model = DeckWorkloadPreviewModel(
        statistics: library, deckID: deck.id, debounce: .zero, clock: { breakdownNow })
    model.update(limit: 2)
    model.update(limit: 0)
    await model.settle()
    let preview = try #require(model.preview)
    #expect(preview.newCardsPerDay == 0)
    #expect(preview.weeks.count == DeckWorkloadProjection.weekCount)
    #expect(preview.weeks.allSatisfy { $0.reviews == 0 })
    #expect(preview.unintroducedCards == 3)
    #expect(!model.isProjecting)

    model.update(limit: nil)
    await model.settle()
    #expect(model.preview?.newCardsPerDay == nil)
    #expect((model.preview?.peakReviews ?? 0) > 0)
    model.suggestLimit()
    await model.settle()
    #expect(model.suggestion == .needsTimingHistory)
    // Library schedules are never touched by the preview.
    #expect(try await library.dueCount(scope: .deck(deck.id), asOf: breakdownNow) == 3)
}

@Test @MainActor func workloadPreviewStartsAtOnceAndDebouncesOnlyLaterEdits() async throws {
    let root = TestTemporaryDirectory.url.appendingPathComponent("workload-debounce-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
    try await library.bootstrap()
    let deck = try await library.createDeck(Deck(name: "Preview"))
    _ = try await library.createItem(Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Question")),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
    ], deckID: deck.id), asOf: breakdownNow)
    // An hour-long debounce would never settle if it delayed the first projection.
    let model = DeckWorkloadPreviewModel(
        statistics: library, deckID: deck.id, debounce: .seconds(3_600), clock: { breakdownNow })
    model.update(limit: 4)
    await model.settle()
    #expect(model.preview?.newCardsPerDay == 4)
    #expect(!model.isProjecting)

    // A later edit waits out the debounce while the previous preview stays visible.
    model.update(limit: 7)
    #expect(model.isProjecting)
    #expect(model.preview?.newCardsPerDay == 4)
    model.cancel()
    #expect(!model.isProjecting)
    #expect(model.preview?.newCardsPerDay == 4)
}
