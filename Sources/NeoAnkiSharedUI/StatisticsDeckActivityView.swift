import Charts
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI

package struct StatisticsDeckActivityView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let deckColors: [Color] = [
        Color(hue: 0.62, saturation: 0.46, brightness: 0.79), // Cornflower
        Color(hue: 0.45, saturation: 0.47, brightness: 0.70), // Sea glass
        Color(hue: 0.07, saturation: 0.46, brightness: 0.83), // Apricot
        Color(hue: 0.75, saturation: 0.35, brightness: 0.76), // Orchid
        Color(hue: 0.14, saturation: 0.50, brightness: 0.78), // Honey
        Color(hue: 0.54, saturation: 0.42, brightness: 0.75), // Lagoon
        Color(hue: 0.94, saturation: 0.39, brightness: 0.79), // Rose
    ]

    private let title: LocalizedStringKey
    private let activity: [StatisticsDeckActivity]

    package init(_ title: LocalizedStringKey, activity: [StatisticsDeckActivity]) {
        self.title = title
        self.activity = activity
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.body.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if activity.isEmpty {
                Text("No study activity in this period.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if StatisticsDeckActivityLayout(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize) == .stacked {
                stackedPies
                stackedLegend
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 24) { pies }
                    stackedPies
                }
                legend
            }
        }
        .frame(maxWidth: 600, alignment: .leading)
    }

    private var stackedPies: some View {
        VStack(spacing: 16) { pies }
    }

    @ViewBuilder
    private var pies: some View {
        pie("Study time", empty: "No study time recorded", value: \.activeMilliseconds)
        pie("Cards reviewed", empty: "No cards reviewed", value: \.distinctCards)
    }

    private var legend: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            GridRow {
                Text("Top-level deck")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Study time").gridColumnAlignment(.trailing)
                Text("Cards").gridColumnAlignment(.trailing)
            }
            .foregroundStyle(.secondary)

            ForEach(Array(activity.enumerated()), id: \.element.id) { index, deck in
                GridRow {
                    deckLabel(deck, at: index)
                    Text(duration(deck.activeMilliseconds))
                        .fontWeight(.medium)
                        .accessibilityLabel(durationLabel(deck.activeMilliseconds))
                    Text(deck.distinctCards, format: .number)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(cardLabel(deck.distinctCards))
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.subheadline)
        .monospacedDigit()
    }

    private var stackedLegend: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(activity.enumerated()), id: \.element.id) { index, deck in
                VStack(alignment: .leading, spacing: 4) {
                    deckLabel(deck, at: index)
                    Text("\(duration(deck.activeMilliseconds)) of study")
                        .fontWeight(.medium)
                        .accessibilityLabel(durationLabel(deck.activeMilliseconds))
                    Text(cardLabel(deck.distinctCards))
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.subheadline)
        .monospacedDigit()
    }

    private func deckLabel(_ deck: StatisticsDeckActivity, at index: Int) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color(for: deck, at: index))
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(deck.name)
        }
    }

    private func pie<Value: BinaryInteger>(
        _ title: LocalizedStringKey, empty: LocalizedStringKey, value: KeyPath<StatisticsDeckActivity, Value>
    ) -> some View {
        let slices = activity.enumerated().filter { $0.element[keyPath: value] > 0 }
        return VStack(spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center)
            Group {
                if !slices.isEmpty {
                    Chart(slices, id: \.element.id) { index, deck in
                        SectorMark(angle: .value(title, Double(deck[keyPath: value])))
                            .foregroundStyle(color(for: deck, at: index))
                    }
                    // The shared legend exposes the same data as labeled text.
                    .accessibilityHidden(true)
                } else {
                    Text(empty)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(height: 136)
            .frame(minWidth: 120, maxWidth: .infinity)
        }
    }

    private func color(for deck: StatisticsDeckActivity, at index: Int) -> Color {
        switch deck.id {
        case .deck: Self.deckColors[index % Self.deckColors.count]
        case .unassigned: .gray
        case .unavailable: .secondary.opacity(0.55)
        }
    }

    private func cardLabel(_ count: Int) -> String {
        "\(count.formatted()) \(count == 1 ? "card" : "cards") reviewed"
    }

    private func duration(_ milliseconds: Int64) -> String {
        milliseconds > 0 && milliseconds < 1000 ? "<1s" : LearningTimeFormat.duration(milliseconds)
    }

    private func durationLabel(_ milliseconds: Int64) -> String {
        if milliseconds > 0 && milliseconds < 1000 { return "Less than one second of study" }
        return "\(LearningTimeFormat.accessibleDuration(milliseconds)) of study"
    }
}
