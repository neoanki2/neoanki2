import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

private func summary(due: Int = 0, learning: Int = 0, new: Int = 0, tomorrow: Int = 0) -> ScopeSummary {
    ScopeSummary(
        itemCount: 10, cardCount: 20, dueNow: due + learning + new, newCount: new + tomorrow,
        availableNewCount: new, newCardsTomorrowCount: tomorrow, dueLearningCount: learning,
        dueReviewCount: due, learningCount: learning, relearningCount: 0,
        reviewCount: due, leechCount: 0, nextDueAt: nil)
}

@Test func dueBreakdownNamesEachKindOfWorkInStudyOrder() {
    let breakdown = ScopeDueBreakdown(summary: summary(due: 16, learning: 2, new: 5))
    #expect(breakdown.line == "16 due · 2 learning · 5 new")
    #expect(breakdown.parts.map(\.kind) == [.due, .learning, .new])
    #expect(breakdown.newCardsTomorrowLine == nil)
}

@Test func dueBreakdownStaysQuietForASingleKind() {
    let breakdown = ScopeDueBreakdown(summary: summary(due: 7))
    #expect(breakdown.line == nil)
    #expect(breakdown.newCardsTomorrowLine == nil)
    let single = ScopeDueBreakdown(summary: summary(due: 1, tomorrow: 1))
    #expect(single.line == nil)
    #expect(single.newCardsTomorrowLine == "Up to 1 new card tomorrow.")
    let plural = ScopeDueBreakdown(summary: summary(due: 3, tomorrow: 15))
    #expect(plural.newCardsTomorrowLine == "Up to 15 new cards tomorrow.")
}

/// Reviews that fell due before today's rollover and after it are one pile
/// (the store counts both in `dueReviewCount`; see DailyNewCardLimitTests), so
/// the morning after an evening session reads "due", never "overdue".
@Test func dueBreakdownShowsEveryDueReviewInOneDuePart() {
    let breakdown = ScopeDueBreakdown(summary: summary(due: 3, learning: 1, new: 1))
    #expect(breakdown.parts.filter { $0.kind == .due }.map(\.count) == [3])
    #expect(breakdown.line == "3 due · 1 learning · 1 new")
    #expect(breakdown.line?.localizedCaseInsensitiveContains("overdue") == false)
}
