import Foundation
import NeoAnkiCore
@testable import NeoAnkiReading
import Testing

// The analysis rules of the Chrome companion's unit tests (Extensions/Chrome/tests/unit.test.js):
// match keys, states, English inflections, pack choice, countable words, Japanese joining,
// coverage, panel status, lemmas, and placement.

private func known(_ language: String, expressions: [String: VocabularyReadingState] = [:],
                   lemmas: [String: VocabularyReadingState] = [:]) -> ReadingKnownWords {
    ReadingKnownWords(language: language, expressions: expressions, lemmas: lemmas)
}

@Test func matchKeysMirrorNeoAnkiCoreForEverySharedVector() throws {
    let url = ReadingCorpus.root.appendingPathComponent("NeoAnkiCore/Tests/Fixtures/vocabulary-match-keys.json")
    let fixture = try ReadingCorpus.json(url) as! [String: Any]
    let vectors = fixture["vectors"] as! [[String: String]]
    #expect(vectors.count > 10)
    for vector in vectors {
        #expect(ReadingText.matchKey(vector["input"]!, language: vector["language"]!) == vector["key"]!, "\(vector)")
    }
    #expect(ReadingText.matchKey("a\u{a0}b\u{3000}c", language: "en") == "a b c")
    #expect(ReadingText.matchKey("ΟΔΟΣ", language: "el") == ReadingText.matchKey("οδος", language: "el"))
    #expect(ReadingText.matchKey("Σοφός", language: "el") == "σοφόσ")
}

@Test func snapshotStatesMirrorVocabularySnapshot() {
    let snapshot = known("uk", expressions: ["книжки": .known, "київ": .known, "мати": .learning, "мама": .unfamiliar, "нато": .ignored, "знову": .unassessed],
                         lemmas: ["книжка": .known, "мати": .learning, "нато": .ignored, "бути": .known])
    #expect(snapshot.state(of: "Ки́їв") == .known, "The spelling itself wins, after stress marks are removed")
    #expect(snapshot.state(of: "книжку", forms: ["кни́жка"]) == .known)
    #expect(snapshot.state(of: "книжкою") == .unassessed, "Without dictionary forms only spellings match")
    #expect(snapshot.state(of: "мамі", forms: ["мати", "мама"]) == .learning)
    #expect(snapshot.state(of: "буде", forms: ["бути", "будувати"]) == .unassessed, "Every form must be known or ignored")
    #expect(snapshot.state(of: "нату", forms: ["нато"]) == .ignored)
    #expect(snapshot.state(of: "нату", forms: ["нато", "бути"]) == .known)
    #expect(snapshot.state(of: "знову", forms: ["бути"]) == .unassessed, "A listed spelling is never overridden by its forms")
    #expect(known("en").state(of: "constructor") == .unassessed)
    #expect(known("en").state(of: "word", forms: ["toString"]) == .unassessed)
}

/// A Known Words row as the library reports it: mined cards (`cards`), reviewed ones (`reviewed`).
private func row(_ language: String, _ expression: String, lemma: String? = nil, judgment: VocabularyJudgment? = nil,
                 cards: Bool = false, reviewed: Bool = false) -> VocabularyStatus {
    VocabularyStatus(term: VocabularyTerm(language: language, expression: expression, lemma: lemma), judgment: judgment,
                     hasCards: cards || reviewed, hasReviewedCards: reviewed,
                     judgedAt: judgment == nil ? nil : Date(timeIntervalSince1970: 1_800_000_000))
}

private func words(_ language: String, _ rows: [VocabularyStatus]) -> ReadingKnownWords {
    ReadingKnownWords(VocabularySnapshot(language: language, statuses: rows))
}

/// Reading Mode styles words with cards apart from new ones. Whether a word has cards follows the
/// rules of its state: its own spelling first, then the dictionary forms that decide it.
@Test func wordsHaveCardsByTheRulesOfTheirState() {
    let uk = words("uk", [
        row("uk", "кіт", judgment: .unfamiliar),
        row("uk", "пес", cards: true),
        row("uk", "книжка", reviewed: true),
        row("uk", "мова", judgment: .known, cards: true),
        row("uk", "слово", judgment: .unfamiliar, reviewed: true),
        row("uk", "мати", reviewed: true),
        row("uk", "вода", cards: true),
    ])
    #expect(uk.status(of: "кіт") == ReadingWordStatus(state: .unfamiliar, cards: false), "Marked not known, without cards")
    #expect(uk.status(of: "Пес") == ReadingWordStatus(state: .unfamiliar, cards: true), "Mined, not yet reviewed")
    #expect(uk.status(of: "книжка") == ReadingWordStatus(state: .learning, cards: true), "Reviewed")
    #expect(uk.status(of: "слово") == ReadingWordStatus(state: .learning, cards: true), "Marked not known after reviews")
    #expect(uk.status(of: "мова") == ReadingWordStatus(state: .known, cards: true), "Known stays known with cards")
    #expect(uk.status(of: "матері", forms: ["мати"]) == ReadingWordStatus(state: .learning, cards: true), "Through its dictionary form")
    #expect(uk.status(of: "воду", forms: ["вода"]) == ReadingWordStatus(state: .unassessed, cards: true),
            "A dictionary form not yet reviewed does not decide an inflected word's state, but gives it cards")
    #expect(uk.status(of: "кота", forms: ["кіт"]) == ReadingWordStatus(state: .unassessed, cards: false))
    #expect(uk.status(of: "дім") == ReadingWordStatus(state: .unassessed, cards: false))
    #expect(uk.state(of: "матері", forms: ["мати"]) == .learning)

    let en = words("en", [
        row("en", "mile", reviewed: true), row("en", "box", judgment: .known, cards: true),
        row("en", "glass", cards: true), row("en", "cat", judgment: .unfamiliar),
    ])
    #expect(en.status(of: "miles") == ReadingWordStatus(state: .learning, cards: true), "A regular inflection")
    #expect(en.status(of: "boxes") == ReadingWordStatus(state: .known, cards: true))
    #expect(en.status(of: "glasses") == ReadingWordStatus(state: .unassessed, cards: true), "Its base has cards")
    #expect(en.status(of: "cats") == ReadingWordStatus(state: .unassessed, cards: false))

    // Japanese: the first of the ranked forms decides, its cards included.
    let ja = words("ja", [row("ja", "有る", judgment: .known), row("ja", "在る", reviewed: true)])
    #expect(ja.status(of: "あっ", forms: ["有る", "在る"]) == ReadingWordStatus(state: .known, cards: false))
    #expect(ja.status(of: "あっ", forms: ["在る", "有る"]) == ReadingWordStatus(state: .learning, cards: true))

    // A learning word always has cards, even from Known Words without them.
    #expect(known("uk", expressions: ["мати": .learning]).status(of: "мати").cards)
}

/// A spelling unfamiliar only because it has cards not yet reviewed (spoke, mined as the noun) reads
/// as its known or learning dictionary form (speak); a not-known judgment still decides. A word
/// whose dictionary form has cards (ran, with cards for run) has cards too, and stays unassessed.
@Test func aSpellingWithOnlyUnreviewedCardsReadsAsItsKnownDictionaryForm() {
    let spokeNoun = row("en", "spoke", cards: true)
    let spoke = VocabularyStatus(term: VocabularyTerm(language: "en", expression: "spoke", sense: "a bar of a wheel"), hasCards: true)
    let speak = row("en", "speak", judgment: .known)
    let forms = ["spoke", "speak"]
    #expect(words("en", [spoke, speak]).status(of: "spoke", forms: forms) == ReadingWordStatus(state: .known, cards: true),
            "Cards for one meaning, not yet reviewed, don't hide the known dictionary form")
    #expect(words("en", [spokeNoun, speak]).status(of: "Spoke", forms: forms) == ReadingWordStatus(state: .known, cards: true))
    #expect(words("en", [spoke, row("en", "speak", reviewed: true)]).status(of: "spoke", forms: forms)
            == ReadingWordStatus(state: .learning, cards: true), "A learning dictionary form decides too")
    #expect(words("en", [spoke]).status(of: "spoke", forms: forms) == ReadingWordStatus(state: .unfamiliar, cards: true),
            "With nothing known, the cards keep it unfamiliar")
    #expect(words("en", [spoke, row("en", "speak", judgment: .ignored)]).status(of: "spoke", forms: forms)
            == ReadingWordStatus(state: .unfamiliar, cards: true), "Only known or learning forms decide")
    #expect(words("en", [spoke, speak]).status(of: "spoke") == ReadingWordStatus(state: .unfamiliar, cards: true),
            "Without dictionary forms the spelling decides")

    // A not-known judgment decides, on the word as a whole or on the meaning with cards.
    let explicit = row("en", "spoke", judgment: .unfamiliar, cards: true)
    #expect(words("en", [explicit, speak]).status(of: "spoke", forms: forms) == ReadingWordStatus(state: .unfamiliar, cards: true))
    #expect(words("en", [row("en", "spoke", judgment: .unfamiliar), spoke, speak]).status(of: "spoke", forms: forms)
            == ReadingWordStatus(state: .unfamiliar, cards: true))
    var judgedMeaning = spoke
    judgedMeaning.judgment = .unfamiliar
    judgedMeaning.judgedAt = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(words("en", [judgedMeaning, speak]).status(of: "spoke", forms: forms) == ReadingWordStatus(state: .unfamiliar, cards: true))
    // Reviewed cards make the spelling learning, which its own state decides.
    #expect(words("en", [row("en", "spoke", reviewed: true), speak]).status(of: "spoke", forms: forms)
            == ReadingWordStatus(state: .learning, cards: true))

    // Another language: a mined inflection of a known dictionary form reads as known.
    let uk = words("uk", [row("uk", "воду", lemma: "вода", cards: true), row("uk", "вода", judgment: .known)])
    #expect(uk.status(of: "воду", forms: ["вода"]) == ReadingWordStatus(state: .known, cards: true))
    #expect(uk.state(of: "воді", forms: ["вода"]) == .known)

    // ran, with cards for run: cards, state unassessed; through the English rules too (walked).
    let en = words("en", [row("en", "run", cards: true), row("en", "walk", cards: true), row("en", "see", cards: true)])
    #expect(en.status(of: "ran", forms: ["run"]) == ReadingWordStatus(state: .unassessed, cards: true))
    #expect(en.status(of: "walked") == ReadingWordStatus(state: .unassessed, cards: true))
    #expect(en.status(of: "saw", forms: ["saw", "see"]) == ReadingWordStatus(state: .unassessed, cards: false),
            "Not every dictionary form has cards")
    #expect(en.status(of: "jumped") == ReadingWordStatus(state: .unassessed, cards: false))
    let ja = words("ja", [row("ja", "有る", cards: true)])
    #expect(ja.status(of: "あっ", forms: ["有る", "在る"]) == ReadingWordStatus(state: .unassessed, cards: true), "The first form decides")
    #expect(ja.status(of: "あっ", forms: ["在る", "有る"]) == ReadingWordStatus(state: .unassessed, cards: false))
}

/// Analysis units carry the cards of their state.
@Test func analysisUnitsCarryCards() async throws {
    let known = words("uk", [row("uk", "кіт", judgment: .unfamiliar), row("uk", "пес", cards: true), row("uk", "мати", reviewed: true)])
    let analyzer = ReadingAnalyzer(language: "uk", knownWords: known, resolveForms: ReadingCorpus.resolver(["матері": ["мати"]]))
    let units = try await analyzer.analyze([ReadingBlock(id: "b", text: "Кіт, пес і матері вдома.")]).blocks[0].units.filter(\.countable)
    #expect(units.map(\.text) == ["Кіт", "пес", "і", "матері", "вдома"])
    #expect(units.map(\.state) == [.unfamiliar, .unfamiliar, .unassessed, .learning, .unassessed])
    #expect(units.map(\.cards) == [false, true, false, true, false])
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(units[1])) as? [String: Any]
    #expect(encoded?["cards"] as? Bool == true)
}

@Test func englishReadingModeRecognizesInflectionsOfKnownWords() {
    let words = "be have go day fish take tell catch order parent boy run stop city happy big nice agree box go you i we do can will say"
        .split(separator: " ").map(String.init)
    let snapshot = known("en", expressions: ["glass": .known, "mile": .learning, "grass": .ignored, "ban": .unfamiliar],
                         lemmas: Dictionary(words.map { ($0, VocabularyReadingState.known) }) { first, _ in first })
    #expect(snapshot.state(of: "was", forms: ["be"]) == .known)
    #expect(snapshot.state(of: "had", forms: ["have"]) == .known)
    #expect(snapshot.state(of: "told", forms: ["tell"]) == .known)
    let regular: [(String, [String])] = [("days", ["days"]), ("fished", []), ("taking", ["taking"]), ("orders", []), ("parents", []),
                                        ("boy's", []), ("Boy’s", []), ("parents'", []), ("running", []), ("stopped", []), ("cities", []),
                                        ("happier", []), ("happiest", []), ("bigger", []), ("nicest", []), ("agreed", []), ("boxes", []),
                                        ("goes", []), ("Days", []), ("glasses", [])]
    for (word, forms) in regular { #expect(snapshot.state(of: word, forms: forms) == .known, "\(word)") }
    #expect(snapshot.state(of: "said", forms: ["said", "say"]) == .known)
    #expect(snapshot.state(of: "banned", forms: ["ban", "say"]) == .unassessed)
    for word in ["You’re", "you're", "I'm", "we've", "don't", "can't", "won't", "you'll", "I'd"] {
        #expect(snapshot.state(of: word) == .known, "\(word)")
    }
    #expect(snapshot.state(of: "they're") == .unassessed)
    #expect(snapshot.state(of: "miles") == .learning)
    #expect(snapshot.state(of: "grasses") == .unassessed, "A rule never makes a word ignored")
    #expect(snapshot.state(of: "bans") == .unassessed, "A rule never makes a word not known")
    for word in ["glowed", "lanterns", "unknowns", "jumping"] { #expect(snapshot.state(of: word) == .unassessed, "\(word)") }
    let lookalikes = known("en", lemmas: Dictionary(uniqueKeysWithValues: "bu bo ba hi thi new even not hop car the she see bee for let sum numb"
            .split(separator: " ").map { (String($0), VocabularyReadingState.known) }))
    for word in ["bus", "boss", "bass", "this", "his", "news", "evening", "notes", "noted", "hoping", "cares", "caring",
                 "thing", "shed", "seed", "being", "forest", "letter", "summer", "number"] {
        #expect(lookalikes.state(of: word) == .unassessed, "\(word)")
    }
    #expect(EnglishMorphology.bases("taking") == ["take"])
    #expect(EnglishMorphology.bases("running").contains("run"))
    #expect(EnglishMorphology.bases("hoping").contains("hope") && !EnglishMorphology.bases("hoping").contains("hop"))
    #expect(snapshot.state(of: "fishes", forms: ["fishes"]) == .known)
    #expect(known("es", lemmas: ["casa": .known, "día": .known]).state(of: "casas") == .unassessed)
    #expect(known("es", lemmas: ["casa": .known, "día": .known]).state(of: "días", forms: ["día"]) == .known)
    #expect(known("uk", lemmas: ["day": .known]).state(of: "days") == .unassessed)
    let occurrences = ["days", "fished", "lanterns", "was"].map { (key: $0, state: snapshot.state(of: $0, forms: $0 == "was" ? ["be"] : [])) }
    #expect(ReadingCoverage(occurrences) == ReadingCoverage(counted: 4, known: 3, newWords: 1, percent: 75))
}

@Test func englishRegularRulesReachDiedWomenAndCannot() {
    #expect(!EnglishMorphology.bases("died").contains("dy"))
    #expect(EnglishMorphology.bases("died").contains("die"))
    #expect(EnglishMorphology.bases("carried").contains("carry"))
    #expect(EnglishMorphology.bases("women") == ["woman"])
    #expect(EnglishMorphology.bases("cannot") == ["can"])
    #expect(EnglishMorphology.bases("its") == [])
}

@Test func readingModeAsksPacksForThePageLanguageForDictionaryForms() {
    let packs: [(id: String, languages: [String], capabilities: [String])] = [
        ("sum.uk", ["uk"], ["lexicon", "morphology"]),
        ("oewn.en.2025", ["en"], ["lexicon", "pronunciation", "morphology", "corpus"]),
        ("glossary.en", ["en-GB"], ["lexicon"]),
        ("wiktionary.en", ["en", "es"], ["morphology"]),
    ]
    #expect(ReadingRules.formsPacks(packs, selectedID: "sum.uk", language: "en") == ["oewn.en.2025", "wiktionary.en"])
    #expect(ReadingRules.formsPacks(packs, selectedID: "sum.uk", language: "uk") == ["sum.uk"])
    #expect(ReadingRules.formsPacks(packs, selectedID: "glossary.en", language: "en_US") == ["glossary.en", "oewn.en.2025", "wiktionary.en"])
    #expect(ReadingRules.formsPacks(packs, selectedID: "", language: "es") == ["wiktionary.en"])
    #expect(ReadingRules.formsPacks(packs, selectedID: "sum.uk", language: "fr") == [])
    #expect(ReadingRules.formsPacks(packs, selectedID: "glossary.en", language: "en", limit: 2) == ["glossary.en", "oewn.en.2025"])
    #expect(ReadingRules.formsPacks([], selectedID: "sum.uk", language: "uk") == [])
}

@Test func wordsNamedLikeObjectPropertiesReadNoInheritedValues() {
    for word in ["constructor", "__proto__", "toString", "hasOwnProperty"] { #expect(known("en").state(of: word) == .unassessed) }
    var snapshot = known("en", expressions: ["__proto__": .known])
    #expect(snapshot.state(of: "__proto__") == .known)
    snapshot.expressions["constructor"] = .ignored
    #expect(snapshot.state(of: "constructor") == .ignored)
    snapshot.lemmas["__proto__"] = .learning
    #expect(snapshot.state(of: "protos", forms: ["__proto__"]) == .learning)
}

@Test func stressMarksAreDroppedOnlyWhereMatchKeysDo() {
    #expect(ReadingText.withoutStress("кни́жка", language: "uk") == "книжка")
    #expect(ReadingText.withoutStress("Сло̀во", language: "uk-UA") == "Слово")
    #expect(ReadingText.withoutStress("молоко́", language: "ru") == "молоко")
    #expect(ReadingText.withoutStress("сло́ва", language: "be") == "слова")
    #expect(ReadingText.withoutStress("й", language: "uk") == "й")
    #expect(ReadingText.withoutStress("ёж", language: "ru") == "ёж")
    #expect(ReadingText.withoutStress("Cáfé", language: "fr") == "Cáfé")
    #expect(ReadingText.matchKey(ReadingText.withoutStress("Кни́жка", language: "uk"), language: "uk") == ReadingText.matchKey("Кни́жка", language: "uk"))
}

@Test func numbersAndSymbolsAreNotCountableWords() {
    #expect(ReadingRules.isCountableWord("книга", language: "uk"))
    #expect(ReadingRules.isCountableWord("3D", language: "en"))
    #expect(!ReadingRules.isCountableWord("2024", language: "en"))
    #expect(!ReadingRules.isCountableWord("1,000", language: "en"))
    let text = "In 2024, 12 cats sat."
    let block = UTF16Text(text)
    let words = ReadingSegmenter(language: "en").wordLike(text).map { block.slice($0.index, $0.end) }
        .filter { ReadingRules.isCountableWord($0, language: "en") }
    #expect(words == ["In", "cats", "sat"])
    for particle in ["の", "は", "が", "を", "に", "で", "と", "も", "から", "まで"] {
        #expect(!ReadingRules.isCountableWord(particle, language: "ja"))
        #expect(!ReadingRules.isCountableWord(particle, language: "ja-JP"))
    }
    #expect(ReadingRules.isCountableWord("の", language: "en"), "Only Japanese pages leave particles out.")
    for word in ["っ", "食べました", "下人", "ある"] { #expect(ReadingRules.isCountableWord(word, language: "ja")) }
}

// MARK: - Japanese joining

/// Segmenter-like pieces from "a|b|c" (no gaps), or several runs from "a|b c|d", and the text they make.
private func pieces(_ text: String) -> (pieces: [JapanesePiece], block: UTF16Text) {
    var result: [JapanesePiece] = []
    var index = 0
    var block = ""
    for (position, run) in text.split(separator: " ", omittingEmptySubsequences: false).enumerated() {
        if position > 0 { index += 1; block += " " }
        for segment in run.split(separator: "|", omittingEmptySubsequences: false).map(String.init) {
            result.append(JapanesePiece(index: index, length: segment.utf16.count, text: segment))
            index += segment.utf16.count
            block += segment
        }
    }
    return (result, UTF16Text(block))
}

private func joined(_ text: String, _ forms: [String: [String]], marked: @escaping (String) -> Bool = { _ in false }) -> [String] {
    let (pieces, block) = pieces(text)
    return JapaneseWords.words(pieces, block: block, formsOf: { forms[$0] ?? [] }, marked: marked).map(\.text)
}

@Test func japaneseSegmenterPiecesJoinIntoTheDictionaryWordsThePackResolves() {
    let forms: [String: [String]] = [
        "食べました": ["食べる"], "云った": ["云う"], "下人": ["下人"], "行かない": ["行く"], "分からない": ["分かる"],
        "抜かした": ["抜かす"], "飛びかかって": ["飛びかかる"], "かかって": ["掛かる"], "よかった": ["良い"], "かった": ["買う"], "食べ": ["食べる"],
        "私": ["私"], "行く": ["行く"], "腰": ["腰"], "腰を抜かした": ["腰を抜かす"], "事": ["事"], "ある": ["有る"], "事がある": ["事がある"],
        "なって": ["成る"], "になって": ["担う"], "して": ["為る"], "をして": ["をして"], "ないと": ["ないと"], "ない": ["無い"], "これ": ["此れ"],
        "これは": ["これは"], "使った": ["使う"], "可愛がって": ["可愛がる"], "可愛": ["可愛"], "って": ["って"], "なかなか": ["中々"],
        "手": ["手"], "振ったら": ["振る"], "手を振ったら": ["手を振る"], "仲": ["仲"], "よく": ["良い"], "仲がよく": ["仲がいい"],
    ]
    #expect(joined("食|べ|ま|した", forms) == ["食べました"])
    #expect(joined("云|っ|た", forms) == ["云った"])
    #expect(joined("下|人", forms) == ["下人"])
    #expect(joined("行|か|ない", forms) == ["行かない"])
    #expect(joined("分|から|ない", forms) == ["分からない"])
    #expect(joined("抜|か|した", forms) == ["抜かした"])
    #expect(joined("飛び|か|かって", forms) == ["飛びかかって"])
    #expect(joined("可愛|が|って", forms) == ["可愛がって"], "って here is an ending, not a word")
    #expect(joined("よ|かっ|た", forms) == ["よかった"])
    #expect(joined("に|なっ|て", forms) == ["に", "なって"], "not 担う")
    #expect(joined("を|して", forms) == ["を", "して"])
    #expect(joined("私|は|行く", forms.merging(["は行く": ["羽行く"], "私は": ["私は"]]) { $1 }) == ["私", "は", "行く"])
    #expect(joined("腰|を|抜|か|した", forms) == ["腰", "を", "抜かした"])
    #expect(joined("事|が|ある", forms) == ["事", "が", "ある"])
    #expect(joined("手|を|振っ|たら", forms) == ["手", "を", "振ったら"])
    #expect(joined("仲|が|よく", forms) == ["仲", "が", "よく"])
    #expect(joined("ない|と", forms) == ["ない", "と"])
    #expect(joined("これ|は", forms) == ["これ", "は"])
    #expect(joined("使|っ|たか", forms) == ["使った", "か"])
    #expect(joined("なかなか", forms) == ["なかなか"])
    let kanji: [String: [String]] = ["上": ["上"], "一方": ["一方"], "同時": ["同時"], "確か": ["確か"], "確かに": ["確かに"]]
    #expect(joined("上の", kanji) == ["上", "の"])
    #expect(joined("一方で", kanji) == ["一方", "で"])
    #expect(joined("と同時に", kanji) == ["と", "同時", "に"])
    #expect(joined("確かに", kanji) == ["確かに"])
    #expect(joined("もの", ["もの": ["物"]]) == ["もの"], "Kana words ending like a particle stay whole.")
    #expect(joined("云|っ た", forms) == ["云", "っ", "た"])
    #expect(joined("勘|太郎", [:]) == ["勘", "太郎"])
    #expect(joined("食|べ|ま|した", [:]) == ["食", "べ", "ま", "した"], "Before the pack answers, the segmenter's pieces")
    #expect(joined("勘|太郎", [:]) { $0 == "勘太郎" } == ["勘太郎"], "A span the reader marked counts as a word")
    let (split, block) = pieces("下|人|は|云|っ|た")
    let words = JapaneseWords.words(split, block: block, formsOf: { forms[$0] ?? [] }, marked: { _ in false })
    #expect(words == [JapaneseWord(index: 0, length: 2, text: "下人"), JapaneseWord(index: 2, length: 1, text: "は"),
                      JapaneseWord(index: 3, length: 3, text: "云った")])
}

@Test func japaneseSpansReadingModeAsksAbout() {
    func spans(_ text: String) -> [String] { let (pieces, block) = pieces(text); return JapaneseWords.spans(pieces, block: block) }
    #expect(spans("云|っ|た は") == ["云っ", "云った"], "No word begins with a small kana")
    #expect(spans("a|b|c|d|e|f|g|h|i|j|k|l|m").contains("abcdefghijkl"))
    #expect(!spans("a|b|c|d|e|f|g|h|i|j|k|l|m").contains("abcdefghijklm"))
    #expect(!spans("一二三四五六|七八九十一二|三").contains("一二三四五六七八九十一二三"))
    #expect(spans("使|っ|たか").contains("使った"), "Fused endings are asked without their particle")
}

// MARK: - Coverage, status, lemmas, placement

@Test func coverageCountsKnownOccurrencesAndLeavesIgnoredWordsOut() {
    let words: [(key: String, state: VocabularyReadingState)] = [("the", .known), ("the", .known), ("cat", .unassessed), ("cat", .unassessed),
                                                               ("sat", .learning), ("zorblax", .ignored), ("mat", .unfamiliar), ("on", .known)]
    #expect(ReadingCoverage(words) == ReadingCoverage(counted: 7, known: 3, newWords: 1, percent: 42))
    #expect(ReadingCoverage([(key: String, state: VocabularyReadingState)]()).percent == nil)
    #expect(ReadingCoverage([(key: "x", state: .ignored)]).percent == nil)
}

@Test func panelStatusExplainsWhyAWordIsKnown() {
    func row(_ judgment: VocabularyJudgment? = nil, sense: String? = nil, lemma: String? = nil, state: VocabularyReadingState,
             origin: VocabularyJudgmentOrigin? = nil, readingMature: Bool = false, clozeMature: Bool = false, hasCards: Bool = false,
             hasReviewedCards: Bool = false) -> VocabularyStatus {
        VocabularyStatus(term: VocabularyTerm(language: "en", expression: "bank", sense: sense, lemma: lemma), judgment: judgment,
                         readingMature: readingMature, clozeMature: clozeMature, hasCards: hasCards, hasReviewedCards: hasReviewedCards,
                         expressionState: state, origin: origin)
    }
    var info = ReadingRules.describe([row(.known, state: .known)])
    #expect([info.label, info.detail] == ["Known", "Marked by you"] && info.explicit)
    info = ReadingRules.describe([row(.known, state: .known, origin: .archivedReviews)])
    #expect(info.detail == "Kept from deleted cards")
    info = ReadingRules.describe([row(sense: "river", state: .known, readingMature: true, clozeMature: true, hasCards: true)])
    #expect(info.detail == "From reviews" && info.clozeMature && !info.explicit && info.hasCards && !info.hasReviewedCards)
    info = ReadingRules.describe([row(.known, sense: "river", state: .known), row(sense: "money", state: .known, hasCards: true)])
    #expect(info.detail == "Marked by you", "A known meaning makes the spelling known")
    #expect(ReadingRules.describe([], state: .known).detail == "Through its dictionary form")
    #expect(ReadingRules.describe([row(.unfamiliar, state: .unfamiliar)]).label == "Not known")
    #expect(ReadingRules.describe([row(.ignored, state: .ignored)]).explicit)
    #expect(!ReadingRules.describe([row(.reviewHistory, state: .unassessed)]).explicit)
    #expect(ReadingRules.describe([], state: .learning).label == "Learning")
    #expect(ReadingRules.describe([]).label == "Unassessed")
    #expect(ReadingRules.describe([]).detail.isEmpty && ReadingRules.describe([]).lemma == nil)
    // A judgment saves the dictionary form the spelling's sense-free row records.
    info = ReadingRules.describe([row(sense: "river", lemma: "banks", state: .learning, hasCards: true, hasReviewedCards: true),
                                  row(.unfamiliar, lemma: "bank", state: .learning)])
    #expect(info.lemma == "bank" && info.hasReviewedCards && info.label == "Learning")
}

/// The word's state in text decides the panel's status; the spelling's rows give the details
/// (reading-page.js before the app decided it, commit 8669b611).
@Test func theWordsStateInTextDecidesThePanelStatus() {
    // spoke: cards for the noun not yet reviewed; the app reads it as known speak.
    let spoke = [VocabularyStatus(term: VocabularyTerm(language: "en", expression: "spoke", sense: "a bar of a wheel"), hasCards: true,
                                  expressionState: .unfamiliar)]
    var info = ReadingRules.describe(spoke, state: .known)
    #expect(info.state == .known && info.label == "Known" && info.detail == "Through its dictionary form" && !info.explicit)
    #expect(info.hasCards && !info.hasReviewedCards)
    // Without the word's state, the spelling's rows decide.
    #expect(ReadingRules.describe(spoke).label == "Not known")
    // An explicit judgment wins in text and in the panel alike.
    let marked = [VocabularyStatus(term: VocabularyTerm(language: "en", expression: "spoke"), judgment: .unfamiliar, hasCards: true,
                                   expressionState: .unfamiliar)]
    info = ReadingRules.describe(marked, state: .unfamiliar)
    #expect(info.label == "Not known" && info.explicit)
    // Details still come from the rows.
    info = ReadingRules.describe([VocabularyStatus(term: VocabularyTerm(language: "en", expression: "bank"), judgment: .known, clozeMature: true,
                                                   expressionState: .known)], state: .known)
    #expect(info.detail == "Marked by you" && info.clozeMature)
}

/// Mine sentence offers a dictionary example only when it can blank the form once with other
/// letters beside it, and never the page's own sentence (reading-composer.js before the app
/// decided it).
@Test func mineSentenceOffersOnlyExamplesItCanUse() {
    func offers(_ sentence: String, _ form: String, page: String = "", language: String = "en") -> Bool {
        ReadingMeanings.offers(ReadingExample(sentence: sentence, form: form, source: ""), pageSentence: page, language: language)
    }
    #expect(offers("The bank was closed.", "bank"))
    #expect(offers("Bank holidays are long.", "Bank"))
    #expect(!offers("The bank by the bank.", "bank"), "The form appears twice")
    #expect(!offers("The BANK and the bank.", "bank"), "Twice, ignoring case")
    #expect(!offers("Nothing here.", "bank"), "The form is missing")
    #expect(!offers("bank", "bank"), "Nothing but the word")
    #expect(!offers("bank!", "bank"), "No letter beside it")
    #expect(!offers("The bank was closed.", "bank", page: "  the BANK   was closed. "), "The page's own sentence, ignoring case and spacing")
    #expect(offers("The bank was closed.", "bank", page: "The bank is closed."))
    #expect(!offers("Мы у БАНКА и банка.", "банка", language: "uk"), "Twice, ignoring case in the learning language")
    // The page's sentence can be mined when the expression leaves a letter in it.
    #expect(ReadingMeanings.leavesLetter("I saw the bank.", removing: "bank"))
    #expect(!ReadingMeanings.leavesLetter("Bank!", removing: "Bank"))
    #expect(!ReadingMeanings.leavesLetter("", removing: "bank"))
    #expect(ReadingMeanings.leavesLetter("Bank!", removing: "bank"), "Removed only as written")
    let marked = ReadingMeanings.markingMinable([ReadingMeaning(meaning: "a river side", language: "en", examples: [
        ReadingExample(sentence: "We sat on the bank.", form: "bank", source: "WordNet"),
        ReadingExample(sentence: "The bank by the bank.", form: "bank", source: "WordNet"),
        ReadingExample(sentence: "The bank opened.", form: "bank", source: "WordNet"),
    ])], pageSentence: "We sat on the bank.", language: "en")
    #expect(marked[0].examples.map(\.minable) == [false, false, true])
}

@Test func aLemmaIsSentOnlyWhenEveryExactDictionaryEntryAgreesOnOneForm() {
    #expect(ReadingRules.lemma(fromCanonicalForms: ["кни́жка", "книжка"], language: "uk") == "кни́жка")
    #expect(ReadingRules.lemma(fromCanonicalForms: ["bank", "bank"], language: "en") == "bank")
    #expect(ReadingRules.lemma(fromCanonicalForms: ["мати", "мама"], language: "uk") == nil)
    #expect(ReadingRules.lemma(fromCanonicalForms: [], language: "uk") == nil)
    // A judgment's lemma: the one form, the best Japanese form, never the word in other capitals.
    #expect(ReadingAnalyzer.judgmentLemma(ReadingAnalyzer.lemma(of: ["IT"], japanese: false), key: "it", language: "en") == nil)
    #expect(ReadingAnalyzer.judgmentLemma(ReadingAnalyzer.lemma(of: ["ліс"], japanese: false), key: "лісі", language: "uk") == "ліс")
    #expect(ReadingAnalyzer.lemma(of: ["有る", "或る"], japanese: true) == "有る")
    #expect(ReadingAnalyzer.lemma(of: ["said", "say"], japanese: false) == nil)
}

@Test func aWordStartsItsSentenceAfterOpeningPunctuationOnly() {
    for before in ["", "  ", "“", "(", "— ", "\"*", "'No,' said Lizzie, '"] { #expect(ReadingRules.startsSentence(before), "\(before)") }
    for before in ["in “", "The ", "said, ", "word"] { #expect(!ReadingRules.startsSentence(before), "\(before)") }
}
