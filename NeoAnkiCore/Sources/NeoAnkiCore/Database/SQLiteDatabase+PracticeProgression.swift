import Foundation

/// Practice progression in the scheduler: the derived `study_practice_cards`
/// projection, its eligibility SQL, and replayed setup states.
///
/// Lock state is never stored as an authored fact. The projection is a cache
/// of `PracticeProgression.evaluate` over each item's valid reviews
/// (unreverted, at or after the card's scheduling origin: the same evidence
/// the shared sibling rule reads), refreshed lazily for the items the triggers
/// in `Schema.studyPracticeStatements` recorded.
extension SQLiteDatabase {
    /// Replay inputs for some items: their cards and valid reviews.
    struct PracticeEvidence {
        struct Setup: Hashable {
            let itemID: UUID
            let templateID: UUID
        }

        var cards: [Setup: [(id: UUID, rowSelections: [CardRowSelection])]] = [:]
        var reviews: [UUID: [PracticeProgression.Review]] = [:]
        /// Earliest valid review per card, including undecodable logs.
        var firstReviewedAt: [UUID: Double] = [:]

        func inputs(itemID: UUID, templateID: UUID) -> [PracticeProgression.CardInput] {
            (cards[Setup(itemID: itemID, templateID: templateID)] ?? []).map {
                PracticeProgression.CardInput(id: $0.id, rowSelections: $0.rowSelections, reviews: reviews[$0.id] ?? [])
            }
        }
    }

    // MARK: - Projection refresh

    /// The item type's Card Setups with progression or a practice allowance.
    static func practiceTemplates(in type: ItemType) -> [Template] {
        type.templates.filter(PracticeProgression.applies(to:))
    }

    /// Refreshes the projection for `changedItems` plus the items the triggers
    /// recorded; nil rebuilds every item of a type with a practice setup.
    /// Runs inside `refreshStudyRelationsIfNeeded`'s savepoint.
    func refreshPracticeCards(types: [UUID: ItemType], changedItems: Set<UUID>?) throws {
        var itemIDs = changedItems
        if var ids = itemIDs {
            let limit = Self.incrementalStudyRelationLimit
            let rows = try query("SELECT DISTINCT item_id FROM study_practice_dirty_items LIMIT \(limit + 1);")
            ids.formUnion(rows.compactMap { ($0["item_id"] as? String).flatMap(UUID.init(uuidString:)) })
            itemIDs = rows.count > limit || ids.count > limit ? nil : ids
        }
        let practiceTypeIDs = Set(types.values.filter { !Self.practiceTemplates(in: $0).isEmpty }.map(\.id))
        if let ids = itemIDs {
            let ordered = ids.map(\.uuidString).sorted()
            var records: [PersistedItem] = []
            for start in stride(from: 0, to: ordered.count, by: 500) {
                let chunk = Array(ordered[start..<min(start + 500, ordered.count)])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                try execute("DELETE FROM study_practice_cards WHERE item_id IN (\(placeholders));",
                            bindings: chunk.map { .text($0) })
                guard !practiceTypeIDs.isEmpty else { continue }
                // Only items of a practice type are decoded and replayed.
                let types = practiceTypeIDs.map { "'\($0.uuidString)'" }.sorted().joined(separator: ",")
                let matching = try query(
                    "SELECT id FROM items WHERE id IN (\(placeholders)) AND item_type_id IN (\(types));",
                    bindings: chunk.map { .text($0) })
                let matchingIDs = Set(matching.compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) })
                if !matchingIDs.isEmpty { records += try fetchItems(ids: matchingIDs) }
            }
            try insertPracticeRows(for: records, types: types)
        } else {
            try execute("DELETE FROM study_practice_cards;")
            practiceFullRebuildCount += 1
            var records: [PersistedItem] = []
            for typeID in practiceTypeIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
                records += try fetchItems(itemTypeID: typeID)
            }
            try insertPracticeRows(for: records, types: types)
        }
        try execute("DELETE FROM study_practice_dirty_items;")
        try execute("UPDATE study_practice_state SET dirty = 0 WHERE singleton = 1 AND dirty = 1;")
    }

    private func insertPracticeRows(for records: [PersistedItem], types: [UUID: ItemType]) throws {
        lastPracticeRefreshItemCount = records.count
        for start in stride(from: 0, to: records.count, by: 200) {
            let chunk = records[start..<min(start + 200, records.count)]
            var templateIDs: Set<UUID> = []
            for record in chunk {
                templateIDs.formUnion(types[record.item.itemTypeID].map { Self.practiceTemplates(in: $0).map(\.id) } ?? [])
            }
            let evidence = try practiceEvidence(itemIDs: Set(chunk.map(\.item.id)), templateIDs: templateIDs)
            for record in chunk {
                guard let type = types[record.item.itemTypeID] else { continue }
                let item = record.item
                // Shared families (Context Examples, vocabulary terms) and
                // ordered works keep their own introduction rules; only an
                // item that is its own family can use a practice allowance.
                let ownFamily = StudyCardRelation.family(for: item) == "item:\(item.id.uuidString)"
                    && !Self.isOrderedWorkType(type)
                for template in Self.practiceTemplates(in: type) {
                    let inputs = evidence.inputs(itemID: item.id, templateID: template.id)
                    guard !inputs.isEmpty else { continue }
                    let state = PracticeProgression.evaluate(template: template, type: type, item: item, cards: inputs)
                    let limit = (template.cardCreation ?? CardCreation()).introductionLimit
                    let grouped = ownFamily && limit.isPracticeAllowance
                    let allowance: Binding = grouped ? limit.dailyCap.map { .int(Int64(max($0, 0))) } ?? .null : .null
                    for card in inputs {
                        guard let cardState = state.cards[card.id] else { continue }
                        try execute(
                            """
                            INSERT OR REPLACE INTO study_practice_cards (
                                card_id, item_id, template_id, practice_group, daily_allowance,
                                locked, introduction_rank, first_reviewed_at
                            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                            """,
                            bindings: [
                                .text(card.id.uuidString), .text(item.id.uuidString), .text(template.id.uuidString),
                                .int(grouped ? 1 : 0), allowance, .int(cardState.isLocked ? 1 : 0),
                                cardState.isLocked || cardState.introductionRank == Int.max
                                    ? .null : .int(Int64(cardState.introductionRank)),
                                evidence.firstReviewedAt[card.id].map(Binding.double) ?? .null,
                            ]
                        )
                    }
                }
            }
        }
    }

    /// Cards of `templateIDs` on `itemIDs` with their valid reviews.
    func practiceEvidence(itemIDs: Set<UUID>, templateIDs: Set<UUID>) throws -> PracticeEvidence {
        var evidence = PracticeEvidence()
        guard !itemIDs.isEmpty, !templateIDs.isEmpty else { return evidence }
        let items = itemIDs.map(\.uuidString).sorted()
        // Canonical UUID text contains no SQL metacharacters.
        let templates = templateIDs.map { "'\($0.uuidString)'" }.sorted().joined(separator: ",")
        for start in stride(from: 0, to: items.count, by: 500) {
            let chunk = Array(items[start..<min(start + 500, items.count)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let bindings = chunk.map { Binding.text($0) }
            for row in try query(
                """
                SELECT id, item_id, template_id, row_selections FROM cards
                WHERE item_id IN (\(placeholders)) AND template_id IN (\(templates));
                """, bindings: bindings) {
                guard let id = (row["id"] as? String).flatMap(UUID.init(uuidString:)),
                      let itemID = (row["item_id"] as? String).flatMap(UUID.init(uuidString:)),
                      let templateID = (row["template_id"] as? String).flatMap(UUID.init(uuidString:)) else { continue }
                let selections = try payload(row, "row_selections").map { try decode([CardRowSelection].self, from: $0) } ?? []
                evidence.cards[.init(itemID: itemID, templateID: templateID), default: []].append((id, selections))
            }
            for row in try query(
                """
                SELECT logs.id, logs.card_id, logs.reviewed_at, logs.sequence, logs.log
                FROM cards INDEXED BY idx_cards_item_id
                CROSS JOIN review_logs AS logs INDEXED BY idx_review_logs_card_id ON logs.card_id = cards.id
                WHERE cards.item_id IN (\(placeholders)) AND cards.template_id IN (\(templates))
                  AND (cards.scheduling_history_origin IS NULL OR logs.reviewed_at >= cards.scheduling_history_origin)
                  AND NOT EXISTS (SELECT 1 FROM review_reverts WHERE review_log_id = logs.id);
                """, bindings: bindings) {
                guard let id = (row["id"] as? String).flatMap(UUID.init(uuidString:)),
                      let cardID = (row["card_id"] as? String).flatMap(UUID.init(uuidString:)),
                      let reviewedAt = row["reviewed_at"] as? Double else { continue }
                evidence.firstReviewedAt[cardID] = min(evidence.firstReviewedAt[cardID] ?? reviewedAt, reviewedAt)
                guard let data = payload(row, "log"), let log = try? decode(ReviewLog.self, from: data) else { continue }
                evidence.reviews[cardID, default: []].append(.init(
                    id: id, reviewedAt: Date(timeIntervalSince1970: reviewedAt),
                    sequence: row["sequence"] as? Int64, rating: log.rating))
            }
        }
        return evidence
    }

    // MARK: - Eligibility

    func hasPracticeCards() throws -> Bool {
        guard studyPracticeReady else { return false }
        return try !query("SELECT 1 FROM study_practice_cards LIMIT 1;").isEmpty
    }

    /// Keeps a relative out of the shared family rule: cards with a practice
    /// allowance form their own group, and a locked stage holds nobody back.
    static func practiceRelativeExclusion(_ alias: String) -> String {
        """

                      AND NOT EXISTS (SELECT 1 FROM study_practice_cards AS practice_relative
                                      WHERE practice_relative.card_id = \(alias).id
                                        AND (practice_relative.practice_group = 1 OR practice_relative.locked = 1))
        """
    }

    /// New-card eligibility with practice cards. A locked card is never a
    /// candidate. A card in a practice group passes the item allowance
    /// instead of the shared `family` rule; every other card keeps `family`.
    ///
    /// All lookups are bounded by one item and Card Setup: the classification
    /// and the allowance row are primary-key reads, first grades today are a
    /// range of `idx_study_practice_first`, and earlier waiting cards are a
    /// range of `idx_study_practice_rank` with a primary-key read of each.
    /// Within one item every card shares the deck and template, so the peer
    /// count needs no scope or usability check of its own.
    static func practiceEligibilitySQL(family: String, start: Double, end: Double, instant: Double) -> String {
        """
        CASE COALESCE((
            SELECT CASE WHEN practice_state.locked = 1 THEN 2 WHEN practice_state.practice_group = 1 THEN 1 ELSE 0 END
            FROM study_practice_cards AS practice_state WHERE practice_state.card_id = cards.id
        ), 0)
        WHEN 0 THEN (\(family))
        WHEN 1 THEN EXISTS (
            SELECT 1 FROM study_practice_cards AS practice
            WHERE practice.card_id = cards.id
              AND \(practiceAllowanceSQL("practice", start: start, end: end, instant: instant))
        )
        ELSE 0 END
        """
    }

    /// True while the item allowance has room for the card `practice`:
    /// first grades in its group this study day plus earlier-ranked unlocked
    /// new cards still waiting stay below the allowance. The rank shortcut
    /// avoids the peer scan for cards inside the allowance window, because
    /// a card never has more earlier waiting peers than its rank.
    static func practiceAllowanceSQL(_ practice: String, start: Double, end: Double, instant: Double) -> String {
        let firstGrades = practiceFirstGradesSQL(practice, start: start, end: end)
        let earlierWaiting = practiceEarlierWaitingSQL(practice, start: start, end: end, instant: instant)
        return """
            (\(practice).daily_allowance IS NULL
             OR \(practice).introduction_rank + \(firstGrades) < \(practice).daily_allowance
             OR \(firstGrades) + \(earlierWaiting) < \(practice).daily_allowance)
            """
    }

    /// Cards of the group whose first valid grade falls in this study day.
    static func practiceFirstGradesSQL(_ practice: String, start: Double, end: Double) -> String {
        """
        (SELECT COUNT(*) FROM study_practice_cards AS practice_first INDEXED BY idx_study_practice_first
         WHERE practice_first.item_id = \(practice).item_id AND practice_first.template_id = \(practice).template_id
           AND practice_first.first_reviewed_at >= \(start) AND practice_first.first_reviewed_at < \(end))
        """
    }

    /// Unlocked, unsuspended, due new cards of the group ranked before `practice`.
    static func practiceEarlierWaitingSQL(_ practice: String, start: Double, end: Double, instant: Double) -> String {
        """
        (SELECT COUNT(*) FROM study_practice_cards AS practice_peer INDEXED BY idx_study_practice_rank
         CROSS JOIN cards AS peer_card ON peer_card.id = practice_peer.card_id
         WHERE practice_peer.item_id = \(practice).item_id AND practice_peer.template_id = \(practice).template_id
           AND practice_peer.introduction_rank < \(practice).introduction_rank
           AND practice_peer.locked = 0
           AND peer_card.phase = 'new' AND peer_card.is_suspended = 0 AND peer_card.due_at <= \(instant)
           AND (practice_peer.first_reviewed_at IS NULL OR practice_peer.first_reviewed_at < \(start)
                OR practice_peer.first_reviewed_at >= \(end)))
        """
    }

    /// Why each card can or cannot enter Study now in `scope`. Two queries
    /// per batch of up to 500 cards: one classifies each card with the same
    /// predicates as eligibility (primary-key and per-item index lookups),
    /// and one runs the scope's eligibility query once for the deck limits.
    /// A single card uses the bounded one-card admission check instead.
    /// Cards that do not exist are `.other`.
    func practiceAdmission(cardIDs: [UUID], scope: CardScope, asOf now: Date, studyDay: String)
        throws -> [UUID: PracticeAdmissionReason] {
        let ids = Array(Set(cardIDs)).map(\.uuidString).sorted()
        guard !ids.isEmpty else { return [:] }
        return try inReadTransaction {
            let scope = try scope == .allDecksStudy ? allDecksStudyScope() : scope
            let clock = try practiceClock(now)
            let practice = try hasPracticeCards()
            let family = try newFamilyEligibilitySQL(scope: scope, asOf: now)
            let filter = scopeClause(scope, column: "cards.deck_id")
            let practiceColumns = practice ? """
                practice.locked AS practice_locked, practice.practice_group AS practice_group,
                practice.daily_allowance AS daily_allowance,
                \(Self.practiceFirstGradesSQL("practice", start: clock.start, end: clock.end)) AS first_grades
                """ : "NULL AS practice_locked, NULL AS practice_group, NULL AS daily_allowance, 0 AS first_grades"
            let practiceJoin = practice ? "LEFT JOIN study_practice_cards AS practice ON practice.card_id = cards.id" : ""
            var result: [UUID: PracticeAdmissionReason] = [:]
            for start in stride(from: 0, to: ids.count, by: 500) {
                let chunk = Array(ids[start..<min(start + 500, ids.count)])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                let rows = try query(
                    """
                    SELECT cards.id, cards.phase, cards.is_suspended, cards.due_at <= ? AS is_due,
                           \(usableStudyCardSQL()) AS is_usable, (\(filter.sql)) AS in_scope,
                           \(practiceColumns),
                           CASE WHEN cards.phase = 'new' THEN (\(family)) ELSE 0 END AS item_rule
                    FROM cards \(practiceJoin)
                    WHERE cards.id IN (\(placeholders));
                    """,
                    bindings: [.double(clock.instant)] + filter.bindings + chunk.map { .text($0) })
                var admitted: Set<String> = []
                if chunk.count == 1, let id = UUID(uuidString: chunk[0]) {
                    if let restriction = try newAdmissionCandidates(for: id) {
                        let eligible = try eligibleDueCardsCTE(scope: scope, asOf: now, studyDay: studyDay,
                                                               candidateRestriction: restriction)
                        if try !query(eligible.sql + " SELECT 1 FROM eligible_due WHERE id = ? AND phase = 'new' LIMIT 1;",
                                      bindings: eligible.bindings + [.text(chunk[0])]).isEmpty { admitted.insert(chunk[0]) }
                    }
                } else {
                    let eligible = try countedEligibleDueCardsCTE(scope: scope, asOf: now, studyDay: studyDay, countsOnly: true)
                    admitted = Set(try query(
                        eligible.sql + " SELECT id FROM eligible_due WHERE phase = 'new' AND id IN (\(placeholders));",
                        bindings: eligible.bindings + chunk.map { .text($0) }).compactMap { $0["id"] as? String })
                }
                for row in rows {
                    guard let text = row["id"] as? String, let id = UUID(uuidString: text) else { continue }
                    let reason: PracticeAdmissionReason
                    if row["practice_locked"] as? Int64 == 1 {
                        reason = .locked
                    } else if row["phase"] as? String != "new" {
                        reason = .notNew
                    } else if row["is_suspended"] as? Int64 != 0 || row["is_due"] as? Int64 != 1
                                || row["is_usable"] as? Int64 != 1 || row["in_scope"] as? Int64 != 1 {
                        reason = .other
                    } else if admitted.contains(text) {
                        reason = .availableNow
                    } else if row["item_rule"] as? Int64 == 1 {
                        reason = .deckLimit
                    } else if row["practice_group"] as? Int64 == 1, let allowance = row["daily_allowance"] as? Int64 {
                        reason = (row["first_grades"] as? Int64 ?? 0) >= allowance ? .itemAllowanceUsed : .otherVariationsFirst
                    } else {
                        // Held by the shared family rule, including one-per-day progression setups.
                        reason = .other
                    }
                    result[id] = reason
                }
            }
            for id in cardIDs where result[id] == nil { result[id] = .other }
            return result
        }
    }

    private func practiceClock(_ now: Date) throws -> (start: Double, end: Double, instant: Double) {
        let rollover = try studyDayRollover()
        let start = StudyDay.start(for: now, rolloverMinutes: rollover).timeIntervalSince1970
        let end = StudyDay.nextRollover(after: now, rolloverMinutes: rollover).timeIntervalSince1970
        let instant = now.timeIntervalSince1970
        guard start.isFinite, end.isFinite, instant.isFinite else { throw DatabaseError.queryFailed("Invalid study clock.") }
        return (start, end, instant)
    }

    /// Locked practice cards in scope, and unlocked new practice-group cards
    /// that only their item allowance keeps out of today's study. Suspended
    /// and unusable cards are not counted; the deck limit is not applied.
    func practiceIntroductionCounts(scope: CardScope, asOf now: Date) throws -> (waiting: Int, locked: Int) {
        try inReadTransaction {
            let scope = try scope == .allDecksStudy ? allDecksStudyScope() : scope
            guard try hasPracticeCards() else { return (0, 0) }
            let clock = try practiceClock(now)
            let filter = scopeClause(scope, column: "cards.deck_id")
            let allowance = Self.practiceAllowanceSQL("practice", start: clock.start, end: clock.end, instant: clock.instant)
            let row = try query(
                """
                SELECT
                    COALESCE(SUM(CASE WHEN practice.locked = 1 THEN 1 ELSE 0 END), 0) AS locked,
                    COALESCE(SUM(CASE
                        WHEN practice.locked = 0 AND practice.practice_group = 1
                             AND cards.phase = 'new' AND cards.due_at <= ? AND NOT \(allowance) THEN 1
                        ELSE 0 END), 0) AS waiting
                FROM study_practice_cards AS practice
                CROSS JOIN cards ON cards.id = practice.card_id
                WHERE cards.is_suspended = 0 AND \(usableStudyCardSQL()) AND \(filter.sql);
                """,
                bindings: [.double(clock.instant)] + filter.bindings
            ).first
            return (Int(row?["waiting"] as? Int64 ?? 0), Int(row?["locked"] as? Int64 ?? 0))
        }
    }

    // MARK: - Queue order

    /// Within each item's practice setup, new cards keep their slots but
    /// appear in introduction order: first stages in authored variation order,
    /// then earned stages in unlock order. Other cards are untouched.
    func orderPracticeIntroductions(in cards: inout [Card]) throws {
        let newIDs = cards.filter { $0.memory.phase == .new }.map(\.id.uuidString)
        guard newIDs.count > 1, try hasPracticeCards() else { return }
        var ranks: [UUID: (group: String, rank: Int64)] = [:]
        for start in stride(from: 0, to: newIDs.count, by: 500) {
            let chunk = Array(newIDs[start..<min(start + 500, newIDs.count)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            for row in try query(
                """
                SELECT card_id, item_id, template_id, introduction_rank FROM study_practice_cards
                WHERE card_id IN (\(placeholders)) AND introduction_rank IS NOT NULL;
                """, bindings: chunk.map { .text($0) }) {
                guard let id = (row["card_id"] as? String).flatMap(UUID.init(uuidString:)),
                      let item = row["item_id"] as? String, let template = row["template_id"] as? String,
                      let rank = row["introduction_rank"] as? Int64 else { continue }
                ranks[id] = ("\(item)|\(template)", rank)
            }
        }
        guard ranks.count > 1 else { return }
        let slots = Dictionary(grouping: cards.indices.filter { cards[$0].memory.phase == .new && ranks[cards[$0].id] != nil },
                               by: { ranks[cards[$0].id]!.group })
        for indices in slots.values where indices.count > 1 {
            let ordered = indices.map { cards[$0] }.sorted { ranks[$0.id]!.rank < ranks[$1.id]!.rank }
            for (index, card) in zip(indices, ordered) { cards[index] = card }
        }
    }

    // MARK: - Setup states

    /// Replayed states of the item's practice setups, in setup order; only
    /// `templateID` when given. Reads current cards and valid reviews.
    func practiceSetupStates(itemID: UUID, templateID: UUID? = nil) throws -> [PracticeSetupState] {
        try inReadTransaction(refreshRelations: false) {
            guard let record = try fetchItem(id: itemID),
                  let type = try fetchItemType(id: record.item.itemTypeID) else { return [] }
            let templates = Self.practiceTemplates(in: type).filter { templateID == nil || $0.id == templateID }
            guard !templates.isEmpty else { return [] }
            let evidence = try practiceEvidence(itemIDs: [itemID], templateIDs: Set(templates.map(\.id)))
            return templates.map { template in
                PracticeProgression.evaluate(template: template, type: type, item: record.item,
                                             cards: evidence.inputs(itemID: itemID, templateID: template.id))
            }
        }
    }

    func practiceSetupState(cardID: UUID) throws -> PracticeSetupState? {
        try inReadTransaction(refreshRelations: false) {
            guard let row = try query("SELECT item_id, template_id FROM cards WHERE id = ? LIMIT 1;",
                                      bindings: [.text(cardID.uuidString)]).first,
                  let itemID = (row["item_id"] as? String).flatMap(UUID.init(uuidString:)),
                  let templateID = (row["template_id"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
            return try practiceSetupStates(itemID: itemID, templateID: templateID).first
        }
    }
}
