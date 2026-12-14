import Foundation

/// The order of a dictionary's entries for one spelling, as Reading Mode's word panel shows them,
/// ported from the Chrome companion's former JavaScript (pinned by LookupParityTests' goldens).
/// Word capture's dictionary lookup and Find Examples use the same order, so the first meaning
/// they offer is the one Reading would choose.
public enum DictionaryEntryRanking {
    /// How many times more a form's lemma must be used than the word's own entries to rank with them.
    public static let inflectionDominance = 5.0

    /// A sense that only names a grammatical form of another word, such as Wiktionary's
    /// "genitive of м'я́со (mʺjáso)", labelled `form-of` by the Kaikki adapter.
    package static func isFormOf(_ sense: LexicalSense) -> Bool { sense.labels.contains("form-of") }

    // "letter of the [\w ]*alphabet" between ASCII word boundaries, ignoring case, as /…/i reads it.
    private static let letterGloss = try! NSRegularExpression(
        pattern: "(?<![A-Za-z0-9_])letter of the [A-Za-z0-9_ ]*alphabet(?![A-Za-z0-9_])", options: [.caseInsensitive]
    )

    /// A sense that names a letter of an alphabet ("the 1st letter of the Roman alphabet", "The
    /// fourteenth letter of the Ukrainian alphabet"): labelled `letter` by the OEWN and Kaikki
    /// adapters; older OEWN packs are recognised by the gloss.
    package static func isLetter(_ sense: LexicalSense) -> Bool {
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
}
