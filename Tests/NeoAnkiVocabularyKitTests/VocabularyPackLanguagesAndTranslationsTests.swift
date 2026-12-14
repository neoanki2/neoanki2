import Foundation
import NeoAnkiTestSupport
import NeoAnkiVocabularyKit
import Testing

private func temporaryRoot() throws -> URL {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-vocabulary-pairs-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

private func jsonl(_ entries: [LexicalEntry], in root: URL) throws -> URL {
    let url = root.appendingPathComponent("entries-\(UUID().uuidString).jsonl")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    var data = Data()
    for entry in entries { data.append(try encoder.encode(entry)); data.append(0x0A) }
    try data.write(to: url)
    return url
}

private func japaneseEntry(translations: [LocalizedText]) -> LexicalEntry {
    LexicalEntry(
        id: "mori", language: "ja",
        canonicalForm: LexicalForm(id: "canonical", text: LocalizedText("森", language: "ja")),
        senses: [LexicalSense(
            id: "forest",
            definitions: [Definition(text: LocalizedText("forest", language: "en"))],
            examples: [UsageExample(
                text: LocalizedText("野獣は森に住んでいる。", language: "ja"),
                target: ExampleTarget(exactText: "森"),
                translations: translations
            )]
        )]
    )
}

@Test func exampleTranslationsAreOptionalAndOmittedWhenEmpty() throws {
    let legacy = Data(#"{"text":{"value":"野獣は森に住んでいる。","language":"ja"}}"#.utf8)
    let decoded = try JSONDecoder().decode(UsageExample.self, from: legacy)
    #expect(decoded.translations.isEmpty)
    let reencoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
    #expect(reencoded["translations"] == nil)

    let translated = UsageExample(text: LocalizedText("森", language: "ja"),
                                  translations: [LocalizedText("A forest.", language: "en"), LocalizedText("Un bosque.")])
    let roundTripped = try JSONDecoder().decode(UsageExample.self, from: JSONEncoder().encode(translated))
    #expect(roundTripped == translated)
    let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(translated)) as? [String: Any])
    let translations = try #require(object["translations"] as? [[String: Any]])
    #expect(translations.first?["value"] as? String == "A forest.")
    #expect(translations.first?["language"] as? String == "en")
}

@Test func compiledPacksKeepExampleTranslationsWithoutIndexingThem() async throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let entry = japaneseEntry(translations: [LocalizedText("Wild beasts live in the forest.", language: "en")])
    let package = root.appendingPathComponent("Japanese.neovocab")
    try VocabularyPackCompiler.compile(
        jsonlURL: try jsonl([entry], in: root), to: package,
        descriptor: .init(id: "ja", title: "Japanese", languages: ["ja"], targetLanguage: "ja", hostLanguage: "en",
                          capabilities: [.lexicon, .corpus])
    )
    let pack = try await VocabularyPack.open(at: package)
    let found = try await pack.search(query: "森", mode: .exact, limit: 5)
    #expect(found.first?.senses.first?.examples.first?.translations == entry.senses[0].examples[0].translations)
    #expect(try await pack.search(query: "Wild", mode: .prefix, limit: 5).isEmpty)
}

@Test func compilerRejectsEmptyAndExcessiveExampleTranslations() throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let descriptor = VocabularyPackDescriptor(id: "ja", title: "Japanese", languages: ["ja"], hostLanguage: "en",
                                              capabilities: [.corpus])
    let empty = try jsonl([japaneseEntry(translations: [LocalizedText("  ", language: "en")])], in: root)
    #expect(throws: VocabularyPackError.malformedEntry(line: 1, reason: "Invalid vocabulary pack: example translation text is empty")) {
        try VocabularyPackCompiler.compile(jsonlURL: empty, to: root.appendingPathComponent("Empty.neovocab"),
                                           descriptor: descriptor)
    }
    var limits = VocabularyPackLimits.default
    limits.maximumTranslationsPerExample = 1
    let many = try jsonl([japaneseEntry(translations: [LocalizedText("One", language: "en"),
                                                       LocalizedText("Uno", language: "es")])], in: root)
    #expect(throws: VocabularyPackError.malformedEntry(
        line: 1, reason: "Vocabulary pack limit exceeded: too many translations in an example of sense forest")) {
        try VocabularyPackCompiler.compile(jsonlURL: many, to: root.appendingPathComponent("Many.neovocab"),
                                           descriptor: descriptor, options: .init(limits: limits))
    }
}

@Test func manifestsWithoutTargetOrHostLanguageStillDecodeAndReencodeUnchanged() throws {
    let legacy = Data("""
    {"capabilities":["lexicon"],"databaseFile":"lexicon.sqlite","databaseSHA256":"\(String(repeating: "a", count: 64))",
     "entryCount":1,"format":"neoanki-vocabulary-pack","formatVersion":1,"id":"legacy","languages":["ru","uk"],
     "mediaFiles":[],"title":"Legacy"}
    """.utf8)
    let manifest = try JSONDecoder().decode(VocabularyPackManifest.self, from: legacy)
    #expect(manifest.targetLanguage == nil)
    #expect(manifest.hostLanguage == nil)
    #expect(manifest.learnedLanguage == "ru")
    let object = try #require(JSONSerialization.jsonObject(with: CloudVocabularyPack.manifestData(manifest)) as? [String: Any])
    #expect(object["targetLanguage"] == nil)
    #expect(object["hostLanguage"] == nil)

    var paired = manifest
    paired.targetLanguage = "ru"
    paired.hostLanguage = "uk"
    let data = try CloudVocabularyPack.manifestData(paired)
    let decoded = try JSONDecoder().decode(VocabularyPackManifest.self, from: data)
    #expect(decoded == paired)
    // The cloud catalog identifies a pack by this digest, so decoding must reproduce the bytes.
    #expect(try CloudVocabularyPack.manifestData(decoded) == data)
}

@Test func compilerRecordsLanguagesAndRejectsATargetOutsideThem() throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let entries = try jsonl([japaneseEntry(translations: [])], in: root)
    let manifest = try VocabularyPackCompiler.compile(
        jsonlURL: entries, to: root.appendingPathComponent("Pair.neovocab"),
        descriptor: .init(id: "ja", title: "Japanese", languages: ["ja"], targetLanguage: "ja", hostLanguage: "en",
                          capabilities: [.lexicon])
    )
    #expect(manifest.targetLanguage == "ja")
    #expect(manifest.hostLanguage == "en")
    let stored = try JSONDecoder().decode(
        VocabularyPackManifest.self,
        from: Data(contentsOf: root.appendingPathComponent("Pair.neovocab/manifest.json"))
    )
    #expect(stored.targetLanguage == "ja" && stored.hostLanguage == "en")

    #expect(throws: VocabularyPackError.invalidPackage("Pack target language must be one of its languages.")) {
        try VocabularyPackCompiler.compile(
            jsonlURL: entries, to: root.appendingPathComponent("Foreign.neovocab"),
            descriptor: .init(id: "ja", title: "Japanese", languages: ["ja"], targetLanguage: "en", hostLanguage: "en",
                              capabilities: [.lexicon])
        )
    }
}

@Test func languagePairsNameAndRankPacks() throws {
    func manifest(languages: [String], target: String?, host: String?) -> VocabularyPackManifest {
        VocabularyPackManifest(id: "p", title: "P", languages: languages, targetLanguage: target, hostLanguage: host,
                               capabilities: [.lexicon], entryCount: 0, databaseSHA256: String(repeating: "0", count: 64))
    }
    let english = Locale(identifier: "en")
    let japanese = manifest(languages: ["ja"], target: "ja", host: "en")
    let ukrainian = manifest(languages: ["uk"], target: "uk", host: "uk")
    let legacy = manifest(languages: ["uk"], target: nil, host: nil)
    let russian = manifest(languages: ["ru", "uk"], target: "ru", host: "uk")
    #expect(japanese.languagePairTitle(locale: english) == "Japanese → English")
    #expect(ukrainian.languagePairTitle(locale: english) == "Ukrainian → Ukrainian")
    #expect(legacy.languagePairTitle(locale: english) == "Ukrainian")

    #expect(japanese.pairScore(learning: "ja", meaning: "en") == 2)
    #expect(japanese.pairScore(learning: "ja-JP", meaning: "en-GB") == 2)
    #expect(japanese.pairScore(learning: "ja", meaning: "uk") == 1)
    #expect(ukrainian.pairScore(learning: "uk", meaning: "uk") == 2)
    #expect(ukrainian.pairScore(learning: "uk", meaning: "en") == 1)
    #expect(legacy.pairScore(learning: "uk", meaning: "uk") == 1)
    // A declared target is the learned language; the pack's other languages are not.
    #expect(russian.pairScore(learning: "uk", meaning: "uk") == 0)
    #expect(manifest(languages: ["ru", "uk"], target: nil, host: nil).pairScore(learning: "uk", meaning: nil) == 1)
}
