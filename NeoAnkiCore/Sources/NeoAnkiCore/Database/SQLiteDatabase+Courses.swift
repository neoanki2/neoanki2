import Foundation

/// Where an item sits in a course: its course deck, the lesson that
/// introduces it (itself for a lesson), and its position in course order.
public struct CourseMembership: Sendable, Equatable {
    public let itemID: UUID
    public let courseDeckID: UUID
    public let lessonItemID: UUID
    public let ordinal: Int

    public var isLesson: Bool { itemID == lessonItemID }
}

/// One lesson of a stored course with the learner's reading state.
public struct CourseLessonStatus: Sendable, Equatable, Identifiable {
    public let itemID: UUID
    public let unitID: UUID
    /// One-based unit position in the course.
    public let unit: Int
    /// One-based lesson position within its unit.
    public let lesson: Int
    public let practiceItemIDs: [UUID]
    public let progress: CourseLessonProgress?

    public var id: UUID { itemID }
    public var isRead: Bool { progress?.isRead ?? false }
}

extension SQLiteDatabase {
    // MARK: - Definitions

    static func encodedCourseDefinition(_ definition: CourseDefinition) throws -> Data {
        let encoder = JSONEncoder()
        // Stable bytes: two devices that derive the same course store and
        // synchronize identical payloads.
        encoder.outputFormatting = [.sortedKeys]
        do { return try encoder.encode(definition) } catch { throw DatabaseError.encodingFailed }
    }

    static func decodedCourseDefinition(_ data: Data) throws -> CourseDefinition {
        do { return try JSONDecoder().decode(CourseDefinition.self, from: data) } catch {
            throw DatabaseError.decodingFailed
        }
    }

    func fetchCourseDefinition(deckID: UUID) throws -> CourseDefinition? {
        guard let row = try query("SELECT definition FROM deck_courses WHERE deck_id = ? LIMIT 1;",
                                  bindings: [.text(deckID.uuidString)]).first,
              let data = payload(row, "definition") else { return nil }
        return try Self.decodedCourseDefinition(data)
    }

    func fetchCourseRecords() throws -> [CourseRecord] {
        try query("SELECT deck_id, definition FROM deck_courses ORDER BY deck_id;").compactMap { row in
            guard let deckID = (row["deck_id"] as? String).flatMap(UUID.init(uuidString:)),
                  let data = payload(row, "definition") else { return nil }
            return CourseRecord(deckID: deckID, definition: try Self.decodedCourseDefinition(data))
        }
    }

    /// Validates the definition against the library and stores it, replacing
    /// any course already on the deck.
    func saveCourseDefinition(_ definition: CourseDefinition, deckID: UUID) throws {
        try definition.validate()
        try inTransaction {
            guard try fetchDeck(id: deckID) != nil else { throw DatabaseError.deckNotFound(deckID) }
            try validateCourseMembership(definition, deckID: deckID)
            try writeCourse(CourseRecord(deckID: deckID, definition: definition))
        }
    }

    func removeCourse(deckID: UUID) throws {
        try inTransaction {
            // The derived order cascades with the definition. Reading progress
            // stays with its lesson items.
            try execute("DELETE FROM deck_courses WHERE deck_id = ?;", bindings: [.text(deckID.uuidString)])
        }
    }

    /// Stores a definition without library membership checks. Used by sync,
    /// where items can arrive in a later batch, and by the schema migration.
    func writeCourse(_ record: CourseRecord) throws {
        let data = try Self.encodedCourseDefinition(record.definition)
        try execute(
            """
            INSERT INTO deck_courses (deck_id, definition) VALUES (?, ?)
            ON CONFLICT(deck_id) DO UPDATE SET definition = excluded.definition
            WHERE deck_courses.definition IS NOT excluded.definition;
            """,
            bindings: [.text(record.deckID.uuidString), .blob(data)]
        )
        try rebuildCourseItemOrder(record)
    }

    /// The derived order has one row per referenced item. An item claimed by
    /// another deck's course keeps that course's row.
    private func rebuildCourseItemOrder(_ record: CourseRecord) throws {
        let deck = record.deckID.uuidString
        try execute("DELETE FROM course_item_order WHERE deck_id = ?;", bindings: [.text(deck)])
        let entries = record.definition.orderedItemIDs.map { [$0.itemID.uuidString, $0.lessonItemID.uuidString] }
        guard !entries.isEmpty else { return }
        let json = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        try execute(
            """
            INSERT OR IGNORE INTO course_item_order (item_id, deck_id, ordinal, lesson_item_id)
            SELECT json_extract(value, '$[0]'), ?, CAST(key AS INTEGER), json_extract(value, '$[1]')
            FROM json_each(?);
            """,
            bindings: [.text(deck), .text(json)]
        )
    }

    private func validateCourseMembership(_ definition: CourseDefinition, deckID: UUID) throws {
        let ids = definition.orderedItemIDs.map(\.itemID)
        guard !ids.isEmpty else { return }
        let decks = Set(try query(
            """
            WITH RECURSIVE tree(id) AS (
                VALUES (?)
                UNION
                SELECT decks.id FROM decks JOIN tree ON decks.parent_id = tree.id
            )
            SELECT id FROM tree;
            """,
            bindings: [.text(deckID.uuidString)]
        ).compactMap { $0["id"] as? String })
        let json = String(decoding: try JSONEncoder().encode(ids.map(\.uuidString)), as: UTF8.self)
        let rows = try query(
            """
            SELECT items.id, items.deck_id, course_item_order.deck_id AS course_deck_id
            FROM json_each(?) AS wanted
            JOIN items ON items.id = wanted.value
            LEFT JOIN course_item_order ON course_item_order.item_id = items.id;
            """,
            bindings: [.text(json)]
        )
        var found: [String: (deck: String?, course: String?)] = [:]
        for row in rows {
            guard let id = row["id"] as? String else { continue }
            found[id] = (row["deck_id"] as? String, row["course_deck_id"] as? String)
        }
        for id in ids {
            guard let entry = found[id.uuidString] else { throw CourseValidationError.itemNotFound(id) }
            guard let deck = entry.deck, decks.contains(deck) else { throw CourseValidationError.itemOutsideDeck(id) }
            if let course = entry.course, course != deckID.uuidString {
                throw CourseValidationError.itemInAnotherCourse(id)
            }
        }
    }

    // MARK: - Membership and lessons

    func fetchCourseMembership(itemID: UUID) throws -> CourseMembership? {
        guard let row = try query(
            "SELECT deck_id, ordinal, lesson_item_id FROM course_item_order WHERE item_id = ? LIMIT 1;",
            bindings: [.text(itemID.uuidString)]
        ).first,
            let deck = (row["deck_id"] as? String).flatMap(UUID.init(uuidString:)),
            let lesson = (row["lesson_item_id"] as? String).flatMap(UUID.init(uuidString:)),
            let ordinal = row["ordinal"] as? Int64 else { return nil }
        return CourseMembership(itemID: itemID, courseDeckID: deck, lessonItemID: lesson, ordinal: Int(ordinal))
    }

    func fetchCourseLessons(deckID: UUID) throws -> [CourseLessonStatus] {
        guard let definition = try fetchCourseDefinition(deckID: deckID) else { return [] }
        let progress = try fetchLessonProgress(itemIDs: definition.lessons.map(\.itemID))
        var result: [CourseLessonStatus] = []
        for (unitIndex, unit) in definition.units.enumerated() {
            for (lessonIndex, lesson) in unit.lessons.enumerated() {
                result.append(CourseLessonStatus(
                    itemID: lesson.itemID, unitID: unit.id, unit: unitIndex + 1, lesson: lessonIndex + 1,
                    practiceItemIDs: lesson.practiceItemIDs, progress: progress[lesson.itemID]
                ))
            }
        }
        return result
    }

    // MARK: - Progress

    func fetchLessonProgress(itemID: UUID) throws -> CourseLessonProgress? {
        try fetchLessonProgress(itemIDs: [itemID])[itemID]
    }

    func fetchLessonProgress(itemIDs: [UUID]) throws -> [UUID: CourseLessonProgress] {
        guard !itemIDs.isEmpty else { return [:] }
        let json = String(decoding: try JSONEncoder().encode(itemIDs.map(\.uuidString)), as: UTF8.self)
        var result: [UUID: CourseLessonProgress] = [:]
        for row in try query(
            """
            SELECT item_id, read_at, updated_at FROM course_lesson_progress
            WHERE item_id IN (SELECT value FROM json_each(?));
            """,
            bindings: [.text(json)]
        ) {
            guard let id = (row["item_id"] as? String).flatMap(UUID.init(uuidString:)),
                  let updatedAt = row["updated_at"] as? Double else { continue }
            result[id] = CourseLessonProgress(lessonItemID: id,
                                              readAt: (row["read_at"] as? Double).map(Date.init(timeIntervalSince1970:)),
                                              updatedAt: Date(timeIntervalSince1970: updatedAt))
        }
        return result
    }

    /// Marks a course lesson read or unread. Repeating the current state is a
    /// no-op, so it creates no change to synchronize.
    func setCourseLessonRead(_ itemID: UUID, isRead: Bool, at now: Date) throws {
        try inTransaction {
            guard try fetchCourseMembership(itemID: itemID)?.isLesson == true,
                  try fetchItem(id: itemID) != nil else {
                throw DatabaseError.itemNotFound(itemID)
            }
            let existing = try fetchLessonProgress(itemID: itemID)
            guard (existing?.isRead ?? false) != isRead else { return }
            // Last writer wins across devices, so a local change must never
            // carry an older stamp than the state it replaces.
            let stamp = existing.map { max(now, $0.updatedAt.addingTimeInterval(0.001)) } ?? now
            try upsertLessonProgress(CourseLessonProgress(lessonItemID: itemID, readAt: isRead ? stamp : nil,
                                                          updatedAt: stamp))
        }
    }

    func upsertLessonProgress(_ progress: CourseLessonProgress) throws {
        try execute(
            """
            INSERT INTO course_lesson_progress (item_id, read_at, updated_at) VALUES (?, ?, ?)
            ON CONFLICT(item_id) DO UPDATE SET read_at = excluded.read_at, updated_at = excluded.updated_at;
            """,
            bindings: [
                .text(progress.lessonItemID.uuidString),
                progress.readAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                .double(progress.updatedAt.timeIntervalSince1970),
            ]
        )
    }

    /// Last writer wins by `updatedAt`; a tie prefers the later read. When the
    /// local state wins, it is re-journaled so it replaces the older remote one.
    func applySynchronizedLessonProgress(_ incoming: CourseLessonProgress) throws {
        // Progress for an item this library does not have (for example one
        // deleted here) has nothing to describe.
        guard try fetchItem(id: incoming.lessonItemID) != nil else { return }
        guard let existing = try fetchLessonProgress(itemID: incoming.lessonItemID) else {
            try upsertLessonProgress(incoming)
            return
        }
        guard existing != incoming else { return }
        if Self.lessonProgress(incoming, supersedes: existing) {
            try upsertLessonProgress(incoming)
        } else {
            try execute("UPDATE course_lesson_progress SET updated_at = updated_at WHERE item_id = ?;",
                        bindings: [.text(existing.lessonItemID.uuidString)])
        }
    }

    static func lessonProgress(_ candidate: CourseLessonProgress, supersedes current: CourseLessonProgress) -> Bool {
        if candidate.updatedAt != current.updatedAt { return candidate.updatedAt > current.updatedAt }
        let candidateRead = candidate.readAt?.timeIntervalSince1970 ?? -.infinity
        let currentRead = current.readAt?.timeIntervalSince1970 ?? -.infinity
        return candidateRead > currentRead
    }

    func applySynchronizedCourse(_ record: CourseRecord) throws {
        try record.definition.validate()
        try writeCourse(record)
    }

    // MARK: - New-card order

    /// Course items rank first, in course order; other new cards follow by
    /// due time. Nil when the library has no course, which keeps every
    /// existing query plan.
    func courseNewCardRankSQL(itemColumn: String) -> String? {
        guard (try? query("SELECT 1 FROM course_item_order LIMIT 1;"))?.isEmpty == false else { return nil }
        return "COALESCE((SELECT course_rank.ordinal FROM course_item_order AS course_rank "
            + "WHERE course_rank.item_id = \(itemColumn)), 9223372036854775807) ASC"
    }
}
