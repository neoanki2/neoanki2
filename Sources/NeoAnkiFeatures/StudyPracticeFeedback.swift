import Foundation
import NeoAnkiApplication
import NeoAnkiCore

/// The short confirmation Study shows after a grade changes a practice track:
/// a clean attempt counted, a stage unlocked (and when it can enter), or a
/// pause and recovery. See `docs/proposals/practice-progression-ux.md`.
public struct StudyPracticeFeedback: Equatable, Sendable, Identifiable {
    /// The review this message describes; Undo of that review retires it.
    public let reviewLogID: UUID
    public let message: String

    public var id: UUID { reviewLogID }

    public init(reviewLogID: UUID, message: String) {
        self.reviewLogID = reviewLogID
        self.message = message
    }

    /// The one message for a grade's changes, or nil when nothing a learner
    /// needs to know changed (for example Hard with no streak to report).
    ///
    /// - Parameters:
    ///   - track: the track after the grade.
    ///   - progressionName: the Progression list's name, such as "Tempos".
    ///   - admission: the scheduler's reason for the newest unlocked stage.
    ///   - limit: the setup's **New cards from one item** setting.
    public static func message(
        for changes: [PracticeProgressionChange],
        track: PracticeTrack,
        progressionName: String,
        admission: PracticeAdmissionReason?,
        limit: ItemIntroductionLimit = .onePerStudyDay
    ) -> String? {
        func label(_ index: Int) -> String {
            track.stages.first { $0.index == index }?.label ?? "Stage \(index + 1)"
        }
        func prefixed(_ parts: String...) -> String {
            ([track.label] + parts).filter { !$0.isEmpty }.joined(separator: " · ")
        }
        func list(_ stages: [Int]) -> String { joined(stages.map(label)) }
        let trackName = track.label.isEmpty ? "Progression" : "\(track.label) progression"

        for change in changes {
            if case let .resumed(unlocked) = change {
                let resumed = "\(trackName) resumed."
                return unlocked.isEmpty ? resumed : "\(resumed) \(list(unlocked)) unlocked."
            }
        }
        for change in changes {
            if case let .paused(stage) = change {
                return "\(trackName) paused. Play \(label(stage)) cleanly \(times(PracticeProgression.cleanAttemptsToRecover)) in a row to resume."
            }
        }
        let unlocked = changes.compactMap { change -> Int? in
            if case let .unlocked(stage) = change { return stage }
            return nil
        }
        if !unlocked.isEmpty {
            let availability = admission.flatMap { availabilitySentence($0, limit: limit) }.map { " " + $0 } ?? ""
            if track.isComplete {
                let name = progressionName.trimmingCharacters(in: .whitespacesAndNewlines)
                return prefixed("All \(name.isEmpty ? "stages" : name) unlocked") + (availability.isEmpty ? "" : "." + availability)
            }
            return prefixed("\(list(unlocked.sorted())) unlocked.") + availability
        }
        for change in changes {
            if case let .pendingRecovery(stage, recovering) = change {
                return "\(label(stage)) is ready to unlock after recovery at \(list(recovering))."
            }
        }
        for change in changes {
            if case let .cleanAttempt(stage, count, required) = change {
                return prefixed(label(stage), "\(count) of \(required) clean performances")
            }
        }
        return nil
    }

    /// When an unlocked stage can enter Study, from the scheduler's reason.
    /// A one-per-day setup is held by the shared family rule, which the
    /// scheduler reports as `other`; it enters on a later study day. Other
    /// reasons (suspended, locked, already introduced) get no sentence.
    public static func availabilitySentence(_ reason: PracticeAdmissionReason,
                                            limit: ItemIntroductionLimit = .onePerStudyDay) -> String? {
        switch reason {
        case .availableNow: "Available this session."
        case .otherVariationsFirst: "Available after the other variations start."
        case .itemAllowanceUsed: "Available next study day."
        case .deckLimit: "Available when the deck has a new-card slot."
        case .other where limit == .onePerStudyDay: "Available next study day."
        case .other, .locked, .notNew: nil
        }
    }

    private static func times(_ count: Int) -> String {
        switch count {
        case 1: "once"
        case 2: "twice"
        default: "\(count) times"
        }
    }

    private static func joined(_ labels: [String]) -> String {
        switch labels.count {
        case 0: ""
        case 1: labels[0]
        case 2: "\(labels[0]) and \(labels[1])"
        default: labels.dropLast().joined(separator: ", ") + ", and " + labels.last!
        }
    }
}
