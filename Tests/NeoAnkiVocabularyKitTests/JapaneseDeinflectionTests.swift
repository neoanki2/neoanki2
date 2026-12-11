@testable import NeoAnkiVocabularyKit
import Testing

// Japanese conjugations undone by NeoAnki2's own rules, and word classes read from JMdict
// part-of-speech labels. The words come from the reading corpus (Botchan, Rashomon, Takekurabe).
// How the candidates are checked against real JMdict entries and ranked is tested on the corpus
// pack in `readerScenarioResolvesJapaneseConjugations`, with and without pack frequencies.

private func has(_ word: String, _ base: String, _ wordClass: JapaneseDeinflection.WordClass) -> Bool {
    JapaneseDeinflection.candidates(of: word).contains { $0.base == base && $0.wordClass == wordClass }
}

@Test func japaneseConjugationsReachTheirDictionaryForms() {
    #expect(has("云った", "云う", .godanU))
    #expect(has("食べました", "食べる", .ichidan))
    #expect(has("食べさせられなかった", "食べる", .ichidan))
    #expect(has("抜かした", "抜かす", .godanS))
    #expect(has("死んだ", "死ぬ", .godanN))
    #expect(has("行った", "行く", .godanIku))
    #expect(has("飛び降りて", "飛び降りる", .ichidan))
    #expect(has("美しかった", "美しい", .adjectiveI))
    #expect(has("来なかった", "来る", .kuru))
    #expect(has("しています", "する", .suru))
    #expect(has("勉強しました", "勉強", .suruNoun))
    #expect(has("忘れてしまった", "忘れる", .ichidan))
    #expect(has("使えぬ", "使える", .ichidan))
    #expect(has("見たくない", "見る", .ichidan))
    #expect(has("よかった", "よい", .adjectiveI))
    #expect(!has("いく", "いい", .adjectiveI), "いい conjugates on よ: よく, not いく.")
    // The copula conjugates too: だろう and だった are だ.
    #expect(has("だろう", "だ", .copula))
    #expect(has("だった", "だ", .copula))
    #expect(has("すれば", "する", .suru))
    // Spoken and written endings from the corpus: 白くって (白い), さびれ方 (the way it decayed).
    #expect(has("白くって", "白い", .adjectiveI))
    #expect(has("さびれ方", "さびれる", .ichidan))
    // A bare continuative in kana is a weak reading (はずし → はずす); an ichidan stem is not read.
    #expect(JapaneseDeinflection.candidates(of: "はずし").contains { $0.base == "はずす" && $0.wordClass == .godanS && $0.weak })
    #expect(!JapaneseDeinflection.candidates(of: "たべ").contains { $0.base == "たべる" })
    // Not conjugations: too short, or no ending the rules know.
    #expect(JapaneseDeinflection.candidates(of: "た").isEmpty)
    #expect(JapaneseDeinflection.candidates(of: "ラーメン").isEmpty)
    // A kanji word may be a bare stem (飛び降り of 飛び降りる); such guesses are weak and need a verb entry.
    #expect(JapaneseDeinflection.candidates(of: "二階").allSatisfy { $0.weak })
}

@Test func japaneseWordClassesComeFromJMdictLabels() {
    #expect(JapaneseDeinflection.wordClasses(labels: ["Godan verb with 'ku' ending", "transitive verb"]) == [.godanK])
    #expect(JapaneseDeinflection.wordClasses(labels: ["Ichidan verb", "intransitive verb"]) == [.ichidan])
    #expect(JapaneseDeinflection.wordClasses(labels: ["noun (common) (futsuumeishi)"]).isEmpty)
    #expect(JapaneseDeinflection.wordClasses(labels: ["suru verb - special class"]) == [.suru, .godanS])
}

@Test func japaneseEntryLabelsMarkMarginalPhraseAndAuxiliaryEntries() {
    typealias Entry = JapaneseDeinflection.Entry
    // Labels as JMdict gives them for real entries: the suffix ない, the expression 来た, the
    // auxiliary れる, the copula です, and 又, an adverb with a prefix sense.
    let suffix = Entry(canonical: "ない", match: .written, senseLabels: [["suffix", "adjective (keiyoushi)"]])
    #expect(suffix.marginal && !suffix.phrase)
    let expression = Entry(canonical: "来た", match: .written, senseLabels: [["expressions (phrases, clauses, etc.)", "interjection (kandoushi)"]])
    #expect(expression.phrase && !expression.marginal)
    let auxiliary = Entry(canonical: "れる", match: .written, senseLabels: [["auxiliary verb", "Ichidan verb"]])
    #expect(auxiliary.auxiliary && auxiliary.marginal)
    let copula = Entry(canonical: "です", match: .written, senseLabels: [["copula", "auxiliary verb"]])
    #expect(!copula.auxiliary && !copula.marginal && copula.classes.contains(.copula))
    let adverb = Entry(canonical: "又", match: .written, senseLabels: [["adverb (fukushi)"], ["prefix"]])
    #expect(!adverb.marginal)
    let poetic = Entry(canonical: "鳴る", match: .written, senseLabels: [["Godan verb with 'ru' ending", "poetical term"]])
    #expect(poetic.marginal && poetic.archaic)
    // An entry only archaic does not stop 出ずに from being 出る; an affix such as ません does.
    let classical = Entry(canonical: "出ず", match: .written, senseLabels: [["Nidan verb (lower class) with 'dzu' ending", "archaic"]])
    #expect(classical.marginal && classical.archaic)
    let polite = Entry(canonical: "ません", match: .written, senseLabels: [["polite (teineigo) language", "suffix"]])
    #expect(polite.marginal && !polite.archaic)
}


@Test
func japaneseCorpusCountsRankHomophonesAndPriorityScoresStayCapped() {
    typealias Entry = JapaneseDeinflection.Entry
    // BCCWJ counts: 付く, used 44,047 times, before 吐く (1,471), though JMdict marks 吐く
    // usually kana when read つく.
    let counted = [Entry(canonical: "吐く", match: .reading, classes: [.godanK], usuallyKana: true, frequency: 1471),
                   Entry(canonical: "付く", match: .reading, classes: [.godanK], frequency: 44047)]
    #expect(JapaneseDeinflection.ranked(counted, for: "つく").map(\.canonical) == ["付く", "吐く"])
    // Priority scores (older packs) are capped at one first-tier tag, so the kana mark decides.
    let scored = [Entry(canonical: "吐く", match: .reading, classes: [.godanK], usuallyKana: true, frequency: 8),
                  Entry(canonical: "付く", match: .reading, classes: [.godanK], frequency: 60)]
    #expect(JapaneseDeinflection.ranked(scored, for: "つく").map(\.canonical) == ["吐く", "付く"])
    // 履く (3,145) dominates 排他 (350) and 歯痛; a priority score never dominates.
    let readings = [Entry(canonical: "排他", match: .reading, senseLabels: [["noun (common) (futsuumeishi)"]], frequency: 350)]
    #expect(JapaneseDeinflection.dominates([Entry(canonical: "履く", match: .inflected, classes: [.godanK], frequency: 3145)], readings))
    #expect(!JapaneseDeinflection.dominates([Entry(canonical: "履く", match: .inflected, classes: [.godanK], frequency: 80)], []))
}

@Test
func japaneseKanaReadingsOfNounsAndLongerDictionaryForms() {
    typealias Entry = JapaneseDeinflection.Entry
    let noun = ["noun (common) (futsuumeishi)"], suruNoun = noun + ["noun or participle which takes the aux. verb suru"]
    // BCCWJ counts 親 however it is written; a noun not usually written in kana seldom is, so the
    // interjection おや comes first.
    let oya = [Entry(canonical: "親", match: .reading, senseLabels: [noun], frequency: 14637),
               Entry(canonical: "おや", match: .written, senseLabels: [["interjection (kandoushi)"]], frequency: 853)]
    #expect(JapaneseDeinflection.ranked(oya, for: "おや").map(\.canonical) == ["おや", "親"])
    // A noun that takes する is a Sino-Japanese compound, seldom written in kana: きのう is 昨日.
    let kinou = [Entry(canonical: "機能", match: .reading, senseLabels: [suruNoun], frequency: 18949),
                 Entry(canonical: "昨日", match: .reading, senseLabels: [noun + ["adverb (fukushi)"]], frequency: 11912)]
    #expect(JapaneseDeinflection.ranked(kinou, for: "きのう").map(\.canonical) == ["昨日", "機能"])
    // A verb's count covers all its forms, and numerals are often written in kana: みつ is 三つ.
    let mitsu = [Entry(canonical: "満つ", match: .reading, senseLabels: [["Godan verb with 'tsu' ending"]], frequency: 849),
                 Entry(canonical: "三つ", match: .reading, senseLabels: [["numeric"], noun], frequency: 644)]
    #expect(JapaneseDeinflection.ranked(mitsu, for: "みつ").first?.canonical == "三つ")
    // A verb that lists とき only as its bare stem follows the noun read so.
    let toki: [String: [Entry]] = [
        "とき": [Entry(canonical: "解く", match: .inflected, senseLabels: [["Godan verb with 'ku' ending"]], frequency: 2078, examples: 4),
                Entry(canonical: "時", match: .reading, senseLabels: [noun, noun + ["adverb (fukushi)"]], frequency: 162023)],
        "とく": [Entry(canonical: "解く", match: .reading, senseLabels: [["Godan verb with 'ku' ending"]], frequency: 2078)],
    ]
    #expect(JapaneseDeinflection.dictionaryForms(of: "とき") { toki[$0] ?? [] }?.first == "時")
    // An adverb read so is not replaced by a commoner verb's て-form: たいして is 大して.
    let taishite: [String: [Entry]] = [
        "たいして": [Entry(canonical: "大して", match: .reading, senseLabels: [["adverb (fukushi)"]], frequency: 1299)],
        "たいする": [Entry(canonical: "対する", match: .reading, senseLabels: [["suru verb - special class"]], frequency: 69928)],
    ]
    #expect(JapaneseDeinflection.dictionaryForms(of: "たいして") { taishite[$0] ?? [] }?.first == "大して")
    // 動かされて is the passive of 動かす before the causative passive of 動く, used only 2.4 times as
    // often; 飲まされた is the causative passive of 飲む, used 112 times as often as 飲ます. Both stay listed.
    let entries: [String: [Entry]] = [
        "動く": [Entry(canonical: "動く", match: .written, classes: [.godanK], frequency: 12498)],
        "動かす": [Entry(canonical: "動かす", match: .written, classes: [.godanS], frequency: 5272)],
        "飲む": [Entry(canonical: "飲む", match: .written, classes: [.godanM], frequency: 20563)],
        "飲ます": [Entry(canonical: "飲ます", match: .written, classes: [.godanS], frequency: 183)],
    ]
    #expect(JapaneseDeinflection.dictionaryForms(of: "動かされて") { entries[$0] ?? [] } == ["動かす", "動く"])
    #expect(JapaneseDeinflection.dictionaryForms(of: "飲まされた") { entries[$0] ?? [] } == ["飲む", "飲ます"])
}
