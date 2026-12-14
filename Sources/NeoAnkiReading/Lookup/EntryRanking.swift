import Foundation
import NeoAnkiCore
import NeoAnkiVocabularyKit

/// How exact-lookup entries are filtered and read for a word read on a page. Their order is
/// `DictionaryEntryRanking.ranked`, which word capture shares.
public enum ReadingEntryRanking {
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

    /// Exact-lookup entries for a word read on a page, without entries written in another alphabet
    /// (Latin, Cyrillic, Greek): Latin "ja" on a Ukrainian page is not я, which a dictionary lists
    /// with the romanization "ja". A word in another script keeps every entry.
    public static func inWordsAlphabet(_ entries: [LexicalEntry], for text: String) -> [LexicalEntry] {
        WordAlphabet.filter(entries, writtenLike: text) { $0.canonicalForm.text.value }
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
        let plain = VocabularyTerm.withoutStressMarks(LookupText.trim(text))
        let range = NSRange(plain.startIndex..., in: plain)
        guard letterRun.firstMatch(in: plain, range: range) != nil else { return false }
        if numberedHeading.firstMatch(in: plain, range: range) != nil { return false }
        let lower = plain.lowercased()
        let words = letterRun.matches(in: lower, range: NSRange(lower.startIndex..., in: lower)).compactMap {
            Range($0.range, in: lower).map { String(lower[$0]) }
        }
        return !(punctuated.firstMatch(in: plain, range: range) != nil && words.allSatisfy(ukrainianGrammar.contains))
    }

    /// The dictionary form of an exact pack search, when every entry agrees on one.
    public static func lemma(of entries: [LexicalEntry], language: String) -> String? {
        let forms = entries.map(\.lookupCanonical).filter { !$0.isEmpty }
        return Set(forms.map { Array(VocabularyTerm.matchKey($0, language: language).utf16) }).count == 1 ? forms[0] : nil
    }
}
