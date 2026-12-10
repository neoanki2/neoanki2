import NeoAnkiVocabularyKit
import Testing

// Japanese conjugations undone by NeoAnki2's own rules and checked against JMdict part-of-speech
// labels. The words come from the reading corpus (Botchan, Rashomon, Takekurabe).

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

@Test func japaneseDictionaryFormsAreCheckedAgainstPartOfSpeech() {
    typealias Entry = JapaneseDeinflection.Entry
    let godanRu = "Godan verb with 'ru' ending", verb = "intransitive verb"
    let dictionary: [String: [Entry]] = [
        "食べる": [Entry(canonical: "食べる", match: .written, senseLabels: [["Ichidan verb", "transitive verb"]])],
        "云う": [Entry(canonical: "云う", match: .written, senseLabels: [["Godan verb with 'u' ending", verb]])],
        "知れる": [Entry(canonical: "知れる", match: .written, senseLabels: [["Ichidan verb", verb]])],
        "知る": [Entry(canonical: "知る", match: .written, senseLabels: [[godanRu, "transitive verb"]])],
        "する": [Entry(canonical: "為る", match: .written, senseLabels: [["suru verb - included", "word usually written using kana alone"]])],
        "した": [Entry(canonical: "下", match: .reading, senseLabels: [["noun (common) (futsuumeishi)"]]),
                 Entry(canonical: "舌", match: .reading, senseLabels: [["noun (common) (futsuumeishi)"]])],
        "なる": [Entry(canonical: "成る", match: .reading, senseLabels: [[godanRu, verb]])],
        "なう": [Entry(canonical: "なう", match: .written, senseLabels: [["Godan verb with 'u' ending", "suffix"]])],
        "おれ": [Entry(canonical: "俺", match: .reading, senseLabels: [["pronoun"]])],
        "おる": [Entry(canonical: "居る", match: .reading, senseLabels: [[godanRu, verb, "word usually written using kana alone"]])],
        "二階": [Entry(canonical: "二階", match: .written, senseLabels: [["noun (common) (futsuumeishi)"]])],
        "つける": [Entry(canonical: "付ける", match: .reading, senseLabels: [["Ichidan verb", "transitive verb", "word usually written using kana alone"]])],
        "つく": [Entry(canonical: "付く", match: .reading, senseLabels: [["Godan verb with 'ku' ending", verb, "word usually written using kana alone"]])],
        "勉強": [Entry(canonical: "勉強", match: .written, senseLabels: [["noun or participle which takes the aux. verb suru"]])],
    ]
    let forms = { (word: String) in JapaneseDeinflection.dictionaryForms(of: word) { dictionary[$0] ?? [] } }
    #expect(forms("食べました") == ["食べる"])
    #expect(forms("食べさせられなかった") == ["食べる"])
    #expect(forms("云った") == ["云う"])
    // The first verb reached wins: 知れぬ is the negative of 知れる, not of 知る.
    #expect(forms("知れぬ") == ["知れる"])
    // A verb replaces nouns that only share the reading: した → する (為る), not 下 or 舌.
    #expect(forms("した") == ["為る"])
    // An ordinary verb outranks a suffix: なって → 成る, not なう.
    #expect(forms("なって") == ["成る"])
    #expect(forms("勉強しました") == ["勉強"])
    // A word with its own entry keeps it: 二階, and おれ (俺), which only a bare imperative of おる would undo.
    #expect(forms("二階") == nil)
    #expect(forms("おれ") == nil)
    // A kana spelling that is the usual way to write a word of its own keeps it: つける is 付ける,
    // not the potential of 付く. つけた is still a conjugation of 付ける.
    #expect(forms("つける") == nil)
    #expect(forms("つけた") == ["付ける"])
    // No dictionary verb behind the ending.
    #expect(forms("走った") == nil)
}
