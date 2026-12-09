import NeoAnkiFeatures
import SwiftUI

#if os(iOS)
/// Home's offer to continue the session saved on this device.
struct StudyResumeSection: View {
    @Bindable var model: MobileAppModel

    var body: some View {
        Section {
            if let offer = model.sessionRecovery.offer {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Resume \(offer.title) session")
                        .font(.headline)
                    Text("\(offer.summary) · saved \(offer.savedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button {
                            Task { await model.resumeStudy() }
                        } label: {
                            Label("Resume", systemImage: "arrow.clockwise.circle")
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .neoAnkiMobilePrimaryActionTint()
                        .disabled(model.isStartingStudy)
                        .accessibilityHint("Continues where you left off, including pending repeats and undo history")
                        .accessibilityIdentifier("resumeStudySession")
                        Spacer()
                        Button("Discard", role: .destructive) { model.sessionRecovery.discard() }
                            .buttonStyle(.borderless)
                            .frame(minHeight: 44)
                            .accessibilityHint("Forgets the saved position. Reviews you already graded are kept.")
                            .accessibilityIdentifier("discardSavedStudySession")
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("studyResumeCard")
            }
        }
    }
}
#endif
