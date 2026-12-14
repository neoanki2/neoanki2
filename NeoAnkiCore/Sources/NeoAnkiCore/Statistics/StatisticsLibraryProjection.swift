import Foundation

/// Decoded statistics inputs that a connection keeps between reads.
///
/// Decoding every card, folding every review into maturity, and reading every
/// item took seconds on a large library, and any grade forced the whole read
/// again. The projection is patched from the trigger-maintained `api_changes`
/// journal instead: a grade re-reads one card, its review history, and its
/// introduction rows. Anything the journal cannot vouch for (a missing or
/// rewritten anchor row, gaps, item-type or library changes, very large
/// batches) rebuilds the projection from scratch, which is the previous read.
struct StatisticsLibraryProjection {
    struct Anchor: Equatable {
        let cursor: Int64
        let transactionID: String
    }

    /// Inputs shared by every `StatisticsCard`. A change rebuilds them all.
    struct EntryInputs: Equatable {
        var deckLimits: [UUID: Int]
        var templates: [UUID: String]
        var preset: SchedulerPreset?
        var weights: [UUID: [Double]]
        var cohortParameters: [UUID: UUID?]
        var global: UUID?
    }

    struct IntroductionFingerprint: Equatable {
        let count: Int64
        let maximumRowID: Int64
    }

    struct AssignmentFingerprint: Equatable {
        let count: Int64
        let updatedTotal: Double
        let originTotal: Double
    }

    var anchor: Anchor?
    var cards: [UUID: Card] = [:]
    /// Active (unreverted, post-origin) review logs of existing cards, in
    /// review order, stamped with their append sequence.
    var logs: [UUID: [ReviewLog]] = [:]
    var maintaining: Set<UUID> = []
    var itemDecks: [UUID: UUID] = [:]
    var itemTypeIDs: [UUID: UUID] = [:]
    var liveItems: Set<UUID> = []
    var orderedItems: Set<UUID> = []
    var deletedItems: Set<UUID> = []
    var itemTypes: [ItemType] = []
    var assignments: [UUID: SchedulerCardHistory] = [:]
    var assignmentFingerprint: AssignmentFingerprint?
    var introductions: [StatisticsIntroduction] = []
    var introductionKeys: Set<String> = []
    var introductionFingerprint: IntroductionFingerprint?
    var parameterSetIDs: Set<UUID> = []
    var weights: [UUID: [Double]] = [:]
    var entryInputs: EntryInputs?
    /// Ordered like `cards ORDER BY id`, as the full read returned them.
    var entries: [StatisticsCard] = []
    var entryIndex: [UUID: Int] = [:]
    /// Cards whose entry must be rebuilt by the next entry refresh.
    var pendingEntryCards: Set<UUID> = []
}

/// Counters for tests that prove a refresh stayed incremental.
struct StatisticsProjectionReadStatistics: Sendable, Equatable {
    var fullRebuilds = 0
    var incrementalRefreshes = 0
    var decodedCards = 0
    var decodedReviews = 0
}

extension SQLiteDatabase {
    /// Refreshed changes beyond this bound are cheaper to rebuild in one pass.
    static let statisticsIncrementalCardLimit = 2_000

    private static let statisticsCardSQL = """
        SELECT id, item_id, template_id, skill, memory, is_suspended, deck_id, cloze_group, occlusion_group, row_selections,
               memory_model_version, memory_parameter_set_id, scheduling_history_origin FROM cards
        """

    /// Same history rules as maturity and parameter replay: reverted reviews
    /// and reviews before the card's history origin are not evidence.
    private static func activeLogSQL(filter: String) -> String {
        """
        SELECT review_logs.id, review_logs.card_id, review_logs.log, review_logs.sequence
        FROM review_logs
        JOIN cards ON cards.id = review_logs.card_id
        LEFT JOIN scheduler_card_history ON scheduler_card_history.card_id = cards.id
        LEFT JOIN review_reverts ON review_reverts.review_log_id = review_logs.id
        WHERE review_reverts.id IS NULL
          AND (COALESCE(scheduler_card_history.history_origin, cards.scheduling_history_origin) IS NULL
               OR review_logs.reviewed_at >= COALESCE(scheduler_card_history.history_origin, cards.scheduling_history_origin))
        \(filter)
        ORDER BY review_logs.reviewed_at, review_logs.sequence;
        """
    }

    /// Returns the current projection. Must run inside a read transaction so
    /// the journal and the rows it describes come from one snapshot.
    func refreshStatisticsLibraryProjection() throws -> StatisticsLibraryProjection {
        let anchor = try statisticsJournalAnchor()
        if var projection = statisticsCache.library, let previous = projection.anchor, let anchor,
            try applyStatisticsJournal(to: &projection, from: previous, to: anchor)
        {
            projection.anchor = anchor
            try refreshStatisticsEntries(&projection, rebuildingAll: false)
            statisticsCache.library = projection
            statisticsCache.readStatistics.incrementalRefreshes += 1
            return projection
        }
        var projection = try buildStatisticsLibraryProjection()
        projection.anchor = anchor
        try refreshStatisticsEntries(&projection, rebuildingAll: true)
        // Without a journal anchor there is nothing to validate a later patch
        // against, so the next read rebuilds as before.
        statisticsCache.library = anchor == nil ? nil : projection
        statisticsCache.readStatistics.fullRebuilds += 1
        return projection
    }

    private func statisticsJournalAnchor() throws -> StatisticsLibraryProjection.Anchor? {
        guard let row = try query("SELECT cursor, transaction_id FROM api_changes ORDER BY cursor DESC LIMIT 1;")
            .first, let cursor = row["cursor"] as? Int64, let transaction = row["transaction_id"] as? String
        else { return nil }
        return .init(cursor: cursor, transactionID: transaction)
    }

    // MARK: Full read

    private func buildStatisticsLibraryProjection() throws -> StatisticsLibraryProjection {
        var projection = StatisticsLibraryProjection()
        for card in try fetchAllCards() { projection.cards[card.id] = card }
        statisticsCache.readStatistics.decodedCards += projection.cards.count
        projection.logs = try readStatisticsActiveLogs(cardIDs: nil)
        for card in projection.cards.values where statisticsMaintaining(card, logs: projection.logs[card.id]) {
            projection.maintaining.insert(card.id)
        }
        for row in try query("SELECT id,deck_id,item_type_id FROM items;") {
            applyStatisticsItemRow(row, to: &projection)
        }
        projection.itemTypes = try fetchAllItemTypes()
        projection.orderedItems = try statisticsOrderedItems(itemIDs: Set(projection.cards.values.map(\.itemID)))
        projection.deletedItems = try statisticsDeletedItems()
        projection.assignmentFingerprint = try statisticsAssignmentFingerprint()
        projection.assignments = try fetchSchedulerCardHistories()
        projection.introductionFingerprint = try statisticsIntroductionFingerprint()
        try appendStatisticsIntroductions(to: &projection, afterRowID: nil)
        return projection
    }

    // MARK: Journal patch

    /// Applies the journal between two anchors. Returns false when the
    /// journal cannot prove what changed; the caller then rebuilds.
    private func applyStatisticsJournal(
        to projection: inout StatisticsLibraryProjection,
        from previous: StatisticsLibraryProjection.Anchor, to current: StatisticsLibraryProjection.Anchor
    ) throws -> Bool {
        var affectedCards: Set<UUID> = []
        var changedItems: Set<UUID> = []
        var reviewIDs: [String] = []
        var revertIDs: [String] = []
        var removals = false
        if previous != current {
            // A replaced or pruned journal no longer contains the old anchor
            // with its transaction, or has gaps after it.
            guard current.cursor > previous.cursor,
                let row = try query(
                    "SELECT transaction_id FROM api_changes WHERE cursor = ?;", bindings: [.int(previous.cursor)]
                ).first, row["transaction_id"] as? String == previous.transactionID,
                let count = try query(
                    "SELECT COUNT(*) AS count FROM api_changes WHERE cursor > ? AND cursor <= ?;",
                    bindings: [.int(previous.cursor), .int(current.cursor)]
                ).first?["count"] as? Int64, count == current.cursor - previous.cursor,
                count <= Int64(Self.statisticsIncrementalCardLimit * 4)
            else { return false }
            var cursor = previous.cursor
            while cursor < current.cursor {
                let page = try fetchLibraryChanges(after: cursor, limit: 1_000)
                guard let last = page.last else { return false }
                for change in page where change.cursor <= current.cursor {
                    switch change.resourceKind {
                    case .card:
                        guard let id = UUID(uuidString: change.resourceID) else { return false }
                        affectedCards.insert(id)
                        if change.isTombstone { removals = true }
                    case .item:
                        guard let id = UUID(uuidString: change.resourceID) else { return false }
                        changedItems.insert(id)
                    case .review:
                        reviewIDs.append(change.resourceID)
                        if change.isTombstone { removals = true }
                    case .reviewRevert:
                        revertIDs.append(change.resourceID)
                        removals = true
                    case .deck:
                        // Deck deletions cascade to introductions; the
                        // introduction fingerprint below catches that.
                        if change.isTombstone { removals = true }
                    case .media, .studyResponse, .itemTypeMembership, .portableTypeMapping, .schedulingSettings,
                         .course, .lessonProgress:
                        // Scheduling settings, decks and limits are re-read on
                        // every refresh; the others do not feed statistics.
                        break
                    case .library, .itemType, nil:
                        return false
                    }
                }
                cursor = last.cursor
            }
        }
        for chunk in Self.statisticsChunks(reviewIDs) {
            let rows = try query(
                "SELECT id, card_id FROM review_logs WHERE id IN (\(Self.placeholders(chunk.count)));",
                bindings: chunk.map { .text($0) })
            // A deleted review leaves no card to attribute it to.
            guard rows.count == Set(chunk).count else { return false }
            for row in rows {
                guard let id = (row["card_id"] as? String).flatMap(UUID.init(uuidString:)) else { return false }
                affectedCards.insert(id)
            }
        }
        for chunk in Self.statisticsChunks(revertIDs) {
            let rows = try query(
                """
                SELECT review_reverts.id, review_logs.card_id FROM review_reverts
                JOIN review_logs ON review_logs.id = review_reverts.review_log_id
                WHERE review_reverts.id IN (\(Self.placeholders(chunk.count)));
                """, bindings: chunk.map { .text($0) })
            guard rows.count == Set(chunk).count else { return false }
            for row in rows {
                guard let id = (row["card_id"] as? String).flatMap(UUID.init(uuidString:)) else { return false }
                affectedCards.insert(id)
            }
        }
        if !changedItems.isEmpty {
            for itemID in changedItems {
                for card in projection.cards.values where card.itemID == itemID { affectedCards.insert(card.id) }
            }
            for chunk in Self.statisticsChunks(changedItems.map(\.uuidString)) {
                for row in try query(
                    "SELECT id FROM cards WHERE item_id IN (\(Self.placeholders(chunk.count)));",
                    bindings: chunk.map { .text($0) })
                {
                    if let id = (row["id"] as? String).flatMap(UUID.init(uuidString:)) { affectedCards.insert(id) }
                }
            }
        }
        // Card-kind assignments and history origins are not journaled. They
        // change with the card in practice; the fingerprint catches the rest.
        let assignmentFingerprint = try statisticsAssignmentFingerprint()
        var assignments = projection.assignments
        if assignmentFingerprint != projection.assignmentFingerprint {
            assignments = try fetchSchedulerCardHistories()
            for (id, value) in assignments where projection.assignments[id] != value { affectedCards.insert(id) }
            for id in projection.assignments.keys where assignments[id] == nil { affectedCards.insert(id) }
        } else if !affectedCards.isEmpty {
            for id in affectedCards { assignments[id] = nil }
            for chunk in Self.statisticsChunks(affectedCards.map(\.uuidString)) {
                for row in try query(
                    "SELECT * FROM scheduler_card_history WHERE card_id IN (\(Self.placeholders(chunk.count)));",
                    bindings: chunk.map { .text($0) })
                {
                    if let value = decodeStatisticsAssignment(row) { assignments[value.cardID] = value }
                }
            }
        }
        guard affectedCards.count <= Self.statisticsIncrementalCardLimit,
            changedItems.count <= Self.statisticsIncrementalCardLimit
        else { return false }
        projection.assignments = assignments
        projection.assignmentFingerprint = assignmentFingerprint

        if !affectedCards.isEmpty {
            var fetched: [UUID: Card] = [:]
            for chunk in Self.statisticsChunks(affectedCards.map(\.uuidString)) {
                try forEachRow(
                    Self.statisticsCardSQL + " WHERE id IN (\(Self.placeholders(chunk.count)));",
                    bindings: chunk.map { .text($0) }
                ) { row in
                    let card = try decodeCard(from: row)
                    fetched[card.id] = card
                }
            }
            statisticsCache.readStatistics.decodedCards += fetched.count
            let logs = try readStatisticsActiveLogs(cardIDs: affectedCards)
            for id in affectedCards {
                projection.cards[id] = fetched[id]
                projection.logs[id] = fetched[id] == nil ? nil : logs[id]
                if let card = fetched[id], statisticsMaintaining(card, logs: logs[id]) {
                    projection.maintaining.insert(id)
                } else {
                    projection.maintaining.remove(id)
                }
            }
            projection.pendingEntryCards.formUnion(affectedCards)
        }
        if !changedItems.isEmpty {
            for id in changedItems {
                projection.itemDecks[id] = nil
                projection.itemTypeIDs[id] = nil
                projection.liveItems.remove(id)
            }
            for chunk in Self.statisticsChunks(changedItems.map(\.uuidString)) {
                for row in try query(
                    "SELECT id,deck_id,item_type_id FROM items WHERE id IN (\(Self.placeholders(chunk.count)));",
                    bindings: chunk.map { .text($0) })
                {
                    applyStatisticsItemRow(row, to: &projection)
                }
            }
            // Ordered-work membership can move between neighbours of an
            // edited item, so re-read the derived relation for every card.
            let ordered = try statisticsOrderedItems(itemIDs: Set(projection.cards.values.map(\.itemID)))
            let moved = ordered.symmetricDifference(projection.orderedItems)
            if !moved.isEmpty {
                for card in projection.cards.values where moved.contains(card.itemID) {
                    projection.pendingEntryCards.insert(card.id)
                }
            }
            projection.orderedItems = ordered
            projection.deletedItems = try statisticsDeletedItems()
        }
        let introductions = try statisticsIntroductionFingerprint()
        if introductions != projection.introductionFingerprint {
            if !removals, let old = projection.introductionFingerprint, introductions.maximumRowID > old.maximumRowID,
                let appended = try query(
                    "SELECT COUNT(*) AS count FROM new_card_introductions WHERE rowid > ?;",
                    bindings: [.int(old.maximumRowID)]
                ).first?["count"] as? Int64, appended == introductions.count - old.count
            {
                // Every earlier row is still present; only rows were added.
                try appendStatisticsIntroductions(to: &projection, afterRowID: old.maximumRowID)
            } else {
                projection.introductions = []
                projection.introductionKeys = []
                try appendStatisticsIntroductions(to: &projection, afterRowID: nil)
            }
            projection.introductionFingerprint = introductions
        }
        return true
    }

    // MARK: Statistics cards

    private func refreshStatisticsEntries(_ projection: inout StatisticsLibraryProjection, rebuildingAll: Bool) throws {
        let decks = try fetchAllDecks()
        let deckLimits = Dictionary(uniqueKeysWithValues: decks.compactMap { deck in
            deck.newCardsPerDay.map { (deck.id, $0) }
        })
        let templates = projection.itemTypes.flatMap(\.templates)
        let templateLookup = Dictionary(
            templates.map { ($0.id, $0.interaction.rawValue) }, uniquingKeysWith: { a, _ in a })
        let preset = try fetchSchedulerPreset(id: SchedulerPersistenceConstants.sharedPresetID)
        // Parameter sets are immutable rows; decode only identifiers not seen.
        let ids = Set(try query("SELECT id FROM fsrs_parameter_sets;").compactMap {
            ($0["id"] as? String).flatMap(UUID.init(uuidString:))
        })
        if ids != projection.parameterSetIDs {
            projection.weights = Dictionary(
                try fetchFSRSParameterSets().map { ($0.id, $0.weights) }, uniquingKeysWith: { a, _ in a })
            projection.parameterSetIDs = ids
        }
        let cohorts = Dictionary(uniqueKeysWithValues: try fetchSchedulerCohorts().map { ($0.id, $0) })
        let inputs = StatisticsLibraryProjection.EntryInputs(
            deckLimits: deckLimits, templates: templateLookup, preset: preset, weights: projection.weights,
            cohortParameters: cohorts.mapValues(\.activeParameterSetID),
            global: cohorts[SchedulerPersistenceConstants.globalCohortID]?.activeParameterSetID)
        let changed = projection.pendingEntryCards
        projection.pendingEntryCards = []
        if !rebuildingAll, inputs == projection.entryInputs {
            var membershipChanged = false
            for id in changed {
                let entry = projection.cards[id].flatMap { statisticsEntry(for: $0, projection: projection, inputs: inputs) }
                switch (projection.entryIndex[id], entry) {
                case let (index?, entry?): projection.entries[index] = entry
                case (nil, nil): break
                default: membershipChanged = true
                }
            }
            guard membershipChanged else { return }
        }
        projection.entryInputs = inputs
        let ordered = projection.cards.values.sorted { $0.id.uuidString < $1.id.uuidString }
        projection.entries = ordered.compactMap { statisticsEntry(for: $0, projection: projection, inputs: inputs) }
        projection.entryIndex = Dictionary(
            uniqueKeysWithValues: projection.entries.enumerated().map { ($0.element.card.id, $0.offset) })
    }

    private func statisticsEntry(
        for card: Card, projection: StatisticsLibraryProjection, inputs: StatisticsLibraryProjection.EntryInputs
    ) -> StatisticsCard? {
        guard let type = projection.itemTypeIDs[card.itemID] else { return nil }
        let preset = inputs.preset
        let weights =
            card.memoryParameterSetID.flatMap { inputs.weights[$0] } ?? preset?
            .activeParameterSetID.flatMap { inputs.weights[$0] }
            ?? FSRSScheduler.Parameters.defaultWeights
        let activeID =
            projection.assignments[card.id].flatMap { inputs.cohortParameters[$0.cohortID] ?? nil } ?? inputs.global
            ?? preset?.activeParameterSetID
        let futureWeights = activeID.flatMap { inputs.weights[$0] } ?? FSRSScheduler.Parameters.defaultWeights
        return StatisticsCard(
            card: card, itemTypeID: type, interaction: inputs.templates[card.templateID] ?? "Unknown",
            maintaining: projection.maintaining.contains(card.id),
            parameters: .init(
                weights: weights, requestRetention: preset?.desiredRetention ?? 0.9,
                maximumInterval: preset?.maximumIntervalDays ?? 36500),
            newCardsPerDay: card.deckID.flatMap { inputs.deckLimits[$0] },
            forecastParameters: .init(
                weights: futureWeights, requestRetention: preset?.desiredRetention ?? 0.9,
                maximumInterval: preset?.maximumIntervalDays ?? 36500),
            orderedWork: projection.orderedItems.contains(card.itemID))
    }

    // MARK: Reads

    private func readStatisticsActiveLogs(cardIDs: Set<UUID>?) throws -> [UUID: [ReviewLog]] {
        var logs: [UUID: [ReviewLog]] = [:]
        func read(_ sql: String, _ bindings: [Binding]) throws {
            // Rows are collected, decoded in parallel, then validated in
            // order, so the first invalid row is still the one reported.
            var rows: [(id: UUID?, cardID: UUID?, sequence: Int64?, bytes: Data?)] = []
            try forEachRow(sql, bindings: bindings) { row in
                rows.append((
                    (row["id"] as? String).flatMap(UUID.init(uuidString:)),
                    (row["card_id"] as? String).flatMap(UUID.init(uuidString:)),
                    row["sequence"] as? Int64, payload(row, "log")))
            }
            let decoded = StatisticsParallelDecoding.decode(ReviewLog.self, rows.map { $0.bytes ?? Data() })
            for (row, log) in zip(rows, decoded) {
                guard row.bytes != nil, let sequence = row.sequence, let log,
                    log.id == row.id, log.cardID == row.cardID
                else { throw MaturityReadError.invalidReview(row.id) }
                statisticsCache.readStatistics.decodedReviews += 1
                logs[log.cardID, default: []].append(log.withSequence(sequence))
            }
        }
        guard let cardIDs else {
            try read(Self.activeLogSQL(filter: ""), [])
            return logs
        }
        // Each card's logs come from one chunk, so their order is preserved.
        for chunk in Self.statisticsChunks(cardIDs.map(\.uuidString)) {
            try read(
                Self.activeLogSQL(filter: "AND review_logs.card_id IN (\(Self.placeholders(chunk.count)))"),
                chunk.map { .text($0) })
        }
        return logs
    }

    private func statisticsMaintaining(_ card: Card, logs: [ReviewLog]?) -> Bool {
        var evidence = CardMaturityEvidence()
        for log in logs ?? [] { evidence.observe(log) }
        return CardMaturityStatus.evaluate(card: card, evidence: evidence) == .maintaining
    }

    private func applyStatisticsItemRow(_ row: [String: Any?], to projection: inout StatisticsLibraryProjection) {
        guard let id = (row["id"] as? String).flatMap(UUID.init(uuidString:)),
            let type = (row["item_type_id"] as? String).flatMap(UUID.init(uuidString:))
        else { return }
        projection.liveItems.insert(id)
        projection.itemTypeIDs[id] = type
        projection.itemDecks[id] = (row["deck_id"] as? String).flatMap(UUID.init(uuidString:))
    }

    private func statisticsOrderedItems(itemIDs: Set<UUID>) throws -> Set<UUID> {
        Set(try studyRelations(itemIDs: itemIDs).compactMap { $0.value.work == nil ? nil : $0.key })
    }

    private func statisticsDeletedItems() throws -> Set<UUID> {
        Set(
            try query(
                "SELECT resource_id FROM resource_revisions WHERE resource_type='item' AND is_deleted=1;"
            ).compactMap { ($0["resource_id"] as? String).flatMap(UUID.init(uuidString:)) })
    }

    private func statisticsAssignmentFingerprint() throws -> StatisticsLibraryProjection.AssignmentFingerprint {
        let row = try query(
            "SELECT COUNT(*) AS count, TOTAL(updated_at) AS updated, TOTAL(history_origin) AS origin FROM scheduler_card_history;"
        ).first
        return .init(
            count: row?["count"] as? Int64 ?? 0, updatedTotal: row?["updated"] as? Double ?? 0,
            originTotal: row?["origin"] as? Double ?? 0)
    }

    private func decodeStatisticsAssignment(_ row: [String: Any?]) -> SchedulerCardHistory? {
        guard let card = (row["card_id"] as? String).flatMap(UUID.init(uuidString:)),
            let cohort = (row["cohort_id"] as? String).flatMap(UUID.init(uuidString:)),
            let type = (row["item_type_id_at_assignment"] as? String).flatMap(UUID.init(uuidString:)),
            let template = (row["template_id_at_assignment"] as? String).flatMap(UUID.init(uuidString:)),
            let updatedAt = row["updated_at"] as? Double
        else { return nil }
        return SchedulerCardHistory(
            cardID: card, cohortID: cohort, itemTypeIDAtAssignment: type, templateIDAtAssignment: template,
            historyOrigin: (row["history_origin"] as? Double).map(Date.init(timeIntervalSince1970:)),
            updatedAt: Date(timeIntervalSince1970: updatedAt))
    }

    private func statisticsIntroductionFingerprint() throws -> StatisticsLibraryProjection.IntroductionFingerprint {
        let row = try query(
            "SELECT COUNT(*) AS count, COALESCE(MAX(rowid), 0) AS maximum FROM new_card_introductions;"
        ).first
        return .init(count: row?["count"] as? Int64 ?? 0, maximumRowID: row?["maximum"] as? Int64 ?? 0)
    }

    /// Distinct (card, deck, study day) introductions, as the full query
    /// returned them, appended in row order.
    private func appendStatisticsIntroductions(
        to projection: inout StatisticsLibraryProjection, afterRowID: Int64?
    ) throws {
        let filter = afterRowID == nil ? "" : " WHERE new_card_introductions.rowid > ?"
        let rows = try query(
            "SELECT review_logs.card_id, new_card_introductions.deck_id, new_card_introductions.study_day FROM new_card_introductions JOIN review_logs ON review_logs.id=new_card_introductions.review_log_id\(filter) ORDER BY new_card_introductions.rowid;",
            bindings: afterRowID.map { [.int($0)] } ?? [])
        for row in rows {
            guard let card = (row["card_id"] as? String).flatMap(UUID.init(uuidString:)),
                let day = row["study_day"] as? String
            else { continue }
            let deck = (row["deck_id"] as? String).flatMap(UUID.init(uuidString:))
            let key = card.uuidString + "|" + (deck?.uuidString ?? "") + "|" + day
            guard projection.introductionKeys.insert(key).inserted else { continue }
            projection.introductions.append(.init(cardID: card, deckID: deck, studyDay: day))
        }
    }

    private static func statisticsChunks(_ values: some Collection<String>) -> [[String]] {
        let ordered = values.sorted()
        return stride(from: 0, to: ordered.count, by: 500).map {
            Array(ordered[$0..<min($0 + 500, ordered.count)])
        }
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ",")
    }
}

/// Decodes independent JSON payloads across cores. A first statistics read
/// decodes the whole evidence history (hundreds of thousands of rows), which
/// took seconds on one thread. Results keep the input order, so callers see
/// exactly what a sequential decode would produce.
enum StatisticsParallelDecoding {
    /// Rows per batch. Bounds the raw payload bytes held at once.
    static let batchSize = 20_000
    /// Below this, a sequential decode is cheaper than dispatching.
    static let minimumParallelCount = 512

    /// Decodes each payload, returning nil for one that does not decode.
    static func decode<T: Decodable & Sendable>(_ type: T.Type, _ payloads: [Data]) -> [T?] {
        guard payloads.count >= minimumParallelCount else {
            let decoder = JSONDecoder()
            return payloads.map { try? decoder.decode(type, from: $0) }
        }
        let chunks = min(ProcessInfo.processInfo.activeProcessorCount * 2, payloads.count / 256)
        let chunkSize = (payloads.count + chunks - 1) / chunks
        var results = [T?](repeating: nil, count: payloads.count)
        results.withUnsafeMutableBufferPointer { buffer in
            // Each chunk writes only its own disjoint slice of the buffer.
            let output = UnsafeSendableBuffer(base: buffer.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
                let decoder = JSONDecoder()
                let start = chunk * chunkSize
                let end = min(payloads.count, start + chunkSize)
                guard start < end else { return }
                for index in start..<end {
                    (output.base + index).pointee = try? decoder.decode(type, from: payloads[index])
                }
            }
        }
        return results
    }

    private struct UnsafeSendableBuffer<T>: @unchecked Sendable {
        let base: UnsafeMutablePointer<T?>
    }
}
