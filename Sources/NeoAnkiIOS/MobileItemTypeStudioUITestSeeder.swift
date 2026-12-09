import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import PoemDeckBuilder

/// Deterministic repository fixtures for isolated iOS UI journeys. The reset
/// launch argument is required so normal app launches can never seed content.
enum MobileItemTypeStudioUITestSeeder {
    private static let scenario = "item-type-studio"
    static let legacyItemTypeID = UUID(
        uuidString: "B3000001-0000-4000-8000-000000000001"
    )!
    static let legacyCardSetupID = UUID(
        uuidString: "B3000001-0010-4000-8000-000000000001"
    )!
    static let legacyAdditionalComponentID = UUID(
        uuidString: "B3000001-0022-4000-8000-000000000001"
    )!

    static func seedIfRequested(library: any LibraryRepository) async throws {
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("-NeoAnkiUITestingReset"),
              process.environment["NEOANKI_TEST_SCENARIO"] == scenario
        else {
            return
        }
        try await seed(library: library)
    }

    /// Repository-only and repeat-safe, so headless tests share the fixture.
    static func seed(library: any LibraryRepository) async throws {
        let catalog = try await library.loadItemTypeCatalog()
        if catalog.allItemTypes.contains(where: { $0.id == legacyItemTypeID }) == false {
            try await seedLegacyEditableItemType(library: library)
        }
        if catalog.includedWithDecks.contains(where: { $0.deckPath == "Studio Fixtures" }) == false {
            try await importReadOnlyItemType(library: library)
        }
    }

    private static func seedLegacyEditableItemType(
        library: any LibraryRepository
    ) async throws {
        let front = FieldDef(
            id: UUID(uuidString: "B3000001-0001-4000-8000-000000000001")!,
            name: "Front",
            type: .text,
            isRequired: true
        )
        let back = FieldDef(
            id: UUID(uuidString: "B3000001-0002-4000-8000-000000000001")!,
            name: "Back",
            type: .text,
            isRequired: true
        )
        let cloze = FieldDef(
            id: UUID(uuidString: "B3000001-0003-4000-8000-000000000001")!,
            name: "Cloze Text",
            type: .cloze,
            isRequired: false
        )
        let notes = FieldDef(
            id: UUID(uuidString: "B3000001-0004-4000-8000-000000000001")!,
            name: "Legacy Notes",
            type: .text
        )
        let legacy = Template(
            id: legacyCardSetupID,
            name: "Legacy Additional",
            layout: .focus,
            components: [
                TemplateComponent(
                    id: UUID(uuidString: "B3000001-0020-4000-8000-000000000001")!,
                    region: .primary,
                    purpose: .question,
                    source: .field(front.id)
                ),
                TemplateComponent(
                    id: UUID(uuidString: "B3000001-0021-4000-8000-000000000001")!,
                    region: .secondary,
                    purpose: .expectedAnswer,
                    source: .field(back.id),
                    presentation: Presentation(reveal: .hiddenUntilAnswer)
                ),
                // Purpose/region is intentionally noncanonical. The Studio must
                // surface it under Additional content without normalizing it.
                TemplateComponent(
                    id: legacyAdditionalComponentID,
                    region: .secondary,
                    purpose: .supporting,
                    source: .field(notes.id)
                ),
            ],
            interaction: .reveal,
            skill: Skill(input: .text, output: .text, operation: .recall)
        )
        let clozeSetup = Template(
            id: UUID(uuidString: "B3000001-0011-4000-8000-000000000001")!,
            name: "Cloze Fixture",
            prompt: Side(slots: [
                Slot(
                    source: .field(cloze.id),
                    presentation: Presentation(reveal: .hiddenUntilAnswer)
                ),
            ]),
            answer: Side(slots: [Slot(source: .field(cloze.id))]),
            interaction: .cloze,
            skill: Skill(input: .text, output: .freeResponse, operation: .recall)
        )
        let itemType = ItemType(
            id: legacyItemTypeID,
            name: "Studio Legacy Fixture",
            fields: [front, back, cloze, notes],
            templates: [legacy, clozeSetup]
        )
        _ = try await library.createItemType(itemType)
        _ = try await library.createItem(
            Item(
                itemTypeID: itemType.id,
                fields: [
                    FieldValue(fieldID: front.id, value: .text("Question")),
                    FieldValue(fieldID: back.id, value: .text("Answer")),
                    FieldValue(fieldID: cloze.id, value: .empty),
                    FieldValue(fieldID: notes.id, value: .text("Preserve me")),
                ]
            ),
            asOf: Date(timeIntervalSince1970: 1_725_000_000)
        )
    }

    private static func importReadOnlyItemType(
        library: any LibraryRepository
    ) async throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("neoanki-ios-studio-\(UUID().uuidString)", isDirectory: true)
        let bundle = workspace.appendingPathComponent("Fixture.neoanki", isDirectory: true)
        let items = bundle.appendingPathComponent("items", isDirectory: true)
        try FileManager.default.createDirectory(at: items, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let records = [
            #"{"kind":"neoanki","version":3,"root":"root","parts":["items/items.jsonl"]}"#,
            #"{"kind":"type","id":"included","name":"Read-only Fixture","fields":[{"id":"prompt","name":"Prompt","type":"text","required":true},{"id":"answer","name":"Answer","type":"text","required":true}],"templates":[{"name":"Recall","prompt":[{"field":"prompt"}],"answer":[{"field":"answer"}],"interaction":"reveal","skill":{"input":"text","output":"text","operation":"recall"}}]}"#,
            #"{"kind":"deck","id":"root","name":"Studio Fixtures","itemTypes":["included"],"defaultType":"included"}"#,
        ]
        try (records.joined(separator: "\n") + "\n").write(
            to: bundle.appendingPathComponent(AuthoredDeck.manifestName),
            atomically: true,
            encoding: .utf8
        )
        try Data().write(to: items.appendingPathComponent("items.jsonl"))
        _ = try await library.importAuthoredDeck(from: bundle)
    }
}

private enum MobileRedesignFixtureError: LocalizedError {
    case attentionCardDidNotReachLapseThreshold

    var errorDescription: String? {
        "The repeated-forgetting fixture did not reach the attention threshold."
    }
}

/// Real repository content for visual acceptance; gated by reset + scenario.
enum MobileRedesignUITestSeeder {
    static func seedIfRequested(library: any LibraryRepository) async throws {
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("-NeoAnkiUITestingReset"),
              process.environment["NEOANKI_TEST_SCENARIO"] == "mobile-redesign" else { return }
        if process.environment["NEOANKI_TEST_POETRY_REVEAL"] == "1" {
            try await seedPoetryReveal(library: library)
            return
        }
        if process.environment["NEOANKI_TEST_ANSWER_REVIEW"] == "1" {
            try await seedAnswerReview(library: library)
            return
        }
        if process.environment["NEOANKI_TEST_COURSE_STUDY"] == "1" {
            try await seedCourseStudy(library: library)
            return
        }
        if process.environment["NEOANKI_TEST_EXTRA_STUDY"] == "1" {
            try await seedExtraStudy(library: library)
            return
        }
        try await seed(library: library)
    }

    private static func seedPoetryReveal(library: any LibraryRepository) async throws {
        guard try await library.items(scope: .allDecks, sort: .createdAscending, search: "").isEmpty else { return }
        let deck = try await library.createDeck(Deck(name: "Poetry Reveal"))
        let opening = "І все спочиває. Тільки я, мов окаянний,"
        let poem = opening + "\nІ день і ніч плачу"
        // A title matching the first line makes the builder generate just one recall card.
        let creation = try PoemDeckGenerator.prepare(input: .init(
            destinationDeckID: deck.id, author: "Тарас Шевченко", title: opening, text: poem
        ))
        _ = try await NativeDeckCreation(library: library).create(
            creation.prepared, parentDeckID: deck.id,
            context: NativeCommandContext(operation: "poetry-reveal-fixture", input: Data(poem.utf8))
        )
    }

    /// A single real card keeps answer-review checks independent of media,
    /// recordings, and repeated-grading setup in the full visual inventory.
    static func seedAnswerReview(library: any LibraryRepository) async throws {
        guard try await library.items(scope: .allDecks, sort: .createdAscending, search: "").isEmpty else { return }
        let deck = try await library.createDeck(Deck(name: "Answer Review"))
        let prompt = FieldDef(name: "Prompt", type: .text, isRequired: true)
        let answer = FieldDef(name: "Answer", type: .text, isRequired: true)
        let type = ItemType(name: "Answer Review", fields: [prompt, answer], templates: [
            Template(name: "Edit", layout: .focus, components: [
                TemplateComponent(region: .label, purpose: .supporting, source: .literal("Fix the sentence.")),
                TemplateComponent(region: .primary, purpose: .question, source: .field(prompt.id)),
                TemplateComponent(region: .supporting, purpose: .supporting,
                    source: .literal("Both speakers know which meeting was canceled.")),
                TemplateComponent(region: .secondary, purpose: .expectedAnswer, source: .field(answer.id),
                    presentation: Presentation(reveal: .hiddenUntilAnswer)),
                TemplateComponent(region: .supporting, purpose: .supporting,
                    source: .literal("Use the because both speakers know which meeting is meant."),
                    presentation: Presentation(reveal: .hiddenUntilAnswer)),
                TemplateComponent(region: .supporting, purpose: .supporting,
                    source: .literal("Repair needed."), presentation: Presentation(reveal: .hiddenUntilAnswer)),
            ], interaction: .type, skill: Skill(input: .text, output: .text, operation: .recall))
        ])
        _ = try await library.createItemType(type)
        _ = try await library.createItem(Item(itemTypeID: type.id, fields: [
            FieldValue(fieldID: prompt.id, value: .text("They canceled meeting.")),
            FieldValue(fieldID: answer.id, value: .text("They canceled the meeting.")),
        ], deckID: deck.id))
    }

    private static func seedExtraStudy(library: any LibraryRepository) async throws {
        guard try await library.items(scope: .allDecks, sort: .createdAscending, search: "").isEmpty else { return }
        let deck = try await library.createDeck(Deck(name: "Extra Study", newCardsPerDay: 1))
        let now = Date.now
        for index in 1...4 {
            _ = try await library.createItem(Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
                .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Question \(index)")),
                .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer \(index)")),
            ], deckID: deck.id), asOf: now.addingTimeInterval(Double(index - 10)))
        }
    }

    private static func seedCourseStudy(library: any LibraryRepository) async throws {
        guard try await library.items(scope: .allDecks, sort: .createdAscending, search: "").isEmpty else { return }
        let course = try await library.createDeck(Deck(name: "Japanese Academy - Level 1"))
        let chapter = try await library.createDeck(Deck(name: "Chapter", parentID: course.id))
        let title = FieldDef(name: "Lesson", type: .text, isRequired: true)
        let reading = FieldDef(name: "Reading 01", type: .richText, isRequired: true)
        let annotatedReading = FieldDef(name: "Furigana example", type: .richText)
        let example = FieldDef(name: "Reading 02", type: .richText)
        let illustration = FieldDef(name: "Illustration", type: .image)
        let summary = FieldDef(name: "Reading 03", type: .richText)
        let lesson = ItemType(name: "Japanese Academy Lesson", fields: [title, reading, annotatedReading, example, illustration, summary], templates: [
            Template(name: "Lesson reader", prompt: Side(slots: [.init(source: .field(title.id))]),
                answer: Side(slots: [.init(source: .field(reading.id))]), interaction: .reveal,
                skill: Skill(input: .text, output: .text, operation: .recall), generateWhen: .fieldEmpty(title.id))
        ])
        _ = try await library.createItemType(lesson)
        let word = FieldDef(name: "Word", type: .text, isRequired: true)
        let sentence = FieldDef(name: "Sentence", type: .text, isRequired: true)
        let answer = FieldDef(name: "Translation", type: .text, isRequired: true)
        let readings = FieldDef(name: "Sentence with readings", type: .richText)
        let vocabulary = ItemType(name: "Japanese Academy Vocabulary", fields: [word, sentence, answer, readings], templates: [
            Template(name: "Word and sentence", layout: .focus, components: [
                .init(region: .primary, purpose: .question, source: .field(word.id)),
                .init(region: .secondary, purpose: .question, source: .field(sentence.id)),
                .init(region: .secondary, purpose: .expectedAnswer, source: .field(answer.id),
                    presentation: Presentation(reveal: .hiddenUntilAnswer)),
                .init(region: .supporting, purpose: .supporting, source: .field(readings.id),
                    presentation: Presentation(reveal: .hiddenUntilAnswer)),
            ], interaction: .reveal, skill: Skill(input: .text, output: .text, operation: .recall))
        ])
        _ = try await library.createItemType(vocabulary)
        let imageData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aE1wAAAAASUVORK5CYII=")!
        let image = try await library.reserveMedia(data: imageData, kind: .image,
            altText: "Noun lesson illustration", asOf: .now).reference
        for number in 1...2 {
            let deck = try await library.createDeck(Deck(name: "Unit \(number)", parentID: chapter.id))
            var lessonFields: [FieldValue] = [
                .init(fieldID: title.id, value: .text(number == 1 ? "Lesson 1.1: Nouns" : "Lesson 1.2: Particles")),
                .init(fieldID: reading.id, value: .rich([Span(number == 1 ? "Lesson reading about nouns." : "Lesson reading about particles.")])),
            ]
            if number == 1 {
                lessonFields += [
                    .init(fieldID: annotatedReading.id, value: .rich([
                        Span("田中", styles: [.bold], ruby: RubyAnnotation(reading: "たなか"), language: "ja"),
                        Span("さんが"),
                        Span("学校", ruby: RubyAnnotation(reading: "がっこう"), language: "ja"),
                        Span("に来ました（例）。"),
                    ])),
                    .init(fieldID: example.id, value: .rich([Span(String(repeating:
                        "学校 means school. Japanese nouns can name a person, a place, or a thing.\n\n", count: 16))])),
                    .init(fieldID: illustration.id, value: .media(image)),
                    .init(fieldID: summary.id, value: .rich([Span("End of the noun lesson.")])),
                ]
            }
            _ = try await library.createItem(Item(itemTypeID: lesson.id, fields: lessonFields,
                tags: ["lesson:1.\(number)", "migaku:unit-\(number)"], deckID: deck.id))
            _ = try await library.createItem(Item(itemTypeID: vocabulary.id, fields: [
                .init(fieldID: word.id, value: .text(number == 1 ? "学校" : "公園", lang: "ja")),
                .init(fieldID: sentence.id, value: .text(number == 1 ? "学校です。" : "公園です。", lang: "ja")),
                .init(fieldID: answer.id, value: .text(number == 1 ? "It is a school." : "It is a park.")),
                .init(fieldID: readings.id, value: number == 1 ? .rich([
                    Span("学校", ruby: RubyAnnotation(reading: "がっこう"), language: "ja"),
                    Span("です。"),
                ]) : .empty),
            ], tags: ["lesson:1.\(number)", "migaku:word-\(number)"], deckID: deck.id),
                asOf: .now.addingTimeInterval(Double(number - 10)))
        }
    }

    // Repository-only setup is also exercised headlessly on macOS, so a new
    // interaction cannot silently truncate the remaining mobile fixtures.
    static func seed(library: any LibraryRepository) async throws {
        guard try await library.items(scope: .allDecks, sort: .createdAscending, search: "").isEmpty else { return }
        let root = try await library.createDeck(Deck(name: "Study Fixtures"))
        let media = await library.mediaStore()
        let imageData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aE1sAAAAASUVORK5CYII=")!
        for (index, interaction) in Interaction.allCases.enumerated() {
            let deck = try await library.createDeck(Deck(name: interaction.rawValue, parentID: root.id))
            let frontType: FieldType = interaction == .cloze ? .cloze : interaction == .imageOcclusion ? .imageOcclusion : .text
            let front = FieldDef(name: "Question", type: frontType, isRequired: true)
            let back = FieldDef(name: "Answer", type: .text, isRequired: false)
            let visual = FieldDef(name: "Image", type: .image)
            let layout = CardLayoutID.allCases[index % CardLayoutID.allCases.count]
            var components = [TemplateComponent(region: .primary, purpose: .question, source: .field(front.id))]
            if interaction != .audioSubmission {
                components.append(TemplateComponent(region: .secondary, purpose: .expectedAnswer,
                    source: .field(back.id), presentation: Presentation(reveal: .hiddenUntilAnswer)))
            }
            if layout == .mediaAside || layout == .mediaHero {
                components.append(TemplateComponent(region: .media, purpose: .supporting, source: .field(visual.id)))
            }
            let type = ItemType(name: "Fixture \(interaction.rawValue)", fields: [front, back, visual], templates: [
                Template(name: interaction.rawValue, layout: layout, components: components, interaction: interaction,
                    skill: Skill(input: interaction == .imageOcclusion ? .image : .text, output: interaction == .audioSubmission || interaction == .record ? .audio : .text,
                        operation: interaction == .audioSubmission ? .explain : interaction == .arrange ? .order : .recall))
            ])
            _ = try await library.createItemType(type)
            let question: ContentValue
            switch interaction {
            case .cloze:
                question = .cloze("The answer is Paris.", blanks: [ClozeSpan(group: 1, start: 14, length: 5)])
            case .imageOcclusion:
                let image = try await library.reserveMedia(data: imageData, kind: .image,
                    altText: "Occlusion fixture image", asOf: .now).reference
                question = .imageOcclusion(ImageOcclusionContent(image: image, masks: [
                    ImageOcclusionMask(group: 1, rect: OcclusionRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5), answerText: "Paris")
                ], nextGroup: 2))
            default:
                question = .text("Practice \(interaction.rawValue): what do you remember?")
            }
            var fields = [FieldValue(fieldID: front.id, value: question)]
            fields.append(FieldValue(fieldID: back.id, value: interaction == .audioSubmission ? .empty : .text(interaction == .arrange ? "one two three" : "Paris")))
            if layout == .mediaAside || layout == .mediaHero,
               let image = try await media?.ingest(data: imageData, kind: .image, fileExtension: "png", altText: "A small white sample image") {
                fields.append(FieldValue(fieldID: visual.id, value: .media(image)))
            }
            _ = try await library.createItem(Item(itemTypeID: type.id, fields: fields, deckID: deck.id))
        }
        let attentionDeck = try await library.createDeck(Deck(name: "Needs Attention", parentID: root.id))
        if let basic = try await library.loadItemTypes().itemTypes.first(where: { $0.name == "Basic" }) {
            let item = Item(itemTypeID: basic.id, fields: basic.fields.map {
                FieldValue(fieldID: $0.id, value: .text($0.name == "Front" ? "Repeatedly forgotten prompt" : "Private answer"))
            }, deckID: attentionDeck.id)
            _ = try await library.createItem(item)
            if let due = try await library.dueCards(scope: .deck(attentionDeck.id), asOf: .now).first {
                // Exercise public grading enough times to cross the warning threshold.
                let start = Date.now
                // Cross the leech threshold with room for scheduler phase
                // transitions. Reviews use the public path just like a learner.
                for day in 0..<20 {
                    let instant = start.addingTimeInterval(Double(day) * 2)
                    _ = try await library.submitReview(cardID: due.id, rating: .easy, asOf: instant, durationMilliseconds: 1000)
                    _ = try await library.submitReview(cardID: due.id, rating: .again, asOf: instant.addingTimeInterval(1), durationMilliseconds: 1000)
                }
                let attentionItem = try await library.items(
                    scope: .deck(attentionDeck.id), sort: .createdAscending, search: ""
                ).first
                guard attentionItem?.schedule?.needsAttention == true else {
                    throw MobileRedesignFixtureError.attentionCardDidNotReachLapseThreshold
                }
            }
        }
        let savedDeck = try await library.createDeck(Deck(name: "Saved Recording", parentID: root.id))
        let prompt = FieldDef(name: "Prompt", type: .text, isRequired: true)
        let spoken = ItemType(name: "Saved Recording", fields: [prompt], templates: [Template(
            name: "Spoken", prompt: Side(slots: [Slot(source: .field(prompt.id))]), answer: Side(slots: []),
            interaction: .audioSubmission, skill: Skill(input: .text, output: .audio, operation: .explain))])
        _ = try await library.createItemType(spoken)
        _ = try await library.createItem(Item(itemTypeID: spoken.id, fields: [FieldValue(fieldID: prompt.id, value: .text("Explain your favorite book"))], deckID: savedDeck.id))
        if let due = try await library.dueCards(scope: .deck(savedDeck.id), asOf: .now).first {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("fixture-\(UUID().uuidString).m4a")
            defer { try? FileManager.default.removeItem(at: file) }
            // Valid silent AAC permits persistence/playback without host capture.
            let audio = Data(base64Encoded: "AAAAHGZ0eXBNNEEgAAACAE00QSBpc29taXNvMgAAAAhmcmVlAAAAXW1kYXTeAgBMYXZjNjIuMjguMTAxAAIwQA4BGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHAAADP21vb3YAAABsbXZoZAAAAAAAAAAAAAAAAAAAA+gAAAfQAAEAAAEAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIAAAJpdHJhawAAAFx0a2hkAAAAAwAAAAAAAAAAAAAAAQAAAAAAAAfQAAAAAAAAAAAAAAABAQAAAAABAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAJGVkdHMAAAAcZWxzdAAAAAAAAAABAAAH0AAABAAAAQAAAAAB4W1kaWEAAAAgbWRoZAAAAAAAAAAAAAAAAAAAH0AAAEKAVcQAAAAAAC1oZGxyAAAAAAAAAABzb3VuAAAAAAAAAAAAAAAAU291bmRIYW5kbGVyAAAAAYxtaW5mAAAAEHNtaGQAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAAVBzdGJsAAAAanN0c2QAAAAAAAAAAQAAAFptcDRhAAAAAAAAAAEAAAAAAAAAAAABABAAAAAAH0AAAAAAADZlc2RzAAAAAAOAgIAlAAEABICAgBdAFQAAAAAAfQAAAAE/BYCAgAUViFblAAaAgIABAgAAACBzdHRzAAAAAAAAAAIAAAAQAAAEAAAAAAEAAAKAAAAAHHN0c2MAAAAAAAAAAQAAAAEAAAARAAAAAQAAAFhzdHN6AAAAAAAAAAAAAAARAAAAFQAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAUc3RjbwAAAAAAAAABAAAALAAAABpzZ3BkAQAAAHJvbGwAAAACAAAAAf//AAAAHHNiZ3AAAAAAcm9sbAAAAAEAAAARAAAAAQAAAGJ1ZHRhAAAAWm1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAALWlsc3QAAAAlqXRvbwAAAB1kYXRhAAAAAQAAAABMYXZmNjIuMTIuMTAx")!
            try audio.write(to: file)
            _ = try await library.completeAudioSubmission(StudyResponseDraft(cardID: due.id, fileURL: file, durationMilliseconds: 2000, capturedAt: .now))
        }
        let authoringFields = [
            FieldDef(name: "Prompt", type: .text, isRequired: true),
            FieldDef(name: "Answer", type: .text, isRequired: true),
            FieldDef(name: "Number", type: .number),
            FieldDef(name: "Rich Text", type: .richText),
            FieldDef(name: "Cloze", type: .cloze),
            FieldDef(name: "Image", type: .image),
            FieldDef(name: "GIF", type: .gif),
            FieldDef(name: "Audio", type: .audio),
            FieldDef(name: "Video", type: .video),
        ]
        let authoringType = ItemType(name: "All Field Types", fields: authoringFields, templates: [Template(
            name: "Recall", prompt: Side(slots: [Slot(source: .field(authoringFields[0].id))]),
            answer: Side(slots: [Slot(source: .field(authoringFields[1].id))]), interaction: .reveal,
            skill: Skill(input: .text, output: .text, operation: .recall))])
        _ = try await library.createItemType(authoringType)
        let authoringImage = try await library.reserveMedia(data: imageData, kind: .image, altText: "Authoring image", asOf: .now).reference
        let authoringValues: [ContentValue] = [.text("Authoring media fixture"), .text("An answer"), .number(42.5),
            .rich([Span("Formatted text", styles: [.bold])]), .cloze("A blank to edit", blanks: [ClozeSpan(group: 1, start: 2, length: 5)]),
            .media(authoringImage), .empty, .empty, .empty]
        _ = try await library.createItem(Item(itemTypeID: authoringType.id,
            fields: zip(authoringFields, authoringValues).map { FieldValue(fieldID: $0.id, value: $1) },
            deckID: root.id))
        let longDeck = try await library.createDeck(Deck(name: "Long Content", parentID: root.id))
        let basic = try await library.loadItemTypes().itemTypes.first { $0.name == "Basic" }
        if let basic {
            _ = try await library.createItem(Item(itemTypeID: basic.id, fields: basic.fields.map {
                FieldValue(fieldID: $0.id, value: .text(String(repeating: $0.name == "Front" ? "A long question invites careful reading. " : "CONCEALED ANSWER with a detailed explanation. ", count: 60)))
            }, deckID: longDeck.id))
        }
    }
}
