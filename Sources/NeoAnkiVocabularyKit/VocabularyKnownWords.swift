import Foundation

/// Compare spellings as a reader would. Must match `VocabularyTerm.matchKey` in NeoAnkiCore and
/// `matchKey` in the Chrome companion; `NeoAnkiCore/Tests/Fixtures/vocabulary-match-keys.json`
/// holds the shared test vectors.
public enum VocabularyMatchKey {
    static let stressMarkedLanguages: Set<String> = ["uk", "ru", "be"]
    static let apostropheLanguages: Set<String> = ["uk", "be"]
    static let stressableVowels: Set<Character> = ["а", "е", "є", "и", "і", "ї", "о", "у", "ю", "я", "ё", "э", "ы"]

    public static func primaryLanguage(_ language: String) -> String {
        language.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
            .lowercased().split(separator: "-").first.map(String.init) ?? ""
    }

    public static func make(_ text: String, language: String) -> String {
        let primary = primaryLanguage(language)
        var value = text.precomposedStringWithCanonicalMapping.lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: "\u{3C2}", with: "\u{3C3}")
        if stressMarkedLanguages.contains(primary) {
            let scalars = value.decomposedStringWithCanonicalMapping.unicodeScalars
                .filter { $0.value != 0x301 && $0.value != 0x300 }
            value = String(String.UnicodeScalarView(scalars)).precomposedStringWithCanonicalMapping
        }
        if apostropheLanguages.contains(primary) {
            value = value.replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{02BC}", with: "'")
        }
        return value
    }

    /// Spellings a dictionary may store for `key`: as written and, for languages whose dictionaries
    /// mark stress, with an acute accent on each vowel, and with each apostrophe variant.
    static func dictionarySpellings(of key: String, language: String) -> [String] {
        let primary = primaryLanguage(language)
        var spellings = [key]
        if stressMarkedLanguages.contains(primary) {
            let characters = Array(key)
            for (index, character) in characters.enumerated() where stressableVowels.contains(character) {
                var stressed = characters
                stressed.insert("\u{301}", at: index + 1)
                spellings.append(String(stressed))
            }
        }
        if apostropheLanguages.contains(primary), key.contains("'") {
            spellings += spellings.flatMap { spelling in
                ["\u{2019}", "\u{02BC}"].map { spelling.replacingOccurrences(of: "'", with: $0) }
            }
        }
        return spellings
    }
}

public extension VocabularyPack {
    /// The largest number of words resolved in one call.
    static let maximumResolvedWords = 2_000

    /// The dictionary forms each word may belong to, keyed by the word as given. Words the pack
    /// does not contain are omitted. Each word lists at most eight dictionary forms.
    func resolveDictionaryForms(of words: [String], language: String) throws -> [String: [String]] {
        guard words.count <= Self.maximumResolvedWords else {
            throw VocabularyPackError.limitExceeded("resolve at most \(Self.maximumResolvedWords) words at a time")
        }
        return try database.resolveDictionaryForms(of: words, language: language, entryCount: manifest.entryCount)
    }

    /// Dictionary forms ranked from most to least frequent. `offset` and `limit` select a band;
    /// `sample` picks that many evenly spaced words from the band instead of all of them.
    func frequencyBand(language: String, offset: Int, limit: Int, sample: Int? = nil) throws -> (words: [String], total: Int) {
        guard offset >= 0, (1...20_000).contains(limit) else {
            throw VocabularyPackError.limitExceeded("choose a band of 1 to 20,000 words")
        }
        let band = try database.rankedCanonicalForms(languagePrimary: VocabularyMatchKey.primaryLanguage(language),
                                                     offset: offset, limit: limit)
        guard let sample, sample > 0, sample < band.words.count else { return band }
        let step = Double(band.words.count) / Double(sample)
        return ((0..<sample).map { band.words[Int(Double($0) * step + step / 2)] }, band.total)
    }
}

extension VocabularySQLiteDatabase {
    func resolveDictionaryForms(of words: [String], language: String, entryCount: Int) throws -> [String: [String]] {
        let primary = VocabularyMatchKey.primaryLanguage(language)
        var searchKeysByWord: [String: [String]] = [:]
        for word in Set(words) where !word.isEmpty && word.utf8.count <= 256 {
            let key = VocabularyMatchKey.make(word, language: language)
            searchKeysByWord[word] = VocabularyMatchKey.dictionarySpellings(of: key, language: language)
                .map(VocabularySearchKey.make)
        }
        let found = try canonicalForms(searchKeys: searchKeysByWord.values.flatMap { $0 },
                                       languagePrimary: primary, entryCount: entryCount)
        var result: [String: [String]] = [:]
        for (word, keys) in searchKeysByWord {
            var seen: Set<String> = []
            let forms = keys.flatMap { found[$0] ?? [] }.filter { seen.insert(VocabularyMatchKey.make($0, language: language)).inserted }
            if !forms.isEmpty { result[word] = Array(forms.prefix(8)) }
        }
        if primary == "ja" {
            try resolveJapaneseConjugations(of: Array(searchKeysByWord.keys), language: language, into: &result)
            // A lone kana other than the copula だ and し is a piece left over from a longer word (り, ら,
            // く), not a word: its entries (利, 等, 九) are unrelated.
            result = result.filter { word, _ in
                word == "だ" || word == "し" || word.count != 1 || !word.unicodeScalars.allSatisfy { (0x3041...0x30FA).contains($0.value) }
            }
        }
        return result
    }

    /// Japanese words resolve to their dictionary forms best first, and conjugated words to the
    /// verbs and adjectives they inflect from, checked against the part of speech of each
    /// candidate's entry (`JapaneseDeinflection.dictionaryForms(of:entries:)`).
    private func resolveJapaneseConjugations(of words: [String], language: String, into result: inout [String: [String]]) throws {
        var candidates: [(word: String, key: String)] = []
        var keys: Set<String> = []
        for word in words {
            let key = VocabularyMatchKey.make(word, language: language)
            let found = JapaneseDeinflection.candidates(of: key)
            guard !found.isEmpty || result[word] != nil || key == "し" else { continue }
            candidates.append((word, key))
            keys.insert(VocabularySearchKey.make(key))
            for candidate in found { keys.insert(VocabularySearchKey.make(candidate.base)) }
            if key == "し" { keys.insert("する") }
            // もんだ may be もん and the copula (see `dictionaryForms(of:entries:)`).
            if key.hasSuffix("んだ") { keys.insert(VocabularySearchKey.make(String(key.dropLast()))) }
        }
        guard !candidates.isEmpty else { return }
        let entries = try japaneseEntries(searchKeys: keys, languagePrimary: "ja")
        // し alone is the stem of する (実験をし, 大胆な理論を); its own entries (詩, 死) are other words.
        if candidates.contains(where: { $0.key == "し" }), let suru = entries["する"]?.filter({ $0.classes.contains(.suru) }),
           !suru.isEmpty {
            result[candidates.first { $0.key == "し" }!.word] = Array(Set(suru.map(\.canonical))).sorted()
        }
        for (word, key) in candidates where key != "し" {
            guard let forms = JapaneseDeinflection.dictionaryForms(of: key, entries: { entries[VocabularySearchKey.make($0)] ?? [] })
            else { continue }
            result[word] = forms.isEmpty ? nil : Array(forms.prefix(JapaneseDeinflection.maximumForms))
        }
    }
}
