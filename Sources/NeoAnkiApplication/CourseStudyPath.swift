import Foundation
import NeoAnkiCore

public protocol LibraryCourseStudying: Sendable {
    func studyCourseLessons(in scope: DeckScope) async throws -> [StudyCourseLesson]
    func markStudyCourseLessonRead(_ id: UUID, asOf: Date) async throws
}

/// Reading and changing the course stored on a deck.
public protocol LibraryCourseManaging: Sendable {
    func courseDefinition(deckID: UUID) async throws -> CourseDefinition?
    func setCourseDefinition(_ definition: CourseDefinition, deckID: UUID) async throws
    func removeCourse(deckID: UUID) async throws
    func courseLessons(deckID: UUID) async throws -> [CourseLessonStatus]
    func setCourseLessonRead(_ itemID: UUID, isRead: Bool, asOf: Date) async throws
}

public extension LibraryCourseStudying {
    func hasStandaloneCourseLesson(in scope: DeckScope) async throws -> Bool {
        guard case .deck = scope else { return false }
        let path = CourseStudyPath(lessons: try await studyCourseLessons(in: scope))
        return path.nextLesson(before: nil, in: scope) != nil
    }

    /// Nil when the scope contains no course lessons.
    func courseProgress(in scope: DeckScope) async throws -> CourseProgress? {
        guard case .deck = scope else { return nil }
        return CourseProgress(lessons: try await studyCourseLessons(in: scope), scope: scope)
    }
}

/// Where a learner stands in an ordered course path. This describes lessons
/// read and new material introduced; it is deliberately separate from card
/// memory, which the scheduler reports on its own.
public struct CourseProgress: Sendable, Equatable {
    public struct Position: Sendable, Equatable {
        public let unit: Int
        public let lesson: Int
        public init(unit: Int, lesson: Int) {
            self.unit = unit
            self.lesson = lesson
        }
    }

    public let lessonCount: Int
    public let lessonsRead: Int
    /// The first unread lesson in path order; nil once every lesson is read.
    public let nextLesson: Position?
    /// Whether that lesson opens in study now, without first studying admitted cards.
    public let isLessonReady: Bool
    /// Suggested courses offer lessons without holding back new cards.
    public let isOptional: Bool
    public let courseCards: Int
    public let introducedCards: Int

    public init?(lessons: [StudyCourseLesson], scope: DeckScope) {
        guard !lessons.isEmpty else { return nil }
        lessonCount = lessons.count
        lessonsRead = lessons.count(where: \.isRead)
        let next = lessons.first { !$0.isRead }
        nextLesson = next.map { Position(unit: $0.unit, lesson: $0.lesson) }
        isLessonReady = CourseStudyPath(lessons: lessons).nextLesson(before: nil, in: scope) != nil
        isOptional = (next ?? lessons[0]).gating == .suggested
        courseCards = lessons.reduce(0) { $0 + max($1.courseCards, $1.unintroducedCards) }
        introducedCards = lessons.reduce(0) { $0 + max($1.courseCards - $1.unintroducedCards, 0) }
    }

    public var isComplete: Bool { nextLesson == nil }
}

extension SQLiteLibraryRepository: LibraryCourseStudying, LibraryCourseManaging {
    public func studyCourseLessons(in scope: DeckScope) async throws -> [StudyCourseLesson] {
        try await store.studyCourseLessons(in: scope)
    }

    public func markStudyCourseLessonRead(_ id: UUID, asOf now: Date) async throws {
        try await store.markStudyCourseLessonRead(id, asOf: now)
    }

    public func courseDefinition(deckID: UUID) async throws -> CourseDefinition? {
        try await store.courseDefinition(deckID: deckID)
    }

    public func setCourseDefinition(_ definition: CourseDefinition, deckID: UUID) async throws {
        try await store.setCourseDefinition(definition, deckID: deckID)
    }

    public func removeCourse(deckID: UUID) async throws {
        try await store.removeCourse(deckID: deckID)
    }

    public func courseLessons(deckID: UUID) async throws -> [CourseLessonStatus] {
        try await store.courseLessons(deckID: deckID)
    }

    public func setCourseLessonRead(_ itemID: UUID, isRead: Bool, asOf now: Date) async throws {
        try await store.setCourseLessonRead(itemID, isRead: isRead, asOf: now)
    }

    /// The built-in Lesson type, created on first use.
    @discardableResult
    public func ensureLessonItemType() async throws -> ItemType {
        try await store.ensureLessonItemType()
    }

    public func courseRecord(deckID: UUID) async throws -> CourseRecord {
        try await store.courseRecord(deckID: deckID)
    }

    public func lessonProgressRecord(itemID: UUID) async throws -> CourseLessonProgress {
        try await store.lessonProgressRecord(itemID: itemID)
    }
}

/// Interleaves a course's lessons with the scheduler's admitted cards. With
/// strict gating a lesson opens before the first new card it introduces and
/// those cards cannot be skipped; suggested courses never hold cards back.
/// Learned reviews keep their schedule, and reading a lesson grants no grade.
public struct CourseStudyPath: Sendable {
    private var lessons: [StudyCourseLesson]
    /// Lesson index for every practice item of a strict course.
    private let practiceIndexes: [UUID: Int]
    /// Practice items, of any course, whose cards play every clip in order.
    private let sequentialAudioItemIDs: Set<UUID>

    public init(lessons: [StudyCourseLesson] = []) {
        sequentialAudioItemIDs = Set(lessons.filter { $0.practiceAudio == .sequential }.flatMap(\.practiceItemIDs))
        // Suggested courses are offered on the deck home, not in the path.
        self.lessons = lessons.filter { $0.gating == .strict }
        var indexes: [UUID: Int] = [:]
        for (index, lesson) in self.lessons.enumerated() {
            for item in lesson.practiceItemIDs where indexes[item] == nil {
                indexes[item] = index
            }
        }
        practiceIndexes = indexes
    }

    public func nextLesson(before card: DueCard?, in scope: DeckScope) -> StudyCourseLesson? {
        if let card {
            guard let index = lessonIndex(for: card) else { return nil }
            let course = lessons[index].courseID
            return lessons[...index].first { $0.courseID == course && !$0.isRead }
        }
        guard case .deck = scope else { return nil }
        return lessons.prefix { $0.unintroducedCards == 0 }.first { !$0.isRead }
    }

    /// Whether the card is practice for a course that plays its audio in
    /// sequence. Cards of the same type outside such a course keep their own
    /// playback.
    public func playsSequentialAudio(_ card: DueCard) -> Bool {
        sequentialAudioItemIDs.contains(card.item.id)
    }

    /// A new card that a strict course lesson introduces.
    public func isNewVocabulary(_ card: DueCard) -> Bool { lessonIndex(for: card) != nil }

    public mutating func markRead(_ id: UUID) {
        guard let index = lessons.firstIndex(where: { $0.id == id }) else { return }
        lessons[index].isRead = true
    }

    public mutating func updateIntroductions(for card: DueCard, change: Int) {
        guard let index = lessonIndex(for: card) else { return }
        lessons[index].unintroducedCards = max(0, lessons[index].unintroducedCards - change)
    }

    private func lessonIndex(for card: DueCard) -> Int? {
        guard card.card.memory.phase == .new else { return nil }
        return practiceIndexes[card.item.id]
    }
}

public struct StudyLessonContent: Sendable {
    public let title: String
    public let blocks: [ContentValue]

    public init(item: Item, type: ItemType) throws {
        guard let heading = type.fields.first,
              let title = item.text(for: heading.id), !title.isEmpty else {
            throw DatabaseError.itemNotFound(item.id)
        }
        self.title = title
        blocks = type.fields.dropFirst().compactMap { field in
            guard let value = item.value(for: field.id), !value.isEmpty else { return nil }
            return value
        }
    }
}
