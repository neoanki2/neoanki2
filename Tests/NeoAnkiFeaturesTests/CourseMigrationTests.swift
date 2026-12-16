import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiTestSupport
import SQLite3
import Testing

/// A library shaped like the Japanese Academy import before schema 43: lessons
/// and vocabulary recognized by type name and `lesson:` position and source id tags, reading
/// progress in the `neoanki:lesson-read` tag, some vocabulary reviewed.
private struct LegacyCourseLibrary {
    struct Lesson { let item: Item; let unit: Int; let lesson: Int; var isRead: Bool; let readAt: Date? }
    struct Word { let item: Item; let unit: Int; let lesson: Int }

    let root: URL
    let url: URL
    let course: Deck
    let lessons: [Lesson]
    let words: [Word]
    let vocabularyTypeID: UUID
    let now: Date

    static let readTag = "neoanki:lesson-read"

    static func make() async throws -> Self {
        let root = TestTemporaryDirectory.url.appendingPathComponent("legacy-course-\(UUID())")
        let url = root.appendingPathComponent("library.sqlite")
        let library = try SQLiteLibraryRepository(databaseURL: url)
        try await library.bootstrap()
        let course = try await library.createDeck(Deck(name: "Japanese Academy - Level 1"))
        let title = FieldDef(name: "Lesson", type: .text, isRequired: true)
        let reading = FieldDef(name: "Reading 01", type: .richText, isRequired: true)
        let lessonType = try await library.createItemType(ItemType(name: "Japanese Academy Lesson",
            fields: [title, reading], templates: [
                Template(name: "Lesson reader", prompt: Side(slots: [Slot(source: .field(title.id))]),
                         answer: Side(slots: [Slot(source: .field(reading.id))]), interaction: .reveal,
                         skill: Skill(input: .text, output: .text, operation: .recall),
                         generateWhen: .fieldEmpty(title.id)),
            ]))
        let word = FieldDef(name: "Word", type: .text, isRequired: true)
        let answer = FieldDef(name: "Meaning", type: .text, isRequired: true)
        let vocabularyType = try await library.createItemType(ItemType(name: "Japanese Academy Vocabulary",
            fields: [word, answer], templates: [
                Template(name: "Word and sentence", layout: .focus, components: [
                    TemplateComponent(region: .primary, purpose: .question, source: .field(word.id)),
                    TemplateComponent(region: .secondary, purpose: .expectedAnswer, source: .field(answer.id),
                                      presentation: Presentation(reveal: .hiddenUntilAnswer)),
                ], interaction: .reveal, skill: Skill(input: .text, output: .text, operation: .recall)),
            ]))
        let start = Date(timeIntervalSince1970: 1_795_000_000)
        // Creation order deliberately differs from course order for lessons.
        let positions = [(2, 1), (1, 1), (1, 3), (1, 2), (2, 2), (2, 3)]
        var lessons: [Lesson] = []
        for (index, position) in positions.enumerated() {
            let item = Item(itemTypeID: lessonType.id, fields: [
                .init(fieldID: title.id, value: .text("\(position.0).\(position.1)")),
                .init(fieldID: reading.id, value: .rich([Span("Reading \(position.0).\(position.1)")])),
            ], tags: ["lesson:\(position.0).\(position.1)", "source:lesson-\(index)"], deckID: course.id)
            _ = try await library.createItem(item, asOf: start.addingTimeInterval(Double(index)))
            lessons.append(Lesson(item: item, unit: position.0, lesson: position.1, isRead: false, readAt: nil))
        }
        // Two words for every lesson but 1.1, created in course order.
        var words: [Word] = []
        for position in positions.sorted(by: { ($0.0, $0.1) < ($1.0, $1.1) }) where position != (1, 1) {
            for number in 1...2 {
                let item = Item(itemTypeID: vocabularyType.id, fields: [
                    .init(fieldID: word.id, value: .text("Word \(position.0).\(position.1)-\(number)")),
                    .init(fieldID: answer.id, value: .text("Meaning \(position.0).\(position.1)-\(number)")),
                ], tags: ["lesson:\(position.0).\(position.1)", "source:word-\(position.0)-\(position.1)-\(number)"],
                   deckID: course.id)
                _ = try await library.createItem(item, asOf: start.addingTimeInterval(Double(100 + words.count)))
                words.append(Word(item: item, unit: position.0, lesson: position.1))
            }
        }
        // Read 1.1 and 1.2, study 1.2's words: one is reviewed twice, one once.
        let now = start.addingTimeInterval(10 * 86_400)
        let readTimes = [Date(timeIntervalSince1970: 1_795_200_000.25), Date(timeIntervalSince1970: 1_795_200_300.5)]
        for (offset, position) in [(1, 1), (1, 2)].enumerated() {
            let index = try #require(lessons.firstIndex { ($0.unit, $0.lesson) == position })
            try execute("UPDATE items SET tags = ?, updated_at = ? WHERE id = ?;", at: url, bindings: [
                try JSONEncoder().encode(lessons[index].item.tags + [readTag]),
                readTimes[offset].timeIntervalSince1970, lessons[index].item.id.uuidString,
            ])
            lessons[index] = Lesson(item: lessons[index].item, unit: position.0, lesson: position.1,
                                    isRead: true, readAt: readTimes[offset])
        }
        let studied = words.filter { ($0.unit, $0.lesson) == (1, 2) }
        let available = try await library.dueCards(scope: .deck(course.id), asOf: start.addingTimeInterval(86_400),
                                                   limit: nil)
        for (offset, word) in studied.enumerated() {
            let card = try #require(available.first { $0.item.id == word.item.id }).card
            let reviewAt = start.addingTimeInterval(2 * 86_400 + Double(offset * 60))
            _ = try await library.submitReview(cardID: card.id, rating: .good, asOf: reviewAt, durationMilliseconds: 900)
            if offset == 0 {
                _ = try await library.submitReview(cardID: card.id, rating: .easy,
                                                   asOf: reviewAt.addingTimeInterval(86_400), durationMilliseconds: 700)
            }
        }
        return .init(root: root, url: url, course: course, lessons: lessons, words: words,
                     vocabularyTypeID: vocabularyType.id, now: now)
    }

    /// The study rules before schema 43, evaluated directly on the fixture.
    func legacyLessonGatingCard(_ word: Word) -> UUID? {
        let ordered = lessons.sorted { ($0.unit, $0.lesson) < ($1.unit, $1.lesson) }
        guard let index = ordered.firstIndex(where: { ($0.unit, $0.lesson) == (word.unit, word.lesson) }) else { return nil }
        return ordered[...index].first { !$0.isRead }?.item.id
    }

    func legacyStandaloneLesson(newWords: Set<UUID>) -> UUID? {
        lessons.sorted { ($0.unit, $0.lesson) < ($1.unit, $1.lesson) }
            .prefix { lesson in !words.contains { ($0.unit, $0.lesson) == (lesson.unit, lesson.lesson) && newWords.contains($0.item.id) } }
            .first { !$0.isRead }?.item.id
    }

    /// Restores the schema 42 shape: no course tables and version 42.
    func downgradeToVersion42() throws {
        try execute("""
            DROP TABLE course_item_order; DROP TABLE deck_courses; DROP TABLE course_lesson_progress;
            UPDATE schema_version SET version = 42;
            """, at: url)
    }
}

/// Every row of the learner's scheduling and history, byte for byte.
private func schedulingSnapshot(at url: URL) throws -> [String: [[String]]] {
    var result: [String: [[String]]] = [:]
    for table in ["cards", "review_logs", "review_reverts", "new_card_introductions", "scheduler_card_history", "decks"] {
        result[table] = try rows("SELECT * FROM \(table) ORDER BY rowid;", at: url)
    }
    result["item_types"] = try rows("SELECT id, name, hex(definition) FROM item_types ORDER BY id;", at: url)
    result["items"] = try rows("""
        SELECT id, item_type_id, fields, deck_id, created_at, updated_at, source FROM items ORDER BY id;
        """, at: url)
    return result
}

@Test @MainActor func version43MigrationPreservesAcademyProgressSchedulingAndStudyOrder() async throws {
    let fixture = try await LegacyCourseLibrary.make()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    // Settle bootstrap's own maintenance before taking the "before" picture.
    let settled = try SQLiteLibraryRepository(databaseURL: fixture.url)
    try await settled.bootstrap()
    let scope = DeckScope.deck(fixture.course.id)
    let dueBefore = try await settled.dueCards(scope: scope, asOf: fixture.now, limit: nil)
    let newBefore = dueBefore.filter { $0.card.memory.phase == .new }
    #expect(newBefore.count == 8)
    try fixture.downgradeToVersion42()
    let before = try schedulingSnapshot(at: fixture.url)
    let copy = fixture.root.appendingPathComponent("second-device.sqlite")
    // A consistent single-file copy, including pages still in the WAL.
    try execute("VACUUM INTO '\(copy.path)';", at: fixture.url)

    let library = try SQLiteLibraryRepository(databaseURL: fixture.url)
    try await library.bootstrap()

    // Scheduling, history and introductions are untouched.
    #expect(try schedulingSnapshot(at: fixture.url) == before)
    #expect(try rows("SELECT version FROM schema_version;", at: fixture.url) == [["44"]])

    // Progress moved from tags to rows stamped with the item's modification time.
    let read = fixture.lessons.filter(\.isRead)
    let statuses = try await library.courseLessons(deckID: fixture.course.id)
    for lesson in fixture.lessons {
        let progress = statuses.first { $0.itemID == lesson.item.id }?.progress
        #expect(progress?.readAt == lesson.readAt)
        #expect(progress?.updatedAt == lesson.readAt)
        let tags = try #require(try await library.item(id: lesson.item.id)?.item.tags)
        #expect(tags == lesson.item.tags)
    }
    #expect(read.count == 2)

    // The course follows tag order and attributes each word to its lesson.
    let definition = try #require(try await library.courseDefinition(deckID: fixture.course.id))
    #expect(definition.gating == .strict)
    #expect(definition.title == fixture.course.name)
    #expect(definition.units.map(\.title) == ["Unit 1", "Unit 2"])
    let ordered = fixture.lessons.sorted { ($0.unit, $0.lesson) < ($1.unit, $1.lesson) }
    #expect(definition.lessons.map(\.itemID) == ordered.map(\.item.id))
    for lesson in definition.lessons {
        let position = try #require(fixture.lessons.first { $0.item.id == lesson.itemID })
        #expect(lesson.practiceItemIDs == fixture.words
            .filter { ($0.unit, $0.lesson) == (position.unit, position.lesson) }.map(\.item.id))
    }
    // Sequential audio is the course's option; shared item types are untouched.
    #expect(definition.practiceAudio == .sequential)
    #expect(try await library.studyCourseLessons(in: scope).allSatisfy { $0.practiceAudio == .sequential })

    // The same next lesson, the same new cards in the same order, and the
    // same gating decision for every new card.
    let dueAfter = try await library.dueCards(scope: scope, asOf: fixture.now, limit: nil)
    #expect(dueAfter.map(\.card.id) == dueBefore.map(\.card.id))
    let path = CourseStudyPath(lessons: try await library.studyCourseLessons(in: scope))
    let newWords = Set(newBefore.map(\.item.id))
    #expect(path.nextLesson(before: nil, in: scope)?.id == fixture.legacyStandaloneLesson(newWords: newWords))
    for card in newBefore {
        let word = try #require(fixture.words.first { $0.item.id == card.item.id })
        #expect(path.nextLesson(before: card, in: scope)?.id == fixture.legacyLessonGatingCard(word))
        #expect(path.isNewVocabulary(card))
        // Academy practice keeps playing every clip in order.
        #expect(path.playsSequentialAudio(card))
    }
    let study = StudyFeatureModel(library: library, scope: scope, title: fixture.course.name, clock: { fixture.now })
    await study.start()
    let expectedLesson = try #require(ordered.first { !$0.isRead })
    if let lesson = study.currentLesson {
        #expect(lesson.id == expectedLesson.item.id)
        #expect(lesson.position == .init(unit: 1, lesson: 3))
    } else {
        // A due review comes first; as before, no lesson interrupts it.
        let card = try #require(study.currentCard)
        #expect(card.card.memory.phase != .new)
        #expect(path.nextLesson(before: card, in: scope) == nil)
    }

    // A second device migrating the same library writes identical rows.
    let other = try SQLiteLibraryRepository(databaseURL: copy)
    try await other.bootstrap()
    for query in ["SELECT deck_id, hex(definition) FROM deck_courses ORDER BY deck_id;",
                  "SELECT * FROM course_lesson_progress ORDER BY item_id;",
                  "SELECT * FROM course_item_order ORDER BY item_id;",
                  "SELECT id, hex(tags), updated_at FROM items ORDER BY id;",
                  "SELECT id, hex(definition) FROM item_types ORDER BY id;"] {
        #expect(try rows(query, at: fixture.url) == rows(query, at: copy))
    }
    // Migrating again is a no-op.
    let reopened = try SQLiteLibraryRepository(databaseURL: fixture.url)
    try await reopened.bootstrap()
    #expect(try await reopened.courseDefinition(deckID: fixture.course.id) == definition)
}

@Test @MainActor func version43MigrationKeepsDedicatedLessonDecksInOneCourse() async throws {
    // Older imports nested Course > Chapter > Lesson deck, one lesson per deck.
    let root = TestTemporaryDirectory.url.appendingPathComponent("legacy-nested-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("library.sqlite")
    let library = try SQLiteLibraryRepository(databaseURL: url)
    try await library.bootstrap()
    let course = try await library.createDeck(Deck(name: "Course"))
    let chapter = try await library.createDeck(Deck(name: "Chapter", parentID: course.id))
    let title = FieldDef(name: "Lesson", type: .text, isRequired: true)
    let lessonType = try await library.createItemType(ItemType(name: "Japanese Academy Lesson", fields: [title],
        templates: [Template(name: "Reader", prompt: Side(slots: [Slot(source: .field(title.id))]),
                             answer: Side(slots: [Slot(source: .field(title.id))]), interaction: .reveal,
                             skill: Skill(input: .text, output: .text, operation: .recall),
                             generateWhen: .fieldEmpty(title.id))]))
    let word = FieldDef(name: "Word", type: .text, isRequired: true)
    let vocabularyType = try await library.createItemType(ItemType(name: "Japanese Academy Vocabulary", fields: [word],
        templates: [Template(name: "Card", prompt: Side(slots: [Slot(source: .field(word.id))]),
                             answer: Side(slots: [Slot(source: .field(word.id))]), interaction: .reveal,
                             skill: Skill(input: .text, output: .text, operation: .recall))]))
    var lessonIDs: [UUID] = [], wordIDs: [UUID] = []
    for number in 1...2 {
        let deck = try await library.createDeck(Deck(name: "Lesson \(number)", parentID: chapter.id))
        let lesson = Item(itemTypeID: lessonType.id, fields: [.init(fieldID: title.id, value: .text("L\(number)"))],
                          tags: ["lesson:1.\(number)", "source:l\(number)"], deckID: deck.id)
        _ = try await library.createItem(lesson, asOf: .now)
        // No lesson tag: a dedicated deck attributes its vocabulary by deck.
        let item = Item(itemTypeID: vocabularyType.id, fields: [.init(fieldID: word.id, value: .text("W\(number)"))],
                        tags: ["source:w\(number)"], deckID: deck.id)
        _ = try await library.createItem(item, asOf: .now)
        lessonIDs.append(lesson.id)
        wordIDs.append(item.id)
    }
    try execute("""
        DROP TABLE course_item_order; DROP TABLE deck_courses; DROP TABLE course_lesson_progress;
        UPDATE schema_version SET version = 42;
        """, at: url)
    let migrated = try SQLiteLibraryRepository(databaseURL: url)
    try await migrated.bootstrap()
    let definition = try #require(try await migrated.courseDefinition(deckID: course.id))
    #expect(definition.lessons == zip(lessonIDs, wordIDs).map { CourseLesson(itemID: $0, practiceItemIDs: [$1]) })
    #expect(try await migrated.studyCourseLessons(in: .deck(course.id)).map(\.courseID) == [course.id, course.id])
}

// MARK: - SQLite helpers

private func execute(_ sql: String, at url: URL, bindings: [Any] = []) throws {
    var handle: OpaquePointer?
    guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else { throw DatabaseError.openFailed(url.path) }
    defer { sqlite3_close(handle) }
    // The repository's own connection may still be finishing background work.
    sqlite3_busy_timeout(handle, 10_000)
    if bindings.isEmpty {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw DatabaseError.executeFailed(String(cString: sqlite3_errmsg(handle)))
        }
        return
    }
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
        throw DatabaseError.executeFailed(String(cString: sqlite3_errmsg(handle)))
    }
    defer { sqlite3_finalize(statement) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (index, value) in bindings.enumerated() {
        let position = Int32(index + 1)
        switch value {
        case let data as Data:
            _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, position, $0.baseAddress, Int32(data.count), transient) }
        case let text as String: sqlite3_bind_text(statement, position, text, -1, transient)
        case let number as Double: sqlite3_bind_double(statement, position, number)
        default: sqlite3_bind_null(statement, position)
        }
    }
    guard sqlite3_step(statement) == SQLITE_DONE else {
        throw DatabaseError.executeFailed(String(cString: sqlite3_errmsg(handle)))
    }
}

private func rows(_ sql: String, at url: URL) throws -> [[String]] {
    var handle: OpaquePointer?
    guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle else {
        throw DatabaseError.openFailed(url.path)
    }
    defer { sqlite3_close(handle) }
    sqlite3_busy_timeout(handle, 10_000)
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
        throw DatabaseError.queryFailed(String(cString: sqlite3_errmsg(handle)))
    }
    defer { sqlite3_finalize(statement) }
    var result: [[String]] = []
    while sqlite3_step(statement) == SQLITE_ROW {
        result.append((0 ..< sqlite3_column_count(statement)).map { column in
            switch sqlite3_column_type(statement, column) {
            case SQLITE_NULL: return "NULL"
            case SQLITE_BLOB:
                let count = Int(sqlite3_column_bytes(statement, column))
                guard count > 0, let bytes = sqlite3_column_blob(statement, column) else { return "x''" }
                return "x'" + Data(bytes: bytes, count: count).map { String(format: "%02x", $0) }.joined() + "'"
            default:
                return String(cString: sqlite3_column_text(statement, column))
            }
        })
    }
    return result
}
