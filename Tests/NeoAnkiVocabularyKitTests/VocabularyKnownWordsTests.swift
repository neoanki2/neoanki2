import Foundation
import NeoAnkiTestSupport
@testable import NeoAnkiVocabularyKit
import Testing

@Test func matchKeysAgreeWithTheSharedVectors() throws {
    struct Vectors: Decodable { struct Vector: Decodable { let language, input, key: String }; let vectors: [Vector] }
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("NeoAnkiCore/Tests/Fixtures/vocabulary-match-keys.json")
    let vectors = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url)).vectors
    #expect(!vectors.isEmpty)
    for vector in vectors {
        #expect(VocabularyMatchKey.make(vector.input, language: vector.language) == vector.key, "\(vector.input)")
    }
}

@Test func inflectedAndUnstressedWordsResolveToTheirDictionaryForms() async throws {
    let workspace = try KnownWordsWorkspace()
    defer { workspace.cleanup() }
    func entry(_ id: String, _ canonical: String, forms: [String], frequency: Double? = nil, language: String = "uk") -> LexicalEntry {
        LexicalEntry(id: id, language: language, canonicalForm: LexicalForm(text: LocalizedText(canonical)),
                     forms: forms.map { LexicalForm(text: LocalizedText($0)) }, frequency: frequency)
    }
    let entries = [
        entry("book", "кни́жка", forms: ["кни́жки", "кни́жку", "кни́жкою"], frequency: 50),
        entry("meat", "м’ясо", forms: ["м’яса"], frequency: 80),
        entry("mother", "ма́ти", forms: ["ма́тері"], frequency: 90),
        entry("have", "ма́ти", forms: ["ма́ю"], frequency: 95),
        entry("city", "Ки́їв", forms: ["Ки́єва"]),
        entry("english", "book", forms: ["books"], frequency: 99, language: "en"),
    ]
    let jsonl = try workspace.writeJSONL(entries)
    let packURL = workspace.root.appendingPathComponent("Forms.neovocab")
    try VocabularyPackCompiler.compile(jsonlURL: jsonl, to: packURL,
        descriptor: .init(id: "forms", title: "Forms", languages: ["uk", "en"], capabilities: [.lexicon]))
    let pack = try await VocabularyPack.open(at: packURL)

    let resolved = try await pack.resolveDictionaryForms(
        of: ["книжку", "Книжкою", "м'яса", "мати", "києва", "books", "невідоме"], language: "uk-UA")
    #expect(resolved["книжку"] == ["кни́жка"])
    #expect(resolved["Книжкою"] == ["кни́жка"])
    #expect(resolved["м'яса"] == ["м’ясо"])
    #expect(resolved["мати"] == ["ма́ти"])
    #expect(resolved["києва"] == ["Ки́їв"])
    #expect(resolved["books"] == nil)
    #expect(resolved["невідоме"] == nil)
    #expect(try await pack.resolveDictionaryForms(of: ["books"], language: "en")["books"] == ["book"])
    await #expect(throws: VocabularyPackError.self) {
        _ = try await pack.resolveDictionaryForms(of: (0...VocabularyPack.maximumResolvedWords).map(String.init), language: "uk")
    }

    let band = try await pack.frequencyBand(language: "uk", offset: 0, limit: 10)
    #expect(band.total == 4)
    #expect(band.words == ["ма́ти", "ма́ти", "м’ясо", "кни́жка"])
    let sample = try await pack.frequencyBand(language: "uk", offset: 0, limit: 10, sample: 2)
    #expect(sample.words.count == 2 && sample.total == 4)
}

@Test func installedHeadwordLookupUsesTheIndexWithoutReadingMedia() async throws {
    let workspace = try KnownWordsWorkspace()
    defer { workspace.cleanup() }
    let media = workspace.root.appendingPathComponent("source-media", isDirectory: true)
    try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
    try Data([1, 2, 3]).write(to: media.appendingPathComponent("word.ogg"))
    let entry = LexicalEntry(
        id: "book", language: "en", canonicalForm: .init(text: .init("book")),
        forms: [.init(text: .init("books")), .init(text: .init("written works"))],
        pronunciations: [.init(scheme: "recording", representations: [.audio(.init(path: "word.ogg"))])]
    )
    let source = workspace.root.appendingPathComponent("Books.neovocab")
    try VocabularyPackCompiler.compile(jsonlURL: workspace.writeJSONL([entry]), to: source,
        descriptor: .init(id: "books", title: "Books", languages: ["en"], capabilities: [.lexicon, .pronunciation]),
        options: .init(mediaDirectoryURL: media))
    let store = InstalledVocabularyPackStore(rootURL: workspace.root.appendingPathComponent("installed"))
    let installed = try await store.install(from: source)

    // A full open would reject the missing recording. Reading the headword needs only the index.
    try FileManager.default.removeItem(at: installed.packageURL.appendingPathComponent("media/word.ogg"))
    await #expect(throws: VocabularyPackError.self) { try await VocabularyPack.open(at: installed.packageURL) }
    let forms = Set(["books", "written works"])
    let expected = [
        "books": ["book"],
        "written works": ["book"],
    ]
    let misses = (0..<VocabularyPack.maximumResolvedWords).map { "missing-\($0)" }
    #expect(try await store.dictionaryForms(of: forms.union(misses), language: "en-GB") == expected)
    #expect(try await store.dictionaryForms(of: forms, language: "en-GB") == expected)
    #expect(try await store.dictionaryForms(of: ["books"], language: "fr").isEmpty)

    // Both hits and misses survive reopening the store. A newly added word alone needs a lookup.
    let reopened = InstalledVocabularyPackStore(rootURL: await store.rootURL)
    let cached = try await reopened.dictionaryFormProjection(of: forms.union(misses), language: "en", resolveMissing: false)
    #expect(cached.isComplete)
    #expect(cached.forms == expected)
    let partial = try await reopened.dictionaryFormProjection(of: ["books", "new"], language: "en", resolveMissing: false)
    #expect(!partial.isComplete)
    #expect(partial.forms == ["books": ["book"]])

    let index = installed.packageURL.appendingPathComponent("lexicon.sqlite")
    try FileManager.default.removeItem(at: index)
    try FileManager.default.createSymbolicLink(
        at: index, withDestinationURL: source.appendingPathComponent("lexicon.sqlite")
    )
    #expect(try await store.dictionaryForms(of: ["books"], language: "en").isEmpty)
}

@Test func headwordProjectionIsInvalidatedByPackReplacement() async throws {
    let workspace = try KnownWordsWorkspace()
    defer { workspace.cleanup() }
    let store = InstalledVocabularyPackStore(rootURL: workspace.root.appendingPathComponent("installed"))

    func source(canonical: String) throws -> URL {
        let entry = LexicalEntry(id: "term", language: "en", canonicalForm: .init(text: .init(canonical)),
                                 forms: [.init(text: .init("shared"))])
        let url = workspace.root.appendingPathComponent("\(canonical).neovocab")
        try VocabularyPackCompiler.compile(jsonlURL: workspace.writeJSONL([entry]), to: url,
            descriptor: .init(id: "terms", title: "Terms", languages: ["en"], capabilities: [.lexicon]))
        return url
    }

    try await store.install(from: source(canonical: "previous"))
    #expect(try await store.dictionaryForms(of: ["shared"], language: "en") == ["shared": ["previous"]])

    try await store.install(from: source(canonical: "current"), replacingExisting: true)
    let pending = try await store.dictionaryFormProjection(of: ["shared"], language: "en", resolveMissing: false)
    #expect(!pending.isComplete)
    #expect(pending.forms.isEmpty)
    #expect(try await store.dictionaryForms(of: ["shared"], language: "en") == ["shared": ["current"]])
}

/// The decoded projection is kept in memory between reads, but a file that
/// changed on disk, or was rewritten by `store`, is decoded again.
@Test func memoizedHeadwordProjectionFollowsTheFileOnDisk() async throws {
    let workspace = try KnownWordsWorkspace()
    defer { workspace.cleanup() }
    let database = workspace.root.appendingPathComponent("pack.sqlite")
    try Data("db".utf8).write(to: database)
    let revisions = [try KnownWordFormCache.PackRevision(database: database, digest: "digest")]
    let cache = KnownWordFormCache()
    await cache.store(["one": ["first"]], at: workspace.root, language: "en", revisions: revisions)
    #expect(await cache.load(at: workspace.root, language: "en", revisions: revisions) == ["one": ["first"]])
    await cache.store(["two": ["second"]], at: workspace.root, language: "en", revisions: revisions)
    #expect(await cache.load(at: workspace.root, language: "en", revisions: revisions)
        == ["one": ["first"], "two": ["second"]])

    // Another process replaces the file: the next read decodes it again.
    let folder = workspace.root.appendingPathComponent(KnownWordFormCache.folderName)
    let file = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
    struct Projection: Encodable { let revisions: [KnownWordFormCache.PackRevision]; let forms: [String: [String]] }
    try JSONEncoder().encode(Projection(revisions: revisions, forms: ["three": ["third", "longer"]])).write(to: file)
    #expect(await cache.load(at: workspace.root, language: "en", revisions: revisions) == ["three": ["third", "longer"]])
    try FileManager.default.removeItem(at: file)
    #expect(await cache.load(at: workspace.root, language: "en", revisions: revisions).isEmpty)
}

private struct KnownWordsWorkspace {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-known-words-\(UUID().uuidString)", isDirectory: true)

    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false) }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    func writeJSONL(_ entries: [LexicalEntry]) throws -> URL {
        let url = root.appendingPathComponent("entries.jsonl")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = Data()
        for entry in entries { data.append(try encoder.encode(entry)); data.append(0x0A) }
        try data.write(to: url)
        return url
    }
}
