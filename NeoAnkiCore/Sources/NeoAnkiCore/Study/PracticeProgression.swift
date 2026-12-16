import Foundation

/// Ordered practice stages within a Card Setup: which stage cards are locked,
/// which are pending recovery, and the order in which unlocked new cards are
/// introduced.
///
/// State is derived by replaying an item's valid reviews (unreverted, since
/// each card's scheduling origin) in review order. Nothing about an unlock is
/// stored separately, so undo, sync, and repair converge on the same result
/// from the same merged reviews. A stage whose cards have their own valid
/// reviews always stays unlocked, so history is never stranded behind a lock.
///
/// Rules (see `docs/proposals/practice-progression.md`):
/// - A track is one item and Card Setup with one combination of the variation
///   rows that advance separately. Lists marked as sharing progress fold into
///   one track, so a stage can hold several cards.
/// - The first eligible stage of every track is available from the start.
/// - A stage qualifies its successor with **Easy**, or with
///   `cleanAttemptsToQualify` clean attempts (Good or Easy) in a row across its
///   cards. Hard or Again resets the streak. Days do not matter.
/// - Again on a card puts it in recovery until it has
///   `cleanAttemptsToRecover` clean attempts in a row. While any card of a
///   stage at or below a stage is recovering, that stage cannot unlock its
///   successor. Qualification earned meanwhile stays pending.
public enum PracticeProgression {
    public static let cleanAttemptsToQualify = 2
    public static let cleanAttemptsToRecover = 2

    public struct Review: Equatable, Sendable {
        public let id: UUID
        public let reviewedAt: Date
        /// Durable append order; breaks timestamp ties.
        public let sequence: Int64?
        public let rating: ReviewRating

        public init(id: UUID, reviewedAt: Date, sequence: Int64? = nil, rating: ReviewRating) {
            self.id = id
            self.reviewedAt = reviewedAt
            self.sequence = sequence
            self.rating = rating
        }
    }

    public struct CardInput: Equatable, Sendable {
        public let id: UUID
        public let rowSelections: [CardRowSelection]
        /// Valid reviews only (unreverted, since the scheduling origin), any order.
        public let reviews: [Review]

        public init(id: UUID, rowSelections: [CardRowSelection], reviews: [Review] = []) {
            self.id = id
            self.rowSelections = rowSelections
            self.reviews = reviews
        }
    }

    /// Whether a Card Setup needs progression state or a practice allowance.
    public static func applies(to template: Template) -> Bool {
        guard let creation = template.cardCreation else { return false }
        return creation.progression != nil || creation.introductionLimit.isPracticeAllowance
    }

    /// Evaluates one item's cards for one Card Setup. Cards from other setups
    /// are ignored.
    public static func evaluate(
        template: Template,
        type: ItemType,
        item: Item,
        cards: [CardInput]
    ) -> PracticeSetupState {
        let creation = template.cardCreation ?? CardCreation()
        let progression = creation.progression
        let lists = Dictionary(uniqueKeysWithValues: type.lists.map { ($0.id, $0) })
        let rowOrder: [UUID: [UUID: Int]] = Dictionary(uniqueKeysWithValues: creation.listIDs.compactMap { id in
            lists[id].map { list in
                (id, Dictionary(list.rows(in: item).enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first }))
            }
        })
        let shared = Set(progression?.sharedProgressListIDs ?? [])
        let separateLists = creation.variationListIDs.filter { !shared.contains($0) }
        let variationLists = creation.variationListIDs

        func row(_ card: CardInput, _ listID: UUID) -> UUID? {
            card.rowSelections.first { $0.listID == listID }?.rowID
        }
        func label(_ listID: UUID, _ rowID: UUID?) -> String? {
            guard let rowID, let list = lists[listID],
                  let row = list.rows(in: item).first(where: { $0.id == rowID }) else { return nil }
            return rowLabel(row, in: list)
        }
        func variationOrder(_ card: CardInput) -> [Int] {
            variationLists.map { id in row(card, id).flatMap { rowOrder[id]?[$0] } ?? Int.max }
        }

        // Group cards into tracks by their separately advancing variation rows.
        var trackKeys: [String] = []
        var trackCards: [String: [CardInput]] = [:]
        for card in cards {
            let key = separateLists.map { "\($0.uuidString):\(row(card, $0)?.uuidString ?? "-")" }.joined(separator: "|")
            if trackCards[key] == nil { trackKeys.append(key) }
            trackCards[key, default: []].append(card)
        }
        trackKeys.sort { left, right in
            let l = trackCards[left]!.map(variationOrder).min { $0.lexicographicallyPrecedes($1) } ?? []
            let r = trackCards[right]!.map(variationOrder).min { $0.lexicographicallyPrecedes($1) } ?? []
            return l == r ? left < right : l.lexicographicallyPrecedes(r)
        }

        var tracks: [PracticeTrack] = []
        var cardStates: [UUID: PracticeCardState] = [:]
        var unlockedCandidates: [(card: CardInput, tier: Int, unlock: (Date, Int), trackIndex: Int, stage: Int)] = []
        var unlockCounter = 0

        for key in trackKeys {
            let members = trackCards[key]!
            let trackIndex = tracks.count
            let trackID = PracticeTrack.ID(itemID: item.id, templateID: template.id, key: key)
            // Stages are the distinct progression rows present, in authored order.
            var stageRows: [UUID?] = []
            if let progression {
                stageRows = Array(Set(members.map { row($0, progression.listID) }))
                stageRows.sort { left, right in
                    let l = left.flatMap { rowOrder[progression.listID]?[$0] } ?? Int.max
                    let r = right.flatMap { rowOrder[progression.listID]?[$0] } ?? Int.max
                    return l == r ? (left?.uuidString ?? "") < (right?.uuidString ?? "") : l < r
                }
            } else {
                stageRows = [nil]
            }
            let stageOfCard: [UUID: Int] = Dictionary(uniqueKeysWithValues: members.map { card in
                (card.id, progression.map { p in stageRows.firstIndex(of: row(card, p.listID)) ?? 0 } ?? 0)
            })
            var stages = stageRows.indices.map { _ in StageReplay() }
            if !stages.isEmpty { stages[0].unlockedAt = .distantPast }
            // History is never stranded: a stage with its own reviews is unlocked.
            for card in members {
                guard let first = card.reviews.map(\.reviewedAt).min(), let stage = stageOfCard[card.id] else { continue }
                if stages[stage].unlockedAt == nil || first < stages[stage].unlockedAt! {
                    if stage > 0 { stages[stage].unlockedAt = first }
                }
            }
            for index in stages.indices where index > 0 && stages[index].unlockedAt != nil {
                unlockCounter += 1
                stages[index].unlockOrder = unlockCounter
            }

            var recovering: [UUID: Int] = [:]
            let events = members.flatMap { card in card.reviews.map { (card: card.id, review: $0) } }.sorted {
                if $0.review.reviewedAt != $1.review.reviewedAt { return $0.review.reviewedAt < $1.review.reviewedAt }
                if ($0.review.sequence ?? 0) != ($1.review.sequence ?? 0) { return ($0.review.sequence ?? 0) < ($1.review.sequence ?? 0) }
                return $0.review.id.uuidString < $1.review.id.uuidString
            }
            func propagate(at time: Date) {
                for index in stages.indices.dropLast() {
                    let next = index + 1
                    guard stages[index].unlockedAt != nil, stages[index].qualified, stages[next].unlockedAt == nil else { continue }
                    let blocked = members.contains { card in
                        recovering[card.id] != nil && (stageOfCard[card.id] ?? 0) <= index
                    }
                    guard !blocked else { continue }
                    unlockCounter += 1
                    stages[next].unlockedAt = time
                    stages[next].unlockOrder = unlockCounter
                }
            }
            for event in events {
                let stage = stageOfCard[event.card] ?? 0
                switch event.review.rating {
                case .again:
                    recovering[event.card] = 0
                    stages[stage].streak = 0
                case .hard:
                    if recovering[event.card] != nil { recovering[event.card] = 0 }
                    stages[stage].streak = 0
                case .good, .easy:
                    if let count = recovering[event.card] {
                        recovering[event.card] = count + 1 >= cleanAttemptsToRecover ? nil : count + 1
                    }
                    stages[stage].streak += 1
                    if event.review.rating == .easy || stages[stage].streak >= cleanAttemptsToQualify {
                        stages[stage].qualified = true
                    }
                }
                propagate(at: event.review.reviewedAt)
            }

            let separateLabels = separateLists.compactMap { id in label(id, members.first.flatMap { row($0, id) }) }
            var trackStages: [PracticeStage] = []
            for index in stages.indices {
                let stageCards = members.filter { stageOfCard[$0.id] == index }.sorted {
                    variationOrder($0).lexicographicallyPrecedes(variationOrder($1))
                }
                let status: PracticeStage.Status
                if stages[index].unlockedAt != nil {
                    status = .available
                } else if stages[index - 1].unlockedAt != nil {
                    let lapsed = Set(members.compactMap { card -> Int? in
                        recovering[card.id] != nil && (stageOfCard[card.id] ?? 0) < index ? stageOfCard[card.id] : nil
                    }).sorted()
                    status = stages[index - 1].qualified && !lapsed.isEmpty
                        ? .pendingRecovery(stages: lapsed)
                        : .qualifyAt(stage: index - 1)
                } else {
                    status = .earlierStageLocked
                }
                let recoveringCards = stageCards.compactMap { card in
                    recovering[card.id].map { PracticeStage.Recovery(cardID: card.id, cleanAttempts: $0) }
                }
                trackStages.append(PracticeStage(
                    index: index,
                    rowID: stageRows[index],
                    label: progression.flatMap { label($0.listID, stageRows[index]) },
                    cardIDs: stageCards.map(\.id),
                    status: status,
                    cleanAttempts: min(stages[index].streak, cleanAttemptsToQualify),
                    hasQualified: stages[index].qualified,
                    recovering: recoveringCards,
                    isIntroduced: stageCards.contains { !$0.reviews.isEmpty }
                ))
                for card in stageCards {
                    let unlocked = stages[index].unlockedAt != nil
                    cardStates[card.id] = PracticeCardState(
                        cardID: card.id,
                        trackID: trackID,
                        stageIndex: index,
                        isLocked: !unlocked,
                        introductionRank: Int.max,
                        variationLabel: variationLists.filter(shared.contains).compactMap { label($0, row(card, $0)) }
                            .joined(separator: " · ")
                    )
                    if unlocked {
                        unlockedCandidates.append((card, index == 0 ? 0 : 1,
                                                   (stages[index].unlockedAt ?? .distantPast, stages[index].unlockOrder ?? 0),
                                                   trackIndex, index))
                    }
                }
            }
            tracks.append(PracticeTrack(id: trackID, label: separateLabels.joined(separator: " · "), stages: trackStages))
        }

        // Variations first: every track's first stage, in authored variation
        // order, then earned stages in the order they unlocked.
        let ordered = unlockedCandidates.sorted { left, right in
            if left.tier != right.tier { return left.tier < right.tier }
            if left.tier == 1, left.unlock != right.unlock {
                return left.unlock.0 == right.unlock.0 ? left.unlock.1 < right.unlock.1 : left.unlock.0 < right.unlock.0
            }
            let l = variationOrder(left.card), r = variationOrder(right.card)
            if l != r { return l.lexicographicallyPrecedes(r) }
            if left.stage != right.stage { return left.stage < right.stage }
            return left.card.id.uuidString < right.card.id.uuidString
        }
        for (rank, entry) in ordered.enumerated() {
            cardStates[entry.card.id]?.introductionRank = rank
        }
        return PracticeSetupState(itemID: item.id, templateID: template.id,
                                  hasProgression: progression != nil, tracks: tracks, cards: cardStates)
    }

    /// The state an author sees before saving: every generated card of
    /// `item` for `template`, without reviews.
    public static func preview(template: Template, type: ItemType, item: Item) -> PracticeSetupState {
        var single = type
        single.templates = [template]
        let cards = CardGenerator.cards(for: item, type: single, deterministicIDs: true)
            .map { CardInput(id: $0.id, rowSelections: $0.rowSelections) }
        return evaluate(template: template, type: type, item: item, cards: cards)
    }

    /// A short display label for a list row: its first non-empty value. A
    /// number is followed by its column name, so a BPM row reads "63 BPM".
    public static func rowLabel(_ row: ItemListRow, in list: ItemList) -> String {
        for value in row.values {
            let text = ItemDisplay.plainText(from: value.value).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if case .number = value.value, let column = list.columns.first(where: { $0.id == value.fieldID }) {
                return "\(text) \(column.name)"
            }
            return text
        }
        let index = list.sharedRows?.firstIndex { $0.id == row.id }
        return "\(list.name) row \((index ?? 0) + 1)"
    }

    private struct StageReplay {
        var unlockedAt: Date?
        var unlockOrder: Int?
        var qualified = false
        var streak = 0
    }
}

public struct PracticeSetupState: Equatable, Sendable {
    public let itemID: UUID
    public let templateID: UUID
    public let hasProgression: Bool
    public let tracks: [PracticeTrack]
    public let cards: [UUID: PracticeCardState]

    public var cardCount: Int { cards.count }
    public var availableCount: Int { cards.values.filter { !$0.isLocked }.count }
    public var lockedCount: Int { cards.values.filter(\.isLocked).count }

    public func track(containing cardID: UUID) -> PracticeTrack? {
        guard let id = cards[cardID]?.trackID else { return nil }
        return tracks.first { $0.id == id }
    }
}

public struct PracticeTrack: Equatable, Sendable, Identifiable {
    public struct ID: Hashable, Sendable {
        public let itemID: UUID
        public let templateID: UUID
        /// Separately advancing variation rows; empty when every row shares progress.
        public let key: String
    }

    public let id: ID
    /// Separately advancing variation rows, such as "C major · Right hand".
    public let label: String
    public let stages: [PracticeStage]

    public var isComplete: Bool { stages.allSatisfy { $0.status == .available } }
    /// The highest available stage.
    public var currentStage: PracticeStage? { stages.last { $0.status == .available } }
}

public struct PracticeStage: Equatable, Sendable, Identifiable {
    public enum Status: Equatable, Sendable {
        case available
        /// Waiting for `stage` to qualify (Easy, or clean attempts in a row).
        case qualifyAt(stage: Int)
        /// Qualified, but waiting for recovering cards at these stages.
        case pendingRecovery(stages: [Int])
        /// A lower stage is still locked.
        case earlierStageLocked
    }

    public struct Recovery: Equatable, Sendable {
        public let cardID: UUID
        /// Clean attempts in a row since the last Again, out of `cleanAttemptsToRecover`.
        public let cleanAttempts: Int
    }

    public var id: Int { index }
    public let index: Int
    public let rowID: UUID?
    /// The progression row label, such as "63 BPM"; nil without progression.
    public let label: String?
    public let cardIDs: [UUID]
    public let status: Status
    /// Clean attempts in a row toward qualification, capped at the threshold.
    public let cleanAttempts: Int
    public let hasQualified: Bool
    public let recovering: [Recovery]
    /// Whether any card of the stage has a valid review.
    public let isIntroduced: Bool
}

public struct PracticeCardState: Equatable, Sendable {
    public let cardID: UUID
    public let trackID: PracticeTrack.ID
    public let stageIndex: Int
    public let isLocked: Bool
    /// Position among the setup's unlocked cards for one item, lowest first:
    /// first stages in authored variation order, then earned stages in unlock
    /// order. `Int.max` for locked cards.
    public internal(set) var introductionRank: Int
    /// Labels of shared-progress rows, such as "Left hand"; empty otherwise.
    public let variationLabel: String
}

/// What one grade changed in a track, for the confirmation after grading.
public enum PracticeProgressionChange: Equatable, Sendable {
    /// A clean attempt that has not qualified yet: `count` of `required`.
    case cleanAttempt(stage: Int, count: Int, required: Int)
    case unlocked(stage: Int)
    /// The successor qualified but waits for recovery at these stages.
    case pendingRecovery(stage: Int, recoveringStages: [Int])
    /// Again paused further unlocks in this track.
    case paused(atStage: Int)
    /// Recovery finished; `unlocked` lists stages that unlocked as a result.
    case resumed(unlocked: [Int])

    /// Changes between a track before and after one grade of `cardID`.
    public static func changes(from old: PracticeTrack, to new: PracticeTrack, gradedCardID cardID: UUID) -> [Self] {
        guard old.id == new.id else { return [] }
        var result: [Self] = []
        let oldRecovering = Set(old.stages.flatMap { $0.recovering.map(\.cardID) })
        let newRecovering = Set(new.stages.flatMap { $0.recovering.map(\.cardID) })
        let unlocked = new.stages.filter { stage in
            stage.status == .available && old.stages.first { $0.index == stage.index }?.status != .available
        }.map(\.index)
        if newRecovering.contains(cardID), !oldRecovering.contains(cardID),
           let stage = new.stages.first(where: { $0.cardIDs.contains(cardID) }) {
            result.append(.paused(atStage: stage.index))
        }
        if oldRecovering.contains(cardID), !newRecovering.contains(cardID), newRecovering.isEmpty {
            result.append(.resumed(unlocked: unlocked))
            return result
        }
        result += unlocked.map { .unlocked(stage: $0) }
        for stage in new.stages {
            if case let .pendingRecovery(stages) = stage.status,
               old.stages.first(where: { $0.index == stage.index })?.status != stage.status {
                result.append(.pendingRecovery(stage: stage.index, recoveringStages: stages))
            }
        }
        if result.isEmpty, let stage = new.stages.first(where: { $0.cardIDs.contains(cardID) }),
           !stage.hasQualified, stage.cleanAttempts > 0,
           stage.cleanAttempts > (old.stages.first { $0.index == stage.index }?.cleanAttempts ?? 0),
           stage.index + 1 < new.stages.count {
            result.append(.cleanAttempt(stage: stage.index, count: stage.cleanAttempts,
                                        required: PracticeProgression.cleanAttemptsToQualify))
        }
        return result
    }
}
