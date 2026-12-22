import Foundation
import NeoAnkiCore
@testable import NeoAnkiReading
import Testing

// The analysis scenarios of the Chrome companion's reader tests (Extensions/Chrome/tests/reader.test.js)
// over the committed corpus and the forms recorded from the fixture packs: a reader reads a page,
// sees which words are known, marks words, and marks the rest.

private struct Judgment {
    var expression: String
    var lemma: String?
    var judgment: VocabularyReadingState
}

/// Known Words as the app reports them: each judgment keys its spelling and its dictionary form.
private func snapshot(_ language: String, _ judgments: [Judgment]) -> ReadingKnownWords {
    var words = ReadingKnownWords(language: language)
    for judgment in judgments {
        words.expressions[ReadingText.matchKey(judgment.expression, language: language)] = judgment.judgment
        words.lemmas[ReadingText.matchKey(judgment.lemma ?? judgment.expression, language: language)] = judgment.judgment
    }
    return words
}

private func knowing(_ language: String, _ words: [String]) -> ReadingKnownWords {
    snapshot(language, words.map { Judgment(expression: $0, lemma: $0, judgment: .known) })
}

private func analyzer(_ language: String, _ words: ReadingKnownWords) throws -> ReadingAnalyzer {
    ReadingAnalyzer(language: language, knownWords: words, resolveForms: ReadingCorpus.resolver(try ReadingCorpus.recordedForms(language)))
}

/// The countable units of a block, as Reading Mode underlines them.
private func words(_ text: String, _ language: String, _ known: ReadingKnownWords? = nil) async throws -> [ReadingUnit] {
    let analysis = try await analyzer(language, known ?? ReadingKnownWords(language: language)).analyze([ReadingBlock(id: "b", text: text)])
    return analysis.blocks[0].units.filter(\.countable)
}

private func split(_ text: String, _ language: String = "ja") async throws -> String {
    try await words(text, language).map(\.text).joined(separator: "|")
}

/// The first `count` paragraphs of a corpus text as Reading Mode underlines them.
private func page(_ known: ReadingKnownWords, slug: String, count: Int = .max) async throws -> [ReadingUnit] {
    let text = try ReadingCorpus.texts(known.language).first { $0.slug == slug }!
    let blocks = text.blocks.prefix(count).enumerated().map { ReadingBlock(id: "\($0.offset)", text: $0.element) }
    return try await analyzer(known.language, known).analyze(blocks).blocks.flatMap(\.units).filter(\.countable)
}

/// A learner who knows the `count` most frequent dictionary forms of the corpus.
private func frequentLearner(_ language: String, _ count: Int) async throws -> [Judgment] {
    var totals: [String: Int] = [:]
    for text in try ReadingCorpus.texts(language) {
        let blocks = text.blocks.enumerated().map { ReadingBlock(id: "\($0.offset)", text: $0.element) }
        for unit in try await analyzer(language, ReadingKnownWords(language: language)).analyze(blocks).blocks.flatMap(\.units) where unit.countable {
            totals[ReadingText.matchKey(unit.lemma ?? unit.key, language: language), default: 0] += 1
        }
    }
    let ranked = totals.sorted { $0.value != $1.value ? $0.value > $1.value : Array($0.key.utf16).lexicographicallyPrecedes(Array($1.key.utf16)) }
    return ranked.prefix(count).map { Judgment(expression: $0.key, lemma: $0.key, judgment: .known) }
}

@Test func englishInflectionsOfKnownWordsReadAsKnownThroughThePackAndTheEnglishRules() async throws {
    let learner = knowing("en", ["be", "say", "go", "have", "animal", "look", "good", "picture", "man", "do", "it", "scrooge"])
    let forms = try ReadingCorpus.recordedForms("en")
    func state(_ word: String, _ known: ReadingKnownWords) -> VocabularyReadingState {
        let key = ReadingText.matchKey(word, language: "en")
        return known.state(of: key, forms: forms[key] ?? [])
    }
    for word in ["was", "were", "is", "been", "went", "had", "men", "said", "am", "better", "animals", "looked", "pictures",
                 "don't", "don’t", "Scrooge's", "Scrooge’s"] {
        #expect(state(word, learner) == .known, "\(word)")
    }
    #expect(state("its", learner) == .unassessed, "its is a word of its own")
    let doubtful = snapshot("en", [Judgment(expression: "say", judgment: .unfamiliar), Judgment(expression: "be", judgment: .known)])
    #expect(state("said", doubtful) == .unassessed)
    #expect(state("Was", doubtful) == .known)
    #expect(state("women", knowing("en", ["woman"])) == .known)
    #expect(state("to-morrow", knowing("en", ["tomorrow"])) == .known)
}

@Test func englishReaderMarksWordsIgnoresANameAndMarksTheRest() async throws {
    var judgments = try await frequentLearner("en", 300).filter { $0.lemma != "alice" }
    let before = ReadingCoverage(units: try await page(snapshot("en", judgments), slug: "alice-chapter-1", count: 6))
    // rabbit-hole and daisy-chain read as one word each.
    #expect(before == ReadingCoverage(counted: 318, known: 244, newWords: 57, percent: 76))
    judgments += [Judgment(expression: "rabbit", lemma: "rabbit", judgment: .known), Judgment(expression: "Alice", judgment: .ignored),
                  Judgment(expression: "waistcoat", lemma: "waistcoat", judgment: .unfamiliar)]
    let marked = try await page(snapshot("en", judgments), slug: "alice-chapter-1", count: 6)
    #expect(ReadingCoverage(units: marked) == ReadingCoverage(counted: 312, known: 244, newWords: 55, percent: 78))
    #expect(marked.filter { $0.key == "alice" }.allSatisfy { $0.state == .ignored })
    let opened: Set<String> = ["rabbit", "alice", "waistcoat"]
    var formsByKey: [String: [String]] = [:]
    for unit in marked { formsByKey[unit.key] = unit.forms }
    let rest = ReadingRules.restOfPage(marked, language: "en", touched: opened, formsOf: { formsByKey[$0] ?? [] },
                                       lemmaOf: { ReadingAnalyzer.lemma(of: formsByKey[$0] ?? [], japanese: false) })
    #expect(Set(rest.map(\.key)).count == rest.count)
    #expect(rest.allSatisfy { !opened.contains($0.key) && $0.judgment == .known })
    let done = snapshot("en", judgments + rest.map { Judgment(expression: $0.expression, lemma: $0.lemma, judgment: .known) })
    #expect(ReadingCoverage(units: try await page(done, slug: "alice-chapter-1", count: 6)).newWords == 0)
}

@Test func englishHyphenatedCompoundIsOneWordWhenTheDictionaryKnowsIt() async throws {
    #expect(try await split("as dead as a door-nail.", "en") == "as|dead|as|a|door-nail")
    #expect(try await words("as dead as a door-nail.", "en").last?.forms == ["doornail"])
    #expect(try await words("as dead as a door-nail.", "en").last?.kind == .compound)
    #expect(try await split("a whisk-tailed cat", "en") == "a|whisk|tailed|cat")
    #expect(try await split("door--nail door—nail", "en") == "door|nail|door|nail")
    #expect(!EnglishMorphology.compoundSpellings("re-cover", language: "en").contains("recover"))
    #expect(!EnglishMorphology.compoundSpellings("re-sign", language: "en").contains("resign"))
    for (word, closed) in [("co-operate", "cooperate"), ("pre-eminent", "preeminent"), ("re-establish", "reestablish"),
                           ("co-ordinate", "coordinate"), ("re-enter", "reenter"), ("rabbit-hole", "rabbithole")] {
        #expect(EnglishMorphology.compoundSpellings(word, language: "en").contains(closed), "\(word)")
    }
    #expect(EnglishMorphology.compoundSpellings("door-nail", language: "uk") == ["door-nail"])
    #expect(try await words("to-morrow", "en").first?.forms == ["tomorrow"])
    #expect(try await words("the rabbit-hole", "en").last?.forms == ["rabbit hole"])
    #expect(try await words("pine-apples", "en").first?.forms == ["pineapple"])
}

@Test func japaneseSegmenterPiecesJoinIntoTheWordsThePackResolves() async throws {
    #expect(ReadingSegmenter(language: "ja").wordLike("云った").count == 3, "ICU splits 云った into 云 | っ | た")
    #expect(try await split("とうとう死んだと云う報知が来た") == "とうとう|死んだ|云う|報知|来た")
    #expect(try await split("二階から飛び降りて一週間ほど腰を抜かした事がある") == "二階|飛び降りて|一週間|腰|抜かした|事|ある")
    #expect(try await split("親譲りの無鉄砲で小供の時から損ばかりしている") == "親譲り|無鉄砲|小供|時|損|している")
    #expect(try await split("私は行く") == "私|行く")
    #expect(try await words("清は時々台所で", "ja").contains { $0.text == "時々" })
    #expect(try await split("容易にわかったと") == "容易|わかった")
    #expect(try await split("山のなかだとおもって見くびったんだよ") == "山|なか|だ|おもって|見くびった|んだ")
    #expect(try await split("あまりの") == "あまり")
    #expect(try await split("早く何か喰べたいんだが") == "早く|何|喰べたい|だが")
    #expect(try await split("斜につき出した甍") == "斜|つき出した|甍")
    #expect(try await split("蟋蟀が一匹とまっている") == "蟋蟀|一匹|とまっている")
    #expect(try await split("前途に霧がかかっている") == "前途|霧|かかっている")
    #expect(try await split("二人は鉄砲をはずし") == "二人|鉄砲|はずし")
    #expect(try await split("無暗に珍重してくれた") == "無暗|珍重して|くれた")
    #expect(try await split("碌なものにはならない") == "碌|もの|ならない")
    #expect(try await split("実に立派なもんです") == "実に|立派|もん|です")
    #expect(try await split("いりたいもんだな") == "いりたい|もん|だ")
    #expect(try await split("廃せばいいのにと思った") == "廃せば|いい|思った")
    #expect(try await split("奪ってしまったからだ") == "奪ってしまった|だ")
    #expect(try await split("論理の連鎖である") == "論理|連鎖|である")
    #expect(try await split("「そうだろう。") == "そう|だろう")
    #expect(try await split("勇気が出ずにいた") == "勇気|出ず|いた")
}

@Test func japaneseCorpusReadsAsWordsTheDictionaryCanAssess() async throws {
    var all: [ReadingUnit] = []
    for text in try ReadingCorpus.texts("ja") {
        for block in text.blocks { all += try await words(block, "ja") }
    }
    #expect(all.count == 4498)
    #expect(all.filter(\.forms.isEmpty).count == 166)
    #expect(all.filter { $0.text == "っ" }.count == 1, "っ is left once, in the sound word どうっと")
}

@Test func japaneseReaderKnowsDictionaryWordsAndConjugationsReadAsTheirDictionaryForm() async throws {
    let learner = snapshot("ja", ["親譲り", "紳士", "犬", "飛び降りる", "有る", "抜かす", "云う", "為る"].map { Judgment(expression: $0, judgment: .known) })
    let forms = try ReadingCorpus.recordedForms("ja")
    func state(_ word: String, _ known: ReadingKnownWords) -> VocabularyReadingState { known.state(of: word, forms: forms[word] ?? []) }
    for word in ["親譲り", "ある", "飛び降りて", "抜かした", "云った", "している", "した", "あった"] { #expect(state(word, learner) == .known, "\(word)") }
    #expect(state("ある", snapshot("ja", [Judgment(expression: "有る", judgment: .known), Judgment(expression: "或る", judgment: .unfamiliar)])) == .unassessed)
    #expect(state("ある", snapshot("ja", [Judgment(expression: "或る", judgment: .known)])) == .unassessed, "Only the best form decides.")
    #expect(state("抜かした", snapshot("ja", [Judgment(expression: "抜かす", judgment: .learning)])) == .learning)
    #expect(state("抜かした", snapshot("ja", [Judgment(expression: "抜かす", judgment: .unfamiliar)])) == .unassessed)
    #expect(try await words("抜かした", "ja").first?.judgmentLemma == "抜かす")
    #expect(try await words("なって", "ja").first?.judgmentLemma == "成る")
    let coverage = ReadingCoverage(units: try await page(snapshot("ja", try await frequentLearner("ja", 300)), slug: "botchan-1", count: 5))
    #expect(coverage == ReadingCoverage(counted: 435, known: 191, newWords: 220, percent: 43))
}

@Test func ukrainianApostrophesStressMarksAndCaseFormsResolveToTheRightDictionaryForm() async throws {
    for spelling in ["м'яса", "м’яса", "мʼяса"] { #expect(ReadingText.matchKey(spelling, language: "uk") == "м'яса") }
    #expect(ReadingText.matchKey("кни́жка", language: "uk") == "книжка")
    #expect(ReadingText.matchKey("ґрунт", language: "uk") != ReadingText.matchKey("грунт", language: "uk"))
    let learner = knowing("uk", ["ліс", "пес", "рука", "гордий", "лис", "м'ясо"])
    let units = try await words("Лісі руками м’яса лісу псами гордим лиса", "uk", learner)
    #expect(units.map(\.state) == [.known, .known, .known, .known, .known, .known, .unassessed])
    #expect(units[0].judgmentLemma == "ліс", "A judgment of лісі saves ліс.")
    #expect(try await words("ся", "uk", knowing("uk", ["сей"])).first?.state == .unassessed)
    #expect(try await words("мене мені", "uk", knowing("uk", ["я"])).allSatisfy { $0.state == .known })
    #expect(try await words("кровъю", "uk", knowing("uk", ["кров"])).first?.state == .known)
}

@Test func trackedPhrasesAreMatchedBeforeSingleWords() async throws {
    let known = snapshot("en", [Judgment(expression: "at once", judgment: .learning), Judgment(expression: "rabbit", judgment: .known)])
    let units = try await words("The rabbit ran at once, at  once.", "en", known)
    #expect(units.map(\.text) == ["The", "rabbit", "ran", "at once", "at  once"])
    #expect(units.filter { $0.kind == .phrase }.allSatisfy { $0.state == .learning && $0.key == "at once" })
}

@Test func selectionContextFindsItsSentenceAndWhetherItStartsIt() {
    let segmenter = ReadingSegmenter(language: "en")
    let text = "He said no. 'No,' said Lizzie, 'No, no.'"
    let start = (text as NSString).range(of: "No, no").location
    let context = segmenter.context(in: text, start: start, end: start + 2, expression: "No")
    #expect(context.initial)
    #expect(context.occurrence == 1, "No occurs once as a whole word before it in its sentence")
    #expect(context.sentence == "'No,' said Lizzie, 'No, no.'")
    #expect(context.prefix == "He said no. 'No,' said Lizzie, '")
    let middle = segmenter.context(in: text, start: 3, end: 7, expression: "said")
    #expect(!middle.initial && middle.sentence == "He said no." && middle.prefix == "He "
            && middle.suffix == " no. 'No,' said Lizzie, 'No, no.", "Up to 32 UTF-16 units on each side")
}

/// The context of the first occurrence of `selection` in `text`.
private func context(_ text: String, _ selection: String, language: String = "en") -> ReadingContext {
    let start = (text as NSString).range(of: selection).location
    return ReadingSegmenter(language: language).context(in: text, start: start, end: start + selection.utf16.count, expression: selection)
}

@Test func selectionContextKeepsTitlesAndInitialismsInTheirSentence() {
    // ICU alone ends a sentence after "Mr." here; the standard suppressions and the English rule keep it whole.
    let text = "Mr. Smith went home."
    for selection in ["home", "Mr", "Mr. Smith", "Smith"] {
        #expect(context(text, selection).sentence == text, "\(selection)")
    }
    #expect(context(text, "Mr").initial && !context(text, "Smith").initial, "Smith follows a title, not a sentence end")
    let two = "Dr. Smith arrived. Then she left."
    #expect(context(two, "arrived").sentence == "Dr. Smith arrived.")
    #expect(context(two, "Dr").sentence == "Dr. Smith arrived.")
    #expect(context(two, "left").sentence == "Then she left." && context(two, "Then").initial)
    #expect(context(two, "arrived. Then").sentence.isEmpty, "A selection across sentences has none")
    let army = "She joined the U.S. Army in May. It was cold."
    #expect(context(army, "Army").sentence == "She joined the U.S. Army in May.")
    #expect(ReadingSegmenter(language: "en-GB").miningSentences(two).map(\.index) == [0, 19])
}

@Test func miningSentencesLeaveOtherLanguagesToICU() {
    let japanese = "今日は晴れです。散歩に行きましょう。"
    #expect(context(japanese, "晴れ", language: "ja").sentence == "今日は晴れです。")
    #expect(context(japanese, "散歩", language: "ja").sentence == "散歩に行きましょう。")
    let ukrainian = "Добрий день, друзі! Сьогодні ми говоримо про погоду."
    #expect(context(ukrainian, "друзі", language: "uk").sentence == "Добрий день, друзі!")
    #expect(context(ukrainian, "погоду", language: "uk").sentence == "Сьогодні ми говоримо про погоду.")
    // The English titles are English only: in Ukrainian, "Dr." ends a sentence as ICU finds it.
    let segmenter = ReadingSegmenter(language: "uk")
    #expect(segmenter.miningSentences("Dr. Smith. Так.") == segmenter.sentences("Dr. Smith. Так."))
    #expect(!ReadingRules.endsWithAbbreviation("Dr.", language: "uk") && ReadingRules.endsWithAbbreviation("(Dr.)", language: "en"))
    #expect(!ReadingRules.endsWithAbbreviation("Madr.", language: "en") && !ReadingRules.endsWithAbbreviation("Dr. Smith", language: "en"))
}

@Test func selectionContextJoinsSpeechAttributionAndLeavesIndependentSentencesSeparate() {
    let question = #""What? Again?" she asked."#
    let reply = "“Wait, where?” I replied."
    let separate = #""Stop!" I walked off."#
    let text = "\(question) \(reply) \(separate)"
    #expect(context(text, "asked").sentence == question)
    #expect(context(text, "Again").sentence == question)
    #expect(context(text, "replied").sentence == reply)
    #expect(context(text, "Stop").sentence == #""Stop!""#)
    #expect(context(text, "walked").sentence == "I walked off.")
    let paragraphs = "“Stop!”\n\nI asked a different question."
    #expect(context(paragraphs, "asked").sentence == "I asked a different question.")
}

@Test func aLongPageIsAnalyzedQuicklyInScreenSizedBatches() async throws {
    // About 150,000 characters of Japanese, the hardest language to join, analyzed 40 blocks at a time.
    var blocks: [ReadingBlock] = []
    let paragraphs = try ReadingCorpus.texts("ja").flatMap(\.blocks)
    while blocks.map(\.text.utf16.count).reduce(0, +) < 150_000 {
        blocks.append(ReadingBlock(id: "\(blocks.count)", text: paragraphs[blocks.count % paragraphs.count]))
    }
    let reader = try analyzer("ja", ReadingKnownWords(language: "ja"))
    let clock = ContinuousClock()
    var slowest = Duration.zero
    let total = try await clock.measure {
        for start in stride(from: 0, to: blocks.count, by: 40) {
            let batch = try await clock.measure { _ = try await reader.analyze(Array(blocks[start ..< min(blocks.count, start + 40)])) }
            slowest = max(slowest, batch)
        }
    }
    // Debug builds are several times slower than release; the bounds leave room for CI hosts.
    #expect(slowest < .seconds(5), "slowest batch \(slowest)")
    #expect(total < .seconds(60), "whole page \(total)")
    print("150k-character Japanese page: \(total), slowest batch of 40 blocks \(slowest)")
}
