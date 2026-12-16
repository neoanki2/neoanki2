import Foundation
import NeoAnkiApplication
import NeoAnkiCore

/// "Review the ladder": an item's progression tracks, each stage with a text
/// state so the display works without color. See
/// `docs/proposals/practice-progression-ux.md`.
public struct StudyPracticeLadder: Equatable, Sendable {
    public struct Stage: Equatable, Sendable, Identifiable {
        public let id: Int
        public let label: String
        public let state: String
    }

    public struct Track: Equatable, Sendable, Identifiable {
        public let id: PracticeTrack.ID
        public let label: String
        /// The current stage and its state, or the completion line, for a
        /// collapsed track.
        public let summary: String
        public let stages: [Stage]
        /// "All Tempos unlocked" once every stage is unlocked.
        public let completion: String?
    }

    public struct Setup: Equatable, Sendable, Identifiable {
        public let id: UUID
        public let name: String
        public let tracks: [Track]
    }

    public let setups: [Setup]

    public var isEmpty: Bool { setups.allSatisfy(\.tracks.isEmpty) }
    public var trackCount: Int { setups.reduce(0) { $0 + $1.tracks.count } }
    /// Few tracks read best expanded; a large grid starts collapsed.
    public var expandsTracksInitially: Bool { trackCount <= 2 }

    /// - Parameters:
    ///   - dueDates: next review of each card that has been graded.
    ///   - availableNow: unlocked, ungraded cards the scheduler admits now.
    public init(states: [PracticeSetupState], itemType: ItemType, dueDates: [UUID: Date],
                availableNow: Set<UUID>, now: Date = .now, calendar: Calendar = .current,
                locale: Locale = .current) {
        setups = states.filter(\.hasProgression).compactMap { state in
            guard let template = itemType.templates.first(where: { $0.id == state.templateID }) else { return nil }
            let listName = template.cardCreation?.progression.flatMap { progression in
                itemType.lists.first { $0.id == progression.listID }?.name
            }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let tracks = state.tracks.map { track in
                Self.track(track, setupName: template.name, listName: listName, dueDates: dueDates,
                           availableNow: availableNow, now: now, calendar: calendar, locale: locale)
            }
            return Setup(id: template.id, name: template.name, tracks: tracks)
        }
    }

    static func track(_ track: PracticeTrack, setupName: String, listName: String, dueDates: [UUID: Date],
                      availableNow: Set<UUID>, now: Date, calendar: Calendar, locale: Locale) -> Track {
        func label(_ index: Int) -> String {
            track.stages.first { $0.index == index }?.label ?? "Stage \(index + 1)"
        }
        let stages = track.stages.map { stage -> Stage in
            let state: String
            switch stage.status {
            case .available where stage.isIntroduced:
                let next = stage.cardIDs.compactMap { dueDates[$0] }.min()
                state = next.map { "In rotation · next review \(Self.reviewDay($0, now: now, calendar: calendar, locale: locale))" }
                    ?? "In rotation"
            case .available:
                state = stage.cardIDs.contains(where: availableNow.contains)
                    ? "Unlocked · available now" : "Unlocked · waiting for a slot"
            case let .qualifyAt(index):
                state = "Locked · qualify at \(label(index))"
            case let .pendingRecovery(stages):
                state = "Locked · pending recovery at \(stages.map(label).joined(separator: ", "))"
            case .earlierStageLocked:
                state = "Locked"
            }
            return Stage(id: stage.index, label: stage.label ?? "Stage \(stage.index + 1)", state: state)
        }
        let completion = track.isComplete && track.stages.count > 1
            ? "All \(listName.isEmpty ? "stages" : listName) unlocked" : nil
        let current = track.currentStage.flatMap { current in stages.first { $0.id == current.index } }
        let summary: String
        if let completion {
            summary = completion
        } else if let current {
            summary = "\(current.label) · \(current.state)"
        } else {
            summary = stages.first.map { "\($0.label) · \($0.state)" } ?? ""
        }
        return Track(id: track.id, label: track.label.isEmpty ? setupName : track.label, summary: summary,
                     stages: stages, completion: completion)
    }

    /// "today", "tomorrow", a weekday within the week ahead, then a date.
    static func reviewDay(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        if date <= now { return "now" }
        if calendar.isDate(date, inSameDayAs: now) { return "today" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: date)).day ?? 0
        if days == 1 { return "tomorrow" }
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        style = days < 7 ? style.weekday(.wide) : style.month(.abbreviated).day()
        return date.formatted(style)
    }
}

/// Reads one item's ladder: progression state, next reviews, and which
/// unlocked stages the scheduler admits now. Nil when the library has no
/// practice progression or the item none to show.
public enum StudyPracticeLadderLoader {
    public static func load(itemID: UUID, itemType: ItemType, library: any Sendable,
                            now: Date = .now) async throws -> StudyPracticeLadder? {
        guard let reader = library as? any LibraryPracticeProgressionReading else { return nil }
        let states = try await reader.practiceSetupStates(itemID: itemID).filter(\.hasProgression)
        guard !states.isEmpty else { return nil }
        var dueDates: [UUID: Date] = [:]
        if let snapshots = library as? any LibraryStudyItemSnapshotReading,
           let snapshot = try await snapshots.studyItemSnapshot(id: itemID) {
            for card in snapshot.cards where card.memory.phase != .new && !card.isSuspended {
                dueDates[card.id] = card.memory.due
            }
        }
        // One batched scheduler read for every unlocked stage that has not started.
        let candidates = states.flatMap(\.tracks).flatMap(\.stages)
            .filter { $0.status == .available && !$0.isIntroduced }.flatMap(\.cardIDs)
        let reasons = try await reader.practiceAdmission(cardIDs: candidates, scope: .allDecks, asOf: now)
        let availableNow = Set(reasons.filter { $0.value == .availableNow }.keys)
        let ladder = StudyPracticeLadder(states: states, itemType: itemType, dueDates: dueDates,
                                         availableNow: availableNow, now: now)
        return ladder.isEmpty ? nil : ladder
    }
}
