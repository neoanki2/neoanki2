import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import PoemDeckBuilder
import Testing

@Test func poemBuilderNormalizesLineEndingsAndPreservesStanzas() {
    let poem = PoemDeckGenerator.parse(" first\r\n\r\nsecond\rthird\n   \nfourth ")
    let lines = PoemDeckGenerator.usableLines(in: "first\r\n\r\nsecond\rthird\n   \nfourth")

    #expect(lines == ["first", "second", "third", "fourth"])
    #expect(poem.stanzas == [["first"], ["second", "third"], ["fourth"]])
    #expect(poem.lines.map(\.startsStanza) == [false, true, false, true])
}

@Test func poemBuilderRequiresMetadataAndTwoLines() throws {
    let destinationDeckID = UUID()
    #expect(throws: PoemDeckBuilderError.missingAuthor) {
        try PoemDeckGenerator.prepare(input: .init(title: "Title", text: "one\ntwo"))
    }
    #expect(throws: PoemDeckBuilderError.missingTitle) {
        try PoemDeckGenerator.prepare(input: .init(author: "Author", text: "one\ntwo"))
    }
    #expect(throws: PoemDeckBuilderError.missingDestinationDeck) {
        try PoemDeckGenerator.prepare(
            input: .init(author: "Author", title: "Title", text: "one\ntwo")
        )
    }
    #expect(throws: PoemDeckBuilderError.tooFewLines) {
        try PoemDeckGenerator.prepare(
            input: .init(
                destinationDeckID: destinationDeckID,
                author: "Author",
                title: "Title",
                text: "one"
            )
        )
    }
}

@Test func poemBuilderPreparesValidatedRollingContextDeck() throws {
    let generated = try PoemDeckGenerator.prepare(
        input: PoemDeckInput(
            destinationDeckID: UUID(),
            author: "Ліна",
            title: "спини мене отямся і отям",
            text: "line one\nline \"two\"\nline three\nline four"
        )
    )
    let draft = generated.prepared.draft
    #expect(draft.title == "спини мене отямся і отям")
    #expect(draft.definitions.count == 1)
    let typeRecord = draft.definition
    #expect(typeRecord.fields.map(\.id) == ["front", "back", "attribution"])
    let template = try #require(typeRecord.templates.first)
    #expect(template.skill.operation == .recall)
    #expect(template.layout == .focus)
    let components = template.components
    #expect(components.map(\.region) == [.label, .primary, .secondary])
    #expect(components.map(\.purpose) == [.supporting, .question, .expectedAnswer])
    #expect(components.map(\.field) == ["attribution", "front", "back"])
    #expect(components.map(\.reveal) == [.always, .always, .hiddenUntilAnswer])

    let allRecords = generated.prepared.draft.items
    #expect(allRecords.count == 4)
    #expect(allRecords[0].tags.contains(PoemCardPlanner.openingTag))
    let records = Array(allRecords.dropFirst())
    #expect(records.count == 3)
    #expect(records.allSatisfy { $0.tags == ["author:Ліна"] })
    #expect(records.allSatisfy {
        textField("attribution", in: $0) == "спини мене отямся і отям · Ліна"
    })
    #expect(textField("front", in: records[0]) == "line one")
    #expect(textField("back", in: records[0]) == #"line "two""#)
    #expect(textField("front", in: records[1]) == "line one\nline \"two\"")
    #expect(textField("back", in: records[1]) == "line three")
    #expect(textField("front", in: records[2]) == "line \"two\"\nline three")
    #expect(textField("back", in: records[2]) == "line four")
}

@Test func poemBuilderStoresStanzaBreaksAsWhitespace() throws {
    let generated = try PoemDeckGenerator.prepare(
        input: PoemDeckInput(
            destinationDeckID: UUID(),
            author: "Author",
            title: "Poem",
            text: "one\ntwo\n\n\nthree\nfour"
        )
    )
    let allRecords = generated.prepared.draft.items
    #expect(allRecords.count == 4)
    #expect(allRecords[0].tags.contains(PoemCardPlanner.openingTag))
    let records = Array(allRecords.dropFirst())
    #expect(records.count == 3)
    #expect(textField("front", in: records[1]) == "one\ntwo")
    #expect(textField("back", in: records[1]) == "\nthree")
    #expect(textField("stanza-break", in: records[0]) == nil)
    #expect(textField("stanza-break", in: records[1]) == nil)
    #expect(textField("stanza-break", in: records[2]) == nil)
}

@Test func repeatedPoemContextExpandsUntilEveryPromptIsDistinct() throws {
    let poem = PoemDeckGenerator.parse("Start\nA\nB\nC\nA\nB\nD")
    let prompts = PoemPromptPlanner.prompts(for: poem)
    #expect(prompts.count == 6)
    #expect(Set(prompts).count == prompts.count)
    #expect(prompts[2] == "Start\nA\nB")
    #expect(prompts[5] == "C\nA\nB")

    let stanzaPoem = PoemDeckGenerator.parse("one\ntwo\n\nthree\nfour")
    #expect(PoemPromptPlanner.prompts(for: stanzaPoem)[2] == "two\n\nthree")
}

@Test func repeatedPoemDeckUsesCreationOrderAndRepairsLegacyPrompts() throws {
    let lines = ["Start", "A", "B", "C", "A", "B", "D"]
    let fixture = poemFixture(lines: lines)
    let origin = Date(timeIntervalSince1970: 1_000)
    let orderedRecords = fixture.records.enumerated().map { index, record in
        PoemDeckItemRecord(
            item: record.item,
            itemType: record.itemType,
            createdAt: origin.addingTimeInterval(Double(index))
        )
    }
    let snapshot = try PoemDeckReconciler.snapshot(records: orderedRecords.reversed())
    #expect(snapshot.sourceText == lines.joined(separator: "\n"))
    #expect(snapshot.mismatches.count == 2)
    let preview = try PoemDeckReconciler.preview(
        sourceText: snapshot.sourceText,
        records: orderedRecords.reversed()
    )
    #expect(preview.changes.count == 2)
    try PoemDeckReconciler.validateGeneratedChain(
        items: preview.replacements,
        itemType: preview.updatedItemType
    )
    #expect(throws: PoemDeckReconciliationError.ambiguousChain) {
        try PoemDeckReconciler.snapshot(records: fixture.records)
    }
}

@Test func poemReconciliationRejectsMixedContentDecks() throws {
    let fixture = poemFixture(lines: ["one", "two", "three"])
    let otherType = ItemType(
        name: "Basic",
        fields: fixture.itemType.fields,
        templates: fixture.itemType.templates
    )
    let unrelated = Item(
        itemTypeID: otherType.id,
        fields: fixture.records[0].item.fields
    )
    #expect(throws: PoemDeckReconciliationError.mixedItemTypes) {
        try PoemDeckReconciler.snapshot(records: fixture.records + [
            PoemDeckItemRecord(item: unrelated, itemType: otherType),
        ])
    }
}

@Test func legacyStanzaMarkerIsClearedWithoutChangingItsCardTemplate() async throws {
    let fixture = poemFixture(lines: ["one", "two", "three"])
    let marker = FieldDef(name: "Stanza Break", type: .text, isRequired: false)
    var type = fixture.itemType
    type.fields.append(marker)
    var template = type.templates[0]
    template.components.append(TemplateComponent(
        region: .secondary,
        purpose: .expectedAnswer,
        source: .field(marker.id),
        presentation: Presentation(reveal: .hiddenUntilAnswer)
    ))
    type.templates[0] = template
    let records = fixture.records.enumerated().map { index, record in
        var item = record.item
        if index == 1 {
            item.fields.append(.init(fieldID: marker.id, value: .text("Stanza break")))
        }
        return PoemDeckItemRecord(item: item, itemType: type)
    }
    let preview = try PoemDeckReconciler.preview(
        sourceText: "one\ntwo\n\nthree",
        records: records
    )
    #expect(preview.updatedItemType == type)
    #expect(preview.changes.count == 1)
    #expect(preview.replacements[1].value(for: marker.id) == nil)

    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("poem-legacy-marker-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    _ = try await store.createItemType(type)
    let deck = try await store.createDeck(Deck(name: "Poem"))
    for record in records {
        var item = record.item
        item.deckID = deck.id
        _ = try await store.createItem(item)
    }
    let before = try await store.fetchDueCards(scope: .deck(deck.id), asOf: .now)
    var replacement = preview.replacements[1]
    replacement.deckID = deck.id
    _ = try await store.reconcileItemTypeAndItems(
        expectedItemType: type,
        updatedItemType: type,
        replacements: [replacement]
    )
    let after = try await store.fetchDueCards(scope: .deck(deck.id), asOf: .now)
    #expect(Set(before.map(\.id)) == Set(after.map(\.id)))
    let updated = try #require(await store.fetchItem(id: replacement.id))
    let back = try #require(type.field(named: "Back"))
    #expect(updated.item.value(for: back.id) == .text("\nthree"))
    #expect(updated.itemType == type)
}

@Test func poemBuilderRejectsContentExceedingGeneratedLimits() throws {
    #expect(throws: PoemDeckBuilderError.self) {
        try PoemDeckGenerator.prepare(
            input: PoemDeckInput(
                destinationDeckID: UUID(),
                author: "Author",
                title: "Title",
                text: "one\ntwo"
            ),
            limits: GeneratedDeckLimits(maximumRecordBytes: 16)
        )
    }
}

@Test func poemBuilderImportsPoemRootWithAuthorMetadataAndIncludedSchema() async throws {
    let destinationDeckID = UUID()
    let generated = try PoemDeckGenerator.prepare(
        input: PoemDeckInput(
            destinationDeckID: destinationDeckID,
            author: "Ліна",
            title: "спини мене отямся і отям",
            text: """
            спини мене отямся і отям
            така любов буває раз в ніколи
            вона ж промчить над зламаним життям
            за нею ж будуть бігти видноколи
            """
        )
    )
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("poem-builder-tests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()

    let result = try await GeneratedDeck.importPrepared(generated.prepared, into: store, parentDeckID: nil)
    let decks = try await store.listDecks()
    let items = try await store.listItems()
    let due = try await store.fetchDueCards(asOf: .now)

    #expect(result.itemCount == 3)
    #expect(result.createdItemTypeCount == 1)
    #expect(result.reusedItemTypeCount == 0)
    #expect(generated.parentDeckID == destinationDeckID)
    #expect(decks.count == 1)
    let poem = try #require(decks.first)
    #expect(poem.name == "спини мене отямся і отям")
    #expect(poem.parentID == nil)
    #expect(items.count == 3)
    #expect(items.allSatisfy { $0.itemTypeName == "Poem Line" && $0.cardCount == 1 })
    #expect(items.map(\.subtitle) == [
        "така любов буває раз в ніколи",
        "вона ж промчить над зламаним життям",
        "за нею ж будуть бігти видноколи",
    ])
    #expect(items.contains {
        $0.title == "така любов буває раз в ніколи\nвона ж промчить над зламаним життям"
            && $0.subtitle == "за нею ж будуть бігти видноколи"
    })
    let loaded = try #require(await store.fetchItem(id: items[0].id))
    #expect(loaded.item.tags == ["author:Ліна"])
    let attribution = try #require(loaded.itemType.field(named: "Attribution"))
    #expect(loaded.item.value(for: attribution.id) == .text("спини мене отямся і отям · Ліна"))
    let template = try #require(loaded.itemType.templates.first)
    #expect(template.layout == .focus)
    let resolved = SideContent.resolvedComponents(for: template, from: loaded.item)
    #expect(resolved.map(\.region) == [.label, .primary, .secondary])
    #expect(resolved.map(\.purpose) == [.supporting, .question, .expectedAnswer])
    #expect(resolved.first?.value == .text("спини мене отямся і отям · Ліна"))
    #expect(resolved.first?.presentation.reveal == .always)
    #expect(resolved.last?.presentation.reveal == .hiddenUntilAnswer)
    #expect(due.count == 3)
    #expect(due.map { ItemDisplay.subtitle(for: $0.item, in: $0.itemType) } == [
        "така любов буває раз в ніколи",
        "вона ж промчить над зламаним життям",
        "за нею ж будуть бігти видноколи",
    ])
    let catalog = try await store.loadItemTypeCatalog()
    #expect(!catalog.itemTypes.contains { $0.name == "Poem Line" })
    #expect(catalog.includedWithDecks.first?.itemTypes.map(\.name) == ["Poem Line"])
}

@Test func poemReconciliationRepairsCopiedContextAndAddsRevealedStanzaFeedback() throws {
    let fixture = poemFixture(
        lines: ["one", "two", "three", "four"],
        corruptedPromptAtAnswerIndex: 3
    )
    let records = [fixture.records[2], fixture.records[0], fixture.records[1]]

    let snapshot = try PoemDeckReconciler.snapshot(records: records)
    #expect(snapshot.sourceText == "one\ntwo\nthree\nfour")
    #expect(snapshot.mismatches.count == 1)

    let preview = try PoemDeckReconciler.preview(
        sourceText: "one\ntwo\n\nthree\nfour",
        records: records
    )
    #expect(preview.poem.stanzas.count == 2)
    #expect(preview.repairedMismatchCount == 1)
    #expect(preview.changes.count == 2)
    #expect(preview.updatedItemType == preview.originalItemType)
    let back = try #require(preview.updatedItemType.field(named: "Back"))
    #expect(preview.replacements[1].value(for: back.id) == .text("\nthree"))
    try PoemDeckReconciler.validateGeneratedChain(
        items: preview.replacements,
        itemType: preview.updatedItemType
    )
}

@Test func poemReconciliationRejectsLineCountChangesAndAmbiguousChains() throws {
    let fixture = poemFixture(lines: ["one", "two", "three"])
    #expect(throws: PoemDeckReconciliationError.self) {
        try PoemDeckReconciler.preview(
            sourceText: "one\ntwo\nthree\nfour",
            records: fixture.records
        )
    }

    let front = try #require(fixture.itemType.field(named: "Front"))
    let back = try #require(fixture.itemType.field(named: "Back"))
    let duplicateA = Item(
        itemTypeID: fixture.itemType.id,
        fields: [
            .init(fieldID: front.id, value: .text("one\ntwo")),
            .init(fieldID: back.id, value: .text("branch A")),
        ]
    )
    let duplicateB = Item(
        itemTypeID: fixture.itemType.id,
        fields: [
            .init(fieldID: front.id, value: .text("one\ntwo")),
            .init(fieldID: back.id, value: .text("branch B")),
        ]
    )
    let ambiguous = [
        fixture.records[0],
        PoemDeckItemRecord(item: duplicateA, itemType: fixture.itemType),
        PoemDeckItemRecord(item: duplicateB, itemType: fixture.itemType),
    ]
    #expect(throws: PoemDeckReconciliationError.self) {
        try PoemDeckReconciler.snapshot(records: ambiguous)
    }
}

@Test func atomicPoemReconciliationPreservesCardIdentityMemoryAndReviews() async throws {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("poem-reconcile-tests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()

    let fixture = poemFixture(
        lines: ["one", "two", "three", "four"],
        corruptedPromptAtAnswerIndex: 3
    )
    _ = try await store.createItemType(fixture.itemType)
    let deck = try await store.createDeck(Deck(name: "Poem"))
    for record in fixture.records {
        var item = record.item
        item.deckID = deck.id
        _ = try await store.createItem(item)
    }

    let cardsBefore = try await store.fetchDueCards(
        scope: .deck(deck.id, includeDescendants: false),
        asOf: .now,
        limit: nil
    )
    let reviewedCard = try #require(cardsBefore.first)
    _ = try await store.submitReviewWithReceipt(
        cardID: reviewedCard.id,
        rating: .good,
        now: .now,
        durationMs: 1_000
    )
    let reviewedState = try await store.card(id: reviewedCard.id).memory
    #expect(try await store.reviewLogCount(for: reviewedCard.id) == 1)

    let summaries = try await store.listItems(
        scope: .deck(deck.id, includeDescendants: false),
        sort: .createdAscending
    )
    var storedRecords: [PoemDeckItemRecord] = []
    for summary in summaries {
        let loaded = try #require(await store.fetchItem(id: summary.id))
        storedRecords.append(.init(item: loaded.item, itemType: loaded.itemType))
    }
    let preview = try PoemDeckReconciler.preview(
        sourceText: "one\ntwo\n\nthree\nfour",
        records: storedRecords
    )
    let changedIDs = Set(preview.changes.map(\.itemID))
    let results = try await store.reconcileItemTypeAndItems(
        expectedItemType: preview.originalItemType,
        updatedItemType: preview.updatedItemType,
        replacements: preview.replacements.filter { changedIDs.contains($0.id) }
    )

    #expect(Set(results.flatMap(\.cardIDs)) == Set(cardsBefore.filter {
        changedIDs.contains($0.item.id)
    }.map(\.id)))
    #expect(try await store.card(id: reviewedCard.id).memory == reviewedState)
    #expect(try await store.reviewLogCount(for: reviewedCard.id) == 1)
    let updatedRecords = try await store.listItems(
        scope: .deck(deck.id, includeDescendants: false),
        sort: .createdAscending
    )
    var reloaded: [PoemDeckItemRecord] = []
    for summary in updatedRecords {
        let loaded = try #require(await store.fetchItem(id: summary.id))
        reloaded.append(.init(item: loaded.item, itemType: loaded.itemType))
    }
    #expect(try PoemDeckReconciler.snapshot(records: reloaded).mismatches.isEmpty)
}

@Test func atomicPoemReconciliationPlansEveryReplacementBeforeWriting() async throws {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("poem-reconcile-rollback-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    let fixture = poemFixture(lines: ["one", "two", "three"])
    _ = try await store.createItemType(fixture.itemType)
    let deck = try await store.createDeck(Deck(name: "Poem"))
    for record in fixture.records {
        var item = record.item
        item.deckID = deck.id
        _ = try await store.createItem(item)
    }
    let before = try #require(await store.fetchItem(id: fixture.records[0].item.id))
    let preview = try PoemDeckReconciler.preview(
        sourceText: "one\nchanged\nthree",
        records: fixture.records.map {
            var record = $0
            var item = record.item
            item.deckID = deck.id
            record = PoemDeckItemRecord(item: item, itemType: record.itemType)
            return record
        }
    )
    var invalid = preview.replacements[1]
    invalid.deckID = UUID()

    await #expect(throws: Error.self) {
        try await store.reconcileItemTypeAndItems(
            expectedItemType: preview.originalItemType,
            updatedItemType: preview.updatedItemType,
            replacements: [preview.replacements[0], invalid]
        )
    }
    let after = try #require(await store.fetchItem(id: fixture.records[0].item.id))
    #expect(after.item == before.item)
    #expect(after.itemType == before.itemType)
}

private func textField(_ name: String, in record: GeneratedDeckDraft.TextItem) -> String? {
    record.fields[name]
}

private func poemFixture(
    lines: [String],
    corruptedPromptAtAnswerIndex: Int? = nil
) -> (itemType: ItemType, records: [PoemDeckItemRecord]) {
    let front = FieldDef(name: "Front", type: .text, isRequired: true)
    let back = FieldDef(name: "Back", type: .text, isRequired: true)
    let attribution = FieldDef(name: "Attribution", type: .text, isRequired: true)
    let itemType = ItemType(
        name: "Poem Line",
        fields: [front, back, attribution],
        templates: [Template(
            name: "Card",
            layout: .focus,
            components: [
                TemplateComponent(
                    region: .label,
                    purpose: .supporting,
                    source: .field(attribution.id)
                ),
                TemplateComponent(
                    region: .primary,
                    purpose: .question,
                    source: .field(front.id)
                ),
                TemplateComponent(
                    region: .secondary,
                    purpose: .expectedAnswer,
                    source: .field(back.id),
                    presentation: Presentation(reveal: .hiddenUntilAnswer)
                ),
            ],
            interaction: .reveal,
            skill: Skill(input: .text, output: .freeResponse, operation: .recall)
        )]
    )
    let records = (1 ..< lines.count).map { answerIndex in
        let start = max(0, answerIndex - 2)
        var prompt = lines[start ..< answerIndex].joined(separator: "\n")
        if corruptedPromptAtAnswerIndex == answerIndex, answerIndex >= 2 {
            prompt = "wrong\n" + lines[answerIndex - 1]
        }
        let item = Item(
            itemTypeID: itemType.id,
            fields: [
                .init(fieldID: front.id, value: .text(prompt)),
                .init(fieldID: back.id, value: .text(lines[answerIndex])),
                .init(fieldID: attribution.id, value: .text("Poem · Author")),
            ]
        )
        return PoemDeckItemRecord(item: item, itemType: itemType)
    }
    return (itemType, records)
}

@Test(arguments: [
    ("Напитись голосу твого", "Напитись голосу твого,", false),
    ("  FIRST   LINE!", "first line", false),
    ("Café", "Cafe\u{301}.", false),
    ("Cafe", "Café", true),
    ("Кавказ", "За горами гори, хмарою повиті,", true),
    ("…", "!", true),
    ("First", "First line", true),
])
func poemOpeningPolicyPreservesWordsAndAccents(title: String, line: String, needed: Bool) {
    #expect(PoemCardPlanner.needsOpeningCard(title: title, firstLine: line) == needed)
}

@Test func poemOpeningPlanLeavesContinuationPromptsAndStanzasUnchanged() {
    let poem = PoemDeckGenerator.parse("Start\nA\nB\n\nC\nA\nB\nD")
    let cards = PoemCardPlanner.cards(for: poem, title: "A different title")
    #expect(cards.count == poem.lines.count)
    #expect(cards.first?.prompt == PoemCardPlanner.openingPrompt)
    #expect(cards.first?.answer == "Start")
    #expect(cards.dropFirst().map(\.prompt) == PoemPromptPlanner.prompts(for: poem))
    #expect(cards[3].answer == "\nC")
    #expect(PoemCardPlanner.cards(for: poem, title: "START!") == Array(cards.dropFirst()))
}

private func storedPoemRecords(_ store: ItemStore, deckID: UUID) async throws -> [PoemDeckItemRecord] {
    let summaries = try await store.listItems(scope: .deck(deckID, includeDescendants: false), sort: .createdAscending)
    var records: [PoemDeckItemRecord] = []
    for summary in summaries {
        let loaded = try #require(await store.fetchItem(id: summary.id))
        records.append(.init(item: loaded.item, itemType: loaded.itemType, createdAt: summary.createdAt))
    }
    return records
}

@Test func openingUpgradePreservesLearnedCardsAndIsRepeatSafe() async throws {
    let directory = TestTemporaryDirectory.url.appendingPathComponent("poem-opening-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    let fixture = poemFixture(lines: ["one", "two", "three", "four"])
    _ = try await store.createItemType(fixture.itemType)
    let deck = try await store.createDeck(Deck(name: "Different title"))
    for record in fixture.records {
        var item = record.item
        item.deckID = deck.id
        _ = try await store.createItem(item)
    }
    let originalRecords = try await storedPoemRecords(store, deckID: deck.id)
    let due = try await store.fetchDueCards(scope: .deck(deck.id, includeDescendants: false), asOf: .now, limit: nil)
    let learned = try #require(due.first)
    _ = try await store.submitReview(cardID: learned.id, rating: .good, now: .now)
    let learnedCard = try await store.card(id: learned.id)
    let preview = try PoemDeckReconciler.preview(
        sourceText: "one\ntwo\nthree\nfour", records: originalRecords, title: deck.name, deckID: deck.id
    )
    #expect(preview.addedCount == 1)
    #expect(preview.changes.isEmpty)
    let order = try #require(preview.order)
    let cursor = try await store.currentChangeCursor()
    _ = try await store.executeItemBulk(preview.operations, dryRun: true, orderedDeck: order)
    #expect(try await store.currentChangeCursor() == cursor)
    #expect(try await storedPoemRecords(store, deckID: deck.id) == originalRecords)
    _ = try await store.reconcileOrderedDeckItems(preview.operations, order: order)
    let upgraded = try await storedPoemRecords(store, deckID: deck.id)
    #expect(upgraded.count == originalRecords.count + 1)
    #expect(upgraded.first?.item.id == preview.openingCard?.id)
    #expect(Array(upgraded.dropFirst()) == originalRecords)
    #expect(try await store.card(id: learned.id) == learnedCard)
    #expect(try await store.reviewLogCount(for: learned.id) == 1)
    let newQueue = try await store.fetchDueCards(scope: .deck(deck.id, includeDescendants: false), asOf: .now, limit: nil)
    #expect(newQueue.first?.item.id == preview.openingCard?.id)
    #expect(Set(newQueue.map(\.id)).isSuperset(of: Set(due.dropFirst().map(\.id))))
    let snapshot = try PoemDeckReconciler.snapshot(records: upgraded.reversed())
    #expect(snapshot.sourceText == "one\ntwo\nthree\nfour")
    #expect(snapshot.orderedRecords.map(\.item) == originalRecords.map(\.item))
    #expect(snapshot.openingRecord?.item.id == preview.openingCard?.id)
    let repeated = try PoemDeckReconciler.preview(
        sourceText: snapshot.sourceText, records: upgraded, title: deck.name, deckID: deck.id
    )
    #expect(!repeated.hasChanges)

    // Portable decks retain the discriminator, so opening answers do not
    // become an extra source line after a content-only round trip.
    let exportURL = directory.appendingPathComponent("poem.neodeck")
    try await PortableDeck.export(deckID: deck.id, from: store, to: exportURL)
    let target = try ItemStore(databaseURL: directory.appendingPathComponent("target.sqlite"))
    try await target.bootstrap()
    let imported = try await PortableDeck.importDeck(from: exportURL, into: target)
    let importedDeck = try #require(imported.deckIDs.first)
    let importedSnapshot = try PoemDeckReconciler.snapshot(records: await storedPoemRecords(target, deckID: importedDeck))
    #expect(importedSnapshot.openingRecord != nil)
    #expect(importedSnapshot.sourceText == snapshot.sourceText)

    let openingInfo = try await store.itemRecord(id: #require(preview.openingCard?.id))
    let openingCardID = try #require(openingInfo.cardIDs.first)
    _ = try await store.submitReview(cardID: openingCardID, rating: .good, now: .now)
    let learnedOpening = try await store.card(id: openingCardID)
    let edit = try PoemDeckReconciler.preview(
        sourceText: "new first\ntwo\nthree\nfour", records: upgraded, title: deck.name, deckID: deck.id
    )
    _ = try await store.reconcileOrderedDeckItems(edit.operations, order: #require(edit.order))
    #expect(try await store.card(id: openingCardID) == learnedOpening)
    #expect(try await store.card(id: learned.id) == learnedCard)
    let edited = try await storedPoemRecords(store, deckID: deck.id)
    let retirement = try PoemDeckReconciler.preview(
        sourceText: "new first\ntwo\nthree\nfour", records: edited, title: "NEW FIRST!", deckID: deck.id
    )
    #expect(retirement.retiredOpeningCard?.id == openingInfo.item.id)
    _ = try await store.reconcileOrderedDeckItems(retirement.operations, order: #require(retirement.order))
    let retired = try await storedPoemRecords(store, deckID: deck.id)
    #expect(retired.count == originalRecords.count)
    #expect(retired.map { $0.item.id } == originalRecords.map { $0.item.id })
    #expect(try await store.card(id: learned.id) == learnedCard)
    #expect(try PoemDeckReconciler.snapshot(records: retired).sourceText == "new first\ntwo\nthree\nfour")
}

@Test func poemOpeningCanBeUpdatedOrExplicitlyRetired() throws {
    let fixture = poemFixture(lines: ["one", "two", "three"])
    let deckID = UUID()
    let records = fixture.records.map { record in
        var item = record.item
        item.deckID = deckID
        return PoemDeckItemRecord(item: item, itemType: record.itemType)
    }
    let added = try PoemDeckReconciler.preview(sourceText: "one\ntwo\nthree", records: records, title: "Poem", deckID: deckID)
    let opening = try #require(added.openingCard)
    let upgraded = [PoemDeckItemRecord(item: opening, itemType: fixture.itemType)] + records
    let updated = try PoemDeckReconciler.preview(sourceText: "new first\ntwo\nthree", records: upgraded, title: "Poem", deckID: deckID)
    #expect(updated.openingCard?.id == opening.id)
    #expect(updated.addedCount == 0)
    #expect(updated.retiredCount == 0)
    #expect(updated.changes.contains { $0.itemID == opening.id && $0.newAnswer == "new first" })
    let retired = try PoemDeckReconciler.preview(sourceText: "one\ntwo\nthree", records: upgraded, title: "ONE!", deckID: deckID)
    #expect(retired.openingCard == nil)
    #expect(retired.retiredCount == 1)
    #expect(retired.retiredOpeningCard?.id == opening.id)
    #expect(retired.order?.orderedItemIDs == records.map { $0.item.id })
    #expect(throws: PoemDeckReconciliationError.invalidOpeningCard) {
        try PoemDeckReconciler.snapshot(records: upgraded + [upgraded[0]])
    }
    let back = try #require(fixture.itemType.field(named: "Back"))
    var corrupt = opening
    corrupt.fields.removeAll { $0.fieldID == back.id }
    corrupt.fields.append(.init(fieldID: back.id, value: .text("wrong line")))
    #expect(throws: PoemDeckReconciliationError.invalidOpeningCard) {
        try PoemDeckReconciler.snapshot(records: [PoemDeckItemRecord(item: corrupt, itemType: fixture.itemType)] + records)
    }
}

@Test @MainActor func generatingTheSameDeckAgainReusesThePendingCommandIdentity() throws {
    let parent = UUID()
    let input = PoemDeckInput(destinationDeckID: parent, author: "Author", title: "Title", text: "one\ntwo\nthree")
    let controller = GeneratedDeckCreationController()

    let first = controller.stabilize(try PoemDeckGenerator.prepare(input: input))
    let repeated = controller.stabilize(try PoemDeckGenerator.prepare(input: input))
    #expect(repeated.command.id == first.command.id)

    var edited = input
    edited.text += "\nfour"
    let changed = controller.stabilize(try PoemDeckGenerator.prepare(input: edited))
    #expect(changed.command.id != first.command.id)

    var moved = edited
    moved.destinationDeckID = UUID()
    let relocated = controller.stabilize(try PoemDeckGenerator.prepare(input: moved))
    #expect(relocated.command.id != changed.command.id)
    #expect(relocated.parentDeckID == moved.destinationDeckID)

    // Only the latest pending creation is retained for recovery.
    #expect(controller.stabilize(try PoemDeckGenerator.prepare(input: input)).command.id != first.command.id)
}

@Test @MainActor func generationDeliversOnlyCurrentInputAndReportsFailures() async throws {
    let input = PoemDeckInput(destinationDeckID: UUID(), author: "Author", title: "Title", text: "one\ntwo")
    let controller = GeneratedDeckCreationController()
    var delivered: [GeneratedDeckCreation] = []
    var errors: [any Error] = []

    controller.generate(prepare: { try PoemDeckGenerator.prepare(input: input) }, isCurrent: { true },
                        onPrepared: { delivered.append($0) }, onError: { errors.append($0) })
    #expect(controller.isGenerating)
    while controller.isGenerating { await Task.yield() }
    #expect(delivered.count == 1 && errors.isEmpty)

    controller.generate(prepare: { try PoemDeckGenerator.prepare(input: input) }, isCurrent: { false },
                        onPrepared: { delivered.append($0) }, onError: { errors.append($0) })
    while controller.isGenerating { await Task.yield() }
    #expect(delivered.count == 1 && errors.isEmpty)

    controller.generate(prepare: { try PoemDeckGenerator.prepare(input: PoemDeckInput(author: "Author", title: "Title", text: "one\ntwo")) },
                        isCurrent: { true },
                        onPrepared: { delivered.append($0) }, onError: { errors.append($0) })
    while controller.isGenerating { await Task.yield() }
    #expect(delivered.count == 1)
    #expect(errors.first as? PoemDeckBuilderError == .missingDestinationDeck)
}

@Test func poemAndProseBuildersShareOneInputType() {
    let input = DeckBuilderTextInput(author: "A", title: "T", text: "x")
    let poem: PoemDeckInput = input
    #expect(poem.hasDraft)
    #expect(!DeckBuilderTextInput().hasDraft)
}
