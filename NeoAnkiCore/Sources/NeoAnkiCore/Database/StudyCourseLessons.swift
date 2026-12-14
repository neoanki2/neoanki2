import Foundation

/// A reading step of a deck's course, with the new practice it introduces.
public struct StudyCourseLesson: Sendable, Identifiable, Equatable {
    public struct Position: Hashable, Sendable {
        public let unit: Int
        public let lesson: Int

        public init(unit: Int, lesson: Int) {
            self.unit = unit
            self.lesson = lesson
        }
    }

    /// The lesson item.
    public let id: UUID
    /// The deck that holds the lesson item.
    public let deckID: UUID
    /// The deck the course belongs to.
    public let courseID: UUID
    public let position: Position
    public let gating: CourseGating
    /// How the course's practice cards play their audio.
    public let practiceAudio: CoursePracticeAudio?
    /// Items whose new cards this lesson introduces.
    public let practiceItemIDs: [UUID]
    public var isRead: Bool
    public var unintroducedCards: Int
    /// Every unsuspended practice card of this lesson, introduced or not.
    public var courseCards: Int = 0
    /// One-based unit position in the course.
    public var unit: Int { position.unit }
    /// One-based lesson position within its unit.
    public var lesson: Int { position.lesson }

    public init(id: UUID, deckID: UUID, courseID: UUID, position: Position, gating: CourseGating = .strict,
                practiceAudio: CoursePracticeAudio? = nil, practiceItemIDs: [UUID] = [], isRead: Bool,
                unintroducedCards: Int, courseCards: Int = 0) {
        self.id = id
        self.deckID = deckID
        self.courseID = courseID
        self.position = position
        self.gating = gating
        self.practiceAudio = practiceAudio
        self.practiceItemIDs = practiceItemIDs
        self.isRead = isRead
        self.unintroducedCards = unintroducedCards
        self.courseCards = courseCards
    }
}

public extension ItemStore {
    /// Lessons whose items are in `scope`, in course order, with practice counts.
    func studyCourseLessons(in scope: DeckScope) async throws -> [StudyCourseLesson] {
        try await database.studyCourseLessons(in: scope)
    }

    func markStudyCourseLessonRead(_ id: UUID, asOf now: Date) async throws {
        try await database.setCourseLessonRead(id, isRead: true, at: now)
    }
}

private struct CardCounts {
    var new = 0
    var total = 0
}

extension SQLiteDatabase {
    func studyCourseLessons(in scope: DeckScope) throws -> [StudyCourseLesson] {
        let scopeSQL: String
        let filter: String
        var bindings: [Binding] = []
        switch scope {
        case .allDecks:
            let clause = scopeClause(try allDecksStudyScope(), column: "lesson.deck_id")
            scopeSQL = ""
            filter = "AND \(clause.sql)"
            bindings = clause.bindings
        case .unassigned:
            return []
        case let .deck(id, includeDescendants):
            scopeSQL = """
                WITH RECURSIVE scope_decks(id) AS (
                    VALUES (?)
                    UNION
                    SELECT decks.id FROM decks JOIN scope_decks ON decks.parent_id = scope_decks.id WHERE ?
                )
                """
            filter = "AND lesson.deck_id IN (SELECT id FROM scope_decks)"
            bindings = [.text(id.uuidString), .int(includeDescendants ? 1 : 0)]
        }
        // Identities only: lesson content loads on demand.
        let lessonRows = try query(scopeSQL + """
            SELECT course.deck_id AS course_id, lesson.id, lesson.deck_id, progress.read_at
            FROM course_item_order AS course
            JOIN items AS lesson ON lesson.id = course.item_id
            LEFT JOIN course_lesson_progress AS progress ON progress.item_id = lesson.id
            WHERE course.item_id = course.lesson_item_id \(filter);
            """, bindings: bindings)
        var lessonDecks: [UUID: UUID] = [:]
        var readLessons: Set<UUID> = []
        var courseIDs: Set<UUID> = []
        for row in lessonRows {
            guard let course = (row["course_id"] as? String).flatMap(UUID.init(uuidString:)),
                  let id = (row["id"] as? String).flatMap(UUID.init(uuidString:)),
                  let deck = (row["deck_id"] as? String).flatMap(UUID.init(uuidString:)) else { continue }
            courseIDs.insert(course)
            lessonDecks[id] = deck
            if row["read_at"] as? Double != nil { readLessons.insert(id) }
        }
        guard !courseIDs.isEmpty else { return [] }
        let courses = courseIDs.sorted { $0.uuidString < $1.uuidString }
        let json = String(decoding: try JSONEncoder().encode(courses.map(\.uuidString)), as: UTF8.self)
        var counts: [UUID: CardCounts] = [:]
        for row in try query(
            """
            SELECT course.lesson_item_id, COUNT(*) AS total, SUM(cards.phase = 'new') AS new_count
            FROM course_item_order AS course
            JOIN cards ON cards.item_id = course.item_id
            WHERE course.deck_id IN (SELECT value FROM json_each(?))
              AND course.item_id != course.lesson_item_id
              AND cards.is_suspended = 0
            GROUP BY course.lesson_item_id;
            """,
            bindings: [.text(json)]
        ) {
            guard let lesson = (row["lesson_item_id"] as? String).flatMap(UUID.init(uuidString:)) else { continue }
            counts[lesson] = CardCounts(new: Int(row["new_count"] as? Int64 ?? 0),
                                        total: Int(row["total"] as? Int64 ?? 0))
        }
        var result: [StudyCourseLesson] = []
        for course in courses {
            guard let definition = try fetchCourseDefinition(deckID: course) else { continue }
            for (unitIndex, unit) in definition.units.enumerated() {
                for (lessonIndex, lesson) in unit.lessons.enumerated() {
                    guard let deck = lessonDecks[lesson.itemID] else { continue }
                    let count = counts[lesson.itemID] ?? .init()
                    result.append(StudyCourseLesson(
                        id: lesson.itemID, deckID: deck, courseID: course,
                        position: .init(unit: unitIndex + 1, lesson: lessonIndex + 1),
                        gating: definition.gating, practiceAudio: definition.practiceAudio,
                        practiceItemIDs: lesson.practiceItemIDs,
                        isRead: readLessons.contains(lesson.itemID),
                        unintroducedCards: count.new, courseCards: count.total
                    ))
                }
            }
        }
        return result
    }
}
