import Foundation

/// The kind of learner-initiated library change recorded by an item batch.
public enum ItemBatchKind: String, Codable, Sendable, Equatable {
    case move
    case addTag
    case removeTag
    case renameTag
    case suspend
    case unsuspend
    case forget
}

/// The scheduling state a forget replaced, captured so undo can restore it
/// exactly. Review logs are never touched by a forget, so only the mutable
/// card state and local introduction accounting are recorded.
public struct ItemBatchCardProgress: Codable, Sendable, Equatable {
    public let cardID: UUID
    public let memoryBefore: MemoryState
    public let historyOriginBefore: Date?
    public let schedulerHistoryOriginBefore: Date?
    public let memoryAfter: MemoryState
    public let historyOriginAfter: Date?
    public let attentionBefore: ItemBatchAttentionAcknowledgement?
    public let introductionsBefore: [ItemBatchNewCardIntroduction]
}

public struct ItemBatchAttentionAcknowledgement: Codable, Sendable, Equatable {
    public let acknowledgedLapses: Int
    public let acknowledgedAt: Date
}

public struct ItemBatchNewCardIntroduction: Codable, Sendable, Equatable {
    public let reviewLogID: String
    public let deckID: String
    public let studyDay: String
}

/// One reversible member of a batch: the value the batch replaced and the
/// value it wrote. Undo restores a member only while it still holds `after`,
/// so a later change made by the learner, or received through sync, wins.
public enum ItemBatchChange: Codable, Sendable, Equatable {
    case deck(itemID: UUID, before: UUID?, after: UUID?)
    case tags(itemID: UUID, before: [String], after: [String])
    case suspension(cardID: UUID, itemID: UUID, before: Bool, after: Bool)
    case progress(itemID: UUID, ItemBatchCardProgress)

    public var itemID: UUID {
        switch self {
        case let .deck(itemID, _, _), let .tags(itemID, _, _),
             let .suspension(_, itemID, _, _), let .progress(itemID, _):
            itemID
        }
    }
}

/// The committed result of one bulk library action. It is the undo token:
/// it carries everything needed to reverse exactly this batch and nothing
/// else, and it is also stored with the native command receipt so a repeated
/// command after an uncertain outcome recovers the same token.
public struct ItemBatchReceipt: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let kind: ItemBatchKind
    /// The selection size the learner acted on.
    public let selectedItemCount: Int
    public let changes: [ItemBatchChange]
    /// The tag a tag batch added, removed, or renamed to.
    public let tag: String?

    public init(id: UUID = UUID(), kind: ItemBatchKind, selectedItemCount: Int,
                changes: [ItemBatchChange], tag: String? = nil) {
        self.id = id
        self.kind = kind
        self.selectedItemCount = selectedItemCount
        self.changes = changes
        self.tag = tag
    }

    /// Items whose stored state this batch changed.
    public var changedItemCount: Int { Set(changes.map(\.itemID)).count }
    /// Cards whose stored state this batch changed (suspension and forget).
    public var changedCardCount: Int {
        changes.reduce(0) { count, change in
            switch change {
            case .suspension, .progress: count + 1
            case .deck, .tags: count
            }
        }
    }
    public var isEmpty: Bool { changes.isEmpty }
}

public struct ItemBatchUndoResult: Sendable, Equatable {
    /// Members returned to their state before the batch.
    public let restored: Int
    /// Members left alone because they changed after the batch or no longer exist.
    public let skipped: Int
}

/// Library-wide tag usage for tag management.
public struct TagUsage: Sendable, Equatable, Identifiable, Hashable {
    public let name: String
    public let itemCount: Int
    public var id: String { name }

    public init(name: String, itemCount: Int) {
        self.name = name
        self.itemCount = itemCount
    }
}

/// What forgetting a selection would reset, for the confirmation.
public struct ItemForgetImpact: Sendable, Equatable {
    public let itemCount: Int
    public let cardCount: Int
    /// Cards with scheduling progress that the forget resets.
    public let studiedCardCount: Int
    /// Review log entries kept as history but excluded from future scheduling.
    public let reviewCount: Int

    public init(itemCount: Int, cardCount: Int, studiedCardCount: Int, reviewCount: Int) {
        self.itemCount = itemCount
        self.cardCount = cardCount
        self.studiedCardCount = studiedCardCount
        self.reviewCount = reviewCount
    }
}

public extension ItemStore {
    /// Moves a selection and returns an undo token. Validation and every
    /// assignment commit in one transaction.
    func moveItemsInBatch(_ selection: [ItemMoveSelection], to deckID: UUID?) async throws -> ItemBatchReceipt {
        try await database.moveItemsInBatch(selection, to: deckID)
    }

    /// Adds one tag to, or removes one tag from, every selected item.
    func changeTag(_ tag: String, adding: Bool, itemIDs: Set<UUID>, now: Date = .now) async throws -> ItemBatchReceipt {
        let tag = try normalizedTagForLookup(tag)
        return try await database.changeTagsInBatch(
            kind: adding ? .addTag : .removeTag, tag: tag, itemIDs: itemIDs, now: now
        ) { tags in
            if adding { return tags.contains(tag) ? tags : tags + [tag] }
            return tags.filter { $0 != tag }
        }
    }

    /// Renames a tag everywhere. Renaming onto an existing tag merges them.
    func renameTagInBatch(from source: String, to destination: String, now: Date = .now) async throws -> ItemBatchReceipt {
        let source = try normalizedTagForLookup(source)
        let destination = try normalizedTagForLookup(destination)
        guard source != destination else {
            return ItemBatchReceipt(kind: .renameTag, selectedItemCount: 0, changes: [], tag: destination)
        }
        return try await database.changeTagsInBatch(kind: .renameTag, tag: destination, itemIDs: nil, now: now) { tags in
            guard tags.contains(source) else { return tags }
            var seen: Set<String> = []
            return tags.map { $0 == source ? destination : $0 }.filter { seen.insert($0).inserted }
        }
    }

    /// Removes a tag from every item that has it.
    func removeTagInBatch(_ tag: String, now: Date = .now) async throws -> ItemBatchReceipt {
        let tag = try normalizedTagForLookup(tag)
        return try await database.changeTagsInBatch(kind: .removeTag, tag: tag, itemIDs: nil, now: now) { tags in
            tags.filter { $0 != tag }
        }
    }

    /// Every tag in the library with the number of items carrying it, ordered
    /// by name for display.
    func tagUsage() async throws -> [TagUsage] {
        try await database.tagUsage()
    }

    func setItemsSuspended(_ itemIDs: Set<UUID>, isSuspended: Bool, now: Date = .now) async throws -> ItemBatchReceipt {
        try await database.setItemsSuspendedInBatch(itemIDs, isSuspended: isSuspended)
    }

    /// Returns every card of the selected items to New. Review logs are kept
    /// as history but no longer drive scheduling.
    func forgetItems(_ itemIDs: Set<UUID>, now: Date = .now) async throws -> ItemBatchReceipt {
        let receipt = try await database.forgetItemsInBatch(itemIDs, now: now)
        if !receipt.isEmpty { requestAutomaticSchedulingMaintenance() }
        return receipt
    }

    func forgetImpact(_ itemIDs: Set<UUID>) async throws -> ItemForgetImpact {
        try await database.forgetImpact(itemIDs)
    }

    /// Reverses one batch for every member nothing has changed since. Undoing
    /// twice is harmless: restored members no longer hold the batch's value.
    func undoItemBatch(_ receipt: ItemBatchReceipt, now: Date = .now) async throws -> ItemBatchUndoResult {
        let result = try await database.undoItemBatch(receipt, now: now)
        if receipt.kind == .forget, result.restored > 0 { requestAutomaticSchedulingMaintenance() }
        return result
    }
}

extension SQLiteDatabase {
    /// Runs a batch in one write transaction, records the native command with
    /// its receipt, and returns the already-committed receipt on a repeat.
    private func inItemBatchTransaction(_ body: () throws -> ItemBatchReceipt) throws -> ItemBatchReceipt {
        try inTransaction {
            if let native = NativeCommandContext.current, let existing = try nativeCommandReceipt(native) {
                if let data = existing.resultData,
                   let batch = try? JSONDecoder().decode(ItemBatchReceipt.self, from: data) {
                    return batch
                }
                throw NativeCommandAlreadyCommitted(receipt: existing)
            }
            let receipt = try body()
            if let native = NativeCommandContext.current {
                try recordNativeCommand(native, count: receipt.changedItemCount,
                                        resultData: try JSONEncoder().encode(receipt))
            }
            return receipt
        }
    }

    private func existingItems(_ itemIDs: Set<UUID>) throws -> [PersistedItem] {
        try itemIDs.sorted { $0.uuidString < $1.uuidString }.map { id in
            guard let item = try fetchItem(id: id) else { throw DatabaseError.itemNotFound(id) }
            return item
        }
    }

    func moveItemsInBatch(_ selection: [ItemMoveSelection], to deckID: UUID?) throws -> ItemBatchReceipt {
        guard Set(selection.map(\.itemID)).count == selection.count else {
            throw DatabaseError.invalidItem("An item may be selected only once.")
        }
        return try inItemBatchTransaction {
            if let deckID, try fetchDeck(id: deckID) == nil {
                throw DatabaseError.deckNotFound(deckID)
            }
            for selected in selection {
                guard let current = try fetchItem(id: selected.itemID) else {
                    throw DatabaseError.itemNotFound(selected.itemID)
                }
                guard current.item.deckID == selected.expectedDeckID else {
                    throw DatabaseError.invalidItem("A selected item moved elsewhere. Refresh the selection and try again.")
                }
            }
            var changes: [ItemBatchChange] = []
            for selected in selection where selected.expectedDeckID != deckID {
                try updateItemDeck(itemID: selected.itemID, deckID: deckID)
                try updateCardsDeck(itemID: selected.itemID, deckID: deckID)
                changes.append(.deck(itemID: selected.itemID, before: selected.expectedDeckID, after: deckID))
            }
            return ItemBatchReceipt(kind: .move, selectedItemCount: selection.count, changes: changes)
        }
    }

    /// `itemIDs == nil` addresses the whole library (tag management).
    func changeTagsInBatch(
        kind: ItemBatchKind,
        tag: String,
        itemIDs: Set<UUID>?,
        now: Date,
        transform: ([String]) -> [String]
    ) throws -> ItemBatchReceipt {
        try inItemBatchTransaction {
            let records = try itemIDs.map(existingItems) ?? fetchItems()
            var changes: [ItemBatchChange] = []
            var updates: [(UUID, [String])] = []
            for record in records {
                let before = record.item.tags
                let after = transform(before)
                guard after != before else { continue }
                guard after.count <= 256 else {
                    throw DatabaseError.invalidItem("An item may contain at most 256 tags.")
                }
                updates.append((record.item.id, after))
                changes.append(.tags(itemID: record.item.id, before: before, after: after))
            }
            try updateItemTags(updates, now: now)
            return ItemBatchReceipt(kind: kind, selectedItemCount: itemIDs?.count ?? changes.count,
                                    changes: changes, tag: tag)
        }
    }

    func tagUsage() throws -> [TagUsage] {
        try inReadTransaction(refreshRelations: false) {
            var counts: [String: Int] = [:]
            for row in try query("SELECT tags FROM items;") {
                guard let data = payload(row, "tags"), data.count > 2 else { continue }
                for tag in Set(try JSONDecoder().decode([String].self, from: data)) {
                    counts[tag, default: 0] += 1
                }
            }
            return counts.map { TagUsage(name: $0.key, itemCount: $0.value) }
                .sorted {
                    let order = $0.name.localizedStandardCompare($1.name)
                    return order == .orderedSame ? $0.name < $1.name : order == .orderedAscending
                }
        }
    }

    func setItemsSuspendedInBatch(_ itemIDs: Set<UUID>, isSuspended: Bool) throws -> ItemBatchReceipt {
        try inItemBatchTransaction {
            var changes: [ItemBatchChange] = []
            for record in try existingItems(itemIDs) {
                for card in try fetchCards(for: record.item.id) where card.isSuspended != isSuspended {
                    try execute("UPDATE cards SET is_suspended = ? WHERE id = ?;",
                                bindings: [.int(isSuspended ? 1 : 0), .text(card.id.uuidString)])
                    changes.append(.suspension(cardID: card.id, itemID: record.item.id,
                                               before: card.isSuspended, after: isSuspended))
                }
            }
            return ItemBatchReceipt(kind: isSuspended ? .suspend : .unsuspend,
                                    selectedItemCount: itemIDs.count, changes: changes)
        }
    }

    func forgetImpact(_ itemIDs: Set<UUID>) throws -> ItemForgetImpact {
        try inReadTransaction(refreshRelations: false) {
            var cards = 0
            var studied = 0
            var reviews = 0
            for record in try existingItems(itemIDs) {
                for card in try fetchCards(for: record.item.id) {
                    cards += 1
                    guard Self.hasProgress(card) else { continue }
                    studied += 1
                    reviews += try countReviews(cardID: card.id, since: card.schedulingHistoryOrigin)
                }
            }
            return ItemForgetImpact(itemCount: itemIDs.count, cardCount: cards,
                                    studiedCardCount: studied, reviewCount: reviews)
        }
    }

    /// A card already at New with no reviews since its history origin has
    /// nothing to forget.
    private static func hasProgress(_ card: Card) -> Bool {
        card.memory.phase != .new || card.memory.reps > 0 || card.memory.lapses > 0
    }

    private func countReviews(cardID: UUID, since origin: Date?) throws -> Int {
        let rows = try query(
            """
            SELECT COUNT(*) AS count FROM review_logs
            WHERE card_id = ? AND (? IS NULL OR reviewed_at >= ?);
            """,
            bindings: [
                .text(cardID.uuidString),
                origin.map { .double($0.timeIntervalSince1970) } ?? .null,
                origin.map { .double($0.timeIntervalSince1970) } ?? .null,
            ]
        )
        return Int(rows.first?["count"] as? Int64 ?? 0)
    }

    func forgetItemsInBatch(_ itemIDs: Set<UUID>, now: Date) throws -> ItemBatchReceipt {
        try inItemBatchTransaction {
            // Items arrive in authored order so the reset New cards keep it,
            // mirroring deck progress reset.
            let records = try existingItems(itemIDs).sorted {
                $0.createdAt == $1.createdAt ? $0.item.id.uuidString < $1.item.id.uuidString : $0.createdAt < $1.createdAt
            }
            var targets: [(itemID: UUID, card: Card)] = []
            for record in records {
                for card in try fetchCards(for: record.item.id) where Self.hasProgress(card) {
                    targets.append((record.item.id, card))
                }
            }
            var changes: [ItemBatchChange] = []
            for (index, target) in targets.enumerated() {
                let card = target.card
                let id = Binding.text(card.id.uuidString)
                let attention = try query(
                    "SELECT acknowledged_lapses, acknowledged_at FROM card_attention_acknowledgements WHERE card_id = ?;",
                    bindings: [id]
                ).first.map {
                    ItemBatchAttentionAcknowledgement(
                        acknowledgedLapses: Int($0["acknowledged_lapses"] as? Int64 ?? 0),
                        acknowledgedAt: Date(timeIntervalSince1970: $0["acknowledged_at"] as? Double ?? 0)
                    )
                }
                let introductions = try query(
                    """
                    SELECT review_log_id, deck_id, study_day FROM new_card_introductions
                    WHERE review_log_id IN (SELECT id FROM review_logs WHERE card_id = ?);
                    """,
                    bindings: [id]
                ).compactMap { row -> ItemBatchNewCardIntroduction? in
                    guard let log = row["review_log_id"] as? String, let deck = row["deck_id"] as? String,
                          let day = row["study_day"] as? String else { return nil }
                    return ItemBatchNewCardIntroduction(reviewLogID: log, deckID: deck, studyDay: day)
                }
                let schedulerOrigin = try fetchSchedulerCardHistory(cardID: card.id)?.historyOrigin

                // Already due, in insertion order, a millisecond apart.
                let due = now.addingTimeInterval(-Double(targets.count - index) / 1_000)
                try updateCardMemory(card.id, memory: .new(due: due))
                try setHistoryOrigin(card.id, origin: now, updatedAt: now)
                try execute(
                    "DELETE FROM new_card_introductions WHERE review_log_id IN (SELECT id FROM review_logs WHERE card_id = ?);",
                    bindings: [id]
                )
                try execute("DELETE FROM card_attention_acknowledgements WHERE card_id = ?;", bindings: [id])
                try execute("DELETE FROM api_card_reservations WHERE card_id = ?;", bindings: [id])
                try markSchedulerCohortsDirty(cardID: card.id, now: now)
                guard let written = try fetchCard(id: card.id) else { throw DatabaseError.cardNotFound(card.id) }
                changes.append(.progress(itemID: target.itemID, ItemBatchCardProgress(
                    cardID: card.id,
                    memoryBefore: card.memory,
                    historyOriginBefore: card.schedulingHistoryOrigin,
                    schedulerHistoryOriginBefore: schedulerOrigin,
                    memoryAfter: written.memory,
                    historyOriginAfter: written.schedulingHistoryOrigin,
                    attentionBefore: attention,
                    introductionsBefore: introductions
                )))
            }
            return ItemBatchReceipt(kind: .forget, selectedItemCount: itemIDs.count, changes: changes)
        }
    }

    private func setHistoryOrigin(_ cardID: UUID, origin: Date?, updatedAt: Date) throws {
        let value = origin.map { Binding.double($0.timeIntervalSince1970) } ?? .null
        try execute("UPDATE cards SET scheduling_history_origin = ? WHERE id = ?;",
                    bindings: [value, .text(cardID.uuidString)])
        try execute(
            "UPDATE scheduler_card_history SET history_origin = ?, updated_at = ? WHERE card_id = ?;",
            bindings: [value, .double(updatedAt.timeIntervalSince1970), .text(cardID.uuidString)]
        )
    }

    func undoItemBatch(_ receipt: ItemBatchReceipt, now: Date) throws -> ItemBatchUndoResult {
        try inTransaction {
            var restored = 0
            var skipped = 0
            for change in receipt.changes {
                if try undo(change, now: now) { restored += 1 } else { skipped += 1 }
            }
            return ItemBatchUndoResult(restored: restored, skipped: skipped)
        }
    }

    private func undo(_ change: ItemBatchChange, now: Date) throws -> Bool {
        switch change {
        case let .deck(itemID, before, after):
            guard let current = try fetchItem(id: itemID), current.item.deckID == after else { return false }
            if let before, try fetchDeck(id: before) == nil { return false }
            try updateItemDeck(itemID: itemID, deckID: before)
            try updateCardsDeck(itemID: itemID, deckID: before)
            return true

        case let .tags(itemID, before, after):
            guard let current = try fetchItem(id: itemID), current.item.tags == after else { return false }
            try updateItemTags([(itemID, before)], now: now)
            return true

        case let .suspension(cardID, _, before, after):
            guard let card = try fetchCard(id: cardID), card.isSuspended == after else { return false }
            try execute("UPDATE cards SET is_suspended = ? WHERE id = ?;",
                        bindings: [.int(before ? 1 : 0), .text(cardID.uuidString)])
            return true

        case let .progress(_, progress):
            // Any review, reset, or synchronized schedule since the forget
            // changes the memory or origin; that later state wins.
            guard let card = try fetchCard(id: progress.cardID),
                  card.memory == progress.memoryAfter,
                  card.schedulingHistoryOrigin == progress.historyOriginAfter
            else { return false }
            let id = Binding.text(progress.cardID.uuidString)
            try updateCardMemory(progress.cardID, memory: progress.memoryBefore)
            try execute("UPDATE cards SET scheduling_history_origin = ? WHERE id = ?;", bindings: [
                progress.historyOriginBefore.map { .double($0.timeIntervalSince1970) } ?? .null, id,
            ])
            try execute(
                "UPDATE scheduler_card_history SET history_origin = ?, updated_at = ? WHERE card_id = ?;",
                bindings: [
                    progress.schedulerHistoryOriginBefore.map { .double($0.timeIntervalSince1970) } ?? .null,
                    .double(now.timeIntervalSince1970), id,
                ]
            )
            if let attention = progress.attentionBefore {
                try execute(
                    """
                    INSERT INTO card_attention_acknowledgements (card_id, acknowledged_lapses, acknowledged_at)
                    VALUES (?, ?, ?)
                    ON CONFLICT(card_id) DO UPDATE SET
                        acknowledged_lapses = excluded.acknowledged_lapses,
                        acknowledged_at = excluded.acknowledged_at;
                    """,
                    bindings: [id, .int(Int64(attention.acknowledgedLapses)),
                               .double(attention.acknowledgedAt.timeIntervalSince1970)]
                )
            }
            for introduction in progress.introductionsBefore {
                // The deck or review may be gone; quota accounting is local and best-effort.
                try execute(
                    """
                    INSERT OR IGNORE INTO new_card_introductions (review_log_id, deck_id, study_day)
                    SELECT ?, ?, ?
                    WHERE EXISTS (SELECT 1 FROM review_logs WHERE id = ?)
                      AND EXISTS (SELECT 1 FROM decks WHERE id = ?);
                    """,
                    bindings: [
                        .text(introduction.reviewLogID), .text(introduction.deckID), .text(introduction.studyDay),
                        .text(introduction.reviewLogID), .text(introduction.deckID),
                    ]
                )
            }
            try markSchedulerCohortsDirty(cardID: progress.cardID, now: now)
            return true
        }
    }
}
