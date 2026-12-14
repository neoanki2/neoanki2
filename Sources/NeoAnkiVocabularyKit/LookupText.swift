import Foundation

/// Text rules of dictionary lookup, written to give the answers the Chrome companion's former
/// JavaScript gave (pinned by LookupParityTests' goldens): its `trim`, its case tests on the first UTF-16 code unit, `Number()` for
/// trait values, and its language codes. Package-wide: Reading Mode uses them throughout, and
/// `DictionaryEntryRanking` ranks entries with them for Reading and word capture alike.
package enum LookupText {
    /// JavaScript's `\s` (and `trim`): WhiteSpace and LineTerminator, with U+FEFF and without U+0085.
    package static func isJavaScriptSpace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x9 ... 0xD, 0x20, 0xA0, 0x1680, 0x2000 ... 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
        default: false
        }
    }

    package static func trim(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { !isJavaScriptSpace($0) }),
              let last = scalars.lastIndex(where: { !isJavaScriptSpace($0) }) else { return "" }
        return String(scalars[first ... last])
    }

    /// The primary language subtag: "en-GB", "en_GB" and " EN " are "en".
    package static func primaryCode(_ language: String?) -> String {
        (language ?? "").trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
            .lowercased().split(separator: "-", omittingEmptySubsequences: false).first.map(String.init) ?? ""
    }

    /// The trimmed, lowercase language tag with hyphens: " en_GB" is "en-gb".
    package static func languageTag(_ value: String?) -> String {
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
    package static func isTitleCase(_ word: String) -> Bool {
        guard let (first, rest) = splitFirstUnit(word) else { return false }
        return !same(first, first.lowercased()) && same(rest, rest.lowercased())
    }

    /// Whether `word` reads as a lowercase word: written lowercase, or capitalized only because it
    /// starts a sentence (`initial`).
    package static func readsLowercase(_ word: String, initial: Bool) -> Bool {
        same(word, word.lowercased()) || (initial && isTitleCase(word))
    }

    package static func isLowercase(_ value: String) -> Bool { same(value, value.lowercased()) }

    /// `a === b`: equal code units. Swift's `==` also equates canonically equivalent spellings.
    package static func same(_ a: String, _ b: String) -> Bool { a.utf16.elementsEqual(b.utf16) }

    /// `charAt(0).toUpperCase() + slice(1)`.
    package static func capitalizedFirstUnit(_ value: String) -> String {
        guard let (first, rest) = splitFirstUnit(value) else { return value }
        return first.uppercased() + rest
    }

    /// `Number(value) || 0`.
    package static func number(_ value: String?) -> Double {
        let text = trim(value ?? "")
        guard !text.isEmpty else { return 0 }
        if let number = Double(text), !number.isNaN { return number }
        return 0
    }

    /// The number of code points, as `[...word].length`.
    package static func codePoints(_ word: String) -> Int { word.unicodeScalars.count }
}

extension LexicalEntry {
    /// The trimmed canonical spelling.
    package var lookupCanonical: String { LookupText.trim(canonicalForm.text.value) }

    /// The value of the canonical form's first trait called `name`.
    package func lookupTrait(_ name: String) -> String? {
        canonicalForm.grammaticalFeatures.first { $0.name == name }?.value
    }

    /// A numeric trait such as `neoanki.usageCount`, or 0.
    package func lookupCount(_ name: String) -> Double { LookupText.number(lookupTrait(name)) }
}
