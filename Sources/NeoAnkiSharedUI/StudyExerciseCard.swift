import Foundation
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI

/// Structured exercises use one column for the prompt, response, and feedback.
public struct StudyExerciseCard: View {
    private let card: DueCard
    private let exercise: StudyExercise
    private let model: StudyFeatureModel
    private let showsControls: Bool

    public init(card: DueCard, exercise: StudyExercise, model: StudyFeatureModel, showsControls: Bool = true) {
        self.card = card
        self.exercise = exercise
        self.model = model
        self.showsControls = showsControls
    }

    /// The instruction shown above the exercise, if any. Typed-target cards
    /// show none: the gap field's own label ("Missing word or phrase",
    /// "Replacement", or "Gap N") names the response for VoiceOver.
    static func heading(for exercise: StudyExercise) -> String? {
        exercise.mode == .target ? nil : exercise.mode.title
    }

    private var content: StudyAnswerReviewProjection {
        StudyAnswerReviewProjection(components: card.studyComponents)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                if let heading = Self.heading(for: exercise) {
                    Text(heading)
                        .font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("studyExerciseMode")
                }
                ForEach(content.prompt.filter { $0.purpose == .supporting && $0.presentation.reveal == .always }) { component in
                    Text(ItemDisplay.plainText(from: component.value))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if !exercise.stimulus.isEmpty {
                    Text(exercise.stimulus)
                        .font(.largeTitle)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("studyExerciseStimulus")
                }
            }

            if model.isAnswerRevealed {
                StudyExerciseReview(
                    exercise: exercise, evaluation: model.answerEvaluation, targets: model.exerciseTargets,
                    response: model.reviewResponse, solution: content.answer.map { ItemDisplay.plainText(from: $0.value) },
                    explanation: content.explanation.map { ItemDisplay.plainText(from: $0.value) }
                )
            } else if showsControls {
                StudyExerciseControls(exercise: exercise, model: model)
            } else if exercise.mode == .choose {
                ForEach(exercise.options) { option in
                    Text(option.label)
                }
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 28)
    }
}

private struct StudyExerciseReview: View {
    let exercise: StudyExercise
    let evaluation: AnswerEvaluation?
    let targets: [Int: String]
    let response: String?
    let solution: [String]
    let explanation: [String]

    var body: some View {
        let plan = StudyExerciseReviewPlan(exercise: exercise, evaluation: evaluation, targets: targets,
                                           response: response, solution: solution)

        StudyAnswerReveal(
            evaluation: evaluation, feedback: plan.feedback, hasAnswer: plan.hasAnswer,
            hasExplanation: !explanation.isEmpty
        ) { difference in
            VStack(alignment: .leading, spacing: SharedDesignSystem.standardSpacing) {
                if let reference = plan.reference {
                    Text(difference ?? AttributedString(reference))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !plan.example.isEmpty {
                    StudyAnswerSection(LocalizedStringKey(plan.exampleTitle)) {
                        Text(plan.example.joined(separator: "\n"))
                            .font(.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } explanation: {
            Text(explanation.joined(separator: "\n\n"))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What a checked structured exercise shows: the learner's response, the
/// accepted reference, and an authored example that adds new information.
struct StudyExerciseReviewPlan {
    let reference: String?
    let submitted: String?
    let example: [String]
    let exampleTitle: String
    let feedback: StudyAnswerFeedback

    var hasAnswer: Bool { reference != nil || !example.isEmpty }

    init(exercise: StudyExercise, evaluation: AnswerEvaluation?, targets: [Int: String],
         response: String?, solution: [String]) {
        let reference = Self.referenceAnswer(exercise: exercise, targets: targets, response: response)
        let submitted = Self.submittedAnswer(exercise: exercise, evaluation: evaluation, targets: targets, response: response)
        self.reference = reference
        self.submitted = submitted
        example = Self.distinctSolution(exercise: exercise, solution: solution, reference: reference, submitted: submitted)
        exampleTitle = exercise.mode == .target ? "Completed text" : "Example"
        feedback = StudyAnswerFeedback(
            response: submitted, evaluation: evaluation, reference: [reference].compactMap { $0 },
            comparableAnswer: exercise.mode == .rewrite ? reference : nil
        )
    }

    private static func referenceAnswer(exercise: StudyExercise, targets: [Int: String], response: String?) -> String? {
        switch exercise.mode {
        case .target:
            let entered = exercise.targets.indices.compactMap { targets[$0] }
            guard let reference = exercise.acceptedAnswer(matching: entered) ?? exercise.answers.first else { return nil }
            return targetList(reference.map(Optional.some))
        case .rewrite:
            let accepted = response.flatMap { exercise.acceptedAnswer(matching: [$0]) }
            return (accepted ?? exercise.answers.first)?.first
        case .choose:
            return exercise.options.first(where: { $0.id == exercise.correctOptionID })?.label
        }
    }

    private static func submittedAnswer(exercise: StudyExercise, evaluation: AnswerEvaluation?,
                                        targets: [Int: String], response: String?) -> String? {
        guard evaluation == .correct || evaluation == .incorrect else { return nil }
        if exercise.mode == .target && !targets.isEmpty {
            return targetList(exercise.targets.indices.map { targets[$0] })
        }
        return response
    }

    private static func distinctSolution(exercise: StudyExercise, solution: [String],
                                         reference: String?, submitted: String?) -> [String] {
        solution.compactMap { example in
            // Some authored solutions repeat the selected choice above an example.
            let lines = example.split(separator: "\n", omittingEmptySubsequences: false)
            let exampleText: String
            if exercise.mode == .choose, let reference, let first = lines.first,
               StudyAnswerFeedback.matches(String(first), reference) {
                exampleText = lines.dropFirst().joined(separator: "\n")
            } else {
                exampleText = example
            }
            guard !exampleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  ![reference, submitted].compactMap({ $0 }).contains(where: {
                      StudyAnswerFeedback.matches(exampleText, $0)
                  }) else { return nil }
            return exampleText
        }
    }

    private static func targetList(_ values: [String?]) -> String {
        values.enumerated().map { index, value in
            let text = value.map { $0.isEmpty ? "No word" : $0 } ?? "Unanswered"
            return values.count == 1 ? text : "Gap \(index + 1)  \(text)"
        }.joined(separator: "\n")
    }
}
