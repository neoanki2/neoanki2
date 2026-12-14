import NeoAnkiCore
import NeoAnkiFeatures
import Testing

/// Pins the single field-type and answer-method name tables. The Mac Studio,
/// iOS Studio, shared Card setup editor, and media placeholders each kept a
/// copy before; the iOS copy alone said "Rich text".
@Test func fieldTypeDisplayNamesAreTheOneSharedTable() {
    let names = Dictionary(uniqueKeysWithValues: FieldType.allCases.map { ($0, $0.displayName) })
    #expect(names == [
        .text: "Text",
        .richText: "Rich Text",
        .number: "Number",
        .checkbox: "Checkbox",
        .studyExercise: "Study exercise",
        .audio: "Audio",
        .image: "Image",
        .gif: "GIF",
        .video: "Video",
        .imageOcclusion: "Image Occlusion",
        .cloze: "Cloze",
        .document: "Document",
    ])
    #expect(Set(names.values).count == FieldType.allCases.count)
}

@Test func interactionDisplayNamesAreTheOneSharedTable() {
    let interactions: [Interaction] = [
        .reveal, .type, .choose, .record, .audioSubmission, .imageOcclusion, .cloze, .arrange,
    ]
    #expect(interactions.map(\.displayName) == [
        "Reveal", "Type Answer", "Choose", "Record", "Audio Submission", "Image Occlusion", "Cloze", "Arrange",
    ])
}
