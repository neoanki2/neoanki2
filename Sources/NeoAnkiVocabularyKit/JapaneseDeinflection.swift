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
        /// Reached only through the short causative passive (動かされる from 動く), which is also the
        /// passive of a verb in す (動かす); `dictionaryForms(of:entries:)` ranks the two.
        public var causativePassive = false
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
                if result[index].causativePassive, !candidate.causativePassive, result[index].weak == candidate.weak {
                    result[index] = candidate
                }
            } else {
                positions[key] = result.count
                result.append(candidate)
            }
        }
        let first = State(text: word, state: .start, weak: false, causativePassive: false)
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
                    // The copula だ is the one dictionary form of a single character.
                    guard base.count >= 2 || rule.to == .word(.copula) else { continue }
                    let state = State(text: base, state: rule.to, weak: current.weak || rule.weak,
                                      causativePassive: current.causativePassive || rule.causativePassive)
                    guard visited.insert(state).inserted else { continue }
                    // いい (and かっこいい) conjugates on よ: よく, よかった; いく is not a form of it.
                    if rule.to == .word(.adjectiveI), base.hasSuffix("いい") { continue }
                    if case let .word(wordClass) = rule.to {
                        let candidate = Candidate(base: base, wordClass: wordClass, weak: state.weak,
                                                  causativePassive: state.causativePassive)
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
            record(Candidate(base: String(candidate.base.dropLast(2)), wordClass: .suruNoun, weak: candidate.weak,
                             causativePassive: candidate.causativePassive))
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
        /// The spelling is the entry's headword, not one of its variants (行く for 行った, not 遣る
        /// through its variant 行る).
        public let headword: Bool
        /// The entry also lists the spelling as an attested inflected form (from its examples).
        public let inflected: Bool
        public let classes: Set<WordClass>
        /// Every sense is archaic, rare, slang, or vulgar, or the entry is only an affix or an
        /// auxiliary (なう, まう): a word is read as such an entry only when nothing else fits.
        public let marginal: Bool
        /// Every sense is archaic, rare, slang, or vulgar (出ず, the classical 出る): unlike an affix,
        /// such an entry does not stop a conjugation from being undone.
        public let archaic: Bool
        /// Every sense is an auxiliary (れる, てく): a conjugation of one is an ending, not a word.
        public let auxiliary: Bool
        /// JMdict marks a sense as usually written in kana alone.
        public let usuallyKana: Bool
        /// How many senses JMdict marks so: 6 for 有る, 1 for 会う.
        public let usuallyKanaSenses: Int
        /// Every sense is an expression, interjection, or prenominal use (来た "here goes!",
        /// 困った, 飛んで "zero"): such an entry does not stop a conjugation from being undone.
        public let phrase: Bool
        /// How often the word is used, from the pack's frequency column: its count in the BCCWJ
        /// corpus (付く 44,047, 吐く read つく 1,471), or in older packs JMdict's priority score
        /// (at most `priorityScoreLimit`); nil in packs built without either.
        public let frequency: Double?
        /// How much the dictionary says about the entry: its senses and their examples.
        public let senses: Int
        public let examples: Int
        /// Inflected forms the entry lists from its examples (立った, 立っている).
        public let attestations: Int
        /// Some sense is a noun (時, 機能), and none is a numeral (三つ).
        public var noun = false

        public init(canonical: String, match: Match, inflected: Bool = false, classes: Set<WordClass>,
                    marginal: Bool = false, archaic: Bool = false, auxiliary: Bool = false, usuallyKana: Bool = false, usuallyKanaSenses: Int? = nil, phrase: Bool = false,
                    frequency: Double? = nil, senses: Int = 1, examples: Int = 0, attestations: Int = 0, headword: Bool? = nil) {
            self.canonical = canonical
            self.match = match
            self.headword = headword ?? (match == .written)
            self.inflected = inflected || match == .inflected
            self.classes = classes
            self.marginal = marginal || archaic || auxiliary
            self.archaic = archaic
            self.auxiliary = auxiliary
            self.usuallyKana = usuallyKana
            self.usuallyKanaSenses = usuallyKanaSenses ?? (usuallyKana ? 1 : 0)
            self.phrase = phrase
            self.frequency = frequency
            self.senses = senses
            self.examples = examples
            self.attestations = attestations
        }

        /// An entry from its senses' JMdict labels.
        public init(canonical: String, match: Match, inflected: Bool = false, senseLabels: [[String]],
                    frequency: Double? = nil, examples: Int = 0, attestations: Int = 0, headword: Bool? = nil) {
            let labels = senseLabels.flatMap { $0 }
            let restricted = !senseLabels.isEmpty && senseLabels.allSatisfy { !Set($0).isDisjoint(with: JapaneseDeinflection.marginalLabels) }
            // An affix in every sense (ない the suffix, なう); 又 is an adverb that is also a prefix.
            let affix = !senseLabels.isEmpty && senseLabels.allSatisfy { sense in
                !sense.contains("copula") && sense.contains(where: JapaneseDeinflection.affixLabels.contains)
            }
            let phrase = !senseLabels.isEmpty && senseLabels.allSatisfy { !Set($0).isDisjoint(with: JapaneseDeinflection.phraseLabels) }
            self.init(canonical: canonical, match: match, inflected: inflected,
                      classes: JapaneseDeinflection.wordClasses(labels: labels), marginal: affix, archaic: restricted,
                      auxiliary: !senseLabels.isEmpty && !labels.contains("copula")
                          && senseLabels.allSatisfy { $0.contains { $0.hasPrefix("auxiliary") } },
                      usuallyKana: labels.contains("word usually written using kana alone"),
                      usuallyKanaSenses: senseLabels.filter { $0.contains("word usually written using kana alone") }.count,
                      phrase: phrase,
                      frequency: frequency, senses: senseLabels.count, examples: examples,
                      attestations: attestations, headword: headword)
            noun = labels.contains { $0.hasPrefix("noun") } && !labels.contains("numeric")
        }

        var written: Bool { match == .written }
    }

    static let marginalLabels: Set<String> = [
        "archaic", "obsolete term", "rare term", "poetical term", "obscure term", "vulgar expression or word", "Internet slang", "slang",
    ]
    static let affixLabels: Set<String> = ["suffix", "prefix", "auxiliary verb", "auxiliary"]
    /// Labels of entries that are phrases or particles rather than words of their own; the
    /// particle たって ("even if") does not hide 立つ.
    static let phraseLabels: Set<String> = [
        "expressions (phrases, clauses, etc.)", "interjection (kandoushi)", "noun or verb acting prenominally",
        "particle",
    ]

    /// The most forms a word maps to.
    public static let maximumForms = 8

    /// The dictionary forms of `word`, best first; nil when no entry lists it or any form it
    /// conjugates from, and empty when it is a conjugation ending on its own. `entries` looks up one spelling.
    ///
    /// - A word the dictionary lists as written (して, 二階, 腰を抜かす), or as the reading of a word
    ///   usually written in kana (つける for 付ける, そうして for 然うして) or of a verb in がる
    ///   (こわがる for 怖がる), is not undone further.
    ///   Entries that are only expressions or interjections do not count: 来た is 来る first,
    ///   then the interjection 来た. Nor do entries that are only archaic or rare: 出ず is 出る
    ///   first, then the classical verb 出ず.
    /// - A kana spelling an entry's examples attest is listed after the forms found
    ///   (とまっている: 止まる, …, とまっている).
    /// - Otherwise the verbs and adjectives it is a conjugation of, checked against each entry's
    ///   part of speech, replace entries that only share its reading: した → する, not 下 or 舌.
    /// - Among several candidates, ordinary words outrank archaic, rare, slang, or affix-only
    ///   entries (なって → 成る, not the suffix なう), and an entry written as the candidate
    ///   outranks entries only read that way (であった → である, not 出会う).
    /// - The copula is only the copula: だ is だ, not 駄 or 打.
    /// - Homophones are ordered by `ranked(_:for:)`: いた is 居る, then 射る and 鋳る.
    public static func dictionaryForms(of word: String, entries: (String) -> [Entry]) -> [String]? {
        let own = entries(word)
        let copula = own.filter { $0.written && $0.classes.contains(.copula) }
        if !copula.isEmpty { return forms(ranked(copula, for: word)) }
        // A kana spelling that is the usual way to write a word of its own (そうして for 然うして)
        // is that word, as one written that way would be.
        // A kanji spelling listed only as a variant (見え for 見栄) is also read as a conjugation:
        // 見え is first the stem of 見える, which is written so.
        let kanji = word.unicodeScalars.contains(where: isKanji)
        // So is a kana word that an entry's examples attest as its conjugation (たって for 経つ),
        // even when a word usually written in kana reads so too (達て).
        let attested = own.contains(where: \.inflected)
        // Nor do entries that are only archaic or rare (出ず, the classical 出る): 出ずに is 出る first.
        // So is the reading of a verb in がる, which JMdict lists as a word of its own: こわがる is
        // 怖がる, not 怖い with がる. (Other kana verb readings are often fragments: しく, きそう.)
        let listed = own.contains { !$0.phrase && !$0.archaic && (($0.written && ($0.headword || !kanji))
            || ($0.match == .reading && $0.usuallyKana && !attested)
            || ($0.match == .reading && !kanji && word.hasSuffix("がる") && $0.classes.contains(.godanR))) }
        // In kana, an expression written that way (こった for ことだ) is read as such unless the
        // conjugation is of a word usually written in kana too.
        let kana = !word.unicodeScalars.contains(where: isKanji)
        let readings = own.filter { ($0.match == .reading && !$0.phrase) || (kana && $0.phrase && $0.written) }
        func matching(_ candidate: Candidate) -> [Entry] {
            entries(candidate.base).filter { $0.classes.contains(candidate.wordClass) }
        }
        var found: [Entry] = []
        var shortCausative: Set<String> = []
        // A verb that lists the word as an inflection only as its bare stem (とき for 解く, from
        // 解き方) is such a weak reading too: it follows the word's own entries (時).
        let every = !listed || (kana && own.contains { $0.match == .inflected }) ? candidates(of: word) { !matching($0).isEmpty } : []
        let stemOnly = Set(every.filter(\.weak).flatMap(matching).map(\.canonical))
            .subtracting(every.filter { !$0.weak }.flatMap(matching).map(\.canonical))
        if !listed {
            let candidates = every.filter { readings.isEmpty || !$0.weak }
            found = candidates.flatMap(matching)
            let plain = Set(candidates.filter { !$0.causativePassive }.flatMap(matching).map(\.canonical))
            shortCausative = Set(candidates.filter(\.causativePassive).flatMap(matching).map(\.canonical)).subtracting(plain)
            // A kana word that some entry reads as (おれ) is only read as a conjugation of a verb or
            // adjective usually written in kana (した → 為る, いた → 居る, きた → 来る).
            // An entry that attests the spelling as its inflection (経つ for たって) confirms that
            // reading, so the verbs it may be compete: 立つ before 経つ.
            // So does a verb the pack's frequencies show is far more common than every word read
            // so (はいた: 履く, 3,145 uses, over 排他, 350, and 歯痛).
            if !readings.isEmpty, !found.contains(where: { $0.written || $0.usuallyKana }), !own.contains(where: \.inflected),
               !dominates(found, readings, conjugations: Set(found.map(\.canonical))) {
                found = []
            }
            // A word written in kana before the copula (もん|だ, "it's a thing") is not the past of a
            // verb (揉んだ) unless the verb's examples attest that spelling.
            if kana, word.hasSuffix("んだ"), entries(String(word.dropLast())).contains(where: { $0.written && !$0.marginal }) {
                found = found.filter(\.inflected)
            }
        }
        guard !found.isEmpty else {
            // A conjugation ending on its own (ます) is a leftover piece whose readings (枡) are
            // other words, unless one is usually written in kana (ろう, 蝋); an auxiliary alone
            // (てく) is the ending of the word before it.
            if kana, endings.contains(word), !own.contains(where: { $0.written || $0.usuallyKana }) { return [] }
            if kana, !own.isEmpty, own.allSatisfy(\.auxiliary) { return [] }
            if own.isEmpty { return nil }
            let stem = own.filter { kana && $0.match == .inflected && stemOnly.contains($0.canonical) }
            let rest = own.filter { !(kana && $0.match == .inflected && stemOnly.contains($0.canonical)) }
            return forms(rest.isEmpty ? ranked(own, for: word) : ranked(rest, for: word) + ranked(stem, for: word))
        }
        // An auxiliary in kana (れた, てく) is the ending of the word before it, which the
        // segmenter split off: 珍重|し|てく|れた is 珍重して and くれた.
        if kana, found.allSatisfy(\.auxiliary), !own.contains(where: { !$0.auxiliary }) { return [] }
        if found.contains(where: { !$0.marginal }) { found = found.filter { !$0.marginal } }
        if found.contains(where: \.written) { found = found.filter(\.written) }
        // Attested inflections and the expressions written this way follow the verbs.
        var result = forms(causativeOrder(ranked(found, for: word), shortCausative)
            + ranked(own.filter { $0.inflected || $0.written }, for: word))
        // A kana spelling an entry's examples attest is listed too, so a reader can tell that the
        // dictionary writes it so: とまっている (止まる) is not と and まっている (待つ).
        if kana, own.contains(where: \.inflected), !result.contains(word) { result.insert(word, at: min(result.count, maximumForms - 1)) }
        return result
    }

    /// `entries` with the short causative passive placed: 動かされて is the passive of 動かす (5,272
    /// uses) before the causative passive of 動く (12,498), but 飲まされた is 飲む (20,563) before the
    /// passive of 飲ます (183). The verb of the short causative passive comes first when it is used
    /// over eight times as often as the verb whose passive the word is; both stay listed.
    static func causativeOrder(_ entries: [Entry], _ shortCausative: Set<String>) -> [Entry] {
        let causative = entries.filter { shortCausative.contains($0.canonical) }
        let plain = entries.filter { !shortCausative.contains($0.canonical) }
        guard !causative.isEmpty, !plain.isEmpty else { return entries }
        let use = { (group: [Entry]) in group.map { max($0.frequency ?? 0, 0) }.max() ?? 0 }
        return use(causative) > 8 * use(plain) ? causative + plain : plain + causative
    }

    /// The highest JMdict priority score (nf01, 48, and four first-tier tags, 8 each) that older
    /// packs store as frequencies; larger values are corpus counts.
    static let priorityScoreLimit = 80.0

    /// Whether the most frequent of `entries` is used over four times as often as any of `others`
    /// (and at least 100 times, so above any priority score), by the pack's frequencies.
    /// Only nouns read so give way, and words that are a conjugation of one of `conjugations`
    /// (続いて, 危なく): 大して, an adverb often written in kana, stays たいして, not 対する's て-form.
    static func dominates(_ entries: [Entry], _ others: [Entry], conjugations: Set<String> = []) -> Bool {
        let yields = { (other: Entry) in
            other.noun || candidates(of: other.canonical).contains { conjugations.contains($0.base) }
        }
        guard others.allSatisfy(yields), let best = entries.compactMap(\.frequency).max(), best >= 100 else { return false }
        return best > 4 * (others.compactMap(\.frequency).max() ?? 0)
    }

    /// An entry's corpus count as evidence for a spelling of it. BCCWJ counts a word however it
    /// is written. Verbs and adjectives are often written in kana, but a noun JMdict does not mark
    /// usually kana seldom is, so its count says little about a kana spelling: おや is the
    /// interjection (853 uses), not 親 (14,637), and しない is 竹刀's kana, not 市内. Such a
    /// reading counts a 32nd, and a noun that takes する (機能, 命名), a Sino-Japanese compound
    /// written in kanji, a 32nd again: きのう is 昨日 (11,912), not 機能 (18,949). Numerals are often
    /// written in kana (みつ: 三つ). A verb's or adjective's count covers all its forms, so for
    /// the spelling of one it counts a quarter: みつ is 三つ, not 満つ (849, mostly 満たない).
    static func kanaUse(_ entry: Entry, kana: Bool) -> Double {
        var use = max(entry.frequency ?? 0, 0)
        guard kana else { return use }
        if entry.match == .reading, entry.usuallyKanaSenses == 0, entry.noun, entry.classes.isSubset(of: [.suruNoun]) {
            use /= entry.classes.contains(.suruNoun) ? 1024 : 32
        }
        if !entry.classes.isDisjoint(with: inflecting) { use /= 4 }
        return use
    }

    /// Classes whose words inflect: verbs and adjectives.
    static let inflecting = Set(WordClass.allCases).subtracting([.suruNoun, .copula])

    /// Entries from the likeliest reading of `word` to the least: ordinary words before archaic,
    /// rare, or affix-only ones; then entries other than those written so only as a variant; then
    /// by a score of how common the word is and how well it suits the spelling.
    static func ranked(_ entries: [Entry], for word: String) -> [Entry] {
        let kana = !word.unicodeScalars.contains(where: isKanji)
        // A kana spelling favors words usually written in kana, by how many of their senses
        // JMdict marks so (あった: 有る, 6, before 会う, 1; いった: 行く, 3, before 要る, 1), or
        // written that way. Use is estimated from Tatoeba examples, attested inflections, and
        // senses (どう: 如何 before 道). A pack frequency (BCCWJ corpus counts) adds its logarithm,
        // so a word used thirty times as often outranks those notes (ついた: 付く, not 吐く, which
        // is usually kana when read つく), and packs without one still rank by them.
        // Older packs hold JMdict priority scores instead, at most `priorityScoreLimit`; those are
        // capped at one first-tier tag (8): newspaper bands would otherwise put 行う, nf02, above
        // 行く, which has only ichi1, for 行った.
        let conjugatingHeadword = !kana && entries.contains {
            $0.written && $0.headword && !$0.classes.isSubset(of: [.suruNoun, .copula])
        }
        let counts = entries.contains { ($0.frequency ?? 0) > priorityScoreLimit }
        func key(_ entry: Entry) -> [Double] {
            let suits = kana ? 1.5 * log2(Double(entry.usuallyKanaSenses) + 1) + (entry.written ? 1 : 0) : 0
            let use = (log2(Double(entry.examples + entry.attestations) + 1) + log2(Double(entry.senses) + 1)) / 2
            let frequency = counts ? kanaUse(entry, kana: kana) : max(entry.frequency ?? 0, 0)
            let common = log2((counts ? frequency : min(frequency, 8)) + 1)
            // An entry that lists the word as an inflection seen in its examples is likelier (して: 為る),
            // but not above a word usually written so (ため: 為 before 溜める).
            // A kanji verb or adjective that is a headword is that word before any entry whose
            // examples merely tag it as an inflection (触れる, not 振れる). A kanji noun that is also
            // a verb stem (持ち, 取り) stays the verb first.
            return [entry.marginal ? 0 : 1, conjugatingHeadword && entry.match == .inflected ? 0 : 1, entry.written && !entry.headword ? 0 : 1,
                    suits + use + common + (entry.inflected ? 2 : 0)]
        }
        return entries.enumerated().sorted { left, right in
            let a = key(left.element), b = key(right.element)
            return a != b ? a.lexicographicallyPrecedes(b, by: >) : left.offset < right.offset
        }.map(\.element)
    }

    private static func forms(_ entries: [Entry]) -> [String] {
        var seen: Set<String> = []
        return entries.map(\.canonical).filter { seen.insert($0).inserted }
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
        let causativePassive: Bool
    }

    /// Every conjugation ending the rules undo, as written in kana.
    static let endings: Set<String> = Set(rules.map(\.inflected).filter { ending in
        !ending.isEmpty && !ending.unicodeScalars.contains(where: isKanji)
    })

    struct Rule {
        let inflected: String
        let base: String
        let from: Set<Step>
        let to: Step
        /// The bare ichidan stem (食べ) is only read as a verb when written with a kanji.
        let requiresKanji: Bool
        /// See `Candidate.weak`.
        let weak: Bool
        /// The short causative passive (動かされる from 動く), which is also the passive of a verb
        /// in す (動かす).
        var causativePassive = false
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
                rules.append(Rule(inflected: negative + "される", base: base, from: [.start, ichidan], to: to,
                                  requiresKanji: false, weak: false, causativePassive: true))
            }
            if let potential = verb.potential { add(potential, base, from: [.start, ichidan], to: to) }
            // Polite ます, desire たい, and other endings on the continuative stem.
            add(continuative + "ます", base, from: [.start, .masu], to: to)
            add(continuative + "たい", base, from: [.start, adjective], to: to)
            add(continuative + "たがる", base, from: [.start, .word(.godanR)], to: to)
            add(continuative + "すぎる", base, from: [.start, ichidan], to: to)
            for ending in ["やすい", "にくい", "がたい"] { add(continuative + ending, base, from: [.start, adjective], to: to) }
            // さびれ方 (the way it fell into decay) when the dictionary has no entry for the compound.
            for ending in ["ながら", "つつ", "そう", "なさい", "方"] { add(continuative + ending, base, to: to) }
            // The bare continuative (飛び, 云い, 食べ) joins clauses in written Japanese. In kana it is
            // a weak reading (はずし → はずす), and an ichidan stem is not read at all: every kana
            // word would otherwise be a stem of itself + る.
            add(continuative, base, to: to, kanji: continuative.isEmpty, weak: true)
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
        for ending in ["く", "くて", "かった", "ければ", "かったら", "かったり", "かろう", "くても", "そう", "くって"] {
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
