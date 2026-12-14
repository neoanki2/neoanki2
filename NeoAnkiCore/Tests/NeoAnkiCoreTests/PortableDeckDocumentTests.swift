import Foundation
import NeoAnkiTestSupport
import SQLite3
import Testing
@testable import NeoAnkiCore

// Portable format 12 carries documents, on-demand readings, internal item
// links, and field captions. Decks without them keep an older version.

private func documentDeckDirectory() throws -> URL {
    let url = TestTemporaryDirectory.url
        .appendingPathComponent("portable-document-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func documentDeckStore(in directory: URL, name: String) async throws -> ItemStore {
    let root = directory.appendingPathComponent(name, isDirectory: true)
    let store = try ItemStore(databaseURL: root.appendingPathComponent("library.sqlite"),
                              mediaStore: try MediaStore(rootDirectory: root))
    try await store.bootstrap()
    return store
}

private func userVersion(of url: URL) throws -> Int32 {
    var handle: OpaquePointer?
    guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle else {
        throw PortableDeckError.ioFailure("open")
    }
    defer { sqlite3_close(handle) }
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, "PRAGMA user_version;", -1, &statement, nil) == SQLITE_OK else {
        throw PortableDeckError.ioFailure("prepare")
    }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { throw PortableDeckError.ioFailure("step") }
    return sqlite3_column_int(statement, 0)
}

private func downgrade(_ url: URL, to version: Int) {
    var handle: OpaquePointer?
    #expect(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
    for sql in ["PRAGMA ignore_check_constraints = ON;", "UPDATE manifest SET format_version = \(version);",
                "PRAGMA user_version = \(version);"] {
        #expect(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
    }
    sqlite3_close(handle)
}

private func span(_ text: String, link: String? = nil) -> DocumentInline {
    .span(Span(text, link: link))
}

@Test func portableDocumentValueRoundTripsOnlyInVersionTwelve() throws {
    let value = ContentValue.document(sampleRichDocument())
    let encoded = try PortableJSON.encodeContent(value)
    #expect(try PortableJSON.decodeContent(encoded, formatVersion: 12) == value)
    #expect(throws: (any Error).self) { try PortableJSON.decodeContent(encoded, formatVersion: 11) }

    // Unknown members and explicitly written defaults are not canonical.
    let unknown = #"{"document":{"blocks":[{"type":"divider","extra":1}]},"type":"document"}"#
    #expect(throws: (any Error).self) { try PortableJSON.decodeContent(unknown, formatVersion: 12) }
    let explicitDefault = #"{"document":{"blocks":[{"alignment":"leading","inlines":[],"type":"paragraph"}]},"type":"document"}"#
    #expect(throws: (any Error).self) { try PortableJSON.decodeContent(explicitDefault, formatVersion: 12) }
    let canonical = #"{"document":{"blocks":[{"inlines":[],"type":"paragraph"}]},"type":"document"}"#
    #expect(try PortableJSON.decodeContent(canonical, formatVersion: 12) == .document(RichDocument(blocks: [.paragraph([])])))
    // Structural limits apply on both sides.
    let invalid = #"{"document":{"blocks":[{"inlines":[],"level":7,"type":"heading"}]},"type":"document"}"#
    #expect(throws: (any Error).self) { try PortableJSON.decodeContent(invalid, formatVersion: 12) }
    #expect(throws: (any Error).self) {
        try PortableJSON.encodeContent(.document(RichDocument(blocks: [.heading([], level: 7)])))
    }
}

@Test func portableOnDemandRubyAndInternalLinksNeedVersionTwelve() throws {
    let onDemand = ContentValue.rich([Span("田中", ruby: RubyAnnotation(reading: "たなか", visibility: .onDemand))])
    let onDemandJSON = try PortableJSON.encodeContent(onDemand)
    #expect(onDemandJSON.contains(#""visibility":"onDemand""#))
    #expect(onDemand.requiresPortableVersion12)
    #expect(try PortableJSON.decodeContent(onDemandJSON, formatVersion: 12) == onDemand)
    #expect(throws: (any Error).self) { try PortableJSON.decodeContent(onDemandJSON, formatVersion: 11) }
    #expect(throws: (any Error).self) {
        try PortableJSON.decodeContent(#"{"type":"rich","spans":[{"text":"田中","styles":[],"ruby":{"reading":"たなか","visibility":"always"}}]}"#)
    }

    let always = ContentValue.rich([Span("田中", ruby: RubyAnnotation(reading: "たなか"))])
    #expect(!always.requiresPortableVersion12)
    #expect(!(try PortableJSON.encodeContent(always)).contains("visibility"))

    let link = ContentValue.rich([Span("see", link: InternalItemLink(itemID: UUID()).url)])
    let linkJSON = try PortableJSON.encodeContent(link)
    #expect(link.requiresPortableVersion12)
    #expect(try PortableJSON.decodeContent(linkJSON, formatVersion: 12) == link)
    #expect(throws: (any Error).self) { try PortableJSON.decodeContent(linkJSON, formatVersion: 11) }
    let rows = ContentValue.rows([.init(values: [.init(fieldID: UUID(), value: onDemand)])])
    #expect(throws: (any Error).self) { try PortableJSON.decodeContent(try PortableJSON.encodeContent(rows), formatVersion: 11) }
    #expect(!ContentValue.rich([Span("web", link: "https://example.com")]).requiresPortableVersion12)
}

@Test func portableDeckExportsDocumentsAsVersionTwelveAndRemapsInternalLinks() async throws {
    let directory = try documentDeckDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try await documentDeckStore(in: directory, name: "source")
    let deck = try await source.createDeck(Deck(name: "Course"))
    let elsewhere = try await source.createDeck(Deck(name: "Elsewhere"))
    let (type, title, lesson) = lessonItemType()
    _ = try await source.createItemType(type)
    let basic = try await source.defaultItemType()

    let outside = Item(itemTypeID: basic.id, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Outside")),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Not exported")),
    ], deckID: elsewhere.id)
    _ = try await source.createItem(outside)
    let target = Item(itemTypeID: type.id, fields: [
        .init(fieldID: title.id, value: .text("Lesson 1")),
        .init(fieldID: lesson.id, value: .document(RichDocument(blocks: [.paragraph([span("Basics")])]))),
    ], deckID: deck.id)
    _ = try await source.createItem(target)

    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0x42, count: 64)
    let picture = try await source.media!.ingest(data: png, kind: .image, fileExtension: "png")
    let reading = RubyAnnotation(reading: "ねこ", visibility: .onDemand)
    let document = RichDocument(blocks: [
        .heading([span("Lesson 2")], level: 1),
        .paragraph([span("Review "), span("lesson 1", link: InternalItemLink(itemID: target.id).url),
                    span(" and "), span("this", link: InternalItemLink(itemID: outside.id).url), span(".")]),
        .example(sentence: [.span(Span("猫", ruby: reading, language: "ja"))], translation: [span("cat")]),
        .media(picture, caption: [span("Map")]),
    ])
    let linking = Item(itemTypeID: type.id, fields: [
        .init(fieldID: title.id, value: .text("Lesson 2")),
        .init(fieldID: lesson.id, value: .document(document)),
    ], deckID: deck.id)
    _ = try await source.createItem(linking)

    let file = directory.appendingPathComponent("course.neodeck")
    try await PortableDeck.export(deckID: deck.id, from: source, to: file)
    #expect(try userVersion(of: file) == 12)

    let destination = try await documentDeckStore(in: directory, name: "destination")
    let result = try await PortableDeck.importDeck(from: file, into: destination)
    #expect(result.itemCount == 2)
    var imported: [String: Item] = [:]
    for summary in try await destination.listItems() {
        let item = try await destination.synchronizedItemRecord(id: summary.id).item
        if case let .text(name, _)? = item.value(for: item.fields.first!.fieldID) { imported[name] = item }
    }
    let importedTarget = try #require(imported["Lesson 1"])
    let importedLinking = try #require(imported["Lesson 2"])
    #expect(importedTarget.id != target.id)
    let lessonField = try #require(importedLinking.fields.first { if case .document = $0.value { true } else { false } })
    guard case let .document(importedDocument) = lessonField.value else { Issue.record("Expected a document"); return }
    let links = importedDocument.spans.compactMap(\.link)
    #expect(links == [InternalItemLink(itemID: importedTarget.id).url])
    // The link to an item outside the file keeps its text only.
    #expect(importedDocument.spans.first { $0.text == "this" }?.link == nil)
    #expect(importedDocument.plainText == document.plainText)
    #expect(importedDocument.spans.first { $0.text == "猫" }?.ruby == reading)
    #expect(importedDocument.mediaReferences.map(\.assetHash) == [picture.assetHash])
    #expect(try await destination.mediaAsset(hash: picture.assetHash)?.refCount == 1)

    // An older reader's version rejects the file instead of misreading it.
    downgrade(file, to: 11)
    let older = try await documentDeckStore(in: directory, name: "older")
    await #expect(throws: PortableDeckError.self) { _ = try await PortableDeck.importDeck(from: file, into: older) }
}

@Test func portableDeckKeepsOlderVersionsForOrdinaryContent() async throws {
    let directory = try documentDeckDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try await documentDeckStore(in: directory, name: "source")
    let type = try await source.defaultItemType()
    func export(_ front: ContentValue, name: String) async throws -> Int32 {
        let deck = try await source.createDeck(Deck(name: name))
        _ = try await source.createItem(Item(itemTypeID: type.id, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: front),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("back")),
        ], deckID: deck.id))
        let file = directory.appendingPathComponent("\(name).neodeck")
        try await PortableDeck.export(deckID: deck.id, from: source, to: file)
        return try userVersion(of: file)
    }
    #expect(try await export(.text("plain"), name: "plain") == 9)
    #expect(try await export(.rich([Span("web", link: "https://example.com")]), name: "web") == 9)
    #expect(try await export(.rich([Span("田中", ruby: RubyAnnotation(reading: "たなか"))]), name: "ruby") == 10)
    #expect(try await export(.rich([Span("田中", ruby: RubyAnnotation(reading: "たなか", visibility: .onDemand))]),
                             name: "on-demand") == 12)
    #expect(try await export(.rich([Span("see", link: InternalItemLink(itemID: UUID()).url)]), name: "link") == 12)
}

@Test func portableDeckCarriesDocumentFieldsAndCaptionsInVersionTwelve() async throws {
    let directory = try documentDeckDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try await documentDeckStore(in: directory, name: "source")
    let deck = try await source.createDeck(Deck(name: "Empty course"))
    let (lessonType, _, _) = lessonItemType()
    _ = try await source.createItemType(lessonType, deckID: deck.id, availableEverywhere: false)
    try await source.setDeckItemTypes(DeckItemTypeSettings(deckID: deck.id, itemTypeIDs: [lessonType.id],
                                                           defaultItemTypeID: lessonType.id))

    let file = directory.appendingPathComponent("type-only.neodeck")
    try await PortableDeck.export(deckID: deck.id, from: source, to: file)
    // A document field alone needs version 12: older readers cannot read its kind.
    #expect(try userVersion(of: file) == 12)
    let destination = try await documentDeckStore(in: directory, name: "destination")
    _ = try await PortableDeck.importDeck(from: file, into: destination)
    #expect(try await destination.listItemTypes().contains { type in type.fields.contains { $0.type == .document } })

    let fields = lessonType.fields
    let captioned = TemplateComponent(region: .primary, purpose: .question, source: .field(fields[0].id),
                                      presentation: Presentation(showsLabel: true))
    let json = try PortableJSON.encodeComponents([captioned], ordinals: [fields[0].id: 0])
    #expect(json.contains(#""showsLabel":true"#))
    #expect(try PortableJSON.decodeComponents(json, fields: fields, formatVersion: 12) == [captioned])
    #expect(throws: (any Error).self) { try PortableJSON.decodeComponents(json, fields: fields, formatVersion: 11) }
    let plain = TemplateComponent(region: .primary, purpose: .question, source: .field(fields[0].id))
    #expect(!(try PortableJSON.encodeComponents([plain], ordinals: [fields[0].id: 0])).contains("showsLabel"))
}

@Test func portableDeckPreservesFieldCaptionsThroughTheSchemaDigest() async throws {
    let directory = try documentDeckDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try await documentDeckStore(in: directory, name: "source")
    let deck = try await source.createDeck(Deck(name: "Captions"))
    let front = FieldDef(name: "Front", type: .text, isRequired: true)
    let back = FieldDef(name: "Back", type: .text, isRequired: true)
    var template = Template(name: "Captioned", prompt: Side(slots: [.init(source: .field(front.id))]),
                            answer: Side(slots: [.init(source: .field(back.id))]), interaction: .reveal,
                            skill: Skill(input: .text, output: .text, operation: .recall))
    for index in template.components.indices { template.components[index].presentation.showsLabel = true }
    let type = ItemType(name: "Captioned", fields: [front, back], templates: [template])
    _ = try await source.createItemType(type)
    _ = try await source.createItem(Item(itemTypeID: type.id, fields: [
        .init(fieldID: front.id, value: .text("Q")), .init(fieldID: back.id, value: .text("A")),
    ], deckID: deck.id))
    let file = directory.appendingPathComponent("captions.neodeck")
    try await PortableDeck.export(deckID: deck.id, from: source, to: file)
    #expect(try userVersion(of: file) == 12)
    let destination = try await documentDeckStore(in: directory, name: "destination")
    _ = try await PortableDeck.importDeck(from: file, into: destination)
    let imported = try #require(try await destination.listItemTypes().first { $0.name == "Captioned" })
    #expect(imported.templates.first?.components.allSatisfy(\.presentation.showsLabel) == true)
}
