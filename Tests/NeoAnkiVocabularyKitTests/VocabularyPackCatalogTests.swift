import CryptoKit
import Foundation
import NeoAnkiTestSupport
@testable import NeoAnkiVocabularyKit
import Testing
import zlib

// The public pack catalog is untrusted: these cover decoding, entry validation, streaming gzip
// decompression with its checksums, and how a catalog pack relates to the installed ones.

private func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
private let digestA = String(repeating: "a", count: 64)
private let digestB = String(repeating: "b", count: 64)

private func catalogRoot() throws -> URL {
    let root = TestTemporaryDirectory.url.appendingPathComponent("neoanki-vocabulary-catalog-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

/// A gzip member of `data`, as `gzip` writes it.
func gzipped(_ data: Data, level: Int32 = 6) throws -> Data {
    var stream = z_stream()
    guard deflateInit2_(&stream, level, Z_DEFLATED, 16 + MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
                        zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw CancellationError() }
    defer { deflateEnd(&stream) }
    var output = [UInt8](repeating: 0, count: Int(deflateBound(&stream, UInt(data.count))) + 64)
    var input = [UInt8](data)
    let status = input.withUnsafeMutableBufferPointer { inBuffer in
        output.withUnsafeMutableBufferPointer { outBuffer in
            stream.next_in = inBuffer.baseAddress
            stream.avail_in = uInt(inBuffer.count)
            stream.next_out = outBuffer.baseAddress
            stream.avail_out = uInt(outBuffer.count)
            return deflate(&stream, Z_FINISH)
        }
    }
    guard status == Z_STREAM_END else { throw CancellationError() }
    return Data(output[0 ..< Int(stream.total_out)])
}

private func entryJSON(id: String = "neoanki.dictionary.en-en", packFormatVersion: Int = 2,
                       manifestPath: String = "manifest.json", databasePath: String = "lexicon.sqlite",
                       databaseURL: String = "https://github.com/neoanki2/vocabulary-packs/releases/download/t/en.lexicon.sqlite.gz",
                       compression: String = "gzip", extraFiles: String = "") -> String {
    """
    {"id": "\(id)", "title": "English Dictionary", "summary": "Wiktionary English.",
     "targetLanguage": "en", "hostLanguage": "en", "languages": ["en"],
     "capabilities": ["lexicon", "pronunciation"], "packFormatVersion": \(packFormatVersion),
     "version": "2026.12.14", "entryCount": 763075, "license": "CC BY-SA 4.0",
     "attribution": "Wiktionary contributors", "databaseSHA256": "\(digestA)",
     "futureField": {"nested": [1, 2]},
     "files": [
       {"path": "\(manifestPath)", "url": "https://github.com/neoanki2/vocabulary-packs/releases/download/t/en.manifest.json",
        "size": 900, "sha256": "\(digestB)", "compression": "none"},
       {"path": "\(databasePath)", "url": "\(databaseURL)", "size": 400000000, "sha256": "\(digestA)",
        "compression": "\(compression)", "compressedSize": 120000000, "compressedSHA256": "\(digestB)", "level": 9}\(extraFiles)
     ],
     "text": {"url": "https://github.com/x.jsonl.gz", "size": 1, "sha256": "\(digestA)", "compression": "gzip"}}
    """
}

private func catalogJSON(_ entries: [String], format: String = "neoanki-vocabulary-catalog", version: Int = 1) -> Data {
    Data("""
    {"format": "\(format)", "formatVersion": \(version), "generatedAt": "2026-12-14", "packs": [\(entries.joined(separator: ","))]}
    """.utf8)
}

@Test func catalogDecodesPacksAndIgnoresUnknownFields() throws {
    let catalog = try VocabularyPackCatalog.decode(catalogJSON([entryJSON()]))
    #expect(catalog.skipped.isEmpty)
    let entry = try #require(catalog.packs.first)
    #expect(entry.id == "neoanki.dictionary.en-en")
    #expect(entry.title == "English Dictionary")
    #expect(entry.languages == ["en"] && entry.targetLanguage == "en" && entry.hostLanguage == "en")
    #expect(entry.entryCount == 763_075)
    #expect(entry.databaseFile == "lexicon.sqlite")
    #expect(entry.downloadSize == 900 + 120_000_000)
    #expect(entry.installedSize == 900 + 400_000_000)
    #expect(entry.files[1].isGzip && entry.files[1].downloadSHA256 == digestB)
    #expect(entry.license == "CC BY-SA 4.0")
}

@Test func catalogSkipsUnsupportedAndUnsafeEntriesButKeepsTheRest() throws {
    let entries = [
        entryJSON(id: "ok"),
        entryJSON(id: "newer", packFormatVersion: 99),
        entryJSON(id: "zstd", compression: "zstd"),
        entryJSON(id: "absolute", databasePath: "/etc/lexicon.sqlite"),
        entryJSON(id: "parent", extraFiles: #", {"path": "media/../x.mp3", "url": "https://a.example/x", "size": 1, "sha256": "\#(digestA)", "compression": "none"}"#),
        entryJSON(id: "empty-component", extraFiles: #", {"path": "media//x.mp3", "url": "https://a.example/x", "size": 1, "sha256": "\#(digestA)", "compression": "none"}"#),
        entryJSON(id: "backslash", extraFiles: #", {"path": "media/a\\b.mp3", "url": "https://a.example/x", "size": 1, "sha256": "\#(digestA)", "compression": "none"}"#),
        entryJSON(id: "duplicate", extraFiles: #", {"path": "Manifest.JSON", "url": "https://a.example/x", "size": 1, "sha256": "\#(digestA)", "compression": "none"}"#),
        entryJSON(id: "outside-media", extraFiles: #", {"path": "other/x.mp3", "url": "https://a.example/x", "size": 1, "sha256": "\#(digestA)", "compression": "none"}"#),
        entryJSON(id: "http", databaseURL: "http://github.com/x.gz"),
        entryJSON(id: "credentials", databaseURL: "https://user:secret@github.com/x.gz"),
        entryJSON(id: "file-url", databaseURL: "file:///etc/passwd"),
        entryJSON(id: "no-manifest", manifestPath: "manifest2.json"),
        #"{"id": "malformed", "files": "none"}"#,
        entryJSON(id: "ok"),
    ]
    let catalog = try VocabularyPackCatalog.decode(catalogJSON(entries))
    #expect(catalog.packs.map(\.id) == ["ok"])
    #expect(catalog.skipped.map(\.id) == ["newer", "zstd", "absolute", "parent", "empty-component", "backslash", "duplicate",
                                         "outside-media", "http", "credentials", "file-url", "no-manifest", "malformed", "ok"])
    #expect(catalog.skipped[0].reason.contains("newer version of NeoAnki2"))
}

@Test func catalogOfUnknownFormatOrVersionOrSizeIsRejected() throws {
    #expect(throws: VocabularyPackCatalogError.unsupportedCatalog) {
        try VocabularyPackCatalog.decode(catalogJSON([entryJSON()], format: "something-else"))
    }
    #expect(throws: VocabularyPackCatalogError.unsupportedCatalog) {
        try VocabularyPackCatalog.decode(catalogJSON([entryJSON()], version: 2))
    }
    #expect(throws: VocabularyPackCatalogError.catalogTooLarge) {
        try VocabularyPackCatalog.decode(Data(count: VocabularyPackCatalog.maximumBytes + 1))
    }
    #expect(throws: VocabularyPackCatalogError.self) { try VocabularyPackCatalog.decode(Data("[]".utf8)) }
    let many = Array(repeating: #"{"id": "x"}"#, count: VocabularyPackCatalog.maximumPacks + 1)
    #expect(throws: VocabularyPackCatalogError.self) { try VocabularyPackCatalog.decode(catalogJSON(many)) }
}

@Test func catalogPathAndURLRules() throws {
    for path in ["manifest.json", "media/a/b.mp3", "lexicon.sqlite"] {
        try VocabularyPackCatalogEntry.validatePath(path)
    }
    for path in ["", "/abs", "a/../b", "..", "./a", "a//b", "a/", "a\\b", "\\a", "a\u{0}b", "a\nb", String(repeating: "x", count: 256)] {
        #expect(throws: VocabularyPackCatalogError.self, "\(path.debugDescription)") { try VocabularyPackCatalogEntry.validatePath(path) }
    }
    #expect(VocabularyPackCatalogEntry.isAllowedDownloadURL(URL(string: "https://objects.githubusercontent.com/a")!))
    #expect(VocabularyPackCatalogEntry.isAllowedDownloadURL(URL(string: "HTTPS://github.com/a")!))
    for url in ["http://github.com/a", "ftp://github.com/a", "file:///a", "https:///a", "https://u:p@github.com/a", "relative/path"] {
        #expect(!VocabularyPackCatalogEntry.isAllowedDownloadURL(URL(string: url)!), "\(url)")
    }
}

@Test func catalogStateComparesInstalledBuildsByDatabaseChecksum() throws {
    let entry = try #require(try VocabularyPackCatalog.decode(catalogJSON([entryJSON()])).packs.first)
    func installed(_ id: String, _ digest: String?) -> InstalledVocabularyPack {
        .init(id: id, title: "T", languages: ["en"], entryCount: 1, packageURL: URL(fileURLWithPath: "/tmp/x.neovocab"),
              databaseSHA256: digest)
    }
    #expect(entry.state(installed: []) == .notInstalled)
    #expect(entry.state(installed: [installed("other", digestA)]) == .notInstalled)
    #expect(entry.state(installed: [installed(entry.id, digestA.uppercased())]) == .installed)
    #expect(entry.state(installed: [installed(entry.id, digestB)]) == .updateAvailable)
    #expect(entry.state(installed: [installed(entry.id, nil)]) == .updateAvailable)
}

@Test func gzipStreamsLargeFilesAndVerifiesSizeAndChecksum() throws {
    let root = try catalogRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    // Several megabytes of mixed content cross many read and output buffers.
    var original = Data()
    var generator = SystemRandomNumberGenerator()
    for index in 0 ..< 60_000 {
        original.append(Data("line \(index) \(UInt64.random(in: 0 ... 1_000, using: &generator))\n".utf8))
        if index % 7 == 0 { original.append(Data((0 ..< 64).map { _ in UInt8.random(in: 0 ... 255, using: &generator) })) }
    }
    let source = root.appendingPathComponent("in.gz")
    try gzipped(original).write(to: source)
    let output = root.appendingPathComponent("out")
    try GzipFile.inflate(source, to: output, expectedSize: Int64(original.count), expectedSHA256: hex(original), name: "out")
    #expect(try Data(contentsOf: output) == original)

    // Concatenated members decompress to the concatenated content, as gunzip reads them.
    let halves = (original.prefix(1_000_000), original.dropFirst(1_000_000))
    try (gzipped(Data(halves.0)) + gzipped(Data(halves.1))).write(to: source)
    try FileManager.default.removeItem(at: output)
    try GzipFile.inflate(source, to: output, expectedSize: Int64(original.count), expectedSHA256: hex(original), name: "out")
    #expect(try Data(contentsOf: output) == original)

    try gzipped(original).write(to: source)
    for (size, digest, expected) in [
        (Int64(original.count), digestA, VocabularyPackCatalogError.checksumMismatch("out")),
        (Int64(original.count) + 1, hex(original), .sizeMismatch("out")),
        // Output beyond the declared size stops the decompression: a gzip bomb cannot fill the disk.
        (Int64(1_000), hex(original), .sizeMismatch("out")),
    ] {
        try? FileManager.default.removeItem(at: output)
        #expect(throws: expected) { try GzipFile.inflate(source, to: output, expectedSize: size, expectedSHA256: digest, name: "out") }
    }

    let compressed = try gzipped(original)
    for damaged in [compressed.prefix(compressed.count / 2), Data("not gzip at all".utf8), Data()] {
        try Data(damaged).write(to: source)
        try? FileManager.default.removeItem(at: output)
        #expect(throws: VocabularyPackCatalogError.corruptDownload("out")) {
            try GzipFile.inflate(source, to: output, expectedSize: Int64(original.count), expectedSHA256: hex(original), name: "out")
        }
    }
}

@Test func stagingRejectsADownloadThatFailsItsCatalogChecksumBeforeDecompressing() throws {
    let root = try catalogRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = Data(repeating: 7, count: 10_000)
    let compressed = try gzipped(database)
    let manifest = Data("{}".utf8)
    let entry = VocabularyPackCatalogEntry(
        id: "fixture", title: "Fixture", languages: ["en"], version: "1", entryCount: 0, databaseSHA256: hex(database),
        files: [
            .init(path: "manifest.json", url: URL(string: "https://example.com/m")!, size: Int64(manifest.count), sha256: hex(manifest)),
            .init(path: "lexicon.sqlite", url: URL(string: "https://example.com/l")!, size: Int64(database.count), sha256: hex(database),
                  compression: "gzip", compressedSize: Int64(compressed.count), compressedSHA256: hex(compressed)),
        ])
    try entry.validate()
    let staging = try VocabularyPackCatalogStaging.prepare(entry, in: root)
    #expect(staging.directory.path.hasPrefix(root.appendingPathComponent(".catalog-downloads").path))
    try manifest.write(to: staging.downloadFile(at: 0))
    try staging.accept(fileAt: 0)

    var tampered = compressed
    tampered[tampered.count - 9] ^= 0xFF
    try tampered.write(to: staging.downloadFile(at: 1))
    #expect(throws: VocabularyPackCatalogError.checksumMismatch("lexicon.sqlite")) { try staging.accept(fileAt: 1) }
    #expect(!FileManager.default.fileExists(atPath: staging.packageURL.appendingPathComponent("lexicon.sqlite").path))

    try compressed.prefix(10).write(to: staging.downloadFile(at: 1))
    #expect(throws: VocabularyPackCatalogError.sizeMismatch("lexicon.sqlite")) { try staging.accept(fileAt: 1) }

    try compressed.write(to: staging.downloadFile(at: 1))
    try staging.accept(fileAt: 1)
    #expect(try Data(contentsOf: staging.packageURL.appendingPathComponent("lexicon.sqlite")) == database)

    // A download needs room for the pack twice (download and validated copy) plus the largest file.
    #expect(VocabularyPackCatalogStaging.requiredSpace(for: entry) == 2 * entry.installedSize + Int64(compressed.count))

    VocabularyPackCatalogStaging.removeAbandoned(in: root, keeping: [])
    #expect(!FileManager.default.fileExists(atPath: staging.directory.path))
}
