import CryptoKit
import Foundation
import NeoAnkiTestSupport
@testable import NeoAnkiVocabularyKit
import SQLite3
import Testing

// Format 1 packs store entry JSON in a WITHOUT ROWID table with every form in `entry_forms`.
// Format 2 (what the compiler writes) stores compact binary payloads and one `lookup` table.
// Both must answer every lookup identically.

private func storageRoot() throws -> URL {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-vocabulary-storage-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

private let sortedEncoder: JSONEncoder = {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
}()

private func compile(_ entries: [LexicalEntry], formatVersion: Int, in root: URL, languages: [String] = ["ja"]) throws -> URL {
    let destination = root.appendingPathComponent("\(UUID().uuidString).neovocab")
    let jsonl = root.appendingPathComponent("\(UUID().uuidString).jsonl")
    var data = Data()
    for entry in entries { data.append(try sortedEncoder.encode(entry)); data.append(0x0A) }
    try data.write(to: jsonl)
    try VocabularyPackCompiler.compile(
        jsonlURL: jsonl, to: destination,
        descriptor: .init(id: "storage", title: "Storage", languages: languages, targetLanguage: languages[0],
                          hostLanguage: "en", capabilities: [.lexicon]),
        options: .init(formatVersion: formatVersion)
    )
    return destination
}

private func jmdict(_ record: String) -> Provenance {
    Provenance(sourceID: "edrdg-jmdict", sourceName: "JMdict", recordID: record, license: "CC BY-SA 4.0",
               sourceURL: "https://www.edrdg.org/jmdict/\(record)")
}

/// Entries that exercise each lookup rule: readings, inflected and romanized forms in another
/// language, a form that repeats the headword, case, shared provenance, and frequencies.
private let storageEntries: [LexicalEntry] = {
    var entries = [
        LexicalEntry(
            id: "taberu", language: "ja",
            canonicalForm: LexicalForm(id: "canonical", text: LocalizedText("食べる", language: "ja"), provenance: jmdict("1358280")),
            forms: [
                LexicalForm(id: "kana", text: LocalizedText("たべる", language: "ja"), kind: "reading"),
                LexicalForm(text: LocalizedText("食べる", language: "ja"), kind: "variant"),
                LexicalForm(text: LocalizedText("taberu", language: "ja-Latn"), kind: "romanization"),
                LexicalForm(text: LocalizedText("食べた"), kind: "inflected"),
            ],
            pronunciations: [Pronunciation(scheme: "kana", representations: [.text(LocalizedText("たべる", language: "ja"))],
                                           formIDs: ["canonical"], provenance: jmdict("1358280"))],
            senses: [LexicalSense(
                id: "eat",
                definitions: [Definition(text: LocalizedText("to eat", language: "en"), provenance: jmdict("1358280"))],
                examples: [UsageExample(
                    text: LocalizedText("パンを食べる。", language: "ja"),
                    target: ExampleTarget(exactText: "食べる"),
                    translations: [LocalizedText("I eat bread.", language: "en")],
                    provenance: Provenance(sourceID: "tatoeba", recordID: "77", attribution: "Tatoeba \"CC\"\n")
                )],
                labels: ["v1", "vt"]
            )],
            frequency: 0.125,
            provenance: jmdict("1358280")
        ),
        LexicalEntry(
            id: "Mori", language: "ja",
            canonicalForm: LexicalForm(id: "canonical", text: LocalizedText("森", language: "ja")),
            forms: [LexicalForm(text: LocalizedText("Mori", language: "ja-Latn"), kind: "romanization")],
            senses: [LexicalSense(id: "forest", definitions: [Definition(text: LocalizedText("forest", language: "en"))])],
            frequency: 3
        ),
        // A loanword entry of another language whose canonical form is tagged Japanese.
        LexicalEntry(
            id: "pan", language: "pt",
            canonicalForm: LexicalForm(id: "canonical", text: LocalizedText("パン", language: "ja")),
            senses: [LexicalSense(id: "bread", definitions: [Definition(text: LocalizedText("bread", language: "en"))])]
        ),
    ]
    for index in 0 ..< 12 {
        entries.append(LexicalEntry(
            id: "filler-\(index)", language: "ja",
            canonicalForm: LexicalForm(id: "canonical", text: LocalizedText("言葉\(index)", language: "ja"), provenance: jmdict("\(index)")),
            forms: [LexicalForm(text: LocalizedText("ことば\(index)", language: "ja"), kind: "reading")],
            senses: [LexicalSense(id: "word", definitions: [Definition(text: LocalizedText("word \(index)", language: "en"),
                                                                     provenance: jmdict("\(index)"))])],
            frequency: index.isMultiple(of: 3) ? nil : Double(index),
            provenance: jmdict("\(index)")
        ))
    }
    return entries
}()

/// Every lookup a reader makes, as comparable text.
private func lookups(_ pack: VocabularyPack) async throws -> [String] {
    var results: [String] = []
    func ids(_ entries: [LexicalEntry]) -> String { entries.map(\.id).joined(separator: ",") }
    for query in ["食べる", "たべる", "taberu", "TABERU", "食べた", "森", "mori", "パン", "言葉", "ことば1", "x"] {
        for language in [nil, "ja", "ja-Latn", "pt"] {
            for mode in [VocabularySearchMode.exact, .prefix] {
                let found = try await pack.search(query: query, mode: mode, limit: 5, language: language)
                results.append("\(query) \(language ?? "-") \(mode): \(ids(found))")
            }
        }
    }
    results.append("entry: \(String(describing: try await pack.entry(id: "taberu")))")
    let words = ["食べる", "食べた", "たべる", "森", "Mori", "taberu", "パン", "言葉3", "ことば4", "食べて", "未知"]
    results.append("forms ja: \(try await pack.resolveDictionaryForms(of: words, language: "ja").sorted { $0.key < $1.key })")
    results.append("forms pt: \(try await pack.resolveDictionaryForms(of: words, language: "pt").sorted { $0.key < $1.key })")
    let band = try await pack.frequencyBand(language: "ja", offset: 1, limit: 5)
    results.append("band: \(band.words) of \(band.total)")
    return results
}

@Test func bothFormatsAnswerEveryLookupIdentically() async throws {
    let root = try storageRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let plain = try await VocabularyPack.open(at: try compile(storageEntries, formatVersion: 1, in: root))
    let compact = try await VocabularyPack.open(at: try compile(storageEntries, formatVersion: 2, in: root))
    #expect(plain.manifest.formatVersion == 1)
    #expect(compact.manifest.formatVersion == 2)
    try await plain.validateEntries()
    try await compact.validateEntries()

    let expected = try await lookups(plain)
    #expect(try await lookups(compact) == expected)
    #expect(expected.contains("食べる - exact: taberu"))
    for entry in storageEntries {
        #expect(try await compact.entry(id: entry.id) == entry)
    }
    // Large batches take the bulk query.
    let many = (0 ..< 2_500).map { "言葉\($0)" } + ["食べる", "たべる"]
    let bulkPlain = try VocabularySQLiteDatabase.canonicalFormsOfBoth(plain, keys: many)
    #expect(try VocabularySQLiteDatabase.canonicalFormsOfBoth(compact, keys: many) == bulkPlain)
    #expect(bulkPlain.count == 14)

    let store = InstalledVocabularyPackStore(rootURL: root.appendingPathComponent("Installed", isDirectory: true))
    _ = try await store.install(from: compact.packageURL)
    #expect(try await store.dictionaryForms(of: ["食べた", "森"], language: "ja")
        == (try await plain.resolveDictionaryForms(of: ["食べた", "森"], language: "ja")))
}

private extension VocabularySQLiteDatabase {
    static func canonicalFormsOfBoth(_ pack: VocabularyPack, keys: [String]) throws -> [String: [String]] {
        let database = try VocabularySQLiteDatabase(url: pack.packageURL.appendingPathComponent("lexicon.sqlite"), readOnly: true)
        try database.validateSchema()
        return try database.canonicalForms(searchKeys: keys.map(VocabularySearchKey.make), languagePrimary: "ja", entryCount: 15)
            .mapValues { $0.map { "\($0.canonical)\($0.headword ? "*" : "")" } }
    }
}

@Test func formatTwoSharesStringsAndSourcesAcrossThePack() throws {
    let root = try storageRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let pack = try compile(storageEntries, formatVersion: 2, in: root)
    #expect(try scalar(pack, "PRAGMA user_version;") == "2")
    #expect(try scalar(pack, "SELECT COUNT(*) FROM sources;") == "1")
    #expect(try scalar(pack, "SELECT url_prefix FROM sources;") == "https://www.edrdg.org/jmdict/")
    #expect(try scalar(pack, "SELECT fields FROM sources;")
        == #"{"license":"CC BY-SA 4.0","sourceID":"edrdg-jmdict","sourceName":"JMdict"}"#)
    #expect(try scalar(pack, "SELECT COUNT(*) FROM strings WHERE value IN ('canonicalForm', 'language', 'ja');") == "3")
    #expect(Int(try scalar(pack, "SELECT length(dictionary) FROM codec;"))! > 0)
    // One lookup row per distinct key and language; the repeated headword spelling merges.
    #expect(try scalar(pack, "SELECT group_concat(search_key || '/' || language || '/' || headword, ' ') FROM "
        + "(SELECT * FROM lookup WHERE entry = 1 ORDER BY search_key, language);")
        == "taberu/ja-Latn/0 たべる//0 食べた//0 食べる//1")
}

@Test func formatTwoPayloadsKeepFieldsALaterVersionAdds() throws {
    let entry = try sortedEncoder.encode(storageEntries[0])
    var object = try #require(JSONSerialization.jsonObject(with: entry) as? [String: Any])
    object["futureField"] = ["nested": [1, -2, 3.5e-7, true, NSNull(), "ünïcödé \u{1F600} \"quoted\"\\"]]
    var senses = try #require(object["senses"] as? [[String: Any]])
    senses[0]["futureSenseField"] = "kept"
    object["senses"] = senses
    let future = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])

    var statistics = PayloadStatistics()
    for _ in 0 ..< 10 { statistics.add(try PayloadJSON.parse(future)) }
    let tables = statistics.tables()
    let binary = PayloadEncoder(tables: tables).encode(try PayloadJSON.parse(future))
    let dictionary = PayloadCompression.trainDictionary(samples: [binary])
    let stored = try PayloadCompression.Deflater(dictionary: dictionary).deflate(binary)
    #expect(stored.count < future.count / 2)
    let decoder = try PayloadDecoder(strings: tables.strings, sources: tables.sources.map { ($0.fields, $0.urlPrefix) },
                                     dictionary: dictionary)
    let rebuilt = try stored.withUnsafeBytes { try decoder.json(fromPayload: $0, maximumBytes: 1_000_000) }
    #expect(try JSONSerialization.jsonObject(with: rebuilt) as? NSDictionary == JSONSerialization.jsonObject(with: future) as? NSDictionary)
    #expect(try JSONDecoder().decode(LexicalEntry.self, from: rebuilt) == storageEntries[0])
}

/// Runs `sql` against the pack's database and records the new database digest in its manifest,
/// as a crafted pack would.
private func tamper(_ pack: URL, _ sql: String, bind: ((OpaquePointer) -> Void)? = nil) throws {
    let database = pack.appendingPathComponent("lexicon.sqlite")
    var handle: OpaquePointer?
    #expect(sqlite3_open(database.path(percentEncoded: false), &handle) == SQLITE_OK)
    var statement: OpaquePointer?
    #expect(sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, "\(String(cString: sqlite3_errmsg(handle)))")
    bind?(try #require(statement))
    #expect(sqlite3_step(statement) == SQLITE_DONE)
    sqlite3_finalize(statement)
    sqlite3_close(handle)
    let manifestURL = pack.appendingPathComponent("manifest.json")
    var manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
    manifest["databaseSHA256"] = SHA256.hash(data: try Data(contentsOf: database)).map { String(format: "%02x", $0) }.joined()
    try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(to: manifestURL)
}

private func setManifest(_ pack: URL, formatVersion: Int) throws {
    let manifestURL = pack.appendingPathComponent("manifest.json")
    var manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
    manifest["formatVersion"] = formatVersion
    try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(to: manifestURL)
}

private func scalar(_ pack: URL, _ sql: String) throws -> String {
    var handle: OpaquePointer?
    let uri = pack.appendingPathComponent("lexicon.sqlite").absoluteString + "?mode=ro&immutable=1"
    #expect(sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK)
    defer { sqlite3_close(handle) }
    var statement: OpaquePointer?
    #expect(sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK)
    defer { sqlite3_finalize(statement) }
    #expect(sqlite3_step(statement) == SQLITE_ROW)
    return String(cString: try #require(sqlite3_column_text(statement, 0)))
}

private func bindBlob(_ data: [UInt8], at index: Int32, to statement: OpaquePointer) {
    _ = data.withUnsafeBytes {
        sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
}

@Test func formatTwoPayloadsThatExpandPastTheLimitOrTheirSizeAreRejected() async throws {
    let root = try storageRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let limits = VocabularyPackLimits(maximumEncodedEntryBytes: 100_000)
    // A stream that inflates far past the size it records, and one that records too much.
    let flood = try PayloadCompression.Deflater(dictionary: []).deflate([UInt8](repeating: 0x20, count: 5_000_000))
    #expect(flood.count < 20_000)
    var understated: [UInt8] = []
    PayloadVarint.append(64, to: &understated)
    understated += flood.drop { $0 & 0x80 != 0 }.dropFirst()
    // A small tree that names one interned string 40,000 times rebuilds to far more JSON.
    var references: [UInt8] = [VocabularyPayloadCodec.Tag.array]
    PayloadVarint.append(40_000, to: &references)
    for _ in 0 ..< 40_000 { references += [VocabularyPayloadCodec.Tag.stringReference, 0] }
    let expanding = try PayloadCompression.Deflater(dictionary: []).deflate(references)
    // Installation checks against the default limits, which only the expansion stays within.
    let cases: [([UInt8], VocabularyPackError, installs: Bool)] = [
        (understated, .invalidPackage("Entry payload does not decompress to its recorded size."), false),
        (flood, .limitExceeded("entry payload is too large"), false),
        (expanding, .limitExceeded("entry payload is too large"), true),
    ]
    for (payload, expected, installs) in cases {
        let packURL = try compile(storageEntries, formatVersion: 2, in: root)
        try tamper(packURL, "UPDATE entries SET payload = ? WHERE id = 'Mori';") { bindBlob(payload, at: 1, to: $0) }
        // Opening checks structure; the payload check runs before a pack becomes visible.
        let pack = try await VocabularyPack.open(at: packURL, limits: limits)
        await #expect(throws: expected) { try await pack.validateEntries() }
        await #expect(throws: expected) { try await pack.entry(id: "Mori") }
        #expect(try await pack.entry(id: "taberu") == storageEntries[0])
        let store = InstalledVocabularyPackStore(rootURL: root.appendingPathComponent("Installed-\(UUID())"))
        if installs {
            _ = try await store.install(from: packURL)
        } else {
            await #expect(throws: VocabularyPackError.self) { try await store.install(from: packURL) }
        }
        #expect(try await store.installedPacks().count == (installs ? 1 : 0))
    }
}

@Test func formatTwoReferencesOutOfRangeAreRejected() async throws {
    let root = try storageRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let cases: [(String, VocabularyPackError)] = [
        ("DELETE FROM strings WHERE id > 2;", .invalidPackage("Entry payload refers to a missing string.")),
        ("DELETE FROM sources;", .invalidPackage("Entry payload refers to a missing source.")),
        ("UPDATE strings SET id = id + 1000 WHERE id = 0;", .invalidPackage("SQLite payload strings are malformed.")),
        (#"UPDATE sources SET fields = '{"sourceID":"x","recordID":"forged"}';"#, .invalidPackage("A payload source is malformed.")),
        ("INSERT INTO lookup VALUES('ghost', 999, '', 1);", .invalidPackage("SQLite lookup refers to a missing entry.")),
    ]
    for (sql, expected) in cases {
        let packURL = try compile(storageEntries, formatVersion: 2, in: root)
        try tamper(packURL, sql)
        let pack = try await VocabularyPack.open(at: packURL)
        await #expect(throws: expected, "\(sql)") { try await pack.validateEntries() }
    }
}

@Test func packsHaveExactlyOneOfTheTwoLayouts() async throws {
    let root = try storageRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let cases: [(Int, String, VocabularyPackError)] = [
        (2, "PRAGMA user_version = 3;", .unsupportedVersion(3)),
        (2, "PRAGMA user_version = 1;", .invalidPackage("SQLite contains an unexpected schema.")),
        (1, "PRAGMA user_version = 2;", .invalidPackage("SQLite contains an unexpected schema.")),
        (2, "DELETE FROM codec;", .invalidPackage("SQLite payload codec is missing.")),
        (2, "CREATE INDEX extra ON lookup(entry);", .invalidPackage("SQLite contains an unexpected schema.")),
        (1, "CREATE TABLE codec(dictionary BLOB NOT NULL);", .invalidPackage("SQLite contains an unexpected schema.")),
    ]
    for (formatVersion, sql, expected) in cases {
        let packURL = try compile(storageEntries, formatVersion: formatVersion, in: root)
        try tamper(packURL, sql)
        await #expect(throws: expected, "\(sql)") { try await VocabularyPack.open(at: packURL) }
    }
    // The manifest's format names the database's layout.
    let mismatched = try compile(storageEntries, formatVersion: 2, in: root)
    try setManifest(mismatched, formatVersion: 1)
    await #expect(throws: VocabularyPackError.invalidPackage("Database layout does not match the manifest format.")) {
        try await VocabularyPack.open(at: mismatched)
    }
    let future = try compile(storageEntries, formatVersion: 2, in: root)
    try setManifest(future, formatVersion: 3)
    await #expect(throws: VocabularyPackError.unsupportedVersion(3)) { try await VocabularyPack.open(at: future) }
    #expect(VocabularyPackError.unsupportedVersion(3).errorDescription
        == "This dictionary needs a newer version of NeoAnki2 (pack format 3).")
    #expect(throws: VocabularyPackError.unsupportedVersion(3)) {
        try compile(storageEntries, formatVersion: 3, in: root)
    }
}

/// Dictionary entries carry about 2 KB of JSON, much of it keys and repeated provenance.
/// Format 1 stored them at about twice that; format 2 must stay a small fraction of it.
@Test func formatTwoPacksStayAFractionOfTheirJSON() throws {
    let root = try storageRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let words = ["forest", "river", "mountain", "to walk", "quickly", "bright", "the old house", "a letter",
                 "to remember", "evening", "window", "together", "between", "village", "winter", "to carry"]
    var state: UInt64 = 42
    func next() -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int(state >> 33)
    }
    func sentence(_ count: Int) -> String { (0 ..< count).map { _ in words[next() % words.count] }.joined(separator: " ") + "." }
    let entries = (0 ..< 1_500).map { index in
        LexicalEntry(
            id: "entry-\(index)", language: "en",
            canonicalForm: LexicalForm(id: "canonical", text: LocalizedText("word\(index)", language: "en"),
                                       kind: "lemma", provenance: jmdict("\(index)")),
            forms: (0 ..< 3).map {
                LexicalForm(text: LocalizedText("word\(index)s\($0)", language: "en"), kind: "inflected",
                            grammaticalFeatures: [LexicalTrait(name: "number", value: "plural")], provenance: jmdict("\(index)"))
            },
            senses: (0 ..< 4).map { sense in
                LexicalSense(
                    id: "\(index):\(sense)",
                    definitions: [Definition(text: LocalizedText(sentence(12), language: "en"), provenance: jmdict("\(index)"))],
                    examples: (0 ..< 2).map { _ in UsageExample(text: LocalizedText(sentence(10), language: "en")) },
                    labels: ["noun", "common"]
                )
            },
            provenance: jmdict("\(index)")
        )
    }
    let jsonBytes = try entries.reduce(0) { $0 + (try sortedEncoder.encode($1).count) }
    func databaseBytes(_ formatVersion: Int) throws -> Double {
        let pack = try compile(entries, formatVersion: formatVersion, in: root, languages: ["en"])
        return Double(try FileSafety.fileSize(pack.appendingPathComponent("lexicon.sqlite")))
    }
    let plain = try databaseBytes(1)
    let compact = try databaseBytes(2)
    #expect(plain > 1.3 * Double(jsonBytes), "format 1 \(plain) JSON \(jsonBytes)")
    #expect(compact < 0.25 * Double(jsonBytes), "format 2 \(compact) JSON \(jsonBytes)")
}

@Test func formatTwoTablesBeyondTheFormatLimitsAreRejected() async throws {
    let root = try storageRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let tooMany = VocabularyPackError.invalidPackage("SQLite payload strings are malformed.")
    let overBudget = VocabularyPackError.invalidPackage("Payload tables exceed the pack format's limits.")
    let cases: [(String, VocabularyPackError)] = [
        // One more string than a pack may hold.
        ("""
        WITH RECURSIVE n(i) AS (SELECT (SELECT MAX(id) + 1 FROM strings) UNION ALL SELECT i + 1 FROM n WHERE i < 65536)
        INSERT INTO strings SELECT i, 's' || i FROM n;
        """, tooMany),
        ("UPDATE strings SET value = printf('%097d', 0) WHERE id = (SELECT MAX(id) FROM strings);", tooMany),
        // As many strings as allowed, each within the length limit, but control characters escape
        // to six bytes, so together they exceed what a reader holds.
        ("""
        WITH RECURSIVE n(i) AS (SELECT (SELECT MAX(id) + 1 FROM strings) UNION ALL SELECT i + 1 FROM n WHERE i < 65535)
        INSERT INTO strings SELECT i, replace(printf('%090d', 0), '0', char(1)) || printf('%06d', i) FROM n;
        """, overBudget),
        ("""
        WITH RECURSIVE n(i) AS (SELECT (SELECT MAX(id) + 1 FROM sources) UNION ALL SELECT i + 1 FROM n WHERE i < 4096)
        INSERT INTO sources SELECT i, fields, url_prefix FROM sources, n WHERE sources.id = 0;
        """, .invalidPackage("SQLite payload sources are malformed.")),
        (#"UPDATE sources SET fields = '{"sourceID":"' || printf('%2040d', 0) || '"}';"#,
         .invalidPackage("SQLite payload sources are malformed.")),
        ("UPDATE sources SET url_prefix = printf('%01025d', 0);", .invalidPackage("SQLite payload sources are malformed.")),
    ]
    for (sql, expected) in cases {
        let packURL = try compile(storageEntries, formatVersion: 2, in: root)
        try tamper(packURL, sql)
        let pack = try await VocabularyPack.open(at: packURL)
        await #expect(throws: expected, "\(sql)") { try await pack.validateEntries() }
    }
}

@Test func compiledTablesStayWithinTheLimitsAReaderAccepts() throws {
    typealias Codec = VocabularyPayloadCodec
    func check(_ words: [String]) throws -> PayloadTables {
        let json = try JSONSerialization.data(withJSONObject: ["words": words])
        let document = try PayloadJSON.parse(json)
        var statistics = PayloadStatistics()
        for _ in 0 ..< Codec.internedStringDocuments { statistics.add(document) }
        let tables = statistics.tables()
        #expect(tables.strings.count <= Codec.maximumStrings)
        #expect(tables.strings.allSatisfy { $0.utf8.count <= Codec.maximumStringBytes })
        #expect(tables.strings.reduce(0) { $0 + Codec.quotedBytes($1) } <= Codec.maximumTableBytes)
        let decoder = try PayloadDecoder(strings: tables.strings, sources: tables.sources.map { ($0.fields, $0.urlPrefix) },
                                         dictionary: [])
        // Whatever did not fit is written inline, so the document still round-trips.
        let binary = PayloadEncoder(tables: tables).encode(document)
        let stored = try PayloadCompression.Deflater(dictionary: []).deflate(binary)
        let rebuilt = try stored.withUnsafeBytes { try decoder.json(fromPayload: $0, maximumBytes: 100_000_000) }
        #expect(try JSONSerialization.jsonObject(with: rebuilt) as? NSDictionary == JSONSerialization.jsonObject(with: json) as? NSDictionary)
        return tables
    }
    // More shared strings than the table holds: the most used fill it and the rest stay inline.
    let plain = try check((0 ..< 70_000).map { "word-\($0)" })
    #expect(plain.strings.count == Codec.maximumStrings)
    // Strings that escape sixfold reach the byte budget long before the count.
    let control = String(repeating: "\u{01}", count: 90)
    let escaped = try check((0 ..< 20_000).map { control + String(format: "%06d", $0) })
    #expect(escaped.strings.count < 20_000)
}
