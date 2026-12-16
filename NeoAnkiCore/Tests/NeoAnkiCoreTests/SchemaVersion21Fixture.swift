import Foundation
import SQLite3
@testable import NeoAnkiCore

/// Creates a library exactly as the first public release, v1.0.169 (August
/// 2026), created it: schema 21, the oldest schema `migrate()` still upgrades
/// (`Schema.minimumUpgradableVersion`). The SQL is that release's
/// `Schema.createStatements`, verbatim; regenerate it from the `v1.0.169` tag
/// rather than editing it.
func createSchemaVersion21Library(at url: URL, libraryID: UUID) throws {
    var handle: OpaquePointer?
    guard sqlite3_open(url.path(percentEncoded: false), &handle) == SQLITE_OK, let handle else {
        throw DatabaseError.openFailed("Could not create the schema 21 fixture.")
    }
    defer { sqlite3_close(handle) }
    let sql = schemaVersion21CreateSQL + """
        INSERT INTO schema_version (version) VALUES (21);
        INSERT INTO app_metadata (key, value) VALUES ('library_id', '\(libraryID.uuidString)');
        """
    guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
        throw DatabaseError.executeFailed(String(cString: sqlite3_errmsg(handle)))
    }
}

private let schemaVersion21CreateSQL = """
    CREATE TABLE IF NOT EXISTS schema_version (
        version INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS app_metadata (
        key TEXT PRIMARY KEY NOT NULL,
        value TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS item_types (
        id TEXT PRIMARY KEY NOT NULL,
        name TEXT NOT NULL,
        definition BLOB NOT NULL
    );

    CREATE TABLE IF NOT EXISTS quarantined_item_type_definitions (
        item_type_id TEXT NOT NULL,
        name TEXT NOT NULL,
        definition BLOB NOT NULL,
        archived_at REAL NOT NULL
    );

    CREATE TABLE IF NOT EXISTS items (
        id TEXT PRIMARY KEY NOT NULL,
        item_type_id TEXT NOT NULL REFERENCES item_types(id),
        fields BLOB NOT NULL,
        tags BLOB NOT NULL,
        deck_id TEXT,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );

    CREATE TABLE IF NOT EXISTS cards (
        id TEXT PRIMARY KEY NOT NULL,
        item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
        template_id TEXT NOT NULL,
        skill BLOB NOT NULL,
        memory BLOB NOT NULL,
        due_at REAL NOT NULL DEFAULT 0,
        phase TEXT NOT NULL DEFAULT 'new',
        lapses INTEGER NOT NULL DEFAULT 0,
        is_suspended INTEGER NOT NULL DEFAULT 0,
        deck_id TEXT,
        cloze_group INTEGER
    );

    CREATE TABLE IF NOT EXISTS review_logs (
        id TEXT PRIMARY KEY NOT NULL,
        card_id TEXT NOT NULL,
        reviewed_at REAL NOT NULL,
        log BLOB NOT NULL,
        memory_before BLOB NOT NULL,
        sequence INTEGER NOT NULL UNIQUE
    );

    CREATE TABLE IF NOT EXISTS review_reverts (
        id TEXT PRIMARY KEY NOT NULL,
        review_log_id TEXT NOT NULL UNIQUE REFERENCES review_logs(id),
        reverted_at REAL NOT NULL
    );

    CREATE TRIGGER IF NOT EXISTS review_logs_sequence_insert_required
    BEFORE INSERT ON review_logs
    WHEN NEW.sequence IS NULL
    BEGIN
        SELECT RAISE(ABORT, 'review log sequence is required');
    END;

    CREATE TRIGGER IF NOT EXISTS review_logs_sequence_update_required
    BEFORE UPDATE OF sequence ON review_logs
    WHEN NEW.sequence IS NULL
    BEGIN
        SELECT RAISE(ABORT, 'review log sequence is required');
    END;

    CREATE TABLE IF NOT EXISTS decks (
        id TEXT PRIMARY KEY NOT NULL,
        name TEXT NOT NULL,
        parent_id TEXT REFERENCES decks(id),
        new_cards_per_day INTEGER CHECK(new_cards_per_day >= 0)
    );

    CREATE TABLE IF NOT EXISTS new_card_introductions (
        review_log_id TEXT PRIMARY KEY NOT NULL REFERENCES review_logs(id),
        deck_id TEXT NOT NULL REFERENCES decks(id) ON DELETE CASCADE,
        study_day TEXT NOT NULL
    );

    CREATE INDEX IF NOT EXISTS idx_items_item_type_id ON items(item_type_id);

    CREATE INDEX IF NOT EXISTS idx_items_deck_id ON items(deck_id);

    CREATE INDEX IF NOT EXISTS idx_cards_item_id ON cards(item_id);

    CREATE INDEX IF NOT EXISTS idx_cards_due_at ON cards(due_at);

    CREATE INDEX IF NOT EXISTS idx_cards_phase ON cards(phase);

    CREATE INDEX IF NOT EXISTS idx_cards_deck_due
    ON cards(deck_id, due_at, id);

    CREATE INDEX IF NOT EXISTS idx_cards_active_new_due
    ON cards(due_at, id)
    WHERE is_suspended = 0 AND phase = 'new';

    CREATE INDEX IF NOT EXISTS idx_decks_with_new_card_limit
    ON decks(id)
    WHERE new_cards_per_day IS NOT NULL;

    CREATE INDEX IF NOT EXISTS idx_review_logs_card_id ON review_logs(card_id);

    CREATE INDEX IF NOT EXISTS idx_review_reverts_log_id ON review_reverts(review_log_id);

    CREATE INDEX IF NOT EXISTS idx_new_card_introductions_deck_day
    ON new_card_introductions(deck_id, study_day);

    CREATE INDEX IF NOT EXISTS idx_new_card_introductions_day_deck_log
    ON new_card_introductions(study_day, deck_id, review_log_id);

    CREATE TABLE IF NOT EXISTS media_assets (
        hash TEXT PRIMARY KEY NOT NULL,
        kind TEXT NOT NULL,
        byte_size INTEGER NOT NULL,
        file_extension TEXT NOT NULL,
        created_at REAL NOT NULL,
        ref_count INTEGER NOT NULL DEFAULT 0 CHECK(ref_count >= 0)
    );

    CREATE TABLE IF NOT EXISTS media_reservations (
        id TEXT PRIMARY KEY NOT NULL,
        hash TEXT NOT NULL REFERENCES media_assets(hash) ON DELETE CASCADE,
        scope_id TEXT,
        expires_at REAL NOT NULL,
        created_asset INTEGER NOT NULL DEFAULT 0
    );

    CREATE INDEX IF NOT EXISTS idx_media_reservations_hash
    ON media_reservations(hash);

    CREATE INDEX IF NOT EXISTS idx_media_reservations_expiry
    ON media_reservations(expires_at);

    CREATE TABLE IF NOT EXISTS scheduler_params (
        profile_id TEXT PRIMARY KEY NOT NULL,
        parameters BLOB NOT NULL,
        optimized_at REAL NOT NULL,
        sample_count INTEGER NOT NULL,
        log_loss REAL NOT NULL
    );

    CREATE TABLE IF NOT EXISTS portable_item_type_mappings (
        origin_library_id TEXT NOT NULL,
        origin_type_id TEXT NOT NULL,
        schema_digest TEXT NOT NULL CHECK(length(schema_digest) = 64),
        local_type_id TEXT NOT NULL REFERENCES item_types(id) ON DELETE CASCADE,
        PRIMARY KEY (origin_library_id, origin_type_id, schema_digest)
    );

    CREATE INDEX IF NOT EXISTS idx_portable_item_type_mappings_digest
    ON portable_item_type_mappings(schema_digest);

    CREATE INDEX IF NOT EXISTS idx_portable_item_type_mappings_local_type
    ON portable_item_type_mappings(local_type_id);

    CREATE TABLE IF NOT EXISTS library_item_types (
        item_type_id TEXT PRIMARY KEY NOT NULL
            REFERENCES item_types(id) ON DELETE CASCADE
    );

    CREATE TABLE IF NOT EXISTS deck_included_item_types (
        root_deck_id TEXT NOT NULL REFERENCES decks(id) ON DELETE CASCADE,
        item_type_id TEXT NOT NULL REFERENCES item_types(id) ON DELETE CASCADE,
        ordinal INTEGER NOT NULL CHECK(ordinal >= 0),
        PRIMARY KEY (root_deck_id, item_type_id),
        UNIQUE (root_deck_id, ordinal)
    );

    CREATE INDEX IF NOT EXISTS idx_deck_included_item_types_type
    ON deck_included_item_types(item_type_id);

    CREATE TABLE IF NOT EXISTS deck_item_type_policy_entries (
        deck_id TEXT NOT NULL REFERENCES decks(id) ON DELETE CASCADE,
        item_type_id TEXT NOT NULL REFERENCES item_types(id) ON DELETE CASCADE,
        ordinal INTEGER NOT NULL CHECK(ordinal >= 0),
        is_default INTEGER NOT NULL CHECK(is_default IN (0, 1)),
        PRIMARY KEY (deck_id, item_type_id),
        UNIQUE (deck_id, ordinal)
    );

    CREATE UNIQUE INDEX IF NOT EXISTS idx_deck_item_type_policy_default
    ON deck_item_type_policy_entries(deck_id)
    WHERE is_default = 1;

    CREATE TABLE IF NOT EXISTS item_browse_rows (
        item_id TEXT PRIMARY KEY NOT NULL REFERENCES items(id) ON DELETE CASCADE,
        item_type_id TEXT NOT NULL,
        item_type_name TEXT NOT NULL,
        title TEXT NOT NULL,
        subtitle TEXT NOT NULL,
        deck_id TEXT,
        created_at REAL NOT NULL,
        card_count INTEGER NOT NULL DEFAULT 0,
        due_at REAL,
        phase TEXT,
        lapses INTEGER NOT NULL DEFAULT 0
    );

    CREATE INDEX IF NOT EXISTS idx_item_browse_rows_deck_created
    ON item_browse_rows(deck_id, created_at, item_id);

    CREATE INDEX IF NOT EXISTS idx_item_browse_rows_created
    ON item_browse_rows(created_at, item_id);

    CREATE TRIGGER IF NOT EXISTS item_browse_cards_insert
    AFTER INSERT ON cards
    BEGIN
        UPDATE item_browse_rows
        SET card_count = (SELECT COUNT(*) FROM cards WHERE item_id = NEW.item_id),
            due_at = (
                SELECT due_at FROM cards
                WHERE item_id = NEW.item_id AND is_suspended = 0
                ORDER BY due_at ASC, id ASC LIMIT 1
            ),
            phase = (
                SELECT phase FROM cards
                WHERE item_id = NEW.item_id AND is_suspended = 0
                ORDER BY due_at ASC, id ASC LIMIT 1
            ),
            lapses = COALESCE((
                SELECT MAX(lapses) FROM cards
                WHERE item_id = NEW.item_id AND is_suspended = 0
            ), 0)
        WHERE item_id = NEW.item_id;
    END;

    CREATE TRIGGER IF NOT EXISTS item_browse_cards_update
    AFTER UPDATE OF item_id, due_at, phase, lapses, is_suspended ON cards
    BEGIN
        UPDATE item_browse_rows
        SET card_count = (SELECT COUNT(*) FROM cards WHERE item_id = OLD.item_id),
            due_at = (
                SELECT due_at FROM cards
                WHERE item_id = OLD.item_id AND is_suspended = 0
                ORDER BY due_at ASC, id ASC LIMIT 1
            ),
            phase = (
                SELECT phase FROM cards
                WHERE item_id = OLD.item_id AND is_suspended = 0
                ORDER BY due_at ASC, id ASC LIMIT 1
            ),
            lapses = COALESCE((
                SELECT MAX(lapses) FROM cards
                WHERE item_id = OLD.item_id AND is_suspended = 0
            ), 0)
        WHERE item_id = OLD.item_id;
        UPDATE item_browse_rows
        SET card_count = (SELECT COUNT(*) FROM cards WHERE item_id = NEW.item_id),
            due_at = (
                SELECT due_at FROM cards
                WHERE item_id = NEW.item_id AND is_suspended = 0
                ORDER BY due_at ASC, id ASC LIMIT 1
            ),
            phase = (
                SELECT phase FROM cards
                WHERE item_id = NEW.item_id AND is_suspended = 0
                ORDER BY due_at ASC, id ASC LIMIT 1
            ),
            lapses = COALESCE((
                SELECT MAX(lapses) FROM cards
                WHERE item_id = NEW.item_id AND is_suspended = 0
            ), 0)
        WHERE item_id = NEW.item_id;
    END;

    CREATE TRIGGER IF NOT EXISTS item_browse_cards_delete
    AFTER DELETE ON cards
    BEGIN
        UPDATE item_browse_rows
        SET card_count = (SELECT COUNT(*) FROM cards WHERE item_id = OLD.item_id),
            due_at = (
                SELECT due_at FROM cards
                WHERE item_id = OLD.item_id AND is_suspended = 0
                ORDER BY due_at ASC, id ASC LIMIT 1
            ),
            phase = (
                SELECT phase FROM cards
                WHERE item_id = OLD.item_id AND is_suspended = 0
                ORDER BY due_at ASC, id ASC LIMIT 1
            ),
            lapses = COALESCE((
                SELECT MAX(lapses) FROM cards
                WHERE item_id = OLD.item_id AND is_suspended = 0
            ), 0)
        WHERE item_id = OLD.item_id;
    END;

    CREATE TRIGGER IF NOT EXISTS item_browse_item_deck_update
    AFTER UPDATE OF deck_id ON items
    BEGIN
        UPDATE item_browse_rows SET deck_id = NEW.deck_id WHERE item_id = NEW.id;
    END;

    CREATE TRIGGER IF NOT EXISTS item_browse_item_type_name_update
    AFTER UPDATE OF name ON item_types
    BEGIN
        UPDATE item_browse_rows
        SET item_type_name = NEW.name
        WHERE item_type_id = NEW.id;
    END;

    CREATE TABLE IF NOT EXISTS resource_revisions (
        resource_type TEXT NOT NULL,
        resource_id TEXT NOT NULL,
        revision INTEGER NOT NULL CHECK(revision >= 1),
        updated_at REAL NOT NULL,
        is_deleted INTEGER NOT NULL DEFAULT 0 CHECK(is_deleted IN (0, 1)),
        PRIMARY KEY (resource_type, resource_id)
    );

    CREATE TABLE IF NOT EXISTS api_changes (
        cursor INTEGER PRIMARY KEY AUTOINCREMENT,
        transaction_id TEXT NOT NULL,
        sequence INTEGER NOT NULL CHECK(sequence >= 0),
        event_type TEXT NOT NULL,
        resource_type TEXT NOT NULL,
        resource_id TEXT NOT NULL,
        revision INTEGER NOT NULL CHECK(revision >= 1),
        is_tombstone INTEGER NOT NULL DEFAULT 0 CHECK(is_tombstone IN (0, 1)),
        occurred_at REAL NOT NULL,
        UNIQUE (transaction_id, sequence)
    );

    CREATE INDEX IF NOT EXISTS idx_api_changes_transaction
    ON api_changes(transaction_id, sequence);

    CREATE INDEX IF NOT EXISTS idx_api_changes_occurred_at
    ON api_changes(occurred_at, cursor);

    CREATE TABLE IF NOT EXISTS api_transaction_context (
        singleton INTEGER PRIMARY KEY NOT NULL CHECK(singleton = 1),
        transaction_id TEXT NOT NULL,
        occurred_at REAL NOT NULL,
        is_implicit INTEGER NOT NULL CHECK(is_implicit IN (0, 1))
    );

    CREATE TABLE IF NOT EXISTS api_idempotency (
        client_id TEXT NOT NULL,
        route TEXT NOT NULL,
        idempotency_key TEXT NOT NULL,
        request_hash TEXT NOT NULL CHECK(length(request_hash) = 64),
        state TEXT NOT NULL CHECK(state IN ('pending', 'completed')),
        result_resource_id TEXT,
        response_status INTEGER,
        response_body BLOB,
        created_at REAL NOT NULL,
        completed_at REAL,
        CHECK(
            (state = 'pending' AND response_status IS NULL AND response_body IS NULL)
            OR
            (state = 'completed' AND response_status IS NOT NULL AND response_body IS NOT NULL)
        ),
        PRIMARY KEY (client_id, route, idempotency_key)
    );

    CREATE INDEX IF NOT EXISTS idx_api_idempotency_created_at
    ON api_idempotency(created_at);

    CREATE TABLE IF NOT EXISTS api_study_sessions (
        id TEXT PRIMARY KEY NOT NULL,
        client_id TEXT NOT NULL,
        scope BLOB NOT NULL,
        state TEXT NOT NULL CHECK(state IN ('active', 'ended')),
        revision INTEGER NOT NULL DEFAULT 1 CHECK(revision >= 1),
        created_at REAL NOT NULL,
        last_activity_at REAL NOT NULL
    );

    CREATE INDEX IF NOT EXISTS idx_api_study_sessions_client_state
    ON api_study_sessions(client_id, state, last_activity_at);

    CREATE TABLE IF NOT EXISTS api_card_reservations (
        card_id TEXT PRIMARY KEY NOT NULL REFERENCES cards(id) ON DELETE CASCADE,
        session_id TEXT NOT NULL UNIQUE
            REFERENCES api_study_sessions(id) ON DELETE CASCADE,
        expires_at REAL NOT NULL
    );

    CREATE INDEX IF NOT EXISTS idx_api_card_reservations_expiry
    ON api_card_reservations(expires_at);

    CREATE TRIGGER IF NOT EXISTS api_track_decks_insert
    AFTER INSERT ON decks
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'deck',
            NEW.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            0
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'deck.created',
            'deck',
            NEW.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'deck'
                  AND resource_id = NEW.id
            ),
            0,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_decks_update
    AFTER UPDATE ON decks
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'deck',
            NEW.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            0
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'deck.updated',
            'deck',
            NEW.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'deck'
                  AND resource_id = NEW.id
            ),
            0,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_decks_delete
    AFTER DELETE ON decks
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'deck',
            OLD.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            1
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'deck.deleted',
            'deck',
            OLD.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'deck'
                  AND resource_id = OLD.id
            ),
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_item_types_insert
    AFTER INSERT ON item_types
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'itemType',
            NEW.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            0
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'itemType.created',
            'itemType',
            NEW.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'itemType'
                  AND resource_id = NEW.id
            ),
            0,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_item_types_update
    AFTER UPDATE ON item_types
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'itemType',
            NEW.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            0
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'itemType.updated',
            'itemType',
            NEW.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'itemType'
                  AND resource_id = NEW.id
            ),
            0,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_item_types_delete
    AFTER DELETE ON item_types
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'itemType',
            OLD.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            1
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'itemType.deleted',
            'itemType',
            OLD.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'itemType'
                  AND resource_id = OLD.id
            ),
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_items_insert
    AFTER INSERT ON items
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'item',
            NEW.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            0
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'item.created',
            'item',
            NEW.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'item'
                  AND resource_id = NEW.id
            ),
            0,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_items_update
    AFTER UPDATE ON items
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'item',
            NEW.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            0
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'item.updated',
            'item',
            NEW.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'item'
                  AND resource_id = NEW.id
            ),
            0,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_items_delete
    AFTER DELETE ON items
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'item',
            OLD.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            1
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'item.deleted',
            'item',
            OLD.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'item'
                  AND resource_id = OLD.id
            ),
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_cards_insert
    AFTER INSERT ON cards
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'card',
            NEW.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            0
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'card.created',
            'card',
            NEW.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'card'
                  AND resource_id = NEW.id
            ),
            0,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_cards_update
    AFTER UPDATE ON cards
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'card',
            NEW.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            0
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'card.updated',
            'card',
            NEW.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'card'
                  AND resource_id = NEW.id
            ),
            0,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_cards_delete
    AFTER DELETE ON cards
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'card',
            OLD.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            1
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'card.deleted',
            'card',
            OLD.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'card'
                  AND resource_id = OLD.id
            ),
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_review_logs_insert
    AFTER INSERT ON review_logs
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'review',
            NEW.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            0
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'review.created',
            'review',
            NEW.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'review'
                  AND resource_id = NEW.id
            ),
            0,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_review_logs_update
    AFTER UPDATE ON review_logs
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'review',
            NEW.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            0
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'review.updated',
            'review',
            NEW.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'review'
                  AND resource_id = NEW.id
            ),
            0,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_review_logs_delete
    AFTER DELETE ON review_logs
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'review',
            OLD.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            1
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'review.deleted',
            'review',
            OLD.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'review'
                  AND resource_id = OLD.id
            ),
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_review_reverts_insert
    AFTER INSERT ON review_reverts
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'reviewRevert',
            NEW.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            0
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'reviewRevert.created',
            'reviewRevert',
            NEW.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'reviewRevert'
                  AND resource_id = NEW.id
            ),
            0,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_review_reverts_update
    AFTER UPDATE ON review_reverts
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'reviewRevert',
            NEW.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            0
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'reviewRevert.updated',
            'reviewRevert',
            NEW.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'reviewRevert'
                  AND resource_id = NEW.id
            ),
            0,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_review_reverts_delete
    AFTER DELETE ON review_reverts
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'reviewRevert',
            OLD.id,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            1
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'reviewRevert.deleted',
            'reviewRevert',
            OLD.id,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'reviewRevert'
                  AND resource_id = OLD.id
            ),
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_media_assets_insert
    AFTER INSERT ON media_assets
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'media',
            NEW.hash,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            0
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'media.created',
            'media',
            NEW.hash,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'media'
                  AND resource_id = NEW.hash
            ),
            0,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_media_assets_update
    AFTER UPDATE ON media_assets
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'media',
            NEW.hash,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            0
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'media.updated',
            'media',
            NEW.hash,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'media'
                  AND resource_id = NEW.hash
            ),
            0,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    CREATE TRIGGER IF NOT EXISTS api_track_media_assets_delete
    AFTER DELETE ON media_assets
    BEGIN
        INSERT INTO api_transaction_context (
            singleton, transaction_id, occurred_at, is_implicit
        )
        SELECT
            1,
            lower(
        hex(randomblob(4)) || '-' ||
        hex(randomblob(2)) || '-' ||
        '4' || substr(hex(randomblob(2)), 2) || '-' ||
        substr('89ab', abs(random()) % 4 + 1, 1) ||
        substr(hex(randomblob(2)), 2) || '-' ||
        hex(randomblob(6))
    ),
            CAST(strftime('%s', 'now') AS REAL),
            1
        WHERE NOT EXISTS (
            SELECT 1 FROM api_transaction_context WHERE singleton = 1
        );

        INSERT INTO resource_revisions (
            resource_type, resource_id, revision, updated_at, is_deleted
        ) VALUES (
            'media',
            OLD.hash,
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1),
            1
        )
        ON CONFLICT(resource_type, resource_id) DO UPDATE SET
            revision = resource_revisions.revision + 1,
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted;

        INSERT INTO api_changes (
            transaction_id,
            sequence,
            event_type,
            resource_type,
            resource_id,
            revision,
            is_tombstone,
            occurred_at
        ) VALUES (
            (SELECT transaction_id FROM api_transaction_context WHERE singleton = 1),
            COALESCE((
                SELECT MAX(sequence) + 1
                FROM api_changes
                WHERE transaction_id = (
                    SELECT transaction_id
                    FROM api_transaction_context
                    WHERE singleton = 1
                )
            ), 0),
            'media.deleted',
            'media',
            OLD.hash,
            (
                SELECT revision
                FROM resource_revisions
                WHERE resource_type = 'media'
                  AND resource_id = OLD.hash
            ),
            1,
            (SELECT occurred_at FROM api_transaction_context WHERE singleton = 1)
        );

        DELETE FROM api_transaction_context
        WHERE singleton = 1 AND is_implicit = 1;
    END;

    """
