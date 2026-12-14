import NeoAnkiCore

/// The one user-facing name of each field type. The Mac Studio, the iOS
/// Studio, the shared Card setup editor, and media placeholders all read it,
/// so a type is never called two different things.
public extension FieldType {
    var displayName: String {
        switch self {
        case .text: "Text"
        case .richText: "Rich Text"
        case .document: "Document"
        case .number: "Number"
        case .checkbox: "Checkbox"
        case .studyExercise: "Study exercise"
        case .audio: "Audio"
        case .image: "Image"
        case .gif: "GIF"
        case .video: "Video"
        case .imageOcclusion: "Image Occlusion"
        case .cloze: "Cloze"
        }
    }
}

/// The one user-facing name of each stored answer method, shown wherever a
/// Card setup is summarized.
public extension Interaction {
    var displayName: String {
        switch self {
        case .reveal: "Reveal"
        case .type: "Type Answer"
        case .choose: "Choose"
        case .record: "Record"
        case .audioSubmission: "Audio Submission"
        case .imageOcclusion: "Image Occlusion"
        case .cloze: "Cloze"
        case .arrange: "Arrange"
        }
    }
}
