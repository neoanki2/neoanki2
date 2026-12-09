import Foundation
import NeoAnkiCore

private enum AcademyStudyFormat {
    static let lessonType = "Japanese Academy Lesson"
    static let vocabularyType = "Japanese Academy Vocabulary"
    static let sourceTagPrefix = "migaku:"
}

public protocol LibraryCourseStudying: Sendable {
    func studyCourseLessons(in scope: DeckScope) async throws -> [StudyCourseLesson]
    func markStudyCourseLessonRead(_ id: UUID, asOf: Date) async throws
}

public extension LibraryCourseStudying {
    func hasStandaloneCourseLesson(in scope: DeckScope) async throws -> Bool {
        guard case .deck = scope else { return false }
        let path = CourseStudyPath(lessons: try await studyCourseLessons(in: scope))
        return path.nextLesson(before: nil, in: scope) != nil
    }

    /// Nil when the scope contains no ordered course lessons.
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
    /// Whether that lesson can open now, without first studying admitted cards.
    public let isLessonReady: Bool
    public let courseCards: Int
    public let introducedCards: Int

    public init?(lessons: [StudyCourseLesson], scope: DeckScope) {
        guard !lessons.isEmpty else { return nil }
        lessonCount = lessons.count
        lessonsRead = lessons.count(where: \.isRead)
        nextLesson = lessons.first { !$0.isRead }.map { Position(unit: $0.unit, lesson: $0.lesson) }
        isLessonReady = CourseStudyPath(lessons: lessons).nextLesson(before: nil, in: scope) != nil
        courseCards = lessons.reduce(0) { $0 + max($1.courseCards, $1.unintroducedCards) }
        introducedCards = lessons.reduce(0) { $0 + max($1.courseCards - $1.unintroducedCards, 0) }
    }

    public var isComplete: Bool { nextLesson == nil }
}

extension SQLiteLibraryRepository: LibraryCourseStudying {
    public func studyCourseLessons(in scope: DeckScope) async throws -> [StudyCourseLesson] {
        try await store.studyCourseLessons(in: scope, lessonType: AcademyStudyFormat.lessonType,
            vocabularyType: AcademyStudyFormat.vocabularyType, sourceTagPrefix: AcademyStudyFormat.sourceTagPrefix)
    }

    public func markStudyCourseLessonRead(_ id: UUID, asOf now: Date) async throws {
        try await store.markStudyCourseLessonRead(id, lessonType: AcademyStudyFormat.lessonType,
            sourceTagPrefix: AcademyStudyFormat.sourceTagPrefix, asOf: now)
    }
}

/// Interleaves the readings with the scheduler's admitted vocabulary. Learned
/// reviews keep their existing schedule and lesson completion grants no grade.
public struct CourseStudyPath: Sendable {
    private var lessons: [StudyCourseLesson]
    private let positionIndexes: [UUID: [StudyCourseLesson.Position: Int]]
    private let dedicatedDeckIndexes: [UUID: Int]

    public init(lessons: [StudyCourseLesson] = []) {
        self.lessons = lessons
        var positions: [UUID: [StudyCourseLesson.Position: Int]] = [:]
        var dedicatedDecks: [UUID: Int] = [:]
        for (index, lesson) in lessons.enumerated() {
            positions[lesson.deckID, default: [:]][lesson.position] = index
            if lesson.courseID != lesson.deckID {
                dedicatedDecks[lesson.deckID] = index
            }
        }
        positionIndexes = positions
        dedicatedDeckIndexes = dedicatedDecks
    }

    public func nextLesson(before card: DueCard?, in scope: DeckScope) -> StudyCourseLesson? {
        if let card {
            guard let unit = unitIndex(for: card) else { return nil }
            let course = lessons[unit].courseID
            return lessons[...unit].first { $0.courseID == course && !$0.isRead }
        }
        guard case .deck = scope else { return nil }
        return lessons.prefix { $0.unintroducedCards == 0 }.first { !$0.isRead }
    }

    public func isNewVocabulary(_ card: DueCard) -> Bool { unitIndex(for: card) != nil }

    package static func isAcademyVocabulary(_ card: DueCard) -> Bool {
        (card.itemType.name == AcademyStudyFormat.vocabularyType || VocabularySet.isCourseRecognition(card))
            && card.item.tags.contains { $0.hasPrefix(AcademyStudyFormat.sourceTagPrefix) }
    }

    public mutating func markRead(_ id: UUID) {
        guard let index = lessons.firstIndex(where: { $0.id == id }) else { return }
        lessons[index].isRead = true
    }

    public mutating func updateIntroductions(for card: DueCard, change: Int) {
        guard let index = unitIndex(for: card) else { return }
        lessons[index].unintroducedCards = max(0, lessons[index].unintroducedCards - change)
    }

    private func unitIndex(for card: DueCard) -> Int? {
        guard card.card.memory.phase == .new, Self.isAcademyVocabulary(card),
              let deck = card.item.deckID else { return nil }
        if let position = StudyCourseLesson.position(in: card.item.tags, sourceTagPrefix: AcademyStudyFormat.sourceTagPrefix),
           let index = positionIndexes[deck]?[position] {
            return index
        }
        return dedicatedDeckIndexes[deck]
    }
}

public struct StudyLessonContent: Sendable {
    public let title: String
    public let blocks: [ContentValue]

    public init(item: Item, type: ItemType) throws {
        guard let heading = type.fields.first,
              case let .text(title, _)? = item.value(for: heading.id), !title.isEmpty else {
            throw DatabaseError.itemNotFound(item.id)
        }
        self.title = title
        blocks = type.fields.dropFirst().compactMap { field in
            guard let value = item.value(for: field.id), !value.isEmpty else { return nil }
            return value
        }
    }
}
