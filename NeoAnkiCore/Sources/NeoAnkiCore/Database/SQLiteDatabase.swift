import CryptoKit
import Darwin
import Foundation
import OSLog
import SQLite3

private struct SchedulerWeightEnvelope: Decodable {
    let weights: [Double]
}

public enum DatabaseError: Error, Sendable, Equatable, LocalizedError {
    case openFailed(String)
    case executeFailed(String)
    case queryFailed(String)
    case itemTypeNotFound(UUID)
    case itemNotFound(UUID)
    case cardNotFound(UUID)
    case reviewLogNotFound(UUID)
    case studyResponseNotFound(UUID)
    case templateNotFound(UUID)
    case deckNotFound(UUID)
    case requiredFieldEmpty(String)
    case invalidItemType(String)
    case invalidItem(String)
    case staleOrderedDeck
    case invalidDeck(String)
    case resourceInUse(String)
    case invalidMediaAsset(String)
    case idempotencyConflict
    case idempotencyRecordNotFound
    case studySessionNotFound(UUID)
    case studyConflict(String)
    case encodingFailed
    case decodingFailed
    case unsupportedSchemaVersion(Int)
    case schemaVersionReadFailed
    case templateDefinitionMigrationRequired

    public var errorDescription: String? {
        switch self {
        case let .openFailed(message):
            return "Could not open database: \(message)"
        case let .executeFailed(message):
            return "Database write failed: \(message)"
        case let .queryFailed(message):
            return "Database read failed: \(message)"
        case let .itemTypeNotFound(id):
            return "Item type not found: \(id.uuidString)"
        case let .itemNotFound(id):
            return "Item not found: \(id.uuidString)"
        case let .cardNotFound(id):
            return "Card not found: \(id.uuidString)"
        case let .reviewLogNotFound(id):
            return "Review log not found: \(id.uuidString)"
        case let .studyResponseNotFound(id):
            return "Study response not found: \(id.uuidString)"
        case let .templateNotFound(id):
            return "Template not found: \(id.uuidString)"
        case let .deckNotFound(id):
            return "Deck not found: \(id.uuidString)"
        case let .requiredFieldEmpty(name):
            return "\(name) is required."
        case let .invalidItemType(message):
            return message
        case let .invalidItem(message):
            return message
        case .staleOrderedDeck:
            return "This deck changed while it was being edited. Reload and preview again."
        case let .invalidDeck(message):
            return message
        case let .resourceInUse(message):
            return message
        case let .invalidMediaAsset(message):
            return message
        case .idempotencyConflict:
            return "The idempotency key was already used for different input."
        case .idempotencyRecordNotFound:
            return "The idempotency record no longer exists."
        case let .studySessionNotFound(id):
            return "Study session not found: \(id.uuidString)"
        case let .studyConflict(message):
            return message
        case .encodingFailed:
            return "Could not encode data for storage."
        case .decodingFailed:
            return "Could not decode stored data."
        case let .unsupportedSchemaVersion(version):
            return "Database schema version \(version) is newer than this app supports."
        case .schemaVersionReadFailed:
            return "Could not read the database schema version."
        case .templateDefinitionMigrationRequired:
            return "This library uses the earlier template format. Run neoanki-template-migrator before opening it."
        }
    }
}

struct PersistedItem: Sendable {
    var item: Item
    var createdAt: Date
    var updatedAt: Date
}

/// Position after an item in creation order, for keyset paging.
public struct ItemCreationCursor: Sendable, Equatable {
    let createdAt: Double
    let id: String
}

struct DatabaseCacheToken: Sendable, Equatable {
    let localRevision: UInt64
    let dataVersion: Int64
}

private struct SingleNewCardLimiter {
    let deckIDs: [String]
    let remainingCapacity: Int
}

private struct MultipleNewCardLimiters {
    /// Absolute deck depths, deepest first. Applying child limits before their
    /// ancestors lets a rejected child candidate be backfilled by a sibling.
    let depths: [Int]
}

private enum NewCardLimitShape {
    case none
    case single(SingleNewCardLimiter)
    case multiple(MultipleNewCardLimiters)
}

/// Low-level SQLite connection. An actor so callers serialize access.
actor SQLiteDatabase {
    struct ActiveReviewTimingPolicy: Sendable {
        let hasReview: Bool
        let version: String?
    }

    private nonisolated(unsafe) var handle: OpaquePointer?
    private let databaseURL: URL
    var statisticsCache = StatisticsDatabaseCache()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    var vocabularyObservers: [UUID: AsyncStream<Void>.Continuation] = [:]
    /// Vocabulary statuses for every language, valid while the connection's cache token is unchanged.
    var vocabularyStatusCache: (token: DatabaseCacheToken, statuses: [VocabularyStatus])?
    /// Highlight snapshots by language, valid for the status cache's token.
    var vocabularySnapshotCache: (token: DatabaseCacheToken, snapshots: [String: VocabularySnapshot])?
    private var learningTimeObservers: [UUID: AsyncStream<Void>.Continuation] = [:]
    var maturityProjection = MaturityProjection()
    var maturityStatistics = MaturityReadStatistics()
    private var localRevision: UInt64 = 0
    private var changeTrackingReady = false
    private var changeObservers: [UUID: (continuation: AsyncStream<Int64>.Continuation, includeMedia: Bool)] = [:]
    private var lastNotifiedChangeCursor: Int64 = 0
    var dueSnapshotCache: CachedLibraryDueSnapshot?
    var dueSnapshotReadCount = 0

    init(path: URL, createIfMissing: Bool = true) throws {
        databaseURL = path.standardizedFileURL
        var db: OpaquePointer?
        let flags = (createIfMissing ? SQLITE_OPEN_CREATE : 0) | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let code = sqlite3_open_v2(path.path(percentEncoded: false), &db, flags, nil)
        guard code == SQLITE_OK, let db else {
            throw DatabaseError.openFailed(String(cString: sqlite3_errstr(code)))
        }
        handle = db
        // A reopened sync/backup connection can briefly overlap background
        // scheduling maintenance. Serialize short writes rather than failing
        // schema reads immediately with SQLITE_BUSY.
        sqlite3_busy_timeout(db, 3_000)

        let fkCode = sqlite3_exec(db, "PRAGMA foreign_keys = ON;", nil, nil, nil)
        guard fkCode == SQLITE_OK else {
            throw DatabaseError.executeFailed("Failed to enable foreign keys.")
        }
    }

    deinit {
        for observer in changeObservers.values { observer.continuation.finish() }
        if let handle {
            sqlite3_close(handle)
        }
    }

    /// WAL keeps a long statistics snapshot from holding up a review commit.
    /// Enable it only when the file is opened for concurrent statistics reads.
    func enableConcurrentStatisticsReads() throws {
        guard let handle else { throw DatabaseError.openFailed("The statistics connection is closed.") }
        // Switching journal mode needs a lock in an existing rollback-mode
        // library. Keep the attempt short and off the primary connection.
        sqlite3_busy_timeout(handle, 50)
        defer { sqlite3_busy_timeout(handle, 3_000) }
        let journal = try query("PRAGMA journal_mode = WAL;").first?["journal_mode"] as? String
        guard journal?.lowercased() == "wal" else {
            throw DatabaseError.openFailed("Could not enable concurrent statistics reads.")
        }
    }

    // Set only after migration: legacy fixture databases may not yet contain
    // the tables consumed by the derived projection.
    private var studyRelationsReady = false
    /// Set once migration guarantees the practice projection (schema 44).
    var studyPracticeReady = false
    /// Practice projection work counters for regression tests.
    var practiceFullRebuildCount = 0
    var lastPracticeRefreshItemCount = 0
    /// Set once migration guarantees `item_search_index` exists. Legacy
    /// upgrade steps rebuild the browse projection before the index table is
    /// created; those writes skip the index, which version 40 backfills.
    var itemSearchIndexReady = false
    private var availabilityReader = false

    /// A secondary availability connection opens only after the owner migrated
    /// the library. It must never seed data or launch scheduling maintenance.
    func prepareDueReader() throws {
        let version = try schemaVersion()
        guard version == Schema.version else { throw DatabaseError.unsupportedSchemaVersion(version) }
        studyRelationsReady = true
        studyPracticeReady = true
        availabilityReader = true
        // Keep the OS descriptor compatible with the primary connection's
        // locking while enforcing read-only SQL. On Apple's SQLite, mixing an
        // O_RDONLY descriptor with writer/backup connections can fail writer
        // lock acquisition with SQLITE_IOERR_LOCK / EBADF (3850 / errno 9).
        guard let handle, sqlite3_exec(handle, "PRAGMA query_only = ON;", nil, nil, nil) == SQLITE_OK else {
            throw DatabaseError.openFailed("Could not make the availability connection read-only.")
        }
    }

    /// Content triggers record each changed item (and its previous deck and
    /// type) in `study_relation_dirty_items`; item-type changes set the global
    /// dirty flag. An ordinary edit therefore refreshes only the changed items
    /// and the ordered works (poems, prose) they belong to, instead of decoding
    /// the whole library after every save.
    func refreshStudyRelationsIfNeeded() throws {
        // The practice projection (schema 44) shares this refresh: it reads
        // the item families, and content edits dirty both.
        let practiceState = studyPracticeReady ? """
            ,
            (SELECT dirty FROM study_practice_state WHERE singleton = 1) AS practice_dirty,
            EXISTS(SELECT 1 FROM study_practice_dirty_items) AS practice_changed
            """ : ""
        guard studyRelationsReady,
              let state = try query("""
                SELECT (SELECT dirty FROM study_relation_state WHERE singleton = 1) AS dirty,
                       EXISTS(SELECT 1 FROM study_relation_dirty_items) AS changed\(practiceState);
                """).first else { return }
        let fullRebuild = state["dirty"] as? Int64 == 1
        let relationsChanged = fullRebuild || state["changed"] as? Int64 == 1
        let practiceRebuild = state["practice_dirty"] as? Int64 == 1
        guard relationsChanged || practiceRebuild || state["practice_changed"] as? Int64 == 1 else { return }
        // Foreground readers must never upgrade a shared read lock to a write
        // lock while the application's writer is committing an edit or sync.
        if availabilityReader { throw DueProjectionNeedsRefresh() }
        // A savepoint also works inside an API reservation transaction. Content
        // and the derived projection are consumed on the same SQLite snapshot.
        try executeTransactionControl("SAVEPOINT refresh_study_relations;")
        do {
            let types = Dictionary(uniqueKeysWithValues: try fetchAllItemTypes().map { ($0.id, $0) })
            // Items whose practice state may have changed; nil rebuilds all.
            var practiceItems: Set<UUID>? = practiceRebuild || fullRebuild ? nil : []
            if relationsChanged {
                if !fullRebuild, practiceItems != nil, studyPracticeReady {
                    practiceItems = try changedStudyRelationItemIDs()
                }
                if try fullRebuild || !refreshChangedStudyRelations(types: types) {
                    try rebuildAllStudyRelations(types: types)
                    practiceItems = nil
                }
            }
            if studyPracticeReady {
                try refreshPracticeCards(types: types, changedItems: practiceItems)
            }
            try execute("DELETE FROM study_relation_dirty_items;")
            try execute("UPDATE study_relation_state SET dirty = 0 WHERE singleton = 1 AND dirty = 1;")
            try executeTransactionControl("RELEASE refresh_study_relations;")
        } catch {
            try? executeTransactionControl("ROLLBACK TO refresh_study_relations;")
            try? executeTransactionControl("RELEASE refresh_study_relations;")
            throw error
        }
    }

    /// Changes above this size (a sync or import batch) rebuild in one pass.
    static let incrementalStudyRelationLimit = 2_000
    /// Work counters for regression tests: full rebuilds, and items decoded by
    /// the latest incremental refresh.
    private(set) var studyRelationFullRebuildCount = 0
    private(set) var lastStudyRelationRefreshItemCount = 0

    private func rebuildAllStudyRelations(types: [UUID: ItemType]) throws {
        try execute("DELETE FROM study_valid_templates;")
        for type in types.values {
            for template in type.templates {
                try execute("INSERT INTO study_valid_templates(item_type_id, template_id) VALUES (?, ?);",
                            bindings: [.text(type.id.uuidString), .text(template.id.uuidString)])
            }
        }
        studyRelationFullRebuildCount += 1
        let records = try fetchItems()
        lastStudyRelationRefreshItemCount = records.count
        let relations = Self.studyRelations(for: records, types: types)
        try execute("DELETE FROM study_item_relations;")
        try insertStudyRelations(relations)
    }

    /// Items recorded by the content triggers; nil when the set is large
    /// enough for a full rebuild.
    private func changedStudyRelationItemIDs() throws -> Set<UUID>? {
        let rows = try query("""
            SELECT DISTINCT item_id FROM study_relation_dirty_items
            LIMIT \(Self.incrementalStudyRelationLimit + 1);
            """)
        guard rows.count <= Self.incrementalStudyRelationLimit else { return nil }
        return Set(rows.compactMap { ($0["item_id"] as? String).flatMap(UUID.init(uuidString:)) })
    }

    /// Refreshes the changed items and every ordered work they left or joined.
    /// Returns false when the change set is large enough for a full rebuild.
    private func refreshChangedStudyRelations(types: [UUID: ItemType]) throws -> Bool {
        let rows = try query("""
            SELECT DISTINCT item_id, deck_id, item_type_id FROM study_relation_dirty_items
            LIMIT \(Self.incrementalStudyRelationLimit + 1);
            """)
        guard rows.count <= Self.incrementalStudyRelationLimit else { return false }
        var changedIDs: Set<UUID> = []
        var works: Set<StudyWorkGroup> = []
        for row in rows {
            guard let id = (row["item_id"] as? String).flatMap(UUID.init(uuidString:)) else { continue }
            changedIDs.insert(id)
            guard let typeID = (row["item_type_id"] as? String).flatMap(UUID.init(uuidString:)),
                  let type = types[typeID], Self.isOrderedWorkType(type) else { continue }
            works.insert(StudyWorkGroup(deckID: (row["deck_id"] as? String).flatMap(UUID.init(uuidString:)),
                                        itemTypeID: typeID))
        }
        var records = try fetchItems(ids: changedIDs)
        var included = Set(records.map(\.item.id))
        for work in works {
            for record in try fetchItems(itemTypeID: work.itemTypeID) where record.item.deckID == work.deckID {
                if included.insert(record.item.id).inserted { records.append(record) }
            }
        }
        lastStudyRelationRefreshItemCount = records.count
        let relations = Self.studyRelations(for: records, types: types)
        let stale = Array(changedIDs.union(included))
        for start in stride(from: 0, to: stale.count, by: 500) {
            let chunk = stale[start..<min(start + 500, stale.count)]
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            try execute("DELETE FROM study_item_relations WHERE item_id IN (\(placeholders));",
                        bindings: chunk.map { .text($0.uuidString) })
        }
        try insertStudyRelations(relations)
        return true
    }

    private struct StudyWorkGroup: Hashable {
        let deckID: UUID?
        let itemTypeID: UUID
    }

    static func isOrderedWorkType(_ type: ItemType) -> Bool {
        type.name.caseInsensitiveCompare("Poem Line") == .orderedSame
            || type.name.caseInsensitiveCompare("Prose Unit") == .orderedSame
    }

    private func insertStudyRelations(_ relations: [UUID: StudyCardRelation]) throws {
        for (id, relation) in relations {
            try execute("INSERT INTO study_item_relations(item_id, family_key, work_key, source_ordinal) VALUES (?, ?, ?, ?);",
                        bindings: [.text(id.uuidString), .text(relation.family), relation.work.map(Binding.text) ?? .null,
                                   relation.ordinal.map { .int(Int64($0)) } ?? .null])
        }
    }

    /// Relations for `records`. Ordered works are resolved from the records of
    /// each deck and type, so callers include every member of a work.
    static func studyRelations(for records: [PersistedItem], types: [UUID: ItemType]) -> [UUID: StudyCardRelation] {
        var relations = Dictionary(uniqueKeysWithValues: records.map {
            ($0.item.id, StudyCardRelation(family: StudyCardRelation.family(for: $0.item)))
        })
        let works = Dictionary(grouping: records.filter {
            guard let type = types[$0.item.itemTypeID] else { return false }
            return isOrderedWorkType(type)
        }, by: { "\($0.item.deckID?.uuidString ?? "unassigned")|\($0.item.itemTypeID.uuidString)" })
        for (key, entries) in works {
            guard let first = entries.first, let type = types[first.item.itemTypeID], type.templates.count == 1 else { continue }
            let ordered: [UUID]
            if type.name.caseInsensitiveCompare("Poem Line") == .orderedSame {
                guard let sequence = try? PoemSequenceResolver.resolve(records: entries.map {
                    PoemDeckItemRecord(item: $0.item, itemType: type, createdAt: $0.createdAt)
                }) else { continue }
                ordered = (sequence.openingRecord.map { [$0.item.id] } ?? []) + sequence.orderedRecords.map { $0.item.id }
            } else {
                guard let field = type.fields.first(where: { $0.name == "Order" && $0.type == .text }),
                      ["Front", "Back", "Attribution", "Separator"].allSatisfy({ name in type.fields.contains { $0.name == name } }) else { continue }
                let values = entries.compactMap { record -> (UUID, Int)? in
                    guard let value = record.item.text(for: field.id), let ordinal = Int(value), ordinal >= 0 else { return nil }
                    return (record.item.id, ordinal)
                }
                guard values.count == entries.count, Set(values.map { $0.1 }).count == values.count else { continue }
                ordered = values.sorted { $0.1 < $1.1 }.map { $0.0 }
            }
            for (ordinal, id) in ordered.enumerated() {
                relations[id] = StudyCardRelation(family: "item:\(id.uuidString)", work: key, ordinal: ordinal)
            }
        }
        return relations
    }

    func studyRelations(itemIDs: Set<UUID>) throws -> [UUID: StudyCardRelation] {
        try refreshStudyRelationsIfNeeded()
        var result: [UUID: StudyCardRelation] = [:]
        let ids = Array(itemIDs)
        for start in stride(from: 0, to: ids.count, by: 500) {
            let chunk = Array(ids[start..<min(start + 500, ids.count)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            for row in try query("SELECT * FROM study_item_relations WHERE item_id IN (\(placeholders));", bindings: chunk.map { .text($0.uuidString) }) {
                guard let text = row["item_id"] as? String, let id = UUID(uuidString: text), let family = row["family_key"] as? String else { continue }
                result[id] = StudyCardRelation(family: family, work: row["work_key"] as? String, ordinal: (row["source_ordinal"] as? Int64).map(Int.init))
            }
        }
        return result
    }

    func isNewStudyCardEligible(cardID: UUID, scope: CardScope, asOf now: Date, studyDay: String) throws -> Bool {
        try inReadTransaction {
            let scope = try scope == .allDecksStudy ? allDecksStudyScope() : scope
            guard let restriction = try newAdmissionCandidates(for: cardID) else { return false }
            let eligible = try eligibleDueCardsCTE(scope: scope, asOf: now, studyDay: studyDay,
                                                   candidateRestriction: restriction)
            return try !query(eligible.sql + " SELECT 1 FROM eligible_due WHERE id = ? AND phase = 'new' LIMIT 1;",
                              bindings: eligible.bindings + [.text(cardID.uuidString)]).isEmpty
        }
    }

    /// The only cards that can decide whether one new card is admitted today,
    /// as a filter on the eligibility query's base scan. Nil when the card
    /// does not exist.
    ///
    /// Admission ranks new cards by `(due_at, id)` within each limiting deck,
    /// deepest limiter first, and keeps the earliest survivors. A card's rank,
    /// and so its survival at every stage, depends only on earlier cards that
    /// share one of its limiters, and their survival depends only on still
    /// earlier cards under the same limiters. Every limiter on the card's
    /// ancestry lies inside the subtree of its topmost limited ancestor, so the
    /// cards of that subtree ranked no later than this one decide the result.
    /// Without a limited ancestor, admission depends on the card alone. Family
    /// rules look across the whole library in their own subqueries and are
    /// unaffected. One check then reads a few rows instead of ranking the
    /// whole new-card pool, which made each advance to a new card in Study
    /// cost a full eligibility pass.
    func newAdmissionCandidates(for cardID: UUID) throws -> (sql: String, bindings: [Binding])? {
        guard let card = try query("SELECT deck_id, due_at FROM cards WHERE id = ? LIMIT 1;",
                                   bindings: [.text(cardID.uuidString)]).first,
              let dueAt = card["due_at"] as? Double
        else { return nil }
        let exact: (sql: String, bindings: [Binding]) = ("cards.id = ?", [.text(cardID.uuidString)])
        guard let deckID = card["deck_id"] as? String else { return exact }
        var parentByDeck: [String: String] = [:]
        var childrenByParent: [String: [String]] = [:]
        var limited: Set<String> = []
        for row in try query("SELECT id, parent_id, new_cards_per_day FROM decks;") {
            guard let id = row["id"] as? String else { continue }
            if let parent = row["parent_id"] as? String {
                parentByDeck[id] = parent
                childrenByParent[parent, default: []].append(id)
            }
            if row["new_cards_per_day"] as? Int64 != nil { limited.insert(id) }
        }
        var topmostLimiter: String?
        var current: String? = deckID
        var visited: Set<String> = []
        while let id = current, visited.insert(id).inserted {
            if limited.contains(id) { topmostLimiter = id }
            current = parentByDeck[id]
        }
        guard let topmostLimiter else { return exact }
        var subtree: Set<String> = [topmostLimiter]
        var frontier = [topmostLimiter]
        while let parent = frontier.popLast() {
            for child in childrenByParent[parent, default: []] where subtree.insert(child).inserted {
                frontier.append(child)
            }
        }
        // Identifiers are inlined, so accept only UUID text (hex and hyphens).
        guard subtree.allSatisfy({ UUID(uuidString: $0) != nil }) else {
            return ("cards.due_at < ? OR (cards.due_at = ? AND cards.id <= ?)",
                    [.double(dueAt), .double(dueAt), .text(cardID.uuidString)])
        }
        let decks = subtree.sorted().map { "'" + $0 + "'" }.joined(separator: ",")
        return ("""
            cards.deck_id IN (\(decks))
            AND (cards.due_at < ? OR (cards.due_at = ? AND cards.id <= ?))
            """, [.double(dueAt), .double(dueAt), .text(cardID.uuidString)])
    }

    private func extraStudyScope(_ scope: DeckScope) throws -> CardScope {
        guard case let .deck(id, includeDescendants) = scope else { return .decks([]) }
        guard includeDescendants else { return .decks([id]) }
        let rows = try query("""
            WITH RECURSIVE subtree(id) AS (
                SELECT id FROM decks WHERE id = ?
                UNION
                SELECT decks.id FROM decks JOIN subtree ON decks.parent_id = subtree.id
            )
            SELECT id FROM subtree;
            """, bindings: [.text(id.uuidString)])
        return .decks(Set(rows.compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) }))
    }

    private func extraStudyCandidates(
        scope: CardScope, asOf now: Date
    ) throws -> (sql: String, bindings: [Binding])? {
        guard case let .decks(ids) = scope, !ids.isEmpty else { return nil }
        let day = StudyDay.key(for: now, rolloverMinutes: try studyDayRollover())
        let regular = try eligibleDueCardsCTE(scope: scope, asOf: now, studyDay: day, countsOnly: true)
        guard try query(regular.sql + " SELECT 1 FROM eligible_due LIMIT 1;", bindings: regular.bindings).isEmpty
        else { return nil }
        // With the regular queue empty, any candidate admitted by removing only
        // the daily caps was held back by a cap.
        return try uncappedNewStudyCandidates(scope: scope, asOf: now)
    }

    private func uncappedNewStudyCandidates(
        scope: CardScope, asOf now: Date
    ) throws -> (sql: String, bindings: [Binding]) {
        let filter = scopeClause(scope, column: "cards.deck_id")
        let family = try newFamilyEligibilitySQL(scope: scope, asOf: now)
        return ("""
            FROM cards
            WHERE cards.phase = 'new' AND cards.is_suspended = 0 AND cards.due_at <= ?
              AND \(filter.sql) AND \(usableStudyCardSQL()) AND (\(family))
            """, [.double(now.timeIntervalSince1970)] + filter.bindings)
    }

    func countExtraStudyCards(scope: DeckScope, asOf now: Date) throws -> Int {
        try inReadTransaction {
            guard let candidates = try extraStudyCandidates(scope: extraStudyScope(scope), asOf: now) else { return 0 }
            let rows = try query("SELECT COUNT(*) AS count " + candidates.sql, bindings: candidates.bindings)
            return Int(rows.first?["count"] as? Int64 ?? 0)
        }
    }

    func fetchExtraStudyCards(scope: DeckScope, asOf now: Date, limit: Int) throws -> [Card] {
        guard limit > 0 else { return [] }
        return try inReadTransaction {
            let resolved = try extraStudyScope(scope)
            guard let candidates = try extraStudyCandidates(scope: resolved, asOf: now) else { return [] }
            let hasWork = try hasDueStudyWork(scope: resolved, asOf: now, newOnly: true)
            let courseRank = courseNewCardRankSQL(itemColumn: "cards.item_id").map { $0 + ", " } ?? ""
            let sql = "SELECT cards.* " + candidates.sql + " ORDER BY \(courseRank)cards.due_at, cards.id"
                + studyQueueLimitSQL(hasWork ? nil : limit)
            var cards = try query(sql, bindings: candidates.bindings).map { try decodeCard(from: $0) }
            if hasWork {
                let relations = try studyRelations(itemIDs: Set(cards.map(\.itemID)))
                StudyQueueOrdering.orderWorks(in: &cards, relations: relations)
            }
            return Array(cards.prefix(limit))
        }
    }

    func isExtraStudyCardEligible(cardID: UUID, scope: DeckScope, asOf now: Date) throws -> Bool {
        try inReadTransaction { try containsExtraStudyCard(cardID: cardID, scope: scope, asOf: now) }
    }

    private func containsExtraStudyCard(cardID: UUID, scope: DeckScope, asOf now: Date) throws -> Bool {
        let candidates = try uncappedNewStudyCandidates(scope: extraStudyScope(scope), asOf: now)
        return try !query("SELECT 1 " + candidates.sql + " AND cards.id = ? LIMIT 1;",
                          bindings: candidates.bindings + [.text(cardID.uuidString)]).isEmpty
    }

    func studyDayRollover() throws -> Int {
        let stored = Int(try metadataValue(forKey: ItemStore.studyDayRolloverMetadataKeyForSync) ?? "")
        return stored.flatMap { StudyDay.validRolloverMinutes.contains($0) ? $0 : nil }
            ?? StudyDay.defaultRolloverMinutes
    }

    func isOrderedWork(card: Card) throws -> Bool {
        try studyRelations(itemIDs: [card.itemID])[card.itemID]?.work != nil
    }

    /// Obsolete cards can retain historical evidence after a type repair;
    /// they must not win introduction admission over a currently usable card.
    func usableStudyCardSQL(_ alias: String = "cards") -> String {
        """
        EXISTS (SELECT 1 FROM items AS study_item
                JOIN study_valid_templates AS usable ON usable.item_type_id = study_item.item_type_id
                WHERE study_item.id = \(alias).item_id AND usable.template_id = \(alias).template_id)
        """
    }

    /// All dynamic SQL values below are finite epoch seconds generated by the
    /// clock, not user text. Scope identifiers remain bound by scopeClause.
    func newFamilyEligibilitySQL(scope: CardScope, asOf now: Date, compact: Bool = false) throws -> String {
        try refreshStudyRelationsIfNeeded()
        let rollover = try studyDayRollover()
        let start = StudyDay.start(for: now, rolloverMinutes: rollover).timeIntervalSince1970
        let end = StudyDay.nextRollover(after: now, rolloverMinutes: rollover).timeIntervalSince1970
        let instant = now.timeIntervalSince1970
        guard start.isFinite, end.isFinite, instant.isFinite else { throw DatabaseError.queryFailed("Invalid study clock.") }
        // Practice cards leave the shared family (see `practiceEligibilitySQL`).
        // Without any, the SQL below is exactly the shared rule.
        let practice = try hasPracticeCards()
        let notPractice: (String) -> String = { practice ? Self.practiceRelativeExclusion($0) : "" }
        // The representative is selected inside the requested scope. Family
        // exposure and due learned relatives are checked across the library.
        // Keep each correlated lookup family-first. An ordinary JOIN lets
        // SQLite start with idx_cards_phase and scan every new card for every
        // outer card (quadratic startup, queue loading, and grade refreshes).
        // CROSS JOIN fixes loop order; the item index bounds the inner lookup.
        let candidateScope: String
        switch scope {
        case .all: candidateScope = "1 = 1"
        case .allDecksStudy: candidateScope = scopeClause(scope, column: "candidate.deck_id").sql
        case .unassigned: candidateScope = "candidate.deck_id IS NULL"
        case let .decks(ids):
            // UUID's canonical representation contains no SQL metacharacters.
            candidateScope = ids.isEmpty ? "0 = 1" : "candidate.deck_id IN (" + ids.map { "'" + $0.uuidString + "'" }.sorted().joined(separator: ",") + ")"
        }
        let ranking: (String) -> String = { alias in
            """
            (\(alias).due_at < cards.due_at OR (\(alias).due_at = cards.due_at AND CASE
                WHEN \(alias).template_id = '\(VocabularySet.readingID.uuidString)'
                     AND cards.template_id = '\(VocabularySet.productionID.uuidString)' THEN 1
                WHEN \(alias).template_id = '\(VocabularySet.productionID.uuidString)'
                     AND cards.template_id = '\(VocabularySet.readingID.uuidString)' THEN 0
                ELSE \(alias).id < cards.id END))
            """
        }
        if compact {
            // Count reads need only existence. Visit each family/card once and
            // combine its three exclusion reasons instead of traversing the
            // same family separately for learned, reviewed, and earlier cards.
            let relatedScope = candidateScope.replacingOccurrences(of: "candidate.", with: "relative_card.")
            let relativeDue = scope == .allDecksStudy
                ? "(\(relatedScope)) AND (relative_card.phase != 'new' OR \(ranking("relative_card")))"
                : "relative_card.phase != 'new' OR ((\(relatedScope)) AND \(ranking("relative_card")))"
            let family = """
            NOT EXISTS (
                SELECT 1 FROM study_item_relations AS relation
                CROSS JOIN study_item_relations AS relative INDEXED BY idx_study_family
                    ON relative.family_key = relation.family_key
                CROSS JOIN cards AS relative_card INDEXED BY idx_cards_item_id
                    ON relative_card.item_id = relative.item_id
                WHERE relation.item_id = cards.item_id AND relation.work_key IS NULL\(notPractice("relative_card"))
                  AND (
                    EXISTS (
                        SELECT 1 FROM review_logs AS logs
                        WHERE logs.card_id = relative_card.id
                          AND logs.reviewed_at >= \(start) AND logs.reviewed_at < \(end)
                          AND (relative_card.scheduling_history_origin IS NULL OR logs.reviewed_at >= relative_card.scheduling_history_origin)
                          AND NOT EXISTS (SELECT 1 FROM review_reverts WHERE review_log_id = logs.id)
                    )
                    OR (
                        relative_card.is_suspended = 0 AND relative_card.due_at <= \(instant)
                        AND (\(relativeDue))
                        AND \(usableStudyCardSQL("relative_card"))
                    )
                  )
            )
            """
            return practice ? Self.practiceEligibilitySQL(family: family, start: start, end: end, instant: instant) : family
        }
        let learnedScope = scope == .allDecksStudy ? "AND \(scopeClause(scope, column: "learned.deck_id").sql)" : ""
        let family = """
        NOT EXISTS (
            SELECT 1 FROM study_item_relations AS relation
            WHERE relation.item_id = cards.item_id AND relation.work_key IS NULL
              AND (
                EXISTS (
                    SELECT 1 FROM study_item_relations AS relative
                    CROSS JOIN cards AS learned INDEXED BY idx_cards_item_id ON learned.item_id = relative.item_id
                    WHERE relative.family_key = relation.family_key
                      AND \(usableStudyCardSQL("learned"))
                      AND learned.is_suspended = 0 AND learned.phase != 'new' AND learned.due_at <= \(instant)
                      \(learnedScope)\(notPractice("learned"))
                )
                OR EXISTS (
                    SELECT 1 FROM study_item_relations AS relative
                    CROSS JOIN cards AS reviewed INDEXED BY idx_cards_item_id ON reviewed.item_id = relative.item_id
                    JOIN review_logs AS logs ON logs.card_id = reviewed.id
                    WHERE relative.family_key = relation.family_key
                      AND logs.reviewed_at >= \(start) AND logs.reviewed_at < \(end)
                      AND (reviewed.scheduling_history_origin IS NULL OR logs.reviewed_at >= reviewed.scheduling_history_origin)
                      AND NOT EXISTS (SELECT 1 FROM review_reverts WHERE review_log_id = logs.id)\(notPractice("reviewed"))
                )
                OR EXISTS (
                    SELECT 1 FROM study_item_relations AS relative
                    CROSS JOIN cards AS candidate INDEXED BY idx_cards_item_id ON candidate.item_id = relative.item_id
                    WHERE relative.family_key = relation.family_key
                      AND \(usableStudyCardSQL("candidate"))
                      AND candidate.is_suspended = 0 AND candidate.phase = 'new' AND candidate.due_at <= \(instant)
                      AND (\(candidateScope))
                      AND \(ranking("candidate"))\(notPractice("candidate"))
                )
              )
        )
        """
        return practice ? Self.practiceEligibilitySQL(family: family, start: start, end: end, instant: instant) : family
    }

    func cacheToken() throws -> DatabaseCacheToken {
        let rows = try query("PRAGMA data_version;")
        let dataVersion = rows.first?["data_version"] as? Int64 ?? 0
        return DatabaseCacheToken(
            localRevision: localRevision,
            dataVersion: dataVersion
        )
    }

    /// Writes a transactionally consistent SQLite snapshot without exposing
    /// the live database path or relying on a WAL file copy.
    func backup(to destination: URL) throws {
        guard let source = handle else {
            throw DatabaseError.executeFailed("The database connection is closed.")
        }
        var destinationHandle: OpaquePointer?
        let openCode = sqlite3_open_v2(
            destination.path(percentEncoded: false),
            &destinationHandle,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil
        )
        guard openCode == SQLITE_OK, let destinationHandle else {
            if let destinationHandle { sqlite3_close(destinationHandle) }
            throw DatabaseError.openFailed(String(cString: sqlite3_errstr(openCode)))
        }
        defer {
            sqlite3_close(destinationHandle)
            // Converting the journal mode below can leave an unused shared
            // memory file; the snapshot is a single self-contained file.
            for suffix in ["-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: destination.path(percentEncoded: false) + suffix)
            }
        }
        guard let backup = sqlite3_backup_init(destinationHandle, "main", source, "main") else {
            throw DatabaseError.executeFailed("Could not initialize a database snapshot.")
        }
        let stepCode = sqlite3_backup_step(backup, -1)
        let finishCode = sqlite3_backup_finish(backup)
        guard stepCode == SQLITE_DONE, finishCode == SQLITE_OK else {
            throw DatabaseError.executeFailed("Could not complete a database snapshot.")
        }
        // The backup API copies page 1 verbatim, so a snapshot of a WAL-mode
        // library (WAL is enabled once statistics open a concurrent reader)
        // is itself marked WAL. A read-only connection cannot create the
        // missing `-shm` file and fails on its first read, which made backup
        // verification report the embedded library as unreadable. Convert the
        // snapshot to a self-contained rollback-journal file.
        guard sqlite3_exec(destinationHandle, "PRAGMA journal_mode = DELETE;", nil, nil, nil) == SQLITE_OK else {
            throw DatabaseError.executeFailed("Could not finish a database snapshot.")
        }
    }

    /// Replaces every page of the open library with a verified, already
    /// migrated database file, using SQLite's backup API in one write
    /// transaction. The connection stays open, so other connections and
    /// processes observe an ordinary committed write and never a swapped file.
    /// A failure leaves the current contents untouched.
    func replaceContents(withDatabaseAt source: URL) throws {
        guard let handle else {
            throw DatabaseError.executeFailed("The database connection is closed.")
        }
        guard sqlite3_get_autocommit(handle) != 0 else {
            throw LibraryBackupError.libraryBusy(
                "The library is in the middle of another operation. Finish any connected study session and try again."
            )
        }
        var sourceHandle: OpaquePointer?
        let openCode = sqlite3_open_v2(source.path(percentEncoded: false), &sourceHandle, SQLITE_OPEN_READONLY, nil)
        guard openCode == SQLITE_OK, let sourceHandle else {
            if let sourceHandle { sqlite3_close(sourceHandle) }
            throw LibraryBackupError.damaged("The staged library could not be opened.")
        }
        defer { sqlite3_close(sourceHandle) }
        guard let backup = sqlite3_backup_init(handle, "main", sourceHandle, "main") else {
            throw DatabaseError.executeFailed(errorMessage(from: handle))
        }
        let stepCode = sqlite3_backup_step(backup, -1)
        let finishCode = sqlite3_backup_finish(backup)
        guard stepCode == SQLITE_DONE, finishCode == SQLITE_OK else {
            if stepCode == SQLITE_BUSY || stepCode == SQLITE_LOCKED {
                throw LibraryBackupError.libraryBusy("Another process is writing to the library. Quit other NeoAnki2 windows or tools and try again.")
            }
            throw DatabaseError.executeFailed("The library could not be replaced: \(String(cString: sqlite3_errstr(stepCode)))")
        }
        // Every derived cache describes the replaced contents.
        statisticsCache = StatisticsDatabaseCache()
        vocabularyStatusCache = nil
        vocabularySnapshotCache = nil
        maturityProjection = MaturityProjection()
        dueSnapshotCache = nil
        localRevision &+= 1
        let cursor = (try? currentChangeCursor()) ?? 0
        lastNotifiedChangeCursor = cursor
        for observer in changeObservers.values { observer.continuation.yield(cursor) }
        for observer in vocabularyObservers.values { observer.yield(()) }
        for observer in learningTimeObservers.values { observer.yield(()) }
    }

    func migrate() throws {
        let current = try schemaVersion()

        guard current <= Schema.version else {
            throw DatabaseError.unsupportedSchemaVersion(current)
        }

        if current == 0 {
            try inTransaction {
                for sql in Schema.createStatements {
                    try execute(sql)
                }
                try execute(
                    "INSERT INTO schema_version (version) VALUES (?);",
                    bindings: [.int(Int64(Schema.version))]
                )
                _ = try getOrCreateLibraryID()
                for sql in Schema.statisticsTriggerStatements { try execute(sql) }
            }
            changeTrackingReady = true
            studyRelationsReady = true
            studyPracticeReady = true
            itemSearchIndexReady = true
            return
        }

        guard current < Schema.version else {
            _ = try getOrCreateLibraryID()
            changeTrackingReady = try tableExists("api_transaction_context")
            studyRelationsReady = try tableExists("study_relation_state")
            studyPracticeReady = try tableExists("study_practice_state")
            itemSearchIndexReady = try tableExists("item_search_index")
            return
        }

        try inTransaction {
            if current < 2 {
                for sql in Schema.migrationV2Statements {
                    try execute(sql)
                }
                try backfillCardDueDates()
            }

            if current < 3 {
                try migrateNotesToItemsSchemaIfNeeded()
            }

            // Every later step that reads items selects the source column, so
            // it exists before any of them run (schema 42).
            if current < 42, try tableExists("items"), try !columnExists("source", in: "items") {
                try execute("ALTER TABLE items ADD COLUMN source BLOB;")
            }

            if current < 30, try tableExists("cards"), !(try columnExists("occlusion_group", in: "cards")) {
                try execute("ALTER TABLE cards ADD COLUMN occlusion_group INTEGER;")
            }

            if current < 37, try tableExists("cards"), !(try columnExists("row_selections", in: "cards")) {
                try execute("ALTER TABLE cards ADD COLUMN row_selections BLOB;")
            }

            if current < 4 {
                for sql in Schema.migrationV4Statements {
                    try execute(sql)
                }
            }

            if current < 5 {
                for sql in Schema.migrationV5Statements {
                    try execute(sql)
                }
            }

            if current < 6 {
                try migrateReviewHistorySchemaIfNeeded()
            }

            if current < 7 {
                try migrateMediaReferenceSchemaIfNeeded()
            }

            if current < 8 {
                for sql in Schema.migrationV8Statements {
                    try execute(sql)
                }
            }

            if current < 9 {
                for sql in Schema.migrationV9Statements {
                    try execute(sql)
                }
            }

            if current < 10 {
                for sql in Schema.migrationV10Statements {
                    try execute(sql)
                }
            }

            if current < 11 {
                try migrateReviewSequenceSchemaIfNeeded()
            }

            if current < 12 {
                for sql in Schema.migrationV12Statements {
                    try execute(sql)
                }
            }

            if current < 13 {
                for sql in Schema.migrationV13Statements {
                    try execute(sql)
                }
                _ = try getOrCreateLibraryID()
            }

            if current < 14, try tableExists("cards") {
                for sql in Schema.migrationV14Statements {
                    try execute(sql)
                }
                try backfillCardScheduleColumns()
            }

            if current < 15 {
                for sql in Schema.migrationV15Statements {
                    try execute(sql)
                }
                if try tableExists("cards"), !(try columnExists("deck_id", in: "cards")) {
                    try execute("ALTER TABLE cards ADD COLUMN deck_id TEXT;")
                }
                if try tableExists("cards"),
                   try columnExists("deck_id", in: "cards"),
                   try columnExists("due_at", in: "cards") {
                    try execute(
                        """
                        CREATE INDEX IF NOT EXISTS idx_cards_deck_due
                        ON cards(deck_id, due_at, id);
                        """
                    )
                }
            }

            if current < 16, try tableExists("items") {
                for sql in Schema.migrationV16Statements {
                    try execute(sql)
                }
            }

            if current < 17, try tableExists("items") {
                let supportsCardProjection = try cardsSupportScheduleAggregates()
                for sql in Schema.migrationV17Statements where supportsCardProjection
                    || !sql.contains("item_browse_cards_") {
                    try execute(sql)
                }
                try backfillBrowseProjection()
            }

            if current < 18, try tableExists("item_types") {
                for sql in Schema.migrationV18Statements {
                    try execute(sql)
                }
            }

            if current < 19, try tableExists("new_card_introductions") {
                for sql in Schema.migrationV19Statements {
                    try execute(sql)
                }
            }

            if current < 20 {
                if try tableExists("cards"),
                   try columnExists("due_at", in: "cards"),
                   try columnExists("phase", in: "cards"),
                   try columnExists("is_suspended", in: "cards") {
                    try execute(Schema.migrationV20Statements[0])
                }
                if try tableExists("decks"),
                   try columnExists("new_cards_per_day", in: "decks") {
                    try execute(Schema.migrationV20Statements[1])
                }
            }

            if current < 21 {
                for sql in Schema.migrationV21StateStatements {
                    try execute(sql)
                }
                try backfillResourceRevisions()
                for table in [
                    "decks",
                    "item_types",
                    "items",
                    "cards",
                    "review_logs",
                    "review_reverts",
                    "media_assets",
                ] where try tableExists(table) {
                    for sql in Schema.apiChangeTrackingStatements(forExistingTable: table) {
                        try execute(sql)
                    }
                }
            }

            if current < 22 {
                try execute(
                    "CREATE TABLE IF NOT EXISTS library_aliases (alias_id TEXT PRIMARY KEY NOT NULL, canonical_id TEXT NOT NULL);"
                )
                for table in [
                    "library_item_types", "deck_included_item_types",
                    "deck_item_type_policy_entries", "scheduler_params",
                    "portable_item_type_mappings", "app_metadata",
                ] where try tableExists(table) {
                    for sql in Schema.syncChangeTrackingStatements(forExistingTable: table) {
                        try execute(sql)
                    }
                }
                try backfillExtendedSyncResourceRevisions()
            }

            if current < 23 {
                for sql in Schema.migrationV23Statements {
                    try execute(sql)
                }
                for sql in Schema.apiChangeTrackingStatements(forExistingTable: "study_responses") {
                    try execute(sql)
                }
            }

            if current < 24,
               try tableExists("cards"),
               try columnExists("deck_id", in: "cards"),
               try columnExists("due_at", in: "cards"),
               try columnExists("phase", in: "cards"),
               try columnExists("is_suspended", in: "cards") {
                for sql in Schema.migrationV24Statements {
                    try execute(sql)
                }
            }

            if current < 25 {
                for sql in Schema.migrationV25Statements {
                    try execute(sql)
                }
                if try tableExists("cards") {
                    if !(try columnExists("memory_model_version", in: "cards")) {
                        try execute("ALTER TABLE cards ADD COLUMN memory_model_version TEXT;")
                    }
                    if !(try columnExists("memory_parameter_set_id", in: "cards")) {
                        try execute("ALTER TABLE cards ADD COLUMN memory_parameter_set_id TEXT;")
                    }
                    if !(try columnExists("scheduling_history_origin", in: "cards")) {
                        try execute("ALTER TABLE cards ADD COLUMN scheduling_history_origin REAL;")
                    }
                }
                if try tableExists("review_logs") {
                    if !(try columnExists("memory_after", in: "review_logs")) {
                        try execute("ALTER TABLE review_logs ADD COLUMN memory_after BLOB;")
                    }
                    if !(try columnExists("scheduling_audit", in: "review_logs")) {
                        try execute("ALTER TABLE review_logs ADD COLUMN scheduling_audit BLOB;")
                    }
                }
                if try tableExists("scheduler_params") {
                    try execute(
                        """
                        INSERT OR IGNORE INTO quarantined_scheduler_params (
                            profile_id, parameters, optimized_at, sample_count,
                            log_loss, archived_at, reason
                        )
                        SELECT profile_id, parameters, optimized_at, sample_count,
                               log_loss, CAST(strftime('%s', 'now') AS REAL),
                               'Replaced by versioned upstream FSRS implementation'
                        FROM scheduler_params;
                        """
                    )
                }
            }

            if current < 26,
               try tableExists("decks"),
               !(try columnExists("sort_position", in: "decks")) {
                for sql in Schema.migrationV26Statements {
                    try execute(sql)
                }
            }

            if current < 27, try tableExists("cards") {
                for sql in Schema.migrationV27Statements {
                    try execute(sql)
                }
            }

            if current < 28 {
                try migrateSchedulerCohortsV28(now: .now)
            }

            if current < 29 {
                try restoreMissingLegacyReviewIntroductions()
            }

            if current < 31, try tableExists("item_types"), try tableExists("decks") {
                for sql in Schema.migrationV31Statements + Schema.scopeChangeTrackingStatements { try execute(sql) }
                try organizeLegacyItemTypes()
            }

            if current < 33, try tableExists("items"), try tableExists("item_types") {
                for sql in Schema.studyRelationStatements { try execute(sql) }
            }

            if current < 32 {
                for sql in Schema.learningTimeStatements { try execute(sql) }
            }

            if current < 34 {
                for sql in Schema.statisticsStatements { try execute(sql) }
                if try tableExists("cards"), try columnExists("memory",in:"cards"), try columnExists("scheduling_history_origin",in:"cards"),try tableExists("api_transaction_context"),try tableExists("review_reverts") {
                    for sql in Schema.statisticsTriggerStatements {try execute(sql)}
                }
            }

            if current < 35 {
                for sql in Schema.vocabularyStatements { try execute(sql) }
            }

            if current < 36, try tableExists("decks") {
                if try !columnExists("include_in_all_decks_study", in: "decks") {
                    try execute("""
                        ALTER TABLE decks ADD COLUMN include_in_all_decks_study INTEGER
                        NOT NULL DEFAULT 1 CHECK(include_in_all_decks_study IN (0, 1));
                        """)
                }
                try execute(Schema.allDecksStudyExclusionIndex)
            }

            if current < 38, try supportsVersionedCardReplay(), try tableExists("review_logs"),
               try tableExists("review_reverts") {
                for sql in Schema.reviewScheduleRepairStatements { try execute(sql) }
                try execute("""
                    INSERT OR IGNORE INTO review_schedule_dirty_cards
                    SELECT DISTINCT review_logs.card_id FROM review_logs JOIN cards ON cards.id = review_logs.card_id;
                    """)
            }

            if current < 39, try tableExists("cards"), try tableExists("items"),
               try columnExists("item_id", in: "cards"),
               try columnExists("deck_id", in: "cards"), try columnExists("deck_id", in: "items") {
                // Older clients could persist a card's stale deck after the
                // item's assignment had already arrived in a separate batch.
                try execute("""
                    UPDATE cards SET deck_id = items.deck_id
                    FROM items
                    WHERE cards.item_id = items.id AND cards.deck_id IS NOT items.deck_id;
                    """)
            }

            if current < 40, try tableExists("items"), try tableExists("item_types") {
                for sql in Schema.itemSearchIndexStatements { try execute(sql) }
                itemSearchIndexReady = true
                try backfillItemSearchIndex()
            }

            if current < 41, try tableExists("study_relation_state"), try tableExists("items") {
                for sql in Schema.studyRelationChangedItemStatements { try execute(sql) }
            }
            if current < 41, try tableExists("items") {
                try execute(Schema.itemCreationOrderIndexStatement)
            }
            if current < 42, try tableExists("items"), try !columnExists("source", in: "items") {
                try execute("ALTER TABLE items ADD COLUMN source BLOB;")
            }
            if current < 43, try tableExists("decks"), try tableExists("items"), try tableExists("cards"),
               try tableExists("item_types"), try tableExists("api_changes") {
                for sql in Schema.courseStatements { try execute(sql) }
                try migrateLegacyCoursesV43()
            }
            if current < 44, try tableExists("cards"), try tableExists("review_logs"),
               try tableExists("review_reverts"), try tableExists("study_relation_state") {
                // The state row starts dirty, so the first read builds the
                // projection. Existing setups have no progression, so that
                // build finds nothing to replay.
                for sql in Schema.studyPracticeStatements { try execute(sql) }
            }

            try execute(
                "UPDATE schema_version SET version = ?;",
                bindings: [.int(Int64(Schema.version))]
            )
        }
        changeTrackingReady = true
        studyRelationsReady = try tableExists("study_relation_state")
        studyPracticeReady = try tableExists("study_practice_state")
        itemSearchIndexReady = try tableExists("item_search_index")
    }

    private func migrateSchedulerCohortsV28(now: Date) throws {
        for suffix in ["insert", "update", "delete"] {
            try execute("DROP TRIGGER IF EXISTS api_track_scheduler_params_\(suffix);")
        }
        if try tableExists("api_changes") {
            try execute(
                "DELETE FROM api_changes WHERE resource_type = 'schedulingSettings' AND resource_id LIKE 'profile:%';"
            )
        }
        if try tableExists("resource_revisions") {
            try execute(
                "DELETE FROM resource_revisions WHERE resource_type = 'schedulingSettings' AND resource_id LIKE 'profile:%';"
            )
        }
        for sql in Schema.migrationV28Statements {
            try execute(sql)
        }

        if try tableExists("fsrs_parameter_sets"),
           !(try columnExists("cohort_id", in: "fsrs_parameter_sets")) {
            try execute("DROP TRIGGER IF EXISTS fsrs_parameter_sets_immutable_update;")
            try execute("ALTER TABLE fsrs_parameter_sets ADD COLUMN cohort_id TEXT;")
        }
        if try tableExists("fsrs_optimization_runs"),
           !(try columnExists("cohort_id", in: "fsrs_optimization_runs")) {
            try execute("DROP TRIGGER IF EXISTS fsrs_optimization_runs_immutable_update;")
            try execute("ALTER TABLE fsrs_optimization_runs ADD COLUMN cohort_id TEXT;")
        }

        let globalID = SchedulerPersistenceConstants.globalCohortID.uuidString
        let hasParameterSets = try tableExists("fsrs_parameter_sets")
        if hasParameterSets, try tableExists("scheduler_presets") {
            try execute(
                """
                INSERT OR IGNORE INTO scheduler_cohorts (
                    id, kind, canonical_signature, parent_cohort_id,
                    active_parameter_set_id, is_dirty, dirty_revision,
                    created_at, updated_at
                ) VALUES (
                    ?, 'global', 'global', NULL,
                    (SELECT active_parameter_set_id FROM scheduler_presets WHERE id = ?),
                    1, 1, ?, ?
                );
                """,
                bindings: [
                    .text(globalID),
                    .text(SchedulerPersistenceConstants.sharedPresetID.uuidString),
                    .double(now.timeIntervalSince1970),
                    .double(now.timeIntervalSince1970),
                ]
            )
        } else if hasParameterSets {
            try execute(
                """
                INSERT OR IGNORE INTO scheduler_cohorts (
                    id, kind, canonical_signature, parent_cohort_id,
                    active_parameter_set_id, is_dirty, dirty_revision,
                    created_at, updated_at
                ) VALUES (?, 'global', 'global', NULL, NULL, 1, 1, ?, ?);
                """,
                bindings: [
                    .text(globalID), .double(now.timeIntervalSince1970),
                    .double(now.timeIntervalSince1970),
                ]
            )
        }
        if try tableExists("fsrs_parameter_sets") {
            try execute(
                "UPDATE fsrs_parameter_sets SET cohort_id = ? WHERE cohort_id IS NULL;",
                bindings: [.text(globalID)]
            )
        }
        if try tableExists("fsrs_optimization_runs") {
            try execute(
                "UPDATE fsrs_optimization_runs SET cohort_id = ? WHERE cohort_id IS NULL;",
                bindings: [.text(globalID)]
            )
        }
        if try tableExists("scheduler_presets") {
            try execute(
                """
                UPDATE scheduler_cohorts
                SET active_parameter_set_id = COALESCE(
                    active_parameter_set_id,
                    (SELECT active_parameter_set_id FROM scheduler_presets WHERE id = ?)
                )
                WHERE id = ?;
                """,
                bindings: [
                    .text(SchedulerPersistenceConstants.sharedPresetID.uuidString),
                    .text(globalID),
                ]
            )
        }

        if try tableExists("cards"), try tableExists("items"),
           try columnExists("item_id", in: "cards"),
           try columnExists("template_id", in: "cards"),
           try columnExists("scheduling_history_origin", in: "cards"),
           try columnExists("item_type_id", in: "items") {
            let rows = try query(
                """
                SELECT cards.id AS card_id, cards.template_id AS template_id,
                       cards.scheduling_history_origin AS history_origin,
                       items.item_type_id AS item_type_id
                FROM cards JOIN items ON items.id = cards.item_id;
                """
            )
            for row in rows {
                guard let cardText = row["card_id"] as? String,
                      let cardID = UUID(uuidString: cardText),
                      let typeText = row["item_type_id"] as? String,
                      let itemTypeID = UUID(uuidString: typeText),
                      let templateText = row["template_id"] as? String,
                      let templateID = UUID(uuidString: templateText)
                else { continue }
                let cohortID = SchedulerPersistenceConstants.cardKindCohortID(
                    itemTypeID: itemTypeID,
                    templateID: templateID
                )
                let signature = itemTypeID.uuidString.lowercased() + "|"
                    + templateID.uuidString.lowercased()
                try execute(
                    """
                    INSERT OR IGNORE INTO scheduler_cohorts (
                        id, kind, canonical_signature, parent_cohort_id,
                        is_dirty, dirty_revision, created_at, updated_at
                    ) VALUES (?, 'cardKind', ?, ?, 1, 1, ?, ?);
                    """,
                    bindings: [
                        .text(cohortID.uuidString), .text(signature), .text(globalID),
                        .double(now.timeIntervalSince1970), .double(now.timeIntervalSince1970),
                    ]
                )
                try execute(
                    """
                    INSERT OR IGNORE INTO scheduler_card_history (
                        card_id, cohort_id, item_type_id_at_assignment,
                        template_id_at_assignment, history_origin, updated_at
                    ) VALUES (?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .text(cardID.uuidString), .text(cohortID.uuidString),
                        .text(itemTypeID.uuidString), .text(templateID.uuidString),
                        (row["history_origin"] as? Double).map(Binding.double) ?? .null,
                        .double(now.timeIntervalSince1970),
                    ]
                )
            }
        }

        if try tableExists("fsrs_parameter_sets") {
            try execute(
                """
                CREATE TRIGGER IF NOT EXISTS fsrs_parameter_sets_immutable_update
                BEFORE UPDATE ON fsrs_parameter_sets
                BEGIN SELECT RAISE(ABORT, 'FSRS parameter sets are immutable'); END;
                """
            )
        }
        if try tableExists("fsrs_optimization_runs") {
            try execute(
                """
                CREATE TRIGGER IF NOT EXISTS fsrs_optimization_runs_immutable_update
                BEFORE UPDATE ON fsrs_optimization_runs
                BEGIN SELECT RAISE(ABORT, 'FSRS optimization runs are immutable'); END;
                """
            )
        }
    }

    func ensureTemplateDefinitionFormat() throws {
        let key = "template_definition_format"
        if let value = try metadataValue(forKey: key) {
            guard value == "2" else {
                throw DatabaseError.templateDefinitionMigrationRequired
            }
            return
        }
        let rows = try query("SELECT COUNT(*) AS count FROM item_types;")
        let count = (rows.first?["count"] as? Int64) ?? 0
        let usesCompositionFormat = count == 0 ? true : try storedDefinitionsUseCompositionFormat()
        guard usesCompositionFormat else {
            throw DatabaseError.templateDefinitionMigrationRequired
        }
        try setMetadataValue("2", forKey: key)
    }

    /// Structural detection handles synthetic historical-schema fixtures that
    /// already contain current definitions. It does not decode or convert the
    /// legacy format; real prompt/answer definitions still require the tool.
    private func storedDefinitionsUseCompositionFormat() throws -> Bool {
        for row in try query("SELECT definition FROM item_types;") {
            guard let data = payload(row, "definition"),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let templates = object["templates"] as? [[String: Any]],
                  templates.allSatisfy({ $0["layout"] != nil && $0["components"] != nil })
            else { return false }
        }
        return true
    }

    /// Existing resources begin at revision one without manufacturing change
    /// history that predates the local API. Tables absent from deliberately
    /// minimal migration fixtures are skipped.
    private func backfillResourceRevisions() throws {
        let tracked: [(table: String, resourceType: String, idColumn: String)] = [
            ("decks", "deck", "id"),
            ("item_types", "itemType", "id"),
            ("items", "item", "id"),
            ("cards", "card", "id"),
            ("review_logs", "review", "id"),
            ("review_reverts", "reviewRevert", "id"),
            ("media_assets", "media", "hash"),
        ]
        let now = Date.now.timeIntervalSince1970
        for entry in tracked where try tableExists(entry.table) {
            try execute(
                """
                INSERT OR IGNORE INTO resource_revisions (
                    resource_type, resource_id, revision, updated_at, is_deleted
                )
                SELECT ?, \(entry.idColumn), 1, ?, 0 FROM \(entry.table);
                """,
                bindings: [.text(entry.resourceType), .double(now)]
            )
        }
    }

    private func backfillExtendedSyncResourceRevisions() throws {
        let now = Date.now.timeIntervalSince1970
        let rows: [(table: String, kind: String, sql: String)] = [
            ("library_item_types", "itemTypeMembership", "SELECT 'library:' || item_type_id AS id FROM library_item_types"),
            ("deck_included_item_types", "itemTypeMembership", "SELECT 'included:' || root_deck_id || ':' || item_type_id AS id FROM deck_included_item_types"),
            ("deck_item_type_policy_entries", "itemTypeMembership", "SELECT 'policy:' || deck_id || ':' || item_type_id AS id FROM deck_item_type_policy_entries"),
            ("scheduler_params", "schedulingSettings", "SELECT 'profile:' || profile_id AS id FROM scheduler_params"),
            ("app_metadata", "schedulingSettings", "SELECT 'rollover' AS id FROM app_metadata WHERE key = 'study_day_rollover_minutes'"),
            ("portable_item_type_mappings", "portableTypeMapping", "SELECT origin_library_id || ':' || origin_type_id || ':' || schema_digest AS id FROM portable_item_type_mappings"),
            ("app_metadata", "library", "SELECT value AS id FROM app_metadata WHERE key = 'library_id'"),
        ]
        for row in rows where try tableExists(row.table) {
            try execute(
                "INSERT OR IGNORE INTO resource_revisions (resource_type, resource_id, revision, updated_at, is_deleted) SELECT ?, id, 1, ?, 0 FROM (\(row.sql));",
                bindings: [.text(row.kind), .double(now)]
            )
        }
    }

    /// Returns this library's durable identity, creating it once when absent.
    /// The value is stored as metadata so moves and subsequent launches retain it.
    func getOrCreateLibraryID() throws -> UUID {
        let key = "library_id"
        let rows = try query(
            "SELECT value FROM app_metadata WHERE key = ? LIMIT 1;",
            bindings: [.text(key)]
        )
        if let value = rows.first?["value"] as? String {
            guard let id = UUID(uuidString: value) else {
                throw DatabaseError.decodingFailed
            }
            return id
        }

        let id = UUID()
        try execute(
            """
            INSERT INTO app_metadata (key, value)
            VALUES (?, ?)
            ON CONFLICT(key) DO NOTHING;
            """,
            bindings: [.text(key), .text(id.uuidString)]
        )
        guard let persisted = try query(
            "SELECT value FROM app_metadata WHERE key = ? LIMIT 1;",
            bindings: [.text(key)]
        ).first?["value"] as? String,
              let persistedID = UUID(uuidString: persisted)
        else {
            throw DatabaseError.decodingFailed
        }
        return persistedID
    }

    func recordLibraryAlias(_ aliasID: UUID, canonicalID: UUID) throws {
        guard aliasID != canonicalID else { return }
        try execute(
            "INSERT INTO library_aliases (alias_id, canonical_id) VALUES (?, ?) ON CONFLICT(alias_id) DO UPDATE SET canonical_id = excluded.canonical_id;",
            bindings: [.text(aliasID.uuidString), .text(canonicalID.uuidString)]
        )
    }

    func fetchLibraryAliases(canonicalID: UUID) throws -> Set<UUID> {
        Set(try query(
            "SELECT alias_id FROM library_aliases WHERE canonical_id = ? ORDER BY alias_id;",
            bindings: [.text(canonicalID.uuidString)]
        ).compactMap { ($0["alias_id"] as? String).flatMap(UUID.init(uuidString:)) })
    }

    func libraryID() throws -> UUID {
        try getOrCreateLibraryID()
    }

    func recordSyncItemTypeAlias(remoteID: UUID, localID: UUID) throws {
        try setMetadataValue(localID.uuidString, forKey: "sync_item_type_alias_\(remoteID.uuidString)")
    }

    func syncItemTypeAliases() throws -> [UUID: UUID] {
        var aliases: [UUID: UUID] = [:]
        for row in try query("SELECT key, value FROM app_metadata WHERE key LIKE 'sync_item_type_alias_%';") {
            guard let key = row["key"] as? String, let value = row["value"] as? String,
                  let remote = UUID(uuidString: String(key.dropFirst("sync_item_type_alias_".count))),
                  let local = UUID(uuidString: value) else { throw DatabaseError.decodingFailed }
            aliases[remote] = local
        }
        return aliases
    }

    func metadataValue(forKey key: String) throws -> String? {
        try query(
            "SELECT value FROM app_metadata WHERE key = ? LIMIT 1;",
            bindings: [.text(key)]
        ).first?["value"] as? String
    }

    func setMetadataValue(_ value: String, forKey key: String) throws {
        try execute(
            """
            INSERT INTO app_metadata (key, value)
            VALUES (?, ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value;
            """,
            bindings: [.text(key), .text(value)]
        )
    }

    func currentChangeCursor() throws -> Int64 {
        try query("SELECT COALESCE(MAX(cursor), 0) AS cursor FROM api_changes;")
            .first?["cursor"] as? Int64 ?? 0
    }

    func libraryChangeNotifications(includeMedia: Bool = true) -> AsyncStream<Int64> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Int64>.makeStream(bufferingPolicy: .bufferingNewest(1))
        lastNotifiedChangeCursor = (try? currentChangeCursor()) ?? lastNotifiedChangeCursor
        changeObservers[id] = (continuation, includeMedia)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeChangeObserver(id) }
        }
        return stream
    }

    private func removeChangeObserver(_ id: UUID) { changeObservers[id] = nil }

    /// File arrival and reservation updates do not change the library's
    /// item, deck, or scheduling projections.
    func latestNonMediaChange(after cursor: Int64 = 0) throws -> Int64? {
        try query(
            """
            SELECT cursor FROM api_changes
            WHERE cursor > ? AND resource_type != ?
            ORDER BY cursor DESC LIMIT 1;
            """,
            bindings: [.int(cursor), .text(LibraryResourceKind.media.rawValue)]
        ).first?["cursor"] as? Int64
    }

    private func publishCommittedChanges() {
        guard !changeObservers.isEmpty, changeTrackingReady, let handle,
              sqlite3_get_autocommit(handle) != 0,
              let cursor = try? currentChangeCursor(), cursor > lastNotifiedChangeCursor else { return }
        let contentCursor: Int64?
        if changeObservers.values.contains(where: { !$0.includeMedia }) {
            do { contentCursor = try latestNonMediaChange(after: lastNotifiedChangeCursor) }
            catch { contentCursor = cursor }
        } else {
            contentCursor = nil
        }
        lastNotifiedChangeCursor = cursor
        Logger(subsystem: "com.neoanki2.sync", category: "Latency").info("SQLite journal committed cursor=\(cursor)")
        for observer in changeObservers.values {
            if let event = observer.includeMedia ? cursor : contentCursor {
                observer.continuation.yield(event)
            }
        }
    }

    func oldestChangeCursor() throws -> Int64? {
        try query("SELECT MIN(cursor) AS cursor FROM api_changes;")
            .first?["cursor"] as? Int64
    }

    func fetchLibraryChanges(after cursor: Int64, limit: Int) throws -> [LibraryChange] {
        try query(
            """
            SELECT cursor, transaction_id, sequence, event_type, resource_type,
                   resource_id, revision, is_tombstone, occurred_at
            FROM api_changes
            WHERE cursor > ?
            ORDER BY cursor ASC
            LIMIT ?;
            """,
            bindings: [.int(cursor), .int(Int64(limit))]
        ).map { row in
            guard
                let cursor = row["cursor"] as? Int64,
                let transactionText = row["transaction_id"] as? String,
                let transactionID = UUID(uuidString: transactionText),
                let sequence = row["sequence"] as? Int64,
                let eventType = row["event_type"] as? String,
                let resourceType = row["resource_type"] as? String,
                let resourceID = row["resource_id"] as? String,
                let revision = row["revision"] as? Int64,
                let isTombstone = row["is_tombstone"] as? Int64,
                let occurredAt = row["occurred_at"] as? Double
            else {
                throw DatabaseError.decodingFailed
            }
            return LibraryChange(
                cursor: cursor,
                transactionID: transactionID,
                sequence: Int(sequence),
                eventType: eventType,
                resourceType: resourceType,
                resourceID: resourceID,
                revision: Int(revision),
                isTombstone: isTombstone != 0,
                occurredAt: Date(timeIntervalSince1970: occurredAt)
            )
        }
    }

    func fetchResourceRevision(
        resourceType: String,
        resourceID: String
    ) throws -> LibraryResourceRevision? {
        guard let row = try query(
            """
            SELECT revision, updated_at, is_deleted
            FROM resource_revisions
            WHERE resource_type = ? AND resource_id = ?
            LIMIT 1;
            """,
            bindings: [.text(resourceType), .text(resourceID)]
        ).first else {
            return nil
        }
        guard
            let revision = row["revision"] as? Int64,
            let updatedAt = row["updated_at"] as? Double,
            let isDeleted = row["is_deleted"] as? Int64
        else {
            throw DatabaseError.decodingFailed
        }
        return LibraryResourceRevision(
            resourceType: resourceType,
            resourceID: resourceID,
            revision: Int(revision),
            updatedAt: Date(timeIntervalSince1970: updatedAt),
            isDeleted: isDeleted != 0
        )
    }

    func fetchResourceRevisionSnapshot() throws -> [LibraryResourceRevision] {
        try query("SELECT resource_type, resource_id, revision, updated_at, is_deleted FROM resource_revisions ORDER BY updated_at, resource_type, resource_id;").map { row in
            guard let kind = row["resource_type"] as? String,
                  let id = row["resource_id"] as? String,
                  let revision = row["revision"] as? Int64,
                  let updatedAt = row["updated_at"] as? Double,
                  let deleted = row["is_deleted"] as? Int64 else { throw DatabaseError.decodingFailed }
            return LibraryResourceRevision(resourceType: kind, resourceID: id, revision: Int(revision), updatedAt: Date(timeIntervalSince1970: updatedAt), isDeleted: deleted != 0)
        }
    }

    func pruneLibraryChanges(before cutoff: Date, minimumRetained: Int) throws -> Int {
        let boundary = try query(
            """
            SELECT cursor FROM api_changes
            ORDER BY cursor DESC
            LIMIT 1 OFFSET ?;
            """,
            bindings: [.int(Int64(minimumRetained - 1))]
        ).first?["cursor"] as? Int64
        guard let boundary else { return 0 }
        try execute(
            """
            DELETE FROM api_changes
            WHERE occurred_at < ? AND cursor < ?;
            """,
            bindings: [.double(cutoff.timeIntervalSince1970), .int(boundary)]
        )
        return Int(sqlite3_changes(handle))
    }

    func claimIdempotency(
        clientID: UUID,
        route: String,
        key: String,
        requestHash: String,
        resultResourceID: String?,
        now: Date
    ) throws -> IdempotencyClaim {
        try inTransaction {
            let bindings: [Binding] = [
                .text(clientID.uuidString.lowercased()),
                .text(route),
                .text(key),
            ]
            if let row = try query(
                """
                SELECT request_hash, state, result_resource_id,
                       response_status, response_body
                FROM api_idempotency
                WHERE client_id = ? AND route = ? AND idempotency_key = ?
                LIMIT 1;
                """,
                bindings: bindings
            ).first {
                guard row["request_hash"] as? String == requestHash else {
                    throw DatabaseError.idempotencyConflict
                }
                let resourceID = row["result_resource_id"] as? String
                if row["state"] as? String == "completed" {
                    guard
                        let status = row["response_status"] as? Int64,
                        let response = row["response_body"] as? Data
                    else {
                        throw DatabaseError.decodingFailed
                    }
                    return .completed(
                        resultResourceID: resourceID,
                        status: Int(status),
                        responseBody: response
                    )
                }
                return .pending(resultResourceID: resourceID)
            }

            try execute(
                """
                INSERT INTO api_idempotency (
                    client_id, route, idempotency_key, request_hash, state,
                    result_resource_id, created_at
                ) VALUES (?, ?, ?, ?, 'pending', ?, ?);
                """,
                bindings: bindings + [
                    .text(requestHash),
                    resultResourceID.map(Binding.text) ?? .null,
                    .double(now.timeIntervalSince1970),
                ]
            )
            return .claimed(resultResourceID: resultResourceID)
        }
    }

    func idempotencyClaim(
        clientID: UUID,
        route: String,
        key: String,
        requestHash: String
    ) throws -> IdempotencyClaim? {
        guard let row = try query(
            """
            SELECT request_hash, state, result_resource_id,
                   response_status, response_body
            FROM api_idempotency
            WHERE client_id = ? AND route = ? AND idempotency_key = ?
            LIMIT 1;
            """,
            bindings: [
                .text(clientID.uuidString.lowercased()),
                .text(route),
                .text(key),
            ]
        ).first else { return nil }
        guard row["request_hash"] as? String == requestHash else {
            throw DatabaseError.idempotencyConflict
        }
        let resourceID = row["result_resource_id"] as? String
        guard row["state"] as? String == "completed" else {
            return .pending(resultResourceID: resourceID)
        }
        guard let status = row["response_status"] as? Int64,
              let response = row["response_body"] as? Data
        else {
            throw DatabaseError.decodingFailed
        }
        return .completed(
            resultResourceID: resourceID,
            status: Int(status),
            responseBody: response
        )
    }

    func completeIdempotency(
        clientID: UUID,
        route: String,
        key: String,
        requestHash: String,
        status: Int,
        responseBody: Data,
        now: Date
    ) throws {
        try inTransaction {
            guard let row = try query(
                """
                SELECT request_hash, state
                FROM api_idempotency
                WHERE client_id = ? AND route = ? AND idempotency_key = ?
                LIMIT 1;
                """,
                bindings: [
                    .text(clientID.uuidString.lowercased()),
                    .text(route),
                    .text(key),
                ]
            ).first else {
                throw DatabaseError.idempotencyRecordNotFound
            }
            guard row["request_hash"] as? String == requestHash else {
                throw DatabaseError.idempotencyConflict
            }
            if row["state"] as? String == "completed" { return }

            try execute(
                """
                UPDATE api_idempotency
                SET state = 'completed', response_status = ?, response_body = ?, completed_at = ?
                WHERE client_id = ? AND route = ? AND idempotency_key = ?;
                """,
                bindings: [
                    .int(Int64(status)),
                    .blob(responseBody),
                    .double(now.timeIntervalSince1970),
                    .text(clientID.uuidString.lowercased()),
                    .text(route),
                    .text(key),
                ]
            )
        }
    }

    func pruneIdempotencyRecords(before cutoff: Date) throws -> Int {
        try execute(
            "DELETE FROM api_idempotency WHERE created_at < ?;",
            bindings: [.double(cutoff.timeIntervalSince1970)]
        )
        return Int(sqlite3_changes(handle))
    }

    func portableDeckLibrarySnapshot(rootDeckID: UUID) throws -> PortableDeckLibrarySnapshot {
        try execute("BEGIN DEFERRED TRANSACTION;")
        do {
            let decks = try fetchAllDecks()
            let summaries = decks.map {
                DeckSummary(
                    id: $0.id,
                    name: $0.name,
                    parentID: $0.parentID,
                    itemCount: 0,
                    dueCount: 0
                )
            }
            let selectedDeckIDs = decks.contains(where: { $0.id == rootDeckID })
                ? DeckTree.descendantIDs(of: rootDeckID, in: summaries)
                : []
            let snapshot = PortableDeckLibrarySnapshot(
                libraryID: try getOrCreateLibraryID(),
                decks: decks,
                items: try fetchItems(deckIDs: selectedDeckIDs),
                itemTypes: try fetchAllItemTypes(),
                mappings: try allPortableItemTypeMappings(),
                includedItemTypes: try fetchIncludedItemTypeOwners(),
                itemTypePolicies: try fetchDeckItemTypePolicyEntries(),
                deckTypeSettings: try fetchDeckTypeSettings()
            )
            try execute("COMMIT;")
            return snapshot
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    func lookupPortableItemTypeMapping(
        originLibraryID: UUID,
        originTypeID: UUID,
        schemaDigest: String
    ) throws -> UUID? {
        guard Self.isValidSHA256Digest(schemaDigest) else {
            throw DatabaseError.queryFailed("Portable item-type schema digest is invalid.")
        }
        let rows = try query(
            """
            SELECT local_type_id
            FROM portable_item_type_mappings
            WHERE origin_library_id = ?
              AND origin_type_id = ?
              AND schema_digest = ?
            LIMIT 1;
            """,
            bindings: [
                .text(originLibraryID.uuidString),
                .text(originTypeID.uuidString),
                .text(schemaDigest),
            ]
        )
        guard let value = rows.first?["local_type_id"] as? String else { return nil }
        guard let id = UUID(uuidString: value) else {
            throw DatabaseError.decodingFailed
        }
        return id
    }

    /// Finds an already mapped local type with the same canonical schema,
    /// regardless of origin, so imports can deduplicate equivalent definitions.
    func lookupPortableItemTypeMapping(schemaDigest: String) throws -> UUID? {
        guard Self.isValidSHA256Digest(schemaDigest) else {
            throw DatabaseError.queryFailed("Portable item-type schema digest is invalid.")
        }
        let rows = try query(
            """
            SELECT local_type_id
            FROM portable_item_type_mappings
            WHERE schema_digest = ?
            ORDER BY rowid ASC
            LIMIT 1;
            """,
            bindings: [.text(schemaDigest)]
        )
        guard let value = rows.first?["local_type_id"] as? String else { return nil }
        guard let id = UUID(uuidString: value) else {
            throw DatabaseError.decodingFailed
        }
        return id
    }

    func persistPortableItemTypeMapping(
        originLibraryID: UUID,
        originTypeID: UUID,
        schemaDigest: String,
        localTypeID: UUID
    ) throws {
        guard Self.isValidSHA256Digest(schemaDigest) else {
            throw DatabaseError.executeFailed("Portable item-type schema digest is invalid.")
        }
        try execute(
            """
            INSERT INTO portable_item_type_mappings (
                origin_library_id, origin_type_id, schema_digest, local_type_id
            )
            VALUES (?, ?, ?, ?)
            ON CONFLICT(origin_library_id, origin_type_id, schema_digest)
            DO UPDATE SET local_type_id = excluded.local_type_id;
            """,
            bindings: [
                .text(originLibraryID.uuidString),
                .text(originTypeID.uuidString),
                .text(schemaDigest),
                .text(localTypeID.uuidString),
            ]
        )
    }

    func portableItemTypeMappings(originLibraryID: UUID, originTypeID: UUID) throws
        -> [(digest: String, localTypeID: UUID)]
    {
        try query(
            """
            SELECT schema_digest, local_type_id FROM portable_item_type_mappings
            WHERE origin_library_id = ? AND origin_type_id = ? ORDER BY rowid;
            """,
            bindings: [.text(originLibraryID.uuidString), .text(originTypeID.uuidString)]
        ).compactMap { row in
            guard let digest = row["schema_digest"] as? String,
                  let local = (row["local_type_id"] as? String).flatMap(UUID.init(uuidString:))
            else { return nil }
            return (digest, local)
        }
    }

    func portableItemTypeOrigin(localTypeID: UUID) throws
        -> (libraryID: UUID, typeID: UUID, digest: String)?
    {
        let rows = try query(
            """
            SELECT origin_library_id, origin_type_id, schema_digest
            FROM portable_item_type_mappings WHERE local_type_id = ?
            ORDER BY rowid LIMIT 1;
            """,
            bindings: [.text(localTypeID.uuidString)]
        )
        guard let row = rows.first,
              let library = (row["origin_library_id"] as? String).flatMap(UUID.init(uuidString:)),
              let type = (row["origin_type_id"] as? String).flatMap(UUID.init(uuidString:)),
              let digest = row["schema_digest"] as? String
        else { return nil }
        return (library, type, digest)
    }

    func allPortableItemTypeMappings() throws -> [PortableDeckTypeMapping] {
        try query(
            """
            SELECT origin_library_id, origin_type_id, schema_digest, local_type_id
            FROM portable_item_type_mappings ORDER BY rowid;
            """
        ).compactMap { row in
            guard let originLibrary = (row["origin_library_id"] as? String)
                    .flatMap(UUID.init(uuidString:)),
                  let originType = (row["origin_type_id"] as? String)
                    .flatMap(UUID.init(uuidString:)),
                  let digest = row["schema_digest"] as? String,
                  Self.isValidSHA256Digest(digest),
                  let local = (row["local_type_id"] as? String)
                    .flatMap(UUID.init(uuidString:))
            else { return nil }
            return PortableDeckTypeMapping(
                originLibraryID: originLibrary,
                originTypeID: originType,
                digest: digest,
                localTypeID: local
            )
        }
    }

    /// Seeds the configured first-run starters exactly once. The marker and
    /// inserts share a transaction so an interrupted launch can safely retry.
    func seedStarterItemTypesIfNeeded(_ itemTypes: [ItemType]) throws {
        try inTransaction {
            let marker = try query(
                "SELECT value FROM app_metadata WHERE key = ? LIMIT 1;",
                bindings: [.text("starter_item_types_seeded")]
            )
            guard marker.isEmpty else { return }

            for itemType in itemTypes {
                let data = try encode(itemType)
                try execute(
                    """
                    INSERT INTO item_types (id, name, definition)
                    VALUES (?, ?, ?)
                    ON CONFLICT(id) DO NOTHING;
                    """,
                    bindings: [
                        .text(itemType.id.uuidString),
                        .text(itemType.name),
                        .blob(data),
                    ]
                )
                try execute(
                    """
                    INSERT INTO library_item_types (item_type_id)
                    VALUES (?)
                    ON CONFLICT(item_type_id) DO NOTHING;
                    """,
                    bindings: [.text(itemType.id.uuidString)]
                )
            }

            try execute(
                """
                INSERT INTO app_metadata (key, value)
                VALUES (?, ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value;
                """,
                bindings: [
                    .text("starter_item_types_seeded"),
                    .text("1"),
                ]
            )
        }
    }

    func fetchItemType(id: UUID) throws -> ItemType? {
        let rows = try query(
            "SELECT definition FROM item_types WHERE id = ? LIMIT 1;",
            bindings: [.text(id.uuidString)]
        )
        guard let row = rows.first, let data = payload(row, "definition") else { return nil }
        return try decode(ItemType.self, from: data)
    }

    /// Returns nil for an independently corrupt definition while preserving
    /// database/query failures for the caller.
    func fetchValidatedItemType(id: UUID) throws -> ItemType? {
        let rows = try query(
            "SELECT definition FROM item_types WHERE id = ? LIMIT 1;",
            bindings: [.text(id.uuidString)]
        )
        guard let row = rows.first, let data = payload(row, "definition") else { return nil }
        do {
            let itemType = try decode(ItemType.self, from: data)
            try ItemTypeValidation.validate(itemType)
            return itemType
        } catch is DecodingError {
            return nil
        } catch is DatabaseError {
            return nil
        }
    }

    func fetchItemType(named name: String) throws -> ItemType? {
        let rows = try query(
            "SELECT definition FROM item_types WHERE name = ? LIMIT 1;",
            bindings: [.text(name)]
        )
        guard let row = rows.first, let data = payload(row, "definition") else { return nil }
        return try decode(ItemType.self, from: data)
    }

    func insertItemType(_ itemType: ItemType) throws {
        let data = try encode(itemType)
        try execute(
            """
            INSERT INTO item_types (id, name, definition)
            VALUES (?, ?, ?);
            """,
            bindings: [
                .text(itemType.id.uuidString),
                .text(itemType.name),
                .blob(data),
            ]
        )
    }

    func insertLibraryItemType(_ itemType: ItemType) throws {
        try inTransaction {
            try insertItemType(itemType)
            try markItemTypeAsLibrary(itemType.id)
        }
    }

    func markItemTypeAsLibrary(_ id: UUID) throws {
        try execute(
            """
            INSERT INTO library_item_types (item_type_id)
            VALUES (?)
            ON CONFLICT(item_type_id) DO NOTHING;
            """,
            bindings: [.text(id.uuidString)]
        )
    }

    func fetchLibraryItemTypeIDs() throws -> Set<UUID> {
        Set(try query(
            "SELECT item_type_id FROM library_item_types ORDER BY item_type_id;"
        ).compactMap { row in
            (row["item_type_id"] as? String).flatMap(UUID.init(uuidString:))
        })
    }

    func fetchIncludedItemTypeOwners() throws -> [IncludedItemTypeOwner] {
        try query(
            """
            SELECT root_deck_id, item_type_id, ordinal
            FROM deck_included_item_types
            ORDER BY root_deck_id, ordinal;
            """
        ).compactMap { row in
            guard let rootText = row["root_deck_id"] as? String,
                  let rootID = UUID(uuidString: rootText),
                  let typeText = row["item_type_id"] as? String,
                  let typeID = UUID(uuidString: typeText),
                  let ordinal = row["ordinal"] as? Int64
            else { return nil }
            return IncludedItemTypeOwner(
                rootDeckID: rootID,
                itemTypeID: typeID,
                ordinal: Int(ordinal)
            )
        }
    }

    func fetchDeckItemTypePolicyEntries() throws -> [DeckItemTypePolicyEntry] {
        try query(
            """
            SELECT deck_id, item_type_id, ordinal, is_default
            FROM deck_item_type_policy_entries
            ORDER BY deck_id, ordinal;
            """
        ).compactMap { row in
            guard let deckText = row["deck_id"] as? String,
                  let deckID = UUID(uuidString: deckText),
                  let typeText = row["item_type_id"] as? String,
                  let typeID = UUID(uuidString: typeText),
                  let ordinal = row["ordinal"] as? Int64,
                  let isDefault = row["is_default"] as? Int64
            else { return nil }
            return DeckItemTypePolicyEntry(
                deckID: deckID,
                itemTypeID: typeID,
                ordinal: Int(ordinal),
                isDefault: isDefault != 0
            )
        }
    }

    func updateItemType(_ itemType: ItemType) throws {
        let data = try encode(itemType)
        try execute(
            """
            INSERT INTO item_types (id, name, definition)
            VALUES (?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                definition = excluded.definition;
            """,
            bindings: [
                .text(itemType.id.uuidString),
                .text(itemType.name),
                .blob(data),
            ]
        )
    }

    func updateItemTypeAndSyncCards(
        previous: ItemType?,
        updated: ItemType,
        now: Date
    ) throws {
        try inTransaction(recordNativeCommand: true) {
            try updateItemType(updated)
            if let previous {
                try syncCards(from: previous, to: updated, now: now)
            }
            try refreshBrowseProjection(itemTypeID: updated.id)
        }
    }

    func prepareItemTypeUpdateAuthorization(
        expectedOriginal: ItemType,
        updated: ItemType
    ) throws -> ItemTypeUpdateAuthorization {
        try inTransaction {
            guard let current = try fetchItemType(id: updated.id) else {
                throw DatabaseError.itemTypeNotFound(updated.id)
            }
            guard current == expectedOriginal else {
                throw ItemTypeUpdateError.staleDefinition(updated.id)
            }
            let items = try fetchItems(itemTypeID: updated.id).map(\.item)
            let retirementPlan = try generatedCardRetirementPlan(
                from: current,
                to: updated,
                items: items
            )
            let schema = itemTypeSchemaImpactState(
                from: current,
                to: updated,
                items: items
            )
            return ItemTypeUpdateAuthorization(
                expectedOriginal: current,
                expectedGeneratedCardRetirementIDs: retirementPlan.cardIDs,
                expectedStudyResponseDeletionIDs: try studyResponseIDs(
                    cardIDs: retirementPlan.cardIDs
                ),
                expectedSchemaImpactState: schema.state,
                schemaChangeImpact: schema.impact,
                cardCreationPreview: retirementPlan.preview,
                hasExistingCards: retirementPlan.hasExistingCards
            )
        }
    }

    func updateItemTypeAndSyncCards(
        updated: ItemType,
        authorization: ItemTypeUpdateAuthorization,
        now: Date
    ) throws {
        try inTransaction(recordNativeCommand: true) {
            guard let current = try fetchItemType(id: updated.id) else {
                throw DatabaseError.itemTypeNotFound(updated.id)
            }
            guard current == authorization.expectedOriginal else {
                throw ItemTypeUpdateError.staleDefinition(updated.id)
            }

            let items = try fetchItems(itemTypeID: updated.id).map(\.item)
            let retirementPlan = try generatedCardRetirementPlan(
                from: current,
                to: updated,
                items: items
            )
            guard retirementPlan.cardIDs == authorization.expectedGeneratedCardRetirementIDs else {
                throw ItemTypeUpdateError.generatedCardRetirementImpactChanged(
                    expected: authorization.expectedGeneratedCardRetirementCount,
                    actual: retirementPlan.cardIDs.count
                )
            }
            if let preview = authorization.cardCreationPreview, preview != retirementPlan.preview {
                throw ItemTypeUpdateError.cardCreationPreviewChanged
            }
            let currentResponseIDs = try studyResponseIDs(cardIDs: retirementPlan.cardIDs)
            guard currentResponseIDs == authorization.expectedStudyResponseDeletionIDs else {
                throw ItemTypeUpdateError.studyResponseImpactChanged(
                    expected: authorization.expectedStudyResponseDeletionCount,
                    actual: currentResponseIDs.count
                )
            }

            let currentSchema = itemTypeSchemaImpactState(
                from: current,
                to: updated,
                items: items
            )
            guard currentSchema.state == authorization.expectedSchemaImpactState else {
                throw ItemTypeUpdateError.schemaImpactChanged(
                    expected: authorization.schemaChangeImpact.affectedItemCount,
                    actual: currentSchema.impact.affectedItemCount
                )
            }

            // A guarded no-op still performs every authorization comparison so
            // external changes are detected, but deliberately emits no writes.
            guard updated != current else { return }

            try updateItemType(updated)
            try syncCards(
                from: current,
                to: updated,
                now: now
            )
            try refreshBrowseProjection(itemTypeID: updated.id)
        }
    }

    func fetchItemTypesWithCorruption() throws -> ItemTypeLoadResult {
        let rows = try query(
            """
            SELECT id, name, definition
            FROM item_types
            ORDER BY name ASC;
            """
        )

        var itemTypes: [ItemType] = []
        var corruptions: [QuarantinedItemTypeDefinition] = []
        for row in rows {
            let persistedID = row["id"] as? String ?? ""
            let name = row["name"] as? String ?? "Unnamed item type"
            guard let data = payload(row, "definition") else {
                corruptions.append(.init(persistedID: persistedID, name: name))
                continue
            }
            do {
                let itemType = try decode(ItemType.self, from: data)
                try ItemTypeValidation.validate(itemType)
                itemTypes.append(itemType)
            } catch {
                corruptions.append(.init(persistedID: persistedID, name: name))
            }
        }
        return ItemTypeLoadResult(itemTypes: itemTypes, corruptions: corruptions)
    }

    func fetchAllItemTypes() throws -> [ItemType] {
        try fetchItemTypesWithCorruption().itemTypes
    }

    func repairItemTypeDefinition(id: UUID, now: Date) throws -> ItemType {
        let rows = try query(
            "SELECT name, definition FROM item_types WHERE id = ? LIMIT 1;",
            bindings: [.text(id.uuidString)]
        )
        guard let row = rows.first,
              let name = row["name"] as? String,
              let definition = payload(row, "definition")
        else {
            throw DatabaseError.itemTypeNotFound(id)
        }

        let front = FieldDef(name: "Front", type: .text, isRequired: true)
        let back = FieldDef(name: "Back", type: .text, isRequired: true)
        let base = try ItemTypeBuilder.makeItemType(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Recovered Item Type" : name,
            fields: [front, back]
        )
        let repaired = ItemType(id: id, name: base.name, fields: base.fields, templates: base.templates)
        let repairedData = try encode(repaired)

        try inTransaction {
            try execute(
                """
                INSERT INTO quarantined_item_type_definitions
                    (item_type_id, name, definition, archived_at)
                VALUES (?, ?, ?, ?);
                """,
                bindings: [
                    .text(id.uuidString),
                    .text(name),
                    .blob(definition),
                    .double(now.timeIntervalSince1970),
                ]
            )
            try execute(
                "UPDATE item_types SET name = ?, definition = ? WHERE id = ?;",
                bindings: [.text(repaired.name), .blob(repairedData), .text(id.uuidString)]
            )
            let oldSettings = try fetchTypeSettings().first { $0.itemTypeID == id }
            try saveTypeSettings(.init(itemTypeID: id, isShared: oldSettings?.isShared ?? BuiltInItemTypes.isBuiltIn(id), isEditable: true))
            for entry in try fetchItems(itemTypeID: id) {
                let cards = CardGenerator.cards(for: entry.item, type: repaired, now: now)
                try insertCards(cards)
                try upsertBrowseProjection(entry.item, itemType: repaired, createdAt: entry.createdAt)
            }
        }
        return repaired
    }

    func quarantinedDefinitionCount(itemTypeID: UUID) throws -> Int {
        let rows = try query(
            "SELECT COUNT(*) AS count FROM quarantined_item_type_definitions WHERE item_type_id = ?;",
            bindings: [.text(itemTypeID.uuidString)]
        )
        return Int(rows.first?["count"] as? Int64 ?? 0)
    }

    func replaceItemTypeDefinition(id: UUID, with data: Data) throws {
        try execute(
            "UPDATE item_types SET definition = ? WHERE id = ?;",
            bindings: [.blob(data), .text(id.uuidString)]
        )
    }

    func insertDeck(_ deck: Deck) throws {
        try inTransaction(recordNativeCommand: true) {
            let sortPosition = try nextDeckSortPosition(parentID: deck.parentID)
            try execute(
                """
                INSERT INTO decks (id, name, parent_id, new_cards_per_day, sort_position, include_in_all_decks_study)
                VALUES (?, ?, ?, ?, ?, ?);
                """,
                bindings: [
                    .text(deck.id.uuidString),
                    .text(deck.name),
                    deck.parentID.map { .text($0.uuidString) } ?? .null,
                    deck.newCardsPerDay.map { .int(Int64($0)) } ?? .null,
                    .int(sortPosition),
                    .int(deck.includeInAllDecksStudy ? 1 : 0),
                ]
            )
        }
    }

    private func nextDeckSortPosition(parentID: UUID?) throws -> Int64 {
        let clause = parentID == nil ? "parent_id IS NULL" : "parent_id = ?"
        let bindings = parentID.map { [Binding.text($0.uuidString)] } ?? []
        let rows = try query(
            "SELECT COALESCE(MAX(sort_position), -1) + 1 AS position FROM decks WHERE \(clause);",
            bindings: bindings
        )
        return rows.first?["position"] as? Int64 ?? 0
    }

    func fetchDeck(id: UUID) throws -> Deck? {
        let rows = try query(
            "SELECT id, name, parent_id, new_cards_per_day, include_in_all_decks_study FROM decks WHERE id = ? LIMIT 1;",
            bindings: [.text(id.uuidString)]
        )
        guard let row = rows.first,
              let idText = row["id"] as? String,
              let deckID = UUID(uuidString: idText),
              let name = row["name"] as? String
        else { return nil }

        let parentID = (row["parent_id"] as? String).flatMap(UUID.init(uuidString:))
        let newCardsPerDay = (row["new_cards_per_day"] as? Int64).map(Int.init)
        return Deck(
            id: deckID,
            name: name,
            parentID: parentID,
            newCardsPerDay: newCardsPerDay,
            includeInAllDecksStudy: row["include_in_all_decks_study"] as? Int64 != 0
        )
    }

    func fetchAllDecks() throws -> [Deck] {
        let rows = try query(
            """
            SELECT id, name, parent_id, new_cards_per_day, include_in_all_decks_study
            FROM decks
            ORDER BY name ASC;
            """
        )
        return rows.compactMap { row in
            guard
                let idText = row["id"] as? String,
                let deckID = UUID(uuidString: idText),
                let name = row["name"] as? String
            else { return nil }
            let parentID = (row["parent_id"] as? String).flatMap(UUID.init(uuidString:))
            let newCardsPerDay = (row["new_cards_per_day"] as? Int64).map(Int.init)
            return Deck(
                id: deckID,
                name: name,
                parentID: parentID,
                newCardsPerDay: newCardsPerDay,
                includeInAllDecksStudy: row["include_in_all_decks_study"] as? Int64 != 0
            )
        }
    }

    func fetchDeckSortPositions() throws -> [UUID: Int64] {
        Dictionary(uniqueKeysWithValues: try query(
            "SELECT id, sort_position FROM decks;"
        ).compactMap { row in
            guard let idText = row["id"] as? String,
                  let id = UUID(uuidString: idText),
                  let position = row["sort_position"] as? Int64
            else { return nil }
            return (id, position)
        })
    }

    func moveDeck(id: UUID, to destination: DeckMoveDestination) throws {
        try inTransaction(recordNativeCommand: true) {
            guard let movingDeck = try fetchDeck(id: id) else {
                throw DatabaseError.deckNotFound(id)
            }

            let destinationParentID: UUID?
            let targetID: UUID?
            let insertsAfterTarget: Bool
            switch destination {
            case let .before(id):
                guard id != movingDeck.id, let target = try fetchDeck(id: id) else {
                    throw DatabaseError.invalidDeck("Choose another deck as the move target.")
                }
                destinationParentID = target.parentID
                targetID = target.id
                insertsAfterTarget = false
            case let .after(id):
                guard id != movingDeck.id, let target = try fetchDeck(id: id) else {
                    throw DatabaseError.invalidDeck("Choose another deck as the move target.")
                }
                destinationParentID = target.parentID
                targetID = target.id
                insertsAfterTarget = true
            case let .inside(id):
                guard id != movingDeck.id, try fetchDeck(id: id) != nil else {
                    throw DatabaseError.invalidDeck("Choose another deck as the move target.")
                }
                destinationParentID = id
                targetID = nil
                insertsAfterTarget = true
            case .topLevel:
                destinationParentID = nil
                targetID = nil
                insertsAfterTarget = true
            }

            var sourceSiblings = try siblingDeckIDs(parentID: movingDeck.parentID)
            sourceSiblings.removeAll { $0 == movingDeck.id }
            var destinationSiblings = movingDeck.parentID == destinationParentID
                ? sourceSiblings
                : try siblingDeckIDs(parentID: destinationParentID).filter { $0 != movingDeck.id }

            let insertionIndex: Int
            if let targetID,
               let targetIndex = destinationSiblings.firstIndex(of: targetID) {
                insertionIndex = targetIndex + (insertsAfterTarget ? 1 : 0)
            } else if targetID != nil {
                throw DatabaseError.invalidDeck("The move target is not a sibling at that level.")
            } else {
                insertionIndex = destinationSiblings.endIndex
            }
            destinationSiblings.insert(movingDeck.id, at: insertionIndex)

            try execute(
                "UPDATE decks SET parent_id = ? WHERE id = ?;",
                bindings: [
                    destinationParentID.map { .text($0.uuidString) } ?? .null,
                    .text(movingDeck.id.uuidString),
                ]
            )
            if movingDeck.parentID != destinationParentID {
                try writeDeckSortPositions(sourceSiblings)
            }
            try writeDeckSortPositions(destinationSiblings)
        }
    }

    private func siblingDeckIDs(parentID: UUID?) throws -> [UUID] {
        let clause = parentID == nil ? "parent_id IS NULL" : "parent_id = ?"
        let bindings = parentID.map { [Binding.text($0.uuidString)] } ?? []
        return try query(
            """
            SELECT id FROM decks
            WHERE \(clause)
            ORDER BY sort_position ASC, name COLLATE NOCASE ASC, id ASC;
            """,
            bindings: bindings
        ).compactMap { row in
            (row["id"] as? String).flatMap(UUID.init(uuidString:))
        }
    }

    private func writeDeckSortPositions(_ ids: [UUID]) throws {
        for (position, id) in ids.enumerated() {
            try execute(
                "UPDATE decks SET sort_position = ? WHERE id = ?;",
                bindings: [.int(Int64(position)), .text(id.uuidString)]
            )
        }
    }

    func updateDeck(_ deck: Deck) throws {
        try inTransaction(recordNativeCommand: true) {
            let existingParentID = try fetchDeck(id: deck.id)?.parentID
            let parentChanged = existingParentID != deck.parentID
            let sortPosition = parentChanged
                ? try nextDeckSortPosition(parentID: deck.parentID)
                : nil
            try execute(
                """
                UPDATE decks
                SET name = ?, parent_id = ?, new_cards_per_day = ?, include_in_all_decks_study = ?,
                    sort_position = COALESCE(?, sort_position)
                WHERE id = ?;
                """,
                bindings: [
                    .text(deck.name),
                    deck.parentID.map { .text($0.uuidString) } ?? .null,
                    deck.newCardsPerDay.map { .int(Int64($0)) } ?? .null,
                    .int(deck.includeInAllDecksStudy ? 1 : 0),
                    sortPosition.map(Binding.int) ?? .null,
                    .text(deck.id.uuidString),
                ]
            )
        }
    }

    func deleteDeck(id: UUID) throws {
        try execute(
            "DELETE FROM decks WHERE id = ?;",
            bindings: [.text(id.uuidString)]
        )
    }

    func reparentChildDecks(from parentID: UUID, to newParentID: UUID?) throws {
        try execute(
            """
            UPDATE decks
            SET parent_id = ?
            WHERE parent_id = ?;
            """,
            bindings: [
                newParentID.map { .text($0.uuidString) } ?? .null,
                .text(parentID.uuidString),
            ]
        )
    }

    func countItems(deckID: UUID) throws -> Int {
        let rows = try query(
            "SELECT COUNT(*) AS count FROM items WHERE deck_id = ?;",
            bindings: [.text(deckID.uuidString)]
        )
        guard let count = rows.first?["count"] as? Int64 else { return 0 }
        return Int(count)
    }

    func countUnassignedItems() throws -> Int {
        let rows = try query("SELECT COUNT(*) AS count FROM items WHERE deck_id IS NULL;")
        guard let count = rows.first?["count"] as? Int64 else { return 0 }
        return Int(count)
    }

    func countItems(deckIDs: Set<UUID>) throws -> Int {
        guard !deckIDs.isEmpty else { return 0 }
        let placeholders = Array(repeating: "?", count: deckIDs.count).joined(separator: ", ")
        let rows = try query(
            """
            SELECT COUNT(*) AS count
            FROM items
            WHERE deck_id IN (\(placeholders));
            """,
            bindings: deckIDs.sorted { $0.uuidString < $1.uuidString }.map { .text($0.uuidString) }
        )
        guard let count = rows.first?["count"] as? Int64 else { return 0 }
        return Int(count)
    }

    /// Direct item counts keyed by deck. Rows with `deck_id IS NULL` are omitted.
    func countItemsGroupedByDeck() throws -> [UUID: Int] {
        let rows = try query(
            """
            SELECT deck_id, COUNT(*) AS count
            FROM items
            WHERE deck_id IS NOT NULL
            GROUP BY deck_id;
            """
        )
        var counts: [UUID: Int] = [:]
        for row in rows {
            guard
                let deckIDText = row["deck_id"] as? String,
                let deckID = UUID(uuidString: deckIDText)
            else { continue }
            counts[deckID] = Int(row["count"] as? Int64 ?? 0)
        }
        return counts
    }

    /// Eligible due counts keyed by the card's deck. Unassigned cards are omitted.
    func countDueCardsGroupedByDeck(asOf now: Date, studyDay: String) throws -> [UUID: Int] {
        try inReadTransaction {
            let eligible = try countedEligibleDueCardsCTE(scope: .all, asOf: now, studyDay: studyDay)
            let rows = try query(
                eligible.sql
                    + "\nSELECT deck_id, COUNT(*) AS count FROM eligible_due GROUP BY deck_id;",
                bindings: eligible.bindings
            )
            var counts: [UUID: Int] = [:]
            for row in rows {
                guard
                    let deckIDText = row["deck_id"] as? String,
                    let deckID = UUID(uuidString: deckIDText)
                else { continue }
                counts[deckID] = Int(row["count"] as? Int64 ?? 0)
            }
            return counts
        }
    }

    func moveItems(fromDeckID: UUID, toDeckID: UUID?) throws {
        try execute(
            """
            UPDATE items
            SET deck_id = ?, updated_at = ?
            WHERE deck_id = ?;
            """,
            bindings: [
                toDeckID.map { .text($0.uuidString) } ?? .null,
                .double(Date.now.timeIntervalSince1970),
                .text(fromDeckID.uuidString),
            ]
        )
    }

    func updateItemDeck(itemID: UUID, deckID: UUID?) throws {
        try execute(
            """
            UPDATE items
            SET deck_id = ?, updated_at = ?
            WHERE id = ?;
            """,
            bindings: [
                deckID.map { .text($0.uuidString) } ?? .null,
                .double(Date.now.timeIntervalSince1970),
                .text(itemID.uuidString),
            ]
        )
    }

    func updateItemTags(_ updates: [(UUID, [String])], now: Date) throws {
        guard !updates.isEmpty else { return }
        try inTransaction {
            for (id, tags) in updates {
                try execute(
                    "UPDATE items SET tags = ?, updated_at = ? WHERE id = ?;",
                    bindings: [
                        .blob(try encode(tags)),
                        .double(now.timeIntervalSince1970),
                        .text(id.uuidString),
                    ]
                )
            }
        }
    }

    func updateCardsDeck(itemID: UUID, deckID: UUID?) throws {
        let deckBinding = deckID.map { Binding.text($0.uuidString) } ?? .null
        try execute(
            """
            UPDATE cards
            SET deck_id = ?
            WHERE item_id = ? AND deck_id IS NOT ?;
            """,
            bindings: [deckBinding, .text(itemID.uuidString), deckBinding]
        )
    }

    func fetchItems(deckID: UUID) throws -> [PersistedItem] {
        let rows = try query(
            """
            SELECT id, item_type_id, fields, tags, deck_id, created_at, updated_at, source
            FROM items
            WHERE deck_id = ?
            ORDER BY created_at DESC;
            """,
            bindings: [.text(deckID.uuidString)]
        )
        return try rows.map { try decodePersistedItem(from: $0) }
    }

    func fetchItems(deckIDs: Set<UUID>) throws -> [PersistedItem] {
        guard !deckIDs.isEmpty else { return [] }
        let placeholders = Array(repeating: "?", count: deckIDs.count).joined(separator: ", ")
        let rows = try query(
            """
            SELECT id, item_type_id, fields, tags, deck_id, created_at, updated_at, source
            FROM items
            WHERE deck_id IN (\(placeholders))
            ORDER BY created_at DESC;
            """,
            bindings: deckIDs.sorted { $0.uuidString < $1.uuidString }.map { .text($0.uuidString) }
        )
        return try rows.map { try decodePersistedItem(from: $0) }
    }

    func fetchUnassignedItems() throws -> [PersistedItem] {
        let rows = try query(
            """
            SELECT id, item_type_id, fields, tags, deck_id, created_at, updated_at, source
            FROM items
            WHERE deck_id IS NULL
            ORDER BY created_at DESC;
            """
        )
        return try rows.map { try decodePersistedItem(from: $0) }
    }

    func fetchDueCards(
        deckIDs: Set<UUID>,
        asOf now: Date,
        studyDay: String,
        limit: Int? = nil
    ) throws -> [Card] {
        guard !deckIDs.isEmpty else { return [] }
        return try inReadTransaction {
            try fetchStudyQueueCards(
                scope: .decks(deckIDs),
                asOf: now,
                studyDay: studyDay,
                limit: limit
            )
        }
    }

    func fetchUnassignedDueCards(asOf now: Date, limit: Int? = nil) throws -> [Card] {
        try inReadTransaction {
            let effectiveLimit = limit.flatMap { $0 < 0 ? nil : $0 }
            return try fetchStudyQueueCards(
                scope: .unassigned,
                asOf: now,
                studyDay: nil,
                limit: effectiveLimit
            )
        }
    }

    func countDueCards(deckIDs: Set<UUID>, asOf now: Date, studyDay: String) throws -> Int {
        guard !deckIDs.isEmpty else { return 0 }
        return try inReadTransaction {
            let eligible = try countedEligibleDueCardsCTE(
                scope: .decks(deckIDs),
                asOf: now,
                studyDay: studyDay
            )
            let rows = try query(
                eligible.sql + "\nSELECT COUNT(*) AS count FROM eligible_due;",
                bindings: eligible.bindings
            )
            guard let count = rows.first?["count"] as? Int64 else { return 0 }
            return Int(count)
        }
    }

    func countDueCards(deckID: UUID, asOf now: Date, studyDay: String) throws -> Int {
        try countDueCards(deckIDs: [deckID], asOf: now, studyDay: studyDay)
    }

    func countUnassignedDueCards(asOf now: Date) throws -> Int {
        try inReadTransaction {
            let eligible = try eligibleDueCardsCTE(scope: .unassigned, asOf: now, studyDay: "")
            let rows = try query(eligible.sql + " SELECT COUNT(*) AS count FROM eligible_due;", bindings: eligible.bindings)
            return Int(rows.first?["count"] as? Int64 ?? 0)
        }
    }

    func insertItemWithCards(
        _ item: Item,
        cards: [Card],
        createdAt: Date,
        updatedAt: Date,
        mediaDescriptors: [String: MediaAssetDescriptor] = [:]
    ) throws {
        try inTransaction(recordNativeCommand: true, affectedCount: 1) {
            try insertItemWithCardsWithoutTransaction(
                item,
                cards: cards,
                createdAt: createdAt,
                updatedAt: updatedAt,
                mediaDescriptors: mediaDescriptors
            )
        }
    }

    private func insertItemWithCardsWithoutTransaction(
        _ item: Item,
        cards: [Card],
        createdAt: Date,
        updatedAt: Date,
        mediaDescriptors: [String: MediaAssetDescriptor]
    ) throws {
        try validateMediaAdoption(in: item, comparedTo: nil, now: createdAt)
        try applyMediaReferenceDeltas(
            from: [:],
            to: mediaReferenceCounts(in: item),
            descriptors: mediaDescriptors,
            now: createdAt
        )
        try insertItem(item, createdAt: createdAt, updatedAt: updatedAt)
        try insertCards(cards)
        guard let itemType = try fetchValidatedItemType(id: item.itemTypeID) else {
            throw DatabaseError.itemTypeNotFound(item.itemTypeID)
        }
        try upsertBrowseProjection(item, itemType: itemType, createdAt: createdAt)
        try consumeMediaReservations(ids: mediaReservationIDs(in: item))
    }

    func insertItemsWithCards(
        _ entries: [(item: Item, cards: [Card])],
        createdAt: Date,
        updatedAt: Date,
        destinationDeckID: UUID? = nil,
        expectedItemType: ItemType? = nil
    ) throws {
        try inTransaction(recordNativeCommand: true, affectedCount: entries.count) {
            if let destinationDeckID {
                guard try fetchDeck(id: destinationDeckID) != nil else {
                    throw DatabaseError.deckNotFound(destinationDeckID)
                }
            }
            if let expectedItemType {
                guard try fetchValidatedItemType(id: expectedItemType.id) == expectedItemType else {
                    throw DatabaseError.invalidItemType("The item type changed during import. Review the source and try again.")
                }
            }
            for entry in entries {
                try applyMediaReferenceDeltas(
                    from: [:],
                    to: mediaReferenceCounts(in: entry.item),
                    descriptors: [:],
                    now: createdAt
                )
                try insertItem(entry.item, createdAt: createdAt, updatedAt: updatedAt)
                try insertCards(entry.cards)
                guard let itemType = try fetchValidatedItemType(id: entry.item.itemTypeID) else {
                    throw DatabaseError.itemTypeNotFound(entry.item.itemTypeID)
                }
                try upsertBrowseProjection(entry.item, itemType: itemType, createdAt: createdAt)
                try consumeMediaReservations(ids: mediaReservationIDs(in: entry.item))
            }
            if let destinationDeckID, let expectedItemType {
                try attachTypeInTransaction(expectedItemType.id, to: destinationDeckID)
            }
        }
    }

    /// Commits a validated portable-deck plan as one database transaction.
    /// Cards are deliberately generated here rather than accepted from the
    /// package, so imported scheduling state always starts fresh.
    func importPortableDeck(
        _ plan: PortableDeckImportPlan,
        now: Date,
        initialDueDates: [UUID: Date] = [:],
        result: PortableDeckImportResult? = nil,
        expandedVocabularyPreset: ItemType? = nil
    ) throws {
        let orderedDecks = try DeckImportOrdering.parentFirst(plan.decks)
        try inTransaction(recordNativeCommand: true, affectedCount: plan.items.count, nativeResult: try result.map { try JSONEncoder().encode($0) }) {
            try Task.checkCancellation()
            if let placement = plan.rootPlacement {
                guard orderedDecks.contains(where: { $0.id == placement.rootID && $0.parentID == nil }),
                      try fetchDeck(id: placement.parentID) != nil else {
                    throw DatabaseError.deckNotFound(placement.parentID)
                }
            }
            for expected in plan.expectedItemTypes {
                guard try fetchValidatedItemType(id: expected.id) == expected else {
                    throw DatabaseError.invalidItemType("The item type changed during import. Try again.")
                }
            }
            for itemType in plan.itemTypes {
                try insertItemType(itemType)
            }
            if let expanded = expandedVocabularyPreset {
                guard let current = try fetchValidatedItemType(id: expanded.id),
                      VocabularySet.extending(current, with: expanded) == expanded else {
                    throw DatabaseError.invalidItemType("The Vocabulary Set changed during import. Try again.")
                }
                try updateItemType(expanded)
            }
            for itemTypeID in plan.libraryItemTypeIDs {
                try markItemTypeAsLibrary(itemTypeID)
            }
            for mapping in plan.mappings {
                try persistPortableItemTypeMapping(
                    originLibraryID: mapping.originLibraryID,
                    originTypeID: mapping.originTypeID,
                    schemaDigest: mapping.digest,
                    localTypeID: mapping.localTypeID
                )
            }
            for var deck in orderedDecks {
                if let placement = plan.rootPlacement, deck.id == placement.rootID {
                    deck.parentID = placement.parentID
                }
                try insertDeck(deck)
            }
            for owner in plan.includedItemTypes {
                try execute(
                    """
                    INSERT INTO deck_included_item_types
                        (root_deck_id, item_type_id, ordinal)
                    VALUES (?, ?, ?)
                    ON CONFLICT(root_deck_id, item_type_id) DO UPDATE SET
                        ordinal = excluded.ordinal;
                    """,
                    bindings: [
                        .text(owner.rootDeckID.uuidString),
                        .text(owner.itemTypeID.uuidString),
                        .int(Int64(owner.ordinal)),
                    ]
                )
            }
            for entry in plan.itemTypePolicies {
                try execute(
                    """
                    INSERT INTO deck_item_type_policy_entries
                        (deck_id, item_type_id, ordinal, is_default)
                    VALUES (?, ?, ?, ?);
                    """,
                    bindings: [
                        .text(entry.deckID.uuidString),
                        .text(entry.itemTypeID.uuidString),
                        .int(Int64(entry.ordinal)),
                        .int(entry.isDefault ? 1 : 0),
                    ]
                )
            }
            for settings in plan.deckTypeSettings { try saveDeckTypeSettings(settings) }
            if let destination = plan.attachmentDeckID {
                for owner in plan.includedItemTypes { try attachTypeInTransaction(owner.itemTypeID, to: destination) }
            }
            var itemTypesByID = Dictionary(uniqueKeysWithValues: plan.itemTypes.map { ($0.id, $0) })
            for itemTypeID in Set(plan.items.map(\.item.itemTypeID))
                where itemTypesByID[itemTypeID] == nil
            {
                guard let itemType = try fetchItemType(id: itemTypeID) else {
                    throw DatabaseError.itemTypeNotFound(itemTypeID)
                }
                itemTypesByID[itemTypeID] = itemType
            }
            let itemStatement = try prepareStatement(
                """
                INSERT INTO items (id, item_type_id, fields, tags, deck_id, created_at, updated_at, source)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                """
            )
            let cardStatement = try prepareStatement(Self.cardInsertSQL + ";")
            let browseStatement = try prepareStatement(
                """
                INSERT INTO item_browse_rows (
                    item_id, item_type_id, item_type_name, title, subtitle,
                    deck_id, created_at, card_count, due_at, phase, lapses
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(item_id) DO UPDATE SET
                    item_type_id = excluded.item_type_id,
                    item_type_name = excluded.item_type_name,
                    title = excluded.title,
                    subtitle = excluded.subtitle,
                    deck_id = excluded.deck_id,
                    created_at = excluded.created_at,
                    card_count = excluded.card_count,
                    due_at = excluded.due_at,
                    phase = excluded.phase,
                    lapses = excluded.lapses;
                """
            )
            defer {
                sqlite3_finalize(itemStatement)
                sqlite3_finalize(cardStatement)
                sqlite3_finalize(browseStatement)
            }
            for entry in plan.items {
                try Task.checkCancellation()
                guard let itemType = itemTypesByID[entry.item.itemTypeID] else {
                    throw DatabaseError.itemTypeNotFound(entry.item.itemTypeID)
                }
                try applyMediaReferenceDeltas(
                    from: [:],
                    to: mediaReferenceCounts(in: entry.item),
                    descriptors: [:],
                    now: now
                )
                try executePrepared(
                    itemStatement,
                    bindings: [
                        .text(entry.item.id.uuidString),
                        .text(entry.item.itemTypeID.uuidString),
                        .blob(try encode(entry.item.fields)),
                        .blob(try encode(entry.item.tags)),
                        entry.item.deckID.map { .text($0.uuidString) } ?? .null,
                        .double(entry.createdAt.timeIntervalSince1970),
                        .double(entry.updatedAt.timeIntervalSince1970),
                        try encodedSource(entry.item.source),
                    ]
                )
                let cards = CardGenerator.cards(
                    for: entry.item,
                    type: itemType,
                    now: initialDueDates[entry.item.id] ?? now
                )
                var earliestActiveCard: Card?
                var maximumActiveLapses = 0
                for card in cards {
                    try executePrepared(cardStatement, bindings: cardBindings(card))
                    guard !card.isSuspended else { continue }
                    maximumActiveLapses = max(maximumActiveLapses, card.memory.lapses)
                    if let earliest = earliestActiveCard {
                        if card.memory.due < earliest.memory.due
                            || (card.memory.due == earliest.memory.due
                                && card.id.uuidString < earliest.id.uuidString)
                        {
                            earliestActiveCard = card
                        }
                    } else {
                        earliestActiveCard = card
                    }
                }
                try executePrepared(
                    browseStatement,
                    bindings: [
                        .text(entry.item.id.uuidString),
                        .text(itemType.id.uuidString),
                        .text(itemType.name),
                        .text(ItemDisplay.title(for: entry.item, in: itemType)),
                        .text(ItemDisplay.subtitle(for: entry.item, in: itemType)),
                        entry.item.deckID.map { .text($0.uuidString) } ?? .null,
                        .double(entry.createdAt.timeIntervalSince1970),
                        .int(Int64(cards.count)),
                        earliestActiveCard.map { .double($0.memory.due.timeIntervalSince1970) }
                            ?? .null,
                        earliestActiveCard.map { .text($0.memory.phase.rawValue) } ?? .null,
                        .int(Int64(maximumActiveLapses)),
                    ]
                )
                try upsertItemSearchIndex(entry.item, itemType: itemType)
                try consumeMediaReservations(ids: mediaReservationIDs(in: entry.item))
            }
        }
    }

    func updateItemWithMedia(
        _ item: Item,
        desiredCards: [Card],
        updatedAt: Date,
        mediaDescriptors: [String: MediaAssetDescriptor],
        replacingSource: Bool = false
    ) throws {
        try inTransaction(recordNativeCommand: true, affectedCount: 1) {
            try updateItemWithMediaWithoutTransaction(
                item,
                desiredCards: desiredCards,
                updatedAt: updatedAt,
                mediaDescriptors: mediaDescriptors,
                replacingSource: replacingSource
            )
        }
    }

    /// `replacingSource` writes `item.source` exactly, so `nil` clears it.
    /// Otherwise a `nil` source keeps the stored one (see ADR 0011).
    func updateItemWithMediaWithoutTransaction(
        _ item: Item,
        desiredCards: [Card],
        updatedAt: Date,
        mediaDescriptors: [String: MediaAssetDescriptor],
        replacingSource: Bool = false
    ) throws {
        guard let previous = try fetchItem(id: item.id) else {
            throw DatabaseError.invalidMediaAsset("The item being edited no longer exists.")
        }
        try validateMediaAdoption(in: item, comparedTo: previous.item, now: updatedAt)
        try applyMediaReferenceDeltas(
            from: mediaReferenceCounts(in: previous.item),
            to: mediaReferenceCounts(in: item),
            descriptors: mediaDescriptors,
            now: updatedAt
        )
        let fields = try encode(item.fields)
        let tags = try encode(item.tags)
        try execute(
            """
            UPDATE items
            SET item_type_id = ?, fields = ?, tags = ?, deck_id = ?, updated_at = ?,
                source = \(replacingSource ? "?" : "COALESCE(?, source)")
            WHERE id = ?;
            """,
            bindings: [
                .text(item.itemTypeID.uuidString),
                .blob(fields),
                .blob(tags),
                item.deckID.map { .text($0.uuidString) } ?? .null,
                .double(updatedAt.timeIntervalSince1970),
                try encodedSource(item.source),
                .text(item.id.uuidString),
            ]
        )
        try reconcileCards(for: item.id, desired: desiredCards)
        guard let itemType = try fetchValidatedItemType(id: item.itemTypeID) else {
            throw DatabaseError.itemTypeNotFound(item.itemTypeID)
        }
        try upsertBrowseProjection(item, itemType: itemType, createdAt: previous.createdAt)
        try consumeMediaReservations(ids: mediaReservationIDs(in: item))
    }

    func applyItemBulk(
        _ mutations: [ItemBulkDatabaseMutation],
        orderedDeck: OrderedDeckItemReconciliation? = nil,
        dryRun: Bool = false,
        now: Date = .now
    ) throws {
        func apply() throws {
            var prependedCreationDates: [UUID: Date] = [:]
            if let orderedDeck {
                let existing = try query(
                    "SELECT id FROM items WHERE deck_id = ?;",
                    bindings: [.text(orderedDeck.deckID.uuidString)]
                )
                let currentIDs = Set(existing.compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) })
                guard currentIDs == Set(orderedDeck.expectedItemIDs),
                      currentIDs.count == existing.count else {
                    throw DatabaseError.staleOrderedDeck
                }
                for expected in orderedDeck.expectedItems {
                    guard try fetchItem(id: expected.id)?.item.matchesExpectedSnapshot(expected) == true else {
                        throw DatabaseError.staleOrderedDeck
                    }
                }
            }
            if let orderedDeck {
                // Validate the resulting membership and one-card invariant without
                // writing, so ordered dry runs enforce the same contract as commits.
                var finalCounts: [UUID: Int] = [:]
                for id in orderedDeck.expectedItemIDs {
                    finalCounts[id] = try fetchCards(for: id).count
                }
                for mutation in mutations {
                    switch mutation {
                    case let .create(item, cards, _, _), let .replace(item, cards, _, _):
                        finalCounts[item.id] = cards.count
                    case let .delete(id, _): finalCounts.removeValue(forKey: id)
                    }
                }
                guard Set(finalCounts.keys) == Set(orderedDeck.orderedItemIDs),
                      finalCounts.values.allSatisfy({ $0 == 1 }) else {
                    throw DatabaseError.invalidItem("The ordered deck must contain exactly one card per planned item.")
                }
                // A prepended opening card must sort before the existing poem in
                // Browse. Only new prefix items get synthetic ordering timestamps.
                let prefix = orderedDeck.orderedItemIDs.prefix {
                    !orderedDeck.expectedItemIDs.contains($0)
                }
                let earliest = try query(
                    "SELECT MIN(created_at) AS earliest FROM items WHERE deck_id = ?;",
                    bindings: [.text(orderedDeck.deckID.uuidString)]
                ).first?["earliest"] as? Double ?? now.timeIntervalSince1970
                for (index, id) in prefix.enumerated() {
                    prependedCreationDates[id] = Date(
                        timeIntervalSince1970: earliest - Double(prefix.count - index) / 1_000
                    )
                }
            }
            if dryRun { return }
            for mutation in mutations {
                switch mutation {
                case let .create(item, cards, descriptors, createdAt):
                    try insertItemWithCardsWithoutTransaction(
                        item,
                        cards: cards,
                        createdAt: prependedCreationDates[item.id] ?? createdAt,
                        updatedAt: createdAt,
                        mediaDescriptors: descriptors
                    )
                case let .replace(item, cards, descriptors, updatedAt):
                    try updateItemWithMediaWithoutTransaction(
                        item,
                        desiredCards: cards,
                        updatedAt: updatedAt,
                        mediaDescriptors: descriptors
                    )
                case let .delete(id, deletedAt):
                    guard try deleteItemWithMediaWithoutTransaction(id: id, deletedAt: deletedAt) else {
                        throw DatabaseError.itemNotFound(id)
                    }
                }
            }
            if let orderedDeck {
                let current = try query(
                    "SELECT id FROM items WHERE deck_id = ?;",
                    bindings: [.text(orderedDeck.deckID.uuidString)]
                )
                let currentIDs = Set(current.compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) })
                guard currentIDs == Set(orderedDeck.orderedItemIDs),
                      currentIDs.count == current.count else {
                    throw DatabaseError.invalidItem("The edited deck no longer matches its planned order.")
                }
                for (index, itemID) in orderedDeck.orderedItemIDs.enumerated() {
                    let rows = try query(
                        "SELECT id, phase FROM cards WHERE item_id = ?;",
                        bindings: [.text(itemID.uuidString)]
                    )
                    guard rows.count == 1 else {
                        throw DatabaseError.invalidItem("Each ordered item must have exactly one card.")
                    }
                    guard rows[0]["phase"] as? String == "new",
                          let cardID = rows[0]["id"] as? String else { continue }
                    let due = now.addingTimeInterval(
                        -Double(orderedDeck.orderedItemIDs.count - index) / 1_000
                    )
                    let memory = MemoryState.new(due: due)
                    try execute(
                        "UPDATE cards SET memory = ?, due_at = ? WHERE id = ?;",
                        bindings: [
                            .blob(try encode(memory)),
                            .double(due.timeIntervalSince1970),
                            .text(cardID),
                        ]
                    )
                }
            }
        }
        if dryRun {
            try inReadTransaction(apply)
        } else {
            try inTransaction(recordNativeCommand: true, affectedCount: mutations.count, apply)
        }
    }

    func applyItemTypeAndItemReconciliation(
        expectedOriginal: ItemType,
        updated: ItemType,
        mutations: [ItemBulkDatabaseMutation],
        now: Date
    ) throws {
        try inTransaction {
            guard let current = try fetchItemType(id: updated.id) else {
                throw DatabaseError.itemTypeNotFound(updated.id)
            }
            guard current == expectedOriginal else {
                throw ItemTypeUpdateError.staleDefinition(updated.id)
            }
            let persistedItems = try fetchItems(itemTypeID: current.id).map(\.item)
            let retirementPlan = try generatedCardRetirementPlan(
                from: current,
                to: updated,
                items: persistedItems
            )
            guard retirementPlan.cardIDs.isEmpty else {
                throw DatabaseError.invalidItemType(
                    "Reconciliation cannot retire generated cards or their history."
                )
            }

            if updated != current {
                try updateItemType(updated)
                try syncCards(
                    from: current,
                    to: updated,
                    now: now
                )
            }
            for mutation in mutations {
                guard case let .replace(item, cards, descriptors, updatedAt) = mutation else {
                    throw DatabaseError.invalidItem(
                        "Item-type reconciliation accepts replacement mutations only."
                    )
                }
                try updateItemWithMediaWithoutTransaction(
                    item,
                    desiredCards: cards,
                    updatedAt: updatedAt,
                    mediaDescriptors: descriptors
                )
            }
            try refreshBrowseProjection(itemTypeID: updated.id)
        }
    }

    func deleteUnchangedUnreviewedItems(
        _ expectedItems: [Item],
        now: Date
    ) throws -> [ItemBulkOperationResult] {
        try inTransaction {
            // BEGIN IMMEDIATE also protects against another SQLite connection:
            // an edit or review cannot slip between these checks and the deletes.
            for expected in expectedItems {
                guard try fetchItem(id: expected.id)?.item.matchesExpectedSnapshot(expected) == true else {
                    throw DatabaseError.invalidItem("An added item changed. Manage it in the library instead of undoing this batch.")
                }
                let cards = try fetchCards(for: expected.id)
                let hasReview = try !query(
                    """
                    SELECT 1 FROM review_logs
                    WHERE card_id IN (SELECT id FROM cards WHERE item_id = ?)
                    LIMIT 1;
                    """,
                    bindings: [.text(expected.id.uuidString)]
                ).isEmpty
                guard !hasReview, cards.allSatisfy({
                    $0.memory.phase == .new && $0.memory.reps == 0
                        && $0.memory.lastReview == nil && !$0.isSuspended
                }) else {
                    throw DatabaseError.invalidItem("An added card has been studied or changed. Manage it in the library instead of undoing this batch.")
                }
            }
            return try expectedItems.map { expected in
                guard try deleteItemWithMediaWithoutTransaction(id: expected.id, deletedAt: now) else {
                    throw DatabaseError.itemNotFound(expected.id)
                }
                return ItemBulkOperationResult(operationID: expected.id.uuidString, action: "delete", itemID: expected.id, cardIDs: [])
            }
        }
    }

    func deleteItemWithMedia(id: UUID, deletedAt: Date) throws -> Bool {
        try inTransaction(recordNativeCommand: true, affectedCount: 1) {
            try deleteItemWithMediaWithoutTransaction(id: id, deletedAt: deletedAt)
        }
    }

    func deleteItemWithMediaWithoutTransaction(id: UUID, deletedAt: Date) throws -> Bool {
        guard let persisted = try fetchItem(id: id) else { return false }
        try archiveVocabularyEvidence(beforeDeleting: persisted.item, now: deletedAt)
        try deactivateReviewHistory(
            cardIDs: try fetchCards(for: id).map(\.id),
            revertedAt: deletedAt
        )
        try applyMediaReferenceDeltas(
            from: mediaReferenceCounts(in: persisted.item),
            to: [:],
            descriptors: [:],
            now: deletedAt
        )
        try deleteItem(id: id)
        return true
    }

    private func deactivateReviewHistory(cardIDs: [UUID], revertedAt: Date) throws {
        guard !cardIDs.isEmpty else { return }
        let placeholders = Array(repeating: "?", count: cardIDs.count).joined(separator: ", ")
        let bindings = cardIDs.map { Binding.text($0.uuidString) }
        let activeLogIDs = try query(
            """
            SELECT review_logs.id
            FROM review_logs
            LEFT JOIN review_reverts
                ON review_reverts.review_log_id = review_logs.id
            WHERE review_logs.card_id IN (\(placeholders))
              AND review_reverts.id IS NULL;
            """,
            bindings: bindings
        ).compactMap { $0["id"] as? String }
        for logID in activeLogIDs {
            if let id=UUID(uuidString:logID),let log=try fetchReviewLog(id:id) {
                try saveStatisticsEvents([StatisticsEvent(id:"preserve:"+logID,kind:"preservedDeletion",occurredAt:revertedAt,cardID:log.cardID,templateID:log.id,sourceLibraryID:try getOrCreateLibraryID())])
            }
            try execute(
                """
                INSERT INTO review_reverts (id, review_log_id, reverted_at)
                VALUES (?, ?, ?);
                """,
                bindings: [
                    .text(UUID().uuidString),
                    .text(logID),
                    .double(revertedAt.timeIntervalSince1970),
                ]
            )
        }
    }

    private func deleteReviewHistory(cardIDs: [UUID]) throws {
        guard !cardIDs.isEmpty else { return }
        let placeholders = Array(repeating: "?", count: cardIDs.count).joined(separator: ", ")
        let bindings = cardIDs.map { Binding.text($0.uuidString) }
        try execute(
            """
            DELETE FROM new_card_introductions
            WHERE review_log_id IN (
                SELECT id FROM review_logs WHERE card_id IN (\(placeholders))
            );
            """,
            bindings: bindings
        )
        try execute(
            """
            DELETE FROM review_reverts
            WHERE review_log_id IN (
                SELECT id FROM review_logs WHERE card_id IN (\(placeholders))
            );
            """,
            bindings: bindings
        )
        try execute(
            "DELETE FROM review_logs WHERE card_id IN (\(placeholders));",
            bindings: bindings
        )
    }

    func insertItem(_ item: Item, createdAt: Date, updatedAt: Date) throws {
        let fields = try encode(item.fields)
        let tags = try encode(item.tags)
        try execute(
            """
            INSERT INTO items (id, item_type_id, fields, tags, deck_id, created_at, updated_at, source)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(item.id.uuidString),
                .text(item.itemTypeID.uuidString),
                .blob(fields),
                .blob(tags),
                item.deckID.map { .text($0.uuidString) } ?? .null,
                .double(createdAt.timeIntervalSince1970),
                .double(updatedAt.timeIntervalSince1970),
                try encodedSource(item.source),
            ]
        )
    }

    private func encodedSource(_ source: ItemSource?) throws -> Binding {
        try source.map { .blob(try encode($0)) } ?? .null
    }

    /// Replaces or clears an item's source without touching its fields or
    /// cards. Ordinary updates keep the stored source when they pass `nil`.
    func setItemSource(_ source: ItemSource?, itemID: UUID, updatedAt: Date) throws -> Bool {
        try inTransaction(recordNativeCommand: true, affectedCount: 1) {
            guard try fetchItem(id: itemID) != nil else { return false }
            try execute(
                "UPDATE items SET source = ?, updated_at = ? WHERE id = ?;",
                bindings: [
                    try encodedSource(source),
                    .double(updatedAt.timeIntervalSince1970),
                    .text(itemID.uuidString),
                ]
            )
            return true
        }
    }

    private static let cardInsertSQL = """
        INSERT INTO cards (
            id, item_id, template_id, skill, memory, due_at, phase, lapses,
            is_suspended, deck_id, cloze_group, occlusion_group, row_selections, memory_model_version,
            memory_parameter_set_id, scheduling_history_origin
        )
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """

    private func cardBindings(_ card: Card) throws -> [Binding] {
        [
            .text(card.id.uuidString), .text(card.itemID.uuidString), .text(card.templateID.uuidString),
            .blob(try encode(card.skill)), .blob(try encode(card.memory)),
            .double(card.memory.due.timeIntervalSince1970), .text(card.memory.phase.rawValue),
            .int(Int64(card.memory.lapses)), .int(card.isSuspended ? 1 : 0),
            card.deckID.map { .text($0.uuidString) } ?? .null,
            card.clozeGroup.map { .int(Int64($0)) } ?? .null,
            card.occlusionGroup.map { .int(Int64($0)) } ?? .null,
            card.rowSelections.isEmpty ? .null : .blob(try encode(card.rowSelections)),
            card.memoryModelVersion.map(Binding.text) ?? .null,
            card.memoryParameterSetID.map { .text($0.uuidString) } ?? .null,
            card.schedulingHistoryOrigin.map { .double($0.timeIntervalSince1970) } ?? .null,
        ]
    }

    func insertCards(_ cards: [Card]) throws {
        for card in cards {
            try execute(Self.cardInsertSQL + ";", bindings: cardBindings(card))
        }
    }

    /// Applies card state received from another replica without regenerating
    /// its scheduling fields. Item/template foreign keys are still enforced by
    /// SQLite, so callers must dependency-order their batch.
    func upsertSynchronizedCard(_ incoming: Card) throws {
        // The item's assignment owns the deck. A card snapshot can be
        // delivered before or after a move, including after a deck deletion.
        var card = incoming
        let item = try query("SELECT deck_id FROM items WHERE id = ?;", bindings: [.text(card.itemID.uuidString)])
        card.deckID = (item.first?["deck_id"] as? String).flatMap(UUID.init(uuidString:))
        try execute(
            Self.cardInsertSQL + """

            ON CONFLICT(id) DO UPDATE SET
                item_id = excluded.item_id,
                template_id = excluded.template_id,
                skill = excluded.skill,
                memory = excluded.memory,
                due_at = excluded.due_at,
                phase = excluded.phase,
                lapses = excluded.lapses,
                is_suspended = excluded.is_suspended,
                deck_id = excluded.deck_id,
                cloze_group = excluded.cloze_group,
                occlusion_group = excluded.occlusion_group,
                row_selections = excluded.row_selections,
                memory_model_version = excluded.memory_model_version,
                memory_parameter_set_id = excluded.memory_parameter_set_id,
                scheduling_history_origin = excluded.scheduling_history_origin;
            """,
            bindings: cardBindings(card)
        )
    }

    func fetchCard(id: UUID) throws -> Card? {
        let rows = try query(
            """
            SELECT id, item_id, template_id, skill, memory, is_suspended, deck_id, cloze_group, occlusion_group, row_selections,
                   memory_model_version, memory_parameter_set_id, scheduling_history_origin
            FROM cards
            WHERE id = ?
            LIMIT 1;
            """,
            bindings: [.text(id.uuidString)]
        )
        guard let row = rows.first else { return nil }
        return try decodeCard(from: row)
    }

    func fetchAllCards(legacySchedulingOnly: Bool = false) throws -> [Card] {
        let filter = legacySchedulingOnly ? "WHERE memory_model_version IS NULL" : ""
        let rows = try query(
            """
            SELECT id, item_id, template_id, skill, memory, is_suspended, deck_id, cloze_group, occlusion_group, row_selections,
                   memory_model_version, memory_parameter_set_id, scheduling_history_origin
            FROM cards
            \(filter)
            ORDER BY id ASC;
            """
        )
        return try rows.map { try decodeCard(from: $0) }
    }

    func supportsVersionedCardReplay() throws -> Bool {
        guard try tableExists("cards") else { return false }
        for column in [
            "id", "item_id", "template_id", "skill", "memory", "is_suspended",
            "deck_id", "cloze_group", "occlusion_group", "row_selections", "memory_model_version",
            "memory_parameter_set_id", "scheduling_history_origin",
        ] where !(try columnExists(column, in: "cards")) {
            return false
        }
        return true
    }

    func setCardSuspended(id: UUID, isSuspended: Bool) throws {
        try inTransaction {
            guard try fetchCard(id: id) != nil else { throw DatabaseError.cardNotFound(id) }
            try execute(
                "UPDATE cards SET is_suspended = ? WHERE id = ?;",
                bindings: [.int(isSuspended ? 1 : 0), .text(id.uuidString)]
            )
        }
    }

    func resetCardProgress(id: UUID, now: Date) throws {
        try inTransaction {
            guard var card = try fetchCard(id: id) else { throw DatabaseError.cardNotFound(id) }
            card.memory = .new(due: now)
            try updateCardMemory(id, memory: card.memory)
            try setCardSchedulingHistoryOrigin(id, origin: now)
            try execute(
                "DELETE FROM new_card_introductions WHERE review_log_id IN (SELECT id FROM review_logs WHERE card_id = ?);",
                bindings: [.text(id.uuidString)]
            )
            try execute(
                "DELETE FROM card_attention_acknowledgements WHERE card_id = ?;",
                bindings: [.text(id.uuidString)]
            )
            try execute(
                "DELETE FROM api_card_reservations WHERE card_id = ?;",
                bindings: [.text(id.uuidString)]
            )
        }
    }

    func fetchDueCards(asOf now: Date, studyDay: String, limit: Int? = nil) throws -> [Card] {
        try inReadTransaction {
            try fetchStudyQueueCards(
                scope: allDecksStudyScope(),
                asOf: now,
                studyDay: studyDay,
                limit: limit
            )
        }
    }

    func countDueCards(asOf now: Date, studyDay: String) throws -> Int {
        try inReadTransaction {
            let eligible = try countedEligibleDueCardsCTE(scope: allDecksStudyScope(), asOf: now, studyDay: studyDay)
            let rows = try query(
                eligible.sql + "\nSELECT COUNT(*) AS count FROM eligible_due;",
                bindings: eligible.bindings
            )
            guard let count = rows.first?["count"] as? Int64 else { return 0 }
            return Int(count)
        }
    }

    func nextUnsuspendedCardDue(after now: Date, scope: CardScope = .all) throws -> Date? {
        let filter = scopeClause(scope, column: "deck_id")
        let rows = try query(
            """
            SELECT MIN(due_at) AS next_due_at
            FROM cards
            WHERE is_suspended = 0 AND due_at > ? AND \(filter.sql);
            """,
            bindings: [.double(now.timeIntervalSince1970)] + filter.bindings
        )
        return (rows.first?["next_due_at"] as? Double).map {
            Date(timeIntervalSince1970: $0)
        }
    }

    /// Card counts and rolled-up scheduling state for every item, read in one
    /// scan. Browsing a few thousand items otherwise costs a query per row.
    func fetchItemCardStates() throws -> [UUID: ItemCardState] {
        foldItemCardStates(
            try query(
                """
                SELECT cards.item_id, cards.phase, cards.due_at, cards.lapses,
                       cards.is_suspended,
                       COALESCE(card_attention_acknowledgements.acknowledged_lapses, -1)
                           AS acknowledged_lapses
                FROM cards
                LEFT JOIN card_attention_acknowledgements
                  ON card_attention_acknowledgements.card_id = cards.id
                ORDER BY item_id ASC, due_at ASC;
                """
            )
        )
    }

    func fetchItemCardStates(deckIDs: Set<UUID>) throws -> [UUID: ItemCardState] {
        guard !deckIDs.isEmpty else { return [:] }
        let sortedIDs = deckIDs.sorted { $0.uuidString < $1.uuidString }
        let placeholders = Array(repeating: "?", count: sortedIDs.count).joined(separator: ", ")
        return foldItemCardStates(
            try query(
                """
                SELECT cards.item_id, cards.phase, cards.due_at, cards.lapses,
                       cards.is_suspended,
                       COALESCE(card_attention_acknowledgements.acknowledged_lapses, -1)
                           AS acknowledged_lapses
                FROM cards
                LEFT JOIN card_attention_acknowledgements
                  ON card_attention_acknowledgements.card_id = cards.id
                WHERE cards.deck_id IN (\(placeholders))
                ORDER BY item_id ASC, due_at ASC;
                """,
                bindings: sortedIDs.map { .text($0.uuidString) }
            )
        )
    }

    func fetchItemCardStatesUnassigned() throws -> [UUID: ItemCardState] {
        foldItemCardStates(
            try query(
                """
                SELECT cards.item_id, cards.phase, cards.due_at, cards.lapses,
                       cards.is_suspended,
                       COALESCE(card_attention_acknowledgements.acknowledged_lapses, -1)
                           AS acknowledged_lapses
                FROM cards
                LEFT JOIN card_attention_acknowledgements
                  ON card_attention_acknowledgements.card_id = cards.id
                WHERE cards.deck_id IS NULL
                ORDER BY item_id ASC, due_at ASC;
                """
            )
        )
    }

    func fetchItemCardStates(itemIDs: [UUID]) throws -> [UUID: ItemCardState] {
        guard !itemIDs.isEmpty else { return [:] }
        var merged: [UUID: ItemCardState] = [:]
        let chunkSize = 500
        var start = 0
        while start < itemIDs.count {
            let end = min(start + chunkSize, itemIDs.count)
            let chunk = Array(itemIDs[start..<end])
            start = end
            let sortedChunk = chunk.sorted { $0.uuidString < $1.uuidString }
            let placeholders = Array(repeating: "?", count: sortedChunk.count).joined(separator: ", ")
            let states = foldItemCardStates(
                try query(
                    """
                    SELECT cards.item_id, cards.phase, cards.due_at, cards.lapses,
                           cards.is_suspended,
                           COALESCE(card_attention_acknowledgements.acknowledged_lapses, -1)
                               AS acknowledged_lapses
                    FROM cards
                    LEFT JOIN card_attention_acknowledgements
                      ON card_attention_acknowledgements.card_id = cards.id
                    WHERE cards.item_id IN (\(placeholders))
                    ORDER BY item_id ASC, due_at ASC;
                    """,
                    bindings: sortedChunk.map { .text($0.uuidString) }
                )
            )
            merged.merge(states) { _, new in new }
        }
        return merged
    }

    func fetchItemCardState(itemID: UUID) throws -> ItemCardState {
        let states = foldItemCardStates(
            try query(
                """
                SELECT cards.item_id, cards.phase, cards.due_at, cards.lapses,
                       cards.is_suspended,
                       COALESCE(card_attention_acknowledgements.acknowledged_lapses, -1)
                           AS acknowledged_lapses
                FROM cards
                LEFT JOIN card_attention_acknowledgements
                  ON card_attention_acknowledgements.card_id = cards.id
                WHERE cards.item_id = ?
                ORDER BY due_at ASC;
                """,
                bindings: [.text(itemID.uuidString)]
            )
        )
        return states[itemID] ?? ItemCardState()
    }

    /// Acknowledges every currently affected card generated by the selected
    /// items. Storing the current lapse count, rather than a permanent flag,
    /// lets the warning return after the next lapse.
    func acknowledgeRepeatedLapses(
        itemIDs: Set<UUID>,
        asOf now: Date,
        threshold: Int
    ) throws -> Int {
        guard !itemIDs.isEmpty else { return 0 }
        let orderedIDs = itemIDs.sorted { $0.uuidString < $1.uuidString }
        let chunkSize = 500

        return try inTransaction {
            var acknowledgedCards = 0
            var start = 0
            while start < orderedIDs.count {
                let end = min(start + chunkSize, orderedIDs.count)
                let chunk = orderedIDs[start..<end]
                start = end
                let placeholders = Array(repeating: "?", count: chunk.count)
                    .joined(separator: ", ")
                try execute(
                    """
                    INSERT INTO card_attention_acknowledgements (
                        card_id, acknowledged_lapses, acknowledged_at
                    )
                    SELECT id, lapses, ?
                    FROM cards
                    WHERE item_id IN (\(placeholders))
                      AND is_suspended = 0
                      AND lapses >= ?
                    ON CONFLICT(card_id) DO UPDATE SET
                        acknowledged_lapses = excluded.acknowledged_lapses,
                        acknowledged_at = excluded.acknowledged_at
                    WHERE excluded.acknowledged_lapses
                        > card_attention_acknowledgements.acknowledged_lapses;
                    """,
                    bindings: [
                        .double(now.timeIntervalSince1970),
                    ] + chunk.map { .text($0.uuidString) } + [
                        .int(Int64(threshold)),
                    ]
                )
                let changed = try query("SELECT changes() AS count;")
                acknowledgedCards += Int(changed.first?["count"] as? Int64 ?? 0)
            }
            return acknowledgedCards
        }
    }

    /// Expects rows ordered by `due_at` ascending within each item.
    private func foldItemCardStates(_ rows: [[String: Any?]]) -> [UUID: ItemCardState] {
        var states: [UUID: ItemCardState] = [:]
        for row in rows {
            guard
                let itemIDText = row["item_id"] as? String,
                let itemID = UUID(uuidString: itemIDText)
            else { continue }

            var state = states[itemID] ?? ItemCardState()
            state.cardCount += 1

            let isSuspended = (row["is_suspended"] as? Int64 ?? 0) != 0
            if isSuspended { state.suspendedCardCount += 1 }
            if !isSuspended {
                let lapses = Int(row["lapses"] as? Int64 ?? 0)
                let acknowledgedLapses = Int(row["acknowledged_lapses"] as? Int64 ?? -1)
                state.lapses = max(state.lapses, lapses)
                state.needsAttention = state.needsAttention
                    || (lapses >= ScopeSummary.leechThreshold && lapses > acknowledgedLapses)
                // Rows arrive due-ascending, so the first unsuspended card seen
                // for an item is the one the learner meets next.
                if state.dueAt == nil, let dueAt = row["due_at"] as? Double {
                    state.dueAt = Date(timeIntervalSince1970: dueAt)
                    state.phase = (row["phase"] as? String).flatMap(Phase.init(rawValue:))
                }
            }

            states[itemID] = state
        }
        return states
    }

    /// Resolves every library-summary aggregate in one pass. Conditional
    /// aggregates keep this to a single scan instead of one query per statistic.
    func cardScheduleTotals(
        scope: CardScope,
        asOf now: Date,
        studyDay: String,
        studyDayStart: Date? = nil,
        leechThreshold: Int
    ) throws -> CardScheduleTotals {
        try inReadTransaction {
        let cardScope = try scope == .allDecksStudy ? allDecksStudyScope() : scope
        let scopeFilter = scopeClause(cardScope, column: "deck_id")
        let rows = try query(
            """
            SELECT
                COUNT(*) AS card_count,
                SUM(CASE WHEN is_suspended = 0 AND phase = 'new' THEN 1 ELSE 0 END) AS new_count,
                SUM(CASE WHEN is_suspended = 0 AND phase = 'learning' THEN 1 ELSE 0 END)
                    AS learning_count,
                SUM(CASE WHEN is_suspended = 0 AND phase = 'relearning' THEN 1 ELSE 0 END)
                    AS relearning_count,
                SUM(CASE WHEN is_suspended = 0 AND phase = 'review' THEN 1 ELSE 0 END)
                    AS review_count,
                SUM(CASE WHEN is_suspended = 0 AND lapses >= ? AND NOT EXISTS (
                    SELECT 1 FROM card_attention_acknowledgements
                    WHERE card_attention_acknowledgements.card_id = cards.id
                      AND card_attention_acknowledgements.acknowledged_lapses >= cards.lapses
                ) THEN 1 ELSE 0 END) AS leech_count,
                MIN(CASE WHEN is_suspended = 0 AND due_at > ? THEN due_at END) AS next_due_at
            FROM cards
            WHERE \(scopeFilter.sql);
            """,
            bindings: [
                .int(Int64(leechThreshold)),
                .double(now.timeIntervalSince1970),
            ] + scopeFilter.bindings
        )

        guard let row = rows.first else { return CardScheduleTotals() }
        func count(_ key: String) -> Int {
            guard let value = row[key] as? Int64 else { return 0 }
            return Int(value)
        }

        let eligible = try countedEligibleDueCardsCTE(
            scope: cardScope,
            asOf: now,
            studyDay: studyDay
        )
        let eligibleRow = try query(
            eligible.sql + """

            SELECT
                COUNT(*) AS due_now,
                SUM(CASE WHEN phase = 'new' THEN 1 ELSE 0 END) AS available_new_count,
                SUM(CASE WHEN phase IN ('learning', 'relearning') THEN 1 ELSE 0 END)
                    AS due_learning_count,
                SUM(CASE WHEN phase = 'review' AND due_at < ? THEN 1 ELSE 0 END)
                    AS overdue_review_count,
                MIN(CASE WHEN phase = 'review' AND due_at < ? THEN due_at END)
                    AS oldest_overdue_at
            FROM eligible_due;
            """,
            // Without a study-day boundary every due review counts as today's.
            bindings: eligible.bindings + Array(
                repeating: .double((studyDayStart ?? .distantPast).timeIntervalSince1970), count: 2)
        ).first
        func eligibleCount(_ key: String) -> Int {
            guard let value = eligibleRow?[key] as? Int64 else { return 0 }
            return Int(value)
        }
        let availableNewCount = eligibleCount("available_new_count")
        let dueLearningCount = eligibleCount("due_learning_count")
        let overdueReviewCount = eligibleCount("overdue_review_count")
        let newCardsTomorrowCount = availableNewCount == 0
            ? try newCardsTomorrowWhenLimitReached(scope: cardScope, asOf: now) : 0

        return CardScheduleTotals(
            cardCount: count("card_count"),
            dueNow: eligibleCount("due_now"),
            newCount: count("new_count"),
            availableNewCount: availableNewCount,
            newCardsTomorrowCount: newCardsTomorrowCount,
            dueLearningCount: dueLearningCount,
            overdueReviewCount: overdueReviewCount,
            dueTodayReviewCount: max(
                eligibleCount("due_now") - availableNewCount - dueLearningCount - overdueReviewCount, 0),
            oldestOverdueAt: (eligibleRow?["oldest_overdue_at"] as? Double).map {
                Date(timeIntervalSince1970: $0)
            },
            learningCount: count("learning_count"),
            relearningCount: count("relearning_count"),
            reviewCount: count("review_count"),
            leechCount: count("leech_count"),
            nextDueAt: (row["next_due_at"] as? Double).map {
                Date(timeIntervalSince1970: $0)
            }
        )
        }
    }

    /// New cards Study would introduce at the start of the next study day,
    /// counted only while a daily limit is what stops more new cards today.
    /// The next day's eligibility is the regular rule set evaluated at its
    /// rollover: limits reset, so the result is the applicable limits capped
    /// by the eligible pool. Zero when no limit is binding.
    func newCardsTomorrowWhenLimitReached(scope: CardScope, asOf now: Date) throws -> Int {
        let uncapped = try uncappedNewStudyCandidates(scope: scope, asOf: now)
        guard try !query("SELECT 1 " + uncapped.sql + " LIMIT 1;", bindings: uncapped.bindings).isEmpty
        else { return 0 }
        return try countNewCardsAdmitted(
            scope: scope,
            atStudyDayStart: StudyDay.nextRollover(after: now, rolloverMinutes: try studyDayRollover())
        )
    }

    /// New cards the regular eligibility rules admit at the start of a study
    /// day. `pruned: false` is the unrestricted reference used by tests.
    func countNewCardsAdmitted(scope: CardScope, atStudyDayStart start: Date, pruned: Bool = true) throws -> Int {
        let eligible = try eligibleDueCardsCTE(
            scope: scope,
            asOf: start,
            studyDay: StudyDay.key(for: start, rolloverMinutes: try studyDayRollover()),
            countsOnly: true,
            newCandidateFilter: pruned ? try limitedNewCandidatePrefixes(scope: scope, asOf: start) : nil
        )
        let rows = try query(
            eligible.sql + "\nSELECT COUNT(*) AS count FROM eligible_due WHERE phase = 'new';",
            bindings: eligible.bindings
        )
        return Int(rows.first?["count"] as? Int64 ?? 0)
    }

    /// Restricts each limited deck's new cards to the earliest ones that can
    /// still be admitted, so a large unintroduced pool is not ranked in full.
    ///
    /// Admission keeps, within every limiter, the earliest surviving cards.
    /// A deck's survivors are therefore always a prefix of its eligible cards
    /// no longer than the smallest limit on its ancestry, and later cards can
    /// neither be admitted nor change another card's rank. Passing just those
    /// prefixes to the regular eligibility query yields the same admissions.
    /// Nil keeps the unrestricted query when there is nothing to prune or the
    /// prefixes would be too large to inline.
    func limitedNewCandidatePrefixes(scope: CardScope, asOf now: Date) throws -> String? {
        let scopedDeckIDs: [String]
        switch scope {
        case .unassigned:
            return nil
        case .all, .allDecksStudy:
            let excluded = scope == .allDecksStudy
                ? Set(try query(Self.excludedStudyDecksSQL).compactMap { $0["id"] as? String }) : []
            scopedDeckIDs = try query("SELECT id FROM decks;").compactMap { $0["id"] as? String }
                .filter { !excluded.contains($0) }
        case let .decks(ids):
            scopedDeckIDs = ids.map(\.uuidString)
        }
        var parentByDeck: [String: String] = [:]
        var limitByDeck: [String: Int] = [:]
        for row in try query("SELECT id, parent_id, new_cards_per_day FROM decks;") {
            guard let id = row["id"] as? String else { continue }
            parentByDeck[id] = row["parent_id"] as? String
            if let limit = row["new_cards_per_day"] as? Int64 { limitByDeck[id] = max(Int(limit), 0) }
        }
        var prefixLengths: [(deckID: String, length: Int)] = []
        for deckID in scopedDeckIDs {
            var current: String? = deckID
            var visited: Set<String> = []
            var smallest: Int?
            while let id = current, visited.insert(id).inserted {
                if let limit = limitByDeck[id] { smallest = min(smallest ?? limit, limit) }
                current = parentByDeck[id]
            }
            if let smallest { prefixLengths.append((deckID, smallest)) }
        }
        // Identifiers are inlined below, so accept only UUID text (hex and hyphens).
        guard !prefixLengths.isEmpty,
              prefixLengths.count + prefixLengths.reduce(0, { $0 + $1.length }) <= 2_000,
              prefixLengths.allSatisfy({ UUID(uuidString: $0.deckID) != nil })
        else { return nil }

        let family = try newFamilyEligibilitySQL(scope: scope, asOf: now, compact: true)
        var cardIDs: [String] = []
        for (deckID, length) in prefixLengths where length > 0 {
            let rows = try query(
                """
                SELECT cards.id FROM cards INDEXED BY idx_cards_deck_due
                WHERE cards.deck_id = ? AND cards.phase = 'new' AND cards.is_suspended = 0
                  AND cards.due_at <= ? AND \(usableStudyCardSQL()) AND (\(family))
                ORDER BY cards.due_at ASC, cards.id ASC
                LIMIT ?;
                """,
                bindings: [.text(deckID), .double(now.timeIntervalSince1970), .int(Int64(length))]
            )
            cardIDs += rows.compactMap { $0["id"] as? String }
        }
        guard cardIDs.allSatisfy({ UUID(uuidString: $0) != nil }) else { return nil }
        func list(_ values: [String]) -> String { values.map { "'" + $0 + "'" }.joined(separator: ",") }
        let limitedDecks = "cards.deck_id IS NULL OR cards.deck_id NOT IN (\(list(prefixLengths.map(\.deckID))))"
        return cardIDs.isEmpty ? limitedDecks : "\(limitedDecks) OR cards.id IN (\(list(cardIDs)))"
    }

    func countItems(scope: CardScope) throws -> Int {
        let scope = scopeClause(scope, column: "deck_id")
        let rows = try query(
            "SELECT COUNT(*) AS count FROM items WHERE \(scope.sql);",
            bindings: scope.bindings
        )
        guard let count = rows.first?["count"] as? Int64 else { return 0 }
        return Int(count)
    }

    /// The eligibility query for counts. Each limited deck's new cards are
    /// first cut to the prefix that can still be admitted (see
    /// `limitedNewCandidatePrefixes`), so the family rules run on those few
    /// cards instead of the whole unintroduced pool. Admissions, and therefore
    /// every count, are unchanged. Counting a large pool was most of the time
    /// Home, the sidebar, and due badges took to settle after each write.
    func countedEligibleDueCardsCTE(
        scope: CardScope,
        asOf now: Date,
        studyDay: String,
        countsOnly: Bool = false
    ) throws -> (sql: String, bindings: [Binding]) {
        try eligibleDueCardsCTE(scope: scope, asOf: now, studyDay: studyDay, countsOnly: countsOnly,
                                newCandidateFilter: limitedNewCandidatePrefixes(scope: scope, asOf: now))
    }

    func eligibleDueCardsCTE(
        scope: CardScope,
        asOf now: Date,
        studyDay: String,
        countsOnly: Bool = false,
        newCandidateFilter: String? = nil,
        candidateRestriction: (sql: String, bindings: [Binding])? = nil
    ) throws -> (sql: String, bindings: [Binding]) {
        let columns = countsOnly ? "cards.id, cards.deck_id, cards.due_at, cards.phase" : "cards.*"
        let family = try newFamilyEligibilitySQL(scope: scope, asOf: now, compact: countsOnly)
        // An optional pre-filter runs before the costlier family checks.
        let familyEligibility = newCandidateFilter.map { "(\($0)) AND (\(family))" } ?? family
        // A candidate restriction narrows the base scan of every shape. Each
        // shape binds the scope filter's values last, so they travel with it.
        var scopeFilter = scopeClause(scope, column: "cards.deck_id")
        if let candidateRestriction {
            scopeFilter = ("(\(scopeFilter.sql)) AND (\(candidateRestriction.sql))",
                           scopeFilter.bindings + candidateRestriction.bindings)
        }
        switch try newCardLimitShape(scope: scope, studyDay: studyDay) {
        case .none:
            return (
                """
                WITH eligible_due AS (
                    SELECT \(columns)
                    FROM cards
                    WHERE cards.is_suspended = 0
                      AND \(usableStudyCardSQL())
                      AND cards.due_at <= ?
                      AND \(scopeFilter.sql)
                      AND (cards.phase != 'new' OR (\(familyEligibility)))
                )
                """,
                [.double(now.timeIntervalSince1970)] + scopeFilter.bindings
            )
        case let .single(limiter):
            return singleLimiterEligibleDueCardsCTE(
                scopeFilter: scopeFilter,
                asOf: now,
                limiter: limiter,
                familyEligibility: familyEligibility,
                columns: columns
            )
        case let .multiple(limiters):
            return multipleLimiterEligibleDueCardsCTE(
                scopeFilter: scopeFilter,
                asOf: now,
                studyDay: studyDay,
                limiters: limiters,
                familyEligibility: familyEligibility,
                countsOnly: countsOnly,
                // The phase index would visit every new card in the library
                // before applying a narrow candidate restriction.
                usesPhaseIndex: candidateRestriction == nil
            )
        }
    }

    /// Test and profiling diagnostic for keeping startup-sensitive eligibility
    /// reads on their intended SQLite plan.
    func dueEligibilityQueryPlan(
        scope: CardScope,
        asOf now: Date,
        studyDay: String
    ) throws -> [String] {
        try inReadTransaction {
            let eligible = try eligibleDueCardsCTE(scope: scope, asOf: now, studyDay: studyDay)
            return try query(
                "EXPLAIN QUERY PLAN " + eligible.sql
                    + "\nSELECT COUNT(*) AS count FROM eligible_due;",
                bindings: eligible.bindings
            ).compactMap { $0["detail"] as? String }
        }
    }

    /// Test and profiling diagnostic for the one-card admission check Study
    /// runs before showing a new card.
    func newCardEligibilityQueryPlan(
        cardID: UUID,
        scope: CardScope,
        asOf now: Date,
        studyDay: String
    ) throws -> [String] {
        try inReadTransaction {
            let scope = try scope == .allDecksStudy ? allDecksStudyScope() : scope
            guard let restriction = try newAdmissionCandidates(for: cardID) else { return [] }
            let eligible = try eligibleDueCardsCTE(scope: scope, asOf: now, studyDay: studyDay,
                                                   candidateRestriction: restriction)
            return try query(
                "EXPLAIN QUERY PLAN " + eligible.sql
                    + " SELECT 1 FROM eligible_due WHERE id = ? AND phase = 'new' LIMIT 1;",
                bindings: eligible.bindings + [.text(cardID.uuidString)]
            ).compactMap { $0["detail"] as? String }
        }
    }

    /// Test and profiling diagnostic for the two queue partitions selected by
    /// `fetchStudyQueueCards`.
    func studyQueueQueryPlan(
        scope: CardScope,
        asOf now: Date,
        studyDay: String,
        isNew: Bool
    ) throws -> [String] {
        try inReadTransaction {
            let statement = try studyQueueStatement(
                scope: scope,
                asOf: now,
                studyDay: studyDay,
                isNew: isNew,
                limit: 1
            )
            return try query(
                "EXPLAIN QUERY PLAN " + statement.sql,
                bindings: statement.bindings
            ).compactMap { $0["detail"] as? String }
        }
    }

    /// Deterministic regression hook proving that plan selection and execution
    /// share a read snapshot even when another connection commits in between.
    func countDueCardsSnapshotDiagnostic(
        asOf now: Date,
        studyDay: String,
        afterPlanning: @Sendable () throws -> Void
    ) throws -> Int {
        try inReadTransaction {
            let eligible = try eligibleDueCardsCTE(scope: .all, asOf: now, studyDay: studyDay)
            try afterPlanning()
            let rows = try query(
                eligible.sql + "\nSELECT COUNT(*) AS count FROM eligible_due;",
                bindings: eligible.bindings
            )
            guard let count = rows.first?["count"] as? Int64 else { return 0 }
            return Int(count)
        }
    }

    /// Classifies configured limiters before composing the due query. The
    /// single-limiter shape can select only its remaining top-K cards. Multiple
    /// limiters are applied from the deepest deck level toward the roots so a
    /// child rejection does not strand capacity in an ancestor.
    private func newCardLimitShape(
        scope: CardScope,
        studyDay: String
    ) throws -> NewCardLimitShape {
        if case .unassigned = scope {
            return .none
        }

        // Preserve the direct unlimited fast path: most libraries have no
        // limiter, and discovering that should not require materializing the
        // whole deck topology on every due read.
        let preliminaryLimiters: [[String: Any?]]?
        switch scope {
        case .unassigned:
            return .none
        case .all, .allDecksStudy:
            preliminaryLimiters = try query(
                "SELECT id FROM decks WHERE new_cards_per_day IS NOT NULL LIMIT 2;"
            )
        case let .decks(deckIDs) where deckIDs.count <= 800:
            guard !deckIDs.isEmpty else { return .none }
            let ordered = deckIDs.sorted { $0.uuidString < $1.uuidString }
            let values = Array(repeating: "(?)", count: ordered.count)
                .joined(separator: ", ")
            preliminaryLimiters = try query(
                """
                WITH RECURSIVE selected_decks(id) AS (
                    VALUES \(values)
                ),
                relevant_decks(id) AS (
                    SELECT id FROM selected_decks
                    UNION
                    SELECT decks.parent_id
                    FROM decks
                    JOIN relevant_decks ON decks.id = relevant_decks.id
                    WHERE decks.parent_id IS NOT NULL
                )
                SELECT decks.id
                FROM decks
                JOIN relevant_decks ON relevant_decks.id = decks.id
                WHERE decks.new_cards_per_day IS NOT NULL
                LIMIT 2;
                """,
                bindings: ordered.map { .text($0.uuidString) }
            )
        case .decks:
            preliminaryLimiters = nil
        }
        if preliminaryLimiters?.isEmpty == true {
            return .none
        }

        let topologyRows = try query(
            "SELECT id, parent_id, new_cards_per_day FROM decks;"
        )
        var parentByDeck: [String: String] = [:]
        var childrenByParent: [String: [String]] = [:]
        var limitsByDeck: [String: Int] = [:]
        for row in topologyRows {
            guard let id = row["id"] as? String else { continue }
            if let parentID = row["parent_id"] as? String {
                parentByDeck[id] = parentID
                childrenByParent[parentID, default: []].append(id)
            }
            if let limit = row["new_cards_per_day"] as? Int64 {
                limitsByDeck[id] = Int(limit)
            }
        }

        let excludedDeckIDs = scope == .allDecksStudy
            ? try Set(query(Self.excludedStudyDecksSQL).compactMap { $0["id"] as? String }) : []
        let relevantLimiterIDs: Set<String>
        switch scope {
        case .unassigned:
            return .none
        case .all, .allDecksStudy:
            relevantLimiterIDs = Set(limitsByDeck.keys).subtracting(excludedDeckIDs)
        case let .decks(deckIDs):
            guard !deckIDs.isEmpty else { return .none }
            var relevant: Set<String> = []
            for selectedID in deckIDs.map(\.uuidString) {
                var current: String? = selectedID
                var visited: Set<String> = []
                while let deckID = current, visited.insert(deckID).inserted {
                    if limitsByDeck[deckID] != nil {
                        relevant.insert(deckID)
                    }
                    current = parentByDeck[deckID]
                }
            }
            relevantLimiterIDs = relevant
        }

        guard let limiterID = relevantLimiterIDs.first else { return .none }
        guard relevantLimiterIDs.count == 1,
              let dailyLimit = limitsByDeck[limiterID]
        else {
            func depth(of deckID: String) -> Int {
                var result = 0
                var current = deckID
                var visited: Set<String> = [deckID]
                while let parent = parentByDeck[current], visited.insert(parent).inserted {
                    result += 1
                    current = parent
                }
                return result
            }
            let depths = Set(relevantLimiterIDs.map(depth))
                .sorted(by: >)
            return .multiple(MultipleNewCardLimiters(depths: depths))
        }

        var descendants: Set<String> = [limiterID]
        var frontier = [limiterID]
        while let parentID = frontier.popLast() {
            for childID in childrenByParent[parentID, default: []]
            where descendants.insert(childID).inserted {
                frontier.append(childID)
            }
        }

        let selectedDeckIDs: Set<String>
        switch scope {
        case .all, .allDecksStudy:
            selectedDeckIDs = descendants.subtracting(excludedDeckIDs)
        case let .decks(deckIDs):
            selectedDeckIDs = descendants.intersection(deckIDs.map(\.uuidString))
        case .unassigned:
            return .none
        }
        guard !selectedDeckIDs.isEmpty else { return .none }

        // Keep well below SQLite's historical 999-variable ceiling after the
        // outer scope bindings are added. Larger topologies retain the general
        // CTE, which has no variable-per-deck expansion.
        let scopeBindingCount: Int
        if case let .decks(deckIDs) = scope {
            scopeBindingCount = deckIDs.count
        } else {
            scopeBindingCount = 0
        }
        guard selectedDeckIDs.count + scopeBindingCount + 3 <= 900 else {
            var limiterDepth = 0
            var current = limiterID
            var visited: Set<String> = [limiterID]
            while let parent = parentByDeck[current], visited.insert(parent).inserted {
                limiterDepth += 1
                current = parent
            }
            return .multiple(MultipleNewCardLimiters(depths: [limiterDepth]))
        }

        let introductionRows = try query(
            """
            WITH RECURSIVE limiter_decks(id) AS (
                SELECT ?
                UNION
                SELECT decks.id
                FROM decks
                JOIN limiter_decks
                    ON decks.parent_id = limiter_decks.id
            )
            SELECT COUNT(*) AS introduced_count
            FROM new_card_introductions AS introductions
            JOIN limiter_decks
                ON limiter_decks.id = introductions.deck_id
            LEFT JOIN review_reverts
                ON review_reverts.review_log_id = introductions.review_log_id
            WHERE introductions.study_day = ?
              AND review_reverts.id IS NULL;
            """,
            bindings: [.text(limiterID), .text(studyDay)]
        )
        let introduced = Int(
            introductionRows.first?["introduced_count"] as? Int64 ?? 0
        )
        return .single(SingleNewCardLimiter(
            deckIDs: selectedDeckIDs.sorted(),
            remainingCapacity: max(dailyLimit - introduced, 0)
        ))
    }

    /// Applies a laminar family of deck limits bottom-up. At each depth the
    /// earliest surviving cards in every limited subtree consume that subtree's
    /// remaining slots. Ancestors then rank only those survivors, so capacity
    /// rejected by a stricter child is available to a sibling candidate.
    private func multipleLimiterEligibleDueCardsCTE(
        scopeFilter: (sql: String, bindings: [Binding]),
        asOf now: Date,
        studyDay: String,
        limiters: MultipleNewCardLimiters,
        familyEligibility: String,
        countsOnly: Bool = false,
        usesPhaseIndex: Bool = true
    ) -> (sql: String, bindings: [Binding]) {
        // A unary plus keeps the term but removes it from index selection.
        let newPhase = usesPhaseIndex ? "phase = 'new'" : "+phase = 'new'"
        let cardColumns = (countsOnly ? ["id", "deck_id", "due_at", "phase"] : [
            "id", "item_id", "template_id", "skill", "memory", "is_suspended",
            "deck_id", "due_at", "cloze_group", "occlusion_group", "row_selections", "phase", "lapses",
            "memory_model_version", "memory_parameter_set_id", "scheduling_history_origin",
        ]).joined(separator: ", ")
        let columns = countsOnly ? "cards.id, cards.deck_id, cards.due_at, cards.phase" : "cards.*"
        // Unlimited decks do not participate in any ranking stage. In a large
        // forest, sorting all their new cards in the NULL limiter partition is
        // much more work than admitting them directly at the final union.
        let limitedCandidates = countsOnly ? """
            AND EXISTS (SELECT 1 FROM card_limiters WHERE card_limiters.deck_id = due_cards.deck_id)
            """ : ""
        let unlimitedAdmission = countsOnly ? """
            OR NOT EXISTS (SELECT 1 FROM card_limiters WHERE card_limiters.deck_id = due_cards.deck_id)
            """ : ""
        var commonTableExpressions = [
            """
            deck_ancestry(descendant_id, ancestor_id) AS (
                SELECT id, id FROM decks
                UNION
                SELECT ancestry.descendant_id, decks.parent_id
                FROM deck_ancestry AS ancestry
                JOIN decks ON decks.id = ancestry.ancestor_id
                WHERE decks.parent_id IS NOT NULL
            )
            """,
            """
            deck_depth(id, depth) AS (
                SELECT id, 0 FROM decks WHERE parent_id IS NULL
                UNION ALL
                SELECT decks.id, deck_depth.depth + 1
                FROM decks
                JOIN deck_depth ON decks.parent_id = deck_depth.id
            )
            """,
            """
            active_introductions AS (
                SELECT ancestry.ancestor_id AS limiter_id, COUNT(*) AS introduced_count
                FROM new_card_introductions AS introductions
                JOIN deck_ancestry AS ancestry
                    ON ancestry.descendant_id = introductions.deck_id
                LEFT JOIN review_reverts
                    ON review_reverts.review_log_id = introductions.review_log_id
                WHERE introductions.study_day = ?
                  AND review_reverts.id IS NULL
                GROUP BY ancestry.ancestor_id
            )
            """,
            """
            card_limiters AS (
                SELECT
                    ancestry.descendant_id AS deck_id,
                    limiter.id AS limiter_id,
                    deck_depth.depth,
                    MAX(
                        limiter.new_cards_per_day
                            - COALESCE(active_introductions.introduced_count, 0),
                        0
                    ) AS remaining_capacity
                FROM decks AS limiter
                JOIN deck_depth ON deck_depth.id = limiter.id
                JOIN deck_ancestry AS ancestry ON ancestry.ancestor_id = limiter.id
                LEFT JOIN active_introductions
                    ON active_introductions.limiter_id = limiter.id
                WHERE limiter.new_cards_per_day IS NOT NULL
            )
            """,
            """
            due_cards AS (
                SELECT \(columns)
                FROM cards
                WHERE cards.is_suspended = 0
                  AND cards.due_at <= ?
                  AND \(scopeFilter.sql)
                  -- A separate uncorrelated term: SQLite codes it before the
                  -- correlated template and family lookups, so new cards in
                  -- decks whose allowance is used up are rejected first.
                  AND (cards.phase != 'new' OR cards.deck_id IS NULL OR cards.deck_id NOT IN (
                      SELECT deck_id FROM card_limiters WHERE remaining_capacity = 0
                  ))
                  AND \(usableStudyCardSQL())
                  AND (cards.phase != 'new' OR (\(familyEligibility)))
            )
            """,
            """
            limited_new_0 AS (
                SELECT \(cardColumns)
                FROM due_cards
                WHERE \(newPhase)
                  \(limitedCandidates)
            )
            """,
        ]

        var previousStage = "limited_new_0"
        // Which survivors a stage admits does not change how many survive, so
        // counts keep the plain due order. Courses introduce in course order.
        let courseRank = countsOnly ? nil : courseNewCardRankSQL(itemColumn: "candidates.item_id")
        let rankOrder = (courseRank.map { $0 + ", " } ?? "") + "candidates.due_at ASC, candidates.id ASC"
        for (offset, depth) in limiters.depths.enumerated() {
            let stage = offset + 1
            let rankedStage = "ranked_new_\(stage)"
            let limitedStage = "limited_new_\(stage)"
            commonTableExpressions.append(
                """
                \(rankedStage) AS (
                    SELECT
                        candidates.*,
                        limiter.limiter_id AS active_limiter_id,
                        limiter.remaining_capacity,
                        ROW_NUMBER() OVER (
                            PARTITION BY limiter.limiter_id
                            ORDER BY \(rankOrder)
                        ) AS limiter_rank
                    FROM \(previousStage) AS candidates
                    LEFT JOIN card_limiters AS limiter
                        ON limiter.deck_id = candidates.deck_id
                       AND limiter.depth = \(depth)
                )
                """
            )
            commonTableExpressions.append(
                """
                \(limitedStage) AS (
                    SELECT \(cardColumns)
                    FROM \(rankedStage)
                    WHERE active_limiter_id IS NULL
                       OR limiter_rank <= remaining_capacity
                )
                """
            )
            previousStage = limitedStage
        }

        let admittedLimitedCards = countsOnly ? """
            SELECT \(cardColumns) FROM \(previousStage)
            """ : """
            SELECT due_cards.*
            FROM due_cards
            JOIN \(previousStage) AS allowed_new ON allowed_new.id = due_cards.id
            """
        commonTableExpressions.append(
            """
            eligible_due AS (
                SELECT due_cards.*
                FROM due_cards
                WHERE due_cards.phase != 'new'
                   \(unlimitedAdmission)
                UNION ALL
                \(admittedLimitedCards)
            )
            """
        )

        return (
            "WITH RECURSIVE " + commonTableExpressions.joined(separator: ",\n"),
            [.text(studyDay), .double(now.timeIntervalSince1970)] + scopeFilter.bindings
        )
    }

    private func singleLimiterEligibleDueCardsCTE(
        scopeFilter: (sql: String, bindings: [Binding]),
        asOf now: Date,
        limiter: SingleNewCardLimiter,
        familyEligibility: String,
        columns: String = "cards.*"
    ) -> (sql: String, bindings: [Binding]) {
        let deckValues = Array(repeating: "(?)", count: limiter.deckIDs.count)
            .joined(separator: ", ")
        let courseRank = courseNewCardRankSQL(itemColumn: "cards.item_id").map { $0 + ", " } ?? ""
        // Uncorrelated membership tests let SQLite build each lookup once.
        // A correlated EXISTS can rerun the ordered top-K query for every due card.
        return (
            """
            WITH limited_decks(deck_id) AS (
                VALUES \(deckValues)
            ),
            allowed_new AS (
                SELECT cards.id
                FROM cards
                JOIN limited_decks
                    ON limited_decks.deck_id = cards.deck_id
                WHERE cards.is_suspended = 0
                      AND \(usableStudyCardSQL())
                  AND cards.phase = 'new'
                  AND (\(familyEligibility))
                  AND cards.due_at <= ?
                ORDER BY \(courseRank)cards.due_at ASC, cards.id ASC
                LIMIT ?
            ),
            eligible_due AS (
                SELECT \(columns)
                FROM cards
                WHERE cards.is_suspended = 0
                      AND \(usableStudyCardSQL())
                  AND cards.due_at <= ?
                  AND \(scopeFilter.sql)
                  AND (cards.phase != 'new' OR (\(familyEligibility)))
                  AND (
                      cards.phase != 'new'
                      OR cards.deck_id IS NULL
                      OR cards.deck_id NOT IN (SELECT deck_id FROM limited_decks)
                      OR cards.id IN (SELECT id FROM allowed_new)
                  )
            )
            """,
            limiter.deckIDs.map { .text($0) }
                + [
                    .double(now.timeIntervalSince1970),
                    .int(Int64(limiter.remainingCapacity)),
                    .double(now.timeIntervalSince1970),
                ]
                + scopeFilter.bindings
        )
    }

    /// Deck identifiers are interpolated only as `?` placeholders; every value
    /// is bound, never inlined.
    func scopeClause(
        _ scope: CardScope,
        column: String
    ) -> (sql: String, bindings: [Binding]) {
        switch scope {
        case .all:
            return ("1 = 1", [])
        case .allDecksStudy:
            return ("(\(column) IS NULL OR \(column) NOT IN (\(Self.excludedStudyDecksSQL)))", [])
        case .unassigned:
            return ("\(column) IS NULL", [])
        case let .decks(deckIDs):
            guard !deckIDs.isEmpty else { return ("0 = 1", []) }
            let placeholders = Array(repeating: "?", count: deckIDs.count)
                .joined(separator: ", ")
            let ordered = deckIDs.sorted { $0.uuidString < $1.uuidString }
            return ("\(column) IN (\(placeholders))", ordered.map { .text($0.uuidString) })
        }
    }

    /// Keep the unrestricted query plan for libraries without excluded decks.
    func allDecksStudyScope() throws -> CardScope {
        try query("SELECT 1 FROM decks WHERE include_in_all_decks_study = 0 LIMIT 1;").isEmpty
            ? .all : .allDecksStudy
    }

    private static let excludedStudyDecksSQL = """
        WITH RECURSIVE excluded_decks(id) AS (
            SELECT id FROM decks WHERE include_in_all_decks_study = 0
            UNION
            SELECT decks.id FROM decks JOIN excluded_decks ON decks.parent_id = excluded_decks.id
        )
        SELECT id FROM excluded_decks
        """

    func updateCardMemory(_ cardID: UUID, memory: MemoryState) throws {
        let memoryData = try encode(memory)
        try execute(
            """
            UPDATE cards
            SET memory = ?, due_at = ?, phase = ?, lapses = ?
            WHERE id = ?;
            """,
            bindings: [
                .blob(memoryData),
                .double(memory.due.timeIntervalSince1970),
                .text(memory.phase.rawValue),
                .int(Int64(memory.lapses)),
                .text(cardID.uuidString),
            ]
        )
    }

    func updateCardSchedulingMemory(
        _ cardID: UUID,
        memory: MemoryState,
        modelVersion: String,
        parameterSetID: UUID?
    ) throws {
        let memoryData = try encode(memory)
        try execute(
            """
            UPDATE cards
            SET memory = ?, due_at = ?, phase = ?, lapses = ?,
                memory_model_version = ?, memory_parameter_set_id = ?
            WHERE id = ?;
            """,
            bindings: [
                .blob(memoryData),
                .double(memory.due.timeIntervalSince1970),
                .text(memory.phase.rawValue),
                .int(Int64(memory.lapses)),
                .text(modelVersion),
                parameterSetID.map { .text($0.uuidString) } ?? .null,
                .text(cardID.uuidString),
            ]
        )
    }

    func resetCardSchedulingMemory(
        _ cardID: UUID,
        modelVersion: String,
        parameterSetID: UUID,
        historyOrigin: Date
    ) throws {
        let memory = MemoryState.new(due: historyOrigin)
        try execute(
            """
            UPDATE cards
            SET memory = ?, due_at = ?, phase = ?, lapses = 0,
                memory_model_version = ?, memory_parameter_set_id = ?,
                scheduling_history_origin = ?
            WHERE id = ?;
            """,
            bindings: [
                .blob(try encode(memory)), .double(historyOrigin.timeIntervalSince1970),
                .text(Phase.new.rawValue), .text(modelVersion),
                .text(parameterSetID.uuidString), .double(historyOrigin.timeIntervalSince1970),
                .text(cardID.uuidString),
            ]
        )
        try execute(
            "DELETE FROM card_attention_acknowledgements WHERE card_id = ?;",
            bindings: [.text(cardID.uuidString)]
        )
        try execute(
            "UPDATE scheduler_card_history SET history_origin = ?, updated_at = ? WHERE card_id = ?;",
            bindings: [
                .double(historyOrigin.timeIntervalSince1970),
                .double(historyOrigin.timeIntervalSince1970),
                .text(cardID.uuidString),
            ]
        )
    }

    private func setCardSchedulingHistoryOrigin(_ cardID: UUID, origin: Date?) throws {
        try execute(
            "UPDATE cards SET scheduling_history_origin = ? WHERE id = ?;",
            bindings: [
                origin.map { .double($0.timeIntervalSince1970) } ?? .null,
                .text(cardID.uuidString),
            ]
        )
        try execute(
            "UPDATE scheduler_card_history SET history_origin = ?, updated_at = ? WHERE card_id = ?;",
            bindings: [
                origin.map { .double($0.timeIntervalSince1970) } ?? .null,
                .double(Date.now.timeIntervalSince1970),
                .text(cardID.uuidString),
            ]
        )
    }

    func insertReviewLog(_ log: ReviewLog, memoryBefore: MemoryState) throws {
        let nextSequence = try nextReviewSequence()
        let sequencedLog = log.withSequence(nextSequence)
        let data = try encode(sequencedLog)
        let memoryData = try encode(memoryBefore)
        let memoryAfterData = try sequencedLog.schedulingAudit.map { try encode($0.memoryAfter) }
        let auditData = try sequencedLog.schedulingAudit.map(encode)
        try execute(
            """
            INSERT INTO review_logs (
                id, card_id, reviewed_at, log, memory_before, memory_after,
                scheduling_audit, sequence
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(log.id.uuidString),
                .text(log.cardID.uuidString),
                .double(log.reviewedAt.timeIntervalSince1970),
                .blob(data),
                .blob(memoryData),
                memoryAfterData.map(Binding.blob) ?? .null,
                auditData.map(Binding.blob) ?? .null,
                .int(nextSequence),
            ]
        )
        try recordStatisticsReview(sequencedLog, before: memoryBefore)
    }

    func insertSynchronizedReviewIfMissing(_ log: ReviewLog) throws {
        guard try fetchReviewLog(id: log.id) == nil else { return }
        guard let card = try fetchCard(id: log.cardID) else { throw DatabaseError.cardNotFound(log.cardID) }
        try insertReviewLog(log, memoryBefore: card.memory)
    }

    func fetchActiveReviewLogs() throws -> [ReviewLog] {
        let rows = try query(
            """
            SELECT review_logs.log, review_logs.sequence
            FROM review_logs
            LEFT JOIN cards ON cards.id = review_logs.card_id
            LEFT JOIN scheduler_card_history
                ON scheduler_card_history.card_id = review_logs.card_id
            LEFT JOIN review_reverts
                ON review_reverts.review_log_id = review_logs.id
            WHERE review_reverts.id IS NULL
              AND (COALESCE(scheduler_card_history.history_origin,
                            cards.scheduling_history_origin) IS NULL
                   OR review_logs.reviewed_at >= COALESCE(
                       scheduler_card_history.history_origin,
                       cards.scheduling_history_origin
                   ))
            ORDER BY review_logs.reviewed_at ASC, review_logs.sequence ASC;
            """
        )
        return rows.compactMap { row in
            guard let data = payload(row, "log"),
                  let sequence = row["sequence"] as? Int64,
                  let log = try? decoder.decode(ReviewLog.self, from: data)
            else { return nil }
            return log.withSequence(sequence)
        }
    }

    func fetchActiveReviewLogs(cardID: UUID) throws -> [ReviewLog] {
        let rows = try query(
            """
            SELECT review_logs.log, review_logs.sequence
            FROM review_logs
            JOIN cards ON cards.id = review_logs.card_id
            LEFT JOIN review_reverts
                ON review_reverts.review_log_id = review_logs.id
            WHERE review_reverts.id IS NULL AND review_logs.card_id = ?
              AND (cards.scheduling_history_origin IS NULL
                   OR review_logs.reviewed_at >= cards.scheduling_history_origin)
            ORDER BY review_logs.reviewed_at ASC, review_logs.sequence ASC;
            """,
            bindings: [.text(cardID.uuidString)]
        )
        return rows.compactMap { row in
            guard let data = payload(row, "log"),
                  let sequence = row["sequence"] as? Int64,
                  let log = try? decoder.decode(ReviewLog.self, from: data)
            else { return nil }
            return log.withSequence(sequence)
        }
    }

    func fetchLatestActiveReviewTimingPolicy(cardID: UUID) throws -> ActiveReviewTimingPolicy {
        let rows = try query(
            """
            SELECT review_logs.scheduling_audit
            FROM review_logs
            JOIN cards ON cards.id = review_logs.card_id
            LEFT JOIN review_reverts
                ON review_reverts.review_log_id = review_logs.id
            WHERE review_reverts.id IS NULL AND review_logs.card_id = ?
              AND (cards.scheduling_history_origin IS NULL
                   OR review_logs.reviewed_at >= cards.scheduling_history_origin)
            ORDER BY review_logs.reviewed_at DESC, review_logs.sequence DESC
            LIMIT 1;
            """,
            bindings: [.text(cardID.uuidString)]
        )
        guard let row = rows.first else {
            return ActiveReviewTimingPolicy(hasReview: false, version: nil)
        }
        guard let data = payload(row, "scheduling_audit"),
              let audit = try? decoder.decode(ReviewSchedulingAudit.self, from: data)
        else {
            return ActiveReviewTimingPolicy(hasReview: true, version: nil)
        }
        return ActiveReviewTimingPolicy(hasReview: true, version: audit.timingPolicyVersion)
    }

    func fetchReviewLog(id: UUID) throws -> ReviewLog? {
        let rows = try query(
            """
            SELECT log, sequence
            FROM review_logs
            WHERE id = ?
            LIMIT 1;
            """,
            bindings: [.text(id.uuidString)]
        )
        guard let row = rows.first,
              let data = payload(row, "log"),
              let sequence = row["sequence"] as? Int64
        else { return nil }
        return try decode(ReviewLog.self, from: data).withSequence(sequence)
    }

    func fetchSchedulerParameters(profileID: String) throws -> FSRSScheduler.Parameters? {
        let rows = try query(
            """
            SELECT parameters
            FROM scheduler_params
            WHERE profile_id = ?
            LIMIT 1;
            """,
            bindings: [.text(profileID)]
        )
        guard let row = rows.first, let data = payload(row, "parameters") else { return nil }
        guard let parameters = try? decoder.decode(FSRSScheduler.Parameters.self, from: data) else {
            return nil
        }
        if let envelope = try? decoder.decode(SchedulerWeightEnvelope.self, from: data),
           envelope.weights.count == 19 {
            // Make the 19→21 migration durable while preserving the row's
            // optimization timestamp, sample count, and loss metadata.
            try execute(
                "UPDATE scheduler_params SET parameters = ? WHERE profile_id = ?;",
                bindings: [.blob(try encode(parameters)), .text(profileID)]
            )
        }
        return parameters
    }

    func saveSchedulerParameters(
        _ parameters: FSRSScheduler.Parameters,
        profileID: String,
        optimizedAt: Date,
        sampleCount: Int,
        logLoss: Double
    ) throws {
        let data = try encode(parameters)
        try execute(
            """
            INSERT INTO scheduler_params (
                profile_id, parameters, optimized_at, sample_count, log_loss
            )
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(profile_id) DO UPDATE SET
                parameters = excluded.parameters,
                optimized_at = excluded.optimized_at,
                sample_count = excluded.sample_count,
                log_loss = excluded.log_loss;
            """,
            bindings: [
                .text(profileID),
                .blob(data),
                .double(optimizedAt.timeIntervalSince1970),
                .int(Int64(sampleCount)),
                .double(logLoss),
            ]
        )
    }

    // MARK: - Versioned scheduler persistence

    func insertFSRSParameterSet(_ parameterSet: FSRSParameterSet) throws {
        try execute(
            """
            INSERT INTO fsrs_parameter_sets (
                id, weights, model_version, upstream_commit, source_checksum,
                fixture_checksum, scope, cohort_id, source, input_fingerprint,
                training_cutoff, metrics, previous_parameter_set_id, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(parameterSet.id.uuidString),
                .blob(try encode(parameterSet.weights)),
                .text(parameterSet.modelVersion),
                .text(parameterSet.upstreamCommit),
                .text(parameterSet.sourceChecksum),
                parameterSet.fixtureChecksum.map(Binding.text) ?? .null,
                .text(parameterSet.scope),
                parameterSet.cohortID.map { .text($0.uuidString) } ?? .null,
                .text(parameterSet.source.rawValue),
                parameterSet.inputFingerprint.map(Binding.text) ?? .null,
                parameterSet.trainingCutoff.map { .double($0.timeIntervalSince1970) } ?? .null,
                .blob(try encode(parameterSet.metrics)),
                parameterSet.previousParameterSetID.map { .text($0.uuidString) } ?? .null,
                .double(parameterSet.createdAt.timeIntervalSince1970),
            ]
        )
    }

    func fetchFSRSParameterSet(id: UUID) throws -> FSRSParameterSet? {
        let rows = try query(
            "SELECT * FROM fsrs_parameter_sets WHERE id = ? LIMIT 1;",
            bindings: [.text(id.uuidString)]
        )
        return try rows.first.map(decodeFSRSParameterSet)
    }

    func fetchFSRSParameterSets() throws -> [FSRSParameterSet] {
        try query(
            "SELECT * FROM fsrs_parameter_sets ORDER BY created_at DESC, id DESC;"
        ).map(decodeFSRSParameterSet)
    }

    func fetchSchedulerCohort(id: UUID) throws -> SchedulerCohort? {
        try query(
            "SELECT * FROM scheduler_cohorts WHERE id = ? LIMIT 1;",
            bindings: [.text(id.uuidString)]
        ).first.flatMap(decodeSchedulerCohort)
    }

    func fetchSchedulerCohorts() throws -> [SchedulerCohort] {
        try query("SELECT * FROM scheduler_cohorts ORDER BY kind ASC, id ASC;")
            .compactMap(decodeSchedulerCohort)
    }

    func ensureSchedulerCardHistory(cardID: UUID, now: Date) throws -> SchedulerCardHistory {
        if let existing = try fetchSchedulerCardHistory(cardID: cardID) { return existing }
        let rows = try query(
            """
            SELECT cards.template_id, cards.scheduling_history_origin, items.item_type_id
            FROM cards JOIN items ON items.id = cards.item_id
            WHERE cards.id = ? LIMIT 1;
            """,
            bindings: [.text(cardID.uuidString)]
        )
        guard let row = rows.first,
              let typeText = row["item_type_id"] as? String,
              let itemTypeID = UUID(uuidString: typeText),
              let templateText = row["template_id"] as? String,
              let templateID = UUID(uuidString: templateText)
        else { throw DatabaseError.cardNotFound(cardID) }
        let cohortID = SchedulerPersistenceConstants.cardKindCohortID(
            itemTypeID: itemTypeID,
            templateID: templateID
        )
        let signature = itemTypeID.uuidString.lowercased() + "|"
            + templateID.uuidString.lowercased()
        try execute(
            """
            INSERT OR IGNORE INTO scheduler_cohorts (
                id, kind, canonical_signature, parent_cohort_id,
                is_dirty, dirty_revision, created_at, updated_at
            ) VALUES (?, 'cardKind', ?, ?, 0, 0, ?, ?);
            """,
            bindings: [
                .text(cohortID.uuidString), .text(signature),
                .text(SchedulerPersistenceConstants.globalCohortID.uuidString),
                .double(now.timeIntervalSince1970), .double(now.timeIntervalSince1970),
            ]
        )
        try execute(
            """
            INSERT OR IGNORE INTO scheduler_card_history (
                card_id, cohort_id, item_type_id_at_assignment,
                template_id_at_assignment, history_origin, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(cardID.uuidString), .text(cohortID.uuidString),
                .text(itemTypeID.uuidString), .text(templateID.uuidString),
                (row["scheduling_history_origin"] as? Double).map(Binding.double) ?? .null,
                .double(now.timeIntervalSince1970),
            ]
        )
        guard let history = try fetchSchedulerCardHistory(cardID: cardID) else {
            throw DatabaseError.decodingFailed
        }
        return history
    }

    func fetchSchedulerCardHistory(cardID: UUID) throws -> SchedulerCardHistory? {
        try query(
            "SELECT * FROM scheduler_card_history WHERE card_id = ? LIMIT 1;",
            bindings: [.text(cardID.uuidString)]
        ).first.flatMap(decodeSchedulerCardHistory)
    }

    func fetchSchedulerCardHistories() throws -> [UUID: SchedulerCardHistory] {
        let values = try query("SELECT * FROM scheduler_card_history;")
            .compactMap(decodeSchedulerCardHistory)
        return Dictionary(uniqueKeysWithValues: values.map { ($0.cardID, $0) })
    }

    func markSchedulerCohortsDirty(cardID: UUID, now: Date) throws {
        let history: SchedulerCardHistory
        if let existing = try fetchSchedulerCardHistory(cardID: cardID) {
            history = existing
        } else {
            history = try ensureSchedulerCardHistory(cardID: cardID, now: now)
        }
        try execute(
            """
            UPDATE scheduler_cohorts
            SET is_dirty = 1, dirty_revision = dirty_revision + 1, updated_at = ?
            WHERE id IN (?, ?);
            """,
            bindings: [
                .double(now.timeIntervalSince1970),
                .text(SchedulerPersistenceConstants.globalCohortID.uuidString),
                .text(history.cohortID.uuidString),
            ]
        )
    }

    func nextDirtySchedulerCohort() throws -> SchedulerCohort? {
        try query(
            """
            SELECT * FROM scheduler_cohorts WHERE is_dirty = 1
            ORDER BY CASE WHEN last_attempt_at IS NULL THEN 0 ELSE 1 END,
                     last_attempt_at ASC, id ASC LIMIT 1;
            """
        ).first.flatMap(decodeSchedulerCohort)
    }

    func markStaleSchedulerCohortsDirty(now: Date) throws {
        let cutoff = now.addingTimeInterval(-30 * 86_400).timeIntervalSince1970
        try execute(
            """
            UPDATE scheduler_cohorts
            SET is_dirty = 1, dirty_revision = dirty_revision + 1, updated_at = ?
            WHERE is_dirty = 0
              AND COALESCE(last_maintenance_at, created_at) <= ?;
            """,
            bindings: [.double(now.timeIntervalSince1970), .double(cutoff)]
        )
    }

    func finishSchedulerCohortMaintenance(
        id: UUID,
        observedDirtyRevision: Int,
        attemptedAt: Date
    ) throws {
        try execute(
            """
            UPDATE scheduler_cohorts
            SET is_dirty = CASE WHEN dirty_revision = ? THEN 0 ELSE 1 END,
                last_attempt_at = ?, last_maintenance_at = ?, updated_at = ?
            WHERE id = ?;
            """,
            bindings: [
                .int(Int64(observedDirtyRevision)),
                .double(attemptedAt.timeIntervalSince1970),
                .double(attemptedAt.timeIntervalSince1970),
                .double(attemptedAt.timeIntervalSince1970),
                .text(id.uuidString),
            ]
        )
    }

    func activateFSRSParameterSet(_ parameterSetID: UUID, cohortID: UUID, now: Date) throws {
        guard try fetchFSRSParameterSet(id: parameterSetID) != nil else {
            throw DatabaseError.executeFailed("FSRS parameter set does not exist.")
        }
        try execute(
            "UPDATE scheduler_cohorts SET active_parameter_set_id = ?, updated_at = ? WHERE id = ?;",
            bindings: [
                .text(parameterSetID.uuidString), .double(now.timeIntervalSince1970),
                .text(cohortID.uuidString),
            ]
        )
        if cohortID == SchedulerPersistenceConstants.globalCohortID {
            try activateFSRSParameterSet(
                parameterSetID,
                presetID: SchedulerPersistenceConstants.sharedPresetID,
                now: now
            )
        }
    }

    func fetchSchedulerPreset(id: UUID) throws -> SchedulerPreset? {
        let rows = try query(
            "SELECT * FROM scheduler_presets WHERE id = ? LIMIT 1;",
            bindings: [.text(id.uuidString)]
        )
        return rows.first.flatMap(decodeSchedulerPreset)
    }

    func saveSchedulerPreset(_ preset: SchedulerPreset) throws {
        guard preset.desiredRetention > 0, preset.desiredRetention < 1,
              preset.maximumIntervalDays > 0 else {
            throw DatabaseError.executeFailed("Invalid scheduler preset values.")
        }
        try execute(
            """
            INSERT INTO scheduler_presets (
                id, name, desired_retention, maximum_interval_days,
                automatic_optimization_enabled, active_parameter_set_id,
                created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                desired_retention = excluded.desired_retention,
                maximum_interval_days = excluded.maximum_interval_days,
                automatic_optimization_enabled = excluded.automatic_optimization_enabled,
                active_parameter_set_id = excluded.active_parameter_set_id,
                updated_at = excluded.updated_at;
            """,
            bindings: [
                .text(preset.id.uuidString), .text(preset.name),
                .double(preset.desiredRetention), .int(Int64(preset.maximumIntervalDays)),
                .int(preset.automaticOptimizationEnabled ? 1 : 0),
                preset.activeParameterSetID.map { .text($0.uuidString) } ?? .null,
                .double(preset.createdAt.timeIntervalSince1970),
                .double(preset.updatedAt.timeIntervalSince1970),
            ]
        )
    }

    func activateFSRSParameterSet(
        _ parameterSetID: UUID,
        presetID: UUID,
        now: Date
    ) throws {
        guard try fetchFSRSParameterSet(id: parameterSetID) != nil else {
            throw DatabaseError.executeFailed("FSRS parameter set does not exist.")
        }
        try execute(
            """
            UPDATE scheduler_presets
            SET active_parameter_set_id = ?, updated_at = ?
            WHERE id = ?;
            """,
            bindings: [
                .text(parameterSetID.uuidString), .double(now.timeIntervalSince1970),
                .text(presetID.uuidString),
            ]
        )
    }

    func insertFSRSOptimizationRun(_ run: FSRSOptimizationRun) throws {
        try execute(
            """
            INSERT INTO fsrs_optimization_runs (
                id, preset_id, cohort_id, started_at, completed_at, training_cutoff,
                input_fingerprint, eligible_target_count, distinct_card_count,
                failure_count, study_day_count, excluded_counts, fold_count,
                metrics, decision, reason, candidate_parameter_set_id
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(run.id.uuidString), .text(run.presetID.uuidString),
                run.cohortID.map { .text($0.uuidString) } ?? .null,
                .double(run.startedAt.timeIntervalSince1970),
                .double(run.completedAt.timeIntervalSince1970),
                .double(run.trainingCutoff.timeIntervalSince1970),
                .text(run.inputFingerprint), .int(Int64(run.eligibleTargetCount)),
                .int(Int64(run.distinctCardCount)), .int(Int64(run.failureCount)),
                .int(Int64(run.studyDayCount)), .blob(try encode(run.excludedCounts)),
                .int(Int64(run.foldCount)), .blob(try encode(run.metrics)),
                .text(run.decision.rawValue), run.reason.map(Binding.text) ?? .null,
                run.candidateParameterSetID.map { .text($0.uuidString) } ?? .null,
            ]
        )
    }

    func persistFSRSOptimizationOutcome(
        parameterSet: FSRSParameterSet,
        run: FSRSOptimizationRun,
        activate: Bool,
        now: Date
    ) throws {
        try inTransaction {
            try insertFSRSParameterSet(parameterSet)
            try insertFSRSOptimizationRun(run)
            if activate {
                try activateFSRSParameterSet(
                    parameterSet.id,
                    cohortID: run.cohortID ?? SchedulerPersistenceConstants.globalCohortID,
                    now: now
                )
            }
        }
    }

    func persistFSRSProbationRollback(
        run: FSRSOptimizationRun,
        previousParameterSetID: UUID,
        now: Date
    ) throws {
        try inTransaction {
            try insertFSRSOptimizationRun(run)
            try activateFSRSParameterSet(
                previousParameterSetID,
                cohortID: run.cohortID ?? SchedulerPersistenceConstants.globalCohortID,
                now: now
            )
        }
    }

    func fetchFSRSOptimizationRuns(limit: Int? = nil) throws -> [FSRSOptimizationRun] {
        var sql = "SELECT * FROM fsrs_optimization_runs ORDER BY completed_at DESC, id DESC"
        var bindings: [Binding] = []
        if let limit {
            sql += " LIMIT ?"
            bindings.append(.int(Int64(max(limit, 0))))
        }
        sql += ";"
        return try query(sql, bindings: bindings).map(decodeFSRSOptimizationRun)
    }

    func schedulerHealthSnapshot() throws -> SchedulingHealthSnapshot {
        guard let preset = try fetchSchedulerPreset(
            id: SchedulerPersistenceConstants.sharedPresetID
        ) else {
            throw DatabaseError.decodingFailed
        }
        let active = try preset.activeParameterSetID.flatMap { id in
            try fetchFSRSParameterSet(id: id)
        }
        let allSets = try fetchFSRSParameterSets()
        let setsByID = Dictionary(uniqueKeysWithValues: allSets.map { ($0.id, $0) })
        var rollbackIDs: [UUID] = []
        var visited = Set<UUID>()
        var ancestorID = active?.previousParameterSetID
        while let id = ancestorID, visited.insert(id).inserted,
              let ancestor = setsByID[id] {
            rollbackIDs.append(id)
            ancestorID = ancestor.previousParameterSetID
        }
        let quarantined = try query(
            "SELECT 1 AS found FROM quarantined_scheduler_params LIMIT 1;"
        ).first != nil
        let cohorts = try fetchSchedulerCohorts()
        let cardKindCohorts = cohorts.filter { $0.kind == .cardKind }
        return SchedulingHealthSnapshot(
            preset: preset,
            activeParameterSet: active,
            lastOptimizationRun: try fetchFSRSOptimizationRuns(limit: 1).first,
            rollbackParameterSetIDs: rollbackIDs,
            legacyParametersQuarantined: quarantined,
            optimizerParityVerified: SchedulerPersistenceConstants.optimizerParityVerified,
            latestMigration: try fetchLatestSchedulerMigration(),
            cohortCount: cohorts.count,
            personalizedCohortCount: cardKindCohorts.lazy.filter {
                guard let activeID = $0.activeParameterSetID,
                      let set = setsByID[activeID]
                else { return false }
                return set.cohortID == $0.id && set.source == .optimized
            }.count,
            inheritedCohortCount: cardKindCohorts.lazy.filter {
                guard let activeID = $0.activeParameterSetID,
                      let set = setsByID[activeID]
                else { return true }
                return set.cohortID != $0.id || set.source != .optimized
            }.count,
            pendingMaintenance: cohorts.contains(where: \.isDirty),
            lastMaintenanceAt: cohorts.compactMap(\.lastMaintenanceAt).max()
        )
    }

    /// Copies mutable legacy rows into the immutable evidence table without
    /// ever making them active. This also captures legacy rows received after
    /// the schema migration (for example from an older replica).
    func quarantineLegacySchedulerParameters(now: Date) throws {
        guard try tableExists("scheduler_params") else { return }
        try execute(
            """
            INSERT OR IGNORE INTO quarantined_scheduler_params (
                profile_id, parameters, optimized_at, sample_count,
                log_loss, archived_at, reason
            )
            SELECT profile_id, parameters, optimized_at, sample_count,
                   log_loss, ?,
                   'Replaced by versioned upstream FSRS implementation'
            FROM scheduler_params;
            """,
            bindings: [.double(now.timeIntervalSince1970)]
        )
    }

    func fetchLatestSchedulerMigration() throws -> SchedulerMigrationRecord? {
        let rows = try query(
            "SELECT * FROM scheduler_migrations ORDER BY started_at DESC, id DESC LIMIT 1;"
        )
        guard let row = rows.first,
              let idText = row["id"] as? String,
              let id = UUID(uuidString: idText),
              let fromVersion = row["from_model_version"] as? String,
              let toVersion = row["to_model_version"] as? String,
              let statusText = row["status"] as? String,
              let status = SchedulerMigrationStatus(rawValue: statusText),
              let startedAt = row["started_at"] as? Double,
              let replayed = row["replayed_card_count"] as? Int64,
              let reset = row["reset_card_count"] as? Int64 else {
            return nil
        }
        return SchedulerMigrationRecord(
            id: id,
            fromModelVersion: fromVersion,
            toModelVersion: toVersion,
            status: status,
            startedAt: Date(timeIntervalSince1970: startedAt),
            completedAt: (row["completed_at"] as? Double).map(Date.init(timeIntervalSince1970:)),
            replayedCardCount: Int(replayed),
            resetCardCount: Int(reset),
            failureReason: row["failure_reason"] as? String
        )
    }

    func beginSchedulerMigration(
        fromModelVersion: String,
        toModelVersion: String,
        now: Date
    ) throws -> UUID {
        try inTransaction {
            let id = UUID()
            let snapshots = try fetchAllCards().map {
                CardSchedulingSnapshot(
                    cardID: $0.id,
                    memory: $0.memory,
                    memoryModelVersion: $0.memoryModelVersion,
                    memoryParameterSetID: $0.memoryParameterSetID,
                    schedulingHistoryOrigin: $0.schedulingHistoryOrigin
                )
            }
            let preset = try fetchSchedulerPreset(
                id: SchedulerPersistenceConstants.sharedPresetID
            )
            try execute(
                """
                INSERT INTO scheduler_migrations (
                    id, from_model_version, to_model_version, status, started_at,
                    card_snapshot, previous_active_parameter_set_id
                ) VALUES (?, ?, ?, 'running', ?, ?, ?);
                """,
                bindings: [
                    .text(id.uuidString), .text(fromModelVersion), .text(toModelVersion),
                    .double(now.timeIntervalSince1970), .blob(try encode(snapshots)),
                    preset?.activeParameterSetID.map { .text($0.uuidString) } ?? .null,
                ]
            )
            return id
        }
    }

    /// Atomically installs replay results and resets histories that cannot be
    /// reconstructed. The original card states remain in the migration row.
    func completeSchedulerMigration(
        id: UUID,
        replayedCards: [CardSchedulingSnapshot],
        resetCardIDs: [UUID],
        activeParameterSetID: UUID,
        now: Date
    ) throws {
        try inTransaction {
            for card in replayedCards {
                try updateCardSchedulingMemory(
                    card.cardID,
                    memory: card.memory,
                    modelVersion: card.memoryModelVersion
                        ?? SchedulerPersistenceConstants.memoryModelVersion,
                    parameterSetID: card.memoryParameterSetID ?? activeParameterSetID
                )
                try setCardSchedulingHistoryOrigin(
                    card.cardID,
                    origin: card.schedulingHistoryOrigin
                )
            }
            for cardID in resetCardIDs {
                try resetCardSchedulingMemory(
                    cardID,
                    modelVersion: SchedulerPersistenceConstants.memoryModelVersion,
                    parameterSetID: activeParameterSetID,
                    historyOrigin: now
                )
            }
            try activateFSRSParameterSet(
                activeParameterSetID,
                presetID: SchedulerPersistenceConstants.sharedPresetID,
                now: now
            )
            try execute(
                """
                UPDATE scheduler_migrations
                SET status = 'completed', completed_at = ?,
                    replayed_card_count = ?, reset_card_count = ?
                WHERE id = ? AND status = 'running';
                """,
                bindings: [
                    .double(now.timeIntervalSince1970), .int(Int64(replayedCards.count)),
                    .int(Int64(resetCardIDs.count)), .text(id.uuidString),
                ]
            )
        }
    }

    func rollbackSchedulerMigration(id: UUID, now: Date) throws {
        try inTransaction {
            let rows = try query(
                "SELECT card_snapshot, previous_active_parameter_set_id FROM scheduler_migrations WHERE id = ? AND status = 'completed' LIMIT 1;",
                bindings: [.text(id.uuidString)]
            )
            guard let row = rows.first, let data = payload(row, "card_snapshot") else {
                throw DatabaseError.executeFailed("Completed scheduler migration not found.")
            }
            for snapshot in try decode([CardSchedulingSnapshot].self, from: data) {
                if let modelVersion = snapshot.memoryModelVersion {
                    try updateCardSchedulingMemory(
                        snapshot.cardID,
                        memory: snapshot.memory,
                        modelVersion: modelVersion,
                        parameterSetID: snapshot.memoryParameterSetID
                    )
                    try setCardSchedulingHistoryOrigin(
                        snapshot.cardID,
                        origin: snapshot.schedulingHistoryOrigin
                    )
                } else {
                    try updateCardMemory(snapshot.cardID, memory: snapshot.memory)
                    try execute(
                        "UPDATE cards SET memory_model_version = NULL, memory_parameter_set_id = NULL, scheduling_history_origin = ? WHERE id = ?;",
                        bindings: [
                            snapshot.schedulingHistoryOrigin.map {
                                .double($0.timeIntervalSince1970)
                            } ?? .null,
                            .text(snapshot.cardID.uuidString),
                        ]
                    )
                }
            }
            if let previousText = row["previous_active_parameter_set_id"] as? String,
               let previousID = UUID(uuidString: previousText) {
                try activateFSRSParameterSet(
                    previousID,
                    presetID: SchedulerPersistenceConstants.sharedPresetID,
                    now: now
                )
            }
            try execute(
                "UPDATE scheduler_migrations SET status = 'rolledBack', completed_at = ? WHERE id = ?;",
                bindings: [.double(now.timeIntervalSince1970), .text(id.uuidString)]
            )
        }
    }

    /// Repairs old mutable card snapshots using immutable review evidence.
    /// Run at bootstrap too: an already acknowledged stale snapshot will never
    /// be delivered again merely because both replicas report Current.
    func reconcileReviewedCardScheduling() throws {
        // Legacy imports and migration fixtures may not yet contain the full
        // card shape, just as with versioned scheduler replay at bootstrap.
        guard try supportsVersionedCardReplay() else { return }
        let tracksDirtyCards = try tableExists("review_schedule_dirty_cards")
        try inTransaction {
            if tracksDirtyCards {
                let pending = try query("""
                    SELECT dirty.card_id FROM review_schedule_dirty_cards AS dirty
                    JOIN cards ON cards.id = dirty.card_id
                    WHERE EXISTS (SELECT 1 FROM review_logs WHERE review_logs.card_id = dirty.card_id);
                    """)
                for row in pending {
                    guard let id = (row["card_id"] as? String).flatMap(UUID.init(uuidString:)) else { continue }
                    try reconcileReviewedCardScheduling(cardID: id)
                }
                try execute("DELETE FROM review_schedule_dirty_cards;")
            } else {
                for card in try fetchAllCards() {
                    try reconcileReviewedCardScheduling(card)
                }
            }
        }
    }

    private func reconcileReviewedCardScheduling(cardID: UUID) throws {
        if let card = try fetchCard(id: cardID) { try reconcileReviewedCardScheduling(card) }
    }

    private func reconcileReviewedCardScheduling(_ card: Card) throws {
        let cardID = card.id
        let rows = try query(
            """
            SELECT review_logs.log, review_logs.memory_before,
                   review_reverts.id AS revert_id
            FROM review_logs
            LEFT JOIN review_reverts ON review_reverts.review_log_id = review_logs.id
            WHERE review_logs.card_id = ?
              AND (? IS NULL OR review_logs.reviewed_at >= ?)
            ORDER BY review_logs.reviewed_at DESC, review_logs.id DESC;
            """,
            bindings: [
                .text(cardID.uuidString),
                card.schedulingHistoryOrigin.map { .double($0.timeIntervalSince1970) } ?? .null,
                card.schedulingHistoryOrigin.map { .double($0.timeIntervalSince1970) } ?? .null,
            ]
        )
        let history = rows.compactMap { row -> (log: ReviewLog, before: MemoryState?, reverted: Bool)? in
            guard let data = payload(row, "log"),
                  let log = try? decode(ReviewLog.self, from: data) else { return nil }
            let before = payload(row, "memory_before").flatMap {
                try? decode(MemoryState.self, from: $0)
            }
            return (log, before, row["revert_id"] is String)
        }
        let latest = history.first { !$0.reverted }
        let undoneSnapshot = history.contains {
            $0.reverted && $0.log.reviewedAt == card.memory.lastReview
        }
        if undoneSnapshot, let undo = history.prefix(while: { $0.reverted }).last,
           let before = undo.before {
            // Restore the recorded pre-grade state, including any parameter
            // replay performed before the undone grade. Several undos unwind
            // to the earliest event in the consecutively reverted tail.
            if let audit = undo.log.schedulingAudit {
                try updateCardSchedulingMemory(
                    cardID, memory: before,
                    modelVersion: audit.modelVersion, parameterSetID: audit.parameterSetID
                )
            } else {
                try updateCardMemory(cardID, memory: before)
            }
            return
        }
        if let latest, let audit = latest.log.schedulingAudit,
           audit.memoryAfter.lastReview == latest.log.reviewedAt,
           undoneSnapshot || (card.memory.lastReview.map { $0 < latest.log.reviewedAt } ?? true) {
            try updateCardSchedulingMemory(
                cardID, memory: audit.memoryAfter,
                modelVersion: audit.modelVersion, parameterSetID: audit.parameterSetID
            )
        }
        // Keep a same-review lazy parameter replay and snapshots newer than
        // the available history. A scheduling reset bounds the query above.
    }

    func persistReview(
        cardID: UUID,
        memoryBefore: MemoryState,
        memoryAfter: MemoryState,
        log: ReviewLog,
        introducedDeckID: UUID?,
        introductionStudyDay: String?,
        extraStudyScope: DeckScope? = nil
    ) throws {
        try inTransaction {
            if let extraStudyScope {
                guard try containsExtraStudyCard(cardID: cardID, scope: extraStudyScope, asOf: log.reviewedAt),
                      let live = try fetchCard(id: cardID), live.deckID == introducedDeckID,
                      memoryBefore.phase == .new else { throw ExtraStudyCardUnavailable() }
            }
            if let audit = log.schedulingAudit {
                try updateCardSchedulingMemory(
                    cardID,
                    memory: memoryAfter,
                    modelVersion: audit.modelVersion,
                    parameterSetID: audit.parameterSetID
                )
            } else {
                try updateCardMemory(cardID, memory: memoryAfter)
            }
            try insertReviewLog(try vocabularyReview(log), memoryBefore: memoryBefore)
            if let introducedDeckID, let introductionStudyDay {
                try execute(
                    """
                    INSERT INTO new_card_introductions (review_log_id, deck_id, study_day)
                    VALUES (?, ?, ?);
                    """,
                    bindings: [
                        .text(log.id.uuidString),
                        .text(introducedDeckID.uuidString),
                        .text(introductionStudyDay),
                    ]
                )
            }
        }
    }

    // MARK: - API study sessions

    func insertStudySession(
        id: UUID,
        clientID: UUID,
        scope: StoredStudyScope,
        now: Date
    ) throws {
        try execute(
            """
            INSERT INTO api_study_sessions (
                id, client_id, scope, state, created_at, last_activity_at
            ) VALUES (?, ?, ?, 'active', ?, ?);
            """,
            bindings: [
                .text(id.uuidString),
                .text(clientID.uuidString),
                .blob(try encode(scope)),
                .double(now.timeIntervalSince1970),
                .double(now.timeIntervalSince1970),
            ]
        )
    }

    func fetchStudySession(id: UUID) throws -> StudySessionRecord? {
        let rows = try query(
            """
            SELECT sessions.id, sessions.client_id, sessions.scope, sessions.state,
                   sessions.revision,
                   sessions.created_at, sessions.last_activity_at,
                   reservations.card_id AS current_card_id
            FROM api_study_sessions AS sessions
            LEFT JOIN api_card_reservations AS reservations
                ON reservations.session_id = sessions.id
            WHERE sessions.id = ?
            LIMIT 1;
            """,
            bindings: [.text(id.uuidString)]
        )
        guard let row = rows.first else { return nil }
        return try decodeStudySession(from: row)
    }

    /// Selects and reserves one card within the same write transaction. The
    /// session's extant reservation wins, which makes retried `next` requests
    /// deterministic until the client grades or skips that card.
    func reserveNextStudyCard(
        sessionID: UUID,
        scope: CardScope,
        asOf now: Date,
        studyDay: String,
        expiresAt: Date
    ) throws -> Card? {
        try inTransaction {
            try execute(
                "DELETE FROM api_card_reservations WHERE expires_at <= ?;",
                bindings: [.double(now.timeIntervalSince1970)]
            )
            let sessionRows = try query(
                "SELECT state FROM api_study_sessions WHERE id = ? LIMIT 1;",
                bindings: [.text(sessionID.uuidString)]
            )
            guard let state = sessionRows.first?["state"] as? String else {
                throw DatabaseError.studySessionNotFound(sessionID)
            }
            guard state == StudySessionState.active.rawValue else {
                throw DatabaseError.studyConflict("The study session has ended.")
            }

            let existing = try query(
                """
                SELECT cards.id, cards.item_id, cards.template_id, cards.skill,
                       cards.memory, cards.is_suspended, cards.deck_id, cards.cloze_group, cards.occlusion_group, cards.row_selections,
                       cards.memory_model_version, cards.memory_parameter_set_id,
                       cards.scheduling_history_origin
                FROM api_card_reservations AS reservations
                JOIN cards ON cards.id = reservations.card_id
                WHERE reservations.session_id = ?
                LIMIT 1;
                """,
                bindings: [.text(sessionID.uuidString)]
            )
            if let row = existing.first {
                try touchStudySession(id: sessionID, now: now)
                return try decodeCard(from: row)
            }

            let reserved = Set(try query("SELECT card_id FROM api_card_reservations WHERE expires_at > ?;",
                                         bindings: [.double(now.timeIntervalSince1970)]).compactMap { $0["card_id"] as? String })
            var candidates = try fetchStudyQueueCards(scope: scope, asOf: now, studyDay: studyDay, limit: nil)
                .filter { !reserved.contains($0.id.uuidString) }
            let history = try query("SELECT card_id FROM api_study_presentations WHERE session_id = ? ORDER BY sequence;",
                                    bindings: [.text(sessionID.uuidString)]).compactMap { ($0["card_id"] as? String).flatMap(UUID.init(uuidString:)) }
            let counts = Dictionary(grouping: history, by: { $0 }).mapValues(\.count)
            // Finish the current pass before repair/skipped cards return.
            if let pass = candidates.map({ counts[$0.id, default: 0] }).min() {
                candidates.removeAll { counts[$0.id, default: 0] != pass }
            }
            let allIDs = Set(candidates.map(\.itemID))
            let relations = try studyRelations(itemIDs: allIDs)
            StudyQueueOrdering.orderWorks(in: &candidates, relations: relations)
            guard var card = candidates.first else {
                try touchStudySession(id: sessionID, now: now)
                return nil
            }
            if relations[card.itemID]?.work == nil, card.memory.phase == .new || card.memory.phase == .review {
                let recentCards = try history.suffix(StudyQueueOrdering.preferredInterveningCards).compactMap { try fetchCard(id: $0) }
                let recentRelations = try studyRelations(itemIDs: Set(recentCards.map(\.itemID)))
                let recent = recentCards.map { recentRelations[$0.itemID]?.family ?? "item:\($0.itemID.uuidString)" }
                func score(_ candidate: Card) -> Int {
                    recent.lastIndex(of: relations[candidate.itemID]?.family ?? "item:\(candidate.itemID.uuidString)") ?? -1
                }
                if let alternate = candidates.filter({ $0.memory.phase == card.memory.phase && relations[$0.itemID]?.work == nil })
                    .min(by: { score($0) < score($1) }) { card = alternate }
            }
            try execute("INSERT INTO api_study_presentations(session_id, card_id) VALUES (?, ?);",
                        bindings: [.text(sessionID.uuidString), .text(card.id.uuidString)])
            try execute(
                """
                INSERT INTO api_card_reservations (card_id, session_id, expires_at)
                VALUES (?, ?, ?);
                """,
                bindings: [
                    .text(card.id.uuidString),
                    .text(sessionID.uuidString),
                    .double(expiresAt.timeIntervalSince1970),
                ]
            )
            try touchStudySession(id: sessionID, now: now)
            return card
        }
    }

    /// Reads learned cards directly because daily introduction limits never
    /// exclude them. The more expensive limit-aware CTE is built only if the
    /// queue also needs new material.
    func fetchPreparedStudyQueue(scope: CardScope, asOf now: Date, studyDay: String) throws
        -> (cards: [Card], isComplete: Bool) {
        try inReadTransaction {
            let resolved = try scope == .allDecksStudy ? allDecksStudyScope() : scope
            let hasWork = try hasDueStudyWork(scope: resolved, asOf: now)
            let cards = try readStudyQueueCards(scope: resolved, asOf: now, studyDay: studyDay,
                limit: hasWork ? nil : 1, orderWorks: hasWork)
            return (cards, hasWork || cards.isEmpty)
        }
    }

    private func fetchStudyQueueCards(
        scope: CardScope,
        asOf now: Date,
        studyDay: String?,
        limit: Int?,
        afterWorkGate: (() throws -> Void)? = nil
    ) throws -> [Card] {
        try refreshStudyRelationsIfNeeded()
        let hasWork = try hasDueStudyWork(scope: scope, asOf: now, afterWorkGate: afterWorkGate)
        let cards = try readStudyQueueCards(scope: scope, asOf: now, studyDay: studyDay,
            limit: hasWork ? nil : limit, orderWorks: hasWork)
        return limit.map { Array(cards.prefix(max(0, $0))) } ?? cards
    }

    private func readStudyQueueCards(scope: CardScope, asOf now: Date, studyDay: String?,
                                     limit: Int?, orderWorks: Bool) throws -> [Card] {
        var cards = try fetchStudyQueueCards(limit: limit) { isNew, groupLimit in
            let statement = try studyQueueStatement(scope: scope, asOf: now, studyDay: studyDay, isNew: isNew, limit: groupLimit)
            return try query(statement.sql, bindings: statement.bindings)
        }
        try orderPracticeIntroductions(in: &cards)
        if orderWorks {
            let relations = try studyRelations(itemIDs: Set(cards.map(\.itemID)))
            StudyQueueOrdering.orderWorks(in: &cards, relations: relations)
        }
        return cards
    }

    private func hasDueStudyWork(
        scope: CardScope, asOf now: Date, newOnly: Bool = false, afterWorkGate: (() throws -> Void)? = nil
    ) throws -> Bool {
        let filter = scopeClause(scope, column: "cards.deck_id")
        // Keep the global existence check and selective scoped due lookup.
        let anyWork = try !query(Self.anyStudyWorkSQL).isEmpty
        try afterWorkGate?()
        let phaseFilter = newOnly ? "AND cards.phase = 'new'" : ""
        return try anyWork && !query("""
            SELECT 1 FROM study_item_relations AS relation
            JOIN cards ON cards.item_id = relation.item_id
            WHERE relation.work_key IS NOT NULL AND cards.is_suspended = 0
              AND cards.due_at <= ? AND \(filter.sql) \(phaseFilter) LIMIT 1;
            """, bindings: [.double(now.timeIntervalSince1970)] + filter.bindings).isEmpty
    }

    private static let anyStudyWorkSQL = """
        SELECT 1 FROM study_item_relations INDEXED BY idx_study_work
        WHERE work_key IS NOT NULL LIMIT 1;
        """

    func studyWorkGateQueryPlan() throws -> [String] {
        try inReadTransaction {
            try query("EXPLAIN QUERY PLAN " + Self.anyStudyWorkSQL)
                .compactMap { $0["detail"] as? String }
        }
    }

    /// Counts actual production-statement work, independent of host timing.
    /// Used only by bounded-query regression tests and profiling tools.
    func studyQueueHeadWorkDiagnostic(scope: CardScope, asOf now: Date,
        studyDay: String) throws -> (instructions: Int32, sorts: Int32, rows: Int) {
        try inReadTransaction {
            let sql = try studyQueueStatement(scope: scope, asOf: now,
                studyDay: studyDay, isNew: true, limit: 1)
            let statement = try prepareStatement(sql.sql)
            defer { sqlite3_finalize(statement) }
            try bind(sql.bindings, to: statement)
            var rows = 0
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else {
                    throw DatabaseError.queryFailed("Could not profile study-head statement.")
                }
                rows += 1
            }
            return (sqlite3_stmt_status(statement, SQLITE_STMTSTATUS_VM_STEP, 0),
                    sqlite3_stmt_status(statement, SQLITE_STMTSTATUS_SORT, 0), rows)
        }
    }

    func studyQueueHeadSnapshotDiagnostic(asOf now: Date, studyDay: String,
        afterWorkGate: @escaping @Sendable () throws -> Void) throws -> [Card] {
        try inReadTransaction {
            try fetchStudyQueueCards(scope: .all, asOf: now, studyDay: studyDay,
                limit: 1, afterWorkGate: afterWorkGate)
        }
    }

    private func studyQueueStatement(
        scope: CardScope,
        asOf now: Date,
        studyDay: String?,
        isNew: Bool,
        limit: Int?
    ) throws -> (sql: String, bindings: [Binding]) {
        if isNew {
            let studyDay = studyDay ?? ""
            // A deck's course decides the order its new cards appear in. Study
            // across all decks keeps the library-wide due order between decks.
            let courseRank: (String) -> String = { column in
                guard case .decks = scope else { return "" }
                return self.courseNewCardRankSQL(itemColumn: column).map { $0 + ", " } ?? ""
            }
            if case .none = try newCardLimitShape(scope: scope, studyDay: studyDay) {
                let filter = scopeClause(scope, column: "cards.deck_id")
                let family = try newFamilyEligibilitySQL(scope: scope, asOf: now)
                // A global ordered walk can regress a sparse deck selection.
                // Let SQLite retain its scoped index choice in those cases.
                let index: String
                if scope == .all || scope == .allDecksStudy { index = " INDEXED BY idx_cards_active_new_due" }
                else { index = "" }
                // The general CTE can choose phase + a full temporary sort
                // before LIMIT. Walk the existing ordered partial index and
                // apply the same family/usability predicates before slicing.
                return ("""
                    SELECT cards.id, cards.item_id, cards.template_id, cards.skill,
                           cards.memory, cards.is_suspended, cards.deck_id,
                           cards.cloze_group, cards.occlusion_group, cards.row_selections,
                           cards.memory_model_version, cards.memory_parameter_set_id,
                           cards.scheduling_history_origin
                    FROM cards\(index)
                    WHERE cards.is_suspended = 0 AND cards.phase = 'new'
                      AND \(usableStudyCardSQL()) AND cards.due_at <= ?
                      AND \(filter.sql) AND (\(family))
                    ORDER BY \(courseRank("cards.item_id"))cards.due_at ASC, cards.id ASC
                    """ + studyQueueLimitSQL(limit),
                    [.double(now.timeIntervalSince1970)] + filter.bindings)
            }
            let eligible = try eligibleDueCardsCTE(
                scope: scope,
                asOf: now,
                studyDay: studyDay
            )
            var sql = eligible.sql + """

                SELECT id, item_id, template_id, skill, memory, is_suspended,
                       deck_id, cloze_group, occlusion_group, row_selections, memory_model_version,
                       memory_parameter_set_id, scheduling_history_origin
                FROM eligible_due
                WHERE phase = 'new'
                ORDER BY \(courseRank("eligible_due.item_id"))due_at ASC, id ASC
                """
            sql += studyQueueLimitSQL(limit)
            return (sql, eligible.bindings)
        }

        let scopeFilter = scopeClause(scope, column: "cards.deck_id")
        var sql = """
            SELECT cards.id, cards.item_id, cards.template_id, cards.skill,
                   cards.memory, cards.is_suspended, cards.deck_id, cards.cloze_group, cards.occlusion_group, cards.row_selections,
                   cards.memory_model_version, cards.memory_parameter_set_id,
                   cards.scheduling_history_origin
            FROM cards
            WHERE cards.is_suspended = 0
              AND \(usableStudyCardSQL())
              AND cards.due_at <= ?
              AND \(scopeFilter.sql)
              AND cards.phase != 'new'
            ORDER BY cards.due_at ASC, cards.id ASC
            """
        sql += studyQueueLimitSQL(limit)
        return (
            sql,
            [.double(now.timeIntervalSince1970)] + scopeFilter.bindings
        )
    }

    private func fetchStudyQueueCards(
        limit: Int?,
        fetchGroup: (_ isNew: Bool, _ limit: Int?) throws -> [[String: Any?]]
    ) throws -> [Card] {
        let normalizedLimit = limit.map { max($0, 0) }
        guard normalizedLimit != 0 else { return [] }

        var rows = try fetchGroup(false, normalizedLimit)
        if let normalizedLimit {
            if rows.count < normalizedLimit {
                rows += try fetchGroup(true, normalizedLimit - rows.count)
            }
        } else {
            rows += try fetchGroup(true, nil)
        }
        return try rows.map { try decodeCard(from: $0) }
    }

    private func studyQueueLimitSQL(_ limit: Int?) -> String {
        limit.map { " LIMIT \($0);" } ?? ";"
    }

    func releaseStudyCard(sessionID: UUID, cardID: UUID, now: Date) throws -> Bool {
        try inTransaction {
            let sessions = try query(
                "SELECT state FROM api_study_sessions WHERE id = ? LIMIT 1;",
                bindings: [.text(sessionID.uuidString)]
            )
            guard let state = sessions.first?["state"] as? String else {
                throw DatabaseError.studySessionNotFound(sessionID)
            }
            guard state == StudySessionState.active.rawValue else {
                throw DatabaseError.studyConflict("The study session has ended.")
            }
            let reservation = try query(
                """
                SELECT card_id FROM api_card_reservations
                WHERE session_id = ? AND card_id = ? LIMIT 1;
                """,
                bindings: [.text(sessionID.uuidString), .text(cardID.uuidString)]
            )
            guard !reservation.isEmpty else { return false }
            try execute(
                "DELETE FROM api_card_reservations WHERE session_id = ? AND card_id = ?;",
                bindings: [.text(sessionID.uuidString), .text(cardID.uuidString)]
            )
            try touchStudySession(id: sessionID, now: now)
            return true
        }
    }

    func endStudySession(id: UUID, now: Date) throws {
        try inTransaction {
            guard try fetchStudySession(id: id) != nil else {
                throw DatabaseError.studySessionNotFound(id)
            }
            try execute(
                """
                UPDATE api_study_sessions
                SET state = 'ended', revision = revision + 1, last_activity_at = ?
                WHERE id = ?;
                """,
                bindings: [.double(now.timeIntervalSince1970), .text(id.uuidString)]
            )
            try execute(
                "DELETE FROM api_card_reservations WHERE session_id = ?;",
                bindings: [.text(id.uuidString)]
            )
        }
    }

    func persistReservedReview(
        sessionID: UUID,
        cardID: UUID,
        memoryBefore: MemoryState,
        memoryAfter: MemoryState,
        log: ReviewLog,
        introducedDeckID: UUID?,
        introductionStudyDay: String?,
        now: Date
    ) throws {
        try inTransaction {
            let rows = try query(
                """
                SELECT sessions.state, sessions.revision, reservations.expires_at,
                       cards.is_suspended
                FROM api_study_sessions AS sessions
                LEFT JOIN api_card_reservations AS reservations
                    ON reservations.session_id = sessions.id
                   AND reservations.card_id = ?
                LEFT JOIN cards ON cards.id = reservations.card_id
                WHERE sessions.id = ?
                LIMIT 1;
                """,
                bindings: [.text(cardID.uuidString), .text(sessionID.uuidString)]
            )
            guard let row = rows.first else {
                throw DatabaseError.studySessionNotFound(sessionID)
            }
            guard row["state"] as? String == StudySessionState.active.rawValue else {
                throw DatabaseError.studyConflict("The study session has ended.")
            }
            guard let expiry = row["expires_at"] as? Double,
                  expiry > now.timeIntervalSince1970,
                  row["is_suspended"] as? Int64 == 0
            else {
                throw DatabaseError.studyConflict(
                    "The card is not reserved by this active study session."
                )
            }

            if let audit = log.schedulingAudit {
                try updateCardSchedulingMemory(
                    cardID,
                    memory: memoryAfter,
                    modelVersion: audit.modelVersion,
                    parameterSetID: audit.parameterSetID
                )
            } else {
                try updateCardMemory(cardID, memory: memoryAfter)
            }
            try insertReviewLog(try vocabularyReview(log), memoryBefore: memoryBefore)
            if let introducedDeckID, let introductionStudyDay {
                try execute(
                    """
                    INSERT INTO new_card_introductions (review_log_id, deck_id, study_day)
                    VALUES (?, ?, ?);
                    """,
                    bindings: [
                        .text(log.id.uuidString),
                        .text(introducedDeckID.uuidString),
                        .text(introductionStudyDay),
                    ]
                )
            }
            try execute(
                "DELETE FROM api_card_reservations WHERE session_id = ? AND card_id = ?;",
                bindings: [.text(sessionID.uuidString), .text(cardID.uuidString)]
            )
            try touchStudySession(id: sessionID, now: now)
        }
    }

    private func touchStudySession(id: UUID, now: Date) throws {
        try execute(
            """
            UPDATE api_study_sessions
            SET revision = revision + 1, last_activity_at = ?
            WHERE id = ?;
            """,
            bindings: [.double(now.timeIntervalSince1970), .text(id.uuidString)]
        )
    }

    private func decodeStudySession(from row: [String: Any?]) throws -> StudySessionRecord {
        guard let idText = row["id"] as? String,
              let id = UUID(uuidString: idText),
              let clientText = row["client_id"] as? String,
              let clientID = UUID(uuidString: clientText),
              let scopeData = payload(row, "scope"),
              let stateText = row["state"] as? String,
              let state = StudySessionState(rawValue: stateText),
              let revision = row["revision"] as? Int64,
              let createdAt = row["created_at"] as? Double,
              let lastActivityAt = row["last_activity_at"] as? Double
        else {
            throw DatabaseError.decodingFailed
        }
        let storedScope = try decode(StoredStudyScope.self, from: scopeData)
        guard let scope = storedScope.scope else { throw DatabaseError.decodingFailed }
        return StudySessionRecord(
            id: id,
            clientID: clientID,
            scope: scope,
            state: state,
            revision: Int(revision),
            currentCardID: (row["current_card_id"] as? String).flatMap(UUID.init(uuidString:)),
            createdAt: Date(timeIntervalSince1970: createdAt),
            lastActivityAt: Date(timeIntervalSince1970: lastActivityAt)
        )
    }

    func revertReview(reviewLogID: UUID, revertedAt: Date) throws {
        try inTransaction {
            let rows = try query(
                """
                SELECT review_logs.card_id, review_logs.memory_before
                FROM review_logs
                LEFT JOIN review_reverts
                    ON review_reverts.review_log_id = review_logs.id
                WHERE review_logs.id = ?
                  AND review_reverts.id IS NULL
                  AND NOT EXISTS (
                      SELECT 1
                      FROM review_logs AS newer
                      LEFT JOIN review_reverts AS newer_revert
                          ON newer_revert.review_log_id = newer.id
                      WHERE newer.card_id = review_logs.card_id
                        AND newer.rowid > review_logs.rowid
                        AND newer_revert.id IS NULL
                  )
                LIMIT 1;
                """,
                bindings: [.text(reviewLogID.uuidString)]
            )
            guard
                let row = rows.first,
                let cardIDText = row["card_id"] as? String,
                let cardID = UUID(uuidString: cardIDText)
            else {
                throw DatabaseError.reviewLogNotFound(reviewLogID)
            }
            guard let memoryData = payload(row, "memory_before") else {
                throw DatabaseError.queryFailed(
                    "This legacy review does not contain restorable memory."
                )
            }
            let memory = try decode(MemoryState.self, from: memoryData)
            guard try fetchCard(id: cardID) != nil else {
                throw DatabaseError.cardNotFound(cardID)
            }

            try execute(
                """
                INSERT INTO review_reverts (id, review_log_id, reverted_at)
                VALUES (?, ?, ?);
                """,
                bindings: [
                    .text(UUID().uuidString),
                    .text(reviewLogID.uuidString),
                    .double(revertedAt.timeIntervalSince1970),
                ]
            )
            try saveStatisticsEvents([StatisticsEvent(id: "undo:" + reviewLogID.uuidString, kind: "undo", occurredAt: revertedAt, cardID: cardID, templateID: reviewLogID, sourceLibraryID: try getOrCreateLibraryID())])
            try updateCardMemory(cardID, memory: memory)
        }
    }

    func countRawReviewLogs(for cardID: UUID) throws -> Int {
        let rows = try query(
            "SELECT COUNT(*) AS count FROM review_logs WHERE card_id = ?;",
            bindings: [.text(cardID.uuidString)]
        )
        guard let count = rows.first?["count"] as? Int64 else { return 0 }
        return Int(count)
    }

    func countActiveReviewLogs(for cardID: UUID) throws -> Int {
        let rows = try query(
            """
            SELECT COUNT(*) AS count
            FROM review_logs
            JOIN cards ON cards.id = review_logs.card_id
            LEFT JOIN review_reverts
                ON review_reverts.review_log_id = review_logs.id
            WHERE review_logs.card_id = ? AND review_reverts.id IS NULL
              AND (cards.scheduling_history_origin IS NULL
                   OR review_logs.reviewed_at >= cards.scheduling_history_origin);
            """,
            bindings: [.text(cardID.uuidString)]
        )
        guard let count = rows.first?["count"] as? Int64 else { return 0 }
        return Int(count)
    }

    /// Counts every log an automatic fit would draw on, across all cards. This
    /// is the whole cost of deciding whether to fit at all.
    func countActiveReviewLogs() throws -> Int {
        let rows = try query(
            """
            SELECT COUNT(*) AS count
            FROM review_logs
            JOIN cards ON cards.id = review_logs.card_id
            LEFT JOIN review_reverts
                ON review_reverts.review_log_id = review_logs.id
            WHERE review_reverts.id IS NULL
              AND (cards.scheduling_history_origin IS NULL
                   OR review_logs.reviewed_at >= cards.scheduling_history_origin);
            """
        )
        guard let count = rows.first?["count"] as? Int64 else { return 0 }
        return Int(count)
    }

    func fetchItem(id: UUID) throws -> PersistedItem? {
        let rows = try query(
            """
            SELECT id, item_type_id, fields, tags, deck_id, created_at, updated_at, source
            FROM items
            WHERE id = ?
            LIMIT 1;
            """,
            bindings: [.text(id.uuidString)]
        )
        guard let row = rows.first else { return nil }
        return try decodePersistedItem(from: row)
    }

    /// Fetches only the requested items in bounded queries so callers can
    /// hydrate card batches without either scanning the library or issuing one
    /// SQLite statement per card.
    func fetchItems(ids: Set<UUID>) throws -> [PersistedItem] {
        guard !ids.isEmpty else { return [] }

        let sortedIDs = ids.sorted { $0.uuidString < $1.uuidString }
        let chunkSize = 500
        var persisted: [PersistedItem] = []
        persisted.reserveCapacity(sortedIDs.count)

        var start = 0
        while start < sortedIDs.count {
            let end = min(start + chunkSize, sortedIDs.count)
            let chunk = sortedIDs[start..<end]
            start = end
            let placeholders = Array(repeating: "?", count: chunk.count)
                .joined(separator: ", ")
            let rows = try query(
                """
                SELECT id, item_type_id, fields, tags, deck_id, created_at, updated_at, source
                FROM items
                WHERE id IN (\(placeholders));
                """,
                bindings: chunk.map { .text($0.uuidString) }
            )
            persisted.append(contentsOf: try rows.map { try decodePersistedItem(from: $0) })
        }

        return persisted
    }

    func countCards(for itemID: UUID) throws -> Int {
        let rows = try query(
            "SELECT COUNT(*) AS count FROM cards WHERE item_id = ?;",
            bindings: [.text(itemID.uuidString)]
        )
        guard let count = rows.first?["count"] as? Int64 else { return 0 }
        return Int(count)
    }

    func fetchItems() throws -> [PersistedItem] {
        let rows = try query(
            """
            SELECT id, item_type_id, fields, tags, deck_id, created_at, updated_at, source
            FROM items
            ORDER BY created_at DESC;
            """
        )
        return try rows.map { try decodePersistedItem(from: $0) }
    }

    func fetchItemsPage(offset: Int, limit: Int) throws -> [PersistedItem] {
        let rows = try query(
            """
            SELECT id, item_type_id, fields, tags, deck_id, created_at, updated_at, source
            FROM items
            ORDER BY created_at ASC, id ASC
            LIMIT ? OFFSET ?;
            """,
            bindings: [.int(Int64(limit)), .int(Int64(offset))]
        )
        return try rows.map { try decodePersistedItem(from: $0) }
    }

    /// Items whose stored fields contain a media reference, in creation order
    /// after `cursor`. Every encoded `MediaRef` carries an `assetHash` key, so
    /// the byte search is a superset filter; callers still inspect each
    /// decoded field. Rows without attachments are never decoded.
    func fetchItemsReferencingMedia(
        after cursor: ItemCreationCursor?, limit: Int
    ) throws -> [(item: Item, cursor: ItemCreationCursor)] {
        let filter = "instr(fields, CAST('\"assetHash\"' AS BLOB)) > 0"
        let rows: [[String: Any?]]
        if let cursor {
            rows = try query(
                """
                SELECT id, item_type_id, fields, tags, deck_id, created_at, updated_at, source
                FROM items
                WHERE (created_at > ?1 OR (created_at = ?1 AND id > ?2)) AND \(filter)
                ORDER BY created_at ASC, id ASC
                LIMIT ?3;
                """,
                bindings: [.double(cursor.createdAt), .text(cursor.id), .int(Int64(limit))]
            )
        } else {
            rows = try query(
                """
                SELECT id, item_type_id, fields, tags, deck_id, created_at, updated_at, source
                FROM items WHERE \(filter)
                ORDER BY created_at ASC, id ASC
                LIMIT ?;
                """,
                bindings: [.int(Int64(limit))]
            )
        }
        return try rows.map { row in
            let entry = try decodePersistedItem(from: row)
            guard let createdAt = row["created_at"] as? Double, let id = row["id"] as? String else {
                throw DatabaseError.decodingFailed
            }
            return (entry.item, ItemCreationCursor(createdAt: createdAt, id: id))
        }
    }

    /// Whether creation-order pages walk the index rather than sorting (tests).
    func itemsPageUsesCreationOrderIndex() throws -> Bool {
        try query("EXPLAIN QUERY PLAN SELECT id FROM items ORDER BY created_at ASC, id ASC LIMIT 1 OFFSET 1;")
            .contains { ($0["detail"] as? String)?.contains("idx_items_created_at_id") == true }
    }

    func fetchBrowseRows(scope: CardScope) throws -> [SavedItemSummary] {
        guard let handle else {
            throw DatabaseError.queryFailed("Database is closed.")
        }
        let clause = scopeClause(scope, column: "deck_id")
        let sql = """
            SELECT item_id, item_type_id, item_type_name, title, subtitle,
                   card_count, deck_id, created_at, due_at, phase, lapses,
                   EXISTS (
                       SELECT 1
                       FROM cards
                       LEFT JOIN card_attention_acknowledgements
                         ON card_attention_acknowledgements.card_id = cards.id
                       WHERE cards.item_id = item_browse_rows.item_id
                         AND cards.is_suspended = 0
                         AND cards.lapses >= \(ScopeSummary.leechThreshold)
                         AND cards.lapses > COALESCE(
                             card_attention_acknowledgements.acknowledged_lapses,
                             -1
                         )
                   ) AS needs_attention,
                   (
                       SELECT COUNT(*) FROM cards
                       WHERE cards.item_id = item_browse_rows.item_id AND cards.is_suspended = 1
                   ) AS suspended_count,
                   (SELECT items.tags FROM items WHERE items.id = item_browse_rows.item_id) AS tags
            FROM item_browse_rows
            WHERE \(clause.sql)
            ORDER BY created_at ASC, item_id ASC;
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
              let statement
        else {
            throw DatabaseError.queryFailed(errorMessage(from: handle))
        }
        defer { sqlite3_finalize(statement) }
        try bind(clause.bindings, to: statement)

        func text(_ column: Int32) -> String? {
            guard sqlite3_column_type(statement, column) != SQLITE_NULL,
                  let value = sqlite3_column_text(statement, column)
            else { return nil }
            return String(cString: value)
        }

        var rows: [SavedItemSummary] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW,
                  let itemIDText = text(0),
                  let itemID = UUID(uuidString: itemIDText),
                  let itemTypeIDText = text(1),
                  let itemTypeID = UUID(uuidString: itemTypeIDText),
                  let itemTypeName = text(2),
                  let title = text(3),
                  let subtitle = text(4)
            else {
                throw DatabaseError.decodingFailed
            }

            let dueAt: Date?
            let phase: Phase?
            if sqlite3_column_type(statement, 8) == SQLITE_NULL {
                dueAt = nil
                phase = nil
            } else {
                dueAt = Date(timeIntervalSince1970: sqlite3_column_double(statement, 8))
                guard let phaseText = text(9),
                      let decodedPhase = Phase(rawValue: phaseText)
                else {
                    throw DatabaseError.decodingFailed
                }
                phase = decodedPhase
            }
            let deckID = text(6).flatMap(UUID.init(uuidString:))
            rows.append(
                SavedItemSummary(
                    id: itemID,
                    itemTypeID: itemTypeID,
                    itemTypeName: itemTypeName,
                    title: title,
                    subtitle: subtitle,
                    cardCount: Int(sqlite3_column_int64(statement, 5)),
                    deckID: deckID,
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 7)),
                    schedule: ItemScheduleSummary(
                        dueAt: dueAt,
                        phase: phase,
                        lapses: Int(sqlite3_column_int64(statement, 10)),
                        needsAttention: sqlite3_column_int64(statement, 11) != 0,
                        suspendedCardCount: Int(sqlite3_column_int64(statement, 12))
                    ),
                    tags: try browseTags(statement, column: 13)
                )
            )
        }
        return rows
    }

    /// Most items have no tags; skip the decoder for the common `[]` payload.
    private func browseTags(_ statement: OpaquePointer, column: Int32) throws -> [String] {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return [] }
        let count = Int(sqlite3_column_bytes(statement, column))
        guard count > 2, let bytes = sqlite3_column_blob(statement, column) else { return [] }
        return try decode([String].self, from: Data(bytes: bytes, count: count))
    }

    func fetchItems(itemTypeID: UUID) throws -> [PersistedItem] {
        let rows = try query(
            """
            SELECT id, item_type_id, fields, tags, deck_id, created_at, updated_at, source
            FROM items
            WHERE item_type_id = ?
            ORDER BY created_at DESC;
            """,
            bindings: [.text(itemTypeID.uuidString)]
        )
        return try rows.map { try decodePersistedItem(from: $0) }
    }

    func countItems(itemTypeID: UUID) throws -> Int {
        let rows = try query(
            "SELECT COUNT(*) AS count FROM items WHERE item_type_id = ?;",
            bindings: [.text(itemTypeID.uuidString)]
        )
        guard let count = rows.first?["count"] as? Int64 else { return 0 }
        return Int(count)
    }

    func itemTypeEditingImpact(itemTypeID: UUID) throws -> ItemTypeEditingImpact {
        let rows = try query(
            """
            SELECT COUNT(*) AS item_count,
                   COUNT(DISTINCT deck_id) AS deck_count,
                   SUM(CASE WHEN deck_id IS NULL THEN 1 ELSE 0 END) AS unassigned_count
            FROM items
            WHERE item_type_id = ?;
            """,
            bindings: [.text(itemTypeID.uuidString)]
        )
        guard let row = rows.first else {
            return ItemTypeEditingImpact(itemCount: 0, deckCount: 0, unassignedItemCount: 0)
        }
        return ItemTypeEditingImpact(
            itemCount: Int(row["item_count"] as? Int64 ?? 0),
            deckCount: Int(row["deck_count"] as? Int64 ?? 0),
            unassignedItemCount: Int(row["unassigned_count"] as? Int64 ?? 0)
        )
    }

    func deleteItemType(id: UUID) throws {
        try inTransaction { try deleteItemTypeWithoutTransaction(id: id) }
    }

    /// Sync already owns an atomic batch transaction. Use the same cleanup
    /// within that transaction so one type tombstone cannot block the inbox.
    private func deleteItemTypeWithoutTransaction(id: UUID) throws {
        for var settings in try fetchDeckTypeSettings() where settings.itemTypeIDs.contains(id) {
            settings.itemTypeIDs.removeAll { $0 == id }
            if settings.defaultItemTypeID == id { settings.defaultItemTypeID = nil }
            try saveDeckTypeSettings(settings)
        }
        try execute("DELETE FROM item_types WHERE id = ?;", bindings: [.text(id.uuidString)])
    }

    /// Card identifiers for many items in a few queries, for callers that only
    /// need to list them (a per-item card fetch cost a query and a decode each).
    func fetchCardIDs(forItemIDs itemIDs: [UUID]) throws -> [UUID: [UUID]] {
        var result: [UUID: [UUID]] = [:]
        for start in stride(from: 0, to: itemIDs.count, by: 500) {
            let chunk = itemIDs[start..<min(start + 500, itemIDs.count)]
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let rows = try query(
                "SELECT id, item_id FROM cards WHERE item_id IN (\(placeholders));",
                bindings: chunk.map { .text($0.uuidString) }
            )
            for row in rows {
                guard let id = (row["id"] as? String).flatMap(UUID.init(uuidString:)),
                      let itemID = (row["item_id"] as? String).flatMap(UUID.init(uuidString:)) else { continue }
                result[itemID, default: []].append(id)
            }
        }
        return result
    }

    func fetchCards(for itemID: UUID) throws -> [Card] {
        let rows = try query(
            """
            SELECT id, item_id, template_id, skill, memory, is_suspended, deck_id, cloze_group, occlusion_group, row_selections,
                   memory_model_version, memory_parameter_set_id, scheduling_history_origin
            FROM cards
            WHERE item_id = ?;
            """,
            bindings: [.text(itemID.uuidString)]
        )
        return try rows.map { try decodeCard(from: $0) }
    }

    func deleteCards(itemID: UUID, templateID: UUID) throws {
        try execute(
            """
            DELETE FROM cards
            WHERE item_id = ? AND template_id = ?;
            """,
            bindings: [
                .text(itemID.uuidString),
                .text(templateID.uuidString),
            ]
        )
    }

    func deleteCard(id: UUID) throws {
        try execute(
            "DELETE FROM cards WHERE id = ?;",
            bindings: [.text(id.uuidString)]
        )
    }

    func deleteItem(id: UUID) throws {
        try execute(
            "DELETE FROM items WHERE id = ?;",
            bindings: [.text(id.uuidString)]
        )
    }

    func fetchMediaAsset(hash: String) throws -> MediaAsset? {
        let rows = try query(
            """
            SELECT hash, kind, byte_size, file_extension, created_at, ref_count
            FROM media_assets
            WHERE hash = ?
            LIMIT 1;
            """,
            bindings: [.text(hash)]
        )
        guard let row = rows.first else { return nil }
        return try decodeMediaAsset(from: row)
    }

    func registerMediaAsset(_ descriptor: MediaAssetDescriptor, createdAt: Date) throws {
        guard isValidMediaHash(descriptor.hash),
              descriptor.byteSize >= 0,
              MediaValidation.allowedExtensions(for: descriptor.kind)
                  .contains(descriptor.fileExtension)
        else {
            throw DatabaseError.invalidMediaAsset("Media metadata is invalid.")
        }
        try execute(
            """
            INSERT INTO media_assets
                (hash, kind, byte_size, file_extension, created_at, ref_count)
            VALUES (?, ?, ?, ?, ?, 0)
            ON CONFLICT(hash) DO NOTHING;
            """,
            bindings: [
                .text(descriptor.hash),
                .text(descriptor.kind.rawValue),
                .int(Int64(descriptor.byteSize)),
                .text(descriptor.fileExtension),
                .double(createdAt.timeIntervalSince1970),
            ]
        )
    }

    func completeStudyResponse(
        id: UUID,
        cardID: UUID,
        media: MediaRef,
        reservationID: UUID,
        durationMilliseconds: Int,
        capturedAt: Date,
        submittedAt: Date,
        extraStudyScope: DeckScope? = nil
    ) throws -> StudyResponse {
        if let existing = try fetchStudyResponse(id: id) {
            guard existing.cardID == cardID,
                  existing.mediaHash == media.assetHash,
                  existing.durationMilliseconds == durationMilliseconds,
                  abs(existing.capturedAt.timeIntervalSince(capturedAt)) < 1e-6
            else { throw DatabaseError.studyConflict("The response identifier was reused.") }
            return existing
        }
        guard (1 ... 1_800_000).contains(durationMilliseconds) else {
            throw DatabaseError.studyConflict("Audio submissions must be between one millisecond and 30 minutes.")
        }
        guard media.kind == .audio, media.fileExtension.lowercased() == "m4a" else {
            throw DatabaseError.invalidMediaAsset("Audio submissions must use validated M4A audio.")
        }

        try inTransaction {
            if let extraStudyScope,
               try !containsExtraStudyCard(cardID: cardID, scope: extraStudyScope, asOf: submittedAt) {
                throw ExtraStudyCardUnavailable()
            }
            guard let card = try fetchCard(id: cardID) else {
                throw DatabaseError.cardNotFound(cardID)
            }
            guard !card.isSuspended else {
                throw DatabaseError.studyConflict("This Audio Submission card is already complete.")
            }
            guard card.isDue(asOf: submittedAt) else {
                throw DatabaseError.studyConflict("This Audio Submission card is not currently due.")
            }
            guard let item = try fetchItem(id: card.itemID)?.item,
                  let itemType = try fetchItemType(id: item.itemTypeID),
                  let template = itemType.templates.first(where: { $0.id == card.templateID }),
                  template.response == .audioSubmission
            else {
                throw DatabaseError.studyConflict("This card is not an Audio Submission card.")
            }
            if let existing = try fetchStudyResponse(cardID: cardID) {
                throw DatabaseError.studyConflict(
                    "This card already has response \(existing.id.uuidString)."
                )
            }
            guard let asset = try fetchMediaAsset(hash: media.assetHash),
                  asset.kind == .audio,
                  asset.fileExtension == media.fileExtension.lowercased()
            else { throw DatabaseError.invalidMediaAsset("The reserved audio asset is unavailable.") }
            let reservation = try query(
                "SELECT hash FROM media_reservations WHERE id = ? LIMIT 1;",
                bindings: [.text(reservationID.uuidString)]
            ).first
            guard reservation?["hash"] as? String == media.assetHash else {
                throw DatabaseError.invalidMediaAsset("The audio reservation is unavailable or mismatched.")
            }
            try execute(
                """
                INSERT INTO study_responses (
                    id, card_id, media_hash, kind, duration_ms, captured_at, submitted_at
                ) VALUES (?, ?, ?, 'audio', ?, ?, ?);
                """,
                bindings: [
                    .text(id.uuidString), .text(cardID.uuidString), .text(media.assetHash),
                    .int(Int64(durationMilliseconds)), .double(capturedAt.timeIntervalSince1970),
                    .double(submittedAt.timeIntervalSince1970),
                ]
            )
            let context=StatisticsCapture.context
            try saveStatisticsEvents([StatisticsEvent(id:"submission:"+id.uuidString,kind:"submission",occurredAt:submittedAt,cardID:cardID,itemID:item.id,deckID:item.deckID,itemTypeID:item.itemTypeID,templateID:card.templateID,interaction:"audioSubmission",sourceLibraryID:try getOrCreateLibraryID(),sessionID:context?.sessionID,deviceID:context?.deviceID,promptMilliseconds:context?.promptMilliseconds,answerMilliseconds:Int64(durationMilliseconds))])
            try consumeMediaReservations(ids: [reservationID])
            try execute(
                "UPDATE cards SET is_suspended = 1 WHERE id = ?;",
                bindings: [.text(cardID.uuidString)]
            )
        }
        guard let response = try fetchStudyResponse(id: id) else {
            throw DatabaseError.studyResponseNotFound(id)
        }
        return response
    }

    func fetchStudyResponse(id: UUID) throws -> StudyResponse? {
        try fetchStudyResponse(where: "study_responses.id = ?", bindings: [.text(id.uuidString)])
    }

    func fetchStudyResponse(cardID: UUID) throws -> StudyResponse? {
        try fetchStudyResponse(where: "study_responses.card_id = ?", bindings: [.text(cardID.uuidString)])
    }

    func fetchStudyResponses(
        cardID: UUID? = nil,
        itemID: UUID? = nil,
        createdAfter: Date? = nil,
        submittedBefore: Date? = nil,
        submittedBeforeID: UUID? = nil,
        limit: Int = 100
    ) throws -> [StudyResponse] {
        guard (1 ... 1_000).contains(limit) else {
            throw DatabaseError.queryFailed("Study response limit must be between 1 and 1000.")
        }
        var clauses: [String] = []
        var bindings: [Binding] = []
        if let cardID {
            clauses.append("study_responses.card_id = ?")
            bindings.append(.text(cardID.uuidString))
        }
        if let itemID {
            clauses.append("cards.item_id = ?")
            bindings.append(.text(itemID.uuidString))
        }
        if let createdAfter {
            clauses.append("study_responses.submitted_at > ?")
            bindings.append(.double(createdAfter.timeIntervalSince1970))
        }
        if let submittedBefore {
            if let submittedBeforeID {
                clauses.append("(study_responses.submitted_at < ? OR (study_responses.submitted_at = ? AND study_responses.id < ?))")
                bindings.append(.double(submittedBefore.timeIntervalSince1970))
                bindings.append(.double(submittedBefore.timeIntervalSince1970))
                bindings.append(.text(submittedBeforeID.uuidString))
            } else {
                clauses.append("study_responses.submitted_at < ?")
                bindings.append(.double(submittedBefore.timeIntervalSince1970))
            }
        }
        let filter = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        bindings.append(.int(Int64(limit)))
        return try query(
            studyResponseSelectSQL + " \(filter) ORDER BY study_responses.submitted_at DESC, study_responses.id DESC LIMIT ?;",
            bindings: bindings
        ).map(decodeStudyResponse(from:))
    }

    @discardableResult
    func deleteStudyResponse(id: UUID) throws -> Bool {
        try inTransaction {
            guard try fetchStudyResponse(id: id) != nil else { return false }
            try execute(
                "DELETE FROM study_responses WHERE id = ?;",
                bindings: [.text(id.uuidString)]
            )
            return true
        }
    }

    func countStudyResponses(cardIDs: Set<UUID>) throws -> Int {
        guard !cardIDs.isEmpty else { return 0 }
        let ordered = cardIDs.sorted { $0.uuidString < $1.uuidString }
        let placeholders = Array(repeating: "?", count: ordered.count).joined(separator: ",")
        let rows = try query(
            "SELECT COUNT(*) AS count FROM study_responses WHERE card_id IN (\(placeholders));",
            bindings: ordered.map { .text($0.uuidString) }
        )
        return Int(rows.first?["count"] as? Int64 ?? 0)
    }

    func countStudyResponses(itemIDs: Set<UUID>) throws -> Int {
        try countStudyResponses(joinColumn: "cards.item_id", ids: itemIDs)
    }

    func countStudyResponses(templateIDs: Set<UUID>) throws -> Int {
        try countStudyResponses(joinColumn: "cards.template_id", ids: templateIDs)
    }

    private func studyResponseIDs(cardIDs: Set<UUID>) throws -> Set<UUID> {
        guard !cardIDs.isEmpty else { return [] }
        let ordered = cardIDs.sorted { $0.uuidString < $1.uuidString }
        let placeholders = Array(repeating: "?", count: ordered.count).joined(separator: ",")
        let rows = try query(
            "SELECT id FROM study_responses WHERE card_id IN (\(placeholders));",
            bindings: ordered.map { .text($0.uuidString) }
        )
        return Set(rows.compactMap { row in
            (row["id"] as? String).flatMap(UUID.init(uuidString:))
        })
    }

    private func countStudyResponses(joinColumn: String, ids: Set<UUID>) throws -> Int {
        guard !ids.isEmpty else { return 0 }
        let ordered = ids.sorted { $0.uuidString < $1.uuidString }
        let placeholders = Array(repeating: "?", count: ordered.count).joined(separator: ",")
        let rows = try query(
            """
            SELECT COUNT(*) AS count
            FROM study_responses
            JOIN cards ON cards.id = study_responses.card_id
            WHERE \(joinColumn) IN (\(placeholders));
            """,
            bindings: ordered.map { .text($0.uuidString) }
        )
        return Int(rows.first?["count"] as? Int64 ?? 0)
    }

    func ordinaryMediaReferenceCount(hash: String) throws -> Int {
        let rows = try query(
            """
            SELECT media_assets.ref_count - COUNT(study_responses.id) AS ordinary_count
            FROM media_assets
            LEFT JOIN study_responses ON study_responses.media_hash = media_assets.hash
            WHERE media_assets.hash = ?
            GROUP BY media_assets.hash, media_assets.ref_count;
            """,
            bindings: [.text(hash)]
        )
        return max(0, Int(rows.first?["ordinary_count"] as? Int64 ?? 0))
    }

    func isStudyResponseMediaHash(_ hash: String) throws -> Bool {
        try query(
            "SELECT 1 AS present FROM study_response_media_privacy WHERE media_hash = ? LIMIT 1;",
            bindings: [.text(hash)]
        ).first != nil
    }

    private var studyResponseSelectSQL: String {
        """
        SELECT study_responses.id, study_responses.card_id, cards.item_id,
               study_responses.media_hash, media_assets.file_extension,
               media_assets.byte_size, study_responses.duration_ms,
               study_responses.captured_at, study_responses.submitted_at,
               COALESCE(item_browse_rows.title, 'Audio response') AS source_title
        FROM study_responses
        JOIN cards ON cards.id = study_responses.card_id
        JOIN media_assets ON media_assets.hash = study_responses.media_hash
        LEFT JOIN item_browse_rows ON item_browse_rows.item_id = cards.item_id
        """
    }

    private func fetchStudyResponse(
        where clause: String,
        bindings: [Binding]
    ) throws -> StudyResponse? {
        try query(studyResponseSelectSQL + " WHERE \(clause) LIMIT 1;", bindings: bindings)
            .first.map(decodeStudyResponse(from:))
    }

    private func decodeStudyResponse(from row: [String: Any?]) throws -> StudyResponse {
        guard let idText = row["id"] as? String, let id = UUID(uuidString: idText),
              let cardText = row["card_id"] as? String, let cardID = UUID(uuidString: cardText),
              let itemText = row["item_id"] as? String, let itemID = UUID(uuidString: itemText),
              let hash = row["media_hash"] as? String,
              let fileExtension = row["file_extension"] as? String,
              let byteSize = row["byte_size"] as? Int64,
              let duration = row["duration_ms"] as? Int64,
              let captured = row["captured_at"] as? Double,
              let submitted = row["submitted_at"] as? Double
        else { throw DatabaseError.decodingFailed }
        return StudyResponse(
            id: id,
            cardID: cardID,
            itemID: itemID,
            mediaHash: hash,
            fileExtension: fileExtension,
            byteSize: Int(byteSize),
            durationMilliseconds: Int(duration),
            capturedAt: Date(timeIntervalSince1970: captured),
            submittedAt: Date(timeIntervalSince1970: submitted),
            sourceTitle: row["source_title"] as? String ?? "Audio response"
        )
    }

    /// Registers metadata and a GC reservation in one transaction. The caller
    /// may safely suspend after this returns without exposing a zero-ref asset.
    func reserveMediaAsset(
        _ descriptor: MediaAssetDescriptor,
        reservationID: UUID,
        scopeID: UUID?,
        createdAt: Date,
        expiresAt: Date
    ) throws -> Bool {
        try inTransaction {
            if let reservation = try query(
                "SELECT hash FROM media_reservations WHERE id = ? LIMIT 1;",
                bindings: [.text(reservationID.uuidString)]
            ).first {
                guard reservation["hash"] as? String == descriptor.hash else {
                    throw DatabaseError.invalidMediaAsset(
                        "A media reservation identifier was reused for different bytes."
                    )
                }
                return false
            }
            let existing = try fetchMediaAsset(hash: descriptor.hash)
            if let existing {
                guard existing.kind == descriptor.kind,
                      existing.byteSize == descriptor.byteSize,
                      existing.fileExtension == descriptor.fileExtension
                else {
                    throw DatabaseError.invalidMediaAsset("Conflicting media metadata uses the same hash.")
                }
            } else {
                try registerMediaAsset(descriptor, createdAt: createdAt)
            }
            try execute(
                """
                INSERT INTO media_reservations (id, hash, scope_id, expires_at, created_asset)
                VALUES (?, ?, ?, ?, ?);
                """,
                bindings: [
                    .text(reservationID.uuidString),
                    .text(descriptor.hash),
                    scopeID.map { .text($0.uuidString) } ?? .null,
                    .double(expiresAt.timeIntervalSince1970),
                    .int(existing == nil ? 1 : 0),
                ]
            )
            return existing == nil
        }
    }

    func mediaReservationExpiresAt(id: UUID) throws -> Date? {
        let rows = try query(
            "SELECT expires_at FROM media_reservations WHERE id = ? LIMIT 1;",
            bindings: [.text(id.uuidString)]
        )
        guard let value = rows.first?["expires_at"] as? Double else { return nil }
        return Date(timeIntervalSince1970: value)
    }

    func commitSynchronizedMedia(
        _ files: [(descriptor: MediaAssetDescriptor, destination: URL, bytes: Data?)], asOf now: Date
    ) throws {
        // Reservations protect assets until the final library transaction
        // adopts them. Reuse the existing reservation on recovery.
        let syncScope = "A00B4F5E-87A5-4375-B140-A682D1A86E93"
        try inTransaction {
            for (descriptor, destination, bytes) in files {
                let existing = try fetchMediaAsset(hash: descriptor.hash)
                if let existing, existing.kind != descriptor.kind || existing.byteSize != descriptor.byteSize
                    || existing.fileExtension != descriptor.fileExtension {
                    throw DatabaseError.invalidMediaAsset(descriptor.hash)
                }
                if let bytes {
                    try bytes.write(to: destination, options: .atomic)
                } else if existing == nil || !FileManager.default.fileExists(atPath: destination.path) {
                    // Collection may have won while the media actor awaited
                    // SQLite. The next attempt still has the durable source.
                    throw DatabaseError.invalidMediaAsset(descriptor.hash)
                }
                let expiresAt = now.addingTimeInterval(MediaStore.reservationLifetime)
                let reservations = try query(
                    "SELECT expires_at FROM media_reservations WHERE hash = ? AND scope_id = ?;",
                    bindings: [.text(descriptor.hash), .text(syncScope)]
                )
                if let expiry = reservations.first?["expires_at"] as? Double {
                    if expiry <= now.timeIntervalSince1970 {
                        try execute(
                            "UPDATE media_reservations SET expires_at = ? WHERE hash = ? AND scope_id = ?;",
                            bindings: [.double(expiresAt.timeIntervalSince1970), .text(descriptor.hash), .text(syncScope)]
                        )
                    }
                } else {
                    _ = try reserveMediaAsset(descriptor, reservationID: UUID(), scopeID: UUID(uuidString: syncScope),
                        createdAt: now, expiresAt: expiresAt)
                }
            }
        }
    }

    func cancelMediaReservation(id: UUID, deleteNewAsset: Bool) throws -> MediaAsset? {
        try inTransaction {
            try reconcileMediaReferenceCounts()
            let rows = try query(
                "SELECT hash FROM media_reservations WHERE id = ? LIMIT 1;",
                bindings: [.text(id.uuidString)]
            )
            guard let hash = rows.first?["hash"] as? String else { return nil }
            try execute(
                "DELETE FROM media_reservations WHERE id = ?;",
                bindings: [.text(id.uuidString)]
            )
            guard deleteNewAsset,
                  try mediaReservationCount(hash: hash) == 0,
                  let asset = try fetchMediaAsset(hash: hash),
                  asset.refCount == 0
            else { return nil }
            try deleteMediaAssetIfOrphaned(hash: hash)
            return asset
        }
    }

    func rollbackMediaReservations(scopeID: UUID) throws -> [MediaAsset] {
        try inTransaction {
            try reconcileMediaReferenceCounts()
            let rows = try query(
                """
                SELECT hash, MAX(created_asset) AS created_asset
                FROM media_reservations
                WHERE scope_id = ?
                GROUP BY hash;
                """,
                bindings: [.text(scopeID.uuidString)]
            )
            try execute(
                "DELETE FROM media_reservations WHERE scope_id = ?;",
                bindings: [.text(scopeID.uuidString)]
            )
            var removable: [MediaAsset] = []
            for row in rows {
                guard let hash = row["hash"] as? String,
                      row["created_asset"] as? Int64 == 1,
                      try mediaReservationCount(hash: hash) == 0,
                      let asset = try fetchMediaAsset(hash: hash),
                      asset.refCount == 0
                else { continue }
                try deleteMediaAssetIfOrphaned(hash: hash)
                removable.append(asset)
            }
            return removable
        }
    }

    func removeExpiredMediaReservations(asOf now: Date) throws {
        try execute(
            "DELETE FROM media_reservations WHERE expires_at <= ?;",
            bindings: [.double(now.timeIntervalSince1970)]
        )
    }

    func releaseMediaReservations(scopeID: UUID) throws {
        try execute(
            "DELETE FROM media_reservations WHERE scope_id = ?;",
            bindings: [.text(scopeID.uuidString)]
        )
    }

    func fetchOrphanedMediaAssets() throws -> [MediaAsset] {
        try inTransaction {
            try reconcileMediaReferenceCounts()
            return try fetchUnreferencedMediaAssets()
        }
    }

    private func fetchUnreferencedMediaAssets() throws -> [MediaAsset] {
        let rows = try query(
            """
            SELECT hash, kind, byte_size, file_extension, created_at, ref_count
            FROM media_assets
            WHERE ref_count = 0
              AND NOT EXISTS (
                  SELECT 1 FROM media_reservations
                  WHERE media_reservations.hash = media_assets.hash
              )
            ORDER BY created_at ASC;
            """
        )
        return try rows.map { try decodeMediaAsset(from: $0) }
    }

    /// Hold the ownership check and file removal in one SQLite write transaction.
    /// A sync commit or new reservation cannot adopt a candidate between them.
    func collectMediaAssetIfOrphaned(
        hash: String,
        removeFile: @Sendable () throws -> Void
    ) throws -> Bool {
        try inTransaction {
            guard let asset = try fetchMediaAsset(hash: hash), asset.refCount == 0,
                  try mediaReservationCount(hash: hash) == 0 else { return false }
            try removeFile()
            try deleteMediaAssetIfOrphaned(hash: hash)
            return true
        }
    }

    func deleteMediaAssetIfOrphaned(hash: String) throws {
        try execute(
            "DELETE FROM media_assets WHERE hash = ? AND ref_count = 0;",
            bindings: [.text(hash)]
        )
    }

    func updateCardSkill(_ cardID: UUID, skill: Skill) throws {
        let skillData = try encode(skill)
        try execute(
            """
            UPDATE cards
            SET skill = ?
            WHERE id = ?;
            """,
            bindings: [
                .blob(skillData),
                .text(cardID.uuidString),
            ]
        )
    }

    // MARK: - Private

    /// One retirement calculation shared by preparation, transactional
    /// reauthorization, and reconciliation. Keeping the identities in the plan
    /// prevents a same-count replacement from reusing an earlier confirmation.
    private struct GeneratedCardRetirementPlan {
        let cardIDs: Set<UUID>
        let preview: CardCreationPreview?
        let hasExistingCards: Bool
    }

    private func generatedCardRetirementPlan(
        from previous: ItemType,
        to updated: ItemType,
        items: [Item]
    ) throws -> GeneratedCardRetirementPlan {
        let updatedTemplates = Dictionary(
            uniqueKeysWithValues: updated.templates.map { ($0.id, $0) }
        )
        let previousTemplateIDs = Set(previous.templates.map(\.id))
        var retired: Set<UUID> = []
        let hasCreationSettings = (previous.templates + updated.templates).contains { $0.cardCreation != nil }
        var preview = CardCreationPreview()
        var hasExistingCards = false
        for item in items {
            let adjusted = adjustedListContent(item, from: previous, to: updated)
            let generated = CardGenerator.cards(for: adjusted, type: updated)
            let desired = Set(generated.map(CardGenerationKey.init))
            let existing = try fetchCards(for: item.id)
            hasExistingCards = hasExistingCards || !existing.isEmpty
            if hasCreationSettings {
                preview = preview + CardCreationPreview(
                    existing: existing.filter { previousTemplateIDs.contains($0.templateID) || updatedTemplates[$0.templateID] != nil },
                    desired: generated,
                    context: CardCreationContext(
                        previousType: previous, updatedType: updated, original: item, updated: adjusted
                    )
                )
            }
            for card in existing {
                guard updatedTemplates[card.templateID] != nil else {
                    if previousTemplateIDs.contains(card.templateID) {
                        retired.insert(card.id)
                    }
                    continue
                }
                if !desired.contains(CardGenerationKey(card)) {
                    retired.insert(card.id)
                }
            }
        }
        return GeneratedCardRetirementPlan(
            cardIDs: retired, preview: hasCreationSettings ? preview : nil, hasExistingCards: hasExistingCards
        )
    }

    private func itemTypeSchemaImpactState(
        from existing: ItemType,
        to updated: ItemType,
        items: [Item]
    ) -> (state: ItemTypeSchemaImpactState, impact: ItemTypeSchemaChangeImpact) {
        let updatedFields = Dictionary(uniqueKeysWithValues: updated.fields.map { ($0.id, $0) })
        let removed = existing.fields.filter { updatedFields[$0.id] == nil }
        let changed = existing.fields.filter { field in
            guard let updatedField = updatedFields[field.id] else { return false }
            return updatedField.type != field.type
        }
        let changedLists = existing.lists.filter { list in
            guard let replacement = updated.lists.first(where: { $0.id == list.id }) else { return true }
            return replacement.columns != list.columns || (replacement.sharedRows == nil) != (list.sharedRows == nil)
        }
        let riskyIDs = Set((removed + changed).map(\.id) + changedLists.map(\.id))
        guard !riskyIDs.isEmpty else { return (.none, .none) }

        let orderedItems = items.sorted { $0.id.uuidString < $1.id.uuidString }
        let states = orderedItems.map { item in
            ItemTypeSchemaImpactState.ItemState(
                itemID: item.id,
                fieldValues: item.fields
                    .filter { riskyIDs.contains($0.fieldID) }
                    .sorted { $0.fieldID.uuidString < $1.fieldID.uuidString }
            )
        }
        let populatedIDs = Set(riskyIDs.filter { fieldID in
            items.contains { !$0.isFieldEmpty(fieldID) }
        })
        let scalarRisk = Set((removed + changed).map(\.id))
        let affectedItems = items.filter { item in
            scalarRisk.contains { !item.isFieldEmpty($0) }
                || adjustedListContent(item, from: existing, to: updated) != item
        }.count
        return (
            ItemTypeSchemaImpactState(relevantFieldIDs: riskyIDs, items: states),
            ItemTypeSchemaChangeImpact(
                affectedItemCount: affectedItems,
                removedPopulatedFields: removed.filter { populatedIDs.contains($0.id) }.map(\.name),
                typeChangedPopulatedFields: changed.filter { populatedIDs.contains($0.id) }.map(\.name)
            )
        )
    }

    private func reconcileCards(for itemID: UUID, desired: [Card], restrictingTo templates: Set<UUID>? = nil) throws {
        var existingByIdentity: [CardGenerationKey: Card] = [:]
        for card in try fetchCards(for: itemID) where templates?.contains(card.templateID) != false {
            let identity = CardGenerationKey(card)
            if existingByIdentity[identity] == nil {
                existingByIdentity[identity] = card
            } else {
                try deleteCard(id: card.id)
            }
        }

        let desiredIdentities = Set(desired.map {
            CardGenerationKey($0)
        })
        for (identity, card) in existingByIdentity where !desiredIdentities.contains(identity) {
            try deleteCard(id: card.id)
        }

        for card in desired {
            let identity = CardGenerationKey(card)
            if let existing = existingByIdentity[identity] {
                guard existing.skill != card.skill || existing.deckID != card.deckID else { continue }
                let skillData = try encode(card.skill)
                try execute(
                    """
                    UPDATE cards
                    SET skill = ?, deck_id = ?
                    WHERE id = ?;
                    """,
                    bindings: [
                        .blob(skillData),
                        card.deckID.map { .text($0.uuidString) } ?? .null,
                        .text(existing.id.uuidString),
                    ]
                )
            } else {
                try insertCards([card])
            }
        }
    }

    private func nextReviewSequence() throws -> Int64 {
        let rows = try query("SELECT COALESCE(MAX(sequence), 0) + 1 AS next FROM review_logs;")
        guard let next = rows.first?["next"] as? Int64 else {
            throw DatabaseError.queryFailed("Could not allocate review append order.")
        }
        return next
    }

    private func adjustedListContent(_ item: Item, from previous: ItemType, to updated: ItemType) -> Item {
        guard previous.lists != updated.lists else { return item }
        var adjusted = item
        adjusted.fields = item.fields.compactMap { field in
            guard case let .rows(rows) = field.value,
                  let oldList = previous.lists.first(where: { $0.id == field.fieldID }) else { return field }
            guard let newList = updated.lists.first(where: { $0.id == field.fieldID }),
                  newList.sharedRows == nil else { return nil }
            let previousTypes = Dictionary(uniqueKeysWithValues: oldList.columns.map { ($0.id, $0.type) })
            let validColumns = Set(newList.columns.filter { previousTypes[$0.id] == $0.type }.map(\.id))
            let survivingRows = rows.map { row in
                ItemListRow(id: row.id, values: row.values.filter { validColumns.contains($0.fieldID) })
            }
            return FieldValue(fieldID: field.fieldID, value: .rows(survivingRows))
        }
        return adjusted
    }

    private func syncCards(
        from previous: ItemType,
        to updated: ItemType,
        now: Date
    ) throws {
        let items = try fetchItems(itemTypeID: updated.id)
        let templates = Set((previous.templates + updated.templates).map(\.id))
        for entry in items {
            let adjusted = adjustedListContent(entry.item, from: previous, to: updated)
            if previous.lists != updated.lists {
                for list in updated.lists where list.sharedRows == nil {
                    try ItemStore.validateRows(list.rows(in: adjusted), in: list)
                }
            }
            if adjusted != entry.item {
                try execute("UPDATE items SET fields = ?, updated_at = ? WHERE id = ?;",
                            bindings: [.blob(try encode(adjusted.fields)), .double(now.timeIntervalSince1970),
                                       .text(adjusted.id.uuidString)])
            }
            let desired = CardGenerator.cards(for: adjusted, type: updated, now: now)
            try reconcileCards(for: adjusted.id, desired: desired, restrictingTo: templates)
        }
    }

    private func mediaReferenceCounts(in item: Item) -> [String: Int] {
        var counts: [String: Int] = [:]
        for ref in item.fields.flatMap(\.value.mediaReferences) {
            guard isValidMediaHash(ref.assetHash),
                  MediaValidation.allowedExtensions(for: ref.kind)
                      .contains(ref.fileExtension.lowercased())
            else {
                continue
            }
            counts[ref.assetHash, default: 0] += 1
        }
        return counts
    }

    /// Rebuild ownership from persisted references rather than trusting cached
    /// counts. This also repairs libraries written by older sync clients before
    /// their stale zero counts can cause destructive orphan collection.
    private func reconcileMediaReferenceCounts() throws {
        try execute(
            """
            WITH counts AS (
                SELECT hash, SUM(count) AS count FROM (
                    SELECT reference.value AS hash, COUNT(*) AS count
                    FROM items, json_tree(CAST(items.fields AS TEXT)) AS reference
                    WHERE reference.key = 'assetHash'
                    GROUP BY reference.value
                    UNION ALL
                    SELECT media_hash AS hash, COUNT(*) AS count
                    FROM study_responses GROUP BY media_hash
                ) GROUP BY hash
            )
            UPDATE media_assets
            SET ref_count = COALESCE((SELECT count FROM counts WHERE counts.hash = media_assets.hash), 0)
            WHERE ref_count != COALESCE((SELECT count FROM counts WHERE counts.hash = media_assets.hash), 0);
            """
        )
    }

    private func mediaReservationIDs(in item: Item) -> Set<UUID> {
        Set(item.fields.flatMap(\.value.mediaReferences).compactMap(\.reservationID))
    }

    private func applyMediaReferenceDeltas(
        from previous: [String: Int],
        to updated: [String: Int],
        descriptors: [String: MediaAssetDescriptor],
        now: Date
    ) throws {
        for hash in Set(previous.keys).union(updated.keys).sorted() {
            let delta = updated[hash, default: 0] - previous[hash, default: 0]
            guard delta != 0 else { continue }

            if delta > 0 {
                if try fetchMediaAsset(hash: hash) == nil {
                    guard let descriptor = descriptors[hash],
                          descriptor.hash == hash,
                          isValidMediaHash(descriptor.hash),
                          MediaValidation.allowedExtensions(for: descriptor.kind)
                              .contains(descriptor.fileExtension)
                    else {
                        throw DatabaseError.invalidMediaAsset("Media metadata is missing or invalid.")
                    }
                    try execute(
                        """
                        INSERT INTO media_assets
                            (hash, kind, byte_size, file_extension, created_at, ref_count)
                        VALUES (?, ?, ?, ?, ?, ?);
                        """,
                        bindings: [
                            .text(hash),
                            .text(descriptor.kind.rawValue),
                            .int(Int64(descriptor.byteSize)),
                            .text(descriptor.fileExtension),
                            .double(now.timeIntervalSince1970),
                            .int(Int64(delta)),
                        ]
                    )
                } else {
                    try execute(
                        "UPDATE media_assets SET ref_count = ref_count + ? WHERE hash = ?;",
                        bindings: [.int(Int64(delta)), .text(hash)]
                    )
                }
            } else {
                guard let current = try fetchMediaAsset(hash: hash),
                      current.refCount >= -delta
                else {
                    throw DatabaseError.invalidMediaAsset("Media reference count would become negative.")
                }
                try execute(
                    "UPDATE media_assets SET ref_count = ref_count + ? WHERE hash = ?;",
                    bindings: [.int(Int64(delta)), .text(hash)]
                )
            }
        }
    }

    private func mediaReservationCount(hash: String) throws -> Int {
        let rows = try query(
            "SELECT COUNT(*) AS count FROM media_reservations WHERE hash = ?;",
            bindings: [.text(hash)]
        )
        return Int(rows.first?["count"] as? Int64 ?? 0)
    }

    private func consumeMediaReservations(ids: Set<UUID>) throws {
        for id in ids {
            try execute(
                "DELETE FROM media_reservations WHERE id = ?;",
                bindings: [.text(id.uuidString)]
            )
        }
    }

    private func validateMediaAdoption(
        in item: Item,
        comparedTo previous: Item?,
        now: Date
    ) throws {
        var existingCounts = previous.map(mediaReferenceCounts(in:)) ?? [:]
        for ref in item.fields.flatMap(\.value.mediaReferences) {
            if existingCounts[ref.assetHash, default: 0] > 0 {
                existingCounts[ref.assetHash, default: 0] -= 1
                continue
            }
            if let reservationID = ref.reservationID {
                let row = try query(
                    "SELECT hash, expires_at FROM media_reservations WHERE id = ? LIMIT 1;",
                    bindings: [.text(reservationID.uuidString)]
                ).first
                guard row?["hash"] as? String == ref.assetHash,
                      let expiresAt = row?["expires_at"] as? Double,
                      expiresAt > now.timeIntervalSince1970
                else {
                    throw DatabaseError.invalidMediaAsset(
                        "The media reservation is missing, expired, or belongs to another asset."
                    )
                }
            } else {
                guard let asset = try fetchMediaAsset(hash: ref.assetHash), asset.refCount > 0 else {
                    throw DatabaseError.invalidMediaAsset(
                        "A live reservation is required to adopt an unreferenced media asset."
                    )
                }
            }
        }
    }

    private func decodeMediaAsset(from row: [String: Any?]) throws -> MediaAsset {
        guard let hash = row["hash"] as? String,
              let kindText = row["kind"] as? String,
              let kind = MediaKind(rawValue: kindText),
              let byteSize = row["byte_size"] as? Int64,
              let fileExtension = row["file_extension"] as? String,
              let createdAt = row["created_at"] as? Double,
              let refCount = row["ref_count"] as? Int64
        else {
            throw DatabaseError.decodingFailed
        }
        return MediaAsset(
            hash: hash,
            kind: kind,
            byteSize: Int(byteSize),
            fileExtension: fileExtension,
            createdAt: Date(timeIntervalSince1970: createdAt),
            refCount: Int(refCount)
        )
    }

    private func isValidMediaHash(_ hash: String) -> Bool {
        hash.count == 64 && hash.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// Renames legacy `note_types` / `notes` tables from early builds to `item_types` / `items`.
    private func migrateNotesToItemsSchemaIfNeeded() throws {
        guard try tableExists("note_types"), !(try tableExists("item_types")) else { return }

        try execute("ALTER TABLE note_types RENAME TO item_types;")
        try execute("ALTER TABLE notes RENAME TO items;")
        try execute("ALTER TABLE items RENAME COLUMN note_type_id TO item_type_id;")
        try execute("ALTER TABLE cards RENAME COLUMN note_id TO item_id;")
        try execute("DROP INDEX IF EXISTS idx_notes_note_type_id;")
        try execute("CREATE INDEX IF NOT EXISTS idx_items_item_type_id ON items(item_type_id);")
        try execute("DROP INDEX IF EXISTS idx_cards_note_id;")
        try execute("CREATE INDEX IF NOT EXISTS idx_cards_item_id ON cards(item_id);")
    }

    private func backfillMediaReferenceCounts() throws {
        try execute("UPDATE media_assets SET ref_count = 0;")
        guard try tableExists("items") else { return }
        for persisted in try fetchItems() {
            var descriptors: [String: MediaAssetDescriptor] = [:]
            for ref in persisted.item.fields.flatMap(\.value.mediaReferences) {
                guard isValidMediaHash(ref.assetHash),
                      MediaValidation.allowedExtensions(for: ref.kind)
                          .contains(ref.fileExtension.lowercased())
                else {
                    continue
                }
                descriptors[ref.assetHash] = MediaAssetDescriptor(
                    hash: ref.assetHash,
                    kind: ref.kind,
                    byteSize: 0,
                    fileExtension: ref.fileExtension.lowercased()
                )
            }
            try applyMediaReferenceDeltas(
                from: [:],
                to: mediaReferenceCounts(in: persisted.item),
                descriptors: descriptors,
                now: persisted.createdAt
            )
        }
    }

    private func migrateReviewHistorySchemaIfNeeded() throws {
        guard try tableExists("review_logs") else {
            try execute(
                """
                CREATE TABLE review_logs (
                    id TEXT PRIMARY KEY NOT NULL,
                    card_id TEXT NOT NULL,
                    reviewed_at REAL NOT NULL,
                    log BLOB NOT NULL,
                    memory_before BLOB NOT NULL
                );
                """
            )
            try execute("CREATE INDEX idx_review_logs_card_id ON review_logs(card_id);")
            try execute(
                """
                CREATE TABLE review_reverts (
                    id TEXT PRIMARY KEY NOT NULL,
                    review_log_id TEXT NOT NULL UNIQUE REFERENCES review_logs(id),
                    reverted_at REAL NOT NULL
                );
                """
            )
            try execute("CREATE INDEX idx_review_reverts_log_id ON review_reverts(review_log_id);")
            return
        }

        for sql in Schema.migrationV6Statements {
            try execute(sql)
        }
    }

    private func migrateReviewSequenceSchemaIfNeeded() throws {
        guard try tableExists("review_logs") else {
            try execute(
                """
                CREATE TABLE review_logs (
                    id TEXT PRIMARY KEY NOT NULL,
                    card_id TEXT NOT NULL,
                    reviewed_at REAL NOT NULL,
                    log BLOB NOT NULL,
                    memory_before BLOB NOT NULL,
                    sequence INTEGER NOT NULL UNIQUE
                );
                """
            )
            try execute("CREATE INDEX idx_review_logs_card_id ON review_logs(card_id);")
            return
        }
        let columns = try query("PRAGMA table_info(review_logs);")
        if !columns.contains(where: { $0["name"] as? String == "sequence" }) {
            for sql in Schema.migrationV11Statements {
                try execute(sql)
            }
        }
    }

    private func migrateMediaReferenceSchemaIfNeeded() throws {
        guard try tableExists("media_assets") else {
            try execute(
                """
                CREATE TABLE media_assets (
                    hash TEXT PRIMARY KEY NOT NULL,
                    kind TEXT NOT NULL,
                    byte_size INTEGER NOT NULL,
                    file_extension TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    ref_count INTEGER NOT NULL DEFAULT 0 CHECK(ref_count >= 0)
                );
                """
            )
            try migrateLegacyMediaReferences()
            try backfillMediaReferenceCounts()
            return
        }

        let columns = try query("PRAGMA table_info(media_assets);")
        if !columns.contains(where: { $0["name"] as? String == "ref_count" }) {
            for sql in Schema.migrationV7Statements {
                try execute(sql)
            }
        }
        try migrateLegacyMediaReferences()
        try backfillMediaReferenceCounts()
    }

    func tableExists(_ name: String) throws -> Bool {
        let rows = try query(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1;",
            bindings: [.text(name)]
        )
        return !rows.isEmpty
    }

    /// Absent tables report no columns, so this answers for both questions.
    /// Uses the table-valued pragma so the table name stays a bound value.
    private func columnExists(_ column: String, in table: String) throws -> Bool {
        let rows = try query(
            "SELECT name FROM pragma_table_info(?) WHERE name = ? LIMIT 1;",
            bindings: [.text(table), .text(column)]
        )
        return !rows.isEmpty
    }

    private func backfillCardDueDates() throws {
        let rows = try query(
            """
            SELECT id, memory
            FROM cards
            WHERE due_at = 0;
            """
        )
        for row in rows {
            guard
                let idText = row["id"] as? String,
                let cardID = UUID(uuidString: idText),
                let memoryData = payload(row, "memory")
            else { continue }

            let memory = try decode(MemoryState.self, from: memoryData)
            try execute(
                "UPDATE cards SET due_at = ? WHERE id = ?;",
                bindings: [
                    .double(memory.due.timeIntervalSince1970),
                    .text(cardID.uuidString),
                ]
            )
        }
    }

    /// Every pre-v14 card carries the column defaults, so each row is rewritten
    /// from its own encoded memory rather than filtered on a sentinel value.
    private func backfillCardScheduleColumns() throws {
        guard try columnExists("memory", in: "cards") else { return }
        let rows = try query("SELECT id, memory FROM cards;")
        for row in rows {
            guard
                let idText = row["id"] as? String,
                let cardID = UUID(uuidString: idText),
                let memoryData = payload(row, "memory")
            else { continue }

            // A card whose memory cannot be decoded is already unschedulable.
            // Leaving it on the column defaults beats failing the whole upgrade.
            guard let memory = try? decode(MemoryState.self, from: memoryData) else { continue }
            try execute(
                "UPDATE cards SET phase = ?, lapses = ? WHERE id = ?;",
                bindings: [
                    .text(memory.phase.rawValue),
                    .int(Int64(memory.lapses)),
                    .text(cardID.uuidString),
                ]
            )
        }
    }

    /// Legacy URL decoding exists only inside the upgrade transaction. Runtime
    /// decoding continues to reject URL-backed MediaRef values.
    private func migrateLegacyMediaReferences() throws {
        guard try tableExists("items") else { return }
        let rows = try query("SELECT id, fields FROM items;")
        for row in rows {
            guard let id = row["id"] as? String,
                  let data = payload(row, "fields"),
                  let object = try? JSONSerialization.jsonObject(with: data)
            else { continue }
            let (converted, changed) = try convertLegacyMediaObject(object)
            guard changed else { continue }
            let encoded = try JSONSerialization.data(
                withJSONObject: converted,
                options: [.sortedKeys]
            )
            try execute(
                "UPDATE items SET fields = ? WHERE id = ?;",
                bindings: [.blob(encoded), .text(id)]
            )
        }
    }

    private func convertLegacyMediaObject(_ object: Any) throws -> (Any, Bool) {
        if var dictionary = object as? [String: Any] {
            if let urlText = dictionary["url"] as? String,
               let kindText = dictionary["kind"] as? String,
               let kind = MediaKind(rawValue: kindText)
            {
                return (try convertedLegacyMedia(dictionary, urlText: urlText, kind: kind), true)
            }
            var changed = false
            for (key, value) in dictionary {
                let (converted, childChanged) = try convertLegacyMediaObject(value)
                dictionary[key] = converted
                changed = changed || childChanged
            }
            return (dictionary, changed)
        }
        if let array = object as? [Any] {
            var changed = false
            let converted = try array.map { value -> Any in
                let (newValue, childChanged) = try convertLegacyMediaObject(value)
                changed = changed || childChanged
                return newValue
            }
            return (converted, changed)
        }
        return (object, false)
    }

    private func convertedLegacyMedia(
        _ legacy: [String: Any],
        urlText: String,
        kind: MediaKind
    ) throws -> [String: Any] {
        let idText = (legacy["id"] as? String).flatMap(UUID.init(uuidString:))?.uuidString
            ?? UUID().uuidString
        var replacement: [String: Any] = [
            "id": idText,
            "kind": kind.rawValue,
        ]
        if let duration = legacy["durationMs"] as? NSNumber {
            replacement["durationMs"] = duration
        }

        if let converted = try securelyConvertLegacyFile(urlText: urlText, kind: kind) {
            replacement["assetHash"] = converted.hash
            replacement["fileExtension"] = converted.fileExtension
            if let altText = legacy["altText"] as? String {
                replacement["altText"] = altText
            }
        } else {
            let missingSeed = Data("missing-legacy-media:\(idText)".utf8)
            replacement["assetHash"] = Self.sha256Hex(missingSeed)
            replacement["fileExtension"] = MediaValidation.defaultExtension(for: kind)
            replacement["altText"] =
                "Media unavailable after a secure upgrade. Re-import this file to restore it."
        }
        return replacement
    }

    private func securelyConvertLegacyFile(
        urlText: String,
        kind: MediaKind
    ) throws -> MediaAssetDescriptor? {
        guard let sourceURL = URL(string: urlText), sourceURL.isFileURL else { return nil }
        let trustedDirectory = databaseURL.deletingLastPathComponent()
            .appendingPathComponent("media", isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let source = sourceURL.standardizedFileURL.resolvingSymlinksInPath()
        guard source.deletingLastPathComponent() == trustedDirectory else {
            return nil
        }
        let data = try readLegacyMedia(
            named: source.lastPathComponent,
            in: trustedDirectory,
            kind: kind,
            maximumBytes: MediaValidation.maxBytes(for: kind)
        )
        let claimedExtension = source.pathExtension.lowercased().isEmpty
            ? MediaValidation.defaultExtension(for: kind)
            : source.pathExtension.lowercased()
        guard let fileExtension = try? MediaValidation.validatedExtension(
            data: data,
            kind: kind,
            fileExtension: claimedExtension
        ) else {
            return nil
        }

        let hash = Self.sha256Hex(data)
        let destination = trustedDirectory.appendingPathComponent("\(hash).\(fileExtension)")
        guard destination.deletingLastPathComponent() == trustedDirectory else { return nil }
        if !FileManager.default.fileExists(atPath: destination.path) {
            try data.write(to: destination, options: .atomic)
        }
        let descriptor = MediaAssetDescriptor(
            hash: hash,
            kind: kind,
            byteSize: data.count,
            fileExtension: fileExtension
        )
        try registerMediaAsset(descriptor, createdAt: .now)
        return descriptor
    }

    private func readLegacyMedia(
        named filename: String,
        in directory: URL,
        kind: MediaKind,
        maximumBytes: Int
    ) throws -> Data {
        let directoryFD = directory.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        }
        guard directoryFD >= 0 else { throw MediaError.readFailed }
        defer { Darwin.close(directoryFD) }
        let fileFD = filename.withCString {
            Darwin.openat(directoryFD, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fileFD >= 0 else { throw MediaError.readFailed }
        var status = stat()
        guard fstat(fileFD, &status) == 0,
              (status.st_mode & S_IFMT) == S_IFREG,
              status.st_size >= 0,
              status.st_size <= maximumBytes
        else {
            Darwin.close(fileFD)
            throw MediaError.invalidPath
        }
        let handle = FileHandle(fileDescriptor: fileFD, closeOnDealloc: true)
        defer { try? handle.close() }
        var data = Data()
        while data.count <= maximumBytes {
            let remaining = maximumBytes - data.count + 1
            guard let chunk = try handle.read(upToCount: min(64 * 1024, remaining)),
                  !chunk.isEmpty
            else { return data }
            data.append(chunk)
        }
        throw MediaError.fileTooLarge(kind, maxBytes: maximumBytes)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func isValidSHA256Digest(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { character in
            ("0"..."9").contains(String(character))
                || ("a"..."f").contains(String(character))
        }
    }

    func decodeCard(from row: [String: Any?]) throws -> Card {
        guard
            let idText = row["id"] as? String,
            let id = UUID(uuidString: idText),
            let itemIDText = row["item_id"] as? String,
            let itemID = UUID(uuidString: itemIDText),
            let templateIDText = row["template_id"] as? String,
            let templateID = UUID(uuidString: templateIDText),
            let skillData = payload(row, "skill"),
            let memoryData = payload(row, "memory"),
            let suspendedValue = row["is_suspended"] as? Int64
        else {
            throw DatabaseError.decodingFailed
        }

        let skill = try decode(Skill.self, from: skillData)
        let memory = try decode(MemoryState.self, from: memoryData)
        let deckID = (row["deck_id"] as? String).flatMap(UUID.init(uuidString:))
        let clozeGroup = (row["cloze_group"] as? Int64).map(Int.init)
        let memoryModelVersion = row["memory_model_version"] as? String
        let memoryParameterSetID = (row["memory_parameter_set_id"] as? String)
            .flatMap(UUID.init(uuidString:))
        let schedulingHistoryOrigin = (row["scheduling_history_origin"] as? Double)
            .map(Date.init(timeIntervalSince1970:))

        return Card(
            id: id,
            itemID: itemID,
            templateID: templateID,
            skill: skill,
            memory: memory,
            memoryModelVersion: memoryModelVersion,
            memoryParameterSetID: memoryParameterSetID,
            schedulingHistoryOrigin: schedulingHistoryOrigin,
            isSuspended: suspendedValue != 0,
            deckID: deckID,
            occlusionGroup: (row["occlusion_group"] as? Int64).map(Int.init),
            clozeGroup: clozeGroup,
            rowSelections: try payload(row, "row_selections").map { try decode([CardRowSelection].self, from: $0) } ?? []
        )
    }

    private func decodeSchedulerPreset(from row: [String: Any?]) -> SchedulerPreset? {
        guard let idText = row["id"] as? String,
              let id = UUID(uuidString: idText),
              let name = row["name"] as? String,
              let desiredRetention = row["desired_retention"] as? Double,
              let maximumIntervalDays = row["maximum_interval_days"] as? Int64,
              let automatic = row["automatic_optimization_enabled"] as? Int64,
              let createdAt = row["created_at"] as? Double,
              let updatedAt = row["updated_at"] as? Double else { return nil }
        return SchedulerPreset(
            id: id,
            name: name,
            desiredRetention: desiredRetention,
            maximumIntervalDays: Int(maximumIntervalDays),
            automaticOptimizationEnabled: automatic != 0,
            activeParameterSetID: (row["active_parameter_set_id"] as? String)
                .flatMap(UUID.init(uuidString:)),
            createdAt: Date(timeIntervalSince1970: createdAt),
            updatedAt: Date(timeIntervalSince1970: updatedAt)
        )
    }

    private func decodeSchedulerCohort(from row: [String: Any?]) -> SchedulerCohort? {
        guard let idText = row["id"] as? String,
              let id = UUID(uuidString: idText),
              let kindText = row["kind"] as? String,
              let kind = SchedulerCohortKind(rawValue: kindText),
              let signature = row["canonical_signature"] as? String,
              let dirty = row["is_dirty"] as? Int64,
              let revision = row["dirty_revision"] as? Int64,
              let createdAt = row["created_at"] as? Double,
              let updatedAt = row["updated_at"] as? Double
        else { return nil }
        return SchedulerCohort(
            id: id,
            kind: kind,
            canonicalSignature: signature,
            parentCohortID: (row["parent_cohort_id"] as? String)
                .flatMap(UUID.init(uuidString:)),
            activeParameterSetID: (row["active_parameter_set_id"] as? String)
                .flatMap(UUID.init(uuidString:)),
            isDirty: dirty != 0,
            dirtyRevision: Int(revision),
            lastAttemptAt: (row["last_attempt_at"] as? Double)
                .map(Date.init(timeIntervalSince1970:)),
            lastMaintenanceAt: (row["last_maintenance_at"] as? Double)
                .map(Date.init(timeIntervalSince1970:)),
            createdAt: Date(timeIntervalSince1970: createdAt),
            updatedAt: Date(timeIntervalSince1970: updatedAt)
        )
    }

    private func decodeSchedulerCardHistory(
        from row: [String: Any?]
    ) -> SchedulerCardHistory? {
        guard let cardText = row["card_id"] as? String,
              let cardID = UUID(uuidString: cardText),
              let cohortText = row["cohort_id"] as? String,
              let cohortID = UUID(uuidString: cohortText),
              let typeText = row["item_type_id_at_assignment"] as? String,
              let itemTypeID = UUID(uuidString: typeText),
              let templateText = row["template_id_at_assignment"] as? String,
              let templateID = UUID(uuidString: templateText),
              let updatedAt = row["updated_at"] as? Double
        else { return nil }
        return SchedulerCardHistory(
            cardID: cardID,
            cohortID: cohortID,
            itemTypeIDAtAssignment: itemTypeID,
            templateIDAtAssignment: templateID,
            historyOrigin: (row["history_origin"] as? Double)
                .map(Date.init(timeIntervalSince1970:)),
            updatedAt: Date(timeIntervalSince1970: updatedAt)
        )
    }

    private func decodeFSRSParameterSet(from row: [String: Any?]) throws -> FSRSParameterSet {
        guard let idText = row["id"] as? String,
              let id = UUID(uuidString: idText),
              let weightsData = payload(row, "weights"),
              let modelVersion = row["model_version"] as? String,
              let upstreamCommit = row["upstream_commit"] as? String,
              let sourceChecksum = row["source_checksum"] as? String,
              let scope = row["scope"] as? String,
              let sourceText = row["source"] as? String,
              let source = FSRSParameterSource(rawValue: sourceText),
              let metricsData = payload(row, "metrics"),
              let createdAt = row["created_at"] as? Double else {
            throw DatabaseError.decodingFailed
        }
        return FSRSParameterSet(
            id: id,
            weights: try decode([Double].self, from: weightsData),
            modelVersion: modelVersion,
            upstreamCommit: upstreamCommit,
            sourceChecksum: sourceChecksum,
            fixtureChecksum: row["fixture_checksum"] as? String,
            scope: scope,
            cohortID: (row["cohort_id"] as? String).flatMap(UUID.init(uuidString:)),
            source: source,
            inputFingerprint: row["input_fingerprint"] as? String,
            trainingCutoff: (row["training_cutoff"] as? Double)
                .map(Date.init(timeIntervalSince1970:)),
            metrics: try decode([String: Double].self, from: metricsData),
            previousParameterSetID: (row["previous_parameter_set_id"] as? String)
                .flatMap(UUID.init(uuidString:)),
            createdAt: Date(timeIntervalSince1970: createdAt)
        )
    }

    private func decodeFSRSOptimizationRun(
        from row: [String: Any?]
    ) throws -> FSRSOptimizationRun {
        guard let idText = row["id"] as? String, let id = UUID(uuidString: idText),
              let presetText = row["preset_id"] as? String,
              let presetID = UUID(uuidString: presetText),
              let startedAt = row["started_at"] as? Double,
              let completedAt = row["completed_at"] as? Double,
              let trainingCutoff = row["training_cutoff"] as? Double,
              let fingerprint = row["input_fingerprint"] as? String,
              let eligible = row["eligible_target_count"] as? Int64,
              let cards = row["distinct_card_count"] as? Int64,
              let failures = row["failure_count"] as? Int64,
              let days = row["study_day_count"] as? Int64,
              let excludedData = payload(row, "excluded_counts"),
              let folds = row["fold_count"] as? Int64,
              let metricsData = payload(row, "metrics"),
              let decisionText = row["decision"] as? String,
              let decision = FSRSOptimizationDecision(rawValue: decisionText) else {
            throw DatabaseError.decodingFailed
        }
        return FSRSOptimizationRun(
            id: id,
            presetID: presetID,
            cohortID: (row["cohort_id"] as? String).flatMap(UUID.init(uuidString:)),
            startedAt: Date(timeIntervalSince1970: startedAt),
            completedAt: Date(timeIntervalSince1970: completedAt),
            trainingCutoff: Date(timeIntervalSince1970: trainingCutoff),
            inputFingerprint: fingerprint,
            eligibleTargetCount: Int(eligible),
            distinctCardCount: Int(cards),
            failureCount: Int(failures),
            studyDayCount: Int(days),
            excludedCounts: try decode([String: Int].self, from: excludedData),
            foldCount: Int(folds),
            metrics: try decode([String: Double].self, from: metricsData),
            decision: decision,
            reason: row["reason"] as? String,
            candidateParameterSetID: (row["candidate_parameter_set_id"] as? String)
                .flatMap(UUID.init(uuidString:))
        )
    }

    private func decodePersistedItem(from row: [String: Any?]) throws -> PersistedItem {
        guard
            let idText = row["id"] as? String,
            let id = UUID(uuidString: idText),
            let itemTypeText = row["item_type_id"] as? String,
            let itemTypeID = UUID(uuidString: itemTypeText),
            let fieldsData = payload(row, "fields"),
            let tagsData = payload(row, "tags"),
            let createdAt = row["created_at"] as? Double,
            let updatedAt = row["updated_at"] as? Double
        else {
            throw DatabaseError.decodingFailed
        }

        let fields = try decode([FieldValue].self, from: fieldsData)
        let tags = try decode([String].self, from: tagsData)
        let deckID = (row["deck_id"] as? String).flatMap(UUID.init(uuidString:))
        let source = try payload(row, "source").map { try decode(ItemSource.self, from: $0) }

        return PersistedItem(
            item: Item(
                id: id,
                itemTypeID: itemTypeID,
                fields: fields,
                tags: tags,
                deckID: deckID,
                source: source
            ),
            createdAt: Date(timeIntervalSince1970: createdAt),
            updatedAt: Date(timeIntervalSince1970: updatedAt)
        )
    }

    private func schemaVersion() throws -> Int {
        do {
            guard try tableExists("schema_version") else { return 0 }
            let rows = try query("SELECT version FROM schema_version LIMIT 1;")
            guard let version = rows.first?["version"] as? Int64 else {
                throw DatabaseError.schemaVersionReadFailed
            }
            return Int(version)
        } catch {
            throw DatabaseError.schemaVersionReadFailed
        }
    }

    func updateItemDeckSync(itemID: UUID, deckID: UUID?) throws {
        try inTransaction {
            try updateItemDeck(itemID: itemID, deckID: deckID)
            try updateCardsDeck(itemID: itemID, deckID: deckID)
        }
    }

    func moveItems(_ selection: [ItemMoveSelection], to deckID: UUID?) throws -> Int {
        guard Set(selection.map(\.itemID)).count == selection.count else {
            throw DatabaseError.invalidItem("An item may be selected only once.")
        }
        return try inTransaction(recordNativeCommand: true, affectedCount: selection.count) {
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
            for selected in selection {
                try updateItemDeck(itemID: selected.itemID, deckID: deckID)
                try updateCardsDeck(itemID: selected.itemID, deckID: deckID)
            }
            return selection.count
        }
    }

    func deleteAllUnassignedItems(deletedAt: Date) throws -> Int {
        try inTransaction(recordNativeCommand: true) {
            let items = try fetchUnassignedItems()
            var deleted = 0
            for entry in items {
                if try deleteItemWithMediaWithoutTransaction(id: entry.item.id, deletedAt: deletedAt) {
                    deleted += 1
                }
            }
            return deleted
        }
    }

    func deleteDeckRecursively(descendantIDs: Set<UUID>) throws {
        try inTransaction(recordNativeCommand: true) {
            for deckID in descendantIDs {
                let items = try fetchItems(deckID: deckID)
                for entry in items {
                    _ = try deleteItemWithMediaWithoutTransaction(id: entry.item.id, deletedAt: .now)
                }
            }
            for deckID in try deckDeletionOrder(ids: descendantIDs) {
                try deleteDeck(id: deckID)
            }
            try reconcileOrphanedIncludedItemTypes()
        }
    }

    func applyDeckDeletion(
        rootID: UUID,
        descendantIDs: Set<UUID>,
        parentID: UUID?,
        policy: DeckDeletionPolicy,
        deletedAt: Date
    ) throws {
        try inTransaction(recordNativeCommand: true) {
            guard try fetchDeck(id: rootID) != nil else {
                throw DatabaseError.deckNotFound(rootID)
            }
            switch policy {
            case .rejectIfNonempty:
                guard descendantIDs == [rootID], try fetchItems(deckID: rootID).isEmpty else {
                    throw DatabaseError.resourceInUse(
                        "The deck has child decks or assigned items."
                    )
                }

            case .unassignItems, .moveItemsToParent:
                let destination = policy == .moveItemsToParent ? parentID : nil
                for deckID in descendantIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
                    for entry in try fetchItems(deckID: deckID) {
                        try updateItemDeck(itemID: entry.item.id, deckID: destination)
                        try updateCardsDeck(itemID: entry.item.id, deckID: destination)
                        try execute(
                            "UPDATE item_browse_rows SET deck_id = ? WHERE item_id = ?;",
                            bindings: [
                                destination.map { .text($0.uuidString) } ?? .null,
                                .text(entry.item.id.uuidString),
                            ]
                        )
                    }
                }

            case .deleteSubtreeAndItems:
                for deckID in descendantIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
                    for entry in try fetchItems(deckID: deckID) {
                        _ = try deleteItemWithMediaWithoutTransaction(
                            id: entry.item.id,
                            deletedAt: deletedAt
                        )
                    }
                }
            }

            for deckID in try deckDeletionOrder(ids: descendantIDs) {
                try deleteDeck(id: deckID)
            }
            try reconcileOrphanedIncludedItemTypes()
        }
    }

    func resetDeckProgress(deckIDs: Set<UUID>, now: Date) throws -> Int {
        guard !deckIDs.isEmpty else { return 0 }

        let orderedDeckIDs = deckIDs.sorted { $0.uuidString < $1.uuidString }
        let placeholders = Array(repeating: "?", count: orderedDeckIDs.count)
            .joined(separator: ", ")
        let deckBindings = orderedDeckIDs.map { Binding.text($0.uuidString) }
        let cardLogIDs = """
            SELECT review_logs.id
            FROM review_logs
            JOIN cards ON cards.id = review_logs.card_id
            WHERE cards.deck_id IN (\(placeholders))
            """

        return try inTransaction(recordNativeCommand: true) {
            let rows = try query(
                """
                SELECT cards.id
                FROM cards
                JOIN items ON items.id = cards.item_id
                WHERE cards.deck_id IN (\(placeholders))
                ORDER BY items.created_at ASC, items.rowid ASC, cards.rowid ASC;
                """,
                bindings: deckBindings
            )
            let orderedCardIDs = try rows.map { row -> UUID in
                guard let idText = row["id"] as? String,
                      let id = UUID(uuidString: idText)
                else { throw DatabaseError.decodingFailed }
                return id
            }

            // Introduction accounting resets, while immutable reviews remain
            // available as evidence before the new history origin.
            try execute(
                "DELETE FROM new_card_introductions WHERE review_log_id IN (\(cardLogIDs));",
                bindings: deckBindings
            )

            // Cards created in one import often share a timestamp. Give each a
            // tiny, already-due offset in insertion order so a reset restores
            // authored order instead of falling back to random UUID order.
            let updateStatement = try prepareStatement(
                """
                UPDATE cards
                SET memory = ?, due_at = ?, phase = ?, lapses = ?,
                    scheduling_history_origin = ?
                WHERE id = ?;
                """
            )
            defer { sqlite3_finalize(updateStatement) }
            for (index, cardID) in orderedCardIDs.enumerated() {
                let millisecondsBeforeReset = orderedCardIDs.count - index
                let due = now.addingTimeInterval(-Double(millisecondsBeforeReset) / 1_000)
                let memory = MemoryState.new(due: due)
                try executePrepared(
                    updateStatement,
                    bindings: [
                        .blob(try encode(memory)),
                        .double(memory.due.timeIntervalSince1970),
                        .text(memory.phase.rawValue),
                        .int(Int64(memory.lapses)),
                        .double(now.timeIntervalSince1970),
                        .text(cardID.uuidString),
                    ]
                )
            }
            try execute(
                """
                DELETE FROM card_attention_acknowledgements
                WHERE card_id IN (
                    SELECT id FROM cards WHERE deck_id IN (\(placeholders))
                );
                """,
                bindings: deckBindings
            )
            try execute(
                """
                UPDATE scheduler_card_history
                SET history_origin = ?, updated_at = ?
                WHERE card_id IN (
                    SELECT id FROM cards WHERE deck_id IN (\(placeholders))
                );
                """,
                bindings: [
                    .double(now.timeIntervalSince1970),
                    .double(now.timeIntervalSince1970),
                ] + deckBindings
            )
            try execute(
                """
                UPDATE scheduler_cohorts
                SET is_dirty = 1, dirty_revision = dirty_revision + 1, updated_at = ?
                WHERE id = ? OR id IN (
                    SELECT cohort_id FROM scheduler_card_history
                    WHERE card_id IN (
                        SELECT id FROM cards WHERE deck_id IN (\(placeholders))
                    )
                );
                """,
                bindings: [
                    .double(now.timeIntervalSince1970),
                    .text(SchedulerPersistenceConstants.globalCohortID.uuidString),
                ] + deckBindings
            )

            return orderedCardIDs.count
        }
    }

    private func reconcileOrphanedIncludedItemTypes() throws {
        let rows = try query(
            """
            SELECT item_types.id AS id, COUNT(items.id) AS item_count
            FROM item_types
            LEFT JOIN items ON items.item_type_id = item_types.id
            WHERE NOT EXISTS (
                SELECT 1 FROM library_item_types
                WHERE library_item_types.item_type_id = item_types.id
            )
            AND NOT EXISTS (
                SELECT 1 FROM deck_included_item_types
                WHERE deck_included_item_types.item_type_id = item_types.id
            )
            GROUP BY item_types.id;
            """
        )
        for row in rows {
            guard let idText = row["id"] as? String,
                  let id = UUID(uuidString: idText),
                  let itemCount = row["item_count"] as? Int64
            else { continue }
            if itemCount > 0 {
                try markItemTypeAsLibrary(id)
            } else {
                try deleteItemType(id: id)
            }
        }
    }

    private func deckDeletionOrder(ids: Set<UUID>) throws -> [UUID] {
        var depth: [UUID: Int] = [:]
        for id in ids {
            depth[id] = try deckDepth(id: id, within: ids)
        }
        return ids.sorted { depth[$0, default: 0] > depth[$1, default: 0] }
    }

    private func deckDepth(id: UUID, within ids: Set<UUID>) throws -> Int {
        guard let deck = try fetchDeck(id: id) else { return 0 }
        guard let parentID = deck.parentID, ids.contains(parentID) else { return 0 }
        return 1 + (try deckDepth(id: parentID, within: ids))
    }

    private func backfillBrowseProjection() throws {
        try execute("DELETE FROM item_browse_rows;")
        if try tableExists("item_search_index") { try execute("DELETE FROM item_search_index;") }
        let itemTypes = try fetchItemTypesWithCorruption().itemTypes
        let itemTypesByID = Dictionary(uniqueKeysWithValues: itemTypes.map { ($0.id, $0) })
        // Libraries old enough to predate the card scheduling columns still get
        // browsable rows. The aggregates stay at their defaults until the cards
        // themselves are rewritten, which beats failing the whole upgrade.
        let includeCardAggregates = try cardsSupportScheduleAggregates()
        for entry in try fetchItems() {
            guard let itemType = itemTypesByID[entry.item.itemTypeID] else { continue }
            try upsertBrowseProjection(
                entry.item,
                itemType: itemType,
                createdAt: entry.createdAt,
                includeCardAggregates: includeCardAggregates
            )
        }
    }

    private func cardsSupportScheduleAggregates() throws -> Bool {
        guard try tableExists("cards") else { return false }
        for column in ["item_id", "due_at", "phase", "lapses", "is_suspended"] {
            guard try columnExists(column, in: "cards") else { return false }
        }
        return true
    }

    private func refreshBrowseProjection(itemTypeID: UUID) throws {
        guard let itemType = try fetchValidatedItemType(id: itemTypeID) else {
            try execute(
                "DELETE FROM item_browse_rows WHERE item_type_id = ?;",
                bindings: [.text(itemTypeID.uuidString)]
            )
            try deleteItemSearchIndex(itemTypeID: itemTypeID)
            return
        }
        for entry in try fetchItems(itemTypeID: itemTypeID) {
            try upsertBrowseProjection(
                entry.item,
                itemType: itemType,
                createdAt: entry.createdAt
            )
        }
    }

    private func upsertBrowseProjection(
        _ item: Item,
        itemType: ItemType,
        createdAt: Date,
        includeCardAggregates: Bool = true
    ) throws {
        try upsertItemSearchIndex(item, itemType: itemType)
        guard includeCardAggregates else {
            try upsertBrowseProjectionWithoutCards(
                item,
                itemType: itemType,
                createdAt: createdAt
            )
            return
        }
        try execute(
            """
            INSERT INTO item_browse_rows (
                item_id, item_type_id, item_type_name, title, subtitle,
                deck_id, created_at, card_count, due_at, phase, lapses
            )
            SELECT ?, ?, ?, ?, ?, ?, ?,
                   COUNT(cards.id),
                   (
                       SELECT due_at FROM cards AS due_card
                       WHERE due_card.item_id = ?
                         AND due_card.is_suspended = 0
                       ORDER BY due_at ASC, id ASC LIMIT 1
                   ),
                   (
                       SELECT phase FROM cards AS phase_card
                       WHERE phase_card.item_id = ?
                         AND phase_card.is_suspended = 0
                       ORDER BY due_at ASC, id ASC LIMIT 1
                   ),
                   COALESCE(MAX(CASE WHEN cards.is_suspended = 0 THEN cards.lapses END), 0)
            FROM cards
            WHERE cards.item_id = ?
            ON CONFLICT(item_id) DO UPDATE SET
                item_type_id = excluded.item_type_id,
                item_type_name = excluded.item_type_name,
                title = excluded.title,
                subtitle = excluded.subtitle,
                deck_id = excluded.deck_id,
                created_at = excluded.created_at,
                card_count = excluded.card_count,
                due_at = excluded.due_at,
                phase = excluded.phase,
                lapses = excluded.lapses;
            """,
            bindings: [
                .text(item.id.uuidString),
                .text(itemType.id.uuidString),
                .text(itemType.name),
                .text(ItemDisplay.title(for: item, in: itemType)),
                .text(ItemDisplay.subtitle(for: item, in: itemType)),
                item.deckID.map { .text($0.uuidString) } ?? .null,
                .double(createdAt.timeIntervalSince1970),
                .text(item.id.uuidString),
                .text(item.id.uuidString),
                .text(item.id.uuidString),
            ]
        )
    }

    /// Writes the display half of a projected row for libraries whose `cards`
    /// table has not reached the scheduling columns yet.
    private func upsertBrowseProjectionWithoutCards(
        _ item: Item,
        itemType: ItemType,
        createdAt: Date
    ) throws {
        try execute(
            """
            INSERT INTO item_browse_rows (
                item_id, item_type_id, item_type_name, title, subtitle,
                deck_id, created_at, card_count, due_at, phase, lapses
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, 0, NULL, NULL, 0)
            ON CONFLICT(item_id) DO UPDATE SET
                item_type_id = excluded.item_type_id,
                item_type_name = excluded.item_type_name,
                title = excluded.title,
                subtitle = excluded.subtitle,
                deck_id = excluded.deck_id,
                created_at = excluded.created_at;
            """,
            bindings: [
                .text(item.id.uuidString),
                .text(itemType.id.uuidString),
                .text(itemType.name),
                .text(ItemDisplay.title(for: item, in: itemType)),
                .text(ItemDisplay.subtitle(for: item, in: itemType)),
                item.deckID.map { .text($0.uuidString) } ?? .null,
                .double(createdAt.timeIntervalSince1970),
            ]
        )
    }

    func fetchSynchronizedReviewRecord(id: UUID) throws -> SynchronizedReviewRecord? {
        let rows = try query(
            """
            SELECT log, memory_before, sequence, introductions.deck_id, introductions.study_day
            FROM review_logs
            LEFT JOIN new_card_introductions AS introductions
                ON introductions.review_log_id = review_logs.id
            WHERE review_logs.id = ? LIMIT 1;
            """,
            bindings: [.text(id.uuidString)]
        )
        guard let row = rows.first,
              let logData = payload(row, "log"),
              let memoryData = payload(row, "memory_before"),
              let sequence = row["sequence"] as? Int64 else { return nil }
        return SynchronizedReviewRecord(
            log: try decode(ReviewLog.self, from: logData).withSequence(sequence),
            memoryBefore: try decode(MemoryState.self, from: memoryData),
            introductionContext: .init(
                deckID: (row["deck_id"] as? String).flatMap(UUID.init(uuidString:)),
                studyDay: row["study_day"] as? String
            )
        )
    }

    func fetchReviewRevertRecord(id: UUID) throws -> ReviewRevertRecord? {
        let rows = try query(
            "SELECT review_log_id, reverted_at FROM review_reverts WHERE id = ? LIMIT 1;",
            bindings: [.text(id.uuidString)]
        )
        guard let row = rows.first,
              let logText = row["review_log_id"] as? String,
              let logID = UUID(uuidString: logText),
              let revertedAt = row["reverted_at"] as? Double else { return nil }
        return ReviewRevertRecord(
            id: id,
            reviewLogID: logID,
            revertedAt: Date(timeIntervalSince1970: revertedAt)
        )
    }

    func fetchItemTypeMembershipRecord(id: String) throws -> ItemTypeMembershipRecord? {
        let parts = id.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        switch parts.first {
        case "scope" where parts.count == 2:
            guard let id = UUID(uuidString: parts[1]) else { return nil }
            return try fetchTypeSettings().first { $0.itemTypeID == id }.map(ItemTypeMembershipRecord.typeSettings)
        case "configuration" where parts.count == 2:
            guard let id = UUID(uuidString: parts[1]) else { return nil }
            return try fetchDeckTypeSettings().first { $0.deckID == id }.map(ItemTypeMembershipRecord.deckSettings)
        case "library" where parts.count == 2:
            guard let typeID = UUID(uuidString: parts[1]) else { return nil }
            let found = try query(
                "SELECT 1 AS found FROM library_item_types WHERE item_type_id = ? LIMIT 1;",
                bindings: [.text(typeID.uuidString)]
            )
            return found.isEmpty ? nil : .library(itemTypeID: typeID)
        case "included" where parts.count == 3:
            guard let rootID = UUID(uuidString: parts[1]), let typeID = UUID(uuidString: parts[2]) else { return nil }
            let rows = try query(
                "SELECT ordinal FROM deck_included_item_types WHERE root_deck_id = ? AND item_type_id = ? LIMIT 1;",
                bindings: [.text(rootID.uuidString), .text(typeID.uuidString)]
            )
            guard let ordinal = rows.first?["ordinal"] as? Int64 else { return nil }
            return .included(rootDeckID: rootID, itemTypeID: typeID, ordinal: Int(ordinal))
        case "policy" where parts.count == 3:
            guard let deckID = UUID(uuidString: parts[1]), let typeID = UUID(uuidString: parts[2]) else { return nil }
            let rows = try query(
                "SELECT ordinal, is_default FROM deck_item_type_policy_entries WHERE deck_id = ? AND item_type_id = ? LIMIT 1;",
                bindings: [.text(deckID.uuidString), .text(typeID.uuidString)]
            )
            guard let row = rows.first,
                  let ordinal = row["ordinal"] as? Int64,
                  let isDefault = row["is_default"] as? Int64 else { return nil }
            return .policy(deckID: deckID, itemTypeID: typeID, ordinal: Int(ordinal), isDefault: isDefault != 0)
        default:
            return nil
        }
    }

    func fetchSchedulingSettingsRecord(id: String) throws -> SchedulingSettingsRecord? {
        if id == "rollover" {
            guard let value = try metadataValue(forKey: ItemStore.studyDayRolloverMetadataKeyForSync),
                  let minutes = Int(value) else { return nil }
            return .studyDayRollover(minutes: minutes)
        }
        guard id.hasPrefix("profile:") else { return nil }
        let profileID = String(id.dropFirst("profile:".count))
        let rows = try query(
            "SELECT parameters, optimized_at, sample_count, log_loss FROM scheduler_params WHERE profile_id = ? LIMIT 1;",
            bindings: [.text(profileID)]
        )
        guard let row = rows.first,
              let data = payload(row, "parameters"),
              let optimizedAt = row["optimized_at"] as? Double,
              let sampleCount = row["sample_count"] as? Int64,
              let logLoss = row["log_loss"] as? Double else { return nil }
        return .scheduler(
            profileID: profileID,
            parameters: try decode(FSRSScheduler.Parameters.self, from: data),
            optimizedAt: Date(timeIntervalSince1970: optimizedAt),
            sampleCount: Int(sampleCount),
            logLoss: logLoss
        )
    }

    func fetchPortableItemTypeMappingRecord(id: String) throws -> PortableItemTypeMappingRecord? {
        let parts = id.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
              let libraryID = UUID(uuidString: parts[0]),
              let typeID = UUID(uuidString: parts[1]) else { return nil }
        let rows = try query(
            "SELECT local_type_id FROM portable_item_type_mappings WHERE origin_library_id = ? AND origin_type_id = ? AND schema_digest = ? LIMIT 1;",
            bindings: [.text(libraryID.uuidString), .text(typeID.uuidString), .text(parts[2])]
        )
        guard let localText = rows.first?["local_type_id"] as? String,
              let localID = UUID(uuidString: localText) else { return nil }
        return PortableItemTypeMappingRecord(
            originLibraryID: libraryID,
            originTypeID: typeID,
            schemaDigest: parts[2],
            localTypeID: localID
        )
    }

    func applySynchronizedBatch(_ mutations: [SynchronizedLibraryMutation], expectedChangeCursor: Int64? = nil) throws -> Int64? {
        try inTransaction {
            if let expectedChangeCursor, try currentChangeCursor() != expectedChangeCursor {
                throw SynchronizedSnapshotChanged()
            }
            // CloudKit records arrive in arbitrary order, and journal updates
            // can put a parent after its child. Validate references against the
            // complete atomic batch rather than each intermediate statement.
            try execute("PRAGMA defer_foreign_keys = ON;")
            let scopeRecords = mutations.filter { if case .itemTypeMembership(.deckSettings(_)) = $0 { return true }; return false }
            let otherRecords = mutations.filter { if case .itemTypeMembership(.deckSettings(_)) = $0 { return false }; return true }
            for mutation in otherRecords + scopeRecords {
                switch mutation {
                case let .deck(deck):
                    try execute(
                        """
                        INSERT INTO decks (id, name, parent_id, new_cards_per_day, include_in_all_decks_study)
                        VALUES (?, ?, ?, ?, ?)
                        ON CONFLICT(id) DO UPDATE SET name = excluded.name, parent_id = excluded.parent_id,
                            new_cards_per_day = excluded.new_cards_per_day,
                            include_in_all_decks_study = excluded.include_in_all_decks_study;
                        """,
                        bindings: [
                            .text(deck.id.uuidString), .text(deck.name),
                            deck.parentID.map { .text($0.uuidString) } ?? .null,
                            deck.newCardsPerDay.map { .int(Int64($0)) } ?? .null,
                            .int(deck.includeInAllDecksStudy ? 1 : 0),
                        ]
                    )
                case let .itemType(type):
                    try updateItemType(type)
                case let .item(item, createdAt, updatedAt):
                    guard let itemType = try fetchValidatedItemType(id: item.itemTypeID) else {
                        throw DatabaseError.itemTypeNotFound(item.itemTypeID)
                    }
                    try validateSynchronizedItem(item, against: itemType)
                    try execute(
                        """
                        INSERT INTO items (id, item_type_id, fields, tags, deck_id, created_at, updated_at, source)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(id) DO UPDATE SET item_type_id = excluded.item_type_id,
                            fields = excluded.fields, tags = excluded.tags, deck_id = excluded.deck_id,
                            updated_at = excluded.updated_at, source = excluded.source;
                        """,
                        bindings: [.text(item.id.uuidString), .text(item.itemTypeID.uuidString), .blob(try encode(item.fields)), .blob(try encode(item.tags)), item.deckID.map { .text($0.uuidString) } ?? .null, .double(createdAt.timeIntervalSince1970), .double(updatedAt.timeIntervalSince1970), try encodedSource(item.source)]
                    )
                    try updateCardsDeck(itemID: item.id, deckID: item.deckID)
                    try upsertBrowseProjection(item, itemType: itemType, createdAt: createdAt)
                case let .card(card):
                    try upsertSynchronizedCard(card)
                case let .review(record):
                    if try fetchReviewLog(id: record.log.id) == nil {
                        try insertReviewLog(record.log, memoryBefore: record.memoryBefore)
                    }
                case let .reviewRevert(record):
                    try execute(
                        "INSERT OR IGNORE INTO review_reverts (id, review_log_id, reverted_at) VALUES (?, ?, ?);",
                        bindings: [.text(record.id.uuidString), .text(record.reviewLogID.uuidString), .double(record.revertedAt.timeIntervalSince1970)]
                    )
                case let .itemTypeMembership(record):
                    switch record {
                    case let .typeSettings(value): try saveTypeSettings(value)
                    case let .deckSettings(value): try saveDeckTypeSettings(value)
                    case let .library(itemTypeID):
                        try execute("INSERT OR IGNORE INTO library_item_types (item_type_id) VALUES (?);", bindings: [.text(itemTypeID.uuidString)])
                    case let .included(rootDeckID, itemTypeID, ordinal):
                        try execute(
                            "INSERT INTO deck_included_item_types (root_deck_id, item_type_id, ordinal) VALUES (?, ?, ?) ON CONFLICT(root_deck_id, item_type_id) DO UPDATE SET ordinal = excluded.ordinal;",
                            bindings: [.text(rootDeckID.uuidString), .text(itemTypeID.uuidString), .int(Int64(ordinal))]
                        )
                    case let .policy(deckID, itemTypeID, ordinal, isDefault):
                        if isDefault { try execute("UPDATE deck_item_type_policy_entries SET is_default = 0 WHERE deck_id = ?;", bindings: [.text(deckID.uuidString)]) }
                        try execute(
                            "INSERT INTO deck_item_type_policy_entries (deck_id, item_type_id, ordinal, is_default) VALUES (?, ?, ?, ?) ON CONFLICT(deck_id, item_type_id) DO UPDATE SET ordinal = excluded.ordinal, is_default = excluded.is_default;",
                            bindings: [.text(deckID.uuidString), .text(itemTypeID.uuidString), .int(Int64(ordinal)), .int(isDefault ? 1 : 0)]
                        )
                    }
                case let .schedulingSettings(record):
                    switch record {
                    case let .studyDayRollover(minutes):
                        guard StudyDay.validRolloverMinutes.contains(minutes) else { throw DatabaseError.invalidDeck("Study day rollover must be a valid local time.") }
                        try setMetadataValue(String(minutes), forKey: ItemStore.studyDayRolloverMetadataKeyForSync)
                    case let .scheduler(profileID, parameters, optimizedAt, sampleCount, logLoss):
                        try execute(
                            """
                            INSERT OR REPLACE INTO quarantined_scheduler_params (
                                profile_id, parameters, optimized_at, sample_count,
                                log_loss, archived_at, reason
                            ) VALUES (?, ?, ?, ?, ?, ?, ?);
                            """,
                            bindings: [
                                .text(profileID), .blob(try encode(parameters)),
                                .double(optimizedAt.timeIntervalSince1970),
                                .int(Int64(sampleCount)), .double(logLoss),
                                .double(Date.now.timeIntervalSince1970),
                                .text("Ignored legacy scheduler parameters received from sync"),
                            ]
                        )
                    }
                case let .portableTypeMapping(record):
                    try persistPortableItemTypeMapping(originLibraryID: record.originLibraryID, originTypeID: record.originTypeID, schemaDigest: record.schemaDigest, localTypeID: record.localTypeID)
                case let .course(record):
                    try applySynchronizedCourse(record)
                case let .lessonProgress(record):
                    try applySynchronizedLessonProgress(record)
                case let .tombstone(kind, id):
                    try applySynchronizedTombstone(kind: kind, id: id)
                }
            }
            if expectedChangeCursor == nil || mutations.contains(where: { mutation in
                switch mutation {
                case .item, .tombstone(.item, _), .tombstone(.card, _): true
                default: false
                }
            }) { try reconcileMediaReferenceCounts() }
            var schedulingCardIDs = Set<UUID>()
            for mutation in mutations {
                switch mutation {
                case let .card(card): schedulingCardIDs.insert(card.id)
                case let .review(record):
                    schedulingCardIDs.insert(record.log.cardID)
                    try persistSynchronizedReviewIntroduction(record)
                case let .reviewRevert(record):
                    if let log = try fetchReviewLog(id: record.reviewLogID) {
                        schedulingCardIDs.insert(log.cardID)
                    }
                default: break
                }
            }
            // Apply the complete history union first. Record delivery order and
            // a stale mutable card must not undo a newer grade or its undo.
            for cardID in schedulingCardIDs {
                try reconcileReviewedCardScheduling(cardID: cardID)
            }
            return expectedChangeCursor == nil ? nil : try currentChangeCursor()
        }
    }

    private func persistSynchronizedReviewIntroduction(_ record: SynchronizedReviewRecord) throws {
        let deckID: UUID
        let studyDay: String
        if let context = record.introductionContext {
            // An explicit empty context means no deck quota was consumed.
            guard let originalDeckID = context.deckID, let originalDay = context.studyDay else { return }
            deckID = originalDeckID
            studyDay = originalDay
        } else {
            // Old clients did not send quota context. Recover from the review's
            // pre-grade phase, current deck and shared rollover setting. Keep any
            // original entry already recorded locally instead of replacing it.
            guard record.memoryBefore.phase == .new,
                  let cardDeckID = try fetchCard(id: record.log.cardID)?.deckID else { return }
            deckID = cardDeckID
            let rollover = try metadataValue(forKey: ItemStore.studyDayRolloverMetadataKeyForSync)
                .flatMap(Int.init) ?? StudyDay.defaultRolloverMinutes
            studyDay = StudyDay.key(for: record.log.reviewedAt, rolloverMinutes: rollover)
        }
        // A deck can have been deleted after this historical review.
        guard try fetchDeck(id: deckID) != nil else { return }
        let conflict = record.introductionContext == nil
            ? "DO NOTHING"
            : "DO UPDATE SET deck_id = excluded.deck_id, study_day = excluded.study_day"
        try execute(
            """
            INSERT INTO new_card_introductions (review_log_id, deck_id, study_day)
            VALUES (?, ?, ?)
            ON CONFLICT(review_log_id) \(conflict);
            """,
            bindings: [.text(record.log.id.uuidString), .text(deckID.uuidString), .text(studyDay)]
        )
    }

    private func restoreMissingLegacyReviewIntroductions() throws {
        guard try tableExists("new_card_introductions"),
              try tableExists("review_logs"), try tableExists("cards"),
              try columnExists("log", in: "review_logs"),
              try columnExists("memory_before", in: "review_logs"),
              try columnExists("deck_id", in: "cards") else { return }
        let rows = try query(
            """
            SELECT review_logs.log, review_logs.memory_before
            FROM review_logs
            JOIN cards ON cards.id = review_logs.card_id
            LEFT JOIN new_card_introductions AS introductions
                ON introductions.review_log_id = review_logs.id
            WHERE introductions.review_log_id IS NULL AND cards.deck_id IS NOT NULL;
            """
        )
        for row in rows {
            guard let logData = payload(row, "log"), let memoryData = payload(row, "memory_before") else { continue }
            try persistSynchronizedReviewIntroduction(SynchronizedReviewRecord(
                log: decode(ReviewLog.self, from: logData),
                memoryBefore: decode(MemoryState.self, from: memoryData)
            ))
        }
    }

    private func applySynchronizedTombstone(kind: LibraryResourceKind, id: String) throws {
        switch kind {
        case .deck:
            guard let uuid = UUID(uuidString: id) else { return }
            try execute("UPDATE decks SET parent_id = NULL WHERE parent_id = ?;", bindings: [.text(uuid.uuidString)])
            try execute("UPDATE items SET deck_id = NULL WHERE deck_id = ?;", bindings: [.text(uuid.uuidString)])
            try execute("UPDATE cards SET deck_id = NULL WHERE deck_id = ?;", bindings: [.text(uuid.uuidString)])
            try deleteDeck(id: uuid)
        case .item:
            if let uuid = UUID(uuidString: id) { try deleteItem(id: uuid) }
        case .itemType:
            if let uuid = UUID(uuidString: id), try countItems(itemTypeID: uuid) == 0 { try deleteItemTypeWithoutTransaction(id: uuid) }
        case .card:
            if let uuid = UUID(uuidString: id) { try deleteCard(id: uuid) }
        case .reviewRevert:
            if let uuid = UUID(uuidString: id) { try execute("DELETE FROM review_reverts WHERE id = ?;", bindings: [.text(uuid.uuidString)]) }
        case .itemTypeMembership:
            let parts = id.split(separator: ":").map(String.init)
            if parts.count == 2, parts[0] == "scope" { try execute("DELETE FROM item_type_settings WHERE id = ?;", bindings: [.text(parts[1])]) }
            if parts.count == 2, parts[0] == "configuration" { try execute("DELETE FROM deck_item_type_settings WHERE id = ?;", bindings: [.text(parts[1])]) }
            if parts.count == 2, parts[0] == "library" { try execute("DELETE FROM library_item_types WHERE item_type_id = ?;", bindings: [.text(parts[1])]) }
            if parts.count == 3, parts[0] == "included" { try execute("DELETE FROM deck_included_item_types WHERE root_deck_id = ? AND item_type_id = ?;", bindings: [.text(parts[1]), .text(parts[2])]) }
            if parts.count == 3, parts[0] == "policy" { try execute("DELETE FROM deck_item_type_policy_entries WHERE deck_id = ? AND item_type_id = ?;", bindings: [.text(parts[1]), .text(parts[2])]) }
        case .schedulingSettings:
            if id == "rollover" { try execute("DELETE FROM app_metadata WHERE key = ?;", bindings: [.text(ItemStore.studyDayRolloverMetadataKeyForSync)]) }
            else if id.hasPrefix("profile:") { try execute("DELETE FROM scheduler_params WHERE profile_id = ?;", bindings: [.text(String(id.dropFirst("profile:".count)))]) }
        case .portableTypeMapping:
            let parts = id.split(separator: ":", maxSplits: 2).map(String.init)
            if parts.count == 3 { try execute("DELETE FROM portable_item_type_mappings WHERE origin_library_id = ? AND origin_type_id = ? AND schema_digest = ?;", bindings: [.text(parts[0]), .text(parts[1]), .text(parts[2])]) }
        case .course:
            if let uuid = UUID(uuidString: id) { try execute("DELETE FROM deck_courses WHERE deck_id = ?;", bindings: [.text(uuid.uuidString)]) }
        case .lessonProgress:
            if let uuid = UUID(uuidString: id) { try execute("DELETE FROM course_lesson_progress WHERE item_id = ?;", bindings: [.text(uuid.uuidString)]) }
        case .library, .review, .studyResponse, .media:
            break
        }
    }

    private func validateSynchronizedItem(_ item: Item, against itemType: ItemType) throws {
        try ItemStore.validateContent(item, against: itemType)
        if let deckID = item.deckID, try fetchDeck(id: deckID) == nil {
            throw DatabaseError.deckNotFound(deckID)
        }
    }

    func inTransaction<Result>(recordNativeCommand: Bool = false, affectedCount: Int? = nil, nativeResult: Data? = nil, _ body: () throws -> Result) throws -> Result {
        // Nested database helpers belong to their caller's atomic transaction.
        if let handle, sqlite3_get_autocommit(handle) == 0 { return try body() }
        try execute("BEGIN IMMEDIATE TRANSACTION;")
        do {
            let native = recordNativeCommand ? NativeCommandContext.current : nil
            if let native, let receipt = try nativeCommandReceipt(native) {
                throw NativeCommandAlreadyCommitted(receipt: receipt)
            }
            if changeTrackingReady {
                try execute(
                    """
                    INSERT OR REPLACE INTO api_transaction_context (
                        singleton, transaction_id, occurred_at, is_implicit
                    ) VALUES (1, ?, ?, 0);
                    """,
                    bindings: [
                        .text(UUID().uuidString.lowercased()),
                        .double(Date.now.timeIntervalSince1970),
                    ]
                )
            }
            let result = try body()
            if let native { try self.recordNativeCommand(native, count: affectedCount ?? (result as? Int), resultData: nativeResult) }
            if changeTrackingReady {
                try execute("DELETE FROM api_transaction_context WHERE singleton = 1;")
            }
            try execute("COMMIT;")
            return result
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    /// Keeps multi-statement query planning and consumption on one SQLite
    /// snapshot without making read-only transaction control look like a data
    /// revision to cache clients.
    func inReadTransaction<Result>(refreshRelations: Bool = true, _ body: () throws -> Result) throws -> Result {
        if refreshRelations { try refreshStudyRelationsIfNeeded() }
        if let handle, sqlite3_get_autocommit(handle) == 0 { return try body() }
        try executeTransactionControl("BEGIN DEFERRED TRANSACTION;")
        do {
            let result = try body()
            try executeTransactionControl("COMMIT;")
            return result
        } catch {
            try? executeTransactionControl("ROLLBACK;")
            throw error
        }
    }

    private func executeTransactionControl(_ sql: String) throws {
        guard let handle else {
            throw DatabaseError.executeFailed("Database is closed.")
        }
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw DatabaseError.executeFailed(errorMessage(from: handle))
        }
    }

    func execute(_ sql: String, bindings: [Binding] = []) throws {
        guard let handle else {
            throw DatabaseError.executeFailed("Database is closed.")
        }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
              let statement
        else {
            throw DatabaseError.executeFailed(errorMessage(from: handle))
        }
        defer { sqlite3_finalize(statement) }

        try bind(bindings, to: statement)

        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE || code == SQLITE_ROW else {
            throw DatabaseError.executeFailed(errorMessage(from: handle))
        }
        localRevision &+= 1
        publishCommittedChanges()
    }

    private func prepareStatement(_ sql: String) throws -> OpaquePointer {
        guard let handle else {
            throw DatabaseError.executeFailed("Database is closed.")
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
              let statement
        else {
            throw DatabaseError.executeFailed(errorMessage(from: handle))
        }
        return statement
    }

    private func executePrepared(
        _ statement: OpaquePointer,
        bindings: [Binding]
    ) throws {
        guard let handle else {
            throw DatabaseError.executeFailed("Database is closed.")
        }
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        try bind(bindings, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw DatabaseError.executeFailed(errorMessage(from: handle))
        }
        localRevision &+= 1
        publishCommittedChanges()
    }

    func query(_ sql: String, bindings: [Binding] = []) throws -> [[String: Any?]] {
        var rows: [[String: Any?]] = []
        try forEachRow(sql, bindings: bindings) { rows.append($0) }
        return rows
    }

    /// Bounds temporary decoding allocations to one row for streaming consumers.
    func forEachRow(_ sql: String, bindings: [Binding] = [], _ body: ([String: Any?]) throws -> Void) throws {
        guard let handle else { throw DatabaseError.queryFailed("Database is closed.") }
        let statement = try prepareStatement(sql)
        defer { sqlite3_finalize(statement) }
        try bind(bindings, to: statement)
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw DatabaseError.queryFailed(errorMessage(from: handle)) }
            try autoreleasepool { try body(readRow(from: statement)) }
        }
    }

    enum Binding {
        case text(String)
        case blob(Data)
        case double(Double)
        case int(Int64)
        case null
    }

    private func bind(_ bindings: [Binding], to statement: OpaquePointer) throws {
        for (index, binding) in bindings.enumerated() {
            let position = Int32(index + 1)
            let code: Int32
            switch binding {
            case let .text(value):
                code = sqlite3_bind_text(statement, position, value, -1, SQLITE_TRANSIENT)
            case let .blob(value):
                if value.isEmpty {
                    code = sqlite3_bind_zeroblob(statement, position, 0)
                } else {
                    code = value.withUnsafeBytes { buffer in
                        sqlite3_bind_blob(
                            statement,
                            position,
                            buffer.baseAddress,
                            Int32(buffer.count),
                            SQLITE_TRANSIENT
                        )
                    }
                }
            case let .double(value):
                code = sqlite3_bind_double(statement, position, value)
            case let .int(value):
                code = sqlite3_bind_int64(statement, position, value)
            case .null:
                code = sqlite3_bind_null(statement, position)
            }
            guard code == SQLITE_OK else {
                throw DatabaseError.executeFailed("Failed to bind parameter \(position).")
            }
        }
    }

    private func readRow(from statement: OpaquePointer) -> [String: Any?] {
        let columnCount = sqlite3_column_count(statement)
        var row: [String: Any?] = [:]
        row.reserveCapacity(Int(columnCount))

        for index in 0..<columnCount {
            let name = String(cString: sqlite3_column_name(statement, index))
            switch sqlite3_column_type(statement, index) {
            case SQLITE_INTEGER:
                row[name] = sqlite3_column_int64(statement, index)
            case SQLITE_FLOAT:
                row[name] = sqlite3_column_double(statement, index)
            case SQLITE_TEXT:
                row[name] = String(cString: sqlite3_column_text(statement, index))
            case SQLITE_BLOB:
                let length = Int(sqlite3_column_bytes(statement, index))
                if length == 0 {
                    row[name] = Data()
                } else if let bytes = sqlite3_column_blob(statement, index) {
                    row[name] = Data(bytes: bytes, count: length)
                } else {
                    row[name] = nil
                }
            default:
                row[name] = nil
            }
        }
        return row
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        do {
            return try encoder.encode(value)
        } catch {
            throw DatabaseError.encodingFailed
        }
    }

    /// Encoded columns are always written as blobs, but a BLOB column has blob
    /// affinity, so SQLite keeps whatever storage class a writer bound. A row
    /// repaired by an external tool that bound the same JSON as text is still
    /// readable, and reading it beats failing every query that selects the row.
    func payload(_ row: [String: Any?], _ column: String) -> Data? {
        switch row[column] ?? nil {
        case let data as Data:
            return data
        case let text as String:
            return Data(text.utf8)
        default:
            return nil
        }
    }

    func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw DatabaseError.decodingFailed
        }
    }

    private func errorMessage(from handle: OpaquePointer?) -> String {
        if let handle, let message = sqlite3_errmsg(handle) {
            if sqlite3_errcode(handle) == SQLITE_IOERR {
                return "\(String(cString: message)) (SQLite extended code \(sqlite3_extended_errcode(handle)), system errno \(sqlite3_system_errno(handle)))"
            }
            return String(cString: message)
        }
        return "Unknown SQLite error."
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)


extension SQLiteDatabase {
    func fetchTypeSettings() throws -> [ItemTypeSettings] {
        try query("SELECT definition FROM item_type_settings;").compactMap { row in
            guard let data = payload(row, "definition") else { return nil }
            return try decode(ItemTypeSettings.self, from: data)
        }
    }
    func fetchDeckTypeSettings() throws -> [DeckItemTypeSettings] {
        try query("SELECT definition FROM deck_item_type_settings;").compactMap { row in
            guard let data = payload(row, "definition") else { return nil }
            return try decode(DeckItemTypeSettings.self, from: data)
        }
    }
    func saveTypeSettings(_ value: ItemTypeSettings) throws {
        try execute("INSERT INTO item_type_settings(id, definition) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET definition = excluded.definition;",
            bindings: [.text(value.itemTypeID.uuidString), .blob(try encode(value))])
    }
    func saveDeckTypeSettings(_ value: DeckItemTypeSettings) throws {
        guard Set(value.itemTypeIDs).count == value.itemTypeIDs.count,
              value.defaultItemTypeID.map(value.itemTypeIDs.contains) ?? true else {
            throw DatabaseError.invalidItemType("Choose a default from this deck's item types and remove duplicate attachments.")
        }
        guard try fetchDeck(id: value.deckID) != nil else { throw DatabaseError.deckNotFound(value.deckID) }
        for id in value.itemTypeIDs {
            guard try fetchItemType(id: id) != nil else { throw DatabaseError.itemTypeNotFound(id) }
        }
        try execute("INSERT INTO deck_item_type_settings(id, definition) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET definition = excluded.definition;",
            bindings: [.text(value.deckID.uuidString), .blob(try encode(value))])
    }
    func createScopedType(_ type: ItemType, deckID: UUID?, shared: Bool) throws {
        try inTransaction {
            try insertItemType(type)
            try markItemTypeAsLibrary(type.id)
            try saveTypeSettings(.init(itemTypeID: type.id, isShared: shared))
            if let deckID { try attachTypeInTransaction(type.id, to: deckID) }
        }
    }
    func attachType(_ id: UUID, to deckID: UUID) throws {
        try inTransaction { try attachTypeInTransaction(id, to: deckID) }
    }
    private func attachTypeInTransaction(_ id: UUID, to deckID: UUID) throws {
            let policy = try resolvedTypePolicy(deckID: deckID)
            var ids = policy?.itemTypes.map(\.id) ?? []
            if !ids.contains(id) { ids.append(id) }
            try saveDeckTypeSettings(.init(deckID: deckID, itemTypeIDs: ids, defaultItemTypeID: policy?.defaultItemTypeID))
    }
    func resolvedTypePolicy(deckID: UUID) throws -> DeckItemTypePolicy? {
        let decks = Dictionary(uniqueKeysWithValues: try fetchAllDecks().map { ($0.id, $0) })
        guard decks[deckID] != nil else { throw DatabaseError.deckNotFound(deckID) }
        return try typePolicyResolver(
            decks: decks,
            types: Dictionary(uniqueKeysWithValues: fetchAllItemTypes().map { ($0.id, $0) }),
            owners: fetchIncludedItemTypeOwners()
        )(deckID)
    }

    /// Build the maps once for a stable snapshot. Catalog callers can reuse the
    /// same precedence rules for every deck without rereading the definitions.
    func typePolicyResolver(
        decks: [UUID: Deck],
        types: [UUID: ItemType],
        owners: [IncludedItemTypeOwner]
    ) throws -> (UUID) -> DeckItemTypePolicy? {
        let configurations = Dictionary(uniqueKeysWithValues: try fetchDeckTypeSettings().map { ($0.deckID, $0) })
        let entries = Dictionary(grouping: try fetchDeckItemTypePolicyEntries(), by: \.deckID)
        let owners = Dictionary(grouping: owners, by: \.rootDeckID)
        return { deckID in
            var current: UUID? = deckID
            var visited: Set<UUID> = []
            while let id = current, visited.insert(id).inserted {
                if let settings = configurations[id] {
                    if !settings.inherits {
                        let available = settings.itemTypeIDs.compactMap { types[$0] }
                        return .init(sourceDeckID: id, itemTypes: available, defaultItemTypeID: settings.defaultItemTypeID.flatMap { types[$0] == nil ? nil : $0 })
                    }
                } else if let local = entries[id], !local.isEmpty {
                    return .init(sourceDeckID: id, itemTypes: local.sorted { $0.ordinal < $1.ordinal }.compactMap { types[$0.itemTypeID] }, defaultItemTypeID: local.first(where: \.isDefault)?.itemTypeID)
                } else if let included = owners[id], !included.isEmpty {
                    return .init(sourceDeckID: id, itemTypes: included.sorted { $0.ordinal < $1.ordinal }.compactMap { types[$0.itemTypeID] }, defaultItemTypeID: nil)
                }
                current = decks[id]?.parentID
            }
            return nil
        }
    }
    /// Migration changes availability only; content and scheduling rows are untouched.
    func organizeLegacyItemTypes() throws {
        let libraryIDs = try fetchLibraryItemTypeIDs()
        let owners = try fetchIncludedItemTypeOwners()
        let policyEntries = try fetchDeckItemTypePolicyEntries()
        for type in try fetchAllItemTypes() {
            try saveTypeSettings(.init(itemTypeID: type.id, isShared: BuiltInItemTypes.isBuiltIn(type.id),
                isEditable: libraryIDs.contains(type.id) || !owners.contains { $0.itemTypeID == type.id }))
        }
        var byDeck = Dictionary(grouping: policyEntries, by: \.deckID)
        let explicitDecks = Set(byDeck.keys)
        for owner in owners where !explicitDecks.contains(owner.rootDeckID) {
            byDeck[owner.rootDeckID, default: []].append(.init(deckID: owner.rootDeckID, itemTypeID: owner.itemTypeID, ordinal: owner.ordinal, isDefault: false))
        }
        let usage = try tableExists("items") ? query("SELECT DISTINCT deck_id, item_type_id FROM items WHERE deck_id IS NOT NULL ORDER BY deck_id, item_type_id;") : []
        var additions: [UUID: [UUID]] = [:]
        for row in usage {
            guard let deck = (row["deck_id"] as? String).flatMap(UUID.init(uuidString:)),
                  let type = (row["item_type_id"] as? String).flatMap(UUID.init(uuidString:)),
                  !BuiltInItemTypes.isBuiltIn(type), byDeck[deck] == nil else { continue }
            additions[deck, default: []].append(type)
        }
        for (deck, entries) in byDeck {
            try saveDeckTypeSettings(.init(deckID: deck, itemTypeIDs: entries.sorted { $0.ordinal < $1.ordinal }.map(\.itemTypeID), defaultItemTypeID: entries.first(where: \.isDefault)?.itemTypeID))
        }
        for (deck, ids) in additions {
            try saveDeckTypeSettings(.init(deckID: deck, itemTypeIDs: ids))
        }
    }
}


extension SQLiteDatabase {
    func learningTimeNotifications() -> AsyncStream<Void> {
        let id = UUID()
        return AsyncStream { continuation in
            learningTimeObservers[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeLearningTimeObserver(id) }
            }
        }
    }

    private func removeLearningTimeObserver(_ id: UUID) { learningTimeObservers[id] = nil }

    func insertLearningTime(_ segments: [LearningTimeSegment]) throws {
        try inTransaction {
            for segment in segments {
                guard segment.durationMilliseconds > 0,
                      segment.startedAt.timeIntervalSince1970.isFinite,
                      segment.endedAt.timeIntervalSince1970.isFinite,
                      segment.endedAt > segment.startedAt,
                      abs(segment.endedAt.timeIntervalSince(segment.startedAt) * 1000
                          - Double(segment.durationMilliseconds)) < 2 else {
                    throw DatabaseError.invalidItem("Invalid learning-time interval.")
                }
                if let data = try query("SELECT payload FROM learning_time_segments WHERE id = ?;",
                                        bindings: [.text(segment.id.uuidString)]).first?["payload"] as? Data {
                    guard try decoder.decode(LearningTimeSegment.self, from: data) == segment else {
                        throw DatabaseError.idempotencyConflict
                    }
                    continue
                }
                try execute("""
                    INSERT INTO learning_time_segments(id, item_id, source_library_id, started_at, ended_at, duration_ms, payload)
                    VALUES (?, ?, ?, ?, ?, ?, ?);
                    """, bindings: [.text(segment.id.uuidString), .text(segment.itemID.uuidString), .text(segment.sourceLibraryID.uuidString),
                        .double(segment.startedAt.timeIntervalSince1970), .double(segment.endedAt.timeIntervalSince1970),
                        .int(segment.durationMilliseconds), .blob(try encoder.encode(segment))])
            }
        }
        if !segments.isEmpty { for observer in learningTimeObservers.values { observer.yield(()) } }
    }

    func learningTimeSegments(after sequence: Int64, limit: Int) throws -> [LearningTimeStoredSegment] {
        try query("SELECT sequence, payload FROM learning_time_segments WHERE sequence > ? ORDER BY sequence LIMIT ?;",
                  bindings: [.int(sequence), .int(Int64(limit))]).map { row in
            guard let sequence = row["sequence"] as? Int64, let data = row["payload"] as? Data else {
                throw DatabaseError.decodingFailed
            }
            return LearningTimeStoredSegment(sequence: sequence, segment: try decoder.decode(LearningTimeSegment.self, from: data))
        }
    }

    func learningTimeSummary(scope: DeckScope, range: DateInterval) throws -> LearningTimeSummary {
        try inReadTransaction {
            // Missing remote items are staged logically: only explicit tombstones
            // classify deleted content. The event remains durable either way.
            let rows = try query("""
                SELECT CASE WHEN items.id IS NOT NULL THEN COALESCE(items.deck_id, 'unassigned')
                            WHEN revisions.is_deleted = 1 THEN 'deleted' ELSE 'pending' END AS bucket,
                       SUM(segments.duration_ms *
                           MAX(0.0, MIN(segments.ended_at, ?) - MAX(segments.started_at, ?)) /
                           (segments.ended_at - segments.started_at)) AS duration
                FROM learning_time_segments AS segments
                LEFT JOIN learning_time_item_aliases AS aliases
                  ON aliases.source_library_id = segments.source_library_id AND aliases.original_item_id = segments.item_id
                LEFT JOIN items ON items.id = COALESCE(aliases.resolved_item_id, segments.item_id)
                LEFT JOIN resource_revisions AS revisions
                  ON revisions.resource_type = 'item' AND revisions.resource_id = COALESCE(aliases.resolved_item_id, segments.item_id)
                WHERE segments.ended_at > ? AND segments.started_at < ?
                GROUP BY bucket;
                """, bindings: [.double(range.end.timeIntervalSince1970), .double(range.start.timeIntervalSince1970),
                                 .double(range.start.timeIntervalSince1970), .double(range.end.timeIntervalSince1970)])
            var amounts: [String: Int64] = [:]
            for row in rows {
                if let key = row["bucket"] as? String, let value = row["duration"] as? Double {
                    amounts[key] = Int64(value.rounded())
                }
            }
            let decks = try fetchAllDecks()
            let sortPositions = try fetchDeckSortPositions()
            let summaries = decks.map { DeckSummary(id: $0.id, name: $0.name, parentID: $0.parentID,
                sortPosition: sortPositions[$0.id, default: 0], itemCount: 0, dueCount: 0) }
            let children = Dictionary(grouping: summaries, by: \.parentID)
            var rollups: [UUID: Int64] = [:]
            func total(for deck: DeckSummary) -> Int64 {
                if let cached = rollups[deck.id] { return cached }
                let result = children[deck.id, default: []].reduce(amounts[deck.id.uuidString, default: 0]) {
                    $0 + total(for: $1)
                }
                rollups[deck.id] = result
                return result
            }
            let totals = summaries.sorted(by: DeckTree.areInDisplayOrder).map { deck in
                LearningTimeDeckTotal(id: deck.id, name: deck.name, parentID: deck.parentID,
                    directMilliseconds: amounts[deck.id.uuidString, default: 0], totalMilliseconds: total(for: deck))
            }
            let unassigned = amounts["unassigned", default: 0]
            let deleted = amounts["deleted", default: 0]
            let total: Int64
            let direct: Int64
            switch scope {
            case .allDecks:
                total = totals.filter { $0.parentID == nil }.reduce(unassigned + deleted) { $0 + $1.totalMilliseconds }
                direct = unassigned
            case .unassigned: total = unassigned; direct = unassigned
            case let .deck(id, includeDescendants):
                let deck = totals.first { $0.id == id }
                direct = deck?.directMilliseconds ?? 0
                total = includeDescendants ? deck?.totalMilliseconds ?? 0 : direct
            }
            let first = try query("SELECT MIN(started_at) AS first FROM learning_time_segments;").first?["first"] as? Double
            return LearningTimeSummary(range: range, totalMilliseconds: total, directMilliseconds: direct,
                descendantMilliseconds: max(0, total - direct), unassignedMilliseconds: unassigned,
                deletedMilliseconds: deleted, pendingMilliseconds: amounts["pending", default: 0], decks: totals, trackingStartedAt: first.map(Date.init(timeIntervalSince1970:)))
        }
    }
}


extension SQLiteDatabase {
    func recordLearningTimeAliases(_ aliases: [LearningTimeItemAlias]) throws {
        try inTransaction {
            for alias in aliases {
                let prior = try query("SELECT resolved_item_id FROM learning_time_item_aliases WHERE source_library_id = ? AND original_item_id = ?;",
                    bindings: [.text(alias.sourceLibraryID.uuidString), .text(alias.originalItemID.uuidString)]).first?["resolved_item_id"] as? String
                guard prior == nil || prior == alias.resolvedItemID.uuidString else { throw DatabaseError.idempotencyConflict }
                try execute("INSERT OR IGNORE INTO learning_time_item_aliases VALUES (?, ?, ?);",
                    bindings: [.text(alias.sourceLibraryID.uuidString), .text(alias.originalItemID.uuidString), .text(alias.resolvedItemID.uuidString)])
            }
        }
        if !aliases.isEmpty { for observer in learningTimeObservers.values { observer.yield(()) } }
    }
    func learningTimeItemAliases() throws -> [LearningTimeItemAlias] {
        try query("SELECT * FROM learning_time_item_aliases;").map { row in
            guard let source = row["source_library_id"] as? String, let sourceID = UUID(uuidString: source),
                  let original = row["original_item_id"] as? String, let originalID = UUID(uuidString: original),
                  let resolved = row["resolved_item_id"] as? String, let resolvedID = UUID(uuidString: resolved) else { throw DatabaseError.decodingFailed }
            return LearningTimeItemAlias(sourceLibraryID: sourceID, originalItemID: originalID, resolvedItemID: resolvedID)
        }
    }
}
