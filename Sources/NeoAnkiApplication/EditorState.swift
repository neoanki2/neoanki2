import Foundation
import NeoAnkiCore

public enum EditorDismissalDecision: Sendable, Equatable {
    case dismiss
    case confirmDiscard
}

public enum EditorDecisionState {
    public static func dismissalDecision<Draft: Equatable>(
        initial: Draft,
        current: Draft
    ) -> EditorDismissalDecision {
        initial == current ? .dismiss : .confirmDiscard
    }
}

public struct ItemEditorSnapshot: Sendable, Equatable {
    public var fieldSpans: [UUID: [Span]]
    public var fieldText: [UUID: String]
    public var fieldMedia: [UUID: MediaRef]
    public var fieldMediaAltText: [UUID: String]
    public var fieldOcclusions: [UUID: ImageOcclusionContent]
    public var listRows: [UUID: [ItemListRow]]
    public var fieldClozeBlanks: [UUID: [ClozeSpan]]
    public var fieldDocuments: [UUID: RichDocument]
    /// Organizational labels. They never affect generated cards.
    public var tags: [String]

    public init(
        fieldSpans: [UUID: [Span]],
        fieldText: [UUID: String],
        fieldMedia: [UUID: MediaRef],
        fieldMediaAltText: [UUID: String],
        fieldClozeBlanks: [UUID: [ClozeSpan]],
        fieldOcclusions: [UUID: ImageOcclusionContent] = [:],
        listRows: [UUID: [ItemListRow]] = [:],
        fieldDocuments: [UUID: RichDocument] = [:],
        tags: [String] = []
    ) {
        self.tags = tags
        self.fieldDocuments = fieldDocuments
        self.listRows = listRows
        self.fieldSpans = fieldSpans
        self.fieldText = fieldText
        self.fieldMedia = fieldMedia
        self.fieldMediaAltText = fieldMediaAltText
        self.fieldOcclusions = fieldOcclusions
        self.fieldClozeBlanks = fieldClozeBlanks
    }
}

/// Field-level reads and writes every native item editor shares, keyed by
/// field identifier. They edit the snapshot as entered, without validating
/// or converting; `ItemEditorState.fields(from:itemType:)` does that on Save.
public extension ItemEditorSnapshot {
    /// The text a field shows: its spans joined, or its stored text.
    func text(for fieldID: UUID) -> String {
        if let spans = fieldSpans[fieldID] { return spans.map(\.text).joined() }
        return fieldText[fieldID, default: ""]
    }

    /// Replaces a text or rich-text field with one unformatted run.
    mutating func setPlainText(_ text: String, for fieldID: UUID) {
        fieldSpans[fieldID] = text.isEmpty ? [] : [Span(text)]
    }

    func isChecked(_ fieldID: UUID) -> Bool { fieldText[fieldID] == "true" }

    mutating func setChecked(_ checked: Bool, for fieldID: UUID) { fieldText[fieldID] = String(checked) }

    /// An empty document is stored as no value, so adding and then removing
    /// every block leaves the draft unchanged.
    func document(for fieldID: UUID) -> RichDocument { fieldDocuments[fieldID] ?? RichDocument() }

    mutating func setDocument(_ document: RichDocument, for fieldID: UUID) {
        fieldDocuments[fieldID] = document.blocks.isEmpty ? nil : document
    }

    /// A description typed before or after the media is kept on the attachment.
    mutating func setMediaDescription(_ description: String, for fieldID: UUID) {
        fieldMediaAltText[fieldID] = description
        if var reference = fieldMedia[fieldID] {
            reference.altText = Self.altText(description)
            fieldMedia[fieldID] = reference
        }
    }

    /// Attaches newly reserved media, carrying over any description already entered.
    mutating func attachMedia(_ reference: MediaRef, for fieldID: UUID) {
        var reference = reference
        reference.altText = Self.altText(fieldMediaAltText[fieldID, default: ""])
        fieldMedia[fieldID] = reference
    }

    /// Removes the attachment. The description stays for a replacement.
    mutating func removeMedia(for fieldID: UUID) {
        fieldMedia[fieldID] = nil
    }

    private static func altText(_ description: String) -> String? {
        description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : description
    }
}

public enum ItemEditorState {
    public static func empty(for itemType: ItemType?) -> ItemEditorSnapshot {
        guard let itemType else {
            return ItemEditorSnapshot(
                fieldSpans: [:], fieldText: [:], fieldMedia: [:],
                fieldMediaAltText: [:], fieldClozeBlanks: [:]
            )
        }
        return ItemEditorSnapshot(
            fieldSpans: Dictionary(uniqueKeysWithValues: itemType.fields
                .filter { $0.type == .text || $0.type == .richText }.map { ($0.id, []) }),
            fieldText: Dictionary(uniqueKeysWithValues: itemType.fields
                .filter { $0.type == .number || $0.type == .cloze }.map { ($0.id, "") }),
            fieldMedia: [:],
            fieldMediaAltText: [:],
            fieldClozeBlanks: Dictionary(uniqueKeysWithValues: itemType.fields
                .filter { $0.type == .cloze }.map { ($0.id, []) })
        )
    }

    /// Reads a number the way the person typed it: in their locale first
    /// (`1,5` with a comma decimal separator, `1,500` with comma grouping),
    /// then as canonical `Double` text (`1.5`) so stored and pasted values
    /// still parse. Non-finite values are not numbers a field can hold.
    public static func number(from text: String, locale: Locale = .current) -> Double? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        let number = formatter.number(from: input)?.doubleValue ?? Double(input)
        return number.flatMap { $0.isFinite ? $0 : nil }
    }

    /// Editable text for a stored number: the shortest exact representation,
    /// written with the locale's decimal separator and no grouping, so it
    /// reads naturally and parses back to the same value.
    public static func numberText(_ number: Double, locale: Locale = .current) -> String {
        let text = String(number)
        let separator = locale.decimalSeparator ?? "."
        return separator == "." ? text : text.replacingOccurrences(of: ".", with: separator)
    }

    public static func hydrated(from item: Item, itemType: ItemType, locale: Locale = .current) -> ItemEditorSnapshot {
        var snapshot = empty(for: itemType)
        snapshot.tags = item.tags
        snapshot.listRows = Dictionary(uniqueKeysWithValues: itemType.lists.filter { $0.sharedRows == nil }.map { ($0.id, $0.rows(in: item)) })
        for field in itemType.fields {
            guard let value = item.value(for: field.id) else { continue }
            switch value {
            case let .text(text, _): snapshot.fieldSpans[field.id] = text.isEmpty ? [] : [Span(text)]
            case let .rich(spans): snapshot.fieldSpans[field.id] = spans
            case let .number(number): snapshot.fieldText[field.id] = numberText(number, locale: locale)
            case let .studyExercise(exercise): snapshot.fieldText[field.id] = exercise.editorText
            case let .media(reference):
                snapshot.fieldMedia[field.id] = reference
                snapshot.fieldMediaAltText[field.id] = reference.altText ?? ""
            case let .cloze(text, blanks):
                snapshot.fieldText[field.id] = text
                snapshot.fieldClozeBlanks[field.id] = blanks
            case let .imageOcclusion(content): snapshot.fieldOcclusions[field.id] = content
            case let .checkbox(checked): snapshot.fieldText[field.id] = String(checked)
            case let .document(document): snapshot.fieldDocuments[field.id] = document
            case .rows, .empty: break
            }
        }
        return snapshot
    }

    public static func canSave(_ snapshot: ItemEditorSnapshot, itemType: ItemType?, locale: Locale = .current) -> Bool {
        guard let itemType else { return false }
        return issues(snapshot, itemType: itemType, locale: locale).isEmpty
    }

    public static func issues(
        _ snapshot: ItemEditorSnapshot,
        itemType: ItemType,
        preserving previous: Item? = nil,
        locale: Locale = .current
    ) -> [ItemDraftValidationIssue] {
        var text = snapshot.fieldText
        for (fieldID, spans) in snapshot.fieldSpans {
            text[fieldID] = spans.map(\.text).joined()
        }
        // Validation reads canonical numbers; localized input is converted
        // here so every editor accepts what its person can type.
        for field in itemType.fields where field.type == .number {
            if let input = text[field.id], let number = ItemEditorState.number(from: input, locale: locale) {
                text[field.id] = String(number)
            }
        }
        var content = ItemDraftContent(
            text: text,
            media: snapshot.fieldMedia,
            mediaDescriptions: snapshot.fieldMediaAltText,
            clozeBlanks: snapshot.fieldClozeBlanks,
            occlusions: snapshot.fieldOcclusions
        )
        content.documents = snapshot.fieldDocuments
        return ItemDraftValidation.issues(in: content, itemType: itemType, preserving: previous)
    }

    /// One codec for native editors. Identity and metadata are supplied by the
    /// original item rather than reconstructed independently by each platform.
    public static func fields(
        from snapshot: ItemEditorSnapshot,
        itemType: ItemType,
        preserving original: Item? = nil,
        locale: Locale = .current
    ) throws -> [FieldValue] {
        for issue in issues(snapshot, itemType: itemType, preserving: original, locale: locale) {
            if case let .invalidValue(id) = issue {
                let name = itemType.fields.first { $0.id == id }?.name ?? "this field"
                throw DatabaseError.invalidItem("Enter a valid value for \(name).")
            }
            if case let .missingClozeCue(id) = issue {
                let name = itemType.sourceField(id)?.name ?? "this field"
                throw DatabaseError.invalidItem("Add a cue for each cloze gap in “\(name)”.")
            }
        }
        let initial = original.map { hydrated(from: $0, itemType: itemType, locale: locale) }
        let scalars = try itemType.fields.compactMap { field -> FieldValue? in
            var value: ContentValue
            switch field.type {
            case .text, .richText:
                var spans = snapshot.fieldSpans[field.id, default: []]
                if case let .text(_, language?)? = original?.value(for: field.id) {
                    for index in spans.indices where spans[index].language == nil {
                        spans[index].language = language
                    }
                }
                value = field.contentValue(from: spans)
            case .studyExercise:
                let input = snapshot.fieldText[field.id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
                value = input.isEmpty ? .empty : .studyExercise(try StudyExercise(editorText: input))
            case .checkbox:
                value = snapshot.fieldText[field.id].map { .checkbox($0 == "true") } ?? (field.isRequired ? .checkbox(false) : .empty)
            case .number:
                let input = snapshot.fieldText[field.id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
                if input.isEmpty { value = .empty }
                else {
                    guard let number = ItemEditorState.number(from: input, locale: locale) else {
                        throw DatabaseError.invalidItem("Enter a finite number for \(field.name).")
                    }
                    value = .number(number)
                }
            case .audio, .image, .gif, .video:
                if var reference = snapshot.fieldMedia[field.id] {
                    let description = snapshot.fieldMediaAltText[field.id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
                    reference.altText = description.isEmpty ? nil : description
                    value = field.contentValue(from: reference)
                } else { value = .empty }
            case .imageOcclusion:
                if let content = snapshot.fieldOcclusions[field.id] {
                    try ImageOcclusionValidation.validate(content)
                    value = .imageOcclusion(content)
                } else { value = .empty }
            case .cloze:
                let text = snapshot.fieldText[field.id, default: ""]
                let blanks = snapshot.fieldClozeBlanks[field.id, default: []]
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && blanks.isEmpty { value = .empty }
                else {
                    try ClozeValidation.validate(text: text, blanks: blanks)
                    value = .cloze(text, blanks: blanks)
                }
            case .document:
                value = snapshot.fieldDocuments[field.id].map(ContentValue.document) ?? .empty
            }
            if value.isEmpty, field.isRequired { throw DatabaseError.requiredFieldEmpty(field.name) }
            if let originalValue = original?.value(for: field.id), let initial,
               fieldIsUnchanged(field, snapshot, initial) {
                return FieldValue(fieldID: field.id, value: originalValue)
            }
            if value.isEmpty { return nil }
            return FieldValue(fieldID: field.id, value: value)
        }
        return scalars + itemType.lists.filter { $0.sharedRows == nil }.compactMap { list in
            guard let rows = snapshot.listRows[list.id], !rows.isEmpty else { return nil }
            return FieldValue(fieldID: list.id, value: .rows(rows))
        }
    }

    private static func fieldIsUnchanged(_ field: FieldDef, _ current: ItemEditorSnapshot, _ initial: ItemEditorSnapshot) -> Bool {
        switch field.type {
        case .text, .richText: current.fieldSpans[field.id] == initial.fieldSpans[field.id]
        case .number, .studyExercise, .checkbox: current.fieldText[field.id] == initial.fieldText[field.id]
        case .cloze:
            current.fieldText[field.id] == initial.fieldText[field.id]
                && current.fieldClozeBlanks[field.id] == initial.fieldClozeBlanks[field.id]
        case .audio, .image, .gif, .video:
            current.fieldMedia[field.id] == initial.fieldMedia[field.id]
                && current.fieldMediaAltText[field.id] == initial.fieldMediaAltText[field.id]
        case .imageOcclusion: current.fieldOcclusions[field.id] == initial.fieldOcclusions[field.id]
        case .document: current.fieldDocuments[field.id] == initial.fieldDocuments[field.id]
        }
    }
}

/// A native card-editing draft with no view, repository, or platform dependency.
/// The same draft serves a new item and an edit of a saved one.
public struct ItemEditorDraft: Sendable, Equatable {
    public let original: Item
    public let itemType: ItemType
    public var snapshot: ItemEditorSnapshot
    public var deckID: UUID?
    /// True for a draft that has not been saved yet.
    public let isNew: Bool
    /// Numbers are shown and read in this locale.
    public let locale: Locale
    private let initialSnapshot: ItemEditorSnapshot
    private var spanEditingFields: Set<UUID>

    public init(item: Item, itemType: ItemType, locale: Locale = .current) {
        let snapshot = ItemEditorState.hydrated(from: item, itemType: itemType, locale: locale)
        self.init(original: item, itemType: itemType, snapshot: snapshot, initial: snapshot, isNew: false, locale: locale)
    }

    /// An empty draft for a new item of `itemType`. Tags carried over from an
    /// earlier draft count as entered changes.
    public init(newItemOf itemType: ItemType, deckID: UUID? = nil, tags: [String] = [], locale: Locale = .current) {
        let empty = ItemEditorState.empty(for: itemType)
        var snapshot = empty
        snapshot.tags = tags
        self.init(original: Item(itemTypeID: itemType.id, fields: [], deckID: deckID), itemType: itemType,
                  snapshot: snapshot, initial: empty, isNew: true, locale: locale)
    }

    private init(original: Item, itemType: ItemType, snapshot: ItemEditorSnapshot, initial: ItemEditorSnapshot,
                 isNew: Bool, locale: Locale) {
        self.original = original
        self.itemType = itemType
        self.snapshot = snapshot
        self.initialSnapshot = initial
        self.isNew = isNew
        self.locale = locale
        self.deckID = original.deckID
        self.spanEditingFields = Set(itemType.fields.filter {
            $0.type == .richText || snapshot.fieldSpans[$0.id, default: []].contains(where: \.hasFormatting)
        }.map(\.id))
    }

    /// A new item's deck is a destination, not content, so moving an unsaved
    /// draft between decks is not a change to discard.
    public var hasChanges: Bool { snapshot != initialSnapshot || (!isNew && deckID != original.deckID) }
    public var issues: [ItemDraftValidationIssue] {
        ItemEditorState.issues(snapshot, itemType: itemType, preserving: isNew ? nil : original, locale: locale)
    }
    public var canSave: Bool { issues.isEmpty }

    /// Clears every entered value, keeping tags, which never depend on the
    /// item type. Used when a new draft changes type or deck.
    public mutating func clearContent() {
        let tags = snapshot.tags
        snapshot = ItemEditorState.empty(for: itemType)
        snapshot.tags = tags
    }

    /// The new item this draft would save, for the duplicate lookup only.
    public var duplicateCandidate: Item? {
        isNew ? AddItemDraftPolicy.duplicateCandidate(snapshot, itemType: itemType, locale: locale) : nil
    }

    /// Formatting is valid in a text field as well as a rich-text field. Once
    /// span editing is needed, retain it even after clearing the field so the
    /// native editor does not change underneath an active editing session.
    public func requiresSpanEditing(for fieldID: UUID) -> Bool {
        spanEditingFields.contains(fieldID)
    }

    public func item() throws -> Item {
        var result = original
        result.deckID = deckID
        result.tags = snapshot.tags
        result.fields = try ItemEditorState.fields(
            from: snapshot, itemType: itemType, preserving: isNew ? nil : original, locale: locale
        )
        return result
    }

    public func text(for fieldID: UUID) -> String { snapshot.text(for: fieldID) }

    /// A projection of an editable value, including incomplete input. Validation
    /// and persistence conversion happen only in item(), never while rendering.
    public func value(for fieldID: UUID) -> ContentValue {
        guard let field = itemType.fields.first(where: { $0.id == fieldID }) else { return .empty }
        switch field.type {
        case .text, .richText:
            let spans = snapshot.fieldSpans[fieldID, default: []]
            if field.type == .text, spans.allSatisfy({ !$0.hasFormatting }) {
                let language: String? = if case let .text(_, language)? = original.value(for: fieldID) { language } else { nil }
                return .text(spans.map(\.text).joined(), lang: language)
            }
            return .rich(spans)
        case .studyExercise:
            return (try? StudyExercise(editorText: snapshot.fieldText[fieldID, default: ""])).map(ContentValue.studyExercise) ?? .empty
        case .checkbox:
            return .checkbox(snapshot.isChecked(fieldID))
        case .number:
            return ItemEditorState.number(from: snapshot.fieldText[fieldID, default: ""], locale: locale)
                .map(ContentValue.number) ?? .empty
        case .cloze:
            return .cloze(snapshot.fieldText[fieldID, default: ""], blanks: snapshot.fieldClozeBlanks[fieldID, default: []])
        case .imageOcclusion: return snapshot.fieldOcclusions[fieldID].map(ContentValue.imageOcclusion) ?? .empty
        case .document: return snapshot.fieldDocuments[fieldID].map(ContentValue.document) ?? .empty
        case .audio, .image, .gif, .video:
            guard var reference = snapshot.fieldMedia[fieldID] else { return .empty }
            reference.altText = snapshot.fieldMediaAltText[fieldID]
            return .media(reference)
        }
    }

    public mutating func setText(_ text: String, for fieldID: UUID) {
        guard let field = itemType.fields.first(where: { $0.id == fieldID }) else { return }
        switch field.type {
        case .text, .richText: snapshot.setPlainText(text, for: fieldID)
        case .cloze:
            let previous = snapshot.fieldText[fieldID, default: ""]
            snapshot.fieldClozeBlanks[fieldID] = ClozeSpanRebaser.rebase(
                spans: snapshot.fieldClozeBlanks[fieldID, default: []], from: previous, to: text).spans
            snapshot.fieldText[fieldID] = text
        case .number, .studyExercise, .checkbox: snapshot.fieldText[fieldID] = text
        default: break
        }
    }

    public mutating func setValue(_ value: ContentValue, for fieldID: UUID) {
        switch value {
        case let .text(text, _): setText(text, for: fieldID)
        case let .rich(spans):
            snapshot.fieldSpans[fieldID] = spans
            if spans.contains(where: \.hasFormatting) { spanEditingFields.insert(fieldID) }
        case let .number(number): snapshot.fieldText[fieldID] = ItemEditorState.numberText(number, locale: locale)
        case let .studyExercise(exercise): snapshot.fieldText[fieldID] = exercise.editorText
        case let .cloze(text, blanks):
            snapshot.fieldText[fieldID] = text
            snapshot.fieldClozeBlanks[fieldID] = blanks
        case let .media(reference):
            snapshot.fieldMedia[fieldID] = reference
            snapshot.fieldMediaAltText[fieldID] = reference.altText ?? ""
        case let .imageOcclusion(content): snapshot.fieldOcclusions[fieldID] = content
        case let .rows(rows): snapshot.listRows[fieldID] = rows
        case let .checkbox(checked): snapshot.setChecked(checked, for: fieldID)
        case let .document(document): snapshot.setDocument(document, for: fieldID)
        case .empty:
            let type = itemType.fields.first(where: { $0.id == fieldID })?.type
            snapshot.fieldSpans[fieldID] = type == .text || type == .richText ? [] : nil
            snapshot.fieldText[fieldID] = type == .number || type == .cloze || type == .studyExercise ? "" : nil
            snapshot.fieldMedia[fieldID] = nil
            snapshot.fieldMediaAltText[fieldID] = nil
            snapshot.fieldClozeBlanks[fieldID] = type == .cloze ? [] : nil
            snapshot.fieldOcclusions[fieldID] = nil
            snapshot.fieldDocuments[fieldID] = nil
        }
    }

    public mutating func setMediaDescription(_ description: String, for fieldID: UUID) {
        snapshot.setMediaDescription(description, for: fieldID)
    }

    public mutating func attachMedia(_ reference: MediaRef, for fieldID: UUID) {
        snapshot.attachMedia(reference, for: fieldID)
    }

    public mutating func removeMedia(for fieldID: UUID) { snapshot.removeMedia(for: fieldID) }

    /// The message an editor shows under a field. A new draft does not flag
    /// required fields that are simply not filled in yet: Save stays disabled
    /// and the field is already marked Required.
    public func issue(for fieldID: UUID) -> String? {
        guard let issue = issues.first(where: {
            switch $0 {
            case .missingRequiredField(let id): !isNew && id == fieldID
            case .missingMediaDescription(let id), .invalidCloze(let id), .missingClozeCue(let id),
                 .invalidOcclusion(let id), .invalidValue(let id): id == fieldID
            }
        }) else { return nil }
        switch issue {
        case .missingRequiredField: return "This field is required."
        case .missingMediaDescription: return "Add a description."
        case .invalidCloze: return "Mark valid, non-overlapping blanks in the cloze text."
        case .missingClozeCue: return "Add a cue for each cloze gap."
        case .invalidOcclusion: return "Draw valid image masks before saving."
        case .invalidValue:
            let isNumber = itemType.fields.first { $0.id == fieldID }?.type == .number
            return isNumber ? "Enter a valid number." : "Enter a valid value for this field."
        }
    }
}
