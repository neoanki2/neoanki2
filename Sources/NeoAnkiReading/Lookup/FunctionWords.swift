import Foundation
import NeoAnkiVocabularyKit

/// English function words whose Open English WordNet entries are other words, and the notes the
/// word panel shows for them, ported from the Chrome companion's former JavaScript.
///
/// A word is listed when closed-class uses (determiner, pronoun, preposition, conjunction, modal
/// verb, particle, interjection) carry at least half of its count in the OANC written word list and
/// the parts of speech OEWN has entries for carry less than a fifth; coverage is that share. Below
/// `noMeaningCoverage`, Reading Mode's word panel offers no automatic meaning. Generated with the
/// vocabulary packs' English usage data; Tests/NeoAnkiReadingTests/Lookup/Fixtures/function-words.json is
/// that list, and a unit test keeps this copy equal.
public enum ReadingFunctionWords {
    public static let credit = "Word lists by Lingevo (lingevo.com/resources), derived from the Open American National "
        + "Corpus (OANC); Open English WordNet 2025 (CC BY 4.0) for coverage."
    public static let noMeaningCoverage = 0.05

    /// `{ word: (class, coverage) }`.
    static let words: [String: (kind: String, coverage: Double)] = [
        "the": ("determiner", 0.0), "of": ("preposition", 0.0), "and": ("conjunction", 0.0),
        "to": ("preposition", 0.0), "a": ("determiner", 0.0), "in": ("preposition", 0.0001),
        "that": ("preposition", 0.0), "for": ("preposition", 0.0), "on": ("preposition", 0.0),
        "as": ("preposition", 0.109), "it": ("pronoun", 0.0), "with": ("preposition", 0.0),
        "by": ("preposition", 0.0), "from": ("preposition", 0.0), "this": ("determiner", 0.0),
        "at": ("preposition", 0.0), "an": ("determiner", 0.0), "but": ("conjunction", 0.0),
        "or": ("conjunction", 0.0), "he": ("pronoun", 0.0003), "his": ("determiner", 0.0), "you": ("pronoun", 0.0),
        "i": ("pronoun", 0.0013), "they": ("pronoun", 0.0), "their": ("determiner", 0.0), "its": ("determiner", 0.0),
        "we": ("pronoun", 0.0), "will": ("modal verb", 0.0021), "can": ("modal verb", 0.0042),
        "who": ("pronoun", 0.0), "all": ("determiner", 0.0059), "which": ("determiner", 0.0),
        "about": ("preposition", 0.0573), "would": ("modal verb", 0.0), "if": ("preposition", 0.0),
        "than": ("preposition", 0.0), "there": ("pronoun", 0.1229), "some": ("determiner", 0.0),
        "out": ("particle", 0.0202), "what": ("pronoun", 0.0), "no": ("determiner", 0.0728),
        "these": ("determiner", 0.0), "up": ("particle", 0.1257), "into": ("preposition", 0.0),
        "them": ("pronoun", 0.0), "her": ("determiner", 0.0), "like": ("preposition", 0.145),
        "our": ("determiner", 0.0), "over": ("preposition", 0.0195), "may": ("modal verb", 0.0),
        "your": ("determiner", 0.0), "after": ("preposition", 0.0), "should": ("modal verb", 0.0),
        "could": ("modal verb", 0.0), "because": ("preposition", 0.0), "she": ("pronoun", 0.0),
        "my": ("determiner", 0.0), "any": ("determiner", 0.0), "those": ("determiner", 0.0), "him": ("pronoun", 0.0),
        "both": ("determiner", 0.0), "through": ("preposition", 0.0012), "between": ("preposition", 0.0),
        "while": ("preposition", 0.0449), "before": ("preposition", 0.0579), "might": ("modal verb", 0.0),
        "each": ("determiner", 0.0), "another": ("determiner", 0.0), "me": ("pronoun", 0.0),
        "during": ("preposition", 0.0), "since": ("preposition", 0.0), "under": ("preposition", 0.0),
        "must": ("modal verb", 0.0), "against": ("preposition", 0.0), "us": ("pronoun", 0.0),
        "around": ("preposition", 0.1095), "off": ("particle", 0.0429), "every": ("determiner", 0.0),
        "though": ("preposition", 0.1617), "without": ("preposition", 0.0), "among": ("preposition", 0.0),
        "along": ("preposition", 0.131), "whether": ("preposition", 0.0), "until": ("preposition", 0.0),
        "although": ("preposition", 0.0), "within": ("preposition", 0.0), "itself": ("pronoun", 0.0),
        "across": ("preposition", 0.0024), "themselves": ("pronoun", 0.0), "whose": ("determiner", 0.0),
        "himself": ("pronoun", 0.0), "toward": ("preposition", 0.0), "above": ("preposition", 0.1166),
        "per": ("preposition", 0.0), "near": ("preposition", 0.1754), "behind": ("preposition", 0.0302),
        "throughout": ("preposition", 0.0), "beyond": ("preposition", 0.0), "despite": ("preposition", 0.0),
        "nor": ("conjunction", 0.0), "upon": ("preposition", 0.0), "below": ("preposition", 0.0068),
        "whom": ("pronoun", 0.0), "neither": ("determiner", 0.0081), "except": ("preposition", 0.0106),
        "de": ("preposition", 0.0), "whatever": ("determiner", 0.0), "shall": ("modal verb", 0.0),
        "yes": ("interjection", 0.0257), "unless": ("preposition", 0.0), "plus": ("conjunction", 0.08),
        "unlike": ("preposition", 0.0), "via": ("preposition", 0.0), "onto": ("preposition", 0.0),
        "herself": ("pronoun", 0.0), "yourself": ("pronoun", 0.0), "myself": ("pronoun", 0.0),
        "ought": ("modal verb", 0.0), "oh": ("interjection", 0.0), "besides": ("preposition", 0.0),
        "beneath": ("preposition", 0.0), "beside": ("preposition", 0.0), "ourselves": ("pronoun", 0.0),
        "whereas": ("preposition", 0.0), "towards": ("preposition", 0.0), "amid": ("preposition", 0.0),
        "atop": ("preposition", 0.0), "albeit": ("preposition", 0.0), "aboard": ("preposition", 0.1781),
        "en": ("preposition", 0.1087), "underneath": ("preposition", 0.0), "yeah": ("interjection", 0.0),
        "whoever": ("pronoun", 0.0), "alas": ("interjection", 0.0), "oneself": ("pronoun", 0.0),
        "unto": ("preposition", 0.0), "uh": ("interjection", 0.0), "amongst": ("preposition", 0.0),
        "amidst": ("preposition", 0.0), "whichever": ("determiner", 0.0), "astride": ("preposition", 0.0),
        "lest": ("preposition", 0.0), "whereupon": ("preposition", 0.0)
    ]

    /// The OANC list tags subordinating conjunctions as prepositions (the Penn tag IN): name them as
    /// readers know them.
    static let classes: [String: String] = {
        var classes: [String: String] = [:]
        for word in "if because although though whether unless whereas lest whereupon".split(separator: " ") {
            classes[String(word)] = "conjunction"
        }
        for word in "while since until before after as".split(separator: " ") {
            classes[String(word)] = "preposition or conjunction"
        }
        classes["that"] = "determiner, pronoun, or conjunction"
        return classes
    }()

    /// An English function word: its spelling, class, coverage, and whether the dictionary's own
    /// meanings are offered automatically. `spelling` is the base whose entries were used (cannot: can).
    public struct Word: Codable, Hashable, Sendable {
        public var word: String
        public var kind: String
        public var coverage: Double
        public var automatic: Bool
        public var spelling: String?
    }

    /// A function word is read in lowercase: lowercase, capitalized at the start of a sentence
    /// (`initial`), or one letter (I, A). Capitalized inside a sentence it is one only when the
    /// dictionary has no entry spelled so (`ownSpelling`: May is the month, but My and Oh are
    /// function words); in capitals (IT, US) it is an acronym.
    static func readsAsFunctionWord(_ word: String, initial: Bool, ownSpelling: Bool) -> Bool {
        LookupText.readsLowercase(word, initial: initial) || LookupText.codePoints(word) == 1
            || (!ownSpelling && LookupText.isTitleCase(word))
    }

    /// The function word `text` is in `language`, or nil.
    public static func functionWord(_ text: String, language: String, initial: Bool = false, ownSpelling: Bool = true) -> Word? {
        guard LookupText.primaryCode(language) == "en" else { return nil }
        let written = LookupText.trim(text)
        guard readsAsFunctionWord(written, initial: initial, ownSpelling: ownSpelling) else { return nil }
        let key = written.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        guard let value = words[key] else { return nil }
        return Word(word: key, kind: classes[key] ?? value.kind, coverage: value.coverage,
                    automatic: value.coverage >= noMeaningCoverage)
    }

    /// The function word behind a lookup of `text`: the word itself, or, for cannot and
    /// contractions (can't, won't), the base `spelling` whose entries were used, read with the
    /// word's capitalization. Regular inflections are other words: cans are containers, wills documents.
    public static func functionWord(of text: String, spelling: String?, language: String, initial: Bool = false,
                                    ownSpelling: Bool = true) -> Word? {
        let word = LookupText.trim(text)
        let itself = functionWord(word, language: language, initial: initial, ownSpelling: ownSpelling)
        let throughBase = word.lowercased() == "cannot" || word.contains("'") || word.contains("\u{2019}")
        guard itself == nil, let spelling, !spelling.isEmpty, !LookupText.same(spelling.lowercased(), word.lowercased()), throughBase,
              readsAsFunctionWord(word, initial: initial, ownSpelling: ownSpelling) else { return itself }
        guard var base = functionWord(spelling.lowercased(), language: language) else { return nil }
        base.spelling = base.word
        return base
    }

    /// The note the word panel shows for an English function word: `listed` when the dictionary
    /// has entries for its spelling (`word.spelling`, the base that supplied them: cannot, can).
    /// Below the coverage threshold those entries are other words; above it (as, up, like) they
    /// cover some of its uses, and the meaning is shown with the note.
    public static func note(for word: Word, listed: Bool) -> String {
        let kind = "Function word (\(word.kind))."
        guard listed else { return "\(kind) The dictionary has no entry for it. You can enter a meaning in the card set." }
        return word.automatic ? "\(kind) The dictionary's meanings cover only some of its uses."
            : "\(kind) The dictionary's entries for \(word.spelling.map { "“\($0)”" } ?? "this spelling") cover little of its use."
    }
}
