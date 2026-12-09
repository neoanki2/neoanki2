import NeoAnkiFeatures
import SwiftUI

/// A quiet strip above the scope home: the one-time "Study now" hint after a
/// first item, and the sample deck's one-step removal while it is selected.
struct FirstStudyBanner: View {
    let guide: FirstStudyGuide
    let dueCount: Int
    let isViewingSampleDeck: Bool
    let onStudyNow: () -> Void
    let onRemoveSampleDeck: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if guide.showsFirstItemHint, dueCount > 0 {
                row(
                    title: "Recall the answer, reveal it, then grade how it went.",
                    systemImage: "checkmark.circle"
                ) {
                    Button("Study Now") {
                        guide.dismissFirstItemHint()
                        onStudyNow()
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("firstItemStudyNow")
                    Button("Not Now") { guide.dismissFirstItemHint() }
                        .buttonStyle(.borderless)
                }
                .accessibilityIdentifier("firstItemStudyHint")
            }
            if isViewingSampleDeck {
                row(
                    title: "Sample Deck",
                    systemImage: "sparkles"
                ) {
                    Button("Remove Sample Deck…", role: .destructive, action: onRemoveSampleDeck)
                        .buttonStyle(.bordered)
                        .disabled(guide.isWorking)
                        .accessibilityIdentifier("removeSampleDeck")
                }
                .accessibilityIdentifier("sampleDeckBanner")
            }
        }
    }

    private func row<Actions: View>(
        title: String,
        systemImage: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: DesignSystem.Spacing.sm) {
                Image(systemName: systemImage)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(title).font(DesignSystem.Typography.uiBody.weight(.semibold))
                Spacer(minLength: DesignSystem.Spacing.sm)
                actions()
            }
            .frame(maxWidth: DesignSystem.readingColumnMaxWidth)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, DesignSystem.Spacing.xl)
            .padding(.vertical, DesignSystem.Spacing.sm)
            Divider()
        }
        .accessibilityElement(children: .contain)
    }
}
