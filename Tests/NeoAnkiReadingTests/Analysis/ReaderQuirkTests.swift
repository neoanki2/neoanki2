import Foundation
import NeoAnkiCore
@testable import NeoAnkiReading
import NeoAnkiVocabularyKit
import Testing

// The Chrome companion's reader tests that had no Swift equivalent when its JavaScript analysis
// was removed (Extensions/Chrome/tests/reader.test.js): the Japanese learner who knows the
// commonest words, and one assertion per entry of docs/testing/dictionary-quirks.md not covered
// by another scenario. Units come from the forms recorded from the fixture packs; exact lookups
// from the compiled fixture packs.

private func knowing(_ language: String, _ words: [String]) -> ReadingKnownWords {
    var known = ReadingKnownWords(language: language)
    for word in words {
        let key = ReadingText.matchKey(word, language: language)
        known.expressions[key] = .known
        known.lemmas[key] = .known
    }
    return known
}

private func recorded(_ language: String) throws -> [String: [String]] { try ReadingCorpus.recordedForms(language) }

/// The countable units of `text`; `forms: false` analyzes it as before any pack answers.
private func units(_ text: String, _ language: String, known: ReadingKnownWords? = nil, forms: Bool = true) async throws -> [ReadingUnit] {
    let analyzer = ReadingAnalyzer(language: language, knownWords: known ?? ReadingKnownWords(language: language),
                                   resolveForms: ReadingCorpus.resolver(forms ? try recorded(language) : [:]))
    return try await analyzer.analyze([ReadingBlock(id: "b", text: text)]).blocks[0].units.filter(\.countable)
}

private func state(_ known: ReadingKnownWords, _ word: String) throws -> VocabularyReadingState {
    let key = ReadingText.matchKey(word, language: known.language)
    return known.state(of: key, forms: try recorded(known.language)[key] ?? [])
}

private func forms(_ language: String, _ word: String) throws -> [String] {
    try recorded(language)[ReadingText.matchKey(word, language: language)] ?? []
}

private let packOf = ["en": "fixture.oewn.en", "ja": "fixture.jmdict.ja-en", "uk": "fixture.kaikki.uk"]

/// An exact lookup as the panel sees it: best entry first, without entries in another alphabet.
private func exact(_ language: String, _ word: String) async throws -> [LexicalEntry] {
    let dictionary = try await LookupCorpus.dictionaries().first { $0.id == packOf[language] }!
    let found = ReadingEntryRanking.inWordsAlphabet(try await dictionary.exactEntries(for: word, language: language), for: word)
    return DictionaryEntryRanking.ranked(found, for: word, initial: false)
}

private func canonical(_ language: String, _ word: String) async throws -> [String] {
    try await exact(language, word).map(\.canonicalForm.text.value)
}

private func corpusText(_ language: String) throws -> String {
    try ReadingCorpus.texts(language).flatMap(\.blocks).joined(separator: "\n")
}

private func count(_ text: String, _ character: Character) -> Int { text.reduce(0) { $0 + ($1 == character ? 1 : 0) } }

@Test func japaneseLearnerWhoKnowsTheCommonestWordsSeesTheirKanaSpellingsAsKnown() async throws {
    // The audit's learner: 為る, 居る, 有る, 成る, 此の, 其の, 事, 無い, 来る.
    let learner = knowing("ja", ["為る", "居る", "有る", "成る", "此の", "其の", "事", "無い", "来る"])
    let targets: Set<String> = ["する", "した", "いる", "いた", "ある", "あった", "なる", "なって", "この", "その", "こと", "ない", "きた"]
    let analyzer = ReadingAnalyzer(language: "ja", knownWords: learner, resolveForms: ReadingCorpus.resolver(try recorded("ja")))
    var seen = 0, known = 0
    for text in try ReadingCorpus.texts("ja") {
        let blocks = text.blocks.enumerated().map { ReadingBlock(id: "\($0.offset)", text: $0.element) }
        for unit in try await analyzer.analyze(blocks).blocks.flatMap(\.units) where unit.countable && targets.contains(unit.key) {
            seen += 1
            if unit.state == .known { known += 1 }
        }
    }
    #expect(known == 208 && seen == 208, "\(known) of \(seen)")
}

@Test func dictionaryQuirkCatalogueStaysAsDocumented() async throws {
    // English homographs: two OEWN entries for "bank" (noun and verb); a learner's "bank" covers both.
    #expect(try await canonical("en", "bank") == ["bank", "bank"])
    #expect(try await canonical("en", "lead") == ["lead"])
    // Self-only forms: OEWN lists "days" and "taking" as entries of their own, so the pack gives
    // no base; the English rules still reach day and take.
    #expect(try forms("en", "days") == ["days"])
    #expect(try forms("en", "taking") == ["taking"])
    #expect(try state(knowing("en", ["day", "take"]), "days") == .known)
    #expect(try state(knowing("en", ["day", "take"]), "taking") == .known)
    // Capitals: "it" and "i" match acronyms and letters (IT, I = iodine); "Mr" keeps its capital.
    #expect(try forms("en", "it") == ["IT"])
    #expect(ReadingMeanings.definitions(try await exact("en", "i"), language: "en", meaningLanguage: "en").first?.meaning
        == "used of a single unit or thing; not two or more")
    #expect(try forms("en", "mr") == ["Mr"])
    #expect(try forms("en", "netherfield") == [], "Proper nouns from the novels have no entry.")
    // Hyphenated words split until the pack answers; door-nail then joins as doornail (see the
    // compound test). o'clock and contractions stay whole; roman numerals count as words.
    #expect(try await units("door-nail", "en", forms: false).map(\.text) == ["door", "nail"])
    #expect(try await units("door-nail", "en").map(\.text) == ["door-nail"])
    #expect(try await canonical("en", "o'clock") == ["o'clock"])
    #expect(try await units("CHAPTER XVII. 1843", "en", forms: false).map(\.key) == ["chapter", "xvii"])
    // British spellings are in OEWN; the texts mix straight (71) and curly (36) apostrophes.
    #expect(try await canonical("en", "favourable") == ["favourable"])
    let english = try corpusText("en")
    #expect(count(english, "'") == 71 && count(english, "’") == 36)
    #expect(ReadingText.matchKey("Scrooge’s", language: "en") == "scrooge’s", "English keys keep the curly apostrophe; the English rules fold it.")
    // Japanese: kana spellings find kanji headwords, readings return many homographs.
    #expect(try await canonical("ja", "ぴかぴか") == ["ピカピカ"])
    #expect(try await canonical("ja", "頭").count >= 5)
    #expect(try await canonical("ja", "ました") == ["真下"], "A conjugation ending matches an unrelated reading.")
    for piece in ["ありま", "云", "っ"] { #expect(try await canonical("ja", piece) == [], "\(piece)") }
    // The extractor removes ruby and editorial notes; the texts have no ゐ, ゑ, ヶ, or full-width digits,
    // so those segmenter cases are pinned on synthetic text.
    #expect(!(try corpusText("ja")).contains { "《》｜［］".contains($0) })
    #expect(try await units("ラーメンをちょっとゐる１２３ヶ月", "ja").map(\.text) == ["ラーメン", "ちょっと", "ゐる", "ヶ月"])
    // Ukrainian: case forms with one lemma (думи → дума, умру → умерти); в is its own entry and a form of у.
    #expect(try forms("uk", "думи") == ["дума"])
    #expect(try forms("uk", "умру") == ["умерти"])
    #expect(try forms("uk", "в") == ["в", "у"], "The letter В gives way to the lowercase forms.")
    #expect(try state(knowing("uk", ["у"]), "в") == .unassessed, "в has an entry of its own, so knowing у is not enough.")
    // Pronouns list their own paradigm only; його is also the genitive of воно and він.
    #expect(try forms("uk", "я") == ["я"])
    #expect(Array(try forms("uk", "його").prefix(2)) == ["його", "йога"])
    // Latin titles on Ukrainian pages have no entry; "ja" no longer reaches я.
    #expect(try await canonical("uk", "intermezzo") == [])
    #expect(try await canonical("uk", "ja") == [])
    // Older orthography: ґ (1920s), ї for і (1903), ъ (1876: кровъю); none has an entry, and they
    // resolve through the modern spelling. A modern ґ word the pack lacks stays without one.
    let ukrainian = try corpusText("uk")
    #expect(count(ukrainian, "ґ") >= 10)
    var corpusKeys = Set<String>()
    for block in try ReadingCorpus.texts("uk").flatMap(\.blocks) {
        for unit in try await units(block, "uk", forms: false) { corpusKeys.insert(unit.key) }
    }
    #expect(corpusKeys.contains("кровъю"))
    #expect(try forms("uk", "кровъю") == ["кров"])
    #expect(try await canonical("uk", "ґрунт") == [])
    // Definitions are English in this pack; лисиця also finds лис through a listed form.
    #expect(try await canonical("uk", "лисиця") == ["лисиця", "лис"])
    let fox = ReadingMeanings.definitions(try await exact("uk", "лисиця"), language: "uk", meaningLanguage: "en").map(\.meaning)
    #expect(!fox.isEmpty && fox.allSatisfy { $0.unicodeScalars.allSatisfy { (0x20 ... 0x7E).contains($0.value) } })
}
