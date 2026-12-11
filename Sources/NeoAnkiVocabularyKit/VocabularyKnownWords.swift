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

    static let ukrainianConsonants: Set<Character> = Set("бвгґджзйклмнпрстфхцчшщ")
    static let ukrainianIotatedVowels: Set<Character> = ["я", "ю", "є", "ї"]
    /// Letters an apostrophe follows before я, ю, є, ї.
    static let apostropheConsonants: Set<Character> = ["б", "п", "в", "м", "ф", "р"]
    /// The loanword suffixes whose и older spellings wrote for і: -ика (економика), -ичн-, -икац-,
    /// -ифік-, -иці-, -изац-. `modern_spellings` in Scripts/build-reading-fixture-packs.py matches it.
    nonisolated(unsafe) static let loanwordSuffix = try! Regex("^и(к(а|и|у|ою|ам|ами|ах|і)$|чн|кац|фік|ці[яює]|зац)")

    /// Modern spellings an older Ukrainian text may stand for, as match keys, most certain first.
    /// Used only for a word that resolves to nothing as written, so it never changes a word the
    /// dictionary knows, and it never changes `make`, which keys stored judgments.
    ///
    /// - Kulishivka and Zhelekhivka: ї for і after a consonant (осїннї → осінні); ъ for the
    ///   apostrophe (кровъю → кров'ю); ь for it before я, ю, є, ї (сімьї → сім'ї).
    /// - 1920s spelling: ґ in loanwords (ґенетичної → генетичної), with льо for ло (соціольоґії).
    /// - Galician spelling: no apostrophe after a labial or р (памятках, обєктивно, імя), -ннє for
    ///   -ння (питаннє), -єть for -ється (спираєть), и for і in the suffixes of loanwords of eight
    ///   letters or more (публикацією, економики).
    static func modernSpellings(of key: String, language: String) -> [String] {
        guard primaryLanguage(language) == "uk", !key.isEmpty else { return [] }
        let letters = Array(key)
        var modern: [Character] = []
        for (index, letter) in letters.enumerated() {
            let previous = index > 0 ? letters[index - 1] : nil
            let next = index + 1 < letters.count ? letters[index + 1] : nil
            switch letter {
            case "ї" where previous.map(ukrainianConsonants.contains) == true: modern.append("і")
            case "ъ": modern.append("'")
            // After a labial or р only: мільярд and ательє keep their ь.
            case "ь" where previous.map(apostropheConsonants.contains) == true
                && next.map(ukrainianIotatedVowels.contains) == true: modern.append("'")
            case "ґ": modern.append("г")
            default: modern.append(letter)
            }
        }
        let base = String(modern)
        var spellings = [base]
        if key.contains("ґ") { spellings.append(base.replacingOccurrences(of: "льо", with: "ло")) }

        let characters = Array(base)
        var apostrophes = ""
        for (index, letter) in characters.enumerated() {
            apostrophes.append(letter)
            // Not after another consonant of the root (свято), and at the start of a word not before
            // ю, which loanwords begin with (бюро, бюджет; but мясо → м'ясо).
            if apostropheConsonants.contains(letter), index + 1 < characters.count,
               ukrainianIotatedVowels.contains(characters[index + 1]),
               index == 0 ? characters[index + 1] != "ю"
                   : !ukrainianConsonants.contains(characters[index - 1]) || characters[index - 1] == "р" {
                apostrophes.append("'")
            }
        }
        var galician = [apostrophes]
        for (ending, modernEnding) in [("ннє", "ння"), ("єть", "ється")] where base.hasSuffix(ending) {
            galician.append(String(base.dropLast(ending.count)) + modernEnding)
        }
        // Only in the suffixes of loanwords, and only in words of eight letters or more: економика,
        // публикація, етнографичний. Elsewhere и is mostly right as written, and a modern word the
        // pack lacks would read as another (провалив is not провал, квиточкам is not квіточка).
        // As modern spelling does, и stays after д, т, з, с, ц, ч, ш, ж, р (математика, генетичний).
        for (index, letter) in characters.enumerated() where letter == "и" && characters.count >= 8 && index > 0
            && !"дтзсцчшжр".contains(characters[index - 1])
            && String(characters[index...]).prefixMatch(of: loanwordSuffix) != nil {
            var replaced = characters
            replaced[index] = "і"
            galician.append(String(replaced))
        }
        spellings += galician
        var seen: Set<String> = [key]
        return spellings.filter { seen.insert($0).inserted }
    }
}

/// A dictionary form found for a search key: the entry's canonical form, and whether the key
/// matched that canonical form itself (a headword) rather than one of the entry's listed forms.
struct DictionaryFormMatch: Equatable, Sendable {
    let canonical: String
    let headword: Bool
}

enum DictionaryFormRanking {
    /// Letters of the scripts whose words can be told apart by alphabet.
    enum Alphabet { case latin, cyrillic, greek }

    static func alphabets(of text: String) -> Set<Alphabet> {
        var result: Set<Alphabet> = []
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            switch scalar.value {
            case 0x41...0x5A, 0x61...0x7A, 0xAA, 0xBA, 0xC0...0x24F, 0x1E00...0x1EFF, 0x2C60...0x2C7F, 0xA720...0xA7FF:
                result.insert(.latin)
            case 0x400...0x52F, 0x1C80...0x1C8F, 0x2DE0...0x2DFF, 0xA640...0xA69F: result.insert(.cyrillic)
            case 0x370...0x3FF, 0x1F00...0x1FFF: result.insert(.greek)
            default: break
            }
        }
        return result
    }

    static func isCapitalized(_ text: String) -> Bool {
        text.first(where: \.isLetter)?.isUppercase == true
    }

    /// German and Luxembourgish capitalize every noun, so a capitalized form is no proper name.
    static let nounCapitalizingLanguages: Set<String> = ["de", "lb"]

    /// The dictionary forms of `word` from its matches, in the order the resolver reports them:
    /// - forms in another alphabet than the word (Latin, Cyrillic, Greek) are dropped: *ja* is not
    ///   я, and *i* is not І; words in other scripts keep every form;
    /// - a capitalized form (a name, an acronym) is dropped when a lowercase one exists, except in
    ///   German and Luxembourgish: мене is я, not Мен (Maine); *be* is be, not Be (beryllium);
    /// - headword matches come before matches of listed forms, otherwise in the given order;
    /// - one spelling per match key: the word as written, else the lowercase one, else the first.
    static func forms(_ matches: [DictionaryFormMatch], of word: String, language: String) -> [String] {
        let primary = VocabularyMatchKey.primaryLanguage(language)
        let written = alphabets(of: word)
        var candidates = matches.filter { match in
            guard !written.isEmpty else { return true }
            let own = alphabets(of: match.canonical)
            return own.isEmpty || !own.isDisjoint(with: written)
        }
        if !nounCapitalizingLanguages.contains(primary), candidates.contains(where: { !isCapitalized($0.canonical) }) {
            candidates.removeAll { isCapitalized($0.canonical) }
        }
        candidates = candidates.filter(\.headword) + candidates.filter { !$0.headword }
        var order: [String] = []
        var chosen: [String: String] = [:]
        for candidate in candidates.map(\.canonical) {
            let key = VocabularyMatchKey.make(candidate, language: language)
            guard let current = chosen[key] else {
                order.append(key)
                chosen[key] = candidate
                continue
            }
            func preference(_ value: String) -> Int { value == word ? 0 : value == value.lowercased() ? 1 : 2 }
            if preference(candidate) < preference(current) { chosen[key] = candidate }
        }
        return order.compactMap { chosen[$0] }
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
            let forms = DictionaryFormRanking.forms(keys.flatMap { found[$0] ?? [] }, of: word, language: language)
            if !forms.isEmpty { result[word] = Array(forms.prefix(8)) }
        }
        // A word written in an older spelling (осїннї, кровъю) resolves through the first modern
        // spelling the pack knows, only when it resolves to nothing as written.
        var modernKeysByWord: [String: [[String]]] = [:]
        for word in searchKeysByWord.keys where result[word] == nil {
            let spellings = VocabularyMatchKey.modernSpellings(of: VocabularyMatchKey.make(word, language: language), language: language)
            if !spellings.isEmpty {
                modernKeysByWord[word] = spellings.map {
                    VocabularyMatchKey.dictionarySpellings(of: $0, language: language).map(VocabularySearchKey.make)
                }
            }
        }
        if !modernKeysByWord.isEmpty {
            let modern = try canonicalForms(searchKeys: modernKeysByWord.values.flatMap { $0.flatMap { $0 } },
                                            languagePrimary: primary, entryCount: entryCount)
            for (word, spellings) in modernKeysByWord {
                for keys in spellings {
                    let forms = DictionaryFormRanking.forms(keys.flatMap { modern[$0] ?? [] }, of: word, language: language)
                    if !forms.isEmpty {
                        result[word] = Array(forms.prefix(8))
                        break
                    }
                }
            }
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
