import Foundation
import NeoAnkiCore

/// Timing and automatic-check context of one graded attempt. A grade change
/// re-records the review with the original attempt instead of the few
/// milliseconds between Undo and the replacement grade.
public struct StudyGradeAttempt: Codable, Equatable, Sendable {
    public var durationMilliseconds: Int
    public var promptMilliseconds: Int64
    public var answerMilliseconds: Int64
    public var checkedCorrect: Bool?

    public init(durationMilliseconds: Int, promptMilliseconds: Int64 = 0, answerMilliseconds: Int64 = 0,
                checkedCorrect: Bool? = nil) {
        self.durationMilliseconds = durationMilliseconds
        self.promptMilliseconds = promptMilliseconds
        self.answerMilliseconds = answerMilliseconds
        self.checkedCorrect = checkedCorrect
    }
}

/// A compensating review and the session changes that must be undone with it.
public struct StudyGradeUndo: Codable, Equatable, Sendable {
    public internal(set) var reviewLogID: UUID
    public internal(set) var previousIndex: Int
    public let previousReviewedCount: Int
    public let reviewedCardID: UUID
    public let reviewedItemID: UUID
    public let insertedReviewedCardID: Bool
    public let insertedReviewedItemID: Bool
    public let rating: ReviewRating
    public let requeuedCardID: UUID?
    /// The card's memory immediately after this review. Restoring a saved
    /// session compares it with the live card to detect a review, undo, or
    /// reset made elsewhere since.
    public let memoryAfter: MemoryState?
    public let attempt: StudyGradeAttempt?
    /// Practice stages this grade unlocked and the session admitted. Undo
    /// removes them again, since the unlock is derived from this review.
    public internal(set) var admittedCardIDs: [UUID]? = nil
}

/// The sole native queue/repair/undo authority. This value has no observation,
/// platform, clock, or persistence dependencies. Callers commit reviews before
/// applying their results, and commit compensating reverts before restoring state.
public struct StudySessionState: Sendable {
    public private(set) var queue: [DueCard] = []
    public private(set) var index = 0
    public private(set) var reviewedCount = 0
    public private(set) var completedSubmissionCount = 0
    public private(set) var reviewedCardIDs: Set<UUID> = []
    public private(set) var reviewedItemIDs: Set<UUID> = []
    /// Grades that can still be reverted, oldest first. Every reviewed queue
    /// position from the oldest entry to `index` belongs to exactly one entry,
    /// so popping in order restores each earlier position.
    public private(set) var undoStack: [StudyGradeUndo] = []
    public var pendingGradeUndo: StudyGradeUndo? { undoStack.last }
    /// Bounds both memory and the cards a restored session must re-read.
    public static let maximumUndoDepth = 25
    private var repairs: [Card] = []

    public init() {}
    public var currentCard: DueCard? { queue.indices.contains(index) ? queue[index] : nil }
    public var remainingCount: Int { max(0, queue.count - index) + repairs.count }
    /// Cards still to be shown in this pass or its repair round.
    public var waitingCardIDs: Set<UUID> { Set(queue.dropFirst(index).map(\.id)).union(repairs.map(\.id)) }
    public var hasPendingRepairs: Bool { !repairs.isEmpty }

    public mutating func reset() { self = .init() }
    public mutating func load(_ cards: [DueCard]) { queue = cards }

    /// Preserve the readable head (including edits) when the exact queue arrives.
    public mutating func appendRemaining(_ cards: [DueCard], excluding headID: UUID) {
        queue.reserveCapacity(cards.count)
        for card in cards where card.id != headID { queue.append(card) }
    }

    public mutating func appendDueCards(_ cards: [DueCard]) {
        queue.append(contentsOf: cards)
    }

    /// Admits unlocked practice cards at the next new-card opportunity. Each
    /// card is still checked against the scheduler when it reaches the head
    /// of the queue. The newest grade owns the admission for Undo.
    public mutating func admitUnlockedCards(_ cards: [DueCard]) {
        let fresh = insertBeforeWaitingNewCards(cards.filter { !reviewedCardIDs.contains($0.id) })
        guard !fresh.isEmpty, !undoStack.isEmpty else { return }
        undoStack[undoStack.count - 1].admittedCardIDs = (undoStack[undoStack.count - 1].admittedCardIDs ?? [])
            + fresh.map(\.id)
    }

    /// Admits reviews that came due during the session, including another
    /// round of a card graded earlier, at the next new-card opportunity.
    public mutating func admitDueCards(_ cards: [DueCard]) {
        insertBeforeWaitingNewCards(cards)
    }

    /// Before the first new card still waiting, so due reviews keep their
    /// priority, or at the end of the current pass, before any repair round.
    /// Never before the current card: a card on screen is never replaced.
    /// Cards already waiting are skipped.
    @discardableResult
    private mutating func insertBeforeWaitingNewCards(_ cards: [DueCard]) -> [DueCard] {
        var waiting = waitingCardIDs
        let fresh = cards.filter { waiting.insert($0.id).inserted }
        guard !fresh.isEmpty else { return [] }
        let firstMovable = currentCard == nil ? index : index + 1
        let position = queue.indices.dropFirst(firstMovable).first { queue[$0].card.memory.phase == .new } ?? queue.count
        queue.insert(contentsOf: fresh, at: position)
        return fresh
    }

    public mutating func recordGrade(_ submission: ReviewSubmission, for card: DueCard, rating: ReviewRating,
                                     attempt: StudyGradeAttempt? = nil) {
        let needsRepair = submission.memory.phase == .learning || submission.memory.phase == .relearning
        if needsRepair {
            var repeated = card.card
            repeated.memory = submission.memory
            repairs.append(repeated)
        }
        undoStack.append(StudyGradeUndo(reviewLogID: submission.reviewLogID, previousIndex: index,
            previousReviewedCount: reviewedCount, reviewedCardID: card.id, reviewedItemID: card.item.id,
            insertedReviewedCardID: reviewedCardIDs.insert(card.id).inserted,
            insertedReviewedItemID: reviewedItemIDs.insert(card.item.id).inserted,
            rating: rating, requeuedCardID: needsRepair ? card.id : nil,
            memoryAfter: submission.memory, attempt: attempt))
        if undoStack.count > Self.maximumUndoDepth { undoStack.removeFirst(undoStack.count - Self.maximumUndoDepth) }
        reviewedCount += 1
        advance()
    }

    public mutating func recordSubmission(for card: DueCard) {
        reviewedCardIDs.insert(card.id)
        reviewedItemIDs.insert(card.item.id)
        completedSubmissionCount += 1
        // A saved response is not reverted by Undo. Undoing an earlier grade
        // across it would make the session show the completed card again.
        undoStack = []
        advance()
    }

    /// Restores the newest grade. Older entries remain available in order.
    public mutating func undoGrade(_ undo: StudyGradeUndo) {
        guard undoStack.last == undo else { return }
        undoStack.removeLast()
        if let id = undo.requeuedCardID {
            repairs.removeAll { $0.id == id }
        }
        // A later attempt can come from a repair round or a fresh due check.
        if let queued = queue.indices.last(where: {
            $0 > undo.previousIndex && queue[$0].id == undo.reviewedCardID
        }) {
            queue.remove(at: queued)
        }
        // Reverting the grade relocks the stages it unlocked. Later grades of
        // those cards were undone first, so they are still waiting.
        for id in undo.admittedCardIDs ?? [] {
            if let queued = queue.indices.last(where: { $0 > undo.previousIndex && queue[$0].id == id }) {
                queue.remove(at: queued)
            }
            repairs.removeAll { $0.id == id }
        }
        index = undo.previousIndex
        reviewedCount = undo.previousReviewedCount
        if undo.insertedReviewedCardID { reviewedCardIDs.remove(undo.reviewedCardID) }
        if undo.insertedReviewedItemID { reviewedItemIDs.remove(undo.reviewedItemID) }
    }

    /// Drops all undo history, for example after another device superseded
    /// the newest grade so the ordered chain can no longer be reverted.
    public mutating func clearUndoHistory() { undoStack = [] }

    /// Skip only reorders cards at or after `index`, so earlier grades remain undoable.
    public mutating func skip() {
        guard currentCard != nil else { return }
        materializeRepairs()
        queue.append(queue.remove(at: index))
        separateRelated()
    }
    public mutating func discardCurrent() {
        guard let card = currentCard else { return }
        queue.remove(at: index)
        repairs.removeAll { $0.id == card.id }
        separateRelated()
    }

    /// Moves to the next card and settles it at once: it is on screen from
    /// here on, so nothing later may replace it.
    private mutating func advance() {
        index += 1
        separateRelated()
    }
    public mutating func separateRelated() { StudyQueueOrdering.separateRelated(in: &queue, at: index) }

    public mutating func refresh(item: Item, itemType: ItemType) {
        reconcile(itemID: item.id, item: item, itemType: itemType, liveCards: nil)
    }

    /// Reconcile existing session membership. Newly generated siblings enter
    /// through a due-queue read.
    /// Keep the reviewed prefix in place so compensating undo indices remain
    /// valid. A retired reviewed card loses its undo affordance instead.
    public mutating func reconcile(itemID: UUID, snapshot: ItemCardSnapshot?) {
        reconcile(itemID: itemID, item: snapshot?.item, itemType: snapshot?.itemType, liveCards: snapshot?.cards ?? [])
    }

    private mutating func reconcile(itemID: UUID, item: Item?, itemType: ItemType?, liveCards: [Card]?) {
        let templates = Dictionary(uniqueKeysWithValues: (itemType?.templates ?? []).map { ($0.id, $0) })
        let persisted = liveCards.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.id, $0) }) }
        func remainsValid(_ card: Card) -> Bool {
            guard card.itemID == itemID else { return true }
            let effective = persisted == nil ? card : persisted?[card.id]
            guard let effective, !effective.isSuspended, let item, let template = templates[effective.templateID],
                  CardGenerator.shouldGenerate(template, for: item) else { return false }
            if persisted != nil { return true }
            // Compatibility adapters without the atomic snapshot capability can
            // still prune retired generation coordinates from canonical content.
            if template.interaction == .cloze {
                guard let group = card.clozeGroup else { return false }
                return CardGenerator.clozeGroups(for: template, item: item).contains(group)
            }
            if template.interaction == .imageOcclusion {
                guard let group = card.occlusionGroup else { return false }
                return CardGenerator.occlusionGroups(for: template, item: item).contains(group)
            }
            return true
        }
        func refreshed(_ due: DueCard, updateCard: Bool) -> DueCard {
            guard due.item.id == itemID, let item, let itemType else { return due }
            var card = persisted?[due.id] ?? due.card
            guard let template = templates[card.templateID] else { return due }
            if !updateCard {
                card.memory = due.card.memory
                card.memoryModelVersion = due.card.memoryModelVersion
                card.memoryParameterSetID = due.card.memoryParameterSetID
                card.schedulingHistoryOrigin = due.card.schedulingHistoryOrigin
            }
            var result = due
            result.item = item
            result.itemType = itemType
            result.template = template
            result.card = card
            StudyQueueOrdering.refreshRelation(in: &result)
            return result
        }
        for position in queue.indices where position < index {
            queue[position] = refreshed(queue[position], updateCard: false)
        }
        let remaining = queue.dropFirst(index).filter { remainsValid($0.card) }.map { refreshed($0, updateCard: true) }
        queue.replaceSubrange(index..<queue.count, with: remaining)
        repairs = repairs.filter(remainsValid).map { repair in
            guard repair.itemID == itemID, var live = persisted?[repair.id] else { return repair }
            live.memory = repair.memory
            return live
        }
        // Undo history stops at a retired card: reverting past it would show
        // that card again when the session walks forward from an earlier position.
        func undoRemainsValid(_ undo: StudyGradeUndo) -> Bool {
            guard undo.reviewedItemID == itemID else { return true }
            guard queue.indices.contains(undo.previousIndex),
                  queue[undo.previousIndex].id == undo.reviewedCardID else { return false }
            return remainsValid(queue[undo.previousIndex].card)
        }
        if let retired = undoStack.lastIndex(where: { !undoRemainsValid($0) }) {
            undoStack.removeFirst(retired + 1)
        }
        StudyQueueOrdering.orderWorks(in: &queue, from: index + 1)
    }

    /// Skip places a card behind the deferred round, while normal advancement
    /// starts that round only after untouched cards have been exhausted.
    public mutating func materializeRepairs() {
        guard !repairs.isEmpty else { return }
        let passStart = queue.count
        var sourceIndices: [UUID: Int] = [:]
        sourceIndices.reserveCapacity(repairs.count)
        for (position, card) in queue.enumerated() { sourceIndices[card.id] = position }
        queue.reserveCapacity(queue.count + repairs.count)
        for repair in repairs {
            guard let source = sourceIndices[repair.id] else { continue }
            var card = queue[source]
            card.card = repair
            queue.append(card)
        }
        StudyQueueOrdering.orderWorks(in: &queue, from: passStart)
        repairs = []
    }

    // MARK: - Device-local resume (ADR 0006)

    /// Session membership in snapshot form. Content is intentionally omitted.
    public func snapshotEntries(
        maximumRemaining: Int = StudySessionSnapshot.maximumRemainingEntries
    ) -> (remaining: [StudySessionSnapshot.Entry], repairs: [StudySessionSnapshot.Entry]) {
        var seen = Set<UUID>()
        var remaining: [StudySessionSnapshot.Entry] = []
        for card in queue.dropFirst(index) where remaining.count < maximumRemaining && seen.insert(card.id).inserted {
            remaining.append(.init(cardID: card.id, itemID: card.item.id))
        }
        return (remaining, repairs.map { .init(cardID: $0.id, itemID: $0.itemID) })
    }

    /// Rebuilds a saved session against live library state.
    ///
    /// - `due`: the scope's current due queue, read at restore time.
    /// - `hydrated`: live, renderable copies of the cards named by
    ///   `StudySessionSnapshot.entriesRequiringHydration`. A card absent from
    ///   both was deleted, suspended, or retired and is dropped.
    ///
    /// Undo history is kept newest-first until the first grade that no longer
    /// describes its card's live memory (reviewed, undone, or reset elsewhere).
    /// Cards waiting in the saved order keep that order when still due; a
    /// card reviewed elsewhere is no longer due and drops out. Due cards the
    /// snapshot did not know about follow, as a fresh due check would add them.
    @discardableResult
    public mutating func restore(
        _ snapshot: StudySessionSnapshot, due: [DueCard], hydrated: [UUID: DueCard]
    ) -> StudySessionRestoreResult {
        self = .init()
        var dueByID: [UUID: DueCard] = [:]
        for card in due where dueByID[card.id] == nil { dueByID[card.id] = card }
        func live(_ id: UUID) -> DueCard? { dueByID[id] ?? hydrated[id] }
        func needsRepair(_ card: DueCard) -> Bool {
            card.card.memory.phase == .learning || card.card.memory.phase == .relearning
        }

        var kept: [(undo: StudyGradeUndo, card: DueCard)] = []
        var checkedCards = Set<UUID>()
        for undo in snapshot.undoStack.reversed() {
            guard let card = live(undo.reviewedCardID) else { break }
            if checkedCards.insert(card.id).inserted {
                // Only the newest grade of a card must match its live memory;
                // older grades are restored by undoing the newer ones first.
                guard let expected = undo.memoryAfter, card.card.memory.matchesPersisted(expected) else { break }
            }
            kept.insert((undo, card), at: 0)
        }

        let reviewed = Set(snapshot.reviewedCardIDs)
        var used = Set<UUID>()
        var dropped = 0
        var remaining: [DueCard] = []
        for entry in snapshot.remaining where used.insert(entry.cardID).inserted {
            if let card = dueByID[entry.cardID] {
                remaining.append(card)
            } else if reviewed.contains(entry.cardID), let card = hydrated[entry.cardID], needsRepair(card) {
                remaining.append(card)
            } else {
                dropped += 1
            }
        }
        var repairCards: [DueCard] = []
        for entry in snapshot.repairs where !repairCards.contains(where: { $0.id == entry.cardID }) {
            if let card = live(entry.cardID), needsRepair(card) { repairCards.append(card) } else { dropped += 1 }
        }
        let repairIDs = Set(repairCards.map(\.id))
        let appended = due.filter { !used.contains($0.id) && !repairIDs.contains($0.id) }
            .reduce(into: [DueCard]()) { result, card in
                if !result.contains(where: { $0.id == card.id }) { result.append(card) }
            }

        // Repeats are materialized from a queued source copy. A source that is
        // not otherwise queued sits before the undoable prefix, out of reach.
        let queuedIDs = Set(kept.map(\.card.id)).union(remaining.map(\.id)).union(appended.map(\.id))
        let sources = repairCards.filter { !queuedIDs.contains($0.id) }
        queue = sources + kept.map(\.card) + remaining + appended
        undoStack = kept.enumerated().map { offset, entry in
            var undo = entry.undo
            undo.previousIndex = sources.count + offset
            return undo
        }
        index = sources.count + kept.count
        repairs = repairCards.map(\.card)
        reviewedCount = snapshot.reviewedCount
        completedSubmissionCount = snapshot.completedSubmissionCount
        reviewedCardIDs = reviewed
        reviewedItemIDs = Set(snapshot.reviewedItemIDs)
        return .init(droppedCardCount: dropped, droppedUndoCount: snapshot.undoStack.count - kept.count)
    }
}

public struct StudySessionRestoreResult: Equatable, Sendable {
    /// Saved cards that were deleted, suspended, or reviewed elsewhere.
    public let droppedCardCount: Int
    /// Grades that can no longer be undone because their card changed elsewhere.
    public let droppedUndoCount: Int

    public init(droppedCardCount: Int, droppedUndoCount: Int) {
        self.droppedCardCount = droppedCardCount
        self.droppedUndoCount = droppedUndoCount
    }
}
