import CryptoKit
import Foundation

/// Schema 43 converts courses that were recognized by convention (the
/// Japanese Academy import) into stored course definitions, and lesson-read
/// tags into progress rows. This is the only place the convention remains:
/// lessons of a type named "Japanese Academy Lesson" tagged
/// `lesson:<unit>.<lesson>`, and, in the same decks as those lessons,
/// vocabulary of a type named "Japanese Academy Vocabulary" or a Vocabulary Set
/// item with a course-recognition card. A shared course deck attributes
/// vocabulary through the same position tag; a deck holding a single lesson
/// gives it all of the deck's vocabulary. Vocabulary in decks without a
/// recognized lesson never forms a course.
///
/// Every derived value comes from synchronized data (item identities, tags,
/// creation and modification times, deck structure, type definitions), so two
/// devices that migrate the same library independently write byte-identical
/// definitions, progress rows, item tags, and item types.
enum LegacyCourseMigration {
    static let lessonTypeName = "Japanese Academy Lesson"
    static let vocabularyTypeName = "Japanese Academy Vocabulary"
    static let readTag = "neoanki:lesson-read"

    struct Position: Hashable, Comparable {
        let unit: Int
        let lesson: Int

        static func < (lhs: Self, rhs: Self) -> Bool { (lhs.unit, lhs.lesson) < (rhs.unit, rhs.lesson) }
    }

    struct Lesson {
        let id: UUID
        let deckID: UUID
        /// The lesson deck's grandparent, which owned the course in imports
        /// that gave every lesson its own deck.
        let ancestorID: UUID?
        let position: Position
    }

    struct Vocabulary {
        let id: UUID
        let deckID: UUID
        let position: Position?
        let createdAt: Double
    }

    static func position(in tags: [String]) -> Position? {
        guard let tag = tags.first(where: { $0.hasPrefix("lesson:") }) else { return nil }
        let numbers = tag.dropFirst("lesson:".count).split(separator: ".", omittingEmptySubsequences: false)
        guard numbers.count == 2, let unit = Int(numbers[0]), let lesson = Int(numbers[1]),
              unit > 0, lesson > 0 else { return nil }
        return Position(unit: unit, lesson: lesson)
    }

    /// The course decks and definitions the legacy recognition implied. The
    /// grouping, lesson order, and practice attribution reproduce the rules
    /// study used before schema 43.
    static func definitions(lessons: [Lesson], vocabulary: [Vocabulary],
                            deckNames: [UUID: String]) -> [CourseRecord] {
        let lessonsByDeck = Dictionary(grouping: lessons, by: \.deckID)
        let vocabularyByDeck = Dictionary(grouping: vocabulary, by: \.deckID)
        var byCourse: [UUID: [(lesson: Lesson, practice: [Vocabulary])]] = [:]
        for (deck, readings) in lessonsByDeck {
            for reading in readings {
                // Older imports used a dedicated deck for each lesson: all of that
                // deck's vocabulary belongs to its one lesson. A shared course deck
                // attributes vocabulary through the matching `lesson:` tag.
                let dedicated = readings.count == 1 && reading.ancestorID != nil
                let course = dedicated ? reading.ancestorID! : deck
                let practice = (vocabularyByDeck[deck] ?? []).filter { dedicated || $0.position == reading.position }
                byCourse[course, default: []].append((reading, practice))
            }
        }
        return byCourse.keys.sorted { $0.uuidString < $1.uuidString }.map { course in
            let ordered = byCourse[course]!.sorted {
                ($0.lesson.position, $0.lesson.id.uuidString) < ($1.lesson.position, $1.lesson.id.uuidString)
            }
            var claimed: Set<UUID> = []
            var units: [CourseUnit] = []
            for entry in ordered {
                let practice = entry.practice
                    .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
                    .map(\.id).filter { claimed.insert($0).inserted }
                let lesson = CourseLesson(itemID: entry.lesson.id, practiceItemIDs: practice)
                if units.last.map({ $0.id == unitID(course: course, unit: entry.lesson.position.unit) }) == true {
                    units[units.count - 1].lessons.append(lesson)
                } else {
                    units.append(CourseUnit(id: unitID(course: course, unit: entry.lesson.position.unit),
                                            title: "Unit \(entry.lesson.position.unit)", lessons: [lesson]))
                }
            }
            let title = deckNames[course].map { String($0.prefix(CourseDefinition.maximumTitleLength)) }
            return CourseRecord(deckID: course, definition: CourseDefinition(
                title: title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? title! : "Course",
                // The recognized vocabulary played every visible clip in order.
                gating: .strict, practiceAudio: .sequential, units: units))
        }
    }

    /// A name-based identity, so every device derives the same unit IDs.
    static func unitID(course: UUID, unit: Int) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("neoanki2:course-unit:\(course.uuidString):\(unit)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

extension SQLiteDatabase {
    /// Runs inside the schema migration transaction. Cards, scheduling state,
    /// review history, and new-card introductions are not touched.
    func migrateLegacyCoursesV43() throws {
        let decoder = JSONDecoder()
        func uuid(_ value: Any??) -> UUID? { (value as? String).flatMap(UUID.init(uuidString:)) }

        // Read progress first: a lesson-read tag becomes a progress row stamped
        // with the item's synchronized modification time, which is when the tag
        // was written (reading a lesson was its last edit). The change journal is
        // device-local and records sync arrival on other devices, so it would
        // make each device's row differ.
        let tagged = try query("""
            SELECT id, tags, updated_at FROM items
            WHERE EXISTS (SELECT 1 FROM json_each(CAST(items.tags AS TEXT)) WHERE value = ?);
            """, bindings: [.text(LegacyCourseMigration.readTag)])
        let tagEncoder = JSONEncoder()
        for row in tagged {
            guard let id = uuid(row["id"]), let data = payload(row, "tags"),
                  let updatedAt = row["updated_at"] as? Double else { continue }
            let tags = try decoder.decode([String].self, from: data)
            try upsertLessonProgress(CourseLessonProgress(
                lessonItemID: id, readAt: Date(timeIntervalSince1970: updatedAt),
                updatedAt: Date(timeIntervalSince1970: updatedAt)))
            // The modification time stays: the tag is moved, not edited, and
            // every device must produce the same item.
            try execute("UPDATE items SET tags = ? WHERE id = ?;", bindings: [
                .blob(try tagEncoder.encode(tags.filter { $0 != LegacyCourseMigration.readTag })),
                .text(id.uuidString),
            ])
        }

        let lessonTypes = Set(try query("SELECT id FROM item_types WHERE name = ?;",
                                        bindings: [.text(LegacyCourseMigration.lessonTypeName)])
            .compactMap { uuid($0["id"]) })
        guard !lessonTypes.isEmpty else { return }
        let lessonTypeJSON = String(decoding: try JSONEncoder().encode(lessonTypes.map(\.uuidString).sorted()),
                                    as: UTF8.self)
        let lessons: [LegacyCourseMigration.Lesson] = try query("""
            SELECT lesson.id, lesson.deck_id, lesson.tags, chapter.parent_id AS ancestor_id
            FROM items AS lesson
            JOIN decks AS unit ON unit.id = lesson.deck_id
            LEFT JOIN decks AS chapter ON chapter.id = unit.parent_id
            WHERE lesson.item_type_id IN (SELECT value FROM json_each(?));
            """, bindings: [.text(lessonTypeJSON)]).compactMap { row in
            guard let id = uuid(row["id"]), let deck = uuid(row["deck_id"]), let data = payload(row, "tags"),
                  let position = LegacyCourseMigration.position(in: try decoder.decode([String].self, from: data))
            else { return nil }
            return .init(id: id, deckID: deck, ancestorID: uuid(row["ancestor_id"]), position: position)
        }
        guard !lessons.isEmpty else { return }

        // Vocabulary that the study path recognized, only in decks that hold a
        // recognized lesson: the named type, or a Vocabulary Set item with a
        // course-recognition card.
        let vocabularyTypes = try query("SELECT id, definition FROM item_types WHERE name = ?;",
                                        bindings: [.text(LegacyCourseMigration.vocabularyTypeName)])
            .compactMap { row -> ItemType? in
                guard let data = payload(row, "definition") else { return nil }
                return try? decoder.decode(ItemType.self, from: data)
            }
        let recognitionType = try fetchItemType(id: VocabularySet.typeID)
        let recognitionTemplate = recognitionType.flatMap(VocabularySet.courseRecognitionTemplate(in:))
        let lessonDecks = Set(lessons.map(\.deckID))
        let deckJSON = String(decoding: try JSONEncoder().encode(lessonDecks.map(\.uuidString).sorted()),
                              as: UTF8.self)
        let namedJSON = String(decoding: try JSONEncoder().encode(vocabularyTypes.map(\.id.uuidString).sorted()),
                               as: UTF8.self)
        let vocabulary: [LegacyCourseMigration.Vocabulary] = try query("""
            SELECT items.id, items.deck_id, items.tags, items.created_at
            FROM items
            WHERE items.deck_id IN (SELECT value FROM json_each(?))
              AND (items.item_type_id IN (SELECT value FROM json_each(?))
                   OR (items.item_type_id = ? AND EXISTS (
                       SELECT 1 FROM cards WHERE cards.item_id = items.id AND cards.template_id = ?)));
            """, bindings: [
                .text(deckJSON), .text(namedJSON), .text(VocabularySet.typeID.uuidString),
                recognitionTemplate.map { .text($0.id.uuidString) } ?? .null,
            ]).compactMap { row in
            guard let id = uuid(row["id"]), let deck = uuid(row["deck_id"]), let data = payload(row, "tags"),
                  let createdAt = row["created_at"] as? Double else { return nil }
            return .init(id: id, deckID: deck,
                         position: LegacyCourseMigration.position(in: try decoder.decode([String].self, from: data)),
                         createdAt: createdAt)
        }

        var deckNames: [UUID: String] = [:]
        for row in try query("SELECT id, name FROM decks;") {
            if let id = uuid(row["id"]), let name = row["name"] as? String { deckNames[id] = name }
        }
        for record in LegacyCourseMigration.definitions(lessons: lessons, vocabulary: vocabulary,
                                                         deckNames: deckNames) {
            // A course already defined on the deck (for example one synchronized
            // from a migrated device) is authoritative.
            guard try fetchCourseDefinition(deckID: record.deckID) == nil else { continue }
            try writeCourse(record)
        }
    }
}
