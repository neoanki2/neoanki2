import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

@Test func courseRecognitionCountsInJapaneseAndRetainsOriginalReviewEvidence() async throws {
    let root = TestTemporaryDirectory.url.appendingPathComponent("course-vocabulary-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try ItemStore(databaseURL: root.appendingPathComponent("library.sqlite"), starterItemTypes: [])
    try await store.bootstrap()
    let database = await store.database
    let start = Date(timeIntervalSince1970: 1_767_225_600)

    let legacy = BuiltInItemTypes.basic
    let term = VocabularyTerm(language: "ja", expression: "ねこ")
    let source = Item(itemTypeID: legacy.id, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("ねこが昼寝する。")),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("A cat takes a nap."))
    ], tags: ["source:vocabulary-fixture"])
    try await database.createScopedType(legacy, deckID: nil, shared: false)
    let previous = try #require(CardGenerator.cards(for: source, type: legacy, now: start).first)
    try await database.insertItemWithCards(source, cards: [previous], createdAt: start, updatedAt: start)
    for day in [0.0, 10, 25, 50] {
        _ = try await store.submitReview(cardID: previous.id, rating: .easy, now: start.addingTimeInterval(day * 86_400))
    }
    let original = try #require(try await database.fetchCard(id: previous.id))
    let reviews = try await database.fetchActiveReviewLogs(cardID: previous.id)
    #expect(reviews.count == 4)
    #expect(reviews.allSatisfy { $0.vocabularyPrompt == nil })
    #expect(try await store.vocabularyStatuses(language: "ja").isEmpty)

    let draft = VocabularySetDraft(term: term, meaning: "A cat takes a nap.", meaningLanguage: "en",
                                   sentence: "ねこが昼寝する。")
    var type = VocabularySet.itemType
    let setup = try #require(type.templates.first?.cardCreation)
    let recognition = try #require(setup.checkedFieldIDs?.first)
    let answer = try #require(type.field(named: "Meaning"))
    let template = Template(id: previous.templateID, name: "Course recognition", layout: .focus, components: [
        .init(region: .primary, purpose: .question, source: .field(VocabularySet.courseSentence.id)),
        .init(region: .secondary, purpose: .expectedAnswer, source: .field(answer.id),
              presentation: .init(reveal: .hiddenUntilAnswer))
    ], interaction: .reveal, skill: previous.skill, generateWhen: .fieldNotEmpty(VocabularySet.courseSentence.id),
       cardCreation: setup)
    var list = VocabularySet.examples
    list.columns += [VocabularySet.courseSentence, VocabularySet.importedRecognitionPrompt]
    type.lists = [list]
    type.templates.append(template)
    #expect(VocabularySet.supportsDefinition(type))
    try ItemTypeValidation.validate(type)
    try await database.createScopedType(type, deckID: nil, shared: false)

    var item = try VocabularySet.makeItem(draft, id: source.id)
    item.fields.removeAll { $0.fieldID == list.id }
    var row = ItemListRow(id: source.id, values: [
        .init(fieldID: VocabularySet.courseSentence.id, value: .text("ねこが昼寝する。")),
        .init(fieldID: recognition, value: .checkbox(true))
    ])
    item.fields.append(.init(fieldID: list.id, value: .rows([row])))
    var migrated = original
    migrated.rowSelections = [.init(listID: list.id, rowID: row.id)]
    #expect(VocabularySet.courseRecognitionTemplate(in: type)?.id == template.id)
    let initial = try #require(VocabularySet.prompt(for: migrated, item: item, type: type))
    row.values.append(.init(fieldID: VocabularySet.importedRecognitionPrompt.id, value: .text(initial)))
    let listIndex = try #require(item.fields.firstIndex { $0.fieldID == list.id })
    item.fields[listIndex].value = .rows([row])
    #expect(StudyCardRelation.family(for: source) == StudyCardRelation.family(for: item))
    try await database.execute("UPDATE cards SET row_selections = ? WHERE id = ?;", bindings: [
        .blob(try JSONEncoder().encode(migrated.rowSelections)), .text(migrated.id.uuidString)
    ])
    let now = start.addingTimeInterval(90 * 86_400)
    try await database.updateItemWithMedia(item, desiredCards: [migrated], updatedAt: now, mediaDescriptors: [:])
    #expect(try await database.fetchCard(id: original.id) == migrated)
    #expect(try await database.fetchActiveReviewLogs(cardID: original.id) == reviews)
    #expect(try await store.vocabularyStatuses(language: "ja").first?.isKnown == true)
    #expect(try await store.vocabularyStatuses(language: "ja").first?.clozeMature == false)
    #expect(try await store.vocabularyStatuses(language: "en").isEmpty)

    let receipt = try await store.submitReviewWithReceipt(cardID: original.id, rating: .easy, now: now)
    #expect(try await store.reviewLog(id: receipt.reviewLogID).vocabularyPrompt == initial)
    row.values[0].value = .rich([
        Span("ねこ", ruby: RubyAnnotation(reading: "ねこ"), language: "ja"),
        Span("が昼寝する。", language: "ja"),
    ])
    item.fields[listIndex].value = .rows([row])
    // Earlier releases stored this anchor when ruby changed a course prompt's
    // fingerprint. Existing libraries keep it, so seed that stored format.
    let annotatedPrompt = try #require(VocabularySet.prompt(for: migrated, item: item, type: type))
    #expect(annotatedPrompt != initial)
    let anchor = try JSONSerialization.data(withJSONObject: [
        "migrated": annotatedPrompt, "noFingerprintFallback": initial, "original": initial,
    ], options: .sortedKeys)
    let anchorIndex = try #require(row.values.firstIndex { $0.fieldID == VocabularySet.importedRecognitionPrompt.id })
    row.values[anchorIndex].value = .text(String(decoding: anchor, as: UTF8.self))
    item.fields[listIndex].value = .rows([row])
    let annotated = item
    #expect(VocabularySet.prompt(for: migrated, item: annotated, type: type) == initial)
    let beforeStatus = try await store.vocabularyStatuses(language: "ja")
    _ = try await store.updateItem(annotated, now: now)
    #expect(try await store.vocabularyStatuses(language: "ja") == beforeStatus)

    item = annotated
    guard case let .rows(updatedRows) = annotated.fields[listIndex].value else { return }
    row = try #require(updatedRows.first)
    row.values[0].value = .text("白いねこが歩いている。")
    item.fields[listIndex].value = .rows([row])
    _ = try await store.updateItem(item, now: now)
    #expect(try await store.vocabularyStatuses(language: "ja").first?.state == .learning)

    let regularID = try await store.createVocabularySet(draft, now: now)
    #expect(try await database.fetchCards(for: regularID).map(\.templateID).sorted(by: { $0.uuidString < $1.uuidString })
            == [VocabularySet.readingID, VocabularySet.productionID])
}

@Test func vocabularyExtensionsKeepTheirFieldIdentitiesWhenMergedInEitherOrder() throws {
    let base = VocabularySet.itemType
    let first = FieldDef(name: "Course text", type: .text)
    let second = FieldDef(name: "Recorded context", type: .richText)
    func extended(_ field: FieldDef) -> ItemType {
        var type = base
        type.lists[0].columns.append(field)
        type.templates.append(Template(name: field.name, layout: .focus, components: [
            .init(region: .primary, purpose: .question, source: .field(field.id)),
            .init(region: .secondary, purpose: .expectedAnswer, source: .literal("Answer"),
                  presentation: .init(reveal: .hiddenUntilAnswer))
        ], interaction: .reveal, skill: .init(input: .text, output: .text, operation: .recognize),
           generateWhen: .fieldNotEmpty(field.id), cardCreation: .init(listIDs: [type.lists[0].id])))
        return type
    }
    let course = extended(first)
    let context = extended(second)
    let merged = try #require(VocabularySet.extending(course, with: context))
    let reversed = try #require(VocabularySet.extending(context, with: course))
    let values = [FieldValue(fieldID: base.lists[0].id, value: .rows([
        .init(values: [.init(fieldID: second.id, value: .rich([Span("In context")]))])
    ]))]
    #expect(try ItemTypeContentMapping(source: context, destination: merged).fields(values) == values)
    #expect(try ItemTypeContentMapping(source: context, destination: reversed).fields(values) == values)
    let draft = VocabularySetDraft(term: .init(language: "en", expression: "lake"), meaning: "a body of water",
                                   meaningLanguage: "en", sentence: "We walked around the lake.")
    let regular = try VocabularySet.makeItem(draft, id: UUID())
    #expect(CardGenerator.cards(for: regular, type: merged).map(\.templateID)
            == CardGenerator.cards(for: regular, type: base).map(\.templateID))
}

@Test func legacyCourseMigrationIgnoresPositionTaggedVocabularyWithoutLessons() async throws {
    let root = TestTemporaryDirectory.url.appendingPathComponent("legacy-course-vocabulary-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try ItemStore(databaseURL: root.appendingPathComponent("library.sqlite"), starterItemTypes: [])
    try await store.bootstrap()
    let database = await store.database
    let start = Date(timeIntervalSince1970: 1_767_225_600)

    // A Vocabulary Set with a course-recognition template, as the course import set it up.
    var type = VocabularySet.itemType
    let setup = try #require(type.templates.first?.cardCreation)
    let recognition = try #require(setup.checkedFieldIDs?.first)
    let answer = try #require(type.field(named: "Meaning"))
    let template = Template(name: "Course recognition", layout: .focus, components: [
        .init(region: .primary, purpose: .question, source: .field(VocabularySet.courseSentence.id)),
        .init(region: .secondary, purpose: .expectedAnswer, source: .field(answer.id),
              presentation: .init(reveal: .hiddenUntilAnswer))
    ], interaction: .reveal, skill: Skill(input: .text, output: .text, operation: .recognize),
       generateWhen: .fieldNotEmpty(VocabularySet.courseSentence.id), cardCreation: setup)
    var list = VocabularySet.examples
    list.columns += [VocabularySet.courseSentence, VocabularySet.importedRecognitionPrompt]
    type.lists = [list]
    type.templates.append(template)
    try await database.createScopedType(type, deckID: nil, shared: false)

    func addWord(_ expression: String, to deck: UUID, index: Double) async throws -> UUID {
        let draft = VocabularySetDraft(term: VocabularyTerm(language: "ja", expression: expression),
                                       meaning: "meaning", meaningLanguage: "en", sentence: "\(expression)です。")
        var item = try VocabularySet.makeItem(draft, id: UUID())
        item.fields.removeAll { $0.fieldID == list.id }
        item.fields.append(.init(fieldID: list.id, value: .rows([ItemListRow(values: [
            .init(fieldID: VocabularySet.courseSentence.id, value: .text("\(expression)です。")),
            .init(fieldID: recognition, value: .checkbox(true)),
        ])])))
        item.tags = ["lesson:1.1", "source:word-\(expression)"]
        item.deckID = deck
        let cards = CardGenerator.cards(for: item, type: type, now: start).map { card -> Card in
            var card = card
            card.deckID = deck
            return card
        }
        #expect(cards.contains { $0.templateID == template.id })
        let at = start.addingTimeInterval(index)
        try await database.insertItemWithCards(item, cards: cards, createdAt: at, updatedAt: at)
        return item.id
    }

    // Position-tagged vocabulary alone never forms a course.
    let words = try await store.createDeck(Deck(name: "Words"))
    let stray = try await addWord("いぬ", to: words.id, index: 0)
    try await database.migrateLegacyCoursesV43()
    #expect(try await store.database.fetchCourseRecords().isEmpty)

    // A recognized lesson forms a course from the vocabulary in its own deck only.
    let title = FieldDef(name: "Lesson", type: .text, isRequired: true)
    let lessonType = ItemType(name: "Japanese Academy Lesson", fields: [title], templates: [
        Template(name: "Reader", layout: .focus, components: [
            .init(region: .primary, purpose: .question, source: .field(title.id)),
            .init(region: .secondary, purpose: .expectedAnswer, source: .field(title.id),
                  presentation: .init(reveal: .hiddenUntilAnswer)),
        ], interaction: .reveal, skill: Skill(input: .text, output: .text, operation: .recall)),
    ])
    try await database.createScopedType(lessonType, deckID: nil, shared: false)
    let course = try await store.createDeck(Deck(name: "Course"))
    let lesson = Item(itemTypeID: lessonType.id, fields: [.init(fieldID: title.id, value: .text("1.1"))],
                      tags: ["lesson:1.1", "source:lesson-1"], deckID: course.id)
    _ = try await store.createItem(lesson)
    let practiced = try await addWord("ねこ", to: course.id, index: 1)
    try await database.migrateLegacyCoursesV43()

    let records = try await store.database.fetchCourseRecords()
    #expect(records.map(\.deckID) == [course.id])
    #expect(records.first?.definition.lessons == [CourseLesson(itemID: lesson.id, practiceItemIDs: [practiced])])
    #expect(records.first?.definition.practiceAudio == .sequential)
    #expect(try await store.courseDefinition(deckID: words.id) == nil)
    #expect(try await store.database.fetchCourseMembership(itemID: stray) == nil)
    let sequential = try await store.studyCourseLessons(in: .allDecks)
        .filter { $0.practiceAudio == .sequential }.flatMap(\.practiceItemIDs)
    #expect(sequential == [practiced])
}
