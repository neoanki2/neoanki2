import Foundation

/// Courses on decks: one definition per deck, lesson progress per lesson item.
public extension ItemStore {
    func courseDefinition(deckID: UUID) async throws -> CourseDefinition? {
        try await database.fetchCourseDefinition(deckID: deckID)
    }

    /// Validates and stores the deck's course, replacing any previous one.
    /// Lessons and practice items must exist, belong to the deck or one of its
    /// subdecks, and not belong to another deck's course.
    func setCourseDefinition(_ definition: CourseDefinition, deckID: UUID) async throws {
        try await database.saveCourseDefinition(definition, deckID: deckID)
    }

    /// Removes the deck's course. Items and reading progress stay.
    func removeCourse(deckID: UUID) async throws {
        try await database.removeCourse(deckID: deckID)
    }

    func courseRecords() async throws -> [CourseRecord] {
        try await database.fetchCourseRecords()
    }

    /// The deck's lessons in course order with reading progress.
    func courseLessons(deckID: UUID) async throws -> [CourseLessonStatus] {
        try await database.fetchCourseLessons(deckID: deckID)
    }

    /// Nil when the item belongs to no course.
    func courseMembership(itemID: UUID) async throws -> CourseMembership? {
        try await database.fetchCourseMembership(itemID: itemID)
    }

    func setCourseLessonRead(_ itemID: UUID, isRead: Bool, asOf now: Date = .now) async throws {
        try await database.setCourseLessonRead(itemID, isRead: isRead, at: now)
    }

    func courseLessonProgress(itemID: UUID) async throws -> CourseLessonProgress? {
        try await database.fetchLessonProgress(itemID: itemID)
    }

    /// The built-in Lesson type, created on first use.
    @discardableResult
    func ensureLessonItemType() async throws -> ItemType {
        try await database.ensureLessonItemType()
    }

    // MARK: - Sync records

    func courseRecord(deckID: UUID) async throws -> CourseRecord {
        guard let definition = try await database.fetchCourseDefinition(deckID: deckID) else {
            throw DatabaseError.queryFailed("The course no longer exists.")
        }
        return CourseRecord(deckID: deckID, definition: definition)
    }

    func lessonProgressRecord(itemID: UUID) async throws -> CourseLessonProgress {
        guard let progress = try await database.fetchLessonProgress(itemID: itemID) else {
            throw DatabaseError.queryFailed("The lesson progress no longer exists.")
        }
        return progress
    }
}

extension SQLiteDatabase {
    func ensureLessonItemType() throws -> ItemType {
        try inTransaction {
            if let existing = try fetchItemType(id: CourseLessonItemType.id) { return existing }
            let type = CourseLessonItemType.itemType
            try ItemTypeValidation.validate(type)
            try createScopedType(type, deckID: nil, shared: true)
            return type
        }
    }
}
