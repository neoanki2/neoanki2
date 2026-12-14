import Foundation

/// An ordered course layered on one deck. The deck keeps owning scheduling and
/// daily limits; the course adds units, lessons, and which practice items each
/// lesson introduces. Learner progress is stored separately and never travels
/// with shared course content.
public struct CourseDefinition: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var title: String
    public var summary: String
    /// An optional BCP 47 language tag for language courses.
    public var language: String?
    public var attribution: String?
    public var gating: CourseGating
    /// How the course's practice cards play their audio. Nil keeps each
    /// component's own playback and is omitted when encoded, so definitions
    /// without it keep stable bytes.
    public var practiceAudio: CoursePracticeAudio?
    public var units: [CourseUnit]

    public init(version: Int = CourseDefinition.currentVersion, title: String, summary: String = "",
                language: String? = nil, attribution: String? = nil, gating: CourseGating = .strict,
                practiceAudio: CoursePracticeAudio? = nil, units: [CourseUnit] = []) {
        self.version = version
        self.title = title
        self.summary = summary
        self.language = language
        self.attribution = attribution
        self.gating = gating
        self.practiceAudio = practiceAudio
        self.units = units
    }

    /// Every lesson in course order.
    public var lessons: [CourseLesson] { units.flatMap(\.lessons) }
}

/// How strongly the course order applies to new practice.
public enum CourseGating: String, Codable, Sendable, CaseIterable {
    /// A lesson opens before the first new card it introduces.
    case strict
    /// Lessons are offered in order without blocking new cards.
    case suggested
}

/// Audio playback for a course's practice cards.
public enum CoursePracticeAudio: String, Codable, Sendable, CaseIterable {
    /// Every distinct clip visible on the prompt plays in order when the card
    /// appears; clips revealed with the answer queue after them.
    case sequential
}

public struct CourseUnit: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var lessons: [CourseLesson]

    public init(id: UUID = UUID(), title: String, lessons: [CourseLesson] = []) {
        self.id = id
        self.title = title
        self.lessons = lessons
    }
}

public struct CourseLesson: Codable, Equatable, Sendable, Identifiable {
    /// The lesson item, usually of the built-in Lesson type.
    public var itemID: UUID
    /// Items whose new cards this lesson introduces, in introduction order.
    public var practiceItemIDs: [UUID]

    public var id: UUID { itemID }

    public init(itemID: UUID, practiceItemIDs: [UUID] = []) {
        self.itemID = itemID
        self.practiceItemIDs = practiceItemIDs
    }
}

/// A learner's reading state for one lesson item.
public struct CourseLessonProgress: Codable, Equatable, Sendable {
    public var lessonItemID: UUID
    /// Nil when the lesson was marked unread again.
    public var readAt: Date?
    public var updatedAt: Date

    public init(lessonItemID: UUID, readAt: Date?, updatedAt: Date) {
        self.lessonItemID = lessonItemID
        self.readAt = readAt
        self.updatedAt = updatedAt
    }

    public var isRead: Bool { readAt != nil }
}
