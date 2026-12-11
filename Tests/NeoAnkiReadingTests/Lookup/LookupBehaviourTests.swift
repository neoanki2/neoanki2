import Foundation
@testable import NeoAnkiReading
import NeoAnkiVocabularyKit
import Testing

// The lookup cases of the Chrome companion's tests (tests/reader.test.js and tests/unit.test.js),
// against the corpus packs and small hand-made entries.

// MARK: Helpers

/// An entry as packs return them: canonical spelling, part of speech, usage count, and senses.
private func lexical(_ word: String, _ pos: String, usage: Int? = nil, senses: Int = 1, labels: [String] = [],
                     gloss: String? = nil, language: String = "en") -> LexicalEntry {
    var traits = [LexicalTrait(name: "partOfSpeech", value: pos)]
    if let usage { traits.append(LexicalTrait(name: "neoanki.usageCount", value: String(usage))) }
    return LexicalEntry(
        id: "\(word):\(pos):\(UUID().uuidString)", language: language,
        canonicalForm: LexicalForm(text: LocalizedText(word, language: language), grammaticalFeatures: traits),
        senses: (0 ..< senses).map { index in
            LexicalSense(id: "\(word):\(index)", definitions: [
                Definition(text: LocalizedText("\(gloss ?? "\(word) (\(pos))") \(index + 1)", language: "en")),
            ], labels: labels)
        }
    )
}

private func order(_ entries: [LexicalEntry], _ text: String, initial: Bool = false) -> [String] {
    ReadingEntryRanking.ranked(entries, for: text, initial: initial).map {
        "\($0.canonicalForm.text.value):\($0.canonicalForm.grammaticalFeatures[0].value)"
    }
}

private func head(_ entries: [LexicalEntry]?) -> [String]? {
    guard let first = entries?.first else { return nil }
    return [first.canonicalForm.text.value, first.lookupTrait("partOfSpeech") ?? ""]
}

private func canonical(_ entries: [LexicalEntry]) -> [String] { entries.map(\.canonicalForm.text.value) }

private let packOf = ["en": "fixture.oewn.en", "ja": "fixture.jmdict.ja-en", "uk": "fixture.kaikki.uk"]

/// The corpus packs, with the language's pack selected.
private struct Corpus {
    let dictionaries: [any ReadingDictionary]

    static func open() async throws -> Corpus { Corpus(dictionaries: try await LookupCorpus.dictionaries()) }

    func dictionary(_ language: String) -> any ReadingDictionary { dictionaries.first { $0.id == packOf[language] }! }
    func lookup(_ language: String) -> ReadingLookup { ReadingLookup(selected: dictionary(language), installed: dictionaries) }

    /// An exact lookup as the panel and the Card Creator see it, best entry first, without entries
    /// in another alphabet than the word.
    func exact(_ language: String, _ word: String, initial: Bool = false) async throws -> [LexicalEntry] {
        ReadingEntryRanking.ranked(try await search(language)(word), for: word, initial: initial)
    }

    func search(_ language: String) -> @Sendable (String) async throws -> [LexicalEntry] {
        let dictionary = dictionary(language)
        return { word in ReadingEntryRanking.inWordsAlphabet(try await dictionary.exactEntries(for: word, language: language), for: word) }
    }

    /// One-Click's entries for `word` from the language's pack.
    func oneClick(_ language: String, _ word: String, initial: Bool = false) async throws -> [LexicalEntry]? {
        try await ReadingLookup.oneClickEntries(word, language: language, initial: initial, search: search(language))?.entries
    }

    func panel(_ word: String, language: String = "en", initial: Bool = false) async -> ReadingLookupResult {
        await lookup(language).panel(word, language: language, meaningLanguage: "en", initial: initial)
    }

    func meanings(_ language: String, _ word: String) async throws -> [String] {
        ReadingMeanings.definitions(try await exact(language, word), language: language, meaningLanguage: "en").map(\.meaning)
    }
}

// MARK: Ranking

@Test func rankingPutsFormOfOtherCapitalsAndLettersLastThenCaseThenUsageAndSenses() {
    let come = [lexical("come", "noun", usage: 36), lexical("come", "verb", usage: 4067, senses: 6)]
    #expect(order(come, "come") == ["come:verb", "come:noun"])
    // Older packs without usage counts: the entry with more senses.
    #expect(order([lexical("see", "noun"), lexical("see", "verb", senses: 6)], "see") == ["see:verb", "see:noun"])
    // Sentence-initial capitals read as lowercase; inside a sentence and in all caps, the spelling wins.
    let he = [lexical("He", "noun", gloss: "helium"), lexical("he", "noun", labels: ["letter"])]
    #expect(order(he, "He", initial: true) == ["he:noun", "He:noun"])
    #expect(order(he, "He") == ["He:noun", "he:noun"])
    #expect(order(he, "he") == ["he:noun", "He:noun"])
    let doing = [lexical("DO", "noun"), lexical("do", "noun", usage: 22), lexical("do", "verb", usage: 13272)]
    #expect(order(doing, "Do", initial: true) == ["do:verb", "do:noun", "DO:noun"])
    #expect(order(doing, "DO") == ["DO:noun", "do:verb", "do:noun"])
    // A form of a lemma used at least five times more than the word's own entries ranks with the
    // exact spelling (fell: fall, not the animal skin); wound and ground keep their own entries.
    #expect(order([lexical("fell", "noun", usage: 6), lexical("fall", "verb", usage: 1132)], "fell") == ["fall:verb", "fell:noun"])
    let wound = [lexical("wind", "verb", usage: 133), lexical("wound", "noun", usage: 39), lexical("wound", "verb", usage: 54)]
    #expect(order(wound, "wound") == ["wound:verb", "wound:noun", "wind:verb"])
    #expect(order([lexical("grind", "verb", usage: 28), lexical("ground", "noun", usage: 881)], "ground") == ["ground:noun", "grind:verb"])
    // An own entry with no usage count yields to any counted lemma (am: be); without counts nothing changes.
    #expect(order([lexical("am", "noun"), lexical("be", "verb", usage: 147_913)], "am") == ["be:verb", "am:noun"])
    #expect(order([lexical("am", "noun"), lexical("be", "verb", senses: 12)], "am") == ["am:noun", "be:verb"])
    // A letter entry comes after a real word with the same spelling (Ukrainian й: "and", then the letter).
    let short = [lexical("й", "character", labels: ["letter", "lowercase"], language: "uk"), lexical("й", "conj", language: "uk")]
    #expect(order(short, "й") == ["й:conj", "й:character"])
    // Usage and sense counts rank English entries only; other languages keep dictionary order.
    let uk = [lexical("рука", "noun", language: "uk"), lexical("рука", "noun", senses: 5, gloss: "more", language: "uk")]
    #expect(ReadingEntryRanking.ranked(uk, for: "рука").first?.id == uk[0].id)
}

@Test func letterSensesYieldToAnyOtherMeaning() {
    let letter = lexical("a", "noun", gloss: "the 1st letter of the Roman alphabet")
    let angstrom = lexical("A", "noun", gloss: "angstrom")
    #expect(ReadingMeanings.definitions([letter, angstrom], language: "en", meaningLanguage: "en").map(\.meaning) == ["angstrom 1"])
    #expect(ReadingMeanings.definitions([letter], language: "en", meaningLanguage: "en").map(\.meaning)
        == ["the 1st letter of the Roman alphabet 1"])
}

@Test func aLemmaIsSavedOnlyWhenEveryEntryAgreesOnOneForm() {
    let form = { (value: String) in LexicalEntry(id: value, language: "uk", canonicalForm: LexicalForm(text: LocalizedText(value)), senses: []) }
    #expect(ReadingEntryRanking.lemma(of: [form("кни́жка"), form("книжка")], language: "uk") == "кни́жка")
    #expect(ReadingEntryRanking.lemma(of: [form("bank"), form("bank")], language: "en") == "bank")
    #expect(ReadingEntryRanking.lemma(of: [form("мати"), form("мама")], language: "uk") == nil)
    #expect(ReadingEntryRanking.lemma(of: [], language: "uk") == nil)
}

// MARK: Function words

@Test func functionWordsMatchTheCommittedListAndGetNoAutomaticMeaningBelowTheThreshold() async throws {
    let url = LookupCorpus.repository.appendingPathComponent("Tools/VocabularySources/data/english/function-words.json")
    struct Data: Decodable {
        struct Thresholds: Decodable { let noMeaningCoverageMax: Double }
        struct Word: Decodable { let `class`: String; let oewnCoverage: Double }
        let thresholds: Thresholds
        let words: [String: Word]
    }
    let data = try JSONDecoder().decode(Data.self, from: Foundation.Data(contentsOf: url))
    #expect(ReadingFunctionWords.noMeaningCoverage == data.thresholds.noMeaningCoverageMax)
    #expect(Set(ReadingFunctionWords.words.keys) == Set(data.words.keys))
    let conjunction = Set("if because although though whether unless whereas lest whereupon while since until before after as that"
        .split(separator: " ").map(String.init))
    for (word, value) in data.words {
        let found = try #require(ReadingFunctionWords.functionWord(word, language: "en"), "\(word)")
        #expect(found.word == word && found.coverage == value.oewnCoverage, "\(word)")
        #expect(found.automatic == (value.oewnCoverage >= ReadingFunctionWords.noMeaningCoverage), "\(word)")
        if conjunction.contains(word) { #expect(found.kind.contains("conjunction"), "\(word)") }
        else { #expect(found.kind == value.class, "\(word)") }
    }
    #expect(ReadingFunctionWords.functionWord("constructor", language: "en") == nil)
    // Case: The at the start of a sentence is the determiner; THE in capitals is not read as a word.
    #expect(ReadingFunctionWords.functionWord("The", language: "en-GB", initial: true)?.kind == "determiner")
    #expect(ReadingFunctionWords.functionWord("THE", language: "en-GB") == nil)
    #expect(ReadingFunctionWords.credit.hasPrefix("Word lists by Lingevo"))
}

@Test func oneClickTakesAFunctionWordsOwnEntriesAndCapitalizedLemmas() async throws {
    // A pack that lists the function word itself (Wiktionary: "it", pronoun) still gives its meaning.
    let pronoun = [lexical("it", "pronoun", gloss: "The thing being discussed")]
    #expect(ReadingEntryRanking.hasClosedClassEntry(pronoun))
    #expect(try await ReadingLookup.oneClickEntries("it", language: "en", spellings: { word, _ in [word] }, search: { _ in pronoun })?.entries.first?.id
        == pronoun[0].id)
    #expect(try await ReadingLookup.oneClickEntries("it", language: "en", spellings: { word, _ in [word] }, search: { _ in [lexical("IT", "noun")] }) == nil)
    #expect(try await ReadingLookup.oneClickEntries("will", language: "en", spellings: { word, _ in [word] }, search: { _ in [lexical("will", "noun")] })
        == nil)
    // A sentence-initial capitalized word whose entries share its spelling keeps them (January),
    // unless a base form has lowercase entries; It, with only IT, gets none.
    let january = [lexical("January", "noun", gloss: "the first month")]
    let english = [lexical("English", "noun"), lexical("English", "adjective")]
    let only = { (entries: [LexicalEntry]) in { @Sendable (spelling: String) async throws -> [LexicalEntry] in
        spelling == "January" || spelling == "English" ? entries : []
    } }
    #expect(try await ReadingLookup.oneClickEntries("January", language: "en", initial: true, spellings: { word, _ in [word] },
                                                    search: only(january))?.entries.first?.id == january[0].id)
    #expect(try await ReadingLookup.oneClickEntries("English", language: "en", initial: true, spellings: { word, _ in [word] },
                                                    search: only(english))?.entries.count == 2)
    #expect(try await ReadingLookup.oneClickEntries("It", language: "en", initial: true, spellings: { word, _ in [word] },
                                                    search: { _ in [lexical("IT", "noun")] }) == nil)
    // A capitalized plural's base is its capitalized lemma: Americans → American, Sundays → Sunday,
    // inside a sentence and at its start; a lowercase americans has no entry of its own.
    let american = [lexical("American", "noun", gloss: "a native of the United States")]
    let bases = { (word: String, _: String) in word.hasSuffix("s") ? [word, String(word.dropLast()).lowercased()] : [word] }
    let pack = { (entries: [LexicalEntry], lemma: String) in { @Sendable (spelling: String) async throws -> [LexicalEntry] in
        spelling.lowercased() == lemma ? entries : []
    } }
    #expect(ReadingEntryRanking.writtenLike("american", word: "Americans") == "American")
    #expect(ReadingEntryRanking.writtenLike("american", word: "americans") == "american")
    #expect(!ReadingEntryRanking.onlyOtherCapitalization(american, for: ReadingEntryRanking.writtenLike("american", word: "Americans")))
    for initial in [false, true] {
        #expect(try await ReadingLookup.oneClickEntries("Americans", language: "en", initial: initial, spellings: bases,
                                                        search: pack(american, "american"))?.entries.first?.id == american[0].id)
    }
    #expect(try await ReadingLookup.oneClickEntries("americans", language: "en", spellings: bases, search: pack(american, "american")) == nil)
    let sunday = [lexical("Sunday", "noun")]
    #expect(try await ReadingLookup.oneClickEntries("Sundays", language: "en", spellings: bases, search: pack(sunday, "sunday"))?
        .entries.first?.id == sunday[0].id)
}

// MARK: English, through the corpus pack

@Test func englishMeaningsComeFromTheBestEntryAndRegularFormsFindTheirBase() async throws {
    let corpus = try await Corpus.open()
    // "said": say and the adjective; say is used far more, so its meaning comes first. No lemma is saved.
    let said = try await corpus.exact("en", "said")
    #expect(canonical(said) == ["say", "said"])
    #expect(ReadingMeanings.definitions(said, language: "en", meaningLanguage: "en").contains { $0.meaning == "express in words" })
    #expect(ReadingEntryRanking.lemma(of: said, language: "en") == nil)
    #expect(ReadingEntryRanking.lemma(of: try await corpus.exact("en", "was"), language: "en") == "be")
    // Lowercase entries rank before acronyms and other capitalizations; be, used far more than the
    // nouns spelled am, comes first.
    #expect(canonical(try await corpus.exact("en", "am")) == ["be", "am", "am", "AM", "AM", "Am"])
    // OEWN has no "animals"; the Card Creator and the panel look up "animal" instead.
    #expect(try await corpus.exact("en", "animals").isEmpty)
    #expect(ReadingLookup.spellings("Animals", language: "en") == ["Animals", "animal"])
    #expect(!ReadingMeanings.oneClickMeaning(try await corpus.exact("en", "animal").first).isEmpty)
    #expect(Array(ReadingLookup.spellings("pictures", language: "en-GB").prefix(2)) == ["pictures", "picture"])
    #expect(ReadingLookup.spellings("don't", language: "en") == ["don't"], "Contractions keep their spelling.")
    #expect(ReadingLookup.spellings("лисі", language: "uk") == ["лисі"], "Other languages rely on dictionary forms.")
    #expect(ReadingLookup.spellings("  ", language: "en").isEmpty)
    // British spellings: "colour" is in OEWN; "shew" is not in the corpus extract.
    #expect(!(try await corpus.exact("en", "colour")).isEmpty)
    #expect(try await corpus.exact("en", "shew").isEmpty)
    #expect(try await corpus.panel("animals").meanings.first?.meaning == corpus.meanings("en", "animal").first)
}

@Test func englishHomographsRankByUseAndVerbsComeFirst() async throws {
    let corpus = try await Corpus.open()
    // OEWN lists nouns before verbs; usage counts put the common verb first (come: 4,067 uses as a
    // verb, 36 as the noun).
    for word in ["come", "see", "have", "do"] { #expect(head(try await corpus.exact("en", word)) == [word, "verb"], "\(word)") }
    #expect(try await corpus.meanings("en", "come").first
        == "move toward, travel toward something or somebody or approach something or somebody")
    // A form of a lemma used far more than the word's own entries comes first: am is be.
    #expect(try await corpus.meanings("en", "am").first?.hasPrefix("have the quality of being") == true)
    for (word, lemma) in [("am", "be"), ("are", "be"), ("fell", "fall"), ("felt", "feel"), ("said", "say"), ("found", "find"),
                          ("saw", "see"), ("spoke", "speak"), ("thought", "think")] {
        #expect(head(try await corpus.exact("en", word)) == [lemma, "verb"], "\(word)")
        #expect(head(try await corpus.oneClick("en", word)) == [lemma, "verb"], "\(word)")
    }
    // lay keeps its own verb (342 uses; lie 554).
    #expect(head(try await corpus.exact("en", "lay")) == ["lay", "verb"])
    // Without usage counts (another pack) the own entry stays first.
    let unranked = try await corpus.dictionary("en").exactEntries(for: "am", language: "en").map { entry in
        var copy = entry
        copy.canonicalForm.grammaticalFeatures.removeAll { $0.name.hasPrefix("neoanki.") }
        return copy
    }
    #expect(head(ReadingEntryRanking.ranked(unranked, for: "am"))?.first == "am")
    // The panel, like One-Click, starts am with be, offered automatically and without a note.
    let am = await corpus.panel("am")
    #expect(am.meanings.first?.meaning.hasPrefix("have the quality of being") == true)
    #expect(am.automatic && am.note == nil)
    // died is die, women is woman, through the English rules.
    #expect(head(try await corpus.oneClick("en", "died")) == ["die", "verb"])
}

@Test func englishCapitalsFollowTheirPositionInTheSentence() async throws {
    let corpus = try await Corpus.open()
    // A capitalized word that starts a sentence reads as the lowercase word: Do is the verb, not the
    // degree DO; In is not indium, He is not helium. Inside a sentence, He keeps its spelling.
    let entries = { (word: String) in try await corpus.dictionary("en").exactEntries(for: word, language: "en") }
    #expect(head(ReadingEntryRanking.ranked(try await entries("do"), for: "Do", initial: true)) == ["do", "verb"])
    #expect(head(ReadingEntryRanking.ranked(try await entries("in"), for: "In", initial: true))?.first == "in")
    #expect(head(ReadingEntryRanking.ranked(try await entries("he"), for: "He", initial: true))?.first == "he")
    #expect(head(ReadingEntryRanking.ranked(try await entries("he"), for: "He"))?.first == "He")
    // A lowercase word found only in capitals has no entry of its own: "it" (only the acronym IT)
    // gets no One-Click meaning; "windows" (only the trademark) takes the meaning of window.
    #expect(ReadingEntryRanking.onlyOtherCapitalization(try await corpus.exact("en", "it"), for: "it"))
    #expect(try await corpus.oneClick("en", "it") == nil)
    #expect(!ReadingEntryRanking.onlyOtherCapitalization(try await corpus.exact("en", "it"), for: "IT"), "All caps is its own spelling.")
    #expect(head(try await corpus.oneClick("en", "windows")) == ["window", "noun"])
    #expect(head(try await corpus.oneClick("en", "Windows", initial: true)) == ["window", "noun"])
    // A sentence-initial capitalized word whose entries all share its spelling has its own meaning.
    for word in ["Mr", "Mrs", "Christmas"] {
        let value = await corpus.panel(word, initial: true)
        #expect(!value.meanings.isEmpty && value.automatic && value.note == nil, "\(word)")
        #expect(head(try await corpus.oneClick("en", word, initial: true))?.first == word, "\(word)")
    }
    for word in ["It", "In", "A", "May"] {
        #expect(!(await corpus.panel(word, initial: true)).automatic, "\(word)")
        #expect(try await corpus.oneClick("en", word, initial: true) == nil, "\(word)")
    }
    // Quoted speech starts a sentence; a quoted word inside one does not.
    #expect(ReadingLookup.startsSentence(before: "He said, “"))
    #expect(!ReadingLookup.startsSentence(before: "It was in “"))
    #expect(ReadingLookup.startsSentence(before: ""))
    #expect(ReadingLookup.startsSentence(before: "  (“"))
    #expect(!ReadingLookup.startsSentence(before: "The "))
    #expect(ReadingLookupContext(before: "He said, ‘").startsSentence)
    #expect(!ReadingLookupContext().startsSentence)
    #expect(!ReadingLookupContext(before: "", initial: false).startsSentence)
}

@Test func englishFunctionWordsGetANoteAndNoAutomaticMeaning() async throws {
    let corpus = try await Corpus.open()
    for word in ["a", "he", "will"] {
        let value = try #require(ReadingFunctionWords.functionWord(word, language: "en"))
        #expect(!value.automatic, "\(word)")
        let note = ReadingFunctionWords.note(for: value, listed: !(try await corpus.exact("en", word)).isEmpty)
        #expect(["determiner", "pronoun", "modal verb"].contains { note.hasPrefix("Function word (\($0)). ") }, "\(note)")
        #expect(try await corpus.oneClick("en", word) == nil, "\(word)")
    }
    #expect(ReadingFunctionWords.note(for: try #require(ReadingFunctionWords.functionWord("the", language: "en")), listed: false)
        == "Function word (determiner). The dictionary has no entry for it. You can enter a meaning in the card set.")
    #expect(ReadingFunctionWords.functionWord("like", language: "en")?.automatic == true)
    #expect(ReadingFunctionWords.functionWord("come", language: "en") == nil)
    #expect(ReadingFunctionWords.functionWord("it", language: "uk") == nil)
    // Function words follow case: IT is information technology and May inside a sentence the month.
    for word in ["IT", "May", "US"] { #expect(ReadingFunctionWords.functionWord(word, language: "en") == nil, "\(word)") }
    let entriesFor = { (word: String) in
        ReadingEntryRanking.ranked(try await corpus.dictionary("en").exactEntries(for: word.lowercased(), language: "en"), for: word)
    }
    #expect(ReadingMeanings.definitions(try await entriesFor("IT"), language: "en", meaningLanguage: "en").first?.meaning
        .contains("information") == true)
    #expect(head(try await corpus.oneClick("en", "IT")) == ["IT", "noun"])
    #expect(ReadingMeanings.definitions(try await entriesFor("May"), language: "en", meaningLanguage: "en").first?.meaning
        == "the month following April and preceding June")
    #expect(head(try await corpus.oneClick("en", "May")) == ["May", "noun"])
    for (word, initial) in [("it", false), ("It", true), ("May", true), ("I", false), ("I", true)] {
        #expect(ReadingFunctionWords.functionWord(word, language: "en", initial: initial)?.automatic == false, "\(word)")
        #expect(try await corpus.oneClick("en", word, initial: initial) == nil, "\(word)")
    }
    // Capitalized inside a sentence, a word the dictionary has no entry spelled so is still one (My).
    #expect(ReadingFunctionWords.functionWord("My", language: "en", ownSpelling: false)?.kind == "determiner")
    #expect(ReadingFunctionWords.functionWord("My", language: "en") == nil)
    // cannot is looked up as can, the modal verb, so the noun "can" is not offered.
    #expect(try await corpus.oneClick("en", "cannot") == nil)
    let cannot = await corpus.panel("cannot")
    #expect(!cannot.automatic)
    #expect(cannot.note == "Function word (modal verb). The dictionary's entries for “can” cover little of its use.")
    #expect(ReadingFunctionWords.functionWord(of: "cannot", spelling: "can", language: "en")?.word == "can")
    #expect(await corpus.panel("IT").note == nil)
    #expect(await corpus.panel("May").automatic)
    for (word, initial) in [("it", false), ("It", true), ("May", true), ("I", false)] {
        let value = await corpus.panel(word, initial: initial)
        #expect(!value.automatic, "\(word)")
        #expect(["pronoun", "modal verb"].contains { value.note?.hasPrefix("Function word (\($0)). ") == true }, "\(word)")
    }
    #expect(await corpus.panel("US").note == nil)
    // Only cannot and contractions are checked through their base: cans are containers.
    let cans = await corpus.panel("cans")
    #expect(cans.meanings.first?.meaning.hasPrefix("airtight sealed metal container") == true)
    #expect(cans.note == nil)
    #expect(head(try await corpus.oneClick("en", "cans")) == ["can", "noun"])
    #expect(await corpus.panel("likes").note == nil)
    #expect(try await corpus.oneClick("en", "likes")?.isEmpty == false)
    // Where the dictionary covers enough of a function word's use (as, up, like), its meaning is shown.
    for word in ["as", "up", "like"] {
        #expect(!(try await corpus.meanings("en", word)).isEmpty, "\(word)")
        let value = try #require(ReadingFunctionWords.functionWord(word, language: "en"))
        #expect(ReadingFunctionWords.note(for: value, listed: true)
            == "Function word (\(value.kind)). The dictionary's meanings cover only some of its uses.")
    }
    for word in ["if", "because", "although", "whether", "unless", "while"] {
        #expect(ReadingFunctionWords.functionWord(word, language: "en")?.kind.contains("conjunction") == true, "\(word)")
    }
    #expect(ReadingFunctionWords.functionWord("that", language: "en")?.kind == "determiner, pronoun, or conjunction")
    // Letter senses ("the 1st letter of the Roman alphabet") yield to any other meaning.
    #expect(!(try await corpus.meanings("en", "a")).contains { $0.contains("letter of the") })
    #expect(!(try await corpus.meanings("en", "he")).contains { $0.contains("letter of the") })
}

@Test func englishHyphenatedCompoundsFindTheirDictionarySpelling() async throws {
    let corpus = try await Corpus.open()
    #expect(ReadingLookup.spellings("to-morrow", language: "en") == ["to-morrow", "to morrow", "tomorrow"])
    #expect(head(try await corpus.oneClick("en", "to-morrow")) == ["tomorrow", "noun"])
    #expect(head(try await corpus.oneClick("en", "door-nail")) == ["doornail", "noun"])
    #expect(try await corpus.oneClick("en", "whisk-tailed") == nil)
    #expect(try await corpus.panel("to-morrow").meanings.first?.meaning == corpus.meanings("en", "tomorrow").first)
}

// MARK: Japanese and Ukrainian

@Test func japaneseMeaningsComeFromJMdictAndConjugationsFromTheirDictionaryForm() async throws {
    let corpus = try await Corpus.open()
    #expect(ReadingMeanings.oneClickMeaning(try await corpus.exact("ja", "親譲り").first)
        == "inheritance from a parent (property, trait, physique, etc.)")
    #expect(try await corpus.meanings("ja", "あたま").first?.hasPrefix("head") == true)
    #expect(try await corpus.exact("ja", "下人").count == 1, "The compound is in JMdict even though the segmenter splits it.")
    #expect(try await corpus.exact("ja", "ない").contains { $0.canonicalForm.text.value == "地震" })
    #expect(ReadingEntryRanking.lemma(of: try await corpus.exact("ja", "ある"), language: "ja") == nil, "Two dictionary forms.")
    // A conjugation has no entry of its own; the panel looks up its dictionary form instead.
    #expect(try await corpus.exact("ja", "飛び降りて").isEmpty)
    #expect(try await corpus.exact("ja", "云った").isEmpty)
    let said = await corpus.panel("云った", language: "ja")
    #expect(said.lemma == "云う")
    #expect(said.meanings.first?.meaning == "to say, to utter, to declare")
    #expect(try await corpus.exact("ja", "といふ").isEmpty)
}

@Test func ukrainianLookupsFindStressedAndApostropheSpellingsInTheWordsAlphabet() async throws {
    let corpus = try await Corpus.open()
    for spelling in ["м'яса", "м’яса", "мʼяса"] { #expect(canonical(try await corpus.exact("uk", spelling)) == ["м'ясо"], "\(spelling)") }
    #expect(canonical(try await corpus.exact("uk", "кни́жка")) == ["книжка"])
    #expect(canonical(try await corpus.exact("uk", "псами")) == ["пес"])
    // Latin words on a Ukrainian page are not Ukrainian words: no я for ja.
    for word in ["i", "ja"] { #expect(try await corpus.exact("uk", word).isEmpty, "\(word)") }
    #expect(!(try await corpus.dictionary("uk").exactEntries(for: "ja", language: "uk")).isEmpty, "The general search still lists я.")
    #expect(try await corpus.meanings("uk", "ja").isEmpty)
    #expect(await corpus.panel("ja", language: "uk").meanings.isEmpty)
    // Older spellings resolve through their modern spelling.
    #expect(canonical(try await corpus.exact("uk", "осїннї")) == ["осінній"])
    #expect(canonical(try await corpus.exact("uk", "кровъю")) == ["кров"])
    // The alphabet filter keeps entries without letters and words in other scripts.
    let latin = lexical("ja", "noun", language: "uk"), cyrillic = lexical("я", "pron", language: "uk"), digits = lexical("12", "num")
    #expect(ReadingEntryRanking.inWordsAlphabet([latin, cyrillic, digits], for: "ja").map(\.id) == [latin.id, digits.id])
    #expect(ReadingEntryRanking.inWordsAlphabet([latin, cyrillic], for: "я").map(\.id) == [cyrillic.id])
    #expect(ReadingEntryRanking.inWordsAlphabet([latin, cyrillic], for: "12").count == 2)
    #expect(ReadingEntryRanking.inWordsAlphabet([latin, cyrillic], for: "犬").count == 2)
}

@Test func ukrainianMeaningsPreferRealGlossesOverFormOfNotes() async throws {
    let corpus = try await Corpus.open()
    let meat = try await corpus.exact("uk", "м’яса")
    #expect(ReadingMeanings.oneClickMeaning(meat.first) == "meat; flesh (especially muscle); cannon fodder")
    #expect(ReadingMeanings.definitions(meat, language: "uk", meaningLanguage: "en").map(\.meaning)
        == ["meat", "flesh (especially muscle)", "cannon fodder"])
    #expect(try await corpus.meanings("uk", "лиса") == ["fox", "bald, bald-headed, hairless"])
    // A form-of note is still shown when the dictionary has nothing else.
    let onlyForm = LexicalEntry(id: "лиса", language: "uk", canonicalForm: LexicalForm(text: LocalizedText("лиса")), senses: [
        LexicalSense(id: "1", definitions: [Definition(text: LocalizedText("genitive singular of лис (lys)", language: "en"))],
                     labels: ["form-of"]),
    ])
    #expect(ReadingMeanings.definitions([onlyForm], language: "uk", meaningLanguage: "en").map(\.meaning)
        == ["genitive singular of лис (lys)"])
    #expect(try await corpus.meanings("uk", "мене").first == "I (first-person singular subject pronoun)")
    #expect(ReadingMeanings.oneClickMeaning(try await corpus.oneClick("uk", "м'яса")?.first)
        == "meat; flesh (especially muscle); cannon fodder")
}

@Test func ukrainianGrammarFragmentsAreNotMeanings() {
    for header in ["а, е.", "а́, е́.", "а. е.", "я, є.", "-о́ва, -о́ве:", "и, ж.", "ч. і ж.", ").", "па́ра² 1)."] {
        #expect(!ReadingEntryRanking.isUkrainianDefinition(header), "\(header)")
    }
    for gloss in ["Сажа.", "Так.", "Який коптить.", "ж., розм. Молода людина.", "Див. застрява́ти."] {
        #expect(ReadingEntryRanking.isUkrainianDefinition(gloss), "\(gloss)")
    }
}

// MARK: Dictionaries, fallbacks, and card text

/// A dictionary of hand-made entries, found by their spellings as written.
private struct ListDictionary: ReadingDictionary {
    let id: String
    let languages: [String]
    var capabilities: Set<VocabularyCapability> = [.lexicon]
    var entries: [LexicalEntry] = []
    var forms: [String: [String]] = [:]
    var fails = false

    func exactEntries(for query: String, language: String?) async throws -> [LexicalEntry] {
        if fails { throw CocoaError(.fileReadUnknown) }
        let key = VocabularyMatchKey.make(query, language: language ?? "")
        return entries.filter { entry in
            ([entry.canonicalForm] + entry.forms).contains { VocabularyMatchKey.make($0.text.value, language: entry.language) == key }
        }
    }

    func dictionaryForms(of words: [String], language: String) async throws -> [String: [String]] {
        if fails { throw CocoaError(.fileReadUnknown) }
        return forms.filter { words.contains($0.key) }
    }
}

private func ukrainian(_ word: String, _ gloss: String, forms: [String] = [], example: UsageExample? = nil) -> LexicalEntry {
    LexicalEntry(id: word, language: "uk", canonicalForm: LexicalForm(text: LocalizedText(word, language: "uk")),
                 forms: forms.map { LexicalForm(text: LocalizedText($0, language: "uk"), kind: "inflected") },
                 senses: [LexicalSense(id: "\(word):1", definitions: [Definition(text: LocalizedText(gloss, language: "uk"))],
                                       examples: example.map { [$0] } ?? [])])
}

@Test func ukrainianCrossReferencesAreFollowedOnceKeepingTheExample() async throws {
    let example = UsageExample(text: LocalizedText("Поруччя блищало на сонці.", language: "uk"), target: ExampleTarget(exactText: "Поруччя"),
                               provenance: Provenance(sourceID: "fixture-sum11", sourceName: "СУМ-11", attribution: "(Тестовий автор, 12)"))
    let dictionary = ListDictionary(id: "sum", languages: ["uk"], entries: [
        ukrainian("поруччя", "Те саме, що по́ручні.", forms: ["поруччям"], example: example),
        ukrainian("поручні", "Невисока огорожа, за яку можна триматися."),
        ukrainian("кіптявий", "а, е."),
    ])
    let lookup = ReadingLookup(selected: dictionary, installed: [dictionary])
    let railing = await lookup.panel("поруччям", language: "uk", meaningLanguage: "uk")
    #expect(railing.meanings.map(\.meaning) == ["по́ручні — Невисока огорожа, за яку можна триматися."])
    #expect(railing.meanings.first?.examples == [ReadingExample(sentence: "Поруччя блищало на сонці.", form: "Поруччя",
                                                                source: "СУМ-11 · (Тестовий автор, 12)")])
    #expect(railing.lemma == "поруччя")
    // A grammar fragment is no meaning at all.
    #expect(await lookup.panel("кіптявий", language: "uk", meaningLanguage: "uk").meanings.isEmpty)
}

@Test func thePanelFallsBackToOtherDictionariesAndDictionaryForms() async throws {
    let english = ListDictionary(id: "en", languages: ["en"], entries: [lexical("bank", "noun")])
    let fable = ListDictionary(id: "uk.small", languages: ["uk"], capabilities: [.lexicon, .morphology],
                               entries: [ukrainian("ліс", "forest")], forms: ["лісу": ["ліс"]])
    let broken = ListDictionary(id: "uk.broken", languages: ["uk"], capabilities: [.morphology], fails: true)
    // The selected pack is for another language: the panel finds the word in the Ukrainian pack,
    // through its dictionary forms; One-Click uses the selected pack alone.
    let lookup = ReadingLookup(selected: english, installed: [english, broken, fable])
    let forest = await lookup.lookUp(ReadingLookupRequest(text: "лісу", language: "uk", meaningLanguage: "uk"))
    #expect(forest.meanings.map(\.meaning) == ["forest"])
    #expect(forest.lemma == "ліс")
    #expect(forest.oneClick == nil && forest.oneClickMeaning == nil)
    // Without a selected pack there is nothing.
    #expect(await ReadingLookup(selected: nil, installed: [fable]).lookUp(ReadingLookupRequest(text: "ліс", language: "uk", meaningLanguage: "en"))
        == ReadingLookupResult())
    // One-Click: phrases of more than four words, and a failing pack, give nothing.
    let bank = ReadingLookup(selected: english, installed: [english])
    #expect(await bank.oneClick("bank", language: "en")?.meaning == "bank (noun) 1")
    #expect(await bank.oneClick("the bank of the river here", language: "en") == nil)
    #expect(await ReadingLookup(selected: broken, installed: [broken]).oneClick("ліс", language: "uk") == nil)
}

@Test func formsComeFromThePacksForThePageLanguage() {
    let packs: [any ReadingDictionary] = [
        ListDictionary(id: "sum.uk", languages: ["uk"], capabilities: [.lexicon, .morphology]),
        ListDictionary(id: "oewn.en.2025", languages: ["en"], capabilities: [.lexicon, .pronunciation, .morphology, .corpus]),
        ListDictionary(id: "glossary.en", languages: ["en-GB"], capabilities: [.lexicon]),
        ListDictionary(id: "wiktionary.en", languages: ["en", "es"], capabilities: [.morphology]),
    ]
    let ids = { (selected: String, language: String, limit: Int) in
        ReadingLookup(selected: packs.first { $0.id == selected }, installed: packs).formsDictionaries(language: language, limit: limit).map(\.id)
    }
    #expect(ids("sum.uk", "en", 3) == ["oewn.en.2025", "wiktionary.en"], "A selected pack for another language is skipped")
    #expect(ids("sum.uk", "uk", 3) == ["sum.uk"], "A selected pack with morphology is enough")
    #expect(ids("glossary.en", "en_US", 3) == ["glossary.en", "oewn.en.2025", "wiktionary.en"])
    #expect(ids("", "es", 3) == ["wiktionary.en"])
    #expect(ids("sum.uk", "fr", 3) == [])
    #expect(ids("glossary.en", "en", 2) == ["glossary.en", "oewn.en.2025"])
    #expect(ReadingLookup(selected: nil, installed: []).formsDictionaries(language: "uk").isEmpty)
}

@Test func cardTextRendersEachSpellingPronunciationAndDefinitionOnce() {
    let entry = LexicalEntry(
        id: "hedgehog", language: "uk", canonicalForm: LexicalForm(text: LocalizedText("їжак 🦔")),
        forms: [LexicalForm(text: LocalizedText("їжак 🦔")), LexicalForm(text: LocalizedText("hedgehogs"))],
        pronunciations: [Pronunciation(scheme: "ipa", representations: [.text(LocalizedText("ˈhɛdʒhɒɡ")),
                                                                         .audio(AudioReference(path: "ignored.mp3"))])],
        senses: [LexicalSense(id: "1", definitions: [Definition(text: LocalizedText("A hedgehog.")), Definition(text: LocalizedText("A hedgehog."))])]
    )
    #expect(ReadingMeanings.renderedText(entry) == "їжак 🦔\nhedgehogs\n\nˈhɛdʒhɒɡ\n\nA hedgehog.")
    // Autofill replaces an empty back or its own last suggestion, never a learner's edit.
    #expect(ReadingMeanings.autofilled(back: "", lastAutomatic: nil, value: "suggestion") == "suggestion")
    #expect(ReadingMeanings.autofilled(back: "suggestion", lastAutomatic: "suggestion", value: "new") == "new")
    #expect(ReadingMeanings.autofilled(back: "my translation", lastAutomatic: "new", value: "late") == nil)
    #expect(ReadingMeanings.oneClickMeaning(nil) == "")
}

/// creator.test.js "dictionary meanings use up to three distinct definitions" (creator-model.js
/// `meaningFromEntry`, now the app's One-Click meaning).
@Test func oneClickMeaningUsesUpToThreeDistinctDefinitions() {
    let entry = LexicalEntry(
        id: "luz", language: "es", canonicalForm: LexicalForm(text: LocalizedText("luz")),
        senses: [
            LexicalSense(id: "1", definitions: [Definition(text: LocalizedText("light")), Definition(text: LocalizedText("lamp"))]),
            LexicalSense(id: "2", definitions: [Definition(text: LocalizedText(" light ")), Definition(text: LocalizedText("brightness")),
                                                Definition(text: LocalizedText("day"))]),
        ]
    )
    #expect(ReadingMeanings.oneClickMeaning(entry) == "light; lamp; brightness")
}

@Test func lookupResultsEncodeForTheLocalAPI() throws {
    let result = ReadingLookupResult(lemma: "be", meanings: [ReadingMeaning(meaning: "exist", language: "en")], note: nil,
                                     automatic: true, oneClick: ReadingOneClick(spelling: "am", entryIDs: ["be:1"], meaning: "exist"))
    let data = try JSONEncoder().encode(result)
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["oneClickMeaning"] as? String == "exist")
    #expect(object["note"] == nil)
    #expect(try JSONDecoder().decode(ReadingLookupResult.self, from: data) == result)
    let request = ReadingLookupRequest(text: "He", language: "en", meaningLanguage: "en", context: ReadingLookupContext(before: "“"))
    #expect(try JSONDecoder().decode(ReadingLookupRequest.self, from: JSONEncoder().encode(request)) == request)
}
