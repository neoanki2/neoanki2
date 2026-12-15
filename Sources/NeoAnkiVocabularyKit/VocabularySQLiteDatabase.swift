import Foundation
import SQLite3

final class VocabularySQLiteDatabase: @unchecked Sendable {
    static let applicationID: Int32 = 0x4E564F43 // NVOC

    /// The database of each pack format version, which `PRAGMA user_version` records and the
    /// manifest's database SHA-256 covers.
    enum Layout: Int, Sendable, CaseIterable {
        /// Format 1: entry JSON in a WITHOUT ROWID `entries` table and every form in `entry_forms`.
        case plain = 1
        /// Format 2: compact payloads (`VocabularyPayloadCodec`) in a rowid `entries` table, one
        /// `lookup` row per distinct search key of an entry, and the payloads' shared tables.
        case compact = 2
    }

    private var handle: OpaquePointer?
    /// Known after `createSchema(layout:)` or `validateSchema()`.
    private(set) var layout: Layout?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let payloadLock = NSLock()
    private var payloadDecoder: PayloadDecoder?
    private var nextEntry: Int64 = 1

    // Format 2. Search keys live in `lookup` alone; a form's text stays in the payload.
    // `lookup.language` is empty when the form has no language or the entry's own, and
    // `headword` is 1 when the key is the canonical form's.
    private static let compactEntriesTableSQL = """
    CREATE TABLE entries(
        entry INTEGER PRIMARY KEY,
        id TEXT NOT NULL UNIQUE,
        language TEXT NOT NULL,
        canonical TEXT NOT NULL,
        frequency REAL,
        payload BLOB NOT NULL
    )
    """
    private static let lookupTableSQL = """
    CREATE TABLE lookup(
        search_key TEXT NOT NULL,
        entry INTEGER NOT NULL,
        language TEXT NOT NULL,
        headword INTEGER NOT NULL,
        PRIMARY KEY(search_key, entry, language)
    ) WITHOUT ROWID
    """
    private static let stringsTableSQL = """
    CREATE TABLE strings(
        id INTEGER PRIMARY KEY,
        value TEXT NOT NULL
    )
    """
    private static let sourcesTableSQL = """
    CREATE TABLE sources(
        id INTEGER PRIMARY KEY,
        fields TEXT NOT NULL,
        url_prefix TEXT
    )
    """
    private static let codecTableSQL = """
    CREATE TABLE codec(
        dictionary BLOB NOT NULL
    )
    """

    // Format 1.

    private static let entriesTableSQL = """
    CREATE TABLE entries(
        id TEXT PRIMARY KEY NOT NULL,
        language TEXT NOT NULL,
        canonical TEXT NOT NULL,
        search_key TEXT NOT NULL,
        frequency REAL,
        payload BLOB NOT NULL
    ) WITHOUT ROWID
    """
    private static let formsTableSQL = """
    CREATE TABLE entry_forms(
        entry_id TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
        ordinal INTEGER NOT NULL,
        language TEXT,
        value TEXT NOT NULL,
        search_key TEXT NOT NULL,
        PRIMARY KEY(entry_id, ordinal)
    ) WITHOUT ROWID
    """
    private static let entriesIndexSQL =
        "CREATE INDEX entries_search_key_idx ON entries(search_key, language, canonical)"
    private static let formsIndexSQL =
        "CREATE INDEX entry_forms_search_key_idx ON entry_forms(search_key, language, entry_id)"

    init(url: URL, readOnly: Bool) throws {
        var database: OpaquePointer?
        let flags: Int32 = readOnly
            // Callers check for symlinks before opening the database.
            // Apple's SQLite build rejects OPEN_NOFOLLOW even for an existing regular file.
            ? SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_URI
            // The compiler creates this file inside a fresh private staging directory. Apple's
            // SQLite rejects NOFOLLOW for a not-yet-created file, so it is intentionally omitted.
            : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let filename = readOnly
            ? url.absoluteString + "?mode=ro&immutable=1"
            : url.path(percentEncoded: false)
        let code = sqlite3_open_v2(filename, &database, flags, nil)
        guard code == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            throw VocabularyPackError.databaseFailure(String(cString: sqlite3_errstr(code)))
        }
        handle = database
        _ = sqlite3_extended_result_codes(database, 1)
        _ = sqlite3_limit(database, SQLITE_LIMIT_LENGTH, 16_000_000)
        _ = sqlite3_limit(database, SQLITE_LIMIT_SQL_LENGTH, 100_000)
        _ = sqlite3_limit(database, SQLITE_LIMIT_COLUMN, 64)
        _ = sqlite3_limit(database, SQLITE_LIMIT_EXPR_DEPTH, 100)
        _ = sqlite3_limit(database, SQLITE_LIMIT_COMPOUND_SELECT, 8)
        _ = sqlite3_limit(database, SQLITE_LIMIT_VARIABLE_NUMBER, 16)
        _ = sqlite3_limit(database, SQLITE_LIMIT_ATTACHED, 0)
        do {
            try execute("PRAGMA trusted_schema = OFF;")
            try execute("PRAGMA foreign_keys = ON;")
            if readOnly { try execute("PRAGMA query_only = ON;") }
        } catch {
            sqlite3_close(database)
            handle = nil
            throw error
        }
    }

    deinit {
        if let handle { sqlite3_close(handle) }
    }

    func close() throws {
        guard let handle else { return }
        let code = sqlite3_close(handle)
        guard code == SQLITE_OK else { throw sqliteError(code) }
        self.handle = nil
    }

    func createSchema(layout: Layout) throws {
        let tables = switch layout {
        case .plain: [Self.entriesTableSQL, Self.formsTableSQL, Self.entriesIndexSQL, Self.formsIndexSQL]
        case .compact: [Self.compactEntriesTableSQL, Self.lookupTableSQL, Self.stringsTableSQL,
                        Self.sourcesTableSQL, Self.codecTableSQL]
        }
        try execute("""
        PRAGMA journal_mode = DELETE;
        PRAGMA synchronous = FULL;
        PRAGMA application_id = \(Self.applicationID);
        PRAGMA user_version = \(layout.rawValue);
        \(tables.map { $0 + ";" }.joined(separator: "\n"))
        """)
        self.layout = layout
    }

    func setMaximumDatabaseBytes(_ maximumBytes: Int64) throws {
        guard maximumBytes > 0 else {
            throw VocabularyPackError.limitExceeded("database byte limit must be positive")
        }
        let pageSize = try scalarInt("PRAGMA page_size;")
        guard pageSize > 0 else {
            throw VocabularyPackError.databaseFailure("SQLite reported an invalid page size.")
        }
        let maximumPages = maximumBytes / pageSize
        guard maximumPages > 0 else {
            throw VocabularyPackError.limitExceeded("database byte limit is smaller than one SQLite page")
        }
        let appliedPages = try scalarInt("PRAGMA max_page_count = \(maximumPages);")
        guard appliedPages <= maximumPages else {
            throw VocabularyPackError.limitExceeded("database schema already exceeds byte limit")
        }
    }

    func begin() throws { try execute("BEGIN IMMEDIATE;") }
    func commit() throws { try execute("COMMIT;") }
    func rollback() { try? execute("ROLLBACK;") }

    /// Adds an entry. A format 2 database holds its JSON until `encodePayloads(tables:)`.
    func insert(_ entry: LexicalEntry, encoded: Data) throws {
        if try requireLayout() == .compact { return try insertCompact(entry, encoded: encoded) }
        let sql = "INSERT INTO entries(id, language, canonical, search_key, frequency, payload) VALUES(?, ?, ?, ?, ?, ?);"
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bindText(entry.id, at: 1, to: statement)
        try bindText(entry.language, at: 2, to: statement)
        try bindText(entry.canonicalForm.text.value, at: 3, to: statement)
        try bindText(VocabularySearchKey.make(entry.canonicalForm.text.value), at: 4, to: statement)
        if let frequency = entry.frequency {
            guard sqlite3_bind_double(statement, 5, frequency) == SQLITE_OK else { throw sqliteError() }
        } else {
            guard sqlite3_bind_null(statement, 5) == SQLITE_OK else { throw sqliteError() }
        }
        try bindBlob(encoded, at: 6, to: statement)
        let code = sqlite3_step(statement)
        if code & 0xFF == SQLITE_CONSTRAINT {
            throw VocabularyPackError.duplicateEntryID(entry.id)
        }
        guard code == SQLITE_DONE else { throw sqliteError(code) }

        let forms = [entry.canonicalForm] + entry.forms
        let formSQL = "INSERT INTO entry_forms(entry_id, ordinal, language, value, search_key) VALUES(?, ?, ?, ?, ?);"
        let formStatement = try prepare(formSQL)
        defer { sqlite3_finalize(formStatement) }
        for (ordinal, form) in forms.enumerated() {
            sqlite3_reset(formStatement)
            sqlite3_clear_bindings(formStatement)
            try bindText(entry.id, at: 1, to: formStatement)
            guard sqlite3_bind_int64(formStatement, 2, Int64(ordinal)) == SQLITE_OK else { throw sqliteError() }
            if let language = form.text.language {
                try bindText(language, at: 3, to: formStatement)
            } else {
                guard sqlite3_bind_null(formStatement, 3) == SQLITE_OK else { throw sqliteError() }
            }
            try bindText(form.text.value, at: 4, to: formStatement)
            try bindText(VocabularySearchKey.make(form.text.value), at: 5, to: formStatement)
            guard sqlite3_step(formStatement) == SQLITE_DONE else { throw sqliteError() }
        }
    }

    private func insertCompact(_ entry: LexicalEntry, encoded: Data) throws {
        let number = nextEntry
        let statement = try prepare("INSERT INTO entries(entry, id, language, canonical, frequency, payload) VALUES(?, ?, ?, ?, ?, ?);")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_int64(statement, 1, number) == SQLITE_OK else { throw sqliteError() }
        try bindText(entry.id, at: 2, to: statement)
        try bindText(entry.language, at: 3, to: statement)
        try bindText(entry.canonicalForm.text.value, at: 4, to: statement)
        if let frequency = entry.frequency {
            guard sqlite3_bind_double(statement, 5, frequency) == SQLITE_OK else { throw sqliteError() }
        } else {
            guard sqlite3_bind_null(statement, 5) == SQLITE_OK else { throw sqliteError() }
        }
        try bindBlob(encoded, at: 6, to: statement)
        let code = sqlite3_step(statement)
        if code & 0xFF == SQLITE_CONSTRAINT { throw VocabularyPackError.duplicateEntryID(entry.id) }
        guard code == SQLITE_DONE else { throw sqliteError(code) }
        nextEntry += 1

        // One row per distinct key and language, as format 1's rows matched.
        struct Key: Hashable { let searchKey: String; let language: String }
        var keys: [Key: Bool] = [:]
        var order: [Key] = []
        for (ordinal, form) in ([entry.canonicalForm] + entry.forms).enumerated() {
            let language = form.text.language.flatMap { $0 == entry.language ? nil : $0 } ?? ""
            let key = Key(searchKey: VocabularySearchKey.make(form.text.value), language: language)
            if keys[key] == nil { order.append(key) }
            keys[key] = keys[key] == true || ordinal == 0
        }
        let lookup = try prepare("INSERT INTO lookup(search_key, entry, language, headword) VALUES(?, ?, ?, ?);")
        defer { sqlite3_finalize(lookup) }
        for key in order {
            sqlite3_reset(lookup)
            try bindText(key.searchKey, at: 1, to: lookup)
            guard sqlite3_bind_int64(lookup, 2, number) == SQLITE_OK else { throw sqliteError() }
            try bindText(key.language, at: 3, to: lookup)
            guard sqlite3_bind_int64(lookup, 4, keys[key] == true ? 1 : 0) == SQLITE_OK else { throw sqliteError() }
            guard sqlite3_step(lookup) == SQLITE_DONE else { throw sqliteError() }
        }
    }

    /// The JSON payloads of a format 2 database being compiled, in entry order.
    func stagedPayloads(every stride: Int = 1, batch: Int = 512, _ body: ([(entry: Int64, json: Data)]) throws -> Void) throws {
        var last: Int64 = 0
        let statement = try prepare("SELECT entry, payload FROM entries WHERE entry > ? AND entry % ? = 0 ORDER BY entry LIMIT ?;")
        defer { sqlite3_finalize(statement) }
        while true {
            sqlite3_reset(statement)
            guard sqlite3_bind_int64(statement, 1, last) == SQLITE_OK,
                  sqlite3_bind_int64(statement, 2, Int64(max(stride, 1))) == SQLITE_OK,
                  sqlite3_bind_int64(statement, 3, Int64(batch)) == SQLITE_OK else { throw sqliteError() }
            var rows: [(entry: Int64, json: Data)] = []
            while true {
                let code = sqlite3_step(statement)
                if code == SQLITE_DONE { break }
                guard code == SQLITE_ROW else { throw sqliteError(code) }
                let count = Int(sqlite3_column_bytes(statement, 1))
                let bytes = sqlite3_column_blob(statement, 1)
                rows.append((sqlite3_column_int64(statement, 0), bytes.map { Data(bytes: $0, count: count) } ?? Data()))
            }
            guard let final = rows.last else { return }
            last = final.entry
            try body(rows)
        }
    }

    /// Replaces the staged JSON of a format 2 database with compact payloads and writes the
    /// tables they refer to, then rewrites the file without free pages.
    func encodePayloads(statistics: PayloadStatistics, entryCount: Int) throws {
        guard try requireLayout() == .compact else { return }
        let tables = statistics.tables()
        let encoder = PayloadEncoder(tables: tables)
        try begin()
        do {
            let string = try prepare("INSERT INTO strings(id, value) VALUES(?, ?);")
            defer { sqlite3_finalize(string) }
            for (index, value) in tables.strings.enumerated() {
                sqlite3_reset(string)
                guard sqlite3_bind_int64(string, 1, Int64(index)) == SQLITE_OK else { throw sqliteError() }
                try bindText(value, at: 2, to: string)
                guard sqlite3_step(string) == SQLITE_DONE else { throw sqliteError() }
            }
            let source = try prepare("INSERT INTO sources(id, fields, url_prefix) VALUES(?, ?, ?);")
            defer { sqlite3_finalize(source) }
            for (index, value) in tables.sources.enumerated() {
                sqlite3_reset(source)
                guard sqlite3_bind_int64(source, 1, Int64(index)) == SQLITE_OK else { throw sqliteError() }
                try bindText(value.fields, at: 2, to: source)
                if let prefix = value.urlPrefix { try bindText(prefix, at: 3, to: source) }
                else { guard sqlite3_bind_null(source, 3) == SQLITE_OK else { throw sqliteError() } }
                guard sqlite3_step(source) == SQLITE_DONE else { throw sqliteError() }
            }

            // About 2,000 evenly spaced entries, at most 4 MB, train the preset dictionary.
            var samples: [[UInt8]] = []
            var sampleBytes = 0
            try stagedPayloads(every: max(1, entryCount / 2_000)) { rows in
                for row in rows where sampleBytes < 4_000_000 {
                    let binary = encoder.encode(try PayloadJSON.parse(row.json))
                    sampleBytes += binary.count
                    samples.append(binary)
                }
            }
            let dictionary = PayloadCompression.trainDictionary(samples: samples)
            let codec = try prepare("INSERT INTO codec(dictionary) VALUES(?);")
            defer { sqlite3_finalize(codec) }
            try bindBlob(Data(dictionary), at: 1, to: codec)
            guard sqlite3_step(codec) == SQLITE_DONE else { throw sqliteError() }

            let deflater = try PayloadCompression.Deflater(dictionary: dictionary)
            let update = try prepare("UPDATE entries SET payload = ? WHERE entry = ?;")
            defer { sqlite3_finalize(update) }
            try stagedPayloads { rows in
                for row in rows {
                    let payload = try deflater.deflate(encoder.encode(try PayloadJSON.parse(row.json)))
                    sqlite3_reset(update)
                    try bindBlob(Data(payload), at: 1, to: update)
                    guard sqlite3_bind_int64(update, 2, row.entry) == SQLITE_OK else { throw sqliteError() }
                    guard sqlite3_step(update) == SQLITE_DONE else { throw sqliteError() }
                }
            }
            try commit()
        } catch {
            rollback()
            throw error
        }
        // VACUUM works through one attached copy; readers keep attachments disabled.
        _ = sqlite3_limit(handle, SQLITE_LIMIT_ATTACHED, 1)
        defer { _ = sqlite3_limit(handle, SQLITE_LIMIT_ATTACHED, 0) }
        try execute("VACUUM;")
    }

    func validateForReading(expectedEntries: Int, layout expected: Layout) throws {
        try validateSchema()
        guard layout == expected else {
            throw VocabularyPackError.invalidPackage("Database layout does not match the manifest format.")
        }
        guard try scalarText("PRAGMA quick_check(1);") == "ok" else {
            throw VocabularyPackError.invalidPackage("SQLite integrity check failed.")
        }
        guard try scalarInt("SELECT COUNT(*) FROM entries;") == Int64(expectedEntries) else {
            throw VocabularyPackError.invalidPackage("Manifest entry count does not match database.")
        }
    }

    func validateSchema() throws {
        guard try scalarInt("PRAGMA application_id;") == Int64(Self.applicationID) else {
            throw VocabularyPackError.invalidPackage("Unexpected SQLite application ID.")
        }
        let version = try scalarInt("PRAGMA user_version;")
        guard let layout = Layout(rawValue: Int(clamping: version)) else {
            throw VocabularyPackError.unsupportedVersion(Int(clamping: version))
        }
        switch layout {
        case .plain: try validatePlainSchema()
        case .compact: try validateCompactSchema()
        }
        self.layout = layout
    }

    private func validateCompactSchema() throws {
        guard try schemaObjects() == ["table:codec", "table:entries", "table:lookup", "table:sources", "table:strings"] else {
            throw VocabularyPackError.invalidPackage("SQLite contains an unexpected schema.")
        }
        guard try tableColumns("entries") == [
            "entry:INTEGER:0:1", "id:TEXT:1:0", "language:TEXT:1:0", "canonical:TEXT:1:0",
            "frequency:REAL:0:0", "payload:BLOB:1:0",
        ], try tableColumns("lookup") == [
            "search_key:TEXT:1:1", "entry:INTEGER:1:2", "language:TEXT:1:3", "headword:INTEGER:1:0",
        ], try tableColumns("strings") == ["id:INTEGER:0:1", "value:TEXT:1:0"],
           try tableColumns("sources") == ["id:INTEGER:0:1", "fields:TEXT:1:0", "url_prefix:TEXT:0:0"],
           try tableColumns("codec") == ["dictionary:BLOB:1:0"] else {
            throw VocabularyPackError.invalidPackage("SQLite table columns do not match the pack format.")
        }
        let expectedSQL = [
            "entries": Self.compactEntriesTableSQL, "lookup": Self.lookupTableSQL, "strings": Self.stringsTableSQL,
            "sources": Self.sourcesTableSQL, "codec": Self.codecTableSQL,
        ]
        for (name, sql) in expectedSQL {
            guard normalizeSchemaSQL(try schemaSQL(name: name)) == normalizeSchemaSQL(sql) else {
                throw VocabularyPackError.invalidPackage("SQLite schema definition for \(name) is unexpected.")
            }
        }
        guard try scalarInt("SELECT COUNT(*) FROM codec;") == 1 else {
            throw VocabularyPackError.invalidPackage("SQLite payload codec is missing.")
        }
    }

    private func validatePlainSchema() throws {
        let expectedObjects = [
            "index:entries_search_key_idx",
            "index:entry_forms_search_key_idx",
            "table:entries",
            "table:entry_forms",
        ]
        guard try schemaObjects() == expectedObjects else {
            throw VocabularyPackError.invalidPackage("SQLite contains an unexpected schema.")
        }
        guard try tableColumns("entries") == [
            "id:TEXT:1:1", "language:TEXT:1:0", "canonical:TEXT:1:0",
            "search_key:TEXT:1:0", "frequency:REAL:0:0", "payload:BLOB:1:0",
        ], try tableColumns("entry_forms") == [
            "entry_id:TEXT:1:1", "ordinal:INTEGER:1:2", "language:TEXT:0:0",
            "value:TEXT:1:0", "search_key:TEXT:1:0",
        ] else {
            throw VocabularyPackError.invalidPackage("SQLite table columns do not match the pack format.")
        }
        let expectedSQL = [
            "entries": Self.entriesTableSQL,
            "entry_forms": Self.formsTableSQL,
            "entries_search_key_idx": Self.entriesIndexSQL,
            "entry_forms_search_key_idx": Self.formsIndexSQL,
        ]
        for (name, sql) in expectedSQL {
            guard normalizeSchemaSQL(try schemaSQL(name: name)) == normalizeSchemaSQL(sql) else {
                throw VocabularyPackError.invalidPackage("SQLite schema definition for \(name) is unexpected.")
            }
        }
        guard try indexKeyColumns("entries_search_key_idx") == ["search_key", "language", "canonical"],
              try indexKeyColumns("entry_forms_search_key_idx") == ["search_key", "language", "entry_id"]
        else {
            throw VocabularyPackError.invalidPackage("SQLite search indexes are malformed.")
        }
    }

    /// Checks what lookups otherwise check only for the rows they read: that every payload decodes
    /// within the limit with its references in range, and every lookup row has its entry.
    func validatePayloads(maximumEntryBytes: Int) throws {
        guard try requireLayout() == .compact else { return }
        _ = try codec()
        let statement = try prepare("SELECT payload FROM entries;")
        defer { sqlite3_finalize(statement) }
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw sqliteError(code) }
            _ = try payload(statement: statement, column: 0, maximumBytes: maximumEntryBytes)
        }
        guard try scalarInt("SELECT COUNT(*) FROM lookup WHERE entry NOT IN (SELECT entry FROM entries);") == 0 else {
            throw VocabularyPackError.invalidPackage("SQLite lookup refers to a missing entry.")
        }
    }

    /// Every entry's JSON, one row at a time: in the order the compiler numbered them (format 2),
    /// or by ID (format 1, which does not record the order).
    func forEachEntryJSON(maximumEntryBytes: Int, _ body: (Data) throws -> Void) throws {
        let order = try requireLayout() == .compact ? "entry" : "id"
        let statement = try prepare("SELECT payload FROM entries ORDER BY \(order);")
        defer { sqlite3_finalize(statement) }
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return }
            guard code == SQLITE_ROW else { throw sqliteError(code) }
            try body(try payload(statement: statement, column: 0, maximumBytes: maximumEntryBytes))
        }
    }

    private func requireLayout() throws -> Layout {
        guard let layout else { throw VocabularyPackError.databaseFailure("Schema is not validated.") }
        return layout
    }

    /// The pack's payload tables, read and checked once.
    private func codec() throws -> PayloadDecoder {
        payloadLock.lock()
        defer { payloadLock.unlock() }
        if let payloadDecoder { return payloadDecoder }
        var strings: [String] = []
        let stringRows = try prepare("SELECT id, value FROM strings ORDER BY id;")
        defer { sqlite3_finalize(stringRows) }
        while true {
            let code = sqlite3_step(stringRows)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW, sqlite3_column_int64(stringRows, 0) == Int64(strings.count),
                  strings.count < VocabularyPayloadCodec.maximumStrings,
                  sqlite3_column_bytes(stringRows, 1) <= Int32(VocabularyPayloadCodec.maximumStringBytes),
                  let text = sqlite3_column_text(stringRows, 1) else {
                throw VocabularyPackError.invalidPackage("SQLite payload strings are malformed.")
            }
            strings.append(String(cString: text))
        }
        var sources: [(fields: String, urlPrefix: String?)] = []
        let sourceRows = try prepare("SELECT id, fields, url_prefix FROM sources ORDER BY id;")
        defer { sqlite3_finalize(sourceRows) }
        while true {
            let code = sqlite3_step(sourceRows)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW, sqlite3_column_int64(sourceRows, 0) == Int64(sources.count),
                  sources.count < VocabularyPayloadCodec.maximumSources,
                  sqlite3_column_bytes(sourceRows, 1) <= Int32(VocabularyPayloadCodec.maximumSourceFieldsBytes),
                  sqlite3_column_bytes(sourceRows, 2) <= Int32(VocabularyPayloadCodec.maximumSourceURLPrefixBytes),
                  let fields = sqlite3_column_text(sourceRows, 1) else {
                throw VocabularyPackError.invalidPackage("SQLite payload sources are malformed.")
            }
            sources.append((String(cString: fields), sqlite3_column_text(sourceRows, 2).map { String(cString: $0) }))
        }
        let dictionaryRow = try prepare("SELECT dictionary FROM codec LIMIT 1;")
        defer { sqlite3_finalize(dictionaryRow) }
        guard sqlite3_step(dictionaryRow) == SQLITE_ROW,
              sqlite3_column_bytes(dictionaryRow, 0) <= Int32(VocabularyPayloadCodec.maximumDictionaryBytes) else {
            throw VocabularyPackError.invalidPackage("SQLite payload codec is malformed.")
        }
        let count = Int(sqlite3_column_bytes(dictionaryRow, 0))
        let dictionary = sqlite3_column_blob(dictionaryRow, 0).map {
            [UInt8](UnsafeRawBufferPointer(start: $0, count: count))
        } ?? []
        let decoder = try PayloadDecoder(strings: strings, sources: sources, dictionary: dictionary)
        payloadDecoder = decoder
        return decoder
    }

    /// An entry's JSON from the payload at `column`, in either layout.
    private func payload(statement: OpaquePointer, column: Int32, maximumBytes: Int) throws -> Data {
        guard let bytes = sqlite3_column_blob(statement, column) else {
            throw VocabularyPackError.invalidPackage("Entry payload is empty.")
        }
        let count = Int(sqlite3_column_bytes(statement, column))
        guard count >= 0, count <= maximumBytes else {
            throw VocabularyPackError.limitExceeded("entry payload is too large")
        }
        let stored = UnsafeRawBufferPointer(start: bytes, count: count)
        switch try requireLayout() {
        case .plain: return Data(stored)
        case .compact: return try codec().json(fromPayload: stored, maximumBytes: maximumBytes)
        }
    }

    func entry(id: String, maximumEntryBytes: Int) throws -> LexicalEntry? {
        let statement = try prepare("SELECT payload FROM entries WHERE id = ? LIMIT 1;")
        defer { sqlite3_finalize(statement) }
        try bindText(id, at: 1, to: statement)
        let code = sqlite3_step(statement)
        if code == SQLITE_DONE { return nil }
        guard code == SQLITE_ROW else { throw sqliteError(code) }
        return try decodeEntry(payload(statement: statement, column: 0, maximumBytes: maximumEntryBytes))
    }

    func search(
        key: String,
        mode: VocabularySearchMode,
        limit: Int,
        language: String?,
        maximumResultBytes: Int,
        maximumEntryBytes: Int
    ) throws -> [LexicalEntry] {
        let entryComparison: String
        let formComparison: String
        let searchValues: [String]
        switch mode {
        case .exact:
            entryComparison = "search_key = ?"
            formComparison = "f.search_key = ?"
            searchValues = [key]
        case .prefix:
            if let upperBound = prefixUpperBound(key) {
                entryComparison = "search_key >= ? AND search_key < ?"
                formComparison = "f.search_key >= ? AND f.search_key < ?"
                searchValues = [key, upperBound]
            } else {
                entryComparison = "search_key >= ?"
                formComparison = "f.search_key >= ?"
                searchValues = [key]
            }
        }
        let compact = try requireLayout() == .compact
        let languageFilter = language == nil ? "" : " AND language = ?"
        let formLanguageFilter = language == nil ? "" : " AND COALESCE(f.language, e.language) = ?"
        // Format 1's two branches in one: a key matches through a form of the language, or
        // through the canonical form of an entry of the language.
        let lookupComparison = entryComparison.replacingOccurrences(of: "search_key", with: "l.search_key")
        let lookupLanguageFilter = language == nil ? ""
            : " AND (COALESCE(NULLIF(l.language, ''), e.language) = ? OR (l.headword = 1 AND e.language = ?))"
        let sql = compact ? """
        WITH limited(entry, canonical, id) AS (
            SELECT DISTINCT e.entry, e.canonical, e.id FROM lookup l JOIN entries e ON e.entry = l.entry
            WHERE \(lookupComparison)\(lookupLanguageFilter)
            ORDER BY e.canonical COLLATE NOCASE, e.id
            LIMIT ?
        )
        SELECT e.payload FROM limited l JOIN entries e ON e.entry = l.entry
        ORDER BY l.canonical COLLATE NOCASE, l.id;
        """ : """
        WITH candidates(id, canonical) AS (
            SELECT id, canonical FROM entries
            WHERE \(entryComparison)\(languageFilter)
            UNION
            SELECT e.id, e.canonical FROM entry_forms f JOIN entries e ON e.id = f.entry_id
            WHERE \(formComparison)\(formLanguageFilter)
        ), limited(id, canonical) AS (
            SELECT id, canonical FROM candidates
            ORDER BY canonical COLLATE NOCASE, id
            LIMIT ?
        )
        SELECT e.payload FROM limited l JOIN entries e ON e.id = l.id
        ORDER BY l.canonical COLLATE NOCASE, l.id;
        """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        var index: Int32 = 1
        for value in searchValues {
            try bindText(value, at: index, to: statement)
            index += 1
        }
        if let language {
            try bindText(language, at: index, to: statement)
            index += 1
        }
        for value in compact ? [] : searchValues {
            try bindText(value, at: index, to: statement)
            index += 1
        }
        if let language {
            try bindText(language, at: index, to: statement)
            index += 1
        }
        guard sqlite3_bind_int64(statement, index, Int64(limit)) == SQLITE_OK else { throw sqliteError() }

        var result: [LexicalEntry] = []
        var resultBytes = 0
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return result }
            guard code == SQLITE_ROW else { throw sqliteError(code) }
            let json = try payload(statement: statement, column: 0, maximumBytes: maximumEntryBytes)
            let (newTotal, overflow) = resultBytes.addingReportingOverflow(json.count)
            guard !overflow, newTotal <= maximumResultBytes else {
                throw VocabularyPackError.limitExceeded("search results exceed byte limit")
            }
            resultBytes = newTotal
            result.append(try decodeEntry(json))
        }
    }

    private func decodeEntry(_ data: Data) throws -> LexicalEntry {
        do { return try decoder.decode(LexicalEntry.self, from: data) }
        catch { throw VocabularyPackError.invalidPackage("Entry payload is malformed: \(error.localizedDescription)") }
    }

    private func execute(_ sql: String) throws {
        guard let handle else { throw VocabularyPackError.databaseFailure("Database is closed.") }
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw sqliteError(code) }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let handle else { throw VocabularyPackError.databaseFailure("Database is closed.") }
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard code == SQLITE_OK, let statement else { throw sqliteError(code) }
        return statement
    }

    private func scalarInt(_ sql: String) throws -> Int64 {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw sqliteError() }
        return sqlite3_column_int64(statement, 0)
    }

    private func scalarText(_ sql: String) throws -> String {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let value = sqlite3_column_text(statement, 0) else {
            throw sqliteError()
        }
        return String(cString: value)
    }

    private func schemaObjects() throws -> [String] {
        let statement = try prepare(
            "SELECT type, name FROM sqlite_schema WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name;"
        )
        defer { sqlite3_finalize(statement) }
        var result: [String] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return result }
            guard code == SQLITE_ROW,
                  let type = sqlite3_column_text(statement, 0),
                  let name = sqlite3_column_text(statement, 1)
            else { throw sqliteError(code) }
            result.append("\(String(cString: type)):\(String(cString: name))")
        }
    }

    private func tableColumns(_ table: String) throws -> [String] {
        let statement = try prepare("PRAGMA table_info(\(table));")
        defer { sqlite3_finalize(statement) }
        var result: [String] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return result }
            guard code == SQLITE_ROW,
                  let name = sqlite3_column_text(statement, 1),
                  let type = sqlite3_column_text(statement, 2)
            else { throw sqliteError(code) }
            result.append(
                "\(String(cString: name)):\(String(cString: type)):\(sqlite3_column_int(statement, 3)):\(sqlite3_column_int(statement, 5))"
            )
        }
    }

    private func schemaSQL(name: String) throws -> String {
        let statement = try prepare("SELECT sql FROM sqlite_schema WHERE name = ? LIMIT 1;")
        defer { sqlite3_finalize(statement) }
        try bindText(name, at: 1, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW, let sql = sqlite3_column_text(statement, 0) else {
            throw VocabularyPackError.invalidPackage("SQLite schema definition is missing.")
        }
        return String(cString: sql)
    }

    private func indexKeyColumns(_ indexName: String) throws -> [String] {
        guard indexName.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
            throw VocabularyPackError.invalidPackage("Invalid internal index name.")
        }
        let statement = try prepare("PRAGMA index_xinfo(\(indexName));")
        defer { sqlite3_finalize(statement) }
        var columns: [(sequence: Int, name: String)] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return columns.sorted { $0.sequence < $1.sequence }.map(\.name) }
            guard code == SQLITE_ROW else { throw sqliteError(code) }
            guard sqlite3_column_int(statement, 5) == 1 else { continue }
            guard let name = sqlite3_column_text(statement, 2) else {
                throw VocabularyPackError.invalidPackage("Search index contains an expression.")
            }
            columns.append((Int(sqlite3_column_int(statement, 0)), String(cString: name)))
        }
    }

    private func normalizeSchemaSQL(_ sql: String) -> String {
        sql.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private func bindText(_ value: String, at index: Int32, to statement: OpaquePointer) throws {
        let byteCount = value.utf8.count
        guard byteCount <= Int(Int32.max) else {
            throw VocabularyPackError.limitExceeded("SQLite text value is too large")
        }
        let code = value.withCString { bytes in
            sqlite3_bind_text(statement, index, bytes, Int32(byteCount), vocabularySQLiteTransient)
        }
        guard code == SQLITE_OK else { throw sqliteError(code) }
    }

    private func bindBlob(_ data: Data, at index: Int32, to statement: OpaquePointer) throws {
        let code = data.withUnsafeBytes {
            sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), vocabularySQLiteTransient)
        }
        guard code == SQLITE_OK else { throw sqliteError(code) }
    }

    private func sqliteError(_ code: Int32? = nil) -> VocabularyPackError {
        guard let handle else {
            return .databaseFailure(code.map { String(cString: sqlite3_errstr($0)) } ?? "Database is closed.")
        }
        return .databaseFailure(String(cString: sqlite3_errmsg(handle)))
    }

    private func prefixUpperBound(_ prefix: String) -> String? {
        var scalars = Array(prefix.unicodeScalars)
        while let last = scalars.popLast() {
            let value = last.value
            let nextValue: UInt32?
            if value < 0xD7FF { nextValue = value + 1 }
            else if value == 0xD7FF { nextValue = 0xE000 }
            else if value < 0x10FFFF { nextValue = value + 1 }
            else { nextValue = nil }
            if let nextValue, let next = UnicodeScalar(nextValue) {
                scalars.append(next)
                return String(String.UnicodeScalarView(scalars))
            }
        }
        return nil
    }
}

private let vocabularySQLiteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

// MARK: - Known Words lookups

extension VocabularySQLiteDatabase {
    /// Canonical forms whose stored forms have one of `keys` as their search key, by key, in
    /// canonical order. Only entries of the language count, through forms of that language (or of
    /// no stated language): a Russian entry that lists a Ukrainian translation, or a romanization
    /// tagged `und-Latn`, is not a Ukrainian dictionary form. `headword` tells whether the key
    /// matched the entry's own canonical form rather than one of its listed forms.
    func canonicalForms(searchKeys keys: [String], languagePrimary: String, entryCount: Int) throws -> [String: [DictionaryFormMatch]] {
        let keys = Set(keys).sorted()
        // Small lookups are cheaper as point queries. Bulk lookups can scan the covering index
        // once and avoid random reads through the large entry payloads in the primary table.
        // Keep using point queries when the keys are sparse relative to a large pack.
        if keys.count >= max(2_000, entryCount / 100) {
            let encoded = try encoder.encode(keys)
            if encoded.count <= 8_000_000 {
                return try bulkCanonicalForms(keysJSON: String(decoding: encoded, as: UTF8.self),
                                              languagePrimary: languagePrimary)
            }
        }

        var result: [String: [DictionaryFormMatch]] = [:]
        let statement = try prepare(try requireLayout() == .compact ? """
            SELECT e.canonical, MAX(l.headword) FROM lookup l JOIN entries e ON e.entry = l.entry
            WHERE l.search_key = ?1
              AND (e.language = ?2 OR e.language LIKE ?3)
              AND (COALESCE(NULLIF(l.language, ''), e.language) = ?2 OR COALESCE(NULLIF(l.language, ''), e.language) LIKE ?3)
            GROUP BY e.canonical
            ORDER BY e.canonical;
            """ : """
            SELECT e.canonical, MAX(f.ordinal = 0) FROM entry_forms f JOIN entries e ON e.id = f.entry_id
            WHERE f.search_key = ?1
              AND (e.language = ?2 OR e.language LIKE ?3)
              AND (COALESCE(f.language, e.language) = ?2 OR COALESCE(f.language, e.language) LIKE ?3)
            GROUP BY e.canonical
            ORDER BY e.canonical;
            """)
        defer { sqlite3_finalize(statement) }
        try bindText(languagePrimary, at: 2, to: statement)
        try bindText(languagePrimary + "-%", at: 3, to: statement)
        for key in keys {
            sqlite3_reset(statement)
            try bindText(key, at: 1, to: statement)
            while true {
                let code = sqlite3_step(statement)
                if code == SQLITE_DONE { break }
                guard code == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { throw sqliteError(code) }
                result[key, default: []].append(DictionaryFormMatch(canonical: String(cString: text),
                                                                    headword: sqlite3_column_int(statement, 1) != 0))
            }
        }
        return result
    }

    /// The entries that list each search key, with how they list it and their Japanese word
    /// classes, for `JapaneseDeinflection.dictionaryForms(of:entries:)`.
    func japaneseEntries(
        searchKeys keys: Set<String>, languagePrimary: String,
        maximumEntryBytes: Int = VocabularyPackLimits.default.maximumEncodedEntryBytes
    ) throws -> [String: [JapaneseDeinflection.Entry]] {
        struct Summary: Decodable {
            struct Text: Decodable { let value: String }
            struct Trait: Decodable { let name: String; let value: String }
            struct Form: Decodable { let text: Text; let kind: String?; let grammaticalFeatures: [Trait]? }
            struct Example: Decodable {}
            struct Sense: Decodable { let labels: [String]?; let examples: [Example]? }
            let canonicalForm: Form
            let forms: [Form]?
            let senses: [Sense]?
        }
        let statement = try prepare(try requireLayout() == .compact ? """
            SELECT DISTINCT e.id, e.payload, e.frequency FROM lookup l JOIN entries e ON e.entry = l.entry
            WHERE l.search_key = ?
              AND (COALESCE(NULLIF(l.language, ''), e.language) = ? OR COALESCE(NULLIF(l.language, ''), e.language) LIKE ?)
            ORDER BY e.canonical, e.id;
            """ : """
            SELECT DISTINCT e.id, e.payload, e.frequency FROM entry_forms f JOIN entries e ON e.id = f.entry_id
            WHERE f.search_key = ?
              AND (COALESCE(f.language, e.language) = ? OR COALESCE(f.language, e.language) LIKE ?)
            ORDER BY e.canonical, e.id;
            """)
        defer { sqlite3_finalize(statement) }
        try bindText(languagePrimary, at: 2, to: statement)
        try bindText(languagePrimary + "-%", at: 3, to: statement)
        var summaries: [String: Summary] = [:]
        var result: [String: [JapaneseDeinflection.Entry]] = [:]
        for key in keys.sorted() {
            sqlite3_reset(statement)
            try bindText(key, at: 1, to: statement)
            while true {
                let code = sqlite3_step(statement)
                if code == SQLITE_DONE { break }
                guard code == SQLITE_ROW, let id = sqlite3_column_text(statement, 0) else { throw sqliteError(code) }
                let entryID = String(cString: id)
                let summary: Summary
                if let cached = summaries[entryID] {
                    summary = cached
                } else {
                    guard let data = try? payload(statement: statement, column: 1, maximumBytes: maximumEntryBytes),
                          let decoded = try? decoder.decode(Summary.self, from: data) else { continue }
                    summaries[entryID] = decoded
                    summary = decoded
                }
                let listed = (summary.forms ?? []).filter { VocabularySearchKey.make($0.text.value) == key }
                let match: JapaneseDeinflection.Entry.Match =
                    VocabularySearchKey.make(summary.canonicalForm.text.value) == key
                    || listed.contains { $0.kind == "variant" || $0.kind == "lemma" } ? .written
                    : listed.contains { $0.kind != "inflected" } ? .reading : .inflected
                // A reading's or variant's own corpus count ranks a lookup of that spelling (涙's
                // 6,050 uses are all なみだ, none なんだ); packs without them use the entry's.
                let headword = VocabularySearchKey.make(summary.canonicalForm.text.value) == key
                let ownKind = match == .reading ? "reading" : match == .written && !headword ? "variant" : nil
                let ownCounts = listed.filter { $0.kind == ownKind }.compactMap { form in
                    form.grammaticalFeatures?.first { $0.name == "frequency" }.flatMap { Double($0.value) }
                }
                let entryFrequency = sqlite3_column_type(statement, 2) == SQLITE_NULL ? nil : sqlite3_column_double(statement, 2)
                let countsSpellings = summary.forms?.contains { form in
                    form.grammaticalFeatures?.contains { $0.name == "frequency" } == true
                } == true
                result[key, default: []].append(JapaneseDeinflection.Entry(
                    canonical: summary.canonicalForm.text.value, match: match,
                    inflected: listed.contains { $0.kind == "inflected" },
                    senseLabels: (summary.senses ?? []).map { $0.labels ?? [] },
                    frequency: ownKind != nil && countsSpellings ? ownCounts.max() ?? 0 : entryFrequency,
                    examples: (summary.senses ?? []).reduce(0) { $0 + ($1.examples?.count ?? 0) },
                    attestations: (summary.forms ?? []).filter { $0.kind == "inflected" }.count,
                    headword: headword
                ))
            }
        }
        return result
    }

    private func bulkCanonicalForms(keysJSON: String, languagePrimary: String) throws -> [String: [DictionaryFormMatch]] {
        let statement = try prepare(try requireLayout() == .compact ? """
            SELECT l.search_key, e.canonical, MAX(l.headword)
            FROM json_each(?1) AS keys
            CROSS JOIN lookup AS l ON l.search_key = keys.value
            CROSS JOIN entries AS e ON e.entry = l.entry
            WHERE (e.language = ?2 OR e.language LIKE ?3)
              AND (COALESCE(NULLIF(l.language, ''), e.language) = ?2 OR COALESCE(NULLIF(l.language, ''), e.language) LIKE ?3)
            GROUP BY l.search_key, e.canonical
            ORDER BY l.search_key, e.canonical;
            """ : """
            WITH matches AS MATERIALIZED (
                SELECT f.entry_id, f.ordinal, f.language, f.search_key
                FROM json_each(?1) AS keys
                CROSS JOIN entry_forms AS f ON f.search_key = keys.value
            )
            SELECT m.search_key, e.canonical, MAX(m.ordinal = 0)
            FROM entries AS e INDEXED BY entries_search_key_idx
            CROSS JOIN matches AS m ON m.entry_id = e.id
            WHERE (e.language = ?2 OR e.language LIKE ?3)
              AND (COALESCE(m.language, e.language) = ?2 OR COALESCE(m.language, e.language) LIKE ?3)
            GROUP BY m.search_key, e.canonical
            ORDER BY m.search_key, e.canonical;
            """)
        defer { sqlite3_finalize(statement) }
        try bindText(keysJSON, at: 1, to: statement)
        try bindText(languagePrimary, at: 2, to: statement)
        try bindText(languagePrimary + "-%", at: 3, to: statement)
        var result: [String: [DictionaryFormMatch]] = [:]
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return result }
            guard code == SQLITE_ROW, let key = sqlite3_column_text(statement, 0),
                  let text = sqlite3_column_text(statement, 1) else { throw sqliteError(code) }
            result[String(cString: key), default: []].append(DictionaryFormMatch(
                canonical: String(cString: text), headword: sqlite3_column_int(statement, 2) != 0))
        }
    }

    /// Canonical forms ranked by descending frequency, from `offset` for up to `limit` entries, plus
    /// the number of ranked entries in the language.
    func rankedCanonicalForms(languagePrimary: String, offset: Int, limit: Int) throws -> (words: [String], total: Int) {
        let filter = "frequency IS NOT NULL AND (language = ? OR language LIKE ?)"
        let count = try prepare("SELECT COUNT(*) FROM entries WHERE \(filter);")
        defer { sqlite3_finalize(count) }
        try bindText(languagePrimary, at: 1, to: count)
        try bindText(languagePrimary + "-%", at: 2, to: count)
        guard sqlite3_step(count) == SQLITE_ROW else { throw sqliteError() }
        let total = Int(sqlite3_column_int64(count, 0))
        let statement = try prepare("""
            SELECT canonical FROM entries WHERE \(filter) ORDER BY frequency DESC, canonical, id LIMIT ? OFFSET ?;
            """)
        defer { sqlite3_finalize(statement) }
        try bindText(languagePrimary, at: 1, to: statement)
        try bindText(languagePrimary + "-%", at: 2, to: statement)
        guard sqlite3_bind_int64(statement, 3, Int64(limit)) == SQLITE_OK,
              sqlite3_bind_int64(statement, 4, Int64(offset)) == SQLITE_OK else { throw sqliteError() }
        var words: [String] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { throw sqliteError(code) }
            words.append(String(cString: text))
        }
        return (words, total)
    }
}
