import Foundation
import NeoAnkiTestSupport
@testable import NeoAnkiVocabularyKit
import Testing

private func temporaryRoot() throws -> URL {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-vocabulary-export-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

/// Entries that exercise the payload tables: shared sources (at least 8 entries each) with URL
/// prefixes, interned strings, frequencies, pronunciations, forms, and example translations.
private func fixtureEntries(count: Int = 24) -> [LexicalEntry] {
    let wiktionary = Provenance(sourceID: "wiktionary", sourceName: "Wiktionary", attribution: "Wiktionary contributors",
                                license: "CC BY-SA 4.0")
    return (0 ..< count).map { index in
        let word = "слово\(index)"
        var provenance = wiktionary
        provenance.recordID = "record-\(index)"
        provenance.sourceURL = "https://uk.wiktionary.org/wiki/\(word)"
        return LexicalEntry(
            id: "uk:\(String(format: "%03d", count - index))",
            language: "uk",
            canonicalForm: LexicalForm(id: "lemma", text: LocalizedText(word, language: "uk"), kind: "lemma"),
            forms: [LexicalForm(id: "plural", text: LocalizedText(word + "а", language: "uk"), kind: "inflected",
                                grammaticalFeatures: [LexicalTrait(name: "number", value: "plural")])],
            pronunciations: [Pronunciation(id: "ipa", scheme: "ipa",
                                           representations: [.text(LocalizedText("[ˈslɔwɔ\(index)]"))],
                                           formIDs: ["lemma"])],
            senses: [LexicalSense(
                id: "s1",
                definitions: [Definition(text: LocalizedText("Значення \(index) / meaning", language: "uk"))],
                examples: [UsageExample(
                    text: LocalizedText("Це \(word) тут.", language: "uk"),
                    target: ExampleTarget(exactText: word),
                    translations: index.isMultiple(of: 3) ? [LocalizedText("This is word \(index).", language: "en")] : []
                )],
                labels: index.isMultiple(of: 2) ? ["розм."] : []
            )],
            frequency: index.isMultiple(of: 4) ? nil : Double(index) * 1.25 + 0.1,
            provenance: provenance
        )
    }
}

private func writeJSONL(_ entries: [LexicalEntry], to url: URL) throws {
    let encoder = JSONEncoder()
    var data = Data()
    for entry in entries { data.append(try encoder.encode(entry)); data.append(0x0A) }
    try data.write(to: url)
}

private let fixtureDescriptor = VocabularyPackDescriptor(
    id: "fixture.uk-uk", title: "Fixture", summary: "Ukrainian fixture", languages: ["uk"], targetLanguage: "uk",
    hostLanguage: "uk", capabilities: [.pronunciation, .lexicon, .morphology, .corpus, .frequency],
    provenance: Provenance(sourceID: "fixture", sourceName: "Fixture", attribution: "Fixture authors",
                           license: "CC BY 4.0", sourceURL: "https://example.invalid/fixture")
)

private func manifest(of package: URL) throws -> VocabularyPackManifest {
    try JSONDecoder().decode(VocabularyPackManifest.self, from: Data(contentsOf: package.appendingPathComponent("manifest.json")))
}

@Test(arguments: [1, 2])
func exportedPacksCompileBackToTheSamePack(formatVersion: Int) async throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("source.jsonl")
    let entries = fixtureEntries()
    try writeJSONL(entries, to: source)
    let original = root.appendingPathComponent("Original.neovocab")
    let originalManifest = try VocabularyPackCompiler.compile(
        jsonlURL: source, to: original, descriptor: fixtureDescriptor, options: .init(formatVersion: formatVersion)
    )

    let exported = root.appendingPathComponent("exported.jsonl")
    let exportedMetadata = root.appendingPathComponent("exported.metadata.json")
    let result = try await VocabularyPackExporter.export(packAt: original, jsonlURL: exported, metadataURL: exportedMetadata)
    #expect(result.entryCount == entries.count)
    let metadata = try VocabularyPackMetadata.read(from: exportedMetadata)
    #expect(metadata == result.metadata)
    #expect(metadata.packFormatVersion == formatVersion)
    #expect(metadata.descriptor == fixtureDescriptor)
    #expect(metadata.capabilities.map(\.rawValue) == metadata.capabilities.map(\.rawValue).sorted())
    #expect(metadata.entryCount == entries.count)
    #expect(metadata.databaseSHA256 == originalManifest.databaseSHA256)

    // Every line is the compiler's sorted-key encoding of an entry; format 2 keeps JSONL order.
    let lines = try String(decoding: Data(contentsOf: exported), as: UTF8.self).split(separator: "\n")
    let decoded = try lines.map { try JSONDecoder().decode(LexicalEntry.self, from: Data($0.utf8)) }
    #expect(decoded == (formatVersion == 2 ? entries : entries.sorted { $0.id < $1.id }))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    #expect(try lines.map(String.init) == decoded.map { String(decoding: try encoder.encode($0), as: UTF8.self) })

    let rebuilt = root.appendingPathComponent("Rebuilt.neovocab")
    let rebuiltManifest = try VocabularyPackCompiler.compile(
        jsonlURL: exported, to: rebuilt, descriptor: metadata.descriptor,
        options: .init(formatVersion: metadata.packFormatVersion)
    )
    #expect(rebuiltManifest == (try manifest(of: rebuilt)))
    if formatVersion == 2 {
        // Format 2 numbers entries in JSONL order and vacuums, so the database is byte-identical.
        #expect(rebuiltManifest == originalManifest)
        #expect(try Data(contentsOf: rebuilt.appendingPathComponent("lexicon.sqlite"))
            == Data(contentsOf: original.appendingPathComponent("lexicon.sqlite")))
    } else {
        // Format 1 inserts the exported entries in ID order, so its B-tree pages differ.
        var expected = originalManifest
        expected.databaseSHA256 = rebuiltManifest.databaseSHA256
        #expect(rebuiltManifest == expected)
    }

    let reexported = root.appendingPathComponent("reexported.jsonl")
    let reexportedMetadata = root.appendingPathComponent("reexported.metadata.json")
    try await VocabularyPackExporter.export(packAt: rebuilt, jsonlURL: reexported, metadataURL: reexportedMetadata)
    #expect(try Data(contentsOf: reexported) == Data(contentsOf: exported))
    if formatVersion == 2 {
        #expect(try Data(contentsOf: reexportedMetadata) == Data(contentsOf: exportedMetadata))
    } else {
        // Format 1 records entries by ID rather than JSONL order, so only the entries agree.
        #expect(try VocabularyPackMetadata.read(from: reexportedMetadata).descriptor == metadata.descriptor)
    }
}

@Test func exportRefusesExistingOutputsAndLeavesNothingBehind() async throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("source.jsonl")
    try writeJSONL(fixtureEntries(count: 3), to: source)
    let pack = root.appendingPathComponent("Pack.neovocab")
    try VocabularyPackCompiler.compile(jsonlURL: source, to: pack, descriptor: fixtureDescriptor)
    let metadata = root.appendingPathComponent("existing.metadata.json")
    try Data("{}".utf8).write(to: metadata)

    await #expect(throws: VocabularyPackError.self) {
        try await VocabularyPackExporter.export(packAt: pack, jsonlURL: root.appendingPathComponent("out.jsonl"),
                                                metadataURL: metadata)
    }
    await #expect(throws: VocabularyPackError.self) {
        try await VocabularyPackExporter.export(packAt: pack, jsonlURL: source,
                                                metadataURL: root.appendingPathComponent("new.metadata.json"))
    }
    let names = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
    #expect(names == ["Pack.neovocab", "existing.metadata.json", "source.jsonl"])
    #expect(throws: VocabularyPackError.self) { try VocabularyPackMetadata.read(from: metadata) }
}

@Test func exportEquivalenceNoticesMembersTheEntryModelWouldDrop() throws {
    let stored = try PayloadJSON.parse(Data(#"{"b":[1,2.5,{"x":null}],"a":"t","n":null}"#.utf8))
    #expect(try PayloadJSON.parse(Data(#"{"a":"t","b":[1,2.50,{}]}"#.utf8)).isEquivalent(to: stored))
    #expect(try !PayloadJSON.parse(Data(#"{"a":"t","b":[1,2.5,{}],"later":true}"#.utf8)).isEquivalent(to: stored))
    #expect(try !PayloadJSON.parse(Data(#"{"a":"t","b":[2.5,1,{}]}"#.utf8)).isEquivalent(to: stored))
}
