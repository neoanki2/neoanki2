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
