import Foundation
import NeoAnkiCore
import SwiftUI

private func foldApostropheStyle(_ text: String) -> String {
    text.replacingOccurrences(of: "’", with: "'")
}

/// Keep answer-only notes out of the comparison without changing authored data.
public struct StudyAnswerReviewProjection {
    public let prompt: [ResolvedTemplateComponent]
    public let answer: [ResolvedTemplateComponent]
    public let explanation: [ResolvedTemplateComponent]

    public init(components: [ResolvedTemplateComponent]) {
        let hasClozePrompt = components.contains { component in
            guard component.purpose == .question, case .cloze = component.value else { return false }
            return true
        }
        var displayedAnswers = Set<String>()
        answer = components.filter { component in
            guard component.purpose == .expectedAnswer else { return false }
            guard hasClozePrompt, case let .text(text, _) = component.value else { return true }
            return displayedAnswers.insert(foldApostropheStyle(text)).inserted
        }
        explanation = components.filter(Self.isExplanation)
        prompt = components.filter { $0.purpose != .expectedAnswer && !Self.isExplanation($0) }
    }

    private static func isExplanation(_ component: ResolvedTemplateComponent) -> Bool {
        component.purpose == .supporting && component.presentation.reveal == .hiddenUntilAnswer
    }
}

public struct StudyAnswerDifference {
    public struct Segment: Equatable {
        public let text: String
        public let changed: Bool
    }

    public let response: [Segment]
    public let answer: [Segment]

    public init(response: String, answer: String) {
        let responseTokens = Self.tokens(response)
        let answerTokens = Self.tokens(answer)
        let difference = answerTokens.filter { !$0.allSatisfy(\.isWhitespace) }
            .difference(from: responseTokens.filter { !$0.allSatisfy(\.isWhitespace) })
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }
        self.response = Self.segments(responseTokens, changed: removed)
        self.answer = Self.segments(answerTokens, changed: inserted)
    }

    private static func tokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var token = ""
        var wasWhitespace: Bool?
        for character in text {
            if let wasWhitespace, wasWhitespace != character.isWhitespace {
                tokens.append(token)
                token = ""
            }
            token.append(character)
            wasWhitespace = character.isWhitespace
        }
        if !token.isEmpty { tokens.append(token) }
        return tokens
    }

    private static func segments(_ tokens: [String], changed: Set<Int>) -> [Segment] {
        var wordIndex = 0
        return tokens.map { token in
            guard !token.allSatisfy(\.isWhitespace) else { return Segment(text: token, changed: false) }
            defer { wordIndex += 1 }
            return Segment(text: token, changed: changed.contains(wordIndex))
        }
    }
}

/// Derive feedback from the visible answer so matching responses need only one row.
struct StudyAnswerFeedback {
    let submitted: String?
    let difference: StudyAnswerDifference?

    init(response: String?, evaluation: AnswerEvaluation?, reference: [String], comparableAnswer: String? = nil) {
        let duplicatesReference = response.map { response in
            reference.contains { Self.matches($0, response) }
                || (reference.count > 1 && Self.matches(reference.joined(separator: " "), response))
        } ?? false
        submitted = evaluation == .correct && duplicatesReference ? nil : response
        if evaluation == .incorrect, let response, let comparableAnswer {
            difference = StudyAnswerDifference(response: response, answer: comparableAnswer)
        } else {
            difference = nil
        }
    }

    static func matches(_ first: String, _ second: String) -> Bool {
        foldApostropheStyle(first).split(whereSeparator: \.isWhitespace)
            == foldApostropheStyle(second).split(whereSeparator: \.isWhitespace)
    }

    /// The Correct or Incorrect verdict row, absent for unchecked reveals.
    static func verdictIdentifier(for evaluation: AnswerEvaluation?) -> String? {
        switch evaluation {
        case .correct: "answerCorrect"
        case .incorrect: "answerIncorrect"
        default: nil
        }
    }

    /// Title above the reference answer: none when it is the only answer shown.
    func answerTitle(evaluation: AnswerEvaluation?) -> String? {
        if evaluation == .incorrect { return "Expected answer" }
        return submitted == nil ? nil : "Answer"
    }
}

/// What a revealed template card shows below its prompt: verdict, the
/// learner's response, the reference answer, and collapsed explanation.
struct StudyAnswerRevealPlan {
    let hasVerdict: Bool
    let feedback: StudyAnswerFeedback
    let answer: [ResolvedTemplateComponent]
    /// The single plain-text answer that can show a word-level difference.
    let comparable: ResolvedTemplateComponent?
    /// Reveal-only notes shown with the answer rather than under Explanation.
    let inlineSupport: [ResolvedTemplateComponent]
    /// Notes behind the collapsed Explanation disclosure.
    let explanation: [ResolvedTemplateComponent]
    let showInlineComparison: Bool
    let hasAnswer: Bool

    init(projection: StudyAnswerReviewProjection, response: String?, evaluation: AnswerEvaluation?, inlineAnswer: String?) {
        let hasVerdict = evaluation == .correct || evaluation == .incorrect
        self.hasVerdict = hasVerdict
        // Unchecked cards can use reveal-only supporting fields as their
        // answer. Keep those fields and playable media immediately visible.
        let inlineSupport = projection.explanation.filter { component in
            if !hasVerdict { return true }
            if case .media = component.value { return true }
            return false
        }
        self.inlineSupport = inlineSupport
        let supportIDs = Set(inlineSupport.map(\.id))
        explanation = projection.explanation.filter { !supportIDs.contains($0.id) }
        let reference = projection.answer.compactMap { component -> String? in
            switch component.value {
            case let .cloze(text, _): text
            case .text, .rich, .number, .checkbox: ItemDisplay.plainText(from: component.value)
            default: nil
            }
        }
        answer = projection.answer
        let comparable = projection.answer.count == 1 ? projection.answer.first : nil
        self.comparable = comparable
        let plainAnswer: String? = if case let .text(text, _)? = comparable?.value { text } else { nil }
        feedback = StudyAnswerFeedback(
            response: response, evaluation: evaluation, reference: reference + [inlineAnswer].compactMap { $0 },
            comparableAnswer: plainAnswer ?? (projection.answer.isEmpty ? inlineAnswer : nil)
        )
        let showInlineComparison = projection.answer.isEmpty && evaluation == .incorrect && inlineAnswer != nil
        self.showInlineComparison = showInlineComparison
        hasAnswer = !projection.answer.isEmpty || !inlineSupport.isEmpty || showInlineComparison
    }

    /// Whether the reveal area renders at all.
    var isVisible: Bool { hasVerdict || feedback.submitted != nil || hasAnswer || !explanation.isEmpty }
}

/// The response, reference, and optional explanation use the same hierarchy
/// for authored exercises and template-based cards.
struct StudyAnswerReveal<Answer: View, Explanation: View>: View {
    let evaluation: AnswerEvaluation?
    let feedback: StudyAnswerFeedback
    let hasAnswer: Bool
    let hasExplanation: Bool
    var alignment: HorizontalAlignment = .leading
    @ViewBuilder let answer: (AttributedString?) -> Answer
    @ViewBuilder let explanation: () -> Explanation
    @State private var showsExplanation = false

    var body: some View {
        VStack(alignment: alignment, spacing: SharedDesignSystem.standardSpacing) {
            if let verdict = StudyAnswerFeedback.verdictIdentifier(for: evaluation) {
                let correct = evaluation == .correct
                // A missed check without a response is "I don't know"; blank
                // typed answers reveal unchecked instead.
                let unanswered = !correct && feedback.submitted == nil
                Label {
                    Text(correct ? LocalizedStringKey("Correct") : unanswered ? "Not answered" : "Incorrect")
                } icon: {
                    Image(systemName: correct ? "checkmark.circle.fill" : unanswered ? "questionmark.circle" : "xmark.circle")
                        .foregroundStyle(correct ? Color.green : Color.secondary)
                }
                .font(.headline)
                .accessibilityIdentifier(verdict)
            }

            if let submitted = feedback.submitted {
                StudyAnswerSection("Your answer", alignment: alignment) {
                    Text(feedback.difference.map { attributed($0.response) } ?? AttributedString(submitted))
                        .font(.body)
                }
                .accessibilityIdentifier("studySubmittedAnswer")
            }

            if hasAnswer {
                StudyAnswerSection(answerTitle, alignment: alignment) {
                    answer(feedback.difference.map { attributed($0.answer) })
                        .font(.title)
                }
                .accessibilityIdentifier("studyExpectedAnswer")
            }

            if hasExplanation {
                DisclosureGroup(isExpanded: $showsExplanation) {
                    explanation()
                        .font(.body)
                        .padding(.top, SharedDesignSystem.compactSpacing)
                } label: {
                    Text("Explanation")
                        .frame(minHeight: SharedDesignSystem.minimumTouchTarget, alignment: .leading)
                }
                .font(.subheadline)
                .accessibilityIdentifier("studyExplanation")
            }
        }
        .multilineTextAlignment(alignment == .center ? .center : .leading)
        .frame(maxWidth: SharedDesignSystem.readingColumnMax,
               alignment: Alignment(horizontal: alignment, vertical: .center))
        .frame(maxWidth: .infinity)
    }

    private var answerTitle: LocalizedStringKey? {
        feedback.answerTitle(evaluation: evaluation).map { LocalizedStringKey($0) }
    }

    private func attributed(_ segments: [StudyAnswerDifference.Segment]) -> AttributedString {
        segments.reduce(into: AttributedString()) { result, segment in
            var text = AttributedString(segment.text)
            if segment.changed {
                text.inlinePresentationIntent = .stronglyEmphasized
                text.underlineStyle = .single
            }
            result.append(text)
        }
    }
}

struct StudyAnswerSection<Content: View>: View {
    let title: LocalizedStringKey?
    let alignment: HorizontalAlignment
    let content: Content

    init(_ title: LocalizedStringKey?, alignment: HorizontalAlignment = .leading, @ViewBuilder content: () -> Content) {
        self.title = title
        self.alignment = alignment
        self.content = content()
    }

    var body: some View {
        VStack(alignment: alignment, spacing: 4) {
            if let title {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
            }
            content
                .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
        }
        .accessibilityElement(children: .contain)
    }
}

/// Native card composition around the shared answer reveal.
public struct StudyAnswerReview<Content: View>: View {
    let layout: CardLayoutID
    let components: [ResolvedTemplateComponent]
    let isAnswerRevealed: Bool
    let response: String?
    let evaluation: AnswerEvaluation?
    let inlineAnswer: String?
    let mobileReading: Bool
    let centersAnswer: Bool
    let content: (ResolvedTemplateComponent, CardWireframeHole) -> Content

    public init(
        layout: CardLayoutID,
        components: [ResolvedTemplateComponent],
        isAnswerRevealed: Bool,
        response: String? = nil,
        evaluation: AnswerEvaluation? = nil,
        inlineAnswer: String? = nil,
        mobileReading: Bool = false,
        centersAnswer: Bool = false,
        @ViewBuilder content: @escaping (ResolvedTemplateComponent, CardWireframeHole) -> Content
    ) {
        self.layout = layout
        self.components = components
        self.isAnswerRevealed = isAnswerRevealed
        self.response = response
        self.evaluation = evaluation
        self.inlineAnswer = inlineAnswer
        self.mobileReading = mobileReading
        self.centersAnswer = centersAnswer
        self.content = content
    }

    public var body: some View {
        let projection = StudyAnswerReviewProjection(components: components)
        let usesReadingColumn = isAnswerRevealed && layout == .focus && !centersAnswer
        VStack(alignment: .leading, spacing: SharedDesignSystem.sectionSpacing) {
            CardWireframeView(
                layout: layout,
                components: isAnswerRevealed ? projection.prompt : components,
                isAnswerRevealed: isAnswerRevealed,
                mobileReading: mobileReading || usesReadingColumn
            ) { component, hole in
                VStack(alignment: centersAnswer ? .center : .leading, spacing: 4) {
                    if component.id == projection.prompt.first(where: {
                        $0.region == .supporting && $0.purpose == .supporting
                    })?.id {
                        Text("Context")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                    }
                    if usesReadingColumn && !mobileReading && hole == .question {
                        content(component, hole).font(.largeTitle)
                    } else {
                        content(component, hole)
                    }
                }
            }
            .frame(maxWidth: usesReadingColumn ? SharedDesignSystem.readingColumnMax : .infinity)
            .frame(maxWidth: .infinity)

            if isAnswerRevealed {
                reveal(projection)
            }
        }
    }

    @ViewBuilder
    private func reveal(_ projection: StudyAnswerReviewProjection) -> some View {
        let plan = StudyAnswerRevealPlan(projection: projection, response: response,
                                         evaluation: evaluation, inlineAnswer: inlineAnswer)
        if plan.isVisible {
            let alignment: HorizontalAlignment = centersAnswer ? .center : .leading
            StudyAnswerReveal(
                evaluation: evaluation, feedback: plan.feedback, hasAnswer: plan.hasAnswer,
                hasExplanation: !plan.explanation.isEmpty, alignment: alignment
            ) { difference in
                VStack(alignment: alignment, spacing: SharedDesignSystem.compactSpacing) {
                    if plan.showInlineComparison, let inlineAnswer {
                        Text(difference ?? AttributedString(inlineAnswer))
                    }
                    ForEach(plan.answer) { component in
                        if component.id == plan.comparable?.id, let difference {
                            Text(difference)
                        } else {
                            content(component, .answer)
                        }
                    }
                    ForEach(plan.inlineSupport) { component in
                        content(component, .context)
                            .font(.body)
                    }
                }
            } explanation: {
                VStack(alignment: .leading, spacing: SharedDesignSystem.compactSpacing) {
                    ForEach(plan.explanation) { component in
                        content(component, .context)
                    }
                }
            }
        }
    }
}

package extension DueCard {
    /// A checked cloze or occlusion can reveal its reference inside the prompt.
    var inlineStudyAnswer: String? {
        guard template.responseOverride == .type,
              template.interaction == .cloze || template.interaction == .imageOcclusion
        else { return nil }
        return StudyResponseEvaluator.acceptedAnswers(for: self).first
    }
}
