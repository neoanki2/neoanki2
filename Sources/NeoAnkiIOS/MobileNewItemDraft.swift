import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures

/// The unsaved content of the mobile New Item form, kept apart from the view
/// so validation, Save enablement, and the saved fields are testable.
struct MobileNewItemDraft {
    var values: [UUID: String] = [:]
    var richValues: [UUID: [Span]] = [:]
    var mediaValues: [UUID: MediaRef] = [:]
    var mediaDescriptions: [UUID: String] = [:]
    var occlusions: [UUID: ImageOcclusionContent] = [:]
    var clozeBlanks: [UUID: [ClozeSpan]] = [:]
    var listRows: [UUID: [ItemListRow]] = [:]
    var tags: [String] = []

    var hasChanges: Bool {
        !tags.isEmpty || listRows.values.contains { !$0.isEmpty } || !occlusions.isEmpty
            || values.values.contains { !$0.isEmpty } || !richValues.isEmpty || !mediaValues.isEmpty
            || !clozeBlanks.isEmpty || mediaDescriptions.values.contains { !$0.isEmpty }
    }

    /// Clears entered content when the item type or deck changes. Tags stay.
    mutating func clearContent() {
        listRows = [:]
        values = [:]; richValues = [:]; mediaValues = [:]; mediaDescriptions = [:]; occlusions = [:]; clozeBlanks = [:]
    }

    /// The field values Save writes for `itemType`.
    func fields(for itemType: ItemType) throws -> [FieldValue] {
        var snapshot = ItemEditorState.empty(for: itemType)
        snapshot.listRows = listRows
        snapshot.fieldText = values
        snapshot.fieldMedia = mediaValues
        snapshot.fieldMediaAltText = mediaDescriptions
        snapshot.fieldClozeBlanks = clozeBlanks
        snapshot.fieldOcclusions = occlusions
        for field in itemType.fields {
            if field.type == .text {
                let input = values[field.id] ?? ""
                snapshot.fieldSpans[field.id] = input.isEmpty ? [] : [Span(input)]
            } else if field.type == .richText {
                snapshot.fieldSpans[field.id] = richValues[field.id]
            } else if field.type == .number, let raw = values[field.id], !raw.isEmpty {
                guard let number = Self.number(from: raw) else { throw ItemDraftError.invalidNumber(field.name) }
                snapshot.fieldText[field.id] = String(number)
            }
        }
        return try ItemEditorState.fields(from: snapshot, itemType: itemType)
    }

    func validationIssue(for field: FieldDef) -> String? {
        let value = (values[field.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if field.type == .imageOcclusion, let content = occlusions[field.id] {
            do { try ImageOcclusionValidation.validate(content) } catch { return error.localizedDescription }
        }
        if field.type == .number, !value.isEmpty, Self.number(from: value) == nil { return "Enter a valid number." }
        return nil
    }

    func canSave(for itemType: ItemType) -> Bool {
        var text = values
        for (id, spans) in richValues { text[id] = spans.map(\.text).joined() }
        return itemType.fields.allSatisfy { validationIssue(for: $0) == nil }
            && ItemDraftValidation.canSave(
                ItemDraftContent(text: text, media: mediaValues, mediaDescriptions: mediaDescriptions,
                                 clozeBlanks: clozeBlanks, occlusions: occlusions),
                itemType: itemType
            )
    }

    /// A description typed before or after the media is kept on the attachment.
    mutating func setMediaDescription(_ description: String, for fieldID: UUID) {
        mediaDescriptions[fieldID] = description
        if var reference = mediaValues[fieldID] {
            reference.altText = Self.altText(description)
            mediaValues[fieldID] = reference
        }
    }

    /// Attaches newly reserved media, carrying over any description already entered.
    mutating func attachMedia(_ reference: MediaRef, for fieldID: UUID) {
        var reference = reference
        let description = (mediaDescriptions[fieldID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        reference.altText = description.isEmpty ? nil : description
        mediaValues[fieldID] = reference
    }

    private static func altText(_ description: String) -> String? {
        description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : description
    }

    private static func number(from value: String) -> Double? {
        let formatter = NumberFormatter()
        formatter.locale = .current
        formatter.numberStyle = .decimal
        return formatter.number(from: value)?.doubleValue
    }
}

/// Placeholder of a media field's optional description.
func mediaDescriptionPrompt(_ type: FieldType) -> String {
    if type == .audio { return "Audio description (optional)" }
    return "Visual description (optional)"
}

/// The mobile cloze editor's Clear Blanks action and blank count.
enum ClozeSelectionPresentation {
    static func showsClearBlanks(_ blanks: [ClozeSpan]) -> Bool { !blanks.isEmpty }

    static func status(_ blanks: [ClozeSpan]) -> String {
        blanks.isEmpty ? "Select text, then make it a blank." : "\(blanks.count) \(blanks.count == 1 ? "blank" : "blanks")"
    }
}
