import Foundation
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI

/// Scope-home entry point for Infinite Study on both platforms.
public struct InfiniteStudyButton: View {
    private let action: () -> Void

    public init(action: @escaping () -> Void) {
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: "infinity")
                .foregroundStyle(.secondary)
#if os(iOS)
                .font(.body.weight(.medium))
                .padding(6)
                .frame(minWidth: 30, minHeight: 30)
                .background(.primary.opacity(0.06), in: .rect(cornerRadius: 8))
                .neoAnkiTouchTarget()
#endif
        }
#if os(iOS)
        .buttonStyle(.plain)
#else
        .buttonStyle(.bordered)
        .controlSize(.large)
        .help("Infinite Study")
#endif
        .accessibilityLabel("Infinite Study")
        .accessibilityIdentifier("infiniteStudy")
    }
}

package struct InfiniteStudyProgressHeader: View {
    @Environment(\.colorScheme) private var colorScheme
    private let state: StudySessionPresentation.InfiniteStudyHeader

    package init(state: StudySessionPresentation.InfiniteStudyHeader) {
        self.state = state
    }

    private var earnedStars: Int? {
        if case let .stars(earned, _) = state { return earned }
        return nil
    }

    private var total: Int {
        if case let .stars(_, total) = state { return total }
        return InfiniteStudy.defaultSlotsPerIntroduction
    }

    private var earnedColor: Color {
        colorScheme == .dark
            ? Color(red: 0.96, green: 0.75, blue: 0.40)
            : Color(red: 0.60, green: 0.37, blue: 0.03)
    }

    package var body: some View {
        let earned = earnedStars

        ZStack {
            HStack(spacing: total > 5 ? 4 : 8) {
                ForEach(0..<total, id: \.self) { position in
                    let isEarned = position < (earned ?? 0)
                    Image(systemName: isEarned ? "star.fill" : "star")
                        .foregroundStyle(isEarned ? earnedColor : Color.secondary)
                }
            }
            .font(.title3)
            .opacity(earned == nil ? 0 : 1)

            Text("New card")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.tint.opacity(0.12), in: .rect(cornerRadius: 5))
                .opacity(earned == nil ? 1 : 0)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(earned.map { Text("\($0) of \(total) stars toward a new card") } ?? Text("New card"))
        .accessibilityIdentifier("infiniteStudyProgress")
    }
}

/// Shown while Infinite Study has nothing to show before `until`. The next
/// card appears on its own; Leave returns to the scope home.
public struct InfiniteStudyWaitingView: View {
    private let until: Date
    private let onLeave: () -> Void

    public init(until: Date, onLeave: @escaping () -> Void) {
        self.until = until
        self.onLeave = onLeave
    }

    public var body: some View {
        ContentUnavailableView {
            Label("Waiting for the Next Card", systemImage: "hourglass")
        } description: {
            Text("The next card is ready at \(until.formatted(date: .omitted, time: .shortened)). It appears here on its own.")
        } actions: {
            Button("Leave", action: onLeave)
                .accessibilityIdentifier("infiniteStudyLeave")
        }
        .accessibilityIdentifier("infiniteStudyWaiting")
    }
}

/// How many pulled-forward reviews buy one Infinite Study new card on this device.
public struct InfiniteStudyPriceSetting: View {
    @AppStorage(StudyPreferences.infiniteStudySlotPriceKey)
    private var price = InfiniteStudy.defaultSlotsPerIntroduction

    public init() {}

    public var body: some View {
        Stepper(value: $price, in: InfiniteStudy.slotPriceRange) {
            Text("Infinite Study: new card every \(price) \(price == 1 ? "review" : "reviews")")
        }
        .accessibilityIdentifier("infiniteStudySlotPrice")
        Text("Infinite Study clears reviews early and adds a new card after this many. A higher number keeps the coming days lighter.")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}
