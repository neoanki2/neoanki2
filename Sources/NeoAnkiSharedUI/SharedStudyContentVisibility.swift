import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

/// Platform-neutral presentation derived from Core's study visibility policy.
/// Mobile study uses this projection directly so it cannot drift from the
/// desktop/shared semantics around Cloze, blurred visuals, or hidden media.
public struct SharedStudyContentVisibility: Equatable, Sendable {
    public let rendering: ContentVisibilityRendering
    public let accessibilityLabel: String?
    public let shouldResolveMedia: Bool

    public init(
        rendering: ContentVisibilityRendering,
        accessibilityLabel: String?,
        shouldResolveMedia: Bool
    ) {
        self.rendering = rendering
        self.accessibilityLabel = accessibilityLabel
        self.shouldResolveMedia = shouldResolveMedia
    }
}

public enum SharedStudyContentVisibilityPolicy {
    public static func decision(
        for value: ContentValue,
        revealMode: RevealMode,
        isAnswerRevealed: Bool
    ) -> SharedStudyContentVisibility {
        let decision = ContentVisibilityPolicy.decision(
            for: value,
            revealMode: revealMode,
            isAnswerRevealed: isAnswerRevealed
        )
        let label: String?
        switch decision.rendering {
        case .content:
            label = nil
        case .blurredMedia:
            label = "Blurred \(contentDescription(for: value).lowercased())"
        case .placeholder:
            let suffix = revealMode == .hiddenUntilAnswer
                ? "hidden until answer"
                : "concealed until answer"
            label = "\(contentDescription(for: value)) \(suffix)"
        }
        return SharedStudyContentVisibility(
            rendering: decision.rendering,
            accessibilityLabel: label,
            shouldResolveMedia: decision.shouldResolveMedia
        )
    }

    private static func contentDescription(for value: ContentValue) -> String {
        switch value {
        case .text, .rich: "Text"
        case .checkbox: "Checkbox"
        case .number: "Number"
        case .studyExercise: "Study exercise"
        case .imageOcclusion: "Image Occlusion"
        case .cloze: "Cloze"
        case let .media(reference):
            switch reference.kind {
            case .audio: "Audio"
            case .image: "Image"
            case .gif: "Animation"
            case .video: "Video"
            }
        case .document: "Document"
        case .rows: "List"
        case .empty: "Content"
        }
    }
}

public enum SharedStudyClozePresentation {
    /// The shared mobile projection deliberately delegates masking, group
    /// selection, hints, and malformed-span sanitization to Core—the same
    /// implementation used by the macOS study renderer.
    public static func displayText(
        from text: String,
        blanks: [ClozeSpan],
        isAnswerRevealed: Bool,
        group: Int?
    ) -> String {
        ClozeValidation.displayText(
            from: text,
            blanks: blanks,
            revealed: isAnswerRevealed,
            group: group
        )
    }
}

public enum TypedClozeStudyPresentation {
    private static let recallInstructionID = UUID(uuidString: "961ED260-2478-44B6-8663-6062D50346AA")!

    public static func components(
        for template: Template, item: Item, clozeGroup: Int?, isAnswerRevealed: Bool
    ) -> [ResolvedTemplateComponent] {
        var components = VocabularySet.studyComponents(for: template, from: item, clozeGroup: clozeGroup)
        guard template.response == .type else { return components }
        if item.itemTypeID == VocabularySet.typeID, template.id == VocabularySet.productionID {
            if !components.contains(where: { $0.region == .label && $0.presentation.reveal == .always }) {
                components.insert(ResolvedTemplateComponent(
                    id: recallInstructionID, region: .label, purpose: .supporting,
                    value: .rich([Span(String(localized: "Recall the missing word."))]), presentation: Presentation()
                ), at: 0)
            }
            if !isAnswerRevealed {
                components = VocabularySet.applyingStudyMeaningHint(
                    to: components, template: template, clozeGroup: clozeGroup
                )
            }
        }

        guard components.contains(where: isClozeQuestion) else { return components }
        return components.map { component in
            guard component.region == .label, component.purpose == .supporting,
                  case let .rich(spans) = component.value else { return component }
            var instruction = component
            instruction.value = .rich(spans.map { span in
                var span = span
                span.styles.remove(.bold)
                span.textSize = nil
                return span
            })
            return instruction
        }
    }

    private static func isClozeQuestion(_ component: ResolvedTemplateComponent) -> Bool {
        guard component.purpose == .question else { return false }
        switch component.value {
        case .cloze: return true
        case let .studyExercise(exercise): return exercise.isTypedClozeExercise
        default: return false
        }
    }

    static func structuredPrompt(_ exercise: StudyExercise) -> AttributedString? {
        guard exercise.isTypedClozeExercise, exercise.parts.count == 2,
              let cue = exercise.targets[0].original ?? exercise.targets[0].hint else { return nil }
        var result = AttributedString(exercise.parts[0])
        result.append(bracketedRun("[\(cue)]"))
        result.append(AttributedString(exercise.parts[1]))
        return result
    }

    static func clozePrompt(from text: String, blanks: [ClozeSpan], group: Int?) -> AttributedString {
        ClozeValidation.displayRuns(from: text, blanks: blanks, revealed: false, group: group)
            .reduce(into: AttributedString()) { prompt, run in
                prompt.append(run.isBlank ? bracketedRun(run.text) : AttributedString(run.text))
            }
    }

    private static func bracketedRun(_ text: String) -> AttributedString {
        var run = AttributedString(text)
        run.foregroundColor = Color.accentColor
        return run
    }
}
