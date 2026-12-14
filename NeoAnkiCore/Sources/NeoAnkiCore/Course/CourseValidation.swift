import Foundation

/// A course definition was rejected before anything was stored.
public enum CourseValidationError: Error, Equatable, Sendable, LocalizedError {
    case unsupportedVersion(Int)
    case invalidText(String)
    case tooLarge(String)
    case duplicateUnit(UUID)
    case duplicateItem(UUID)
    case itemNotFound(UUID)
    case itemOutsideDeck(UUID)
    case itemInAnotherCourse(UUID)
    case lessonNotFound(UUID)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedVersion(version):
            "This course uses format version \(version), which this version of NeoAnki2 can't read."
        case let .invalidText(message), let .tooLarge(message):
            message
        case .duplicateUnit:
            "Each unit in a course needs its own identity."
        case .duplicateItem:
            "An item can appear only once in a course, as a lesson or as practice."
        case .itemNotFound:
            "A course lesson or practice item no longer exists."
        case .itemOutsideDeck:
            "Course lessons and practice items must belong to the course's deck."
        case .itemInAnotherCourse:
            "An item already belongs to another course."
        case .lessonNotFound:
            "That item is not a lesson in a course."
        }
    }
}

public extension CourseDefinition {
    static let maximumTitleLength = 200
    static let maximumSummaryLength = 4_000
    static let maximumAttributionLength = 1_000
    static let maximumUnits = 1_000
    static let maximumLessons = 10_000
    /// Lessons plus practice items. Matches the largest supported deck import.
    static let maximumItems = 100_000

    /// Structural checks that need no library: version, text, limits, and
    /// unique identities. Item existence and deck membership are checked by
    /// the store when a definition is saved locally.
    func validate() throws {
        guard (1 ... Self.currentVersion).contains(version) else {
            throw CourseValidationError.unsupportedVersion(version)
        }
        try Self.validateText(title, name: "course title", maximum: Self.maximumTitleLength, required: true)
        try Self.validateText(summary, name: "course summary", maximum: Self.maximumSummaryLength, required: false)
        try Self.validateText(attribution ?? "", name: "attribution", maximum: Self.maximumAttributionLength,
                              required: false)
        if let language {
            guard !language.isEmpty, language.count <= 35,
                  language.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
                throw CourseValidationError.invalidText("The course language must be a language tag such as \"ja\".")
            }
        }
        guard units.count <= Self.maximumUnits else {
            throw CourseValidationError.tooLarge("A course can have at most \(Self.maximumUnits) units.")
        }
        guard lessons.count <= Self.maximumLessons else {
            throw CourseValidationError.tooLarge("A course can have at most \(Self.maximumLessons) lessons.")
        }
        var unitIDs: Set<UUID> = []
        var itemIDs: Set<UUID> = []
        for unit in units {
            guard unitIDs.insert(unit.id).inserted else { throw CourseValidationError.duplicateUnit(unit.id) }
            try Self.validateText(unit.title, name: "unit title", maximum: Self.maximumTitleLength, required: false)
            for lesson in unit.lessons {
                for id in [lesson.itemID] + lesson.practiceItemIDs {
                    guard itemIDs.insert(id).inserted else { throw CourseValidationError.duplicateItem(id) }
                }
                guard itemIDs.count <= Self.maximumItems else {
                    throw CourseValidationError.tooLarge("A course can reference at most \(Self.maximumItems) items.")
                }
            }
        }
    }

    /// Every referenced item: each lesson followed by the practice it introduces.
    var orderedItemIDs: [(itemID: UUID, lessonItemID: UUID)] {
        lessons.flatMap { lesson in
            [(lesson.itemID, lesson.itemID)] + lesson.practiceItemIDs.map { ($0, lesson.itemID) }
        }
    }

    private static func validateText(_ value: String, name: String, maximum: Int, required: Bool) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if required, trimmed.isEmpty {
            throw CourseValidationError.invalidText("Enter a \(name).")
        }
        guard value.count <= maximum else {
            throw CourseValidationError.tooLarge("The \(name) can be at most \(maximum) characters.")
        }
        guard !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && $0 != "\n" }) else {
            throw CourseValidationError.invalidText("The \(name) contains unsupported control characters.")
        }
    }
}

/// The synchronized course resource: one definition per deck.
public struct CourseRecord: Codable, Equatable, Sendable, Identifiable {
    public let deckID: UUID
    public let definition: CourseDefinition

    public var id: String { deckID.uuidString }

    public init(deckID: UUID, definition: CourseDefinition) {
        self.deckID = deckID
        self.definition = definition
    }
}
