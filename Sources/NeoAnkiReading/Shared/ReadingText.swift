import Foundation
import NeoAnkiCore

/// Text rules Reading Mode shares between analysis and lookup, written to give the answers the
/// Chrome companion's JavaScript gave (reading-model.js): UTF-16 lengths and offsets, JavaScript's
/// `\s`, and Unicode property tests such as `\p{L}` and `\p{scx=Han}`.
public enum ReadingText {
    /// The primary language subtag: "en-GB", "en_GB" and " EN " are "en".
    public static func primaryLanguage(_ language: String?) -> String {
        (language ?? "").trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
            .lowercased().split(separator: "-", omittingEmptySubsequences: false).first.map(String.init) ?? ""
    }

    /// The match key Known Words use for a spelling (`VocabularyTerm.matchKey`).
    public static func matchKey(_ text: String, language: String) -> String {
        VocabularyTerm.matchKey(text, language: language)
    }

    private static let stressMarked: Set<String> = ["uk", "ru", "be"]

    /// Dictionaries mark stress in uk/ru/be (кни́жка); text and match keys leave it out. Case is kept.
    public static func withoutStress(_ text: String, language: String) -> String {
        guard stressMarked.contains(primaryLanguage(language)) else { return text }
        let scalars = text.decomposedStringWithCanonicalMapping.unicodeScalars.filter { $0.value != 0x300 && $0.value != 0x301 }
        return String(String.UnicodeScalarView(scalars)).precomposedStringWithCanonicalMapping
    }

    /// JavaScript's `\s` (and `trim`): WhiteSpace and LineTerminator, with U+FEFF and without U+0085.
    static func isJavaScriptSpace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x9 ... 0xD, 0x20, 0xA0, 0x1680, 0x2000 ... 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
        default: false
        }
    }

    static func isJavaScriptSpace(unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return isJavaScriptSpace(scalar)
    }

    /// `\p{L}`.
    static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
        default: false
        }
    }

    /// `\p{M}`.
    static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: true
        default: false
        }
    }

    /// `/\p{L}/u.test(text)`.
    static func hasLetter(_ text: String) -> Bool { text.unicodeScalars.contains(where: isLetter) }

    /// `\p{Script=Han}`.
    static func isHanScript(_ scalar: Unicode.Scalar) -> Bool { contains(hanScript, scalar) }

    /// `\p{scx=Han}`.
    static func hasHanExtension(_ scalar: Unicode.Scalar) -> Bool { contains(hanExtension, scalar) }

    /// `\p{scx=Hiragana}`.
    static func hasHiraganaExtension(_ scalar: Unicode.Scalar) -> Bool { contains(hiraganaExtension, scalar) }

    private static func contains(_ ranges: [ClosedRange<UInt32>], _ scalar: Unicode.Scalar) -> Bool {
        var low = 0, high = ranges.count
        while low < high {
            let middle = (low + high) / 2
            if ranges[middle].upperBound < scalar.value { low = middle + 1 } else { high = middle }
        }
        return low < ranges.count && ranges[low].contains(scalar.value)
    }

    // Script and Script_Extensions as the companion's JavaScript regular expressions read them
    // (V8, Unicode 17), listed from Node: for each code point, `/\p{Script=Han}/u`,
    // `/\p{scx=Han}/u`, and `/\p{scx=Hiragana}/u`. Swift's Unicode.Scalar.Properties has no
    // script property.
    static let hanScript: [ClosedRange<UInt32>] = [
        0x2E80...0x2E99, 0x2E9B...0x2EF3, 0x2F00...0x2FD5, 0x3005...0x3005, 0x3007...0x3007, 0x3021...0x3029,
        0x3038...0x303B, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFA6D, 0xFA70...0xFAD9, 0x16FE2...0x16FE3,
        0x16FF0...0x16FF6, 0x20000...0x2A6DF, 0x2A700...0x2B81D, 0x2B820...0x2CEAD, 0x2CEB0...0x2EBE0, 0x2EBF0...0x2EE5D,
        0x2F800...0x2FA1D, 0x30000...0x3134A, 0x31350...0x33479,
    ]
    static let hanExtension: [ClosedRange<UInt32>] = [
        0xB7...0xB7, 0x2E80...0x2E99, 0x2E9B...0x2EF3, 0x2F00...0x2FD5, 0x2FF0...0x2FFF, 0x3001...0x3003,
        0x3005...0x3011, 0x3013...0x301F, 0x3021...0x302D, 0x3030...0x3030, 0x3037...0x303F, 0x30FB...0x30FB,
        0x3190...0x319F, 0x31C0...0x31E5, 0x31EF...0x31EF, 0x3220...0x3247, 0x3280...0x32B0, 0x32C0...0x32CB,
        0x32FF...0x32FF, 0x3358...0x3370, 0x337B...0x337F, 0x33E0...0x33FE, 0x3400...0x4DBF, 0x4E00...0x9FFF,
        0xA700...0xA707, 0xF900...0xFA6D, 0xFA70...0xFAD9, 0xFE45...0xFE46, 0xFF61...0xFF65, 0x16FE2...0x16FE3,
        0x16FF0...0x16FF6, 0x1D360...0x1D371, 0x1F250...0x1F251, 0x20000...0x2A6DF, 0x2A700...0x2B81D, 0x2B820...0x2CEAD,
        0x2CEB0...0x2EBE0, 0x2EBF0...0x2EE5D, 0x2F800...0x2FA1D, 0x30000...0x3134A, 0x31350...0x33479,
    ]
    static let hiraganaExtension: [ClosedRange<UInt32>] = [
        0x3001...0x3003, 0x3008...0x3011, 0x3013...0x301F, 0x3030...0x3035, 0x3037...0x3037, 0x303C...0x303D,
        0x3041...0x3096, 0x3099...0x30A0, 0x30FB...0x30FC, 0xFE45...0xFE46, 0xFF61...0xFF65, 0xFF70...0xFF70,
        0xFF9E...0xFF9F, 0x1B001...0x1B11F, 0x1B132...0x1B132, 0x1B150...0x1B152, 0x1F200...0x1F200,
    ]
}

/// A string viewed as JavaScript sees it: UTF-16 code units, sliced and measured in them.
struct UTF16Text {
    let units: [UInt16]

    init(_ text: String) { units = Array(text.utf16) }
    init(units: [UInt16]) { self.units = units }

    var count: Int { units.count }

    /// `text.slice(start, end)`, with both ends clamped to the text.
    func slice(_ start: Int, _ end: Int? = nil) -> String {
        let lower = Swift.max(0, Swift.min(start, units.count))
        let upper = Swift.max(lower, Swift.min(end ?? units.count, units.count))
        return String(decoding: units[lower ..< upper], as: UTF16.self)
    }
}

extension String {
    /// The length JavaScript reports: UTF-16 code units.
    var jsLength: Int { utf16.count }

    /// `slice(start, end)` in UTF-16 code units; negative values count from the end.
    func jsSlice(_ start: Int, _ end: Int? = nil) -> String {
        let units = Array(utf16)
        let count = units.count
        func clamp(_ value: Int) -> Int { value < 0 ? Swift.max(0, count + value) : Swift.min(value, count) }
        let lower = clamp(start)
        let upper = end.map(clamp) ?? count
        guard lower < upper else { return "" }
        return String(decoding: units[lower ..< upper], as: UTF16.self)
    }

    /// `startsWith` / `endsWith` / `includes` compared by UTF-16 code units, as JavaScript does.
    func jsHasPrefix(_ prefix: String) -> Bool { utf16.starts(with: prefix.utf16) }
    func jsHasSuffix(_ suffix: String) -> Bool { utf16.reversed().starts(with: suffix.utf16.reversed()) }

    func jsContains(_ other: String) -> Bool { jsIndex(of: other, from: 0) != nil }

    /// `indexOf(other, from)` in UTF-16 code units.
    func jsIndex(of other: String, from: Int) -> Int? {
        let haystack = Array(utf16), needle = Array(other.utf16)
        let start = Swift.max(0, from)
        guard needle.count <= haystack.count else { return nil }
        if needle.isEmpty { return Swift.min(start, haystack.count) }
        var index = start
        while index + needle.count <= haystack.count {
            if haystack[index] == needle[0], haystack[index ..< index + needle.count].elementsEqual(needle) { return index }
            index += 1
        }
        return nil
    }

    /// Strings compared as JavaScript compares them: code unit by code unit, not by canonical equivalence.
    func jsEquals(_ other: String) -> Bool { utf16.elementsEqual(other.utf16) }
}
