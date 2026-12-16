import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

private struct CourseStoreFixture {
    let root: URL
    let store: ItemStore
    let deck: Deck
    let lessons: [Item]
    let words: [Item]
    static let unitID = UUID()

    static func make() async throws -> Self {
        let root = TestTemporaryDirectory.url.appendingPathComponent("course-store-\(UUID())")
        let store = try ItemStore(databaseURL: root.appendingPathComponent("library.sqlite"))
        try await store.bootstrap()
        let deck = try await store.createDeck(Deck(name: "Course"))
        let lessonType = try await store.ensureLessonItemType()
        var lessons: [Item] = [], words: [Item] = []
        for index in 1...2 {
            let lesson = Item(itemTypeID: lessonType.id, fields: [
                .init(fieldID: CourseLessonItemType.titleFieldID, value: .text("Lesson \(index)")),
            ], deckID: deck.id)
            _ = try await store.createItem(lesson)
            lessons.append(lesson)
            let word = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
                .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Word \(index)")),
                .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Meaning \(index)")),
            ], deckID: deck.id)
            _ = try await store.createItem(word)
            words.append(word)
        }
        return .init(root: root, store: store, deck: deck, lessons: lessons, words: words)
    }

    var definition: CourseDefinition {
        CourseDefinition(title: "Course", units: [CourseUnit(id: Self.unitID, title: "Unit 1", lessons: [
            CourseLesson(itemID: lessons[0].id, practiceItemIDs: [words[0].id]),
            CourseLesson(itemID: lessons[1].id, practiceItemIDs: [words[1].id]),
        ])])
    }
}

@Test func lessonItemTypeIsBuiltInWithoutCardSetups() async throws {
    let fixture = try await CourseStoreFixture.make()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let type = try await fixture.store.ensureLessonItemType()
    #expect(type == CourseLessonItemType.itemType)
    #expect(type.templates.isEmpty)
    #expect(type.fields.map(\.type) == [.text, .document])
    #expect(try await fixture.store.ensureLessonItemType() == type)
    #expect(try await fixture.store.cards().filter { $0.itemID == fixture.lessons[0].id }.isEmpty)
    // Only the built-in Lesson type may have no card setups.
    var other = CourseLessonItemType.itemType
    other = ItemType(name: "Other", fields: other.fields, templates: [])
    #expect(throws: DatabaseError.self) { try ItemTypeValidation.validate(other) }
}

@Test func courseDefinitionRoundTripsAndBuildsDerivedOrder() async throws {
    let fixture = try await CourseStoreFixture.make()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let store = fixture.store
    try await store.setCourseDefinition(fixture.definition, deckID: fixture.deck.id)
    #expect(try await store.courseDefinition(deckID: fixture.deck.id) == fixture.definition)
    let membership = try #require(try await store.database.fetchCourseMembership(itemID: fixture.words[1].id))
    #expect(membership.courseDeckID == fixture.deck.id)
    #expect(membership.lessonItemID == fixture.lessons[1].id)
    #expect(membership.ordinal == 3)
    #expect(try await store.database.fetchCourseMembership(itemID: fixture.lessons[0].id)?.isLesson == true)
    let lessons = try await store.courseLessons(deckID: fixture.deck.id)
    #expect(lessons.map(\.lesson) == [1, 2])
    #expect(lessons.allSatisfy { !$0.isRead })

    // A replacement rebuilds the order; removal clears it and keeps progress.
    try await store.setCourseLessonRead(fixture.lessons[0].id, isRead: true, asOf: Date(timeIntervalSince1970: 10))
    var reordered = fixture.definition
    reordered.units[0].lessons.reverse()
    try await store.setCourseDefinition(reordered, deckID: fixture.deck.id)
    #expect(try await store.database.fetchCourseMembership(itemID: fixture.words[1].id)?.ordinal == 1)
    try await store.removeCourse(deckID: fixture.deck.id)
    #expect(try await store.courseDefinition(deckID: fixture.deck.id) == nil)
    #expect(try await store.database.fetchCourseMembership(itemID: fixture.words[1].id) == nil)
    #expect(try await store.database.fetchLessonProgress(itemID: fixture.lessons[0].id)?.isRead == true)
}

@Test func courseDefinitionValidationRejectsInvalidReferences() async throws {
    let fixture = try await CourseStoreFixture.make()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let store = fixture.store
    let deckID = fixture.deck.id
    var duplicate = fixture.definition
    duplicate.units[0].lessons[1].practiceItemIDs = [fixture.words[0].id]
    await #expect(throws: CourseValidationError.duplicateItem(fixture.words[0].id)) {
        try await store.setCourseDefinition(duplicate, deckID: deckID)
    }
    var missing = fixture.definition
    let ghost = UUID()
    missing.units[0].lessons[0].practiceItemIDs = [ghost]
    await #expect(throws: CourseValidationError.itemNotFound(ghost)) {
        try await store.setCourseDefinition(missing, deckID: deckID)
    }
    var untitled = fixture.definition
    untitled.title = "  "
    await #expect(throws: CourseValidationError.self) { try await store.setCourseDefinition(untitled, deckID: deckID) }
    var future = fixture.definition
    future.version = CourseDefinition.currentVersion + 1
    await #expect(throws: CourseValidationError.unsupportedVersion(future.version)) {
        try await store.setCourseDefinition(future, deckID: deckID)
    }
    var repeatedUnit = fixture.definition
    repeatedUnit.units.append(CourseUnit(id: repeatedUnit.units[0].id, title: "Again"))
    await #expect(throws: CourseValidationError.duplicateUnit(repeatedUnit.units[0].id)) {
        try await store.setCourseDefinition(repeatedUnit, deckID: deckID)
    }
    // Items must belong to the deck or a subdeck, and to no other course.
    let elsewhere = try await store.createDeck(Deck(name: "Elsewhere"))
    let outside = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Outside")),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Item")),
    ], deckID: elsewhere.id)
    _ = try await store.createItem(outside)
    var foreign = fixture.definition
    foreign.units[0].lessons[0].practiceItemIDs.append(outside.id)
    await #expect(throws: CourseValidationError.itemOutsideDeck(outside.id)) {
        try await store.setCourseDefinition(foreign, deckID: deckID)
    }
    let child = try await store.createDeck(Deck(name: "Unit deck", parentID: deckID))
    let nested = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Nested")),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Item")),
    ], deckID: child.id)
    _ = try await store.createItem(nested)
    var withNested = fixture.definition
    withNested.units[0].lessons[0].practiceItemIDs.append(nested.id)
    try await store.setCourseDefinition(withNested, deckID: deckID)
    let claim = CourseDefinition(title: "Child", units: [CourseUnit(title: "U", lessons: [
        CourseLesson(itemID: nested.id),
    ])])
    await #expect(throws: CourseValidationError.itemInAnotherCourse(nested.id)) {
        try await store.setCourseDefinition(claim, deckID: child.id)
    }
    await #expect(throws: DatabaseError.deckNotFound(ghost)) {
        try await store.setCourseDefinition(fixture.definition, deckID: ghost)
    }
}

@Test func lessonProgressIsIdempotentMonotonicAndLimitedToLessons() async throws {
    let fixture = try await CourseStoreFixture.make()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let store = fixture.store
    try await store.setCourseDefinition(fixture.definition, deckID: fixture.deck.id)
    let lesson = fixture.lessons[0].id
    await #expect(throws: DatabaseError.itemNotFound(fixture.words[0].id)) {
        try await store.setCourseLessonRead(fixture.words[0].id, isRead: true)
    }
    let first = Date(timeIntervalSince1970: 1_000)
    try await store.setCourseLessonRead(lesson, isRead: true, asOf: first)
    let cursor = try await store.currentChangeCursor()
    try await store.setCourseLessonRead(lesson, isRead: true, asOf: first.addingTimeInterval(5))
    #expect(try await store.currentChangeCursor() == cursor)
    #expect(try await store.database.fetchLessonProgress(itemID: lesson) == .init(lessonItemID: lesson, readAt: first, updatedAt: first))
    // A clock that went backwards still produces a newer stamp.
    try await store.setCourseLessonRead(lesson, isRead: false, asOf: first.addingTimeInterval(-60))
    let unread = try #require(try await store.database.fetchLessonProgress(itemID: lesson))
    #expect(unread.readAt == nil)
    #expect(unread.updatedAt > first)
    let changes = try await store.libraryChanges(after: 0)
    #expect(changes.contains { $0.resourceKind == .lessonProgress && $0.resourceID == lesson.uuidString })
    #expect(changes.contains { $0.resourceKind == .course && $0.resourceID == fixture.deck.id.uuidString })
}

@Test func synchronizedProgressIsLastWriterWinsAndRepublishesNewerLocalState() async throws {
    let fixture = try await CourseStoreFixture.make()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let store = fixture.store
    let lesson = fixture.lessons[0].id
    try await store.applySynchronizedBatch([.course(CourseRecord(deckID: fixture.deck.id, definition: fixture.definition))])
    let local = CourseLessonProgress(lessonItemID: lesson, readAt: Date(timeIntervalSince1970: 200),
                                     updatedAt: Date(timeIntervalSince1970: 200))
    try await store.applySynchronizedBatch([.lessonProgress(local)])
    #expect(try await store.database.fetchLessonProgress(itemID: lesson) == local)
    // An older remote state loses and the local state is journaled again.
    let cursor = try await store.currentChangeCursor()
    try await store.applySynchronizedBatch([.lessonProgress(.init(lessonItemID: lesson, readAt: nil,
                                                                   updatedAt: Date(timeIntervalSince1970: 100)))])
    #expect(try await store.database.fetchLessonProgress(itemID: lesson) == local)
    let republished = try await store.libraryChanges(after: cursor)
    #expect(republished.map(\.resourceKind) == [.lessonProgress])
    // A newer remote state wins; an identical one changes nothing.
    let newer = CourseLessonProgress(lessonItemID: lesson, readAt: nil, updatedAt: Date(timeIntervalSince1970: 300))
    try await store.applySynchronizedBatch([.lessonProgress(newer)])
    #expect(try await store.database.fetchLessonProgress(itemID: lesson) == newer)
    let settled = try await store.currentChangeCursor()
    try await store.applySynchronizedBatch([.lessonProgress(newer)])
    #expect(try await store.currentChangeCursor() == settled)
    // Progress for an unknown item is ignored; tombstones remove.
    try await store.applySynchronizedBatch([.lessonProgress(.init(lessonItemID: UUID(), readAt: nil, updatedAt: .now))])
    try await store.applySynchronizedBatch([.tombstone(kind: .lessonProgress, id: lesson.uuidString)])
    #expect(try await store.database.fetchLessonProgress(itemID: lesson) == nil)
    try await store.applySynchronizedBatch([.tombstone(kind: .course, id: fixture.deck.id.uuidString)])
    #expect(try await store.courseDefinition(deckID: fixture.deck.id) == nil)
    #expect(try await store.database.fetchCourseMembership(itemID: fixture.words[0].id) == nil)
}

@Test func courseCascadesWithItsDeckAndProgressWithItsItem() async throws {
    let fixture = try await CourseStoreFixture.make()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let store = fixture.store
    try await store.setCourseDefinition(fixture.definition, deckID: fixture.deck.id)
    try await store.setCourseLessonRead(fixture.lessons[0].id, isRead: true)
    _ = try await store.deleteItem(id: fixture.lessons[0].id)
    #expect(try await store.database.fetchLessonProgress(itemID: fixture.lessons[0].id) == nil)
    try await store.commitDeckDeletion(id: fixture.deck.id, policy: .deleteSubtreeAndItems)
    #expect(try await store.database.fetchCourseRecords().isEmpty)
    let changes = try await store.libraryChanges(after: 0, limit: 1_000)
    #expect(changes.contains { $0.resourceKind == .course && $0.isTombstone })
}

@Test func practiceAudioIsOmittedWhenUnsetAndReachesStudyLessons() async throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let plain = CourseDefinition(title: "Course")
    let plainBytes = try encoder.encode(plain)
    #expect(!String(decoding: plainBytes, as: UTF8.self).contains("practiceAudio"))
    #expect(try JSONDecoder().decode(CourseDefinition.self, from: plainBytes) == plain)
    var sequential = plain
    sequential.practiceAudio = .sequential
    let encoded = try encoder.encode(sequential)
    #expect(String(decoding: encoded, as: UTF8.self).contains("\"practiceAudio\":\"sequential\""))
    #expect(try JSONDecoder().decode(CourseDefinition.self, from: encoded) == sequential)

    let fixture = try await CourseStoreFixture.make()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    var definition = fixture.definition
    try await fixture.store.setCourseDefinition(definition, deckID: fixture.deck.id)
    #expect(try await fixture.store.studyCourseLessons(in: .deck(fixture.deck.id)).allSatisfy { $0.practiceAudio == nil })
    definition.practiceAudio = .sequential
    try await fixture.store.setCourseDefinition(definition, deckID: fixture.deck.id)
    #expect(try await fixture.store.courseDefinition(deckID: fixture.deck.id) == definition)
    #expect(try await fixture.store.studyCourseLessons(in: .deck(fixture.deck.id))
        .allSatisfy { $0.practiceAudio == .sequential })
}

@Test func newCardsFollowCourseOrderAcrossLimiterShapes() async throws {
    let fixture = try await CourseStoreFixture.make()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let store = fixture.store
    var reversed = fixture.definition
    reversed.units[0].lessons.reverse()
    try await store.setCourseDefinition(reversed, deckID: fixture.deck.id)
    let now = Date.now.addingTimeInterval(60)
    let scope = DeckScope.deck(fixture.deck.id)
    #expect(try await store.fetchDueCards(scope: scope, asOf: now).map(\.item.id) == [fixture.words[1].id, fixture.words[0].id])
    var limited = fixture.deck
    limited.newCardsPerDay = 1
    _ = try await store.updateDeck(limited)
    #expect(try await store.fetchDueCards(scope: scope, asOf: now).map(\.item.id) == [fixture.words[1].id])
}
