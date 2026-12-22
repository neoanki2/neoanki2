import Foundation
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiTestSupport
import NeoAnkiVocabularyKit
import Testing

// Three entries spelled "wherefore", as the English pack has them: the dictionary orders the rare
// noun ("the whys and wherefores") first, and its sense tag count makes the adverb "why" Reading
// Mode's first meaning. Add Word and Find Examples must offer the same first meaning.

private let noun = "oewn:wherefore:1:noun"
private let conjunction = "wiktionary:wherefore:2:conjunction"
private let adverb = "wiktionary:wherefore:3:adverb"

private func wherefore(_ id: String, _ partOfSpeech: String, glosses: [String], senseTags: Int? = nil) -> LexicalEntry {
    var traits = [LexicalTrait(name: "partOfSpeech", value: partOfSpeech)]
    if let senseTags { traits.append(LexicalTrait(name: "neoanki.senseTagCount", value: String(senseTags))) }
    return LexicalEntry(
        id: id, language: "en",
        canonicalForm: LexicalForm(text: LocalizedText("wherefore", language: "en"), grammaticalFeatures: traits),
        senses: glosses.enumerated().map { index, gloss in
            LexicalSense(id: "\(id):\(index)", definitions: [Definition(text: LocalizedText(gloss, language: "en"))],
                         examples: [UsageExample(text: LocalizedText("Wherefore art thou Romeo?", language: "en"),
                                                 target: .init(exactText: "Wherefore"))])
        }
    )
}

private let nounGlosses = ["The cause or reason for something.", "An explanation (the whys and wherefores)."]
private let conjunctionGloss = "Because of which; therefore."
private let adverbGloss = "Why, for what reason."

/// A compiled pack of the three entries in a fresh directory `root`, which the caller removes.
private func whereforePack() async throws -> (root: URL, pack: URL) {
    let root = TestTemporaryDirectory.url.appendingPathComponent("entry-order-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let entries = [
        wherefore(noun, "noun", glosses: nounGlosses),
        wherefore(conjunction, "conjunction", glosses: [conjunctionGloss]),
        wherefore(adverb, "adverb", glosses: [adverbGloss], senseTags: 3),
    ]
    let jsonl = root.appendingPathComponent("entries.jsonl")
    try entries.map { try JSONEncoder().encode($0) + Data([10]) }.reduce(Data(), +).write(to: jsonl)
    let pack = root.appendingPathComponent("English.neovocab")
    try VocabularyPackCompiler.compile(jsonlURL: jsonl, to: pack,
        descriptor: .init(id: "entry-order", title: "English", languages: ["en"], capabilities: [.lexicon]))
    // The dictionary's own order puts the noun first.
    let packOrder = try await VocabularyPack.open(at: pack).search(query: "wherefore", mode: .exact).map(\.id)
    #expect(packOrder == [noun, conjunction, adverb])
    return (root, pack)
}

@Test @MainActor func addWordListsTheSpellingsEntriesInReadingOrder() async throws {
    let (root, pack) = try await whereforePack()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = DictionaryLookupModel(delay: .zero)
    await model.lookup(query: "wherefore", packURL: pack)
    #expect(model.errorMessage == nil)
    #expect(model.results.map(\.id) == [adverb, noun, conjunction])
    let found = try await VocabularyPack.open(at: pack).search(query: "wherefore", mode: .exact)
    #expect(model.results.map(\.id) == DictionaryEntryRanking.ranked(found, for: "wherefore").map(\.id))
    // A prefix search, which runs only when nothing is spelled as typed, keeps the dictionary's order.
    await model.lookup(query: "wheref", packURL: pack)
    #expect(model.results.map(\.id) == [noun, conjunction, adverb])
}

@Test func addWordDefaultsToReadingsFirstMeaningAndKeepsExistingMeaning() async throws {
    let (root, pack) = try await whereforePack()
    defer { try? FileManager.default.removeItem(at: root) }
    let installed = root.appendingPathComponent("installed")
    try await InstalledVocabularyPackStore(rootURL: installed).install(from: pack)
    let choices = try await VocabularyExampleLookup().meanings(for: "wherefore", language: "en", meaningLanguage: "en", root: installed)
    #expect(choices.map(\.text) == [adverbGloss] + nounGlosses + [conjunctionGloss])
    #expect(choices.first?.examples.first?.form == "Wherefore")
    let rankedFirst = try #require(choices.first)
    let otherSense = try #require(choices.first { $0.text == conjunctionGloss })
    #expect(VocabularyExampleLookupPresentation.automaticMeaningID(in: choices) == rankedFirst.id)
    #expect(VocabularyExampleLookupPresentation.automaticMeaningID(in: choices, currentMeaning: conjunctionGloss) == otherSense.id)
    #expect(VocabularyExampleLookupPresentation.automaticMeaningID(in: choices, currentMeaning: "My own wording") == nil)
    #expect(VocabularyExampleLookupPresentation.automaticMeaningID(in: []) == nil)
}
