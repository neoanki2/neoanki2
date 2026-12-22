import Foundation

/// Infinite Study's Extra Study layer: pulled-forward reviews, the slot
/// balance derived from today's saved grades, and the deck mix of extra
/// introductions. See `docs/proposals/infinite-study.md`.
extension SQLiteDatabase {
    private struct StudyDayBounds {
        let rollover: Int
        let key: String
        let start: Date
        let end: Date

        init(asOf now: Date, rollover: Int) {
            self.rollover = rollover
            key = StudyDay.key(for: now, rolloverMinutes: rollover)
            start = StudyDay.start(for: now, rolloverMinutes: rollover)
            end = StudyDay.nextRollover(after: now, rolloverMinutes: rollover)
        }
    }

    func infiniteStudyNext(
        scope: DeckScope, asOf now: Date, afterIntroduction: Bool
    ) throws -> (next: InfiniteStudy.Next<Card>, slots: Int) {
        try inReadTransaction {
            let resolved = try extraStudyScope(scope)
            let day = StudyDayBounds(asOf: now, rollover: try studyDayRollover())
            let slots = try infiniteStudySlots(day: day)
            if !afterIntroduction, slots >= InfiniteStudy.slotsPerIntroduction,
               let card = try nextExtraIntroduction(scope: resolved, day: day, asOf: now) {
                return (.introduction(card), slots)
            }
            let candidates = pullForwardCandidates(scope: resolved, day: day)
            let lateness = "(? - last_review_at) / (due_at - last_review_at)"
            let instant = Binding.double(now.timeIntervalSince1970)
            if let row = try query(
                "\(candidates.sql) AND \(lateness) >= ? ORDER BY \(lateness) DESC, due_at, id LIMIT 1;",
                bindings: candidates.bindings + [instant, .double(InfiniteStudy.pullForwardMinimum), instant]
            ).first {
                return (.review(try decodeCard(from: row)), slots)
            }
            return (.wait(until: try nextInfiniteStudyChange(scope: resolved, day: day, asOf: now)), slots)
        }
    }

    func infiniteStudySlots(asOf now: Date) throws -> Int {
        try infiniteStudySlots(day: StudyDayBounds(asOf: now, rollover: try studyDayRollover()))
    }

    /// Earned minus spent, from today's saved, unreverted grades, so undo,
    /// retries, and sync need no extra state. Only a card's first grade of the
    /// day earns: it was due after today and is now due after the day it was due on.
    private func infiniteStudySlots(day: StudyDayBounds) throws -> Int {
        let rows = try query(
            """
            SELECT logs.card_id, logs.log, logs.memory_before
            FROM review_logs AS logs
            WHERE logs.reviewed_at >= ? AND logs.reviewed_at < ?
              AND NOT EXISTS (SELECT 1 FROM review_reverts WHERE review_reverts.review_log_id = logs.id)
            ORDER BY logs.reviewed_at, logs.sequence;
            """,
            bindings: [.double(day.start.timeIntervalSince1970), .double(day.end.timeIntervalSince1970)]
        )
        var slots = 0
        var gradedCards: Set<String> = []
        for row in rows {
            guard let cardID = row["card_id"] as? String, let logData = payload(row, "log") else { continue }
            let log = try decode(ReviewLog.self, from: logData)
            if log.spendsExtraStudySlots == true { slots -= InfiniteStudy.slotsPerIntroduction }
            guard gradedCards.insert(cardID).inserted, let beforeData = payload(row, "memory_before"),
                  let after = log.schedulingAudit?.memoryAfter else { continue }
            let before = try decode(MemoryState.self, from: beforeData)
            if before.phase != .new, before.due >= day.end,
               after.due >= StudyDay.nextRollover(after: before.due, rolloverMinutes: day.rollover) {
                slots += 1
            }
        }
        return slots
    }

    /// Reviews due after today that were not reviewed today. The lateness
    /// minimum is applied by the caller.
    private func pullForwardCandidates(scope: CardScope, day: StudyDayBounds) -> (sql: String, bindings: [Binding]) {
        let filter = scopeClause(scope, column: "cards.deck_id")
        return ("""
            WITH timed AS (
                SELECT cards.*, json_extract(CAST(cards.memory AS TEXT), '$.lastReview')
                    + \(Date.timeIntervalBetween1970AndReferenceDate) AS last_review_at
                FROM cards
                WHERE cards.phase != 'new' AND cards.is_suspended = 0 AND cards.due_at >= ?
                  AND \(filter.sql) AND \(usableStudyCardSQL())
            )
            SELECT * FROM timed WHERE last_review_at < ? AND due_at > last_review_at
            """, [.double(day.end.timeIntervalSince1970)] + filter.bindings + [.double(day.start.timeIntervalSince1970)])
    }

    /// The earliest of the next due review, the next review reaching the
    /// lateness minimum, and rollover, when new limits apply.
    private func nextInfiniteStudyChange(scope: CardScope, day: StudyDayBounds, asOf now: Date) throws -> Date {
        let candidates = pullForwardCandidates(scope: scope, day: day)
        let ready = try query(
            "SELECT MIN(last_review_at + ? * (due_at - last_review_at)) AS at FROM (\(candidates.sql));",
            bindings: [.double(InfiniteStudy.pullForwardMinimum)] + candidates.bindings
        ).first?["at"] as? Double
        let filter = scopeClause(scope, column: "cards.deck_id")
        let due = try query(
            """
            SELECT MIN(cards.due_at) AS at FROM cards
            WHERE cards.phase != 'new' AND cards.is_suspended = 0 AND cards.due_at > ?
              AND \(filter.sql) AND \(usableStudyCardSQL());
            """,
            bindings: [.double(now.timeIntervalSince1970)] + filter.bindings
        ).first?["at"] as? Double
        return ([ready, due].compactMap { $0 }.map(Date.init(timeIntervalSince1970:)) + [day.end]).min() ?? day.end
    }

    /// Follows today's regular introductions, counted like the daily limits:
    /// the deck furthest below its share goes next, in sidebar order on a tie.
    /// Without a regular introduction in scope today, a deck scope keeps its
    /// existing extra-study order; All Decks and Unassigned introduce nothing,
    /// so decks paused at 0 stay paused.
    private func nextExtraIntroduction(scope: CardScope, day: StudyDayBounds, asOf now: Date) throws -> Card? {
        let filter = scopeClause(scope, column: "decks.id")
        let paid = "json_extract(CAST(logs.log AS TEXT), '$.spendsExtraStudySlots')"
        let decks = try query(
            """
            SELECT decks.id, SUM(\(paid) IS NULL) AS regular, SUM(\(paid) IS NOT NULL) AS extra
            FROM new_card_introductions AS introductions
            JOIN decks ON decks.id = introductions.deck_id
            JOIN review_logs AS logs ON logs.id = introductions.review_log_id
            WHERE introductions.study_day = ? AND \(filter.sql)
              AND NOT EXISTS (SELECT 1 FROM review_reverts WHERE review_reverts.review_log_id = logs.id)
            GROUP BY decks.id
            HAVING regular > 0
            ORDER BY decks.sort_position, decks.name COLLATE NOCASE, decks.id;
            """,
            bindings: [.text(day.key)] + filter.bindings
        ).compactMap { row -> (id: UUID, regular: Int64, extra: Int64)? in
            guard let id = (row["id"] as? String).flatMap(UUID.init(uuidString:)),
                  let regular = row["regular"] as? Int64, let extra = row["extra"] as? Int64 else { return nil }
            return (id, regular, extra)
        }
        guard !decks.isEmpty else { return try fetchExtraStudyCards(resolved: scope, asOf: now, limit: 1).first }
        // Ties keep sidebar order.
        let ordered = decks.enumerated().sorted { lhs, rhs in
            let left = (lhs.element.extra + 1) * rhs.element.regular
            let right = (rhs.element.extra + 1) * lhs.element.regular
            return left != right ? left < right : lhs.offset < rhs.offset
        }
        for deck in ordered.map(\.element) {
            if let card = try fetchExtraStudyCards(resolved: .decks([deck.id]), asOf: now, limit: 1).first { return card }
        }
        return nil
    }
}
