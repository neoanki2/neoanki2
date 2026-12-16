import Foundation
import NeoAnkiTestSupport
import SQLite3
import Testing
@testable import NeoAnkiCore

@Test func freshDatabaseCreatesCurrentSchema() async throws {
    let url = migrationDatabaseURL()
    let database = try SQLiteDatabase(path: url)

    try await database.migrate()

    #expect(try integer("SELECT version FROM schema_version;", at: url) == Schema.version)
    #expect(try tableExists("media_assets", at: url))
    #expect(try tableExists("review_reverts", at: url))
    #expect(try columnExists("memory_before", in: "review_logs", at: url))
    #expect(try columnExists("sequence", in: "review_logs", at: url))
    #expect(try columnExists("cloze_group", in: "cards", at: url))
    #expect(try columnExists("source", in: "items", at: url))
    #expect(try tableExists("media_reservations", at: url))
    #expect(try tableExists("portable_item_type_mappings", at: url))
    #expect(try tableExists("new_card_introductions", at: url))
    #expect(try indexExists("idx_new_card_introductions_day_deck_log", at: url))
    #expect(try indexExists("idx_cards_active_new_due", at: url))
    #expect(try indexExists("idx_cards_active_learned_due", at: url))
    #expect(try indexExists("idx_cards_active_deck_learned_due", at: url))
    #expect(try columnExists("new_cards_per_day", in: "decks", at: url))
    #expect(try columnExists("sort_position", in: "decks", at: url))
    #expect(try columnExists("include_in_all_decks_study", in: "decks", at: url))
    #expect(try indexExists("idx_decks_excluded_from_all_study", at: url))
    #expect(try tableExists("library_item_types", at: url))
    #expect(try tableExists("deck_included_item_types", at: url))
    #expect(try tableExists("deck_item_type_policy_entries", at: url))
    #expect(try tableExists("resource_revisions", at: url))
    #expect(try tableExists("api_changes", at: url))
    #expect(try tableExists("api_idempotency", at: url))
    #expect(try tableExists("api_study_sessions", at: url))
    #expect(try tableExists("api_card_reservations", at: url))
    #expect(try tableExists("card_attention_acknowledgements", at: url))
    #expect(try tableExists("scheduler_cohorts", at: url))
    #expect(try tableExists("scheduler_card_history", at: url))
    #expect(try columnExists("cohort_id", in: "fsrs_parameter_sets", at: url))
    #expect(try columnExists("cohort_id", in: "fsrs_optimization_runs", at: url))
    let firstLibraryID = try await database.getOrCreateLibraryID()
    let secondLibraryID = try await database.getOrCreateLibraryID()
    #expect(firstLibraryID == secondLibraryID)
}

@Test func versionThirtyFiveMigrationIncludesExistingDecksInAllDecksStudy() async throws {
    let url = migrationDatabaseURL()
    try executeMigrationSQL(
        """
        CREATE TABLE schema_version (version INTEGER NOT NULL);
        INSERT INTO schema_version VALUES (35);
        CREATE TABLE decks (
            id TEXT PRIMARY KEY NOT NULL,
            name TEXT NOT NULL,
            parent_id TEXT REFERENCES decks(id),
            new_cards_per_day INTEGER,
            sort_position INTEGER NOT NULL DEFAULT 0
        );
        INSERT INTO decks (id, name) VALUES ('\(UUID().uuidString)', 'Existing');
        """,
        at: url
    )
    let database = try SQLiteDatabase(path: url)

    try await database.migrate()

    #expect(try await database.fetchAllDecks().first?.includeInAllDecksStudy == true)
}

@Test func versionTwentyFiveMigrationAddsDeckSortPositionWithoutChangingDecks() async throws {
    let url = migrationDatabaseURL()
    try executeMigrationSQL(
        """
        CREATE TABLE schema_version (version INTEGER NOT NULL);
        INSERT INTO schema_version VALUES (25);
        CREATE TABLE app_metadata (
            key TEXT PRIMARY KEY NOT NULL,
            value TEXT NOT NULL
        );
        CREATE TABLE decks (
            id TEXT PRIMARY KEY NOT NULL,
            name TEXT NOT NULL,
            parent_id TEXT REFERENCES decks(id),
            new_cards_per_day INTEGER
        );
        INSERT INTO decks (id, name, parent_id, new_cards_per_day)
        VALUES ('\(UUID().uuidString)', 'Existing', NULL, NULL);
        """,
        at: url
    )
    let database = try SQLiteDatabase(path: url)

    try await database.migrate()

    #expect(try integer("SELECT version FROM schema_version;", at: url) == Schema.version)
    #expect(try columnExists("sort_position", in: "decks", at: url))
    #expect(try integer("SELECT COUNT(*) FROM decks WHERE sort_position = 0;", at: url) == 1)
}

@Test func versionTwentySixMigrationAddsCardAttentionAcknowledgements() async throws {
    let url = migrationDatabaseURL()
    try executeMigrationSQL(
        """
        CREATE TABLE schema_version (version INTEGER NOT NULL);
        INSERT INTO schema_version VALUES (26);
        CREATE TABLE cards (id TEXT PRIMARY KEY NOT NULL);
        """,
        at: url
    )
    let database = try SQLiteDatabase(path: url)

    try await database.migrate()

    #expect(try integer("SELECT version FROM schema_version;", at: url) == Schema.version)
    #expect(try tableExists("card_attention_acknowledgements", at: url))
}

@Test func schemaTwentyOneLibraryUpgradesToCurrentSchemaWithItsContent() async throws {
    let url = migrationDatabaseURL()
    let libraryID = UUID()
    try createSchemaVersion21Library(at: url, libraryID: libraryID)
    let fixture = try insertSchemaVersion21Content(at: url)
    let database = try SQLiteDatabase(path: url)

    try await database.migrate()

    #expect(try integer("SELECT version FROM schema_version;", at: url) == Schema.version)
    #expect(try await database.getOrCreateLibraryID() == libraryID)
    // The steps that predate a later column order still add their columns.
    #expect(try columnExists("source", in: "items", at: url))
    #expect(try columnExists("occlusion_group", in: "cards", at: url))
    #expect(try columnExists("row_selections", in: "cards", at: url))
    for table in [
        "library_aliases", "study_responses", "scheduler_cohorts", "study_relation_state",
        "item_search_index", "study_practice_state",
    ] {
        #expect(try tableExists(table, at: url), "missing \(table)")
    }
    #expect(try await database.fetchAllDecks().map(\.id) == [fixture.deckID])
    let items = try await database.fetchItems()
    #expect(items.map(\.item.id) == [fixture.itemID])
    #expect(items.first?.item.fields == fixture.fields)
    let cards = try await database.fetchAllCards()
    #expect(cards.map(\.id) == [fixture.cardID])
    #expect(cards.first?.deckID == fixture.deckID)
    #expect(try await database.fetchActiveReviewLogs().map(\.id) == [fixture.reviewID])
    // Schema 29 restores the missing introduction, reading the deck before
    // schema 36 would otherwise have added the column that read selects.
    #expect(try integer(
        "SELECT COUNT(*) FROM new_card_introductions WHERE review_log_id = '\(fixture.reviewID.uuidString)';",
        at: url
    ) == 1)
}

@Test(arguments: [1, 20])
func preReleaseSchemaIsRejectedWithoutMutation(version: Int) async throws {
    let url = migrationDatabaseURL()
    try executeMigrationSQL(
        """
        CREATE TABLE schema_version (version INTEGER NOT NULL);
        INSERT INTO schema_version VALUES (\(version));
        CREATE TABLE cards (id TEXT PRIMARY KEY NOT NULL, memory BLOB NOT NULL);
        INSERT INTO cards VALUES ('\(UUID().uuidString)', X'7b7d');
        """,
        at: url
    )
    let objectsBefore = try text(
        "SELECT GROUP_CONCAT(type || ':' || name || ':' || sql, '|') FROM sqlite_master;",
        at: url
    )
    let database = try SQLiteDatabase(path: url)

    await #expect(throws: DatabaseError.librarySchemaTooOld(version)) {
        try await database.migrate()
    }

    #expect(try integer("SELECT version FROM schema_version;", at: url) == version)
    #expect(try text(
        "SELECT GROUP_CONCAT(type || ':' || name || ':' || sql, '|') FROM sqlite_master;",
        at: url
    ) == objectsBefore)
    #expect(try integer("SELECT COUNT(*) FROM cards;", at: url) == 1)
}

@Test func failedMigrationRollsBackSchemaAndVersion() async throws {
    let url = migrationDatabaseURL()
    try createSchemaVersion21Library(at: url, libraryID: UUID())
    // Schema 24 adds this index name; a table already holding it fails that
    // step after schemas 22 and 23 have written their tables and columns.
    try executeMigrationSQL("CREATE TABLE idx_cards_active_learned_due (collision INTEGER);", at: url)
    let database = try SQLiteDatabase(path: url)

    await #expect(throws: DatabaseError.self) {
        try await database.migrate()
    }

    #expect(try integer("SELECT version FROM schema_version;", at: url) == 21)
    #expect(try !tableExists("library_aliases", at: url))
    #expect(try !tableExists("study_responses", at: url))
    #expect(try !columnExists("source", in: "items", at: url))
    #expect(try !columnExists("occlusion_group", in: "cards", at: url))
    #expect(try tableExists("idx_cards_active_learned_due", at: url))
}

@Test func newerSchemaFailsLoudWithoutMutation() async throws {
    let url = migrationDatabaseURL()
    let newerVersion = Schema.version + 1
    try executeMigrationSQL(
        """
        CREATE TABLE schema_version (version INTEGER NOT NULL);
        INSERT INTO schema_version VALUES (\(newerVersion));
        """,
        at: url
    )
    let database = try SQLiteDatabase(path: url)

    await #expect(throws: DatabaseError.unsupportedSchemaVersion(newerVersion)) {
        try await database.migrate()
    }

    #expect(try !tableExists("item_types", at: url))
    #expect(try integer("SELECT version FROM schema_version;", at: url) == newerVersion)
}

@Test func versionTwentyTwoMigratesPersistentStudyResponses() async throws {
    let url = migrationDatabaseURL()
    do {
        let current = try SQLiteDatabase(path: url)
        try await current.migrate()
    }
    try executeMigrationSQL(
        """
        DROP TABLE study_responses;
        DROP TABLE study_response_media_privacy;
        UPDATE schema_version SET version = 22;
        PRAGMA user_version = 22;
        """,
        at: url
    )

    let migrated = try SQLiteDatabase(path: url)
    try await migrated.migrate()

    #expect(try integer("SELECT version FROM schema_version;", at: url) == Schema.version)
    #expect(try tableExists("study_responses", at: url))
    #expect(try tableExists("study_response_media_privacy", at: url))
    #expect(try indexExists("idx_study_responses_submitted", at: url))
}

@Test func versionTwentyFourMigrationAddsLearnedQueueIndexesWithoutChangingCards() async throws {
    let url = migrationDatabaseURL()
    do {
        let store = try ItemStore(databaseURL: url)
        try await store.bootstrap()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for title in ["New", "Learned"] {
            _ = try await store.createItem(
                Item(
                    itemTypeID: BuiltInItemTypes.basicID,
                    fields: [
                        FieldValue(
                            fieldID: BuiltInItemTypes.frontFieldID,
                            value: .text(title)
                        ),
                        FieldValue(
                            fieldID: BuiltInItemTypes.backFieldID,
                            value: .text("Answer")
                        ),
                    ]
                ),
                now: now
            )
        }
        let learned = try #require(try await store.fetchDueCards(asOf: now).last)
        _ = try await store.submitReview(
            cardID: learned.card.id,
            rating: .good,
            now: now
        )
    }
    let cardSnapshot = try text(
        """
        SELECT GROUP_CONCAT(id || ':' || phase || ':' || due_at, '|')
        FROM (SELECT id, phase, due_at FROM cards ORDER BY id);
        """,
        at: url
    )
    try executeMigrationSQL(
        """
        DROP INDEX idx_cards_active_learned_due;
        DROP INDEX idx_cards_active_deck_learned_due;
        UPDATE schema_version SET version = 23;
        PRAGMA user_version = 23;
        """,
        at: url
    )

    let migrated = try SQLiteDatabase(path: url)
    try await migrated.migrate()

    #expect(try integer("SELECT version FROM schema_version;", at: url) == Schema.version)
    #expect(try indexExists("idx_cards_active_learned_due", at: url))
    #expect(try indexExists("idx_cards_active_deck_learned_due", at: url))
    #expect(try text(
        """
        SELECT GROUP_CONCAT(id || ':' || phase || ':' || due_at, '|')
        FROM (SELECT id, phase, due_at FROM cards ORDER BY id);
        """,
        at: url
    ) == cardSnapshot)
}

@Test func corruptSchemaVersionReadDoesNotRecreateDatabase() async throws {
    let url = migrationDatabaseURL()
    try executeMigrationSQL(
        """
        CREATE TABLE schema_version (corrupt TEXT NOT NULL);
        INSERT INTO schema_version VALUES ('not-a-version');
        """,
        at: url
    )
    let database = try SQLiteDatabase(path: url)

    await #expect(throws: DatabaseError.schemaVersionReadFailed) {
        try await database.migrate()
    }

    #expect(try !tableExists("item_types", at: url))
    #expect(try !columnExists("version", in: "schema_version", at: url))
}

private func migrationDatabaseURL() -> URL {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki2-migration-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent("test.sqlite")
}

private func executeMigrationSQL(_ sql: String, at url: URL) throws {
    try withMigrationDatabase(at: url) { database in
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw DatabaseError.executeFailed(String(cString: sqlite3_errmsg(database)))
        }
    }
}

private func tableExists(_ name: String, at url: URL) throws -> Bool {
    try integer(
        "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = '\(name)';",
        at: url
    ) == 1
}

private func indexExists(_ name: String, at url: URL) throws -> Bool {
    try integer(
        "SELECT COUNT(*) FROM sqlite_master WHERE type = 'index' AND name = '\(name)';",
        at: url
    ) == 1
}

private func columnExists(_ column: String, in table: String, at url: URL) throws -> Bool {
    try withMigrationDatabase(at: url) { database in
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA table_info(\(table));", -1, &statement, nil)
            == SQLITE_OK,
            let statement
        else {
            throw DatabaseError.queryFailed(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }

        while sqlite3_step(statement) == SQLITE_ROW {
            guard let name = sqlite3_column_text(statement, 1) else { continue }
            if String(cString: name) == column {
                return true
            }
        }
        return false
    }
}

private func integer(_ sql: String, at url: URL) throws -> Int {
    try withMigrationDatabase(at: url) { database in
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement
        else {
            throw DatabaseError.queryFailed(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw DatabaseError.queryFailed(String(cString: sqlite3_errmsg(database)))
        }
        return Int(sqlite3_column_int64(statement, 0))
    }
}

private func text(_ sql: String, at url: URL) throws -> String {
    try withMigrationDatabase(at: url) { database in
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement
        else {
            throw DatabaseError.queryFailed(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW,
              let value = sqlite3_column_text(statement, 0)
        else {
            throw DatabaseError.queryFailed(String(cString: sqlite3_errmsg(database)))
        }
        return String(cString: value)
    }
}

private func withMigrationDatabase<T>(
    at url: URL,
    _ body: (OpaquePointer) throws -> T
) throws -> T {
    var database: OpaquePointer?
    guard sqlite3_open(url.path(percentEncoded: false), &database) == SQLITE_OK,
          let database
    else {
        throw DatabaseError.openFailed("Could not open migration test database.")
    }
    defer { sqlite3_close(database) }
    sqlite3_busy_timeout(database, 3_000)
    return try body(database)
}

@Test func versionTwentyEightRepairsMissingSyncedDailyAllowanceWithoutReplacingOriginalEntries() async throws {
    let url = migrationDatabaseURL()
    let store = try ItemStore(databaseURL: url)
    try await store.bootstrap()
    let now = Date.now
    let deck = Deck(name: "Limited", newCardsPerDay: 2)
    _ = try await store.createDeck(deck)
    for index in 0..<3 {
        _ = try await store.createItem(Item(
            itemTypeID: BuiltInItemTypes.basicID,
            fields: [
                .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Card \(index)")),
                .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer"))
            ], deckID: deck.id
        ), now: now)
    }
    let cards = try await store.fetchDueCards(asOf: now)
    var reviewIDs: [UUID] = []
    for card in cards {
        reviewIDs.append(try await store.submitReviewWithReceipt(cardID: card.card.id, rating: .easy, now: now).reviewLogID)
    }
    // Retain one original entry and emulate an older replica that received the
    // other review but omitted its introduction bookkeeping.
    try executeMigrationSQL(
        "DELETE FROM new_card_introductions WHERE review_log_id = '\(reviewIDs[0].uuidString)'; UPDATE schema_version SET version = 28;",
        at: url
    )
    let reopened = try ItemStore(databaseURL: url)
    try await reopened.bootstrap()
    #expect(try integer("SELECT COUNT(*) FROM new_card_introductions;", at: url) == 2)
    #expect(try await reopened.scopeSummary(asOf: now).availableNewCount == 0)
    let again = try ItemStore(databaseURL: url)
    try await again.bootstrap()
    #expect(try integer("SELECT COUNT(*) FROM new_card_introductions;", at: url) == 2)
}

private struct SchemaVersion21Content {
    var deckID: UUID
    var itemID: UUID
    var cardID: UUID
    var reviewID: UUID
    var fields: [FieldValue]
}

/// Content written the way a schema 21 library stored it. The new-card review
/// has no introduction row, like one synchronized from an older client.
private func insertSchemaVersion21Content(at url: URL) throws -> SchemaVersion21Content {
    let deckID = UUID()
    let itemID = UUID()
    let cardID = UUID()
    let itemType = BuiltInItemTypes.basic
    let fields = [
        FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Front")),
        FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Back")),
    ]
    let reviewedAt = Date(timeIntervalSince1970: 1_754_000_000)
    let memoryBefore = MemoryState(due: reviewedAt)
    let memory = MemoryState(
        stability: 3,
        difficulty: 5,
        due: reviewedAt.addingTimeInterval(3 * 86_400),
        lastReview: reviewedAt,
        reps: 1,
        lapses: 0,
        phase: .review
    )
    let review = ReviewLog(
        cardID: cardID,
        reviewedAt: reviewedAt,
        rating: .good,
        elapsedDays: 0,
        scheduledDays: 3,
        phaseBefore: .new,
        durationMs: 1_200
    )
    func hex<T: Encodable>(_ value: T) throws -> String {
        try JSONEncoder().encode(value).map { String(format: "%02x", $0) }.joined()
    }
    let skill = Skill(input: .text, output: .text, operation: .recognize)
    try executeMigrationSQL(
        """
        INSERT INTO decks (id, name) VALUES ('\(deckID.uuidString)', 'Existing');
        INSERT INTO item_types (id, name, definition)
        VALUES ('\(itemType.id.uuidString)', '\(itemType.name)', X'\(try hex(itemType))');
        INSERT INTO library_item_types (item_type_id) VALUES ('\(itemType.id.uuidString)');
        INSERT INTO items (id, item_type_id, fields, tags, deck_id, created_at, updated_at)
        VALUES (
            '\(itemID.uuidString)', '\(itemType.id.uuidString)', X'\(try hex(fields))',
            X'\(try hex([String]()))', '\(deckID.uuidString)', 1754000000, 1754000000
        );
        INSERT INTO cards (id, item_id, template_id, skill, memory, due_at, phase, lapses, deck_id)
        VALUES (
            '\(cardID.uuidString)', '\(itemID.uuidString)', '\(itemType.templates[0].id.uuidString)',
            X'\(try hex(skill))', X'\(try hex(memory))', \(memory.due.timeIntervalSince1970),
            'review', 0, '\(deckID.uuidString)'
        );
        INSERT INTO review_logs (id, card_id, reviewed_at, log, memory_before, sequence)
        VALUES (
            '\(review.id.uuidString)', '\(cardID.uuidString)', \(reviewedAt.timeIntervalSince1970),
            X'\(try hex(review))', X'\(try hex(memoryBefore))', 1
        );
        """,
        at: url
    )
    return SchemaVersion21Content(
        deckID: deckID, itemID: itemID, cardID: cardID, reviewID: review.id, fields: fields
    )
}
