import Foundation

/// Dictionary forms of conjugated Japanese words: 食べました → 食べる, 云った → 云う,
/// 美しかった → 美しい, しています → する.
///
/// The rules are NeoAnki2's own, written from the standard conjugation tables of modern
/// Japanese (godan, ichidan, kuru, and suru verbs, i-adjectives, the copula) and the common
/// auxiliaries that conjugate with them: polite ます, negative ない, ず, ぬ, ん, desire たい,
/// passive and potential (ら)れる, causative (さ)せる, and て-form auxiliaries such as ている,
/// てしまう, and ちゃう. Each step undoes one ending and records the word class the shorter
/// word must belong to, so a candidate is only accepted when a dictionary entry with that part
/// of speech (JMdict's verb and adjective classes) has the candidate spelling.
public enum JapaneseDeinflection {
    /// A possible dictionary form and the word class its entry must have.
    public struct Candidate: Hashable, Sendable {
        public let base: String
        public let wordClass: WordClass
        /// Reached only through a form that is easily mistaken for another word: a bare imperative
        /// (おれ, 居れ) or a bare stem (飛び). Such a candidate never replaces a word's own entries.
        public let weak: Bool
    }

    /// Conjugation classes, named after JMdict's part-of-speech codes.
    public enum WordClass: String, CaseIterable, Sendable {
        case ichidan = "v1"
        case godanU = "v5u", godanK = "v5k", godanG = "v5g", godanS = "v5s", godanT = "v5t"
        case godanN = "v5n", godanB = "v5b", godanM = "v5m", godanR = "v5r"
        /// 行く: 行った and 行って.
        case godanIku = "v5k-s"
        /// いらっしゃる, ござる, なさる: いらっしゃいます.
        case godanAru = "v5aru"
        /// 問う, 請う: 問うた.
        case godanUSpecial = "v5u-s"
        case kuru = "vk"
        case suru = "vs-i"
        /// A noun that takes する: 勉強 (勉強しました).
        case suruNoun = "vs"
        case adjectiveI = "adj-i"
        case copula = "cop"
    }

    /// The word classes of an entry, from its JMdict part-of-speech labels as the pack stores them.
    public static func wordClasses(labels: some Sequence<String>) -> Set<WordClass> {
        var classes: Set<WordClass> = []
        for label in labels {
            if let known = labelClasses[label] { classes.formUnion(known); continue }
            if label.hasPrefix("Godan verb with '"), let ending = label.dropFirst(17).split(separator: "'").first,
               let godan = godanByRomaji[String(ending)] {
                classes.insert(godan)
            }
        }
        return classes
    }

    /// Every dictionary form `word` may be a conjugation of, nearest first. The word itself is
    /// not included; a noun that takes する is listed for 勉強する as well as for 勉強した.
    /// A candidate `isWord` accepts is not undone further: 知れぬ is 知れる, not also 知る
    /// (whose potential 知れる is a verb of its own), and 生まれた is 生まれる, not 生む.
    public static func candidates(of word: String, isWord: (Candidate) -> Bool = { _ in false }) -> [Candidate] {
        guard word.count >= 2, word.count <= 32 else { return [] }
        let hasKanji = word.unicodeScalars.contains(where: isKanji)
        var result: [Candidate] = []
        var positions: [String: Int] = [:]
        func record(_ candidate: Candidate) {
            let key = candidate.base + "\u{1F}" + candidate.wordClass.rawValue
            if let index = positions[key] {
                if result[index].weak, !candidate.weak { result[index] = candidate }
            } else {
                positions[key] = result.count
                result.append(candidate)
            }
        }
        let first = State(text: word, state: .start, weak: false)
        var visited: Set<State> = [first]
        var frontier = [first]
        for _ in 0 ..< 8 where !frontier.isEmpty {
            var next: [State] = []
            for current in frontier {
                guard let last = current.text.last else { continue }
                for rule in (rulesByLastCharacter[last] ?? []) + stemRules where rule.from.contains(current.state) {
                    guard current.text.hasSuffix(rule.inflected),
                          rule.requiresKanji == false || hasKanji else { continue }
                    let base = String(current.text.dropLast(rule.inflected.count)) + rule.base
                    guard base.count >= 2 else { continue }
                    let state = State(text: base, state: rule.to, weak: current.weak || rule.weak)
                    guard visited.insert(state).inserted else { continue }
                    // いい (and かっこいい) conjugates on よ: よく, よかった; いく is not a form of it.
                    if rule.to == .word(.adjectiveI), base.hasSuffix("いい") { continue }
                    if case let .word(wordClass) = rule.to {
                        let candidate = Candidate(base: base, wordClass: wordClass, weak: state.weak)
                        record(candidate)
                        if isWord(candidate) { continue }
                    }
                    next.append(state)
                }
            }
            frontier = next
        }
        // する after a noun: 勉強する, 勉強した, 勉強しています → 勉強.
        for candidate in [Candidate(base: word, wordClass: .suru, weak: false)] + result where candidate.wordClass == .suru {
            guard candidate.base.hasSuffix("する"), candidate.base.count > 2 else { continue }
            record(Candidate(base: String(candidate.base.dropLast(2)), wordClass: .suruNoun, weak: candidate.weak))
        }
        return result
    }

    /// One entry a dictionary lookup of a spelling found, for `dictionaryForms(of:entries:)`.
    public struct Entry: Sendable {
        /// How the entry lists the spelling.
        public enum Match: Sendable {
            /// As its headword or a written variant (して, 二階, である).
            case written
            /// As a reading of a headword written otherwise (した for 下).
            case reading
            /// Only as an attested inflected form (いった under 行く).
            case inflected
        }

        public let canonical: String
        public let match: Match
        /// The entry also lists the spelling as an attested inflected form.
        public let inflected: Bool
        public let classes: Set<WordClass>
        /// Every sense is archaic, rare, slang, or vulgar, or the entry is only an affix or an
        /// auxiliary (なう, まう): a word is read as such an entry only when nothing else fits.
        public let marginal: Bool
        /// JMdict marks a sense as usually written in kana alone.
        public let usuallyKana: Bool

        public init(canonical: String, match: Match, inflected: Bool = false, classes: Set<WordClass>,
                    marginal: Bool = false, usuallyKana: Bool = false) {
            self.canonical = canonical
            self.match = match
            self.inflected = inflected || match == .inflected
            self.classes = classes
            self.marginal = marginal
            self.usuallyKana = usuallyKana
        }

        /// An entry from its senses' JMdict labels.
        public init(canonical: String, match: Match, inflected: Bool = false, senseLabels: [[String]]) {
            let labels = senseLabels.flatMap { $0 }
            let restricted = !senseLabels.isEmpty && senseLabels.allSatisfy { !Set($0).isDisjoint(with: JapaneseDeinflection.marginalLabels) }
            let affix = !labels.contains(where: JapaneseDeinflection.lexicalLabels.contains)
                && labels.contains(where: JapaneseDeinflection.affixLabels.contains)
            self.init(canonical: canonical, match: match, inflected: inflected,
                      classes: JapaneseDeinflection.wordClasses(labels: labels), marginal: restricted || affix,
                      usuallyKana: labels.contains("word usually written using kana alone"))
        }

        var written: Bool { match == .written }
    }

    static let marginalLabels: Set<String> = [
        "archaic", "obsolete term", "rare term", "obscure term", "vulgar expression or word", "Internet slang", "slang",
    ]
    static let affixLabels: Set<String> = ["suffix", "prefix", "auxiliary verb", "auxiliary", "expressions (phrases, clauses, etc.)"]
    /// Labels of words that stand on their own, which an affix label does not make marginal.
    static let lexicalLabels: Set<String> = [
        "transitive verb", "intransitive verb", "adjective (keiyoushi)", "adjective (keiyoushi) - yoi/ii class", "copula",
    ]

    /// The dictionary forms of a conjugated `word`, or nil when it is not a conjugation of a
    /// dictionary verb or adjective and the entries that list its spelling apply as they are.
    /// `entries` looks up one spelling.
    ///
    /// - A word the dictionary lists as written (して, 二階, 腰を抜かす), or as the reading of a word
    ///   usually written in kana (つける for 付ける, そうして for 然うして), is not undone further.
    /// - Otherwise the verbs and adjectives it is a conjugation of, checked against each entry's
    ///   part of speech, replace entries that only share its reading: した → する, not 下 or 舌.
    /// - Among several candidates, ordinary words outrank archaic, rare, slang, or affix-only
    ///   entries (なって → 成る, not the suffix なう), and an entry written as the candidate
    ///   outranks entries only read that way (であった → である, not 出会う).
    /// - Kana conjugations of homophones stay ambiguous: いた lists 居る, 射る, and 鋳る.
    public static func dictionaryForms(of word: String, entries: (String) -> [Entry]) -> [String]? {
        let own = entries(word)
        // A kana spelling that is the usual way to write a word of its own (そうして for 然うして)
        // is that word, as one written that way would be.
        guard !own.contains(where: { $0.written || ($0.match == .reading && $0.usuallyKana) }) else { return nil }
        let readings = own.filter { $0.match == .reading }
        func matching(_ candidate: Candidate) -> [Entry] {
            entries(candidate.base).filter { $0.classes.contains(candidate.wordClass) }
        }
        let candidates = candidates(of: word) { !matching($0).isEmpty }.filter { readings.isEmpty || !$0.weak }
        var found = candidates.flatMap(matching)
        // A kana word that some entry reads as (おれ, そうして) is only read as a conjugation of a
        // verb or adjective usually written in kana (した → 為る, いた → 居る, きた → 来る).
        guard !found.isEmpty, readings.isEmpty || found.contains(where: { $0.written || $0.usuallyKana }) else { return nil }
        if found.contains(where: { !$0.marginal }) { found = found.filter { !$0.marginal } }
        if found.contains(where: \.written) { found = found.filter(\.written) }
        var forms: [String] = []
        var seen: Set<String> = []
        for entry in found + own.filter(\.inflected) where seen.insert(entry.canonical).inserted { forms.append(entry.canonical) }
        return forms
    }

    // MARK: - Rules

    enum Step: Hashable {
        /// The word as written, before any rule.
        case start
        /// A dictionary form of this class, which may itself be the ending of a longer chain.
        case word(WordClass)
        /// The polite auxiliary ます in one of its forms.
        case masu
        /// A て-form (食べて, 読んで), which て-form auxiliaries attach to.
        case te
    }

    private struct State: Hashable {
        let text: String
        let state: Step
        let weak: Bool
    }

    struct Rule {
        let inflected: String
        let base: String
        let from: Set<Step>
        let to: Step
        /// The bare continuative stem (飛び, 云い) is only read as a verb when written with a kanji.
        let requiresKanji: Bool
        /// See `Candidate.weak`.
        let weak: Bool
    }

    private static let labelClasses: [String: Set<WordClass>] = [
        "Ichidan verb": [.ichidan],
        "Ichidan verb - kureru special class": [.ichidan],
        "Godan verb - Iku/Yuku special class": [.godanIku],
        "Godan verb - -aru special class": [.godanAru, .godanR],
        "Godan verb with 'u' ending (special class)": [.godanUSpecial],
        "Godan verb with 'ru' ending (irregular verb)": [.godanR],
        "Kuru verb - special class": [.kuru],
        "suru verb - included": [.suru],
        // 愛する: 愛さない and 愛しない, 愛します.
        "suru verb - special class": [.suru, .godanS],
        "noun or participle which takes the aux. verb suru": [.suruNoun],
        "adjective (keiyoushi)": [.adjectiveI],
        "adjective (keiyoushi) - yoi/ii class": [.adjectiveI],
        "auxiliary adjective": [.adjectiveI],
        "copula": [.copula],
    ]

    private static let godanByRomaji: [String: WordClass] = [
        "u": .godanU, "ku": .godanK, "gu": .godanG, "su": .godanS, "tsu": .godanT,
        "nu": .godanN, "bu": .godanB, "mu": .godanM, "ru": .godanR,
    ]

    /// The stems of one verb class: the dictionary ending they replace and the forms that
    /// precede each kind of ending (mizenkei, ren'youkei, kateikei/imperative, volitional,
    /// and the て and た forms).
    private struct Stems {
        let wordClass: WordClass
        let ending: String
        let negative: String
        let continuative: String
        let conditional: String
        let imperative: [String]
        let volitional: [String]
        let te: String
        let ta: String
        let passive: String
        let causative: String
        let potential: String?
        let suruIrregular: Bool
    }

    private static func godan(_ wordClass: WordClass, _ ending: String, _ row: String, te: String, ta: String) -> Stems {
        let kana = Array(row).map(String.init)
        let negative = kana[0], continuative = kana[1], e = kana[2], o = kana[3]
        return Stems(wordClass: wordClass, ending: ending, negative: negative, continuative: continuative,
                     conditional: e + "ば", imperative: [e], volitional: [o + "う"], te: te, ta: ta,
                     passive: negative + "れる", causative: negative + "せる", potential: e + "る", suruIrregular: false)
    }

    private static let verbs: [Stems] = {
        var list = [
            godan(.godanU, "う", "わいえお", te: "って", ta: "った"),
            godan(.godanK, "く", "かきけこ", te: "いて", ta: "いた"),
            godan(.godanG, "ぐ", "がぎげご", te: "いで", ta: "いだ"),
            godan(.godanS, "す", "さしせそ", te: "して", ta: "した"),
            godan(.godanT, "つ", "たちてと", te: "って", ta: "った"),
            godan(.godanN, "ぬ", "なにねの", te: "んで", ta: "んだ"),
            godan(.godanB, "ぶ", "ばびべぼ", te: "んで", ta: "んだ"),
            godan(.godanM, "む", "まみめも", te: "んで", ta: "んだ"),
            godan(.godanR, "る", "らりれろ", te: "って", ta: "った"),
            godan(.godanIku, "く", "かきけこ", te: "って", ta: "った"),
            godan(.godanUSpecial, "う", "わいえお", te: "うて", ta: "うた"),
        ]
        list.append(Stems(wordClass: .godanAru, ending: "る", negative: "ら", continuative: "い", conditional: "れば",
                          imperative: ["い"], volitional: ["ろう"], te: "って", ta: "った",
                          passive: "られる", causative: "らせる", potential: nil, suruIrregular: false))
        list.append(Stems(wordClass: .ichidan, ending: "る", negative: "", continuative: "", conditional: "れば",
                          imperative: ["ろ", "よ"], volitional: ["よう"], te: "て", ta: "た",
                          passive: "られる", causative: "させる", potential: "れる", suruIrregular: false))
        for (ending, prefix) in [("くる", ""), ("来る", "来"), ("來る", "來")] {
            let kana = prefix.isEmpty
            list.append(Stems(wordClass: .kuru, ending: ending, negative: kana ? "こ" : prefix,
                              continuative: kana ? "き" : prefix, conditional: (kana ? "く" : prefix) + "れば",
                              imperative: [(kana ? "こ" : prefix) + "い"], volitional: [(kana ? "こ" : prefix) + "よう"],
                              te: (kana ? "き" : prefix) + "て", ta: (kana ? "き" : prefix) + "た",
                              passive: (kana ? "こ" : prefix) + "られる", causative: (kana ? "こ" : prefix) + "させる",
                              potential: nil, suruIrregular: false))
        }
        list.append(Stems(wordClass: .suru, ending: "する", negative: "し", continuative: "し", conditional: "すれば",
                          imperative: ["しろ", "せよ"], volitional: ["しよう"], te: "して", ta: "した",
                          passive: "される", causative: "させる", potential: nil, suruIrregular: true))
        return list
    }()

    static let rules: [Rule] = {
        var rules: [Rule] = []
        func add(_ inflected: String, _ base: String, from: Set<Step> = [.start], to: Step, kanji: Bool = false, weak: Bool = false) {
            rules.append(Rule(inflected: inflected, base: base, from: from, to: to, requiresKanji: kanji, weak: weak || kanji))
        }
        let adjective = Step.word(.adjectiveI)
        let ichidan = Step.word(.ichidan)
        for verb in verbs {
            let to = Step.word(verb.wordClass)
            let (base, negative, continuative) = (verb.ending, verb.negative, verb.continuative)
            // Negative: 行かない (an i-adjective), 行かず, 行かずに, 知らぬ, 分からん.
            add(negative + "ない", base, from: [.start, adjective], to: to)
            for ending in ["ず", "ずに", "ぬ", "ん"] where !verb.suruIrregular {
                add(negative + ending, base, to: to)
            }
            if verb.suruIrregular {
                for ending in ["せず", "せずに", "せぬ", "せん"] { add(ending, base, to: to) }
            }
            // Passive, causative, causative-passive, and potential conjugate as ichidan verbs.
            add(verb.passive, base, from: [.start, ichidan], to: to)
            add(verb.causative, base, from: [.start, ichidan], to: to)
            if !verb.suruIrregular, verb.wordClass != .ichidan, verb.wordClass != .kuru, verb.wordClass != .godanAru {
                add(negative + "される", base, from: [.start, ichidan], to: to)
            }
            if let potential = verb.potential { add(potential, base, from: [.start, ichidan], to: to) }
            // Polite ます, desire たい, and other endings on the continuative stem.
            add(continuative + "ます", base, from: [.start, .masu], to: to)
            add(continuative + "たい", base, from: [.start, adjective], to: to)
            add(continuative + "たがる", base, from: [.start, .word(.godanR)], to: to)
            add(continuative + "すぎる", base, from: [.start, ichidan], to: to)
            for ending in ["やすい", "にくい", "がたい"] { add(continuative + ending, base, from: [.start, adjective], to: to) }
            for ending in ["ながら", "つつ", "そう", "なさい"] { add(continuative + ending, base, to: to) }
            // The bare continuative (飛び, 云い, 食べ) joins clauses in written Japanese.
            add(continuative, base, to: to, kanji: true)
            // て and た forms: 食べて, 読んだ, 行ったら, 書いたり, 来ても.
            add(verb.te, base, from: [.start, .te], to: to)
            add(verb.ta, base, to: to)
            for ending in ["ら", "り"] { add(verb.ta + ending, base, to: to) }
            add(verb.te + "も", base, to: to)
            // Conditional, imperative, volitional, and negative volitional.
            add(verb.conditional, base, to: to)
            for form in verb.imperative { add(form, base, to: to, weak: true) }
            for form in verb.volitional { add(form, base, to: to) }
            add(base + "まい", base, to: to)
            if verb.wordClass == .ichidan || verb.suruIrregular { add(negative + "まい", base, to: to) }
        }
        // ます in its own forms: ました, ません, ませんでした, ましょう, まして, ませ.
        for ending in ["ました", "ません", "ませんでした", "ましょう", "まして", "ませ", "ますれば"] {
            add(ending, "ます", to: .masu)
        }
        // て-form auxiliaries: ている (and contracted てる), ておく (とく), てしまう (ちゃう), てある, ておる.
        for (te, contracted) in [("て", "ち"), ("で", "じ")] {
            add(te + "いる", te, from: [.start, ichidan], to: .te)
            add(te + "る", te, from: [.start, ichidan], to: .te)
            add(te + "おる", te, from: [.start, .word(.godanR)], to: .te)
            add(te + "おく", te, from: [.start, .word(.godanK)], to: .te)
            add((te == "て" ? "と" : "ど") + "く", te, from: [.start, .word(.godanK)], to: .te)
            add(te + "しまう", te, from: [.start, .word(.godanU)], to: .te)
            add(contracted + "ゃう", te, from: [.start, .word(.godanU)], to: .te)
            add(contracted + "まう", te, from: [.start, .word(.godanU)], to: .te)
            add(te + "ある", te, from: [.start, .word(.godanR)], to: .te)
        }
        // i-adjectives: 美しく, 美しくて, 美しかった, 美しくない, 美しければ, 美しすぎる, 美しき.
        for ending in ["く", "くて", "かった", "ければ", "かったら", "かったり", "かろう", "くても", "そう"] {
            add(ending, "い", to: adjective)
        }
        add("くない", "い", from: [.start, adjective], to: adjective)
        // The classical attributive 美しき, 大き (in 大きな) when written with a kanji.
        add("き", "い", to: adjective, kanji: true)
        add("すぎる", "い", from: [.start, ichidan], to: adjective)
        add("がる", "い", from: [.start, .word(.godanR)], to: adjective)
        // ない's own forms: 行かないで, 行かなきゃ, 行かなくちゃ.
        for ending in ["ないで", "なきゃ", "なくちゃ", "なけりゃ"] { add(ending, "ない", to: adjective) }
        // The copula: だった, だろう, でした, でしょう.
        for (ending, base) in [("だった", "だ"), ("だろう", "だ"), ("だったら", "だ"), ("でした", "です"), ("でしょう", "です")] {
            add(ending, base, to: .word(.copula))
        }
        return rules
    }()

    private static let rulesByLastCharacter: [Character: [Rule]] = Dictionary(grouping: rules.filter { !$0.inflected.isEmpty }) {
        $0.inflected.last!
    }
    /// Rules that only add an ending: the ichidan continuative 食べ → 食べる.
    private static let stemRules = rules.filter(\.inflected.isEmpty)

    private static func isKanji(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400 ... 0x4DBF, 0x4E00 ... 0x9FFF, 0xF900 ... 0xFAFF, 0x20000 ... 0x2FA1F, 0x3005: true
        default: false
        }
    }
}
