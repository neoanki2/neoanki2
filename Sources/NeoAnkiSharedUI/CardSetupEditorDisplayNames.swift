import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

extension ContentValue {
    var editorPreviewText: String {
        switch self {
        case let .text(text, _): text
        case let .rich(spans): spans.map(\.text).joined()
        case .media: "Media"
        case let .imageOcclusion(content): content.image.altText ?? "Image Occlusion"
        case let .cloze(text, _): text
        case let .number(value): value.formatted()
        case let .studyExercise(exercise): exercise.stimulus
        case let .checkbox(checked): checked ? "Checked" : "Unchecked"
        case let .document(document): document.plainText
        case .rows: "List"
        case .empty: "Choose content"
        }
    }
}

public extension CardSetupStarter {
    var editorDisplayName: String {
        switch self {
        case .basic: "Basic"
        case .reverse: "Reverse"
        case .typeAnswer: "Type Answer"
        case .visual: "Visual"
        case .imageOcclusion: "Image Occlusion"
        case .cloze: "Cloze"
        case .audioSubmission: "Audio Submission"
        }
    }
}

extension ComponentPurpose {
    var editorDisplayName: String {
        switch self {
        case .question: "Question"
        case .expectedAnswer: "Expected answer"
        case .supporting: "Supporting"
        }
    }
}

extension RevealMode {
    var editorDisplayName: String {
        switch self {
        case .always: "Always visible"
        case .hiddenUntilAnswer: "After reveal"
        case .blurred: "Blur until reveal"
        }
    }
}

extension MediaBehavior {
    var editorDisplayName: String {
        switch self {
        case .default: "Default"
        case .autoplay: "Autoplay"
        case .playOnTap: "Play on tap"
        case .loop: "Loop"
        }
    }
}

extension Modality {
    var editorDisplayName: String {
        rawValue.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).capitalized
    }
}

extension NeoAnkiCore.Operation {
    var editorDisplayName: String { rawValue.capitalized }
}

extension ResponseMode {
    var standardInteraction: Interaction {
        switch self {
        case .onYourOwn: .reveal
        case .type: .type
        case .choose: .choose
        case .arrange: .arrange
        case .record: .record
        case .audioSubmission: .audioSubmission
        }
    }

    var editorDisplayName: String {
        switch self {
        case .onYourOwn: "On your own"
        case .type: "Type an answer"
        case .choose: "Choose"
        case .arrange: "Arrange"
        case .record: "Record"
        case .audioSubmission: "Audio Submission"
        }
    }
}
