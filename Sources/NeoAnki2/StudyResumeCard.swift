import NeoAnkiFeatures
import NeoAnkiSharedUI
import SwiftUI

/// The scope home's offer to continue the session saved on this Mac.
struct StudyResumeCard: View {
    @Bindable var recovery: StudySessionRecoveryModel
    let onResume: (StudySessionRecoveryModel.Offer) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let offer = recovery.offer {
                HStack(alignment: .center, spacing: DesignSystem.Spacing.md) {
                    Image(systemName: "arrow.clockwise.circle")
                        .font(.title2)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Resume \(offer.title) session")
                            .font(DesignSystem.Typography.uiBody.weight(.semibold))
                        Text("\(offer.summary) · saved \(offer.savedAt.formatted(date: .omitted, time: .shortened))")
                            .font(DesignSystem.Typography.uiSecondary)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: DesignSystem.Spacing.md)
                    Button("Discard") { recovery.discard() }
                        .buttonStyle(.borderless)
                        .help("Forget the saved position. Reviews you already graded are kept.")
                        .accessibilityIdentifier("discardSavedStudySession")
                    Button("Resume") { onResume(offer) }
                        .buttonStyle(.borderedProminent)
                        .help("Continue where you left off, including pending repeats and undo history")
                        .accessibilityIdentifier("resumeStudySession")
                }
                .padding(DesignSystem.Spacing.md)
                .frame(maxWidth: DesignSystem.readingColumnMaxWidth)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, DesignSystem.Spacing.xl)
                .padding(.top, DesignSystem.Spacing.lg)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("studyResumeCard")
            }
        }
        .task { await recovery.refresh() }
    }
}
