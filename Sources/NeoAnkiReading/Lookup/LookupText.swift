import Foundation
import NeoAnkiVocabularyKit

/// Text rules of the lookup half, written to give the answers the Chrome companion's JavaScript
/// gave (core.js): its `trim`, its case tests on the first UTF-16 code unit, `Number()` for
/// trait values, and its language codes.
enum LookupText {
    static func trim(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { !ReadingText.isJavaScriptSpace($0) }),
              let last = scalars.lastIndex(where: { !ReadingText.isJavaScriptSpace($0) }) else { return "" }
        return String(scalars[first ... last])
    }

    /// The parts of `text` between runs of JavaScript whitespace, as `text.split(/\s+/)` gives them
    /// (with an empty part before leading and after trailing whitespace).
    static func whitespaceParts(_ text: String) -> Int {
        var parts = 1
        var inRun = false
        for scalar in text.unicodeScalars {
            if ReadingText.isJavaScriptSpace(scalar) {
                if !inRun { parts += 1 }
                inRun = true
            } else {
                inRun = false
            }
        }
        return parts
    }

    /// `primaryCode` in core.js: "en-GB" and "en_GB" are "en".
    static func primaryCode(_ language: String?) -> String { ReadingText.primaryLanguage(language) }

    /// `languageTag` in core.js.
    static func languageTag(_ value: String?) -> String {
        trim(value ?? "").lowercased().replacingOccurrences(of: "_", with: "-")
    }

    /// The first UTF-16 code unit of `text` and the rest, as `word[0]` and `word.slice(1)` split
    /// it, or nil when `text` is empty or starts with a surrogate half, which has no case.
    private static func splitFirstUnit(_ text: String) -> (first: String, rest: String)? {
        let units = Array(text.utf16)
        guard let head = units.first, !UTF16.isLeadSurrogate(head), !UTF16.isTrailSurrogate(head) else { return nil }
        return (String(decoding: [head], as: UTF16.self), String(decoding: units.dropFirst(), as: UTF16.self))
    }

    /// "He", "Do", "I": a capital letter followed by lowercase letters only.
    static func isTitleCase(_ word: String) -> Bool {
        guard let (first, rest) = splitFirstUnit(word) else { return false }
        return !same(first, first.lowercased()) && same(rest, rest.lowercased())
    }

    /// Whether `word` reads as a lowercase word: written lowercase, or capitalized only because it
    /// starts a sentence (`initial`).
    static func readsLowercase(_ word: String, initial: Bool) -> Bool {
        same(word, word.lowercased()) || (initial && isTitleCase(word))
    }

    static func isLowercase(_ value: String) -> Bool { same(value, value.lowercased()) }

    /// `a === b`: equal code units. Swift's `==` also equates canonically equivalent spellings.
    static func same(_ a: String, _ b: String) -> Bool { a.utf16.elementsEqual(b.utf16) }

    /// `charAt(0).toUpperCase() + slice(1)`.
    static func capitalizedFirstUnit(_ value: String) -> String {
        guard let (first, rest) = splitFirstUnit(value) else { return value }
        return first.uppercased() + rest
    }

    /// `Number(value) || 0`.
    static func number(_ value: String?) -> Double {
        let text = trim(value ?? "")
        guard !text.isEmpty else { return 0 }
        if let number = Double(text), !number.isNaN { return number }
        return 0
    }

    /// The number of code points, as `[...word].length`.
    static func codePoints(_ word: String) -> Int { word.unicodeScalars.count }
}

extension LexicalEntry {
    /// The trimmed canonical spelling, as `canonicalOf` in core.js.
    var lookupCanonical: String { LookupText.trim(canonicalForm.text.value) }

    /// The value of the canonical form's first trait called `name`.
    func lookupTrait(_ name: String) -> String? {
        canonicalForm.grammaticalFeatures.first { $0.name == name }?.value
    }

    /// A numeric trait such as `neoanki.usageCount`, or 0.
    func lookupCount(_ name: String) -> Double { LookupText.number(lookupTrait(name)) }
}
