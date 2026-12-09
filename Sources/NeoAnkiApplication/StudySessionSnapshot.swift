import Foundation
import NeoAnkiCore

/// A study scope in a stable, versioned encoding. `DeckScope` itself is not a
/// persistence contract.
public enum StudySessionStoredScope: Codable, Equatable, Sendable {
    case allDecks
    case unassigned
    case deck(UUID, includeDescendants: Bool)

    public init(_ scope: DeckScope) {
        switch scope {
        case .allDecks: self = .allDecks
        case .unassigned: self = .unassigned
        case let .deck(id, includeDescendants): self = .deck(id, includeDescendants: includeDescendants)
        }
    }

    public var scope: DeckScope {
        switch self {
        case .allDecks: .allDecks
        case .unassigned: .unassigned
        case let .deck(id, includeDescendants): .deck(id, includeDescendants: includeDescendants)
        }
    }
}

/// Device-local resume state for one ordinary study session (ADR 0006).
///
/// It stores identities and session bookkeeping only. Card content, memory, and
/// eligibility are re-read from the library on restore, so the snapshot can
/// never resurrect an old copy of synchronized data.
public struct StudySessionSnapshot: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    /// Remaining cards beyond this bound come back in the library's due order.
    public static let maximumRemainingEntries = 1_000
    /// A hard ceiling in addition to the study-day rule, for clock changes.
    public static let maximumAge: TimeInterval = 24 * 60 * 60

    public struct Entry: Codable, Equatable, Hashable, Sendable {
        public let cardID: UUID
        public let itemID: UUID

        public init(cardID: UUID, itemID: UUID) {
            self.cardID = cardID
            self.itemID = itemID
        }
    }

    public enum Validity: Equatable, Sendable {
        case valid
        case unsupportedVersion
        case otherLibrary
        case otherStudyDay
        case expired
    }

    public var version: Int
    public var libraryID: UUID
    public var scope: StudySessionStoredScope
    public var title: String
    public var startedAt: Date
    public var savedAt: Date
    /// Cards still to be shown in the current pass, in session order.
    public var remaining: [Entry]
    /// Failed cards waiting for the session's repeat round.
    public var repairs: [Entry]
    public var undoStack: [StudyGradeUndo]
    public var reviewedCount: Int
    public var completedSubmissionCount: Int
    public var reviewedCardIDs: [UUID]
    public var reviewedItemIDs: [UUID]

    public init(
        libraryID: UUID, scope: DeckScope, title: String, startedAt: Date, savedAt: Date,
        remaining: [Entry], repairs: [Entry], undoStack: [StudyGradeUndo], reviewedCount: Int,
        completedSubmissionCount: Int, reviewedCardIDs: [UUID], reviewedItemIDs: [UUID]
    ) {
        version = Self.currentVersion
        self.libraryID = libraryID
        self.scope = StudySessionStoredScope(scope)
        self.title = title
        self.startedAt = startedAt
        self.savedAt = savedAt
        self.remaining = remaining
        self.repairs = repairs
        self.undoStack = undoStack
        self.reviewedCount = reviewedCount
        self.completedSubmissionCount = completedSubmissionCount
        self.reviewedCardIDs = reviewedCardIDs
        self.reviewedItemIDs = reviewedItemIDs
    }

    /// Cheap checks that need no card reads. Card-level validation happens
    /// in `StudySessionState.restore`.
    public func validity(
        libraryID: UUID, now: Date, rolloverMinutes: Int, calendar: Calendar = .autoupdatingCurrent
    ) -> Validity {
        guard version == Self.currentVersion else { return .unsupportedVersion }
        guard self.libraryID == libraryID else { return .otherLibrary }
        let age = now.timeIntervalSince(savedAt)
        guard age <= Self.maximumAge, age >= -5 * 60 else { return .expired }
        guard StudyDay.key(for: savedAt, rolloverMinutes: rolloverMinutes, calendar: calendar)
            == StudyDay.key(for: now, rolloverMinutes: rolloverMinutes, calendar: calendar)
        else { return .otherStudyDay }
        return .valid
    }

    /// Cards whose live state must be read individually because the current
    /// due query may not return them: graded cards that can be undone, and
    /// failed cards waiting for their in-session repeat.
    public func entriesRequiringHydration(dueCardIDs: Set<UUID>) -> [Entry] {
        let reviewed = Set(reviewedCardIDs)
        var seen = Set<UUID>()
        var result: [Entry] = []
        let undoEntries = undoStack.map { Entry(cardID: $0.reviewedCardID, itemID: $0.reviewedItemID) }
        for entry in undoEntries + repairs + remaining.filter({ reviewed.contains($0.cardID) })
        where !dueCardIDs.contains(entry.cardID) && seen.insert(entry.cardID).inserted {
            result.append(entry)
        }
        return result
    }

    /// Estimate for a resume offer before the cards are revalidated.
    public var remainingEstimate: Int { Set(remaining.map(\.cardID)).count + repairs.count }
}

extension MemoryState {
    /// Equality across storage round trips, which may round dates and doubles.
    func matchesPersisted(_ other: MemoryState) -> Bool {
        func close(_ lhs: Date?, _ rhs: Date?) -> Bool {
            switch (lhs, rhs) {
            case (nil, nil): true
            case let (lhs?, rhs?): abs(lhs.timeIntervalSince(rhs)) < 1
            default: false
            }
        }
        return phase == other.phase && reps == other.reps && lapses == other.lapses
            && stepIndex == other.stepIndex && abs(stability - other.stability) < 1e-6
            && abs(difficulty - other.difficulty) < 1e-6 && close(due, other.due)
            && close(lastReview, other.lastReview)
    }
}

/// The learner's unfinished response to the current card.
public struct StudySessionDraft: Codable, Equatable, Sendable {
    public enum Evaluation: String, Codable, Sendable {
        case correct, incorrect, unavailable
    }

    public var cardID: UUID
    public var typedAnswer: String
    public var exerciseTargets: [Int: String]
    public var selectedChoice: String?
    public var arrangedItems: [String]
    public var isAnswerRevealed: Bool
    public var evaluation: Evaluation?
    public var isEvaluationOverridden: Bool

    public init(cardID: UUID, typedAnswer: String = "", exerciseTargets: [Int: String] = [:],
                selectedChoice: String? = nil, arrangedItems: [String] = [], isAnswerRevealed: Bool = false,
                evaluation: Evaluation? = nil, isEvaluationOverridden: Bool = false) {
        self.cardID = cardID
        self.typedAnswer = typedAnswer
        self.exerciseTargets = exerciseTargets
        self.selectedChoice = selectedChoice
        self.arrangedItems = arrangedItems
        self.isAnswerRevealed = isAnswerRevealed
        self.evaluation = evaluation
        self.isEvaluationOverridden = isEvaluationOverridden
    }
}

public extension StudySessionDraft.Evaluation {
    init(_ evaluation: AnswerEvaluation) {
        switch evaluation {
        case .correct: self = .correct
        case .incorrect: self = .incorrect
        case .unavailable: self = .unavailable
        }
    }

    var answerEvaluation: AnswerEvaluation {
        switch self {
        case .correct: .correct
        case .incorrect: .incorrect
        case .unavailable: .unavailable
        }
    }
}

/// One resumable session per library on this device. Files are written
/// atomically and never synchronized; a failed write only loses the ability
/// to resume, never study data, because reviews are committed separately.
public final class StudySessionSnapshotStore: @unchecked Sendable {
    public let directory: URL
    private let lock = NSLock()
    private var sessionURL: URL { directory.appendingPathComponent("session.json") }
    private var draftURL: URL { directory.appendingPathComponent("draft.json") }

    public init(directory: URL) {
        self.directory = directory
    }

    public func load() -> StudySessionSnapshot? { read(StudySessionSnapshot.self, from: sessionURL) }
    public func loadDraft() -> StudySessionDraft? { read(StudySessionDraft.self, from: draftURL) }

    public func save(_ snapshot: StudySessionSnapshot) { write(snapshot, to: sessionURL) }

    public func saveDraft(_ draft: StudySessionDraft?) {
        if let draft { write(draft, to: draftURL) } else { remove(draftURL) }
    }

    public func clear() {
        remove(sessionURL)
        remove(draftURL)
    }

    private func read<Value: Decodable>(_ type: Value.Type, from url: URL) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func write<Value: Encodable>(_ value: Value, to url: URL) {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private func remove(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: url)
    }
}

/// Libraries that can keep a device-local study-session snapshot beside their data.
public protocol LibraryStudySessionRecovering: Sendable {
    func studySessionSnapshotStore() async -> StudySessionSnapshotStore?
}

extension SQLiteLibraryRepository: LibraryStudySessionRecovering {
    /// `StudySessions/` in the library's private directory, beside its other
    /// device-local state (`.neoanki-api/`).
    public func studySessionSnapshotStore() async -> StudySessionSnapshotStore? {
        let libraryDirectory = await store.localAPITransferStateURL()
            .deletingLastPathComponent().deletingLastPathComponent()
        return StudySessionSnapshotStore(
            directory: libraryDirectory.appendingPathComponent("StudySessions", isDirectory: true)
        )
    }
}
