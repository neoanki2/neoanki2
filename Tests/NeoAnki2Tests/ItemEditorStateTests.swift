import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Testing
import UniformTypeIdentifiers

@testable import NeoAnki2

@Test func itemEditorStateHydratesEveryContentKind() {
    let plain = FieldDef(name: "Plain", type: .text, isRequired: true)
    let rich = FieldDef(name: "Rich", type: .richText)
    let number = FieldDef(name: "Number", type: .number)
    let image = FieldDef(name: "Image", type: .image)
    let cloze = FieldDef(name: "Cloze", type: .cloze)
    let itemType = ItemType(name: "Mixed", fields: [plain, rich, number, image, cloze], templates: [])
    let media = MediaRef(
        kind: .image,
        assetHash: String(repeating: "a", count: 64),
        fileExtension: "png",
        altText: "A labeled diagram"
    )
    let blank = ClozeSpan(group: 1, start: 0, length: 5, hint: "first word")
    let richSpans = [Span("Bold", styles: [.bold]), Span(" text")]
    let item = Item(
        itemTypeID: itemType.id,
        fields: [
            FieldValue(fieldID: plain.id, value: .text("Question", lang: "en")),
            FieldValue(fieldID: rich.id, value: .rich(richSpans)),
            FieldValue(fieldID: number.id, value: .number(42.5)),
            FieldValue(fieldID: image.id, value: .media(media)),
            FieldValue(fieldID: cloze.id, value: .cloze("Alpha beta", blanks: [blank])),
        ]
    )

    // Pinned: numbers hydrate in the editor locale (see ItemEditorDraftTests).
    let snapshot = ItemEditorState.hydrated(from: item, itemType: itemType, locale: Locale(identifier: "en_US_POSIX"))

    #expect(snapshot.fieldSpans[plain.id] == [Span("Question")])
    #expect(snapshot.fieldSpans[rich.id] == richSpans)
    #expect(snapshot.fieldText[number.id] == "42.5")
    #expect(snapshot.fieldMedia[image.id] == media)
    #expect(snapshot.fieldMediaAltText[image.id] == "A labeled diagram")
    #expect(snapshot.fieldText[cloze.id] == "Alpha beta")
    #expect(snapshot.fieldClozeBlanks[cloze.id] == [blank])
}

@Test func itemEditorStateValidatesRequiredFieldsWithOptionalImageDescriptions() {
    let prompt = FieldDef(name: "Prompt", type: .text, isRequired: true)
    let image = FieldDef(name: "Image", type: .image)
    let audio = FieldDef(name: "Audio", type: .audio)
    let itemType = ItemType(name: "Media", fields: [prompt, image, audio], templates: [])
    let imageRef = MediaRef(
        kind: .image,
        assetHash: String(repeating: "b", count: 64),
        fileExtension: "png"
    )
    let audioRef = MediaRef(
        kind: .audio,
        assetHash: String(repeating: "c", count: 64),
        fileExtension: "mp3"
    )
    var snapshot = ItemEditorState.empty(for: itemType)

    #expect(ItemEditorState.canSave(snapshot, itemType: itemType) == false)
    snapshot.fieldSpans[prompt.id] = [Span("Question")]
    snapshot.fieldMedia[audio.id] = audioRef
    #expect(ItemEditorState.canSave(snapshot, itemType: itemType))

    snapshot.fieldMedia[image.id] = imageRef
    #expect(ItemEditorState.canSave(snapshot, itemType: itemType))
    snapshot.fieldMediaAltText[image.id] = "   "
    #expect(ItemEditorState.canSave(snapshot, itemType: itemType))
    snapshot.fieldMediaAltText[image.id] = "Map of France"
    #expect(ItemEditorState.canSave(snapshot, itemType: itemType))
}

@Test func itemEditorSnapshotUsesSharedDiscardDecision() {
    let itemType = ItemType(
        name: "Basic",
        fields: [FieldDef(name: "Prompt", type: .text, isRequired: true)],
        templates: []
    )
    let initial = ItemEditorState.empty(for: itemType)
    var changed = initial
    changed.fieldSpans[itemType.fields[0].id] = [Span("Changed")]

    #expect(EditorDecisionState.dismissalDecision(initial: initial, current: initial) == .dismiss)
    #expect(
        EditorDecisionState.dismissalDecision(initial: initial, current: changed)
            == .confirmDiscard
    )
}

@Test func mediaFieldPolicyLabelsDescriptionsAsOptional() {
    #expect(MediaIngestPolicy.descriptionPrompt(for: MediaKind.image) == "Visual description (optional)")
    #expect(MediaIngestPolicy.descriptionPrompt(for: MediaKind.gif) == "Visual description (optional)")
    #expect(MediaIngestPolicy.descriptionPrompt(for: MediaKind.audio) == "Audio description (optional)")
    #expect(MediaIngestPolicy.descriptionPrompt(for: MediaKind.video) == "Visual description (optional)")
}

@Test func mediaPickerOffersImagesForPreparationAndOtherStorageFormats() throws {
    for kind in [MediaKind.audio, .image, .gif, .video] {
        if kind == .image {
            #expect(MediaFieldPolicy.allowedContentTypes(for: kind) == [.image])
            continue
        }
        let acceptedExtensions = MediaValidation.allowedExtensions(for: kind)
        let offered = MediaFieldPolicy.allowedContentTypes(for: kind)
        #expect(offered.count == acceptedExtensions.count,
                "Every stored extension must resolve to a system content type")
        for type in offered {
            #expect(
                type.tags[.filenameExtension]?.contains(where: acceptedExtensions.contains) == true,
                "Picker offers \(type.identifier) for \(kind.rawValue), but core rejects it"
            )
        }
    }
}

@Test(arguments: [MediaKind.image, .gif])
func requiredVisualMediaNeedsAnAttachmentButNoDescription(kind: MediaKind) {
    let field = FieldDef(name: "Visual", type: kind == .image ? .image : .gif, isRequired: true)
    let type = ItemType(name: "Visual", fields: [field], templates: [])
    var draft = ItemDraftContent()
    #expect(!ItemDraftValidation.canSave(draft, itemType: type))
    draft.media[field.id] = MediaRef(kind: kind, assetHash: String(repeating: "a", count: 64), fileExtension: kind == .image ? "png" : "gif")
    for description: String? in [nil, "", "   ", "A diagram"] {
        draft.mediaDescriptions[field.id] = description
        #expect(ItemDraftValidation.canSave(draft, itemType: type))
    }
}
