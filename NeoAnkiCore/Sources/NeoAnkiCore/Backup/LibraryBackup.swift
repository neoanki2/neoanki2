import CryptoKit
import Foundation
import SQLite3

/// Library-wide counts recorded in a backup manifest and shown before restore.
public struct LibraryBackupCounts: Codable, Sendable, Equatable {
    public var decks: Int
    public var itemTypes: Int
    public var items: Int
    public var cards: Int
    public var reviews: Int
    public var mediaFiles: Int

    public init(decks: Int = 0, itemTypes: Int = 0, items: Int = 0, cards: Int = 0, reviews: Int = 0, mediaFiles: Int = 0) {
        self.decks = decks
        self.itemTypes = itemTypes
        self.items = items
        self.cards = cards
        self.reviews = reviews
        self.mediaFiles = mediaFiles
    }
}

/// One content-addressed media file. The file name inside the library is
/// `media/{hash}.{fileExtension}` and `hash` is the SHA-256 of its bytes.
public struct LibraryBackupMediaEntry: Codable, Sendable, Equatable, Hashable {
    public let hash: String
    public let kind: String
    public let fileExtension: String
    public let byteSize: Int64

    public init(hash: String, kind: String, fileExtension: String, byteSize: Int64) {
        self.hash = hash
        self.kind = kind
        self.fileExtension = fileExtension
        self.byteSize = byteSize
    }

    var archiveName: String { "media/\(hash).\(fileExtension)" }
}

/// Self-describing contents of a `.neobackup` archive. Every archived file is
/// listed with its byte size and SHA-256 checksum.
public struct LibraryBackupManifest: Codable, Sendable, Equatable {
    public static let currentFormatVersion = 1

    public let formatVersion: Int
    public let createdAt: Date
    public let libraryID: UUID
    public let schemaVersion: Int
    public let databaseSHA256: String
    public let databaseByteSize: Int64
    public let counts: LibraryBackupCounts
    /// Media files contained in the archive.
    public let media: [LibraryBackupMediaEntry]
    /// Media the library referenced but did not have locally when the backup
    /// was made, for example an iCloud attachment that had not downloaded yet.
    public let missingMedia: [LibraryBackupMediaEntry]

    public init(formatVersion: Int = Self.currentFormatVersion, createdAt: Date, libraryID: UUID,
                schemaVersion: Int, databaseSHA256: String, databaseByteSize: Int64,
                counts: LibraryBackupCounts, media: [LibraryBackupMediaEntry],
                missingMedia: [LibraryBackupMediaEntry]) {
        self.formatVersion = formatVersion
        self.createdAt = createdAt
        self.libraryID = libraryID
        self.schemaVersion = schemaVersion
        self.databaseSHA256 = databaseSHA256
        self.databaseByteSize = databaseByteSize
        self.counts = counts
        self.media = media
        self.missingMedia = missingMedia
    }
}

/// Result of checking every archived byte and the embedded database.
public struct LibraryBackupVerification: Sendable, Equatable {
    public let manifest: LibraryBackupManifest
    public let archiveByteSize: Int64
    public let warnings: [String]

    public init(manifest: LibraryBackupManifest, archiveByteSize: Int64, warnings: [String]) {
        self.manifest = manifest
        self.archiveByteSize = archiveByteSize
        self.warnings = warnings
    }
}

public struct LibraryRestoreResult: Sendable, Equatable {
    public let restored: LibraryBackupManifest
    public let previousCounts: LibraryBackupCounts
    /// Verified archive of the library as it was immediately before restore.
    public let safetyCopyURL: URL
    /// Device-local sync state moved aside so the next iCloud enable performs
    /// a fresh first merge. Empty when no sync state existed.
    public let retiredSyncStateURLs: [URL]

    public init(restored: LibraryBackupManifest, previousCounts: LibraryBackupCounts,
                safetyCopyURL: URL, retiredSyncStateURLs: [URL]) {
        self.restored = restored
        self.previousCounts = previousCounts
        self.safetyCopyURL = safetyCopyURL
        self.retiredSyncStateURLs = retiredSyncStateURLs
    }
}

public enum LibraryBackupError: Error, Sendable, Equatable, LocalizedError {
    case notABackup
    case unsupportedFormat(Int)
    case newerLibrary(schemaVersion: Int)
    case damaged(String)
    case libraryBusy(String)
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notABackup:
            "This file is not a NeoAnki2 library backup."
        case let .unsupportedFormat(version):
            "This backup uses format \(version), which this version of NeoAnki2 cannot read. Update NeoAnki2 and try again."
        case let .newerLibrary(version):
            "This backup was made by a newer version of NeoAnki2 (library schema \(version)). Update NeoAnki2 before restoring it."
        case let .damaged(detail):
            "This backup is damaged or incomplete: \(detail) Your library was not changed."
        case let .libraryBusy(detail):
            detail
        case let .writeFailed(detail):
            "The backup could not be written: \(detail)"
        }
    }
}

/// `.neobackup` is a single SQLite container. It stores a consistent snapshot
/// of the library database and every local media file as checksummed chunks,
/// plus a JSON manifest. It is device-local recovery data, not an interchange
/// format: restore replaces the whole library.
public enum LibraryBackup {
    public static let fileExtension = "neobackup"
    /// `NABK` in ASCII.
    static let applicationID: Int32 = 0x4E41_424B
    static let databaseEntryName = "library.sqlite"
    static let chunkSize = 4 * 1_024 * 1_024

    /// Checks the archive container, manifest, every checksum, the embedded
    /// database's integrity, and that every media file the database lists is
    /// either archived or recorded as missing. Never touches a library.
    public static func verify(at url: URL) async throws -> LibraryBackupVerification {
        try await Task.detached(priority: .userInitiated) {
            try verifyAndExtract(at: url, into: nil)
        }.value
    }

    /// Verifies the archive and, when `directory` is non-nil, extracts the
    /// database to `directory/library.sqlite` and media to `directory/media/`.
    static func verifyAndExtract(at url: URL, into directory: URL?) throws -> LibraryBackupVerification {
        guard url.isFileURL else { throw LibraryBackupError.notABackup }
        let values: URLResourceValues
        do { values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) }
        catch { throw LibraryBackupError.notABackup }
        guard values.isRegularFile == true else { throw LibraryBackupError.notABackup }
        let archive = try BackupArchive.openForReading(url)
        defer { archive.close() }
        let manifest = try archive.readManifest()
        guard manifest.formatVersion <= LibraryBackupManifest.currentFormatVersion, manifest.formatVersion >= 1 else {
            throw LibraryBackupError.unsupportedFormat(manifest.formatVersion)
        }
        guard manifest.schemaVersion <= Schema.version else {
            throw LibraryBackupError.newerLibrary(schemaVersion: manifest.schemaVersion)
        }
        let entries = try archive.entries()
        var expected: [String: (sha256: String, size: Int64)] = [
            databaseEntryName: (manifest.databaseSHA256, manifest.databaseByteSize),
        ]
        for media in manifest.media {
            guard MediaKind(rawValue: media.kind) != nil, media.hash.count == 64,
                  media.hash.allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
                  !media.fileExtension.isEmpty, media.fileExtension.allSatisfy({ $0.isLetter || $0.isNumber }) else {
                throw LibraryBackupError.damaged("The manifest lists an invalid media file.")
            }
            expected[media.archiveName] = (media.hash, media.byteSize)
        }
        guard Set(entries.keys) == Set(expected.keys) else {
            throw LibraryBackupError.damaged("The archived file list does not match its manifest.")
        }
        let workDirectory = directory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("neoanki-backup-verify-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory.appendingPathComponent("media", isDirectory: true),
                                                withIntermediateDirectories: true)
        defer { if directory == nil { try? FileManager.default.removeItem(at: workDirectory) } }

        for name in entries.keys.sorted() {
            guard let entry = entries[name], let expectation = expected[name],
                  entry.sha256 == expectation.sha256, entry.byteSize == expectation.size else {
                throw LibraryBackupError.damaged("A checksum in the manifest does not match the archive.")
            }
            // Only the database is always extracted; it must be opened to be checked.
            let extractMedia = directory != nil
            let destination: URL? = name == databaseEntryName
                ? workDirectory.appendingPathComponent(databaseEntryName)
                : extractMedia ? workDirectory.appendingPathComponent(name) : nil
            try archive.stream(entry: entry, to: destination)
        }

        let database = workDirectory.appendingPathComponent(databaseEntryName)
        let inspection = try BackupDatabaseInspection.inspect(database)
        guard inspection.schemaVersion == manifest.schemaVersion else {
            throw LibraryBackupError.damaged("The embedded library version does not match the manifest.")
        }
        guard inspection.counts == manifest.counts, inspection.libraryID == manifest.libraryID else {
            throw LibraryBackupError.damaged("The embedded library does not match the manifest summary.")
        }
        let recorded = Set(manifest.media.map(\.hash)).union(manifest.missingMedia.map(\.hash))
        guard inspection.media.allSatisfy({ recorded.contains($0.hash) }) else {
            throw LibraryBackupError.damaged("The library references media that the backup does not account for.")
        }
        var warnings: [String] = []
        if !manifest.missingMedia.isEmpty {
            let count = manifest.missingMedia.count
            warnings.append("\(count) media \(count == 1 ? "file was" : "files were") not on this device when the backup was made and \(count == 1 ? "is" : "are") not included.")
        }
        return LibraryBackupVerification(manifest: manifest, archiveByteSize: Int64(values.fileSize ?? 0), warnings: warnings)
    }

    static func sha256Hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(ofFileAt url: URL) throws -> (hash: String, size: Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            hasher.update(data: chunk)
            size += Int64(chunk.count)
        }
        return (sha256Hex(hasher.finalize()), size)
    }
}

/// Facts read from a library database file without opening it as a library.
struct BackupDatabaseInspection {
    let schemaVersion: Int
    let libraryID: UUID
    let counts: LibraryBackupCounts
    let media: [LibraryBackupMediaEntry]

    static func inspect(_ url: URL) throws -> BackupDatabaseInspection {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path(percentEncoded: false), &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let handle else {
            if let handle { sqlite3_close(handle) }
            throw LibraryBackupError.damaged("The embedded library could not be opened.")
        }
        defer { sqlite3_close(handle) }
        let connection = BackupSQLite(handle: handle, damage: "The embedded library could not be read.")
        try connection.execute("PRAGMA query_only = ON;")
        guard try connection.text("PRAGMA integrity_check;") == "ok" else {
            throw LibraryBackupError.damaged("The embedded library failed its integrity check.")
        }
        guard try connection.tableExists("schema_version"),
              let version = try connection.integer("SELECT version FROM schema_version LIMIT 1;") else {
            throw LibraryBackupError.damaged("The embedded file is not a NeoAnki2 library.")
        }
        guard let rawID = try connection.tableExists("app_metadata")
                ? connection.text("SELECT value FROM app_metadata WHERE key = 'library_id' LIMIT 1;") : nil,
              let libraryID = UUID(uuidString: rawID) else {
            throw LibraryBackupError.damaged("The embedded library has no identity.")
        }
        func count(_ table: String) throws -> Int {
            try connection.tableExists(table) ? Int(connection.integer("SELECT COUNT(*) FROM \(table);") ?? 0) : 0
        }
        var media: [LibraryBackupMediaEntry] = []
        if try connection.tableExists("media_assets") {
            try connection.forEach("SELECT hash, kind, file_extension, byte_size FROM media_assets ORDER BY hash;") { row in
                media.append(LibraryBackupMediaEntry(hash: row.text(0) ?? "", kind: row.text(1) ?? "",
                    fileExtension: row.text(2) ?? "", byteSize: row.int64(3)))
            }
        }
        let counts = LibraryBackupCounts(
            decks: try count("decks"), itemTypes: try count("item_types"), items: try count("items"),
            cards: try count("cards"), reviews: try count("review_logs"), mediaFiles: media.count
        )
        return BackupDatabaseInspection(schemaVersion: Int(version), libraryID: libraryID, counts: counts, media: media)
    }
}

/// Minimal synchronous SQLite access for archive and inspection connections.
final class BackupSQLite {
    struct Row {
        let statement: OpaquePointer
        func text(_ index: Int32) -> String? {
            sqlite3_column_text(statement, index).map { String(cString: $0) }
        }
        func int64(_ index: Int32) -> Int64 { sqlite3_column_int64(statement, index) }
        func data(_ index: Int32) -> Data {
            let count = Int(sqlite3_column_bytes(statement, index))
            guard count > 0, let bytes = sqlite3_column_blob(statement, index) else { return Data() }
            return Data(bytes: bytes, count: count)
        }
    }

    enum Value {
        case text(String)
        case int(Int64)
        case blob(Data)
    }

    let handle: OpaquePointer
    private let damage: String

    init(handle: OpaquePointer, damage: String) {
        self.handle = handle
        self.damage = damage
    }

    private func failure() -> LibraryBackupError {
        .damaged(damage)
    }

    func execute(_ sql: String, _ bindings: [Value] = []) throws {
        let statement = try prepare(sql, bindings)
        defer { sqlite3_finalize(statement) }
        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE || code == SQLITE_ROW else { throw failure() }
    }

    func forEach(_ sql: String, _ bindings: [Value] = [], _ body: (Row) throws -> Void) throws {
        let statement = try prepare(sql, bindings)
        defer { sqlite3_finalize(statement) }
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return }
            guard code == SQLITE_ROW else { throw failure() }
            try body(Row(statement: statement))
        }
    }

    func text(_ sql: String, _ bindings: [Value] = []) throws -> String? {
        var value: String?
        try forEach(sql, bindings) { row in if value == nil { value = row.text(0) } }
        return value
    }

    func integer(_ sql: String, _ bindings: [Value] = []) throws -> Int64? {
        var value: Int64?
        try forEach(sql, bindings) { row in if value == nil { value = row.int64(0) } }
        return value
    }

    func tableExists(_ name: String) throws -> Bool {
        try integer("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = ?;", [.text(name)]) == 1
    }

    private func prepare(_ sql: String, _ bindings: [Value]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, binding) in bindings.enumerated() {
            let index = Int32(offset + 1)
            let code: Int32
            switch binding {
            case let .text(value): code = sqlite3_bind_text(statement, index, value, -1, transient)
            case let .int(value): code = sqlite3_bind_int64(statement, index, value)
            case let .blob(value):
                code = value.withUnsafeBytes { buffer in
                    sqlite3_bind_blob(statement, index, buffer.baseAddress ?? UnsafeRawPointer(bitPattern: 1),
                                      Int32(buffer.count), transient)
                }
            }
            guard code == SQLITE_OK else { sqlite3_finalize(statement); throw failure() }
        }
        return statement
    }
}

/// The archive container: a manifest row, an entry table, and ordered chunks.
final class BackupArchive {
    struct Entry {
        let name: String
        let byteSize: Int64
        let sha256: String
        let chunkCount: Int64
    }

    private var handle: OpaquePointer?
    private let connection: BackupSQLite

    private init(handle: OpaquePointer, damage: String) {
        self.handle = handle
        connection = BackupSQLite(handle: handle, damage: damage)
    }

    deinit { close() }

    func close() {
        if let handle { sqlite3_close(handle) }
        handle = nil
    }

    static func create(at url: URL) throws -> BackupArchive {
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(url.path(percentEncoded: false), &handle,
                                   SQLITE_OPEN_CREATE | SQLITE_OPEN_EXCLUSIVE | SQLITE_OPEN_READWRITE, nil)
        guard code == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw LibraryBackupError.writeFailed("The backup file could not be created.")
        }
        let archive = BackupArchive(handle: handle, damage: "The backup file could not be written.")
        let sql = archive.connection
        try sql.execute("PRAGMA journal_mode = DELETE;")
        try sql.execute("PRAGMA synchronous = FULL;")
        try sql.execute("PRAGMA application_id = \(LibraryBackup.applicationID);")
        try sql.execute("PRAGMA user_version = \(LibraryBackupManifest.currentFormatVersion);")
        try sql.execute("""
            CREATE TABLE archive_manifest (
                singleton INTEGER PRIMARY KEY CHECK(singleton = 1),
                format_version INTEGER NOT NULL,
                manifest BLOB NOT NULL,
                manifest_sha256 TEXT NOT NULL
            );
            """)
        try sql.execute("""
            CREATE TABLE archive_entries (
                name TEXT PRIMARY KEY NOT NULL,
                byte_size INTEGER NOT NULL,
                sha256 TEXT NOT NULL,
                chunk_count INTEGER NOT NULL
            );
            """)
        try sql.execute("""
            CREATE TABLE archive_chunks (
                name TEXT NOT NULL,
                sequence INTEGER NOT NULL,
                data BLOB NOT NULL,
                PRIMARY KEY(name, sequence)
            ) WITHOUT ROWID;
            """)
        try sql.execute("BEGIN IMMEDIATE TRANSACTION;")
        return archive
    }

    static func openForReading(_ url: URL) throws -> BackupArchive {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path(percentEncoded: false), &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let handle else {
            if let handle { sqlite3_close(handle) }
            throw LibraryBackupError.notABackup
        }
        let archive = BackupArchive(handle: handle, damage: "The archive could not be read.")
        do {
            try archive.connection.execute("PRAGMA query_only = ON;")
            try archive.connection.execute("PRAGMA trusted_schema = OFF;")
            guard try archive.connection.integer("PRAGMA application_id;") == Int64(LibraryBackup.applicationID) else {
                throw LibraryBackupError.notABackup
            }
        } catch let error as LibraryBackupError where error == .damaged("The archive could not be read.") {
            // A non-SQLite file fails its first read.
            throw LibraryBackupError.notABackup
        }
        return archive
    }

    /// Writes a file as ordered chunks while hashing it.
    @discardableResult
    func add(name: String, contentsOf source: URL) throws -> (sha256: String, size: Int64) {
        let file: FileHandle
        do { file = try FileHandle(forReadingFrom: source) }
        catch { throw LibraryBackupError.writeFailed("\(name) could not be read.") }
        defer { try? file.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        var sequence: Int64 = 0
        while true {
            let chunk: Data
            do { chunk = try file.read(upToCount: LibraryBackup.chunkSize) ?? Data() }
            catch { throw LibraryBackupError.writeFailed("\(name) could not be read.") }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            size += Int64(chunk.count)
            try connection.execute("INSERT INTO archive_chunks(name, sequence, data) VALUES (?, ?, ?);",
                                   [.text(name), .int(sequence), .blob(chunk)])
            sequence += 1
        }
        let digest = LibraryBackup.sha256Hex(hasher.finalize())
        try connection.execute("INSERT INTO archive_entries(name, byte_size, sha256, chunk_count) VALUES (?, ?, ?, ?);",
                               [.text(name), .int(size), .text(digest), .int(sequence)])
        return (digest, size)
    }

    func finish(manifest: LibraryBackupManifest) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(manifest)
        let digest = LibraryBackup.sha256Hex(SHA256.hash(data: data))
        try connection.execute("""
            INSERT INTO archive_manifest(singleton, format_version, manifest, manifest_sha256) VALUES (1, ?, ?, ?);
            """, [.int(Int64(manifest.formatVersion)), .blob(data), .text(digest)])
        try connection.execute("COMMIT;")
        guard let handle, sqlite3_close(handle) == SQLITE_OK else {
            throw LibraryBackupError.writeFailed("The backup file could not be closed.")
        }
        self.handle = nil
    }

    func readManifest() throws -> LibraryBackupManifest {
        guard try connection.tableExists("archive_manifest"), try connection.tableExists("archive_entries"),
              try connection.tableExists("archive_chunks") else {
            throw LibraryBackupError.damaged("The archive is missing required sections.")
        }
        var stored: (version: Int64, data: Data, digest: String)?
        try connection.forEach("SELECT format_version, manifest, manifest_sha256 FROM archive_manifest WHERE singleton = 1;") { row in
            stored = (row.int64(0), row.data(1), row.text(2) ?? "")
        }
        guard let stored else { throw LibraryBackupError.damaged("The archive has no manifest.") }
        guard LibraryBackup.sha256Hex(SHA256.hash(data: stored.data)) == stored.digest else {
            throw LibraryBackupError.damaged("The manifest checksum does not match.")
        }
        guard stored.version <= Int64(LibraryBackupManifest.currentFormatVersion) else {
            throw LibraryBackupError.unsupportedFormat(Int(stored.version))
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode(LibraryBackupManifest.self, from: stored.data) }
        catch { throw LibraryBackupError.damaged("The manifest could not be read.") }
    }

    func entries() throws -> [String: Entry] {
        var result: [String: Entry] = [:]
        try connection.forEach("SELECT name, byte_size, sha256, chunk_count FROM archive_entries;") { row in
            let entry = Entry(name: row.text(0) ?? "", byteSize: row.int64(1), sha256: row.text(2) ?? "", chunkCount: row.int64(3))
            result[entry.name] = entry
        }
        return result
    }

    /// Streams an entry's chunks in order, checking sequence, size, and
    /// checksum. Writes to `destination` when provided.
    func stream(entry: Entry, to destination: URL?) throws {
        var output: FileHandle?
        if let destination {
            guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
                throw LibraryBackupError.writeFailed("A restored file could not be staged.")
            }
            output = try FileHandle(forWritingTo: destination)
        }
        defer { try? output?.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        var expectedSequence: Int64 = 0
        try connection.forEach("SELECT sequence, data FROM archive_chunks WHERE name = ? ORDER BY sequence;",
                               [.text(entry.name)]) { row in
            guard row.int64(0) == expectedSequence else {
                throw LibraryBackupError.damaged("Part of \(entry.name) is missing.")
            }
            let data = row.data(1)
            hasher.update(data: data)
            size += Int64(data.count)
            try output?.write(contentsOf: data)
            expectedSequence += 1
        }
        guard expectedSequence == entry.chunkCount, size == entry.byteSize,
              LibraryBackup.sha256Hex(hasher.finalize()) == entry.sha256 else {
            throw LibraryBackupError.damaged("\(entry.name) does not match its checksum.")
        }
        try output?.synchronize()
    }
}
