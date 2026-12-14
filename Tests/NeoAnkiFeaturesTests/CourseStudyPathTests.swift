import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

private struct CourseFixture {
    let root: URL
    let library: SQLiteLibraryRepository
    let course: Deck
    let lessons: [Item]
    let cards: [Item]
    let now: Date

    /// Six lessons; lessons 3, 5 and 6 introduce one word each. `positions`
    /// place each lesson (in creation order) at a unit and an order key in the
    /// stored course; lessons sort by unit, then key.
    static func make(limit: Int? = nil, flat: Bool = false, gating: CourseGating = .strict,
                     practiceAudio: CoursePracticeAudio? = nil,
                     positions: [(Int, Int)] = (1...6).map { (1, $0) }) async throws -> Self {
        let root = TestTemporaryDirectory.url.appendingPathComponent("study-course-\(UUID())")
        let library = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
        try await library.bootstrap()
        let course = try await library.createDeck(Deck(name: "Course", newCardsPerDay: limit))
        let chapter = flat ? course : try await library.createDeck(Deck(name: "Chapter", parentID: course.id))
        let lessonType = try await library.ensureLessonItemType()
        let word = FieldDef(name: "Word", type: .text, isRequired: true)
        let sentence = FieldDef(name: "Sentence", type: .text, isRequired: true)
        let answer = FieldDef(name: "Translation", type: .text, isRequired: true)
        let vocabType = ItemType(name: "Course Vocabulary", fields: [word, sentence, answer], templates: [
            Template(name: "Word and sentence", layout: .focus, components: [
                TemplateComponent(region: .primary, purpose: .question, source: .field(word.id)),
                TemplateComponent(region: .secondary, purpose: .question, source: .field(sentence.id)),
                TemplateComponent(region: .secondary, purpose: .expectedAnswer, source: .field(answer.id),
                                  presentation: Presentation(reveal: .hiddenUntilAnswer)),
            ], interaction: .reveal, skill: Skill(input: .text, output: .text, operation: .recall))
        ])
        _ = try await library.createItemType(vocabType)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var lessons: [Item] = [], cards: [Item] = []
        var practice: [UUID: [UUID]] = [:]
        for index in 1...6 {
            let deck = flat ? course : try await library.createDeck(Deck(name: "Lesson \(index)", parentID: chapter.id))
            let lesson = Item(itemTypeID: lessonType.id, fields: [
                .init(fieldID: CourseLessonItemType.titleFieldID, value: .text("Lesson \(index)")),
                .init(fieldID: CourseLessonItemType.contentFieldID, value: .document(RichDocument(blocks: [
                    .paragraph([.span(Span("Reading \(index)"))]),
                ]))),
            ], deckID: deck.id)
            _ = try await library.createItem(lesson, asOf: now.addingTimeInterval(Double(-100 - index)))
            lessons.append(lesson)
            if [3, 5, 6].contains(index) {
                let card = Item(itemTypeID: vocabType.id, fields: [
                    .init(fieldID: word.id, value: .text("Word \(index)")),
                    .init(fieldID: sentence.id, value: .text("Sentence \(index)")),
                    .init(fieldID: answer.id, value: .text("Answer \(index)")),
                ], deckID: deck.id)
                _ = try await library.createItem(card, asOf: now.addingTimeInterval(Double(index - 100)))
                cards.append(card)
                practice[lesson.id] = [card.id]
            }
        }
        let ordered = lessons.indices.sorted { (positions[$0].0, positions[$0].1) < (positions[$1].0, positions[$1].1) }
        var units: [CourseUnit] = []
        for index in ordered {
            let lesson = CourseLesson(itemID: lessons[index].id, practiceItemIDs: practice[lessons[index].id] ?? [])
            if units.last?.title == "Unit \(positions[index].0)" {
                units[units.count - 1].lessons.append(lesson)
            } else {
                units.append(CourseUnit(title: "Unit \(positions[index].0)", lessons: [lesson]))
            }
        }
        try await library.setCourseDefinition(
            CourseDefinition(title: course.name, gating: gating, practiceAudio: practiceAudio, units: units),
            deckID: course.id)
        return .init(root: root, library: library, course: course, lessons: lessons, cards: cards, now: now)
    }
}

@Test(arguments: [CourseGating.strict, .suggested])
@MainActor func sequentialPracticeAudioAppliesOnlyToCoursePracticeCards(gating: CourseGating) async throws {
    let fixture = try await CourseFixture.make(flat: true, gating: gating, practiceAudio: .sequential)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let library = fixture.library
    // The same item type in a deck without a course keeps its own playback.
    let other = try await library.createDeck(Deck(name: "Other"))
    let outside = Item(itemTypeID: fixture.cards[0].itemTypeID, fields: fixture.cards[0].fields.map {
        FieldValue(fieldID: $0.fieldID, value: .text("Outside \($0.fieldID.uuidString.prefix(4))"))
    }, deckID: other.id)
    _ = try await library.createItem(outside, asOf: fixture.now.addingTimeInterval(-1))
    let due = try await library.dueCards(scope: .allDecks, asOf: fixture.now, limit: nil)
    let study = StudyFeatureModel(library: library, scope: .allDecks, title: "All Decks", clock: { fixture.now })
    await study.start()
    let practice = due.filter { card in fixture.cards.contains { $0.id == card.item.id } }
    #expect(practice.count == 3)
    #expect(practice.allSatisfy { study.playsSequentialRevealAudio($0) })
    let outsideCard = try #require(due.first { $0.item.id == outside.id })
    #expect(outsideCard.itemType.id == practice[0].itemType.id)
    #expect(!study.playsSequentialRevealAudio(outsideCard))
    let path = CourseStudyPath(lessons: try await library.studyCourseLessons(in: .deck(other.id)))
    #expect(!path.playsSequentialAudio(outsideCard))

    // Without the course option its own practice cards keep component playback too.
    let plain = try await CourseFixture.make(flat: true, gating: gating)
    defer { try? FileManager.default.removeItem(at: plain.root) }
    let plainPath = CourseStudyPath(lessons: try await plain.library.studyCourseLessons(in: .allDecks))
    let plainDue = try await plain.library.dueCards(scope: .allDecks, asOf: plain.now, limit: nil)
    #expect(!plainDue.isEmpty)
    #expect(!plainDue.contains { plainPath.playsSequentialAudio($0) })
}

@Test(arguments: [false, true])
@MainActor func strictCourseStudyPathReadsLessonsInOrderAndResumesFromSavedProgress(flat: Bool) async throws {
    let fixture = try await CourseFixture.make(limit: 2, flat: flat)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let scope = DeckScope.deck(fixture.course.id)
    let library = fixture.library
    let lessons = try await library.studyCourseLessons(in: scope)
    #expect(lessons.map(\.unintroducedCards) == [0, 0, 1, 0, 1, 1])
    #expect(Set(lessons.map(\.deckID)).count == (flat ? 1 : 6))
    let study = StudyFeatureModel(library: library, scope: scope, title: fixture.course.name, clock: { fixture.now })
    await study.start()
    #expect(study.currentLesson?.id == fixture.lessons[0].id)
    #expect(study.currentCard == nil)
    #expect(try await study.loadLesson(fixture.lessons[0].id).blocks == [
        .document(RichDocument(blocks: [.paragraph([.span(Span("Reading 1"))])])),
    ])
    await study.completeLesson(fixture.lessons[0].id)
    #expect(study.currentLesson?.id == fixture.lessons[1].id)
    #expect(study.reviewedCount == 0)
    #expect(try await library.dueCount(scope: scope, asOf: fixture.now) == 2)

    let reopened = try SQLiteLibraryRepository(databaseURL: fixture.root.appendingPathComponent("library.sqlite"))
    try await reopened.bootstrap()
    let resumed = StudyFeatureModel(library: reopened, scope: scope, title: fixture.course.name, clock: { fixture.now })
    await resumed.start()
    #expect(resumed.currentLesson?.id == fixture.lessons[1].id)
    await resumed.completeLesson(fixture.lessons[1].id)
    #expect(resumed.currentLesson?.id == fixture.lessons[2].id)
    await resumed.completeLesson(fixture.lessons[2].id)
    let first = try #require(resumed.currentCard)
    #expect(first.item.id == fixture.cards[0].id)
    #expect(SideContent.values(for: .question, in: first.template, from: first.item) == [.text("Word 3"), .text("Sentence 3")])
    #expect(!resumed.canSkip)
    resumed.revealAnswer()
    await resumed.grade(.easy)
    #expect(resumed.currentLesson?.id == fixture.lessons[3].id)
    await resumed.undoLastGrade()
    #expect(resumed.currentCard?.id == first.id)
    await resumed.grade(.easy)
    #expect(resumed.currentLesson?.id == fixture.lessons[3].id)
    await resumed.completeLesson(fixture.lessons[3].id)
    #expect(resumed.currentLesson?.id == fixture.lessons[4].id)
    await resumed.completeLesson(fixture.lessons[4].id)
    #expect(resumed.currentCard?.item.id == fixture.cards[1].id)
    resumed.revealAnswer()
    await resumed.grade(.easy)
    #expect(resumed.isComplete)
    #expect(resumed.reviewedCount == 2)
    #expect(try await reopened.studyCourseLessons(in: scope).last?.isRead == false)
}

@Test(arguments: [false, true])
@MainActor func strictCourseStandaloneLessonIsStudyableWithZeroDueCards(addDueCard: Bool) async throws {
    let fixture = try await CourseFixture.make()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let deckID = try #require(fixture.lessons[0].deckID)
    let scope = DeckScope.deck(deckID)
    let library = fixture.library
    #expect(try await library.dueCount(scope: scope, asOf: fixture.now) == 0)
    #expect(try await library.hasStandaloneCourseLesson(in: scope))
    let study = StudyFeatureModel(library: library, scope: scope, title: "Lesson", clock: { fixture.now })
    await study.start()
    #expect(study.currentLesson?.id == fixture.lessons[0].id)
    let item = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Question")),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
    ], deckID: deckID)
    if addDueCard { _ = try await library.createItem(item, asOf: fixture.now) }
    await study.completeLesson(fixture.lessons[0].id)
    if addDueCard {
        #expect(study.currentCard?.item.id == item.id)
        #expect(!study.isComplete)
        await study.grade(.easy)
    }
    #expect(study.isComplete)
    #expect(study.reviewedCount == (addDueCard ? 1 : 0))
    #expect(try await !library.hasStandaloneCourseLesson(in: scope))
}

@Test(arguments: [false, true])
@MainActor func extraStudyWaitsForStandaloneLessonsAndKeepsBatchPrerequisites(flat: Bool) async throws {
    let fixture = try await CourseFixture.make(limit: 0, flat: flat)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let scope = DeckScope.deck(fixture.course.id)
    let library = fixture.library
    #expect(try await library.availableExtraStudyCardCount(scope: scope, asOf: fixture.now) == 0)
    let regular = StudyFeatureModel(library: library, scope: scope, title: fixture.course.name, clock: { fixture.now })
    await regular.start()
    await regular.completeLesson(fixture.lessons[0].id)
    await regular.completeLesson(fixture.lessons[1].id)
    #expect(regular.isComplete)
    #expect(try await regular.extraStudyAvailability() == 3)
    let extra = StudyFeatureModel(library: library, scope: scope, title: fixture.course.name, clock: { fixture.now })
    try await extra.startExtraStudy(scope: scope, title: fixture.course.name, limit: 1)
    #expect(extra.currentLesson?.id == fixture.lessons[2].id)
    await extra.completeLesson(fixture.lessons[2].id)
    #expect(extra.currentCard?.item.id == fixture.cards[0].id)
    await extra.grade(.easy)
    #expect(extra.isComplete)
    #expect(try await library.studyCourseLessons(in: scope)[3].isRead == false)
}

@Test(arguments: [false, true])
@MainActor func courseProgressReportsPositionAndIntroducedMaterialSeparately(flat: Bool) async throws {
    let fixture = try await CourseFixture.make(limit: 2, flat: flat)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let scope = DeckScope.deck(fixture.course.id)
    let library = fixture.library
    let initial = try #require(try await library.courseProgress(in: scope))
    #expect(initial.lessonCount == 6)
    #expect(initial.lessonsRead == 0)
    #expect(initial.nextLesson == .init(unit: 1, lesson: 1))
    #expect(initial.isLessonReady)
    #expect(initial.courseCards == 3)
    #expect(initial.introducedCards == 0)

    let study = StudyFeatureModel(library: library, scope: scope, title: fixture.course.name, clock: { fixture.now })
    await study.start()
    for lesson in fixture.lessons.prefix(3) { await study.completeLesson(lesson.id) }
    study.revealAnswer()
    await study.grade(.easy)
    let progressed = try #require(try await library.courseProgress(in: scope))
    #expect(progressed.lessonsRead == 3)
    #expect(progressed.nextLesson == .init(unit: 1, lesson: 4))
    #expect(progressed.introducedCards == 1)
    #expect(progressed.courseCards == 3)
    #expect(try await library.courseProgress(in: .allDecks) == nil)
}

@Test @MainActor func singleDeckCourseFollowsStoredCourseOrder() async throws {
    // The stored order, not creation order, decides the path: every unit 1
    // lesson precedes unit 2, and lessons number by their place in the unit.
    let fixture = try await CourseFixture.make(limit: 2, flat: true,
                                               positions: [(2, 1), (1, 10), (1, 2), (1, 1), (3, 1), (2, 2)])
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let scope = DeckScope.deck(fixture.course.id)
    let library = fixture.library
    let lessons = try await library.studyCourseLessons(in: scope)
    #expect(lessons.map(\.id) == [3, 2, 1, 0, 5, 4].map { fixture.lessons[$0].id })
    #expect(lessons.map(\.unit) == [1, 1, 1, 2, 2, 3])
    #expect(lessons.map(\.lesson) == [1, 2, 3, 1, 2, 1])
    // Vocabulary in the shared deck belongs to the lesson that lists it.
    #expect(lessons.map(\.unintroducedCards) == [0, 1, 0, 0, 1, 1])
    #expect(lessons.map(\.courseCards) == [0, 1, 0, 0, 1, 1])
    let progress = try #require(try await library.courseProgress(in: scope))
    #expect(progress.nextLesson == .init(unit: 1, lesson: 1))
    #expect(progress.courseCards == 3)

    let study = StudyFeatureModel(library: library, scope: scope, title: fixture.course.name, clock: { fixture.now })
    await study.start()
    #expect(study.currentLesson?.id == fixture.lessons[3].id)
    await study.completeLesson(fixture.lessons[3].id)
    #expect(study.currentLesson?.id == fixture.lessons[2].id)
    await study.completeLesson(fixture.lessons[2].id)
    // Lesson 1.2's word is introduced before the reading for 1.10 opens.
    #expect(study.currentLesson == nil)
    #expect(study.currentCard?.item.id == fixture.cards[0].id)
}

@Test(arguments: [false, true])
@MainActor func suggestedCourseNeverHoldsBackNewCardsOrExtraStudy(flat: Bool) async throws {
    let fixture = try await CourseFixture.make(limit: 2, flat: flat, gating: .suggested)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let scope = DeckScope.deck(fixture.course.id)
    let library = fixture.library
    let lessons = try await library.studyCourseLessons(in: scope)
    #expect(lessons.map(\.gating) == Array(repeating: .suggested, count: 6))
    #expect(try await !library.hasStandaloneCourseLesson(in: scope))
    let progress = try #require(try await library.courseProgress(in: scope))
    #expect(progress.isOptional)
    #expect(!progress.isLessonReady)
    #expect(progress.nextLesson == .init(unit: 1, lesson: 1))

    let study = StudyFeatureModel(library: library, scope: scope, title: fixture.course.name, clock: { fixture.now })
    await study.start()
    #expect(study.currentLesson == nil)
    // New cards keep course order and can be skipped.
    let first = try #require(study.currentCard)
    #expect(first.item.id == fixture.cards[0].id)
    #expect(study.canSkip)
    study.revealAnswer()
    await study.grade(.easy)
    #expect(study.currentLesson == nil)
    #expect(study.currentCard?.item.id == fixture.cards[1].id)
    // Reading stays optional and is still recorded.
    try await library.setCourseLessonRead(fixture.lessons[0].id, isRead: true, asOf: fixture.now)
    #expect(try await library.courseProgress(in: scope)?.nextLesson == .init(unit: 1, lesson: 2))
}

@Test @MainActor func courseOrderDecidesWhichNewCardsAreIntroducedFirst() async throws {
    // Lesson 6 precedes lessons 3 and 5 in the stored course, so its word is
    // admitted first under a one-card limit even though it was created last.
    let fixture = try await CourseFixture.make(limit: 1, flat: true, gating: .suggested,
                                               positions: [(1, 1), (1, 2), (1, 4), (1, 5), (1, 6), (1, 3)])
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let scope = DeckScope.deck(fixture.course.id)
    let due = try await fixture.library.dueCards(scope: scope, asOf: fixture.now, limit: 10)
    #expect(due.map(\.item.id) == [fixture.cards[2].id])
}

@Test @MainActor func courseFeatureModelLoadsProgressPerScope() async throws {
    let fixture = try await CourseFixture.make(limit: 2, flat: true)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let model = CourseFeatureModel(library: fixture.library)
    await model.load(scope: .deck(fixture.course.id))
    #expect(model.progress?.lessonCount == 6)
    #expect(model.isLessonReady)
    let other = try await fixture.library.createDeck(Deck(name: "Other"))
    await model.load(scope: .deck(other.id))
    #expect(model.progress == nil)
    #expect(!model.isLessonReady)
}
