import Foundation
import NeoAnkiVocabularyKit

/// How exact-lookup entries are ordered and filtered for a word read on a page. A port of
/// `rankedEntries`, `onlyOtherCapitalization`, `writtenLike`, `ownCapitalized`, `inWordsAlphabet`,
/// `hasClosedClassEntry`, and `isUkrainianDefinition` from the Chrome companion's core.js.
public enum ReadingEntryRanking {
    /// How many times more a form's lemma must be used than the word's own entries to rank with them.
    public static let inflectionDominance = 5.0

    /// A sense that only names a grammatical form of another word, such as Wiktionary's
    /// "genitive of м'я́со (mʺjáso)", labelled `form-of` by the Kaikki adapter.
    static func isFormOf(_ sense: LexicalSense) -> Bool { sense.labels.contains("form-of") }

    // "letter of the [\w ]*alphabet" between ASCII word boundaries, ignoring case, as /…/i reads it.
    private static let letterGloss = try! NSRegularExpression(
        pattern: "(?<![A-Za-z0-9_])letter of the [A-Za-z0-9_ ]*alphabet(?![A-Za-z0-9_])", options: [.caseInsensitive]
    )

    /// A sense that names a letter of an alphabet ("the 1st letter of the Roman alphabet", "The
    /// fourteenth letter of the Ukrainian alphabet"): labelled `letter` by the OEWN and Kaikki
    /// adapters; older OEWN packs are recognised by the gloss.
    static func isLetter(_ sense: LexicalSense) -> Bool {
        sense.labels.contains("letter") || sense.definitions.contains { definition in
            let text = definition.text.value
            return letterGloss.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }

    /// Exact-lookup entries in the order a reader expects:
    /// 1. entries with a meaning of their own before entries that only name a form of another word
    ///    ("м'яса": meat before "genitive of м'ясо");
    /// 2. for a lowercase word, or a capitalized one that starts a sentence (`initial`), entries
    ///    spelled in lowercase before capitalized ones ("it" before the acronym IT, sentence-initial
    ///    "He" before helium); an all-caps word, or a capitalized one inside a sentence, keeps its
    ///    exact spelling first;
    /// 3. entries that are more than a letter of the alphabet before letter entries (й "and");
    /// 4. the exact spelling, then other lowercase entries, then the rest;
    /// 5. in English, the entry used most (its usage-count trait: come, the verb, before the noun),
    ///    then its sense tag count, then the entry with more senses; then dictionary order. For a
    ///    lowercase word, a form of a lemma used at least `inflectionDominance` times more than the
    ///    word's own entries counts as its exact spelling in step 4 (am: be first).
    public static func ranked(_ entries: [LexicalEntry], for text: String, initial: Bool = false) -> [LexicalEntry] {
        let word = LookupText.trim(text)
        let lowercase = LookupText.readsLowercase(word, initial: initial)
        let lower = LookupText.same(word, word.lowercased())
        let wordLower = word.lowercased()
        // An English form of a lemma used far more than the word's own entries (am: be; fell: fall;
        // said: say) ranks with the exact spelling, so usage puts it first; wound and ground, whose
        // own entries are used about as much, keep them. Packs without usage counts are unchanged.
        let ownUsage = max(0, entries.filter { LookupText.same($0.lookupCanonical.lowercased(), wordLower) }
            .map { $0.lookupCount("neoanki.usageCount") }.max() ?? 0)
        func dominates(_ entry: LexicalEntry) -> Bool {
            let usage = entry.lookupCount("neoanki.usageCount")
            return LookupText.primaryCode(entry.language) == "en" && usage > 0 && usage >= inflectionDominance * ownUsage
        }
        func rank(_ entry: LexicalEntry) -> [Double] {
            let canonical = entry.lookupCanonical
            let senses = entry.senses
            let caseClass: Double = lowercase
                ? (LookupText.isLowercase(canonical) ? (LookupText.same(canonical, wordLower) || dominates(entry) ? 0 : 1) : 2)
                : (LookupText.same(canonical, word) ? 0 : lower && LookupText.isLowercase(canonical) ? 1 : 2)
            let english = LookupText.primaryCode(entry.language) == "en"
            return [
                !senses.isEmpty && senses.allSatisfy(isFormOf) ? 1 : 0,
                lowercase && caseClass == 2 ? 1 : 0,
                (!senses.isEmpty && senses.allSatisfy(isLetter)) || entry.lookupTrait("partOfSpeech") == "character" ? 1 : 0,
                caseClass,
                english ? -entry.lookupCount("neoanki.usageCount") : 0,
                english ? -entry.lookupCount("neoanki.senseTagCount") : 0,
                english ? -Double(senses.count) : 0,
            ]
        }
        let ranks = entries.enumerated().map { (index: $0.offset, rank: rank($0.element), entry: $0.element) }
        return ranks.sorted { a, b in
            for (x, y) in zip(a.rank, b.rank) where x != y { return x < y }
            return a.index < b.index
        }.map(\.entry)
    }

    /// Whether exact-lookup entries are only other capitalizations of a lowercase word (it: only the
    /// acronym IT; windows: only Windows), so the word has no entry of its own. A capitalized word
    /// that starts a sentence counts as lowercase: its base forms come first (Windows: window), and
    /// entries spelled as written are its own only when there are none (`ownCapitalized`: Mr, Christmas).
    public static func onlyOtherCapitalization(_ entries: [LexicalEntry], for text: String, initial: Bool = false) -> Bool {
        let word = LookupText.trim(text)
        return !entries.isEmpty && LookupText.readsLowercase(word, initial: initial)
            && entries.allSatisfy { !LookupText.isLowercase($0.lookupCanonical) }
    }

    /// A base spelling written like the capitalized word it comes from: Americans → American (the
    /// English rules give the lowercase american), so its capitalized entries are its own.
    public static func writtenLike(_ spelling: String, word: String) -> String {
        LookupText.isTitleCase(word) && LookupText.same(spelling, spelling.lowercased()) ? LookupText.capitalizedFirstUnit(spelling) : spelling
    }

    /// Whether a capitalized word has an entry spelled exactly as written (Mr, Christmas, May).
    public static func ownCapitalized(_ entries: [LexicalEntry], for text: String) -> Bool {
        let word = LookupText.trim(text)
        return !LookupText.same(word, word.lowercased()) && entries.contains { LookupText.same($0.lookupCanonical, word) }
    }

    /// Parts of speech of a function word's own entries in packs that list them (Wiktionary:
    /// pronoun, determiner). Such an entry is the word itself, so its meaning is offered as usual.
    static let closedClasses: Set<String> = [
        "pronoun", "determiner", "article", "preposition", "conjunction", "conj", "prep", "det",
        "pron", "particle", "interjection", "intj", "modal verb", "auxiliary", "contraction", "postposition", "adposition",
    ]

    public static func hasClosedClassEntry(_ entries: [LexicalEntry]) -> Bool {
        entries.contains { closedClasses.contains(($0.lookupTrait("partOfSpeech") ?? "").lowercased()) }
    }

    // MARK: Alphabets

    enum Alphabet: Hashable { case latin, cyrillic, greek }
    private static let scriptPatterns: [(Alphabet, NSRegularExpression)] = [
        (.latin, try! NSRegularExpression(pattern: "[\\p{L}&&\\p{Script=Latin}]")),
        (.cyrillic, try! NSRegularExpression(pattern: "[\\p{L}&&\\p{Script=Cyrillic}]")),
        (.greek, try! NSRegularExpression(pattern: "[\\p{L}&&\\p{Script=Greek}]")),
    ]

    /// The Latin, Cyrillic, and Greek alphabets a text is written in; other scripts are not told apart.
    static func alphabets(_ text: String) -> Set<Alphabet> {
        let range = NSRange(text.startIndex..., in: text)
        return Set(scriptPatterns.filter { $0.1.firstMatch(in: text, range: range) != nil }.map(\.0))
    }

    /// Exact-lookup entries for a word read on a page, without entries written in another alphabet
    /// (Latin, Cyrillic, Greek): Latin "ja" on a Ukrainian page is not я, which a dictionary lists
    /// with the romanization "ja". A word in another script keeps every entry.
    public static func inWordsAlphabet(_ entries: [LexicalEntry], for text: String) -> [LexicalEntry] {
        let written = alphabets(text)
        guard !written.isEmpty else { return entries }
        return entries.filter { entry in
            let own = alphabets(entry.canonicalForm.text.value)
            return own.isEmpty || !own.isDisjoint(with: written)
        }
    }

    // MARK: Ukrainian definitions

    private static let ukrainianGrammar: Set<String> = [
        "а", "е", "я", "є", "и", "і", "ї", "у", "ю", "о", "ого", "ього", "ова", "ове", "ому",
        "ч", "ж", "с", "сер", "р", "мн", "одн", "род", "знах", "дав", "оруд", "місц", "клич", "відм",
        "невідм", "незм", "збірн", "док", "недок", "безос", "присл", "прикм", "дієприкм", "дієпр",
        "розм", "діал", "заст", "перен", "спец", "пестл", "зменш", "та",
    ]
    private static let numberedHeading = try! NSRegularExpression(
        pattern: "^[\\p{Script=Cyrillic}’ʼ'-]+[¹²³⁴⁵⁶⁷⁸⁹⁰]*[\\t\\n\\u000B\\f\\r \\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF]+[0-9]+\\)\\.?$"
    )
    private static let letterRun = try! NSRegularExpression(pattern: "\\p{L}+")
    private static let punctuated = try! NSRegularExpression(pattern: "[.,;:]|^[-–]")

    /// Whether `text` is a meaning and not a StarDict heading fragment, which older Ukrainian packs
    /// sometimes store as a definition ("а, е.", "па́ра² 1).").
    public static func isUkrainianDefinition(_ text: String) -> Bool {
        let stripped = LookupText.trim(text).decomposedStringWithCanonicalMapping.unicodeScalars
            .filter { $0.value != 0x300 && $0.value != 0x301 }
        let plain = String(String.UnicodeScalarView(stripped)).precomposedStringWithCanonicalMapping
        let range = NSRange(plain.startIndex..., in: plain)
        guard letterRun.firstMatch(in: plain, range: range) != nil else { return false }
        if numberedHeading.firstMatch(in: plain, range: range) != nil { return false }
        let lower = plain.lowercased()
        let words = letterRun.matches(in: lower, range: NSRange(lower.startIndex..., in: lower)).compactMap {
            Range($0.range, in: lower).map { String(lower[$0]) }
        }
        return !(punctuated.firstMatch(in: plain, range: range) != nil && words.allSatisfy(ukrainianGrammar.contains))
    }

    /// The dictionary form of an exact pack search, when every entry agrees on one
    /// (`lemmaFromEntries` in reading-model.js).
    public static func lemma(of entries: [LexicalEntry], language: String) -> String? {
        let forms = entries.map(\.lookupCanonical).filter { !$0.isEmpty }
        return Set(forms.map { Array(VocabularyMatchKey.make($0, language: language).utf16) }).count == 1 ? forms[0] : nil
    }
}
