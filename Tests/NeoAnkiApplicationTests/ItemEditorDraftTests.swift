import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Testing

@Suite struct ItemEditorDraftTests {
    private func fixture() -> (Item, ItemType, FieldDef, FieldDef, FieldDef) {
        let plain = FieldDef(name: "Question", type: .text, isRequired: true)
        let rich = FieldDef(name: "Explanation", type: .richText)
        let cloze = FieldDef(name: "Cloze", type: .cloze)
        let type = ItemType(name: "Shared draft", fields: [plain, rich, cloze], templates: [])
        let item = Item(itemTypeID: type.id, fields: [
            .init(fieldID: plain.id, value: .text("Який міст?", lang: "uk")),
            .init(fieldID: rich.id, value: .rich([Span("Source", styles: [.bold], link: "https://example.com")])),
            .init(fieldID: cloze.id, value: .cloze("A 🧠 B", blanks: [.init(group: 7, start: 2, length: 1, hint: "Keep")])),
        ], tags: ["Keep", "Україна"], deckID: UUID())
        return (item, type, plain, rich, cloze)
    }

    @Test func unchangedDraftRoundTripsIdentityMetadataAndEveryValue() throws {
        let (item, type, _, _, _) = fixture()
        let draft = ItemEditorDraft(item: item, itemType: type)
        #expect(!draft.hasChanges)
        #expect(draft.canSave)
        #expect(try draft.item() == item)
    }

    @Test(arguments: [false, true])
    func untouchedOptionalEmptyRepresentationsSurviveNoOpAndOtherFieldEdits(editOtherField: Bool) throws {
        let required = FieldDef(name: "Question", type: .text, isRequired: true)
        let optional = (0..<5).map { FieldDef(name: "Optional \($0)", type: $0 >= 3 ? .richText : .text) }
        let type = ItemType(name: "Empty metadata", fields: [required] + optional, templates: [])
        let values: [ContentValue] = [.text("", lang: "uk"), .empty, .text(" \t", lang: "en"), .rich([]), .rich([Span("", styles: [.bold])])]
        let item = Item(itemTypeID: type.id, fields: [.init(fieldID: required.id, value: .text("Question"))]
            + zip(optional, values).map { .init(fieldID: $0.0.id, value: $0.1) })
        var draft = ItemEditorDraft(item: item, itemType: type)
        if editOtherField { draft.setText("Corrected question", for: required.id) }
        let saved = try draft.item()
        for (field, value) in zip(optional, values) {
            #expect(saved.value(for: field.id) == value)
        }
        #expect(saved.value(for: required.id) == .text(editOtherField ? "Corrected question" : "Question"))
    }

    @Test func requiredEmptyValuesStillFailAndExplicitlyClearedOptionalValuesAreOmitted() throws {
        let (item, type, required, rich, _) = fixture()
        var cleared = ItemEditorDraft(item: item, itemType: type)
        cleared.setValue(.empty, for: rich.id)
        #expect(try cleared.item().value(for: rich.id) == nil)
        var missingRequired = ItemEditorDraft(item: item, itemType: type)
        missingRequired.setText("", for: required.id)
        #expect(throws: DatabaseError.self) { try missingRequired.item() }
    }

    @Test func bothNativeEditorsUseOneMetadataPreservingUnicodeEdit() throws {
        let (item, type, plain, rich, cloze) = fixture()
        var draft = ItemEditorDraft(item: item, itemType: type)
        draft.setText("Виправлено", for: plain.id)
        draft.setText("New A 🧠 B", for: cloze.id)
        #expect(draft.hasChanges)
        let saved = try draft.item()
        #expect(saved.id == item.id && saved.itemTypeID == item.itemTypeID)
        #expect(saved.deckID == item.deckID && saved.tags == item.tags)
        #expect(saved.value(for: plain.id) == .text("Виправлено", lang: "uk"))
        #expect(saved.value(for: rich.id) == item.value(for: rich.id))
        #expect(saved.value(for: cloze.id) == .cloze("New A 🧠 B", blanks: [.init(group: 7, start: 6, length: 1, hint: "Keep")]))
    }

    @Test func dirtyStateIncludesDeckAndRevertingContentRestoresCleanState() {
        let (item, type, plain, _, _) = fixture()
        var draft = ItemEditorDraft(item: item, itemType: type)
        draft.setText("Changed", for: plain.id)
        #expect(draft.hasChanges)
        draft.setText("Який міст?", for: plain.id)
        #expect(!draft.hasChanges)
        draft.deckID = nil
        #expect(draft.hasChanges)
        draft.deckID = item.deckID
        #expect(!draft.hasChanges)
    }

    @Test func addingRubyToTaggedPlainTextPreservesTheLanguageOnSave() throws {
        let (source, type, plain, _, _) = fixture()
        var item = source
        let index = try #require(item.fields.firstIndex { $0.fieldID == plain.id })
        item.fields[index].value = .text("田中", lang: "ja")
        var draft = ItemEditorDraft(item: item, itemType: type)
        let ruby = RubyAnnotation(reading: "たなか")
        draft.setValue(.rich([Span("田中", ruby: ruby)]), for: plain.id)
        #expect(try draft.item().value(for: plain.id) == .rich([Span("田中", ruby: ruby, language: "ja")]))
    }

    @Test func clearingAndThenReeditingClozeDoesNotLeaveShadowTextState() throws {
        let (item, type, _, _, cloze) = fixture()
        var draft = ItemEditorDraft(item: item, itemType: type)
        draft.setValue(.empty, for: cloze.id)
        #expect(draft.canSave)
        #expect(try draft.item().value(for: cloze.id) == nil)
        draft.setValue(.cloze("Brain", blanks: [.init(group: 8, start: 0, length: 5)]), for: cloze.id)
        #expect(!draft.canSave)
        #expect(draft.issues == [.missingClozeCue(cloze.id)])
        let cued: ContentValue = .cloze("Brain", blanks: [.init(group: 8, start: 0, length: 5, hint: "organ of thought")])
        draft.setValue(cued, for: cloze.id)
        #expect(draft.canSave)
        #expect(try draft.item().value(for: cloze.id) == cued)
    }

    @Test(arguments: ["none", "overlap", "overflow"])
    func clozeValidationUsesThePersistenceContractWithoutOverflow(scenario: String) {
        let (item, type, _, _, cloze) = fixture()
        var draft = ItemEditorDraft(item: item, itemType: type)
        let blanks: [ClozeSpan]
        switch scenario {
        case "none": blanks = []
        case "overlap": blanks = [.init(group: 1, start: 0, length: 3), .init(group: 2, start: 2, length: 2)]
        default: blanks = [.init(group: 1, start: Int.max, length: Int.max)]
        }
        draft.setValue(.cloze("Alpha", blanks: blanks), for: cloze.id)
        #expect(!draft.canSave)
        #expect(draft.issue(for: cloze.id) != nil)
        #expect(throws: (any Error).self) { try draft.item() }
    }

    @Test func unchangedAlternateTextRepresentationKeepsLanguageAndStyling() throws {
        let plain = FieldDef(name: "Plain", type: .text)
        let rich = FieldDef(name: "Rich", type: .richText)
        let type = ItemType(name: "Representations", fields: [plain, rich], templates: [])
        let item = Item(itemTypeID: type.id, fields: [
            .init(fieldID: plain.id, value: .rich([Span("Styled", styles: [.italic])])),
            .init(fieldID: rich.id, value: .text("Language", lang: "uk")),
        ])
        let draft = ItemEditorDraft(item: item, itemType: type)
        #expect(draft.text(for: plain.id) == "Styled")
        #expect(draft.text(for: rich.id) == "Language")
        #expect(try draft.item() == item)
    }

    @Test func formattedTextFieldsUseStableSpanEditingAndPreserveFormattingOnEdit() throws {
        let field = FieldDef(name: "Question", type: .text)
        let type = ItemType(name: "Formatted text", fields: [field], templates: [])
        let originalSpans = [Span("Kyiv ", styles: [.bold]), Span("bridge", link: "https://example.com/bridge")]
        let item = Item(itemTypeID: type.id, fields: [.init(fieldID: field.id, value: .rich(originalSpans))])
        var draft = ItemEditorDraft(item: item, itemType: type)
        #expect(draft.requiresSpanEditing(for: field.id))

        var editedSpans = originalSpans
        editedSpans[1].text += "?"
        draft.setValue(.rich(editedSpans), for: field.id)
        #expect(try draft.item().value(for: field.id) == .rich(editedSpans))
        draft.setValue(.empty, for: field.id)
        #expect(draft.requiresSpanEditing(for: field.id))
        draft.setValue(.rich([Span("Replacement")]), for: field.id)
        #expect(draft.requiresSpanEditing(for: field.id))
        #expect(try draft.item().value(for: field.id) == .text("Replacement"))
    }

    @Test func ordinaryTextKeepsPlainEditingWhileRichFieldsAndNewFormattingUseSpans() {
        let plain = FieldDef(name: "Plain", type: .text)
        let rich = FieldDef(name: "Rich", type: .richText)
        let type = ItemType(name: "Editor choices", fields: [plain, rich], templates: [])
        let item = Item(itemTypeID: type.id, fields: [.init(fieldID: plain.id, value: .text("Question", lang: "uk"))])
        var draft = ItemEditorDraft(item: item, itemType: type)
        #expect(!draft.requiresSpanEditing(for: plain.id))
        #expect(draft.requiresSpanEditing(for: rich.id))
        draft.setValue(.rich([Span("Question", styles: [.italic])]), for: plain.id)
        #expect(draft.requiresSpanEditing(for: plain.id))
        draft.setValue(.empty, for: plain.id)
        #expect(draft.requiresSpanEditing(for: plain.id))
    }

    @Test(arguments: ["NaN", "inf", "not a number"])
    func invalidNumbersAreRejectedBeforeSave(input: String) {
        let field = FieldDef(name: "Number", type: .number)
        let type = ItemType(name: "Number", fields: [field], templates: [])
        var draft = ItemEditorDraft(item: .init(itemTypeID: type.id, fields: []), itemType: type)
        draft.setText(input, for: field.id)
        #expect(!draft.canSave)
        #expect(throws: (any Error).self) { try draft.item() }
    }
    // MARK: New items and numbers

    private func numberType(required: Bool = false) -> (ItemType, FieldDef) {
        let number = FieldDef(name: "Amount", type: .number, isRequired: required)
        return (ItemType(name: "Numbers", fields: [number], templates: []), number)
    }

    @Test(arguments: [
        ("de_DE", "1,5", 1.5), ("fr_FR", "1,5", 1.5), ("uk_UA", "-0,25", -0.25),
        ("en_US", "1.5", 1.5), ("en_US", "1,500", 1500.0),
        // Canonical text still reads in a comma locale, so stored values parse.
        ("de_DE", "1.5", 1.5), ("de_DE", " 42 ", 42.0),
    ])
    func numbersAreReadInTheEditorLocale(locale: String, input: String, expected: Double) throws {
        let (type, number) = numberType()
        var draft = ItemEditorDraft(newItemOf: type, locale: Locale(identifier: locale))
        draft.setText(input, for: number.id)
        #expect(draft.issue(for: number.id) == nil)
        #expect(draft.canSave)
        #expect(draft.value(for: number.id) == .number(expected))
        #expect(try draft.item().value(for: number.id) == .number(expected))
        #expect(ItemEditorState.number(from: input, locale: Locale(identifier: locale)) == expected)
    }

    @Test func aDecimalCommaIsNotANumberWhereThePointIsTheSeparator() {
        let (type, number) = numberType()
        var draft = ItemEditorDraft(newItemOf: type, locale: Locale(identifier: "en_US"))
        draft.setText("1,5", for: number.id)
        #expect(!draft.canSave)
        #expect(draft.issue(for: number.id) == "Enter a valid number.")
    }

    @Test func storedNumbersAreShownInTheLocaleAndSurviveAnUntouchedEdit() throws {
        let (type, number) = numberType()
        let item = Item(itemTypeID: type.id, fields: [.init(fieldID: number.id, value: .number(1.234))])
        let german = Locale(identifier: "de_DE")
        var draft = ItemEditorDraft(item: item, itemType: type, locale: german)
        // Grouping-free, so "1,234" cannot be read back as 1234.
        #expect(draft.text(for: number.id) == "1,234")
        #expect(!draft.hasChanges)
        #expect(try draft.item() == item)
        draft.setValue(.number(2.5), for: number.id)
        #expect(draft.text(for: number.id) == "2,5")
        #expect(try draft.item().value(for: number.id) == .number(2.5))
        #expect(ItemEditorState.numberText(1500, locale: german) == "1500,0")
        #expect(ItemEditorState.number(from: "1500,0", locale: german) == 1500)
    }

    @Test func aNewDraftStartsEmptyCarriesTagsAndIgnoresItsDeck() throws {
        let front = FieldDef(name: "Front", type: .text, isRequired: true)
        let back = FieldDef(name: "Back", type: .text)
        let type = ItemType(name: "Basic", fields: [front, back], templates: [])
        let deck = UUID()
        var draft = ItemEditorDraft(newItemOf: type, deckID: deck)
        #expect(draft.isNew)
        #expect(!draft.hasChanges)
        #expect(!draft.canSave)
        // Unfilled required fields are not flagged on a new form; Save is disabled.
        #expect(draft.issue(for: front.id) == nil)
        draft.deckID = UUID()
        #expect(!draft.hasChanges, "Choosing a destination deck is not content")

        let tagged = ItemEditorDraft(newItemOf: type, tags: ["Carried"])
        #expect(tagged.hasChanges)

        draft.setText("swift", for: front.id)
        draft.snapshot.tags = ["Keep"]
        #expect(draft.canSave)
        let saved = try draft.item()
        #expect(saved.fields == [.init(fieldID: front.id, value: .text("swift"))])
        #expect(saved.tags == ["Keep"])
        #expect(draft.duplicateCandidate?.fields == saved.fields)

        draft.clearContent()
        #expect(draft.text(for: front.id).isEmpty)
        #expect(draft.snapshot.tags == ["Keep"])
    }

    @Test func anEditStillFlagsAClearedRequiredField() {
        let front = FieldDef(name: "Front", type: .text, isRequired: true)
        let type = ItemType(name: "Basic", fields: [front], templates: [])
        let item = Item(itemTypeID: type.id, fields: [.init(fieldID: front.id, value: .text("swift"))])
        var draft = ItemEditorDraft(item: item, itemType: type)
        #expect(draft.duplicateCandidate == nil, "Only new items look for duplicates")
        draft.setText("", for: front.id)
        #expect(draft.issue(for: front.id) == "This field is required.")
    }

    @Test func aMediaDescriptionIsKeptBeforeAttachingAndAfterRemoving() throws {
        let photo = FieldDef(name: "Photo", type: .image)
        let type = ItemType(name: "Photos", fields: [photo], templates: [])
        var draft = ItemEditorDraft(newItemOf: type)
        draft.setMediaDescription("An oak", for: photo.id)
        let reference = MediaRef(kind: .image, assetHash: String(repeating: "a", count: 64), fileExtension: "png")
        draft.attachMedia(reference, for: photo.id)
        #expect(draft.snapshot.fieldMedia[photo.id]?.altText == "An oak")
        draft.setMediaDescription("An oak tree", for: photo.id)
        #expect(draft.snapshot.fieldMedia[photo.id]?.altText == "An oak tree")
        draft.setMediaDescription("  ", for: photo.id)
        #expect(draft.snapshot.fieldMedia[photo.id]?.altText == nil)
        draft.setMediaDescription("An oak tree", for: photo.id)
        draft.removeMedia(for: photo.id)
        #expect(draft.snapshot.fieldMedia[photo.id] == nil)
        #expect(draft.snapshot.fieldMediaAltText[photo.id] == "An oak tree")
        #expect(try draft.item().value(for: photo.id) == nil)
    }

    /// The shared field editor writes the snapshot directly; its helpers
    /// match the draft's own edits, and an emptied document is no value.
    @Test func snapshotFieldEditsMatchTheDraftAndAnEmptiedDocumentIsUnchanged() throws {
        let text = FieldDef(name: "Front", type: .text, isRequired: true)
        let flag = FieldDef(name: "Flag", type: .checkbox)
        let lesson = FieldDef(name: "Lesson", type: .document)
        let type = ItemType(name: "Snapshot", fields: [text, flag, lesson], templates: [])
        var draft = ItemEditorDraft(newItemOf: type)
        var viaDraft = draft
        draft.snapshot.setPlainText("Bridge", for: text.id)
        draft.snapshot.setChecked(true, for: flag.id)
        viaDraft.setText("Bridge", for: text.id)
        viaDraft.setValue(.checkbox(true), for: flag.id)
        #expect(draft.snapshot == viaDraft.snapshot)
        #expect(draft.snapshot.text(for: text.id) == "Bridge")
        #expect(draft.snapshot.isChecked(flag.id))

        let document = RichDocument(blocks: [.paragraph([.span(Span("Intro"))])])
        draft.snapshot.setDocument(document, for: lesson.id)
        #expect(draft.value(for: lesson.id) == .document(document))
        #expect(try draft.item().value(for: lesson.id) == .document(document))
        draft.snapshot.setDocument(RichDocument(), for: lesson.id)
        #expect(draft.snapshot.fieldDocuments[lesson.id] == nil)
        #expect(draft.snapshot.document(for: lesson.id) == RichDocument())
        #expect(draft.snapshot == viaDraft.snapshot)
    }
}
