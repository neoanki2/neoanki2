import Foundation

/// English inflection bases, contractions, and the spellings of hyphenated compounds, as the
/// Chrome companion's former JavaScript gave them (pinned by ReadingParityTests' goldens).
public enum EnglishMorphology {
    /// Words whose endings look inflected but are not, and whose stripped stem is a common word
    /// (news → new, its → it, evening → even, number → numb, forest → for).
    static let lexical: Set<String> = Set(("news his its series species always perhaps evening during "
        + "number corner brother mother flower shower tower offer poster master cover border finger hunger shoulder liver "
        + "proper sober forest honest modest digest interest protest contest harvest earnest").split(separator: " ").map(String.init))
    /// Comparatives that double their final consonant (bigger, hottest); other doubled -er words
    /// are usually nouns (letter, butter, summer), so only these undouble.
    static let doublingAdjectives: Set<String> = Set("big hot fat thin wet sad red fit flat slim dim mad glad grim trim"
        .split(separator: " ").map(String.init))

    private static func isVowelY(_ c: Character) -> Bool { "aeiouy".contains(c) }
    private static func isVowel(_ c: Character) -> Bool { "aeiou".contains(c) }
    /// `/[aeiouy]/.test(text)`, by code point.
    private static func hasVowelY(_ text: String) -> Bool { text.unicodeScalars.contains { "aeiouy".unicodeScalars.contains($0) } }
    /// `[b-df-hj-np-tvz]`: consonants other than w, x, and y.
    private static func isClosingConsonant(_ c: Character) -> Bool { "bcdfghjklmnpqrstvz".contains(c) }
    /// `[b-df-hj-np-tv-z]`: consonants, w, x, and y.
    private static func isConsonantOrY(_ c: Character) -> Bool { "bcdfghjklmnpqrstvwxyz".contains(c) }
    private static func isLowerASCIIWord(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (97 ... 122).contains($0) }
    }

    /// Possible base forms of an English word under the regular inflection rules: possessives,
    /// plurals and third person, past tense, -ing, and comparatives. Candidates need not be words;
    /// Reading Mode only uses one that the learner has already marked. Insertion order is kept.
    public static func bases(_ word: String) -> [String] {
        var bases: [String] = []
        var seen = Set<String>()
        func insert(_ base: String) { if seen.insert(base).inserted { bases.append(base) } }
        func add(_ base: String) {
            if base.jsLength >= 2, hasVowelY(base), !base.jsEquals(word) { insert(base) }
        }
        // A one-syllable stem such as "not" or "hop" would have doubled its consonant (hopped),
        // so "noted" and "hoping" come from "note" and "hope", never "not" or "hop".
        func plain(_ stem: String) {
            // /^[^aeiou]*[aeiou][b-df-hj-np-tvz]$/
            let chars = Array(stem)
            let oneSyllable = chars.count >= 2 && isClosingConsonant(chars[chars.count - 1]) && isVowel(chars[chars.count - 2])
                && chars.dropLast(2).allSatisfy { !isVowel($0) }
            if !oneSyllable { add(stem) }
        }
        func undoubled(_ stem: String) -> String? {
            let chars = Array(stem)
            guard chars.count >= 2, chars[chars.count - 1] == chars[chars.count - 2], isConsonantOrY(chars[chars.count - 1]) else { return nil }
            return String(chars.dropLast())
        }
        func inflections(_ value: String) {
            guard isLowerASCIIWord(value), !lexical.contains(value) else { return }
            let count = value.count
            if value.hasSuffix("s"), !value.hasSuffix("ss"), !value.hasSuffix("us"), !value.hasSuffix("is") {
                if value.hasSuffix("ies"), count > 4 { add(String(value.dropLast(3)) + "y") }
                // boxes → box and goes → go, but not notes → not.
                if ["ses", "xes", "zes", "oes", "ches", "shes"].contains(where: value.hasSuffix) { add(String(value.dropLast(2))) }
                add(String(value.dropLast()))
            }
            if value.hasSuffix("ed"), count >= 4 {
                let stem = String(value.dropLast(2))
                // carried → carry, but died → die, not "dy".
                if value.hasSuffix("ied"), count > 4 { add(String(value.dropLast(3)) + "y") }
                if hasVowelY(stem) {
                    plain(stem)
                    if let single = undoubled(stem) { add(single) }
                    // liked → like, but not shed → she, seed → see, or need → nee.
                    if !value.hasSuffix("eed") || count >= 5 { add(String(value.dropLast())) }
                }
            }
            if value.hasSuffix("ing"), count >= 5 {
                let stem = String(value.dropLast(3))
                if hasVowelY(stem) {
                    if stem.hasSuffix("y") { add(String(stem.dropLast()) + "ie") }
                    plain(stem)
                    if let single = undoubled(stem) { add(single) }
                    // taking → take, but not being → bee.
                    else if let last = stem.last, !isVowelY(last) { add(stem + "e") }
                }
            }
            // women → woman, gentlemen → gentleman: dictionaries such as Open English WordNet rarely
            // list the plural of a noun in -man.
            if value.hasSuffix("men"), count > 4 { add(String(value.dropLast(3)) + "man") }
            for suffix in ["er", "est"] {
                guard value.hasSuffix(suffix), count >= suffix.count + 3 else { continue }
                let stem = String(value.dropLast(suffix.count))
                guard hasVowelY(stem) else { continue }
                if stem.hasSuffix("i") { add(String(stem.dropLast()) + "y") }
                plain(stem)
                if let last = stem.last, !isVowelY(last) { add(stem + "e") }
                if let single = undoubled(stem), doublingAdjectives.contains(single) { add(single) }
            }
        }
        let key = word
        if key == "cannot" { return ["can"] }
        // Contractions: you're → you, we've → we, don't → do, can't → can, won't → will.
        if let head = strip(key, suffixes: ["n't", "n\u{2019}t"]) {
            if let irregular = ["ca": "can", "wo": "will", "sha": "shall"][head] { insert(irregular) } else { add(head) }
            return bases
        }
        if let head = strip(key, suffixes: ["'re", "'ve", "'ll", "'d", "'m", "\u{2019}re", "\u{2019}ve", "\u{2019}ll", "\u{2019}d", "\u{2019}m"]) {
            add(head)
            if head == "i" { insert("i") }
            return bases
        }
        let possessive = strip(key, suffixes: ["'s", "\u{2019}s"])
            ?? strip(key, suffixes: ["'", "\u{2019}"]).flatMap { $0.jsHasSuffix("s") ? $0 : nil }
        if let possessive {
            add(possessive)
            inflections(possessive)
        } else {
            inflections(key)
        }
        return bases
    }

    /// `/^(.+)suffix$/u`: the text before one of `suffixes`, when at least one character remains.
    /// `.` does not match line terminators.
    private static func strip(_ text: String, suffixes: [String]) -> String? {
        for suffix in suffixes where text.jsHasSuffix(suffix) {
            let head = text.jsSlice(0, text.jsLength - suffix.jsLength)
            guard !head.isEmpty, !head.unicodeScalars.contains(where: { [0xA, 0xD, 0x2028, 0x2029].contains($0.value) }) else { continue }
            return head
        }
        return nil
    }

    /// Hyphens that join compound parts: U+002D, U+2010, U+2011.
    static func isHyphen(_ scalar: Unicode.Scalar) -> Bool { [0x2D, 0x2010, 0x2011].contains(scalar.value) }

    /// A compound has at most this many parts.
    public static let compoundParts = 4
    private static let prefixes: Set<String> = ["re", "co", "pre"]

    /// The spellings a dictionary may list a hyphenated compound under, or [] for other words:
    /// hyphenated with U+002D; in English also spaced and closed (rabbit-hole: rabbit hole,
    /// to-morrow: tomorrow), then each with a regular base of its last part (pine-apples: pineapple).
    /// After re-, co-, and pre- the hyphen keeps a different word apart before a consonant
    /// (re-cover is not recover), so those are closed up only before a vowel (co-operate).
    public static func compoundSpellings(_ word: String, language: String) -> [String] {
        var parts: [String] = [""]
        for scalar in word.unicodeScalars {
            if isHyphen(scalar) { parts.append("") } else { parts[parts.count - 1].unicodeScalars.append(scalar) }
        }
        let partOK: (String) -> Bool = { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy { ReadingText.isLetter($0) || ReadingText.isMark($0) || $0 == "'" || $0 == "\u{2019}" }
        }
        guard parts.count >= 2, parts.count <= compoundParts, parts.allSatisfy(partOK) else { return [] }
        if ReadingText.primaryLanguage(language) != "en" { return [parts.joined(separator: "-")] }
        var spellings: [String] = []
        var seen = Set<String>()
        let beforeVowel = parts[1].unicodeScalars.first.map { "aeiouAEIOU".unicodeScalars.contains($0) } ?? false
        let gaps = prefixes.contains(parts[0].lowercased()) && !beforeVowel ? ["-", " "] : ["-", " ", ""]
        func add(_ values: [String]) {
            for gap in gaps {
                let spelling = values.joined(separator: gap)
                if seen.insert(spelling).inserted { spellings.append(spelling) }
            }
        }
        add(parts)
        let head = Array(parts.dropLast())
        for base in bases(parts[parts.count - 1].lowercased()) { add(head + [base]) }
        return spellings
    }
}
