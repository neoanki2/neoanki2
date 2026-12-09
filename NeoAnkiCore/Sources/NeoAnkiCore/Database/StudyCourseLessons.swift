import Foundation

/// A reading step that uses the course's existing item and deck identities.
public struct StudyCourseLesson: Sendable, Identifiable, Equatable {
    public struct Position: Hashable, Sendable {
        let chapter: Int
        let lesson: Int
    }

    public let id: UUID
    public let deckID: UUID
    public let courseID: UUID
    public let position: Position
    public var isRead: Bool
    public var unintroducedCards: Int
    /// Every unsuspended course card attached to this lesson, introduced or not.
    public var courseCards: Int = 0
    /// The lesson's ordered position, as authored: unit (chapter) then lesson.
    public var unit: Int { position.chapter }
    public var lesson: Int { position.lesson }

    static let readTag = "neoanki:lesson-read"

    public static func position(in tags: [String], sourceTagPrefix: String) -> Position? {
        guard tags.contains(where: { $0.hasPrefix(sourceTagPrefix) }),
              let tag = tags.first(where: { $0.hasPrefix("lesson:") }) else { return nil }
        let numbers = tag.dropFirst("lesson:".count).split(separator: ".", omittingEmptySubsequences: false)
        guard numbers.count == 2, let chapter = Int(numbers[0]), let lesson = Int(numbers[1]),
              chapter > 0, lesson > 0 else { return nil }
        return Position(chapter: chapter, lesson: lesson)
    }
}

public extension ItemStore {
    func studyCourseLessons(in scope: DeckScope, lessonType: String, vocabularyType: String,
                            sourceTagPrefix: String) async throws -> [StudyCourseLesson] {
        try await database.studyCourseLessons(in: scope, lessonType: lessonType, vocabularyType: vocabularyType,
                                              sourceTagPrefix: sourceTagPrefix)
    }

    func markStudyCourseLessonRead(_ id: UUID, lessonType: String, sourceTagPrefix: String, asOf now: Date) async throws {
        try await database.markStudyCourseLessonRead(id, lessonType: lessonType, sourceTagPrefix: sourceTagPrefix, asOf: now)
    }
}

private struct CardCounts {
    var new = 0
    var total = 0

    mutating func add(isNew: Bool) {
        total += 1
        if isNew { new += 1 }
    }
}

extension SQLiteDatabase {
    func studyCourseLessons(in scope: DeckScope, lessonType: String, vocabularyType: String,
                            sourceTagPrefix: String) throws -> [StudyCourseLesson] {
        let scopeSQL: String
        let filter: String
        var bindings: [Binding] = []
        switch scope {
        case .allDecks:
            scopeSQL = "WITH "
            filter = "AND \(scopeClause(try allDecksStudyScope(), column: "lesson.deck_id").sql)"
        case .unassigned:
            return []
        case let .deck(id, includeDescendants):
            scopeSQL = """
                WITH RECURSIVE scope_decks(id) AS (
                    VALUES (?)
                    UNION
                    SELECT decks.id FROM decks JOIN scope_decks ON decks.parent_id = scope_decks.id WHERE ?
                ),
                """
            filter = "AND lesson.deck_id IN (SELECT id FROM scope_decks)"
            bindings = [.text(id.uuidString), .int(includeDescendants ? 1 : 0)]
        }
        // A flat course shares one deck index scan across all its lessons.
        // Read only identities and tags here. Lesson content loads on demand.
        let courseTemplate = try fetchItemType(id: VocabularySet.typeID)
            .flatMap(VocabularySet.courseRecognitionTemplate(in:))
        let rows = try query(scopeSQL + """
            scoped_lessons AS (
                SELECT lesson.id, lesson.deck_id, lesson.tags, chapter.parent_id AS ancestor_course_id
                FROM items AS lesson
                JOIN decks AS unit ON unit.id = lesson.deck_id
                LEFT JOIN decks AS chapter ON chapter.id = unit.parent_id
                WHERE lesson.item_type_id IN (SELECT id FROM item_types WHERE name = ?) \(filter)
            ),
            lesson_decks AS (SELECT DISTINCT deck_id FROM scoped_lessons)
            SELECT id, deck_id, tags, ancestor_course_id, NULL AS is_new FROM scoped_lessons
            UNION ALL
            SELECT NULL, cards.deck_id, vocabulary.tags, NULL, cards.phase = 'new'
            FROM lesson_decks
            JOIN cards INDEXED BY idx_cards_deck_due ON cards.deck_id = lesson_decks.deck_id
            JOIN items AS vocabulary ON vocabulary.id = cards.item_id
            WHERE cards.is_suspended = 0
              AND (vocabulary.item_type_id IN (SELECT id FROM item_types WHERE name = ?)
                   OR (vocabulary.item_type_id = ? AND cards.template_id = ?
                       AND EXISTS (SELECT 1 FROM json_each(CAST(vocabulary.tags AS TEXT))
                                   WHERE substr(value, 1, length(?)) = ?)))
            """, bindings: bindings + [
                .text(lessonType), .text(vocabularyType), .text(VocabularySet.typeID.uuidString),
                courseTemplate.map { .text($0.id.uuidString) } ?? .null,
                .text(sourceTagPrefix), .text(sourceTagPrefix)
            ])
        let decoder = JSONDecoder()
        var readingsByDeck: [UUID: [StudyCourseLesson]] = [:]
        // Vocabulary card counts, indexed by deck and, when tagged, by lesson position.
        var vocabularyByDeck: [UUID: CardCounts] = [:]
        var vocabularyByPosition: [UUID: [StudyCourseLesson.Position: CardCounts]] = [:]
        for row in rows {
            guard let deck = (row["deck_id"] as? String).flatMap(UUID.init(uuidString:)),
                  let tagsData = row["tags"] as? Data else { continue }
            let tags = try decoder.decode([String].self, from: tagsData)
            let position = StudyCourseLesson.position(in: tags, sourceTagPrefix: sourceTagPrefix)
            guard let id = (row["id"] as? String).flatMap(UUID.init(uuidString:)) else {
                let isNew = (row["is_new"] as? Int64 ?? 0) != 0
                vocabularyByDeck[deck, default: .init()].add(isNew: isNew)
                if let position {
                    vocabularyByPosition[deck, default: [:]][position, default: .init()].add(isNew: isNew)
                }
                continue
            }
            guard let position else { continue }
            let ancestor = (row["ancestor_course_id"] as? String).flatMap(UUID.init(uuidString:))
            readingsByDeck[deck, default: []].append(.init(id: id, deckID: deck, courseID: ancestor ?? deck,
                position: position, isRead: tags.contains(StudyCourseLesson.readTag), unintroducedCards: 0))
        }
        return readingsByDeck.flatMap { deck, readings in
            readings.map { reading in
                // Older imports used a dedicated deck for each lesson, and some vocabulary
                // can be identified there by deck alone. A single course deck attributes
                // vocabulary to its lesson through the shared `lesson:` tag.
                let dedicatedLessonDeck = readings.count == 1 && reading.courseID != deck
                let counts = dedicatedLessonDeck ? vocabularyByDeck[deck, default: .init()]
                    : vocabularyByPosition[deck]?[reading.position] ?? .init()
                return StudyCourseLesson(id: reading.id, deckID: deck,
                    courseID: dedicatedLessonDeck ? reading.courseID : deck,
                    position: reading.position, isRead: reading.isRead,
                    unintroducedCards: counts.new, courseCards: counts.total)
            }
        }.sorted {
            ($0.courseID.uuidString, $0.position.chapter, $0.position.lesson, $0.id.uuidString)
                < ($1.courseID.uuidString, $1.position.chapter, $1.position.lesson, $1.id.uuidString)
        }
    }

    func markStudyCourseLessonRead(_ id: UUID, lessonType: String, sourceTagPrefix: String, asOf now: Date) throws {
        try inTransaction {
            guard let item = try fetchItem(id: id)?.item,
                  StudyCourseLesson.position(in: item.tags, sourceTagPrefix: sourceTagPrefix) != nil,
                  try fetchItemType(id: item.itemTypeID)?.name == lessonType else {
                throw DatabaseError.itemNotFound(id)
            }
            guard !item.tags.contains(StudyCourseLesson.readTag) else { return }
            try updateItemTags([(id, item.tags + [StudyCourseLesson.readTag])], now: now)
        }
    }
}
