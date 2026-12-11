import CloudKit
import Foundation
import NeoAnkiApplication
import SQLite3

/// Row-level sync bookkeeping owned by one `SyncMetadataStore` actor.
///
/// Releases through 1.0.708 rewrote one property list holding the whole
/// acknowledged history and every queue on each change. On large libraries
/// that file exceeded 100 MB and was rewritten several times per review
/// (macOS disk-write reports measured up to 93 MB/s). Here a small checkpoint,
/// the ordered queues, the confirmation sets, and the acknowledged history are
/// separate rows. Each store change is one SQLite transaction that writes only
/// the rows that changed, so queue and history updates stay atomic with their
/// checkpoint without rewriting unrelated data.
final class IndexedSyncMetadata {
    enum List: Int32, CaseIterable { case staged = 1, pending = 2, issues = 3, conflictCopies = 4 }
    enum KeySet: Int32, CaseIterable { case confirmation = 1, prioritized = 2 }

    /// The scalar part of `SyncMetadata`. The `has…` flags keep the
    /// difference between an absent optional collection and an empty one;
    /// for example, absent `prioritizedCardKeys` asks the store to derive it.
    struct Checkpoint: Codable {
        var engineState: CKSyncEngine.State.Serialization?
        var libraryZoneChangeToken: Data?
        var deviceID: String
        var outboundCursor: Int64
        var didCreateInitialBackup: Bool?
        var didCompleteInitialMerge: Bool?
        var hasPendingOutbound: Bool
        var hasResolvedConflictCopies: Bool
        var hasInboundNeedingConfirmation: Bool
        var hasPrioritizedCardKeys: Bool
    }

    struct Row<Value> {
        var position: Int64
        var value: Value
    }

    struct Snapshot {
        var checkpoint: Checkpoint
        var checkpointBytes: Data
        var staged: [Row<SyncRecordEnvelope>]
        var pending: [Row<SyncRecordEnvelope>]
        var issues: [Row<SyncIssue>]
        var conflictCopies: [Row<SyncConflictCopy>]
        var confirmation: Set<String>
        var prioritized: Set<String>
    }

    /// One store change. Empty commits are skipped by the caller.
    struct Commit {
        var checkpoint: Data?
        var clearedLists: Set<List> = []
        var deletedRows: [(List, Int64)] = []
        var insertedRows: [(List, Int64, Data)] = []
        var removedKeys: [(KeySet, String)] = []
        var addedKeys: [(KeySet, String)] = []
        var baseline: [(key: String, flags: Int64, record: Data)] = []

        var isEmpty: Bool {
            checkpoint == nil && clearedLists.isEmpty && deletedRows.isEmpty && insertedRows.isEmpty
                && removedKeys.isEmpty && addedKeys.isEmpty && baseline.isEmpty
        }

        /// Encoded bytes this change hands to SQLite (excluding page overhead).
        var payloadBytes: Int {
            (checkpoint?.count ?? 0) + insertedRows.reduce(0) { $0 + $1.2.count }
                + addedKeys.reduce(0) { $0 + $1.1.utf8.count }
                + baseline.reduce(0) { $0 + $1.record.count + $1.key.utf8.count }
        }
    }

    /// A row of a resumable legacy migration, in a deterministic order.
    enum MigrationRow {
        case baseline(key: String, flags: Int64, record: Data)
        case row(List, Int64, Data)
        case key(KeySet, String)
    }

    static let schemaVersion: Int32 = 1
    static let positionSpacing: Int64 = 1 << 20

    private let database: OpaquePointer
    let url: URL
    private var statements: [String: OpaquePointer] = [:]
    let encoder: PropertyListEncoder = {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return encoder
    }()
    let decoder = PropertyListDecoder()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        self.url = url
        var connection: OpaquePointer?
        let code = sqlite3_open_v2(url.path(percentEncoded: false), &connection,
                                  SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard code == SQLITE_OK, let connection else {
            if let connection { sqlite3_close(connection) }
            throw failure(code)
        }
        database = connection
        do {
            sqlite3_busy_timeout(database, 3_000)
            // WAL appends one frame per changed page and needs a single fsync
            // per commit. FULL keeps each commit durable before the caller
            // makes the CloudKit request that depends on it.
            try execute("""
                PRAGMA trusted_schema = OFF;
                PRAGMA journal_mode = WAL;
                PRAGMA synchronous = FULL;
                PRAGMA journal_size_limit = 4194304;
                """)
            try execute("""
                CREATE TABLE IF NOT EXISTS meta(
                    name TEXT PRIMARY KEY NOT NULL, value BLOB NOT NULL
                ) WITHOUT ROWID;
                CREATE TABLE IF NOT EXISTS baseline(
                    key TEXT PRIMARY KEY NOT NULL, flags INTEGER NOT NULL, record BLOB NOT NULL
                ) WITHOUT ROWID;
                CREATE TABLE IF NOT EXISTS entries(
                    list INTEGER NOT NULL, position INTEGER NOT NULL, value BLOB NOT NULL,
                    PRIMARY KEY(list, position)
                ) WITHOUT ROWID;
                CREATE TABLE IF NOT EXISTS keys(
                    keyset INTEGER NOT NULL, key TEXT NOT NULL, PRIMARY KEY(keyset, key)
                ) WITHOUT ROWID;
                """)
            // Opening an existing store must not write: setting the version
            // again would change the file, and its modification time tells a
            // downgraded release's newer legacy file apart.
            if try userVersion() != Self.schemaVersion { try execute("PRAGMA user_version = \(Self.schemaVersion);") }
        } catch {
            sqlite3_close(database)
            throw error
        }
    }

    deinit {
        for statement in statements.values { sqlite3_finalize(statement) }
        sqlite3_close(database)
    }

    // MARK: Reading

    private func userVersion() throws -> Int32 {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA user_version;", -1, &statement, nil) == SQLITE_OK, let statement
        else { throw failure(sqlite3_errcode(database)) }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw failure(sqlite3_errcode(database)) }
        return sqlite3_column_int(statement, 0)
    }

    /// Changes whenever another connection commits to this database.
    func dataVersion() throws -> Int64 {
        let statement = try prepared("PRAGMA data_version;")
        defer { sqlite3_reset(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw failure(sqlite3_errcode(database)) }
        return sqlite3_column_int64(statement, 0)
    }

    func hasCheckpoint() throws -> Bool { try meta("checkpoint") != nil }

    func snapshot() throws -> Snapshot? {
        guard let bytes = try meta("checkpoint") else { return nil }
        let checkpoint = try decoder.decode(Checkpoint.self, from: bytes)
        return Snapshot(
            checkpoint: checkpoint, checkpointBytes: bytes,
            staged: try rows(.staged), pending: try rows(.pending),
            issues: try rows(.issues), conflictCopies: try rows(.conflictCopies),
            confirmation: try keys(.confirmation), prioritized: try keys(.prioritized))
    }

    private func rows<Value: Decodable>(_ list: List) throws -> [Row<Value>] {
        let statement = try prepared("SELECT position, value FROM entries WHERE list = ? ORDER BY position;")
        defer { sqlite3_reset(statement) }
        try check(sqlite3_bind_int(statement, 1, list.rawValue))
        var result: [Row<Value>] = []
        while true {
            let code = sqlite3_step(statement)
            guard code == SQLITE_ROW else {
                guard code == SQLITE_DONE else { throw failure(code) }
                return result
            }
            result.append(Row(position: sqlite3_column_int64(statement, 0),
                              value: try decoder.decode(Value.self, from: blob(statement, column: 1))))
        }
    }

    private func keys(_ set: KeySet) throws -> Set<String> {
        let statement = try prepared("SELECT key FROM keys WHERE keyset = ?;")
        defer { sqlite3_reset(statement) }
        try check(sqlite3_bind_int(statement, 1, set.rawValue))
        var result = Set<String>()
        while true {
            let code = sqlite3_step(statement)
            guard code == SQLITE_ROW else {
                guard code == SQLITE_DONE else { throw failure(code) }
                return result
            }
            result.insert(String(cString: sqlite3_column_text(statement, 0)))
        }
    }

    func baseline(for keys: some Sequence<String>) throws -> [String: SyncRecordEnvelope] {
        let statement = try prepared("SELECT record FROM baseline WHERE key = ?;")
        var records: [String: SyncRecordEnvelope] = [:]
        for key in keys {
            defer { sqlite3_reset(statement) }
            try bind(key, at: 1, to: statement)
            switch sqlite3_step(statement) {
            case SQLITE_ROW: records[key] = try decoder.decode(SyncRecordEnvelope.self, from: blob(statement, column: 0))
            case SQLITE_DONE: break
            case let code: throw failure(code)
            }
        }
        return records
    }

    /// Every acknowledged key with its summary flags. Reads no record bodies.
    func baselineFlags() throws -> [String: Int64] {
        let statement = try prepared("SELECT key, flags FROM baseline;")
        defer { sqlite3_reset(statement) }
        var result: [String: Int64] = [:]
        while true {
            let code = sqlite3_step(statement)
            guard code == SQLITE_ROW else {
                guard code == SQLITE_DONE else { throw failure(code) }
                return result
            }
            result[String(cString: sqlite3_column_text(statement, 0))] = sqlite3_column_int64(statement, 1)
        }
    }

    func allBaseline() throws -> [String: SyncRecordEnvelope] {
        let statement = try prepared("SELECT key, record FROM baseline;")
        defer { sqlite3_reset(statement) }
        var result: [String: SyncRecordEnvelope] = [:]
        while true {
            let code = sqlite3_step(statement)
            guard code == SQLITE_ROW else {
                guard code == SQLITE_DONE else { throw failure(code) }
                return result
            }
            result[String(cString: sqlite3_column_text(statement, 0))] =
                try decoder.decode(SyncRecordEnvelope.self, from: blob(statement, column: 1))
        }
    }

    func count(_ table: String) throws -> Int {
        let statement = try prepared("SELECT COUNT(*) FROM \(table);")
        defer { sqlite3_reset(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw failure(sqlite3_errcode(database)) }
        return Int(sqlite3_column_int64(statement, 0))
    }

    // MARK: Writing

    /// Another connection committed after the change was computed.
    struct ConcurrentChange: Error {}

    /// Applies one store change atomically. `beforeCommit` runs inside the
    /// transaction; throwing from it rolls the whole change back.
    ///
    /// A change is a diff against the rows read at `expectedDataVersion`.
    /// If another connection to this file committed in between, that diff
    /// no longer describes the stored rows, so nothing is written and
    /// `ConcurrentChange` is thrown. The check runs under the write lock.
    func apply(_ change: Commit, expectedDataVersion: Int64? = nil, beforeCommit: () throws -> Void) throws {
        try transaction {
            if let expectedDataVersion, try dataVersion() != expectedDataVersion { throw ConcurrentChange() }
            try write(change)
            try beforeCommit()
        }
    }

    private func write(_ change: Commit) throws {
        if let checkpoint = change.checkpoint { try setMeta("checkpoint", checkpoint) }
        if !change.clearedLists.isEmpty {
            let statement = try prepared("DELETE FROM entries WHERE list = ?;")
            for list in change.clearedLists {
                defer { sqlite3_reset(statement) }
                try check(sqlite3_bind_int(statement, 1, list.rawValue))
                try stepDone(statement)
            }
        }
        if !change.deletedRows.isEmpty {
            let statement = try prepared("DELETE FROM entries WHERE list = ? AND position = ?;")
            for (list, position) in change.deletedRows {
                defer { sqlite3_reset(statement) }
                try check(sqlite3_bind_int(statement, 1, list.rawValue))
                try check(sqlite3_bind_int64(statement, 2, position))
                try stepDone(statement)
            }
        }
        for (list, position, value) in change.insertedRows { try insertRow(list, position, value) }
        if !change.removedKeys.isEmpty {
            let statement = try prepared("DELETE FROM keys WHERE keyset = ? AND key = ?;")
            for (set, key) in change.removedKeys {
                defer { sqlite3_reset(statement) }
                try check(sqlite3_bind_int(statement, 1, set.rawValue))
                try bind(key, at: 2, to: statement)
                try stepDone(statement)
            }
        }
        for (set, key) in change.addedKeys { try insertKey(set, key) }
        for entry in change.baseline { try upsertBaseline(key: entry.key, flags: entry.flags, record: entry.record) }
    }

    private func insertRow(_ list: List, _ position: Int64, _ value: Data) throws {
        let statement = try prepared("INSERT INTO entries(list, position, value) VALUES(?, ?, ?);")
        defer { sqlite3_reset(statement) }
        try check(sqlite3_bind_int(statement, 1, list.rawValue))
        try check(sqlite3_bind_int64(statement, 2, position))
        try bind(value, at: 3, to: statement)
        try stepDone(statement)
    }

    private func insertKey(_ set: KeySet, _ key: String) throws {
        let statement = try prepared("INSERT OR IGNORE INTO keys(keyset, key) VALUES(?, ?);")
        defer { sqlite3_reset(statement) }
        try check(sqlite3_bind_int(statement, 1, set.rawValue))
        try bind(key, at: 2, to: statement)
        try stepDone(statement)
    }

    private func upsertBaseline(key: String, flags: Int64, record: Data) throws {
        let statement = try prepared("""
            INSERT INTO baseline(key, flags, record) VALUES(?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET flags = excluded.flags, record = excluded.record;
            """)
        defer { sqlite3_reset(statement) }
        try bind(key, at: 1, to: statement)
        try check(sqlite3_bind_int64(statement, 2, flags))
        try bind(record, at: 3, to: statement)
        try stepDone(statement)
    }

    // MARK: Resumable legacy migration

    /// Forgets every row so a newer legacy file (written by an older release
    /// after a downgrade) can be converted again. The legacy file is the
    /// source of truth until that conversion commits.
    func discardForNewerLegacyFile() throws {
        try transaction {
            try execute("DELETE FROM baseline; DELETE FROM entries; DELETE FROM keys; DELETE FROM meta;")
        }
    }

    struct MigrationProgress: Codable, Equatable {
        /// Identifies the legacy file being converted (inode, size, mtime).
        var source: String
        /// Rows of the deterministic migration plan already committed.
        var committedRows: Int
    }

    func migrationProgress() throws -> MigrationProgress? {
        try meta("migration").map { try decoder.decode(MigrationProgress.self, from: $0) }
    }

    /// Starts over for a different source file. Never called once a
    /// checkpoint exists, so it cannot discard migrated state.
    func beginMigration(source: String) throws -> Int {
        if let progress = try migrationProgress(), progress.source == source { return progress.committedRows }
        try transaction {
            guard try meta("checkpoint") == nil else { throw failure(SQLITE_MISUSE) }
            try execute("DELETE FROM baseline; DELETE FROM entries; DELETE FROM keys;")
            try setMeta("migration", encoder.encode(MigrationProgress(source: source, committedRows: 0)))
        }
        return 0
    }

    /// Commits one chunk of the plan together with the progress marker, so an
    /// interrupted migration resumes after the last committed chunk.
    func migrate(_ rows: ArraySlice<MigrationRow>, source: String, committedRows: Int,
                 beforeCommit: () throws -> Void) throws {
        try transaction {
            guard try migrationProgress()?.source == source else { throw failure(SQLITE_MISUSE) }
            for row in rows {
                switch row {
                case let .baseline(key, flags, record): try upsertBaseline(key: key, flags: flags, record: record)
                case let .row(list, position, value): try insertRow(list, position, value)
                case let .key(set, key): try insertKey(set, key)
                }
            }
            try setMeta("migration", encoder.encode(MigrationProgress(source: source, committedRows: committedRows)))
            try beforeCommit()
        }
    }

    /// Writes the checkpoint after verifying every planned row is present.
    /// Until this commits, the legacy file remains the source of truth.
    func finishMigration(checkpoint: Data, source: String, expected: (baseline: Int, rows: Int, keys: Int),
                         beforeCommit: () throws -> Void) throws {
        try transaction {
            guard try migrationProgress()?.source == source else { throw failure(SQLITE_MISUSE) }
            guard try count("baseline") == expected.baseline, try count("entries") == expected.rows,
                  try count("keys") == expected.keys else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [
                    NSLocalizedDescriptionKey: "The converted sync checkpoint did not match the original.",
                ])
            }
            try setMeta("checkpoint", checkpoint)
            try deleteMeta("migration")
            try beforeCommit()
        }
    }

    // MARK: SQLite helpers

    private func meta(_ name: String) throws -> Data? {
        let statement = try prepared("SELECT value FROM meta WHERE name = ?;")
        defer { sqlite3_reset(statement) }
        try bind(name, at: 1, to: statement)
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return try blob(statement, column: 0)
        case SQLITE_DONE: return nil
        case let code: throw failure(code)
        }
    }

    private func setMeta(_ name: String, _ value: Data) throws {
        let statement = try prepared("""
            INSERT INTO meta(name, value) VALUES(?, ?) ON CONFLICT(name) DO UPDATE SET value = excluded.value;
            """)
        defer { sqlite3_reset(statement) }
        try bind(name, at: 1, to: statement)
        try bind(value, at: 2, to: statement)
        try stepDone(statement)
    }

    private func deleteMeta(_ name: String) throws {
        let statement = try prepared("DELETE FROM meta WHERE name = ?;")
        defer { sqlite3_reset(statement) }
        try bind(name, at: 1, to: statement)
        try stepDone(statement)
    }

    private func transaction(_ work: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE;")
        do {
            try work()
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    private func execute(_ sql: String) throws {
        try check(sqlite3_exec(database, sql, nil, nil, nil))
    }

    private func prepared(_ sql: String) throws -> OpaquePointer {
        if let statement = statements[sql] { return statement }
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v3(database, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &statement, nil)
        guard code == SQLITE_OK, let statement else { throw failure(code) }
        statements[sql] = statement
        return statement
    }

    private func bind(_ text: String, at index: Int32, to statement: OpaquePointer) throws {
        try text.withCString {
            try check(sqlite3_bind_text64(statement, index, $0, UInt64(strlen($0)), transient, UInt8(SQLITE_UTF8)))
        }
    }

    private func bind(_ data: Data, at index: Int32, to statement: OpaquePointer) throws {
        try data.withUnsafeBytes {
            // A zero-length blob still needs a non-null pointer to stay a blob.
            let pointer = $0.baseAddress ?? UnsafeRawPointer(bitPattern: 1)
            try check(sqlite3_bind_blob64(statement, index, pointer, UInt64($0.count), transient))
        }
    }

    private func blob(_ statement: OpaquePointer, column: Int32) throws -> Data {
        let count = Int(sqlite3_column_bytes(statement, column))
        guard count > 0 else { return Data() }
        guard let bytes = sqlite3_column_blob(statement, column) else { throw failure(SQLITE_CORRUPT) }
        return Data(bytes: bytes, count: count)
    }

    private func stepDone(_ statement: OpaquePointer) throws {
        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE else { throw failure(code) }
    }

    private func check(_ code: Int32) throws {
        guard code == SQLITE_OK else { throw failure(code) }
    }
}

private func failure(_ code: Int32) -> CocoaError {
    CocoaError(.fileWriteUnknown, userInfo: [
        NSLocalizedDescriptionKey: "Could not read or write the sync checkpoint: \(String(cString: sqlite3_errstr(code))).",
    ])
}
