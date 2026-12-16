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
