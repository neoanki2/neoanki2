import Foundation
import NeoAnkiCore

public enum StudyPreferences {
    public static let usesPassFailGrades = "usesPassFailGrades"
    /// Reviews pulled forward that buy one Infinite Study new card on this
    /// device. Each spend records its price, so devices may differ.
    public static let infiniteStudySlotPriceKey = "infiniteStudySlotPrice"

    public static func infiniteStudySlotPrice(in defaults: UserDefaults = .standard) -> Int {
        let stored = defaults.integer(forKey: infiniteStudySlotPriceKey)
        return InfiniteStudy.slotPriceRange.contains(stored) ? stored : InfiniteStudy.defaultSlotsPerIntroduction
    }
}

public struct StudyGradeChoice: Equatable, Sendable {
    public let title: String
    public let rating: ReviewRating
    public let shortcutLabel: String
    public let guidance: String

    public init(
        title: String,
        rating: ReviewRating,
        shortcutLabel: String,
        guidance: String
    ) {
        self.title = title
        self.rating = rating
        self.shortcutLabel = shortcutLabel
        self.guidance = guidance
    }

    public var titleWithShortcut: String {
        "\(title) (\(shortcutLabel))"
    }

    public var accessibilityLabel: String {
        "\(title), \(guidance)"
    }
}

public enum StudyGradingMode: Equatable, Sendable {
    case standard
    case passFail

    public init(usesPassFailGrades: Bool) {
        self = usesPassFailGrades ? .passFail : .standard
    }

    public var choices: [StudyGradeChoice] {
        switch self {
        case .standard:
            [
                StudyGradeChoice(
                    title: "Again",
                    rating: .again,
                    shortcutLabel: "1",
                    guidance: "Didn't remember — repeat this card later in this session"
                ),
                StudyGradeChoice(
                    title: "Hard",
                    rating: .hard,
                    shortcutLabel: "2",
                    guidance: "Remembered with difficulty — may return later today"
                ),
                StudyGradeChoice(
                    title: "Good",
                    rating: .good,
                    shortcutLabel: "3",
                    guidance: "Remembered correctly"
                ),
                StudyGradeChoice(
                    title: "Easy",
                    rating: .easy,
                    shortcutLabel: "4",
                    guidance: "Too easy — wait longer before the next review"
                ),
            ]
        case .passFail:
            [
                StudyGradeChoice(
                    title: "Fail",
                    rating: .again,
                    shortcutLabel: "1",
                    guidance: "Didn't remember — schedules as Again"
                ),
                StudyGradeChoice(
                    title: "Pass",
                    rating: .good,
                    shortcutLabel: "2",
                    guidance: "Remembered correctly — schedules as Good"
                ),
            ]
        }
    }

    /// The choices for one card. A Card Setup with a Progression list grades
    /// a performance, not a recall, so its hints describe how the attempt went;
    /// Good uses the author's description of a clean attempt when there is one.
    public func choices(for template: Template?) -> [StudyGradeChoice] {
        guard let progression = template?.cardCreation?.progression else { return choices }
        return choices.map { choice in
            StudyGradeChoice(title: choice.title, rating: choice.rating, shortcutLabel: choice.shortcutLabel,
                             guidance: Self.practiceGuidance(for: choice.rating, progression: progression,
                                                             passFail: self == .passFail))
        }
    }

    public static let defaultCleanAttempt = "Clean at the shown target"

    public static func practiceGuidance(
        for rating: ReviewRating, progression: PracticeProgressionSettings, passFail: Bool = false
    ) -> String {
        let hint: String
        switch rating {
        case .again: hint = "Broke down"
        case .hard: hint = "Played with mistakes"
        case .good:
            let authored = progression.cleanAttempt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            hint = authored.isEmpty ? defaultCleanAttempt : authored
        case .easy: hint = "Clean with control to try the next step"
        }
        guard passFail else { return hint }
        return rating == .again ? "\(hint) — schedules as Again" : "\(hint) — schedules as Good"
    }

    public func title(for rating: ReviewRating) -> String {
        choices.first(where: { $0.rating == rating })?.title ?? Self.standardTitle(for: rating)
    }

    private static func standardTitle(for rating: ReviewRating) -> String {
        switch rating {
        case .again: "Again"
        case .hard: "Hard"
        case .good: "Good"
        case .easy: "Easy"
        }
    }
}
