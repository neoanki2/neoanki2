import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

private let imageHash = String(repeating: "a", count: 64)
private let audioHash = String(repeating: "b", count: 64)

private func image(_ id: UUID = UUID()) -> MediaRef {
    MediaRef(id: id, kind: .image, assetHash: imageHash, fileExtension: "png", altText: "A map")
}

private func audio(_ id: UUID = UUID()) -> MediaRef {
    MediaRef(id: id, kind: .audio, assetHash: audioHash, fileExtension: "mp3", durationMs: 1_200)
}

private func text(_ value: String, link: String? = nil, ruby: RubyAnnotation? = nil) -> DocumentInline {
    .span(Span(value, link: link, ruby: ruby))
}

/// Every block type, nested containers, and a table with row and column spans.
func sampleRichDocument() -> RichDocument {
    RichDocument(blocks: [
        .heading([text("Particles")], level: 1, number: 2),
        .paragraph([text("Use "), .span(Span("は", styles: [.bold], ruby: RubyAnnotation(reading: "わ", visibility: .onDemand),
                                              language: "ja")), text(" for topics.")], alignment: .center),
        .list(style: .decimal, start: 3, items: [
            [.paragraph([text("First")])],
            [.paragraph([text("Second")]), .list(style: .bullet, items: [[.paragraph([text("Nested")])]])],
        ]),
        .table(rows: [
            DocumentTableRow(cells: [
                DocumentTableCell([text("Form")], isHeader: true, rowSpan: 2),
                DocumentTableCell([text("Meaning")], isHeader: true, columnSpan: 2, alignment: .center),
            ]),
            DocumentTableRow(cells: [DocumentTableCell([text("Plain")]), DocumentTableCell([text("Polite")])]),
            DocumentTableRow(cells: [DocumentTableCell([text("は")]), DocumentTableCell([text("topic")]),
                                     DocumentTableCell(blocks: [.divider], alignment: .trailing)]),
        ]),
        .callout(kind: .incorrect, title: [text("Avoid")], blocks: [.paragraph([text("私が学生です。")])]),
        .callout(kind: .note, blocks: [.paragraph([text("No title")])]),
        .example(sentence: [text("猫が好きです。"), .audio(audio())], translation: [text("I like cats.")], audio: audio()),
        .example(sentence: [text("Only a sentence")]),
        .media(image(), caption: [text("Where it is spoken")]),
        .media(image()),
        .collapsible(title: [text("More")], blocks: [.paragraph([text("Hidden "), text("link", link: "https://example.com")])]),
        .divider,
    ])
}

@Test func richDocumentEveryBlockTypeRoundTripsThroughCodable() throws {
    let document = sampleRichDocument()
    let encoded = try JSONEncoder().encode(ContentValue.document(document))
    #expect(try JSONDecoder().decode(ContentValue.self, from: encoded) == .document(document))
    // Defaults are omitted, so the canonical encoding is stable.
    let sorted = JSONEncoder()
    sorted.outputFormatting = [.sortedKeys]
    let canonical = try sorted.encode(document)
    #expect(try sorted.encode(try JSONDecoder().decode(RichDocument.self, from: canonical)) == canonical)
    #expect(!String(decoding: canonical, as: UTF8.self).contains(#""rowSpan":1"#))
    #expect(!String(decoding: canonical, as: UTF8.self).contains(#""alignment":"leading""#))
    try RichDocumentValidation.validate(document)
}

@Test func rubyWithoutVisibilityDecodesAsAlwaysAndKeepsItsEncoding() throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let legacy = Data(#"{"rich":{"_0":[{"ruby":{"reading":"たなか"},"styles":[],"text":"田中"}]}}"#.utf8)
    let decoded = try JSONDecoder().decode(ContentValue.self, from: legacy)
    guard case let .rich(spans) = decoded else { Issue.record("Expected rich text"); return }
    #expect(spans.first?.ruby?.visibility == .always)
    #expect(try encoder.encode(decoded) == legacy)

    let onDemand = RubyAnnotation(reading: "たなか", visibility: .onDemand)
    let data = try encoder.encode(onDemand)
    #expect(String(decoding: data, as: UTF8.self) == #"{"reading":"たなか","visibility":"onDemand"}"#)
    #expect(try JSONDecoder().decode(RubyAnnotation.self, from: data) == onDemand)
}

@Test func richDocumentPlainTextAndSearchProjectionIncludeNestedText() {
    let document = sampleRichDocument()
    let plain = document.plainText
    for fragment in ["Particles", "Nested", "Meaning", "私が学生です。", "I like cats.", "Where it is spoken", "Hidden link"] {
        #expect(plain.contains(fragment))
    }
    #expect(ItemSearchIndexEntry.searchableText(.document(document)) == plain)
    #expect(ContentValue.document(RichDocument(blocks: [.divider, .paragraph([text("  ")])])).isEmpty)
    #expect(!ContentValue.document(RichDocument(blocks: [.media(image())])).isEmpty)
}

@Test func richDocumentIdentityIgnoresMediaReferenceIdentifiers() {
    let first = RichDocument(blocks: [.media(image(UUID()))])
    let second = RichDocument(blocks: [.media(image(UUID()))])
    let different = RichDocument(blocks: [.media(MediaRef(kind: .image, assetHash: String(repeating: "c", count: 64),
                                                          fileExtension: "png", altText: "A map"))])
    #expect(ItemSearchIndexEntry.identityText(.document(first)) == ItemSearchIndexEntry.identityText(.document(second)))
    #expect(ItemSearchIndexEntry.identityText(.document(first)) != ItemSearchIndexEntry.identityText(.document(different)))
}

@Test func documentMediaReferencesAreListedAndRewrittenInReadingOrder() {
    let document = sampleRichDocument()
    let value = ContentValue.document(document)
    #expect(value.mediaReferences.map(\.kind) == [.audio, .audio, .image, .image])
    #expect(value.mediaReferences == document.mediaReferences)
    let reservation = UUID()
    let mapped = value.mappingMediaReferences { $0.attachingReservation(reservation) }
    #expect(mapped.mediaReferences.allSatisfy { $0.reservationID == reservation })
    #expect(ContentValue.media(image()).mediaReferences.count == 1)
    #expect(ContentValue.text("plain").mediaReferences.isEmpty)
}

// MARK: - Validation limits

private func expectInvalid(_ document: RichDocument, pointer: String, sourceLocation: SourceLocation = #_sourceLocation) {
    do {
        try RichDocumentValidation.validate(document)
        Issue.record("Expected the document to be rejected", sourceLocation: sourceLocation)
    } catch let error as RichDocumentValidationError {
        #expect(error.pointer == pointer, sourceLocation: sourceLocation)
    } catch {
        Issue.record("Unexpected error \(error)", sourceLocation: sourceLocation)
    }
}

@Test func richDocumentValidationRejectsExcessiveNesting() {
    var blocks: [DocumentBlock] = [.paragraph([text("deep")])]
    for _ in 0..<(RichDocumentValidation.maximumDepth - 1) { blocks = [.callout(kind: .note, blocks: blocks)] }
    #expect(RichDocumentValidation.isValid(RichDocument(blocks: blocks)))
    let tooDeep = RichDocument(blocks: [.collapsible(title: [text("x")], blocks: blocks)])
    let pointer = "/blocks/0" + String(repeating: "/blocks/0", count: RichDocumentValidation.maximumDepth - 1) + "/blocks"
    expectInvalid(tooDeep, pointer: pointer)
}

@Test func richDocumentValidationRejectsTooManyNodesAndBytes() {
    let atLimit = RichDocument(blocks: Array(repeating: .divider, count: RichDocumentValidation.maximumNodes))
    #expect(RichDocumentValidation.isValid(atLimit))
    expectInvalid(RichDocument(blocks: atLimit.blocks + [.divider]), pointer: "/blocks/\(RichDocumentValidation.maximumNodes)")
    // List items and table cells count toward the same budget.
    let items = Array(repeating: [DocumentBlock](), count: RichDocumentValidation.maximumNodes)
    expectInvalid(RichDocument(blocks: [.list(style: .bullet, items: items)]),
                  pointer: "/blocks/0/items/\(RichDocumentValidation.maximumNodes - 1)")

    let large = String(repeating: "x", count: RichDocumentValidation.maximumEncodedBytes)
    expectInvalid(RichDocument(blocks: [.paragraph([text(large)])]), pointer: "")
    let inlines = Array(repeating: text("a"), count: RichDocumentValidation.maximumInlines + 1)
    expectInvalid(RichDocument(blocks: [.paragraph(inlines)]), pointer: "/blocks/0/inlines")
}

@Test func richDocumentValidationChecksHeadingsAndLists() {
    expectInvalid(RichDocument(blocks: [.heading([text("H")], level: 0)]), pointer: "/blocks/0/level")
    expectInvalid(RichDocument(blocks: [.heading([text("H")], level: 4)]), pointer: "/blocks/0/level")
    expectInvalid(RichDocument(blocks: [.heading([text("H")], level: 2, number: 0)]), pointer: "/blocks/0/number")
    expectInvalid(RichDocument(blocks: [.list(style: .decimal, start: 0, items: [[]])]), pointer: "/blocks/0/start")
    expectInvalid(RichDocument(blocks: [.list(style: .bullet, items: [])]), pointer: "/blocks/0/items")
    #expect(RichDocumentValidation.isValid(RichDocument(blocks: [.heading([text("H")], level: 3, number: 12)])))
}

@Test func richDocumentValidationKeepsTableSpansInsideTheTable() {
    func table(_ rows: [[DocumentTableCell]]) -> RichDocument {
        RichDocument(blocks: [.table(rows: rows.map(DocumentTableRow.init(cells:)))])
    }
    let cell = DocumentTableCell([text("x")])
    expectInvalid(table([]), pointer: "/blocks/0/rows")
    expectInvalid(RichDocument(blocks: [.table(rows: Array(repeating: DocumentTableRow(cells: [cell]),
                                                           count: RichDocumentValidation.maximumTableRows + 1))]),
                  pointer: "/blocks/0/rows")
    expectInvalid(table([[DocumentTableCell([text("x")], rowSpan: 2)]]), pointer: "/blocks/0/rows/0/cells/0/rowSpan")
    expectInvalid(table([[DocumentTableCell([text("x")], columnSpan: 0)]]), pointer: "/blocks/0/rows/0/cells/0/columnSpan")
    expectInvalid(table([[cell, cell], [cell, DocumentTableCell([text("x")], columnSpan: 2)]]),
                  pointer: "/blocks/0/rows/1/cells/1/columnSpan")
    expectInvalid(table([Array(repeating: cell, count: RichDocumentValidation.maximumTableColumns + 1)]),
                  pointer: "/blocks/0/rows/0/cells/\(RichDocumentValidation.maximumTableColumns)/columnSpan")
    expectInvalid(table([[cell], []]), pointer: "/blocks/0/rows/1/cells")
    // A row fully covered by a row span from above needs no cells of its own.
    #expect(RichDocumentValidation.isValid(table([[DocumentTableCell([text("x")], rowSpan: 2)], []])))
    // A cell skips columns covered from above instead of overlapping them.
    expectInvalid(table([[DocumentTableCell([text("x")], rowSpan: 2), cell], [cell, cell]]),
                  pointer: "/blocks/0/rows/1/cells/1/columnSpan")
    #expect(RichDocumentValidation.isValid(sampleRichDocument()))
}

@Test func richDocumentValidationReusesSpanAndMediaRules() {
    expectInvalid(RichDocument(blocks: [.paragraph([text("x", link: "javascript:alert(1)")])]),
                  pointer: "/blocks/0/inlines/0/span/link")
    expectInvalid(RichDocument(blocks: [.callout(kind: .tip, title: [text("a\nb", ruby: RubyAnnotation(reading: "r"))], blocks: [])]),
                  pointer: "/blocks/0/title/0/span/ruby")
    expectInvalid(RichDocument(blocks: [.paragraph([.audio(image())])]), pointer: "/blocks/0/inlines/0/audio")
    expectInvalid(RichDocument(blocks: [.example(sentence: [text("s")], audio: image())]), pointer: "/blocks/0/audio")
    let invalidHash = MediaRef(kind: .image, assetHash: "not-a-hash", fileExtension: "png")
    expectInvalid(RichDocument(blocks: [.media(invalidHash)]), pointer: "/blocks/0/media")
    let link = InternalItemLink(itemID: UUID()).url
    #expect(RichDocumentValidation.isValid(RichDocument(blocks: [.paragraph([text("see", link: link)])])))
}

@Test func draftValidationRejectsInvalidDocuments() {
    let field = FieldDef(name: "Lesson", type: .document, isRequired: true)
    let itemType = ItemType(name: "Lesson", fields: [field], templates: [])
    var draft = ItemDraftContent()
    #expect(ItemDraftValidation.issues(in: draft, itemType: itemType) == [.missingRequiredField(field.id)])
    draft.documents[field.id] = RichDocument(blocks: [.heading([text("H")], level: 9)])
    #expect(ItemDraftValidation.issues(in: draft, itemType: itemType) == [.invalidValue(field.id)])
    draft.documents[field.id] = sampleRichDocument()
    #expect(ItemDraftValidation.issues(in: draft, itemType: itemType).isEmpty)
}

// MARK: - Internal links

@Test func internalItemLinksAreTheOnlyAcceptedNeoAnkiLinks() throws {
    let id = UUID()
    for accepted in ["neoanki://item/\(id.uuidString.lowercased())", "neoanki://item/\(id.uuidString.uppercased())",
                     "NeoAnki://item/\(id.uuidString)"] {
        #expect(RichTextValidation.isValidLink(accepted), "\(accepted)")
        #expect(InternalItemLink(url: accepted)?.itemID == id)
    }
    for rejected in ["neoanki://item/", "neoanki://item/not-a-uuid", "neoanki://deck/\(id.uuidString)",
                     "neoanki://item/\(id.uuidString)/extra", "neoanki://item/\(id.uuidString)?x=1",
                     "neoanki://item/\(id.uuidString)#top", "neoanki://item:80/\(id.uuidString)",
                     "neoanki://user@item/\(id.uuidString)", "neoanki:item/\(id.uuidString)",
                     "neoanki://item/\(id.uuidString.dropLast())", "javascript:alert(1)", "file:///etc/hosts"] {
        #expect(!RichTextValidation.isValidLink(rejected), "\(rejected)")
        #expect(InternalItemLink(url: rejected) == nil, "\(rejected)")
    }
    #expect(RichTextValidation.isValidLink("https://example.com"))
    #expect(RichTextValidation.isValidLink("mailto:someone@example.com"))
    #expect(InternalItemLink(itemID: id).url == "neoanki://item/\(id.uuidString.lowercased())")
}

// MARK: - Store

private func documentStore() async throws -> (ItemStore, URL) {
    let root = TestTemporaryDirectory.url.appendingPathComponent("rich-document-\(UUID().uuidString)", isDirectory: true)
    let store = try ItemStore(databaseURL: root.appendingPathComponent("library.sqlite"),
                              mediaStore: try MediaStore(rootDirectory: root))
    try await store.bootstrap()
    return (store, root)
}

func lessonItemType() -> (ItemType, title: FieldDef, lesson: FieldDef) {
    let title = FieldDef(name: "Title", type: .text, isRequired: true)
    let lesson = FieldDef(name: "Lesson", type: .document)
    let type = ItemType(name: "Lesson", fields: [title, lesson], templates: [
        Template(
            name: "Lesson",
            prompt: Side(slots: [.init(source: .field(title.id))]),
            answer: Side(slots: [.init(source: .field(lesson.id))]),
            interaction: .reveal,
            skill: Skill(input: .text, output: .text, operation: .recall)
        ),
    ])
    return (type, title, lesson)
}

@Test func itemStoreRejectsInvalidDocumentsAndCountsTheirMedia() async throws {
    let (store, root) = try await documentStore()
    defer { try? FileManager.default.removeItem(at: root) }
    let (type, title, lesson) = lessonItemType()
    _ = try await store.createItemType(type)
    let deck = try await store.createDeck(Deck(name: "Course"))

    let invalid = Item(itemTypeID: type.id, fields: [
        .init(fieldID: title.id, value: .text("Bad")),
        .init(fieldID: lesson.id, value: .document(RichDocument(blocks: [.list(style: .bullet, start: 0, items: [[]])]))),
    ], deckID: deck.id)
    await #expect(throws: DatabaseError.self) { _ = try await store.createItem(invalid) }

    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0x41, count: 64)
    let picture = try await store.media!.ingest(data: png, kind: .image, fileExtension: "png")
    let document = RichDocument(blocks: [
        .paragraph([text("Map")]), .media(picture, caption: [text("Once")]), .collapsible(title: [text("Again")], blocks: [.media(picture)]),
    ])
    let item = Item(itemTypeID: type.id, fields: [
        .init(fieldID: title.id, value: .text("Geography")),
        .init(fieldID: lesson.id, value: .document(document)),
    ], deckID: deck.id)
    _ = try await store.createItem(item)
    #expect(try await store.mediaAsset(hash: picture.assetHash)?.refCount == 2)
    let stored = try await store.synchronizedItemRecord(id: item.id)
    #expect(stored.item.value(for: lesson.id) == .document(document))
    _ = try await store.deleteItem(id: item.id)
    #expect(try await store.mediaAsset(hash: picture.assetHash)?.refCount ?? 0 == 0)
}
