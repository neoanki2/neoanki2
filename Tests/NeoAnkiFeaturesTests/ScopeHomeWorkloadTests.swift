import Foundation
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
