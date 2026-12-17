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

    package init(summary: ScopeSummary) {
        breakdown = ScopeDueBreakdown(summary: summary)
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

/// Seven neutral bars: today (including everything already due) and the next six study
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
