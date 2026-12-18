import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

@Test func mediaStoreIngestsAndDeduplicatesByHash() async throws {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-media-\(UUID().uuidString)", isDirectory: true)
    let store = try MediaStore(rootDirectory: root)

    let pngData = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D,
    ] + Array(repeating: UInt8(0), count: 8))

    let fileURL = root.appendingPathComponent("sample.png")
    try pngData.write(to: fileURL)

    let first = try await store.ingest(url: fileURL, kind: .image, altText: "Map")
    let second = try await store.ingest(data: pngData, kind: .image, fileExtension: "png")

    #expect(first.assetHash == second.assetHash)
    #expect(first.altText == "Map")

    let resolved = try await store.resolve(first)
    #expect(FileManager.default.fileExists(atPath: resolved.path))
}

@Test func mediaValidationRejectsOversizedFile() {
    var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    data.append(contentsOf: Array(repeating: 0, count: MediaValidation.maxBytes(for: .image)))
    #expect(throws: MediaError.self) {
        try MediaValidation.validate(data: data, kind: .image, fileExtension: "png")
    }
}

@Test func clozeValidationRejectsOverlappingBlanks() {
    #expect(throws: ClozeValidationError.overlappingBlanks) {
        try ClozeValidation.validate(
            text: "Hello world",
            blanks: [
                ClozeSpan(group: 1, start: 0, length: 5),
                ClozeSpan(group: 2, start: 4, length: 3),
            ]
        )
    }
}

@Test func clozeDisplayTextHidesBlanksUntilRevealed() {
    let text = "The capital of France is Paris."
    let blanks = [ClozeSpan(group: 1, start: 25, length: 5, hint: "city")]
    let hidden = ClozeValidation.displayText(from: text, blanks: blanks, revealed: false)
    let shown = ClozeValidation.displayText(from: text, blanks: blanks, revealed: true)

    #expect(hidden.contains("[city]"))
    #expect(!hidden.contains("Paris"))
    #expect(shown.contains("Paris"))
}

@Test func clozeDisplayTextRevealsOtherGroupsButNeverLeaksCurrentAnswer() {
    let text = "Mercury Venus Earth"
    let blanks = [
        ClozeSpan(group: 1, start: 0, length: 7),
        ClozeSpan(group: 2, start: 8, length: 5),
        ClozeSpan(group: 1, start: 14, length: 5),
    ]

    let groupOnePrompt = ClozeValidation.displayText(
        from: text,
        blanks: blanks,
        revealed: false,
        group: 1
    )
    let groupTwoPrompt = ClozeValidation.displayText(
        from: text,
        blanks: blanks,
        revealed: false,
        group: 2
    )

    #expect(!groupOnePrompt.contains("Mercury"))
    #expect(!groupOnePrompt.contains("Earth"))
    #expect(groupOnePrompt.contains("Venus"))
    #expect(groupTwoPrompt.contains("Mercury"))
    #expect(!groupTwoPrompt.contains("Venus"))
    #expect(groupTwoPrompt.contains("Earth"))
}

@Test func builtInClozeTemplateDefaultsToAnswerHiding() throws {
    try ItemTypeValidation.validate(BuiltInItemTypes.cloze)
    let promptSlot = try #require(BuiltInItemTypes.cloze.templates.first?.prompt.slots.first)
    #expect(promptSlot.source == .field(BuiltInItemTypes.clozeTextFieldID))
    #expect(promptSlot.presentation.reveal == .hiddenUntilAnswer)
    #expect(BuiltInItemTypes.cloze.templates.first?.interaction == .cloze)
}

@Test func clozeGroupsPersistAndHydrateAsSeparateCards() async throws {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-cloze-cards-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let store = try ItemStore(databaseURL: root.appendingPathComponent("test.sqlite"))
    try await store.bootstrap()
    let item = Item(itemTypeID: BuiltInItemTypes.clozeID, fields: [
        FieldValue(
            fieldID: BuiltInItemTypes.clozeTextFieldID,
            value: .cloze(
                "red green blue",
                blanks: [
                    ClozeSpan(group: 4, start: 0, length: 3, hint: "color of a stop sign"),
                    ClozeSpan(group: 9, start: 4, length: 5, hint: "color of grass"),
                    ClozeSpan(group: 4, start: 10, length: 4, hint: "color of the daytime sky"),
                ]
            )
        ),
        FieldValue(fieldID: BuiltInItemTypes.clozeContextFieldID, value: .empty),
    ])

    let saved = try await store.createItem(item)
    let due = try await store.fetchDueCards()

    #expect(saved.cardCount == 2)
    #expect(due.count == 1)
    #expect(try await store.cards().map(\.clozeGroup).sorted { ($0 ?? 0) < ($1 ?? 0) } == [4, 9])
    #expect(due.allSatisfy { $0.template.id == BuiltInItemTypes.clozeTemplateID })
}

@Test func fieldDefMapsMediaAndClozeContentValues() {
    let audioField = FieldDef(name: "Clip", type: .audio)
    let ref = MediaRef(kind: .audio, assetHash: "abc", fileExtension: "m4a")
    #expect(audioField.contentValue(from: ref) == .media(ref))

    let clozeField = FieldDef(name: "Sentence", type: .cloze)
    let blanks = [ClozeSpan(group: 1, start: 0, length: 4)]
    let value = clozeField.contentValue(fromClozeText: "Hello world", blanks: blanks)
    #expect(value == .cloze("Hello world", blanks: blanks))
}

@Test func nativeClozeAuthoringRequiresACueOnEachNewOrEditedBlank() async throws {
    let root = TestTemporaryDirectory.url.appendingPathComponent("neoanki-cloze-cues-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let databaseURL = root.appendingPathComponent("library.sqlite")
    let store = try ItemStore(databaseURL: databaseURL)
    try await store.bootstrap()
    let type = BuiltInItemTypes.cloze
    let fieldID = BuiltInItemTypes.clozeTextFieldID
    let cued = ClozeSpan(group: 1, start: 0, length: 5, hint: "first Greek letter")
    let uncued = ClozeSpan(group: 1, start: 6, length: 4, hint: "[…]")
    var item = Item(itemTypeID: type.id, fields: [
        .init(fieldID: fieldID, value: .cloze("Alpha Beta", blanks: [cued, uncued])),
    ])
    let missingCue = DatabaseError.invalidItem("Add a cue for each cloze gap in “Text”.")
    await #expect(throws: missingCue) { try await store.createItem(item) }
    #expect(try await store.fetchItem(id: item.id) == nil)

    // Load the same prompt as an earlier app would have stored it.
    let database = try SQLiteDatabase(path: databaseURL)
    let now = Date()
    let cards = CardGenerator.cards(for: item, type: type, now: now)
    try await database.insertItemWithCards(item, cards: cards, createdAt: now, updatedAt: now)
    item.tags = ["legacy"]
    _ = try await store.updateItem(item)

    var second = uncued
    second.hint = "second Greek letter"
    item.fields = [.init(fieldID: fieldID, value: .cloze("Alpha Beta", blanks: [cued, second]))]
    _ = try await store.updateItem(item)
    #expect(try await store.cards().map(\.id) == cards.map(\.id))

    second.hint = "  "
    item.fields = [.init(fieldID: fieldID, value: .cloze("Alpha Beta", blanks: [cued, second]))]
    await #expect(throws: missingCue) { try await store.updateItem(item) }

    let correction = "The bicycle lost [it's] bell.\n"
    item.fields = [.init(fieldID: fieldID, value: .cloze(correction + "its", blanks: [
        .init(group: 1, start: correction.count, length: 3),
    ]))]
    _ = try await store.updateItem(item)
}

@Test func importLimitsRejectOversizedPayload() {
    let huge = Data(repeating: 0x20, count: ImportLimits.maxPayloadBytes + 1)
    #expect(throws: ImportError.self) {
        try ImportLimits.validatePayloadSize(huge)
    }
}
