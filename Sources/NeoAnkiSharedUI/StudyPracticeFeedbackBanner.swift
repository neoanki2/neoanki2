import NeoAnkiFeatures
import SwiftUI

/// The confirmation after a practice grade, drawn over the top of the study
/// stage. It is an overlay, so the prompt, answer field, and grade buttons
/// never move. VoiceOver announces it; Reduce Motion fades it without
/// movement. It hides itself after a few seconds or when tapped.
public struct StudyPracticeFeedbackBanner: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.neoAnkiAccessibilityReduceMotionOverride) private var reduceMotionOverride
    private let feedback: StudyPracticeFeedback?
    private let onDismiss: (UUID) -> Void

    /// Long enough to read two short sentences; VoiceOver hears it at once.
    public static let visibleDuration: Duration = .seconds(6)

    public init(feedback: StudyPracticeFeedback?, onDismiss: @escaping (UUID) -> Void) {
        self.feedback = feedback
        self.onDismiss = onDismiss
    }

    private var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }

    public var body: some View {
        ZStack(alignment: .top) {
            if let feedback {
                Button {
                    onDismiss(feedback.id)
                } label: {
                    Label(feedback.message, systemImage: "metronome")
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                        .overlay { RoundedRectangle(cornerRadius: 10).stroke(.secondary.opacity(0.35), lineWidth: 1) }
                }
                .buttonStyle(.plain)
                .frame(maxWidth: 560)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .accessibilityLabel(feedback.message)
                .accessibilityHint("Dismisses this message")
                .accessibilityIdentifier("studyPracticeFeedback")
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                .id(feedback.id)
                .task(id: feedback.id) {
                    AccessibilityNotification.Announcement(feedback.message).post()
                    try? await Task.sleep(for: Self.visibleDuration)
                    guard !Task.isCancelled else { return }
                    onDismiss(feedback.id)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: feedback?.id)
    }
}
