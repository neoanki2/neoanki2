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
                    title: "Your first card is ready",
                    message: "Study it now: recall the answer, reveal it, then grade how it went.",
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
                    message: "Practice content to try a session. Remove it whenever you are ready.",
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
        message: String,
        systemImage: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: DesignSystem.Spacing.sm) {
                Image(systemName: systemImage)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(DesignSystem.Typography.uiBody.weight(.semibold))
                    Text(message)
                        .font(DesignSystem.Typography.uiCaption)
                        .foregroundStyle(.secondary)
                }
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
