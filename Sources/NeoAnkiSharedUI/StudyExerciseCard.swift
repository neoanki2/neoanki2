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

    private var content: StudyAnswerReviewProjection {
        StudyAnswerReviewProjection(components: card.studyComponents)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                Text(exercise.mode.title)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("studyExerciseMode")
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
        let reference = referenceAnswer
        let submitted = submittedAnswer
        let example = distinctSolution(reference: reference, submitted: submitted)
        let feedback = StudyAnswerFeedback(
            response: submitted, evaluation: evaluation, reference: [reference].compactMap { $0 },
            comparableAnswer: exercise.mode == .rewrite ? reference : nil
        )

        StudyAnswerReveal(
            evaluation: evaluation, feedback: feedback, hasAnswer: reference != nil || !example.isEmpty,
            hasExplanation: !explanation.isEmpty
        ) { difference in
            VStack(alignment: .leading, spacing: SharedDesignSystem.standardSpacing) {
                if let reference {
                    Text(difference ?? AttributedString(reference))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !example.isEmpty {
                    StudyAnswerSection(exercise.mode == .target ? "Completed text" : "Example") {
                        Text(example.joined(separator: "\n"))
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

    private var referenceAnswer: String? {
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

    private var submittedAnswer: String? {
        guard evaluation == .correct || evaluation == .incorrect else { return nil }
        if exercise.mode == .target && !targets.isEmpty {
            return targetList(exercise.targets.indices.map { targets[$0] })
        }
        return response
    }

    private func distinctSolution(reference: String?, submitted: String?) -> [String] {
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

    private func targetList(_ values: [String?]) -> String {
        values.enumerated().map { index, value in
            let text = value.map { $0.isEmpty ? "No word" : $0 } ?? "Unanswered"
            return values.count == 1 ? text : "Gap \(index + 1)  \(text)"
        }.joined(separator: "\n")
    }
}
