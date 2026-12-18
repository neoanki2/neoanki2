import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI

private struct StudyTypedResponseFocusKey: EnvironmentKey {
    static let defaultValue: StudySessionPresentation.TypedResponseFocus? = nil
}

public extension EnvironmentValues {
    /// Set by a study screen to the exercise field that should take keyboard
    /// focus as the card appears; see `StudySessionPresentation.typedResponseFocus`.
    /// Unset (nil) anywhere else, so an exercise shown outside a session never
    /// takes focus.
    var studyTypedResponseFocus: StudySessionPresentation.TypedResponseFocus? {
        get { self[StudyTypedResponseFocusKey.self] }
        set { self[StudyTypedResponseFocusKey.self] = newValue }
    }
}

struct StudyExerciseControls: View {
    let exercise: StudyExercise
    let model: StudyFeatureModel
    @Environment(\.studyTypedResponseFocus) private var focusRequest
    @FocusState private var focusedField: StudySessionPresentation.TypedResponseField?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch exercise.mode {
            case .target:
                ForEach(exercise.targets.indices, id: \.self) { index in
                    targetInput(index)
                }
                if exercise.usesBlankSubmissionForOmission {
                    Text("Leave blank for no word.").font(.caption).foregroundStyle(.secondary)
                }
                checkAnswer
            case .rewrite:
                VStack(alignment: .leading, spacing: 6) {
                    Text("Rewritten sentence").font(.callout.weight(.medium))
                    TextField("Rewritten sentence", text: Binding(
                        get: { model.typedAnswer }, set: { model.updateTypedAnswer($0) }
                    ), prompt: Text(""), axis: .vertical)
                    .accessibilityLabel("Rewritten sentence")
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                    .autocorrectionDisabled()
                    #endif
                    .focused($focusedField, equals: .exerciseRewrite)
                    .onSubmit(model.submitTypedAnswer)
                    .accessibilityIdentifier("studyRewrite")
                }
                checkAnswer
            case .choose:
                // Choices answer from the footer, like every choice card.
                EmptyView()
            }

            if let message = model.interactionMessage {
                Text(message).font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("studyInteractionMessage")
            }
        }
        .disabled(model.isGrading || model.isPreparingQueue)
        .task(id: focusRequest) {
            guard let field = focusRequest?.field else { return }
            // One render pass mounts (and enables) the field before it takes focus.
            await Task.yield()
            guard !Task.isCancelled else { return }
            focusedField = field
        }
    }

    private func targetInput(_ index: Int) -> some View {
        let target = exercise.targets[index]
        let label = Self.targetLabel(exercise, index: index)
        let showsOmissionToggle = target.allowsOmission && !exercise.usesBlankSubmissionForOmission
        return VStack(alignment: .leading, spacing: 6) {
            if !target.choices.isEmpty {
                Text(target.choices.joined(separator: "  /  "))
                    .font(.callout).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    targetField(index, label: label).frame(minWidth: 100, maxWidth: 220)
                    if showsOmissionToggle { noWord(index) }
                }
                VStack(alignment: .leading, spacing: 8) {
                    targetField(index, label: label)
                    if showsOmissionToggle { noWord(index) }
                }
            }
        }
    }

    private func targetField(_ index: Int, label: String) -> some View {
        TextField(label, text: Binding(
            get: { model.exerciseTargets[index] ?? "" },
            set: { model.updateExerciseTarget(index, value: $0.isEmpty ? nil : $0) }
        ))
        .textFieldStyle(.roundedBorder)
        #if os(iOS)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        #endif
        .disabled(!exercise.usesBlankSubmissionForOmission && model.exerciseTargets[index] == "")
        .focused($focusedField, equals: .exerciseTarget(index))
        .onSubmit(model.submitTypedAnswer)
        .accessibilityIdentifier("studyTarget\(index)")
    }

    private func noWord(_ index: Int) -> some View {
        Toggle("No word", isOn: Binding(
            get: { model.exerciseTargets[index] == "" },
            set: { model.updateExerciseTarget(index, value: $0 ? "" : nil) }
        ))
        .toggleStyle(.button)
        .accessibilityLabel(exercise.targets.count == 1 ? "No word" : "No word for gap \(index + 1)")
    }

    /// The placeholder and accessibility label of a target field.
    static func targetLabel(_ exercise: StudyExercise, index: Int) -> String {
        if exercise.targets.count > 1 { return "Gap \(index + 1)" }
        return exercise.targets[index].original == nil ? "Missing word or phrase" : "Replacement"
    }

    private var checkAnswer: some View {
        Button("Check Answer", action: model.submitTypedAnswer)
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("primaryStudyAction")
    }
}
