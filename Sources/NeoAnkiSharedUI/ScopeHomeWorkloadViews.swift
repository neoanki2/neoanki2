import Charts
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI

/// The parts of the due headline, plus the new cards tomorrow brings once a
/// daily limit has used up today's allowance.
/// Scope home only: the study stage never shows scheduling numbers.
package struct ScopeDueBreakdownView: View {
    private let breakdown: ScopeDueBreakdown

    package init(summary: ScopeSummary, asOf now: Date = .now) {
        breakdown = ScopeDueBreakdown(summary: summary, asOf: now)
    }

    package var body: some View {
        if breakdown.line != nil || breakdown.newCardsTomorrowLine != nil {
            VStack(alignment: .leading, spacing: 4) {
                if let line = breakdown.line {
                    Text(line)
                        .monospacedDigit()
                        .accessibilityIdentifier("scopeHomeDueBreakdown")
                }
                if let tomorrow = breakdown.newCardsTomorrowLine {
                    Text(tomorrow)
                        .monospacedDigit()
                        .accessibilityIdentifier("scopeHomeNewCardsTomorrow")
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        }
    }
}

/// Overdue reviews and the age of the oldest one, with a route to the
/// Statistics backlog chart.
package struct ScopeBacklogLine: View {
    private let breakdown: ScopeDueBreakdown
    private let onOpenBacklog: (() -> Void)?

    package init(summary: ScopeSummary, asOf now: Date = .now, onOpenBacklog: (() -> Void)?) {
        breakdown = ScopeDueBreakdown(summary: summary, asOf: now)
        self.onOpenBacklog = onOpenBacklog
    }

    package var body: some View {
        if let line = breakdown.backlogLine {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    text(line)
                    Spacer(minLength: 8)
                    button
                }
                VStack(alignment: .leading, spacing: 8) {
                    text(line)
                    button
                }
            }
            .accessibilityIdentifier("scopeHomeBacklog")
        } else {
            Text("No overdue reviews. Counts change as you study.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("scopeHomeNoBacklog")
        }
    }

    private func text(_ line: String) -> some View {
        Text(line)
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var button: some View {
        if let onOpenBacklog {
            Button("View Backlog", action: onOpenBacklog)
                .font(.caption)
                .accessibilityHint("Opens the overdue backlog chart in Statistics")
                .accessibilityIdentifier("scopeHomeViewBacklog")
        }
    }
}

/// Seven neutral bars: today (including overdue work) and the next six study
/// days' currently scheduled cards. Scheduling evidence, not a simulation.
package struct ScopeUpcomingChart: View {
    private let days: [ScopeHomeUpcoming.Day]
    private let height: CGFloat

    package init(days: [ScopeHomeUpcoming.Day], height: CGFloat = 160) {
        self.days = days
        self.height = height
    }

    package var body: some View {
        Chart(days) { day in
            BarMark(
                x: .value("Day", day.isToday ? "Today" : day.date.formatted(.dateTime.weekday(.abbreviated))),
                y: .value("Scheduled cards", day.count),
                width: .ratio(0.55)
            )
            .foregroundStyle(.secondary.opacity(0.55))
            .cornerRadius(3)
            .annotation(position: .top, spacing: 8) {
                Text(day.count, format: .number.notation(.compactName))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .accessibilityLabel(day.date.formatted(date: .complete, time: .omitted))
            .accessibilityValue("\(day.count) scheduled cards")
        }
        .chartYAxis(.hidden)
        .chartXAxis { AxisMarks { _ in AxisValueLabel() } }
        .chartYScale(domain: 0...Double(max(1, days.map(\.count).max() ?? 0)) * 1.3)
        .frame(height: height)
        .accessibilityLabel("Scheduled cards today and over the next six study days")
        .accessibilityIdentifier("scopeHomeUpcomingChart")
    }
}

/// Position in an ordered course and the new material it has introduced.
/// Kept apart from card counts: reading a lesson is not remembering a card.
package struct CourseProgressView: View {
    private let progress: CourseProgress

    package init(progress: CourseProgress) { self.progress = progress }

    package var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Course progress")
                .font(.body.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(positionText)
                .font(.subheadline)
            Text("\(progress.lessonsRead) of \(progress.lessonCount) lessons read · "
                 + "\(progress.introducedCards) of \(progress.courseCards) course cards introduced")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("scopeHomeCourseProgress")
    }

    private var positionText: String {
        guard let next = progress.nextLesson else { return "Every lesson is read." }
        let place = "Unit \(next.unit), lesson \(next.lesson)"
        return progress.isLessonReady ? "\(place) is ready to read." : "\(place) is next, after today's new cards."
    }
}

/// Deck Settings' projection of the coming weeks for the limit being edited.
package struct DeckWorkloadPreviewSection: View {
    @Bindable private var model: DeckWorkloadPreviewModel
    private let limit: Int?
    private let onApply: (Int) -> Void

    package init(model: DeckWorkloadPreviewModel, limit: Int?, onApply: @escaping (Int) -> Void) {
        self.model = model
        self.limit = limit
        self.onApply = onApply
    }

    package var body: some View {
        Section {
            if let preview = model.preview {
                ForEach(preview.weeks) { week in
                    LabeledContent(week.index == 0 ? "This week" : "Week \(week.index + 1)") {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("\(Self.whole(week.reviews)) reviews/day (\(Self.whole(week.reviewsLower))–\(Self.whole(week.reviewsUpper)))")
                            if let minutes = week.minutes, let lower = week.minutesLower, let upper = week.minutesUpper {
                                Text("\(Self.whole(minutes)) min/day (\(Self.whole(lower))–\(Self.whole(upper)))")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .monospacedDigit()
                    }
                    .accessibilityIdentifier("deckWorkloadWeek\(week.index)")
                }
                if preview.secondsPerReview == nil {
                    Text("Time estimates appear after you have some timed reviews in this deck.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if model.isProjecting { ProgressView().accessibilityLabel("Updating workload preview") }
            } else if let message = model.message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView("Projecting workload…")
            }
            Stepper("Daily time budget: \(model.budgetMinutes) min", value: $model.budgetMinutes, in: 5...240, step: 5)
                .monospacedDigit()
                .accessibilityIdentifier("deckWorkloadBudget")
            HStack {
                Button("Suggest a Limit") { model.suggestLimit() }
                    .disabled(model.isSuggesting)
                    .accessibilityIdentifier("deckWorkloadSuggest")
                if model.isSuggesting { ProgressView().controlSize(.small) }
            }
            if let suggestion = model.suggestion { suggestionView(suggestion) }
        } header: {
            Text("Projected Workload")
        } footer: {
            Text("A simulation of the next four weeks from current due dates and your review history. The median is shown with the typical range. Reviews are never limited; only the pace of new cards changes. Nothing is saved until you choose Save.")
        }
        .onChange(of: limit, initial: true) { _, value in model.update(limit: value) }
        .onDisappear { model.cancel() }
    }

    @ViewBuilder
    private func suggestionView(_ suggestion: DeckWorkloadSuggestion) -> some View {
        switch suggestion {
        case let .limit(value, peak):
            HStack {
                Text("About \(value) new cards a day keeps the busiest week near \(Self.whole(peak)) min/day.")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if value != limit {
                    Button("Use \(value)") { onApply(value) }
                        .accessibilityIdentifier("deckWorkloadApplySuggestion")
                }
            }
            .accessibilityIdentifier("deckWorkloadSuggestion")
        case let .reviewsExceedBudget(peak):
            Text("Scheduled reviews alone need about \(Self.whole(peak)) min/day. Pausing new cards for a while lets the backlog settle.")
                .font(.subheadline)
                .accessibilityIdentifier("deckWorkloadSuggestion")
        case .needsTimingHistory:
            Text("A suggestion needs some timed reviews in this deck first.")
                .font(.subheadline).foregroundStyle(.secondary)
                .accessibilityIdentifier("deckWorkloadSuggestion")
        }
    }

    private static func whole(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)))
    }
}
