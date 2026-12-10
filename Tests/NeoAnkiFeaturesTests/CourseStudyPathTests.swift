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

    /// `positions` are the `lesson:chapter.lesson` tags of the six lessons, in creation order.
    static func make(limit: Int? = nil, flat: Bool = false,
                     positions: [(Int, Int)] = (1...6).map { (1, $0) }) async throws -> Self {
        let root = TestTemporaryDirectory.url.appendingPathComponent("study-course-\(UUID())")
        let library = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
        try await library.bootstrap()
        let course = try await library.createDeck(Deck(name: "Japanese Academy - Level 1", newCardsPerDay: limit))
        let chapter = flat ? course : try await library.createDeck(Deck(name: "Chapter", parentID: course.id))
        let title = FieldDef(name: "Lesson", type: .text, isRequired: true)
        let reading = FieldDef(name: "Reading 01", type: .richText, isRequired: true)
        let lessonType = ItemType(name: "Japanese Academy Lesson", fields: [title, reading], templates: [
            Template(name: "Lesson reader", prompt: Side(slots: [Slot(source: .field(title.id))]),
                     answer: Side(slots: [Slot(source: .field(reading.id))]), interaction: .reveal,
                     skill: Skill(input: .text, output: .text, operation: .recall), generateWhen: .fieldEmpty(title.id))
        ])
        let word = FieldDef(name: "Word", type: .text, isRequired: true)
        let sentence = FieldDef(name: "Sentence", type: .text, isRequired: true)
        let answer = FieldDef(name: "Translation", type: .text, isRequired: true)
        let vocabType = ItemType(name: "Japanese Academy Vocabulary", fields: [word, sentence, answer], templates: [
            Template(name: "Word and sentence", layout: .focus, components: [
                TemplateComponent(region: .primary, purpose: .question, source: .field(word.id)),
                TemplateComponent(region: .secondary, purpose: .question, source: .field(sentence.id)),
                TemplateComponent(region: .secondary, purpose: .expectedAnswer, source: .field(answer.id),
                                  presentation: Presentation(reveal: .hiddenUntilAnswer)),
            ], interaction: .reveal, skill: Skill(input: .text, output: .text, operation: .recall))
        ])
        _ = try await library.createItemType(lessonType)
        _ = try await library.createItemType(vocabType)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var lessons: [Item] = [], cards: [Item] = []
        for index in 1...6 {
            let deck = flat ? course : try await library.createDeck(Deck(name: "Lesson \(index)", parentID: chapter.id))
            let lesson = Item(itemTypeID: lessonType.id, fields: [
                .init(fieldID: title.id, value: .text("Lesson \(index)")),
                .init(fieldID: reading.id, value: .rich([Span("Reading \(index)")])),
            ], tags: ["lesson:\(positions[index - 1].0).\(positions[index - 1].1)", "migaku:lesson-\(index)"],
               deckID: deck.id)
            _ = try await library.createItem(lesson, asOf: now.addingTimeInterval(Double(-100 - index)))
            lessons.append(lesson)
            if [3, 5, 6].contains(index) {
                let card = Item(itemTypeID: vocabType.id, fields: [
                    .init(fieldID: word.id, value: .text("Word \(index)")),
                    .init(fieldID: sentence.id, value: .text("Sentence \(index)")),
                    .init(fieldID: answer.id, value: .text("Answer \(index)")),
                ], tags: ["lesson:\(positions[index - 1].0).\(positions[index - 1].1)", "migaku:vocabulary-\(index)"],
                   deckID: deck.id)
                _ = try await library.createItem(card, asOf: now.addingTimeInterval(Double(index - 100)))
                cards.append(card)
            }
        }
        return .init(root: root, library: library, course: course, lessons: lessons, cards: cards, now: now)
    }
}

@Test(arguments: [false, true])
@MainActor func japaneseAcademyStudyPathReadsLessonsInOrderAndResumesFromSavedProgress(flat: Bool) async throws {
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
    #expect(try await study.loadLesson(fixture.lessons[0].id).blocks == [.rich([Span("Reading 1")])])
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
@MainActor func japaneseAcademyStandaloneLessonIsStudyableWithZeroDueCards(addDueCard: Bool) async throws {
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

@Test @MainActor func singleDeckCourseOrdersLessonsByChapterAndLessonTags() async throws {
    // Tags order numerically, not lexically or by creation: 1.10 follows 1.2,
    // and every chapter 1 lesson precedes chapter 2.
    let fixture = try await CourseFixture.make(limit: 2, flat: true,
                                               positions: [(2, 1), (1, 10), (1, 2), (1, 1), (3, 1), (2, 2)])
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let scope = DeckScope.deck(fixture.course.id)
    let library = fixture.library
    let lessons = try await library.studyCourseLessons(in: scope)
    #expect(lessons.map(\.id) == [3, 2, 1, 0, 5, 4].map { fixture.lessons[$0].id })
    #expect(lessons.map(\.unit) == [1, 1, 1, 2, 2, 3])
    #expect(lessons.map(\.lesson) == [1, 2, 10, 1, 2, 1])
    // Vocabulary in the shared deck belongs to the lesson its tag names.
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
