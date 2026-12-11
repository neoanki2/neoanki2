import Foundation
import NeoAnkiVocabularyKit

/// What a reader selected: the expression as written on the page, its languages, and where it
/// stands in its sentence.
public struct ReadingLookupRequest: Codable, Hashable, Sendable {
    /// The expression as written ("He", "door-nail", "м’яса", "食べました").
    public var text: String
    /// The page's learning language ("en", "uk-UA").
    public var language: String
    /// The language meanings are shown in ("en").
    public var meaningLanguage: String
    public var context: ReadingLookupContext

    public init(text: String, language: String, meaningLanguage: String, context: ReadingLookupContext = .init()) {
        self.text = text
        self.language = language
        self.meaningLanguage = meaningLanguage
        self.context = context
    }
}

/// Where an expression stands: the text of its sentence before it, or whether it starts its
/// sentence (`initial`), which wins when both are given. Without either, it does not start one.
public struct ReadingLookupContext: Codable, Hashable, Sendable {
    public var before: String?
    public var initial: Bool?

    public init(before: String? = nil, initial: Bool? = nil) {
        self.before = before
        self.initial = initial
    }

    /// Whether a capitalized expression may be an ordinary lowercase word (He, Do, In).
    public var startsSentence: Bool { initial ?? before.map(ReadingLookup.startsSentence(before:)) ?? false }
}

/// The word panel's and One-Click's answer for an expression.
public struct ReadingLookupResult: Codable, Hashable, Sendable {
    /// The dictionary form a judgment of the expression is saved with, when the entries agree on one.
    public var lemma: String?
    /// Meanings in the order the panel offers them.
    public var meanings: [ReadingMeaning]
    /// A function-word or capitalization note ("Function word (pronoun). …").
    public var note: String?
    /// Whether the panel may pick a meaning for the reader; false offers meanings only by choice
    /// (function words, words found only in other capitals).
    public var automatic: Bool
    /// The entries One-Click takes its meaning from, or nil when it fills in none.
    public var oneClick: ReadingOneClick?

    /// The text the Card Creator's One-Click fills the meaning with, or nil.
    public var oneClickMeaning: String? { oneClick.flatMap { $0.meaning.isEmpty ? nil : $0.meaning } }

    public init(lemma: String? = nil, meanings: [ReadingMeaning] = [], note: String? = nil, automatic: Bool = true,
                oneClick: ReadingOneClick? = nil) {
        self.lemma = lemma
        self.meanings = meanings
        self.note = note
        self.automatic = automatic
        self.oneClick = oneClick
    }

    private enum CodingKeys: String, CodingKey { case lemma, meanings, note, automatic, oneClick, oneClickMeaning }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lemma = try container.decodeIfPresent(String.self, forKey: .lemma)
        meanings = try container.decode([ReadingMeaning].self, forKey: .meanings)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        automatic = try container.decode(Bool.self, forKey: .automatic)
        oneClick = try container.decodeIfPresent(ReadingOneClick.self, forKey: .oneClick)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(lemma, forKey: .lemma)
        try container.encode(meanings, forKey: .meanings)
        try container.encodeIfPresent(note, forKey: .note)
        try container.encode(automatic, forKey: .automatic)
        try container.encodeIfPresent(oneClick, forKey: .oneClick)
        try container.encodeIfPresent(oneClickMeaning, forKey: .oneClickMeaning)
    }
}

/// The exact-lookup entries One-Click uses: those of `spelling` (the expression, a base form, or
/// a compound spelling), best first, and the meaning it fills in from the first.
public struct ReadingOneClick: Codable, Hashable, Sendable {
    public var spelling: String
    public var entryIDs: [String]
    public var meaning: String

    public init(spelling: String, entryIDs: [String], meaning: String) {
        self.spelling = spelling
        self.entryIDs = entryIDs
        self.meaning = meaning
    }
}

/// Meanings for an expression a reader selected, from the installed dictionaries: the port of the
/// Chrome companion's word-panel lookup (`readingDictionary` in reading-worker.js) and One-Click
/// meaning (`lookUpMeaning` in creator-worker.js).
///
/// `selected` is the dictionary the reader chose. The panel looks there first, then in the other
/// `installed` dictionaries for the language, in their order; One-Click uses `selected` alone.
/// Dictionary forms come from the packs `formsDictionaries` picks.
public struct ReadingLookup: Sendable {
    public var selected: (any ReadingDictionary)?
    public var installed: [any ReadingDictionary]

    public init(selected: (any ReadingDictionary)?, installed: [any ReadingDictionary]) {
        self.selected = selected
        self.installed = installed
    }

    /// The panel's meanings and One-Click's for `request`.
    public func lookUp(_ request: ReadingLookupRequest) async -> ReadingLookupResult {
        let initial = request.context.startsSentence
        async let panel = panel(request.text, language: request.language, meaningLanguage: request.meaningLanguage, initial: initial)
        async let click = oneClick(request.text, language: request.language, initial: initial)
        var result = await panel
        result.oneClick = await click
        return result
    }

    // MARK: Spellings

    /// Words to look up, in order, for a selection: the selection itself, then for one English word
    /// its regular base forms (dictionaries such as Open English WordNet list only irregular forms,
    /// so "animals" and "looked" have no entry of their own); contractions and possessives keep
    /// their own spelling only. A hyphenated compound (door-nail, to-morrow) is also looked up
    /// spaced and closed (door nail, doornail), and with the base of its last part (pine-apples).
    public static func spellings(_ text: String, language: String) -> [String] {
        let word = LookupText.trim(text)
        guard !word.isEmpty else { return [] }
        let compounds = EnglishMorphology.compoundSpellings(word, language: language)
        if !compounds.isEmpty {
            var seen = Set<[UInt16]>()
            return ([word] + compounds).filter { seen.insert(Array($0.utf16)).inserted }
        }
        guard LookupText.primaryCode(language) == "en", !word.isEmpty,
              word.unicodeScalars.allSatisfy({ ("A" ... "Z").contains($0) || ("a" ... "z").contains($0) }) else { return [word] }
        return [word] + EnglishMorphology.bases(word.lowercased())
    }

    /// Whether a word starts its sentence, given the sentence's text before it: nothing but spaces,
    /// opening quotes, brackets, and dashes; or an opening quote after punctuation and a space,
    /// which starts quoted speech ('No,' said Lizzie, 'No, no'), but not a quoted word (in “May”).
    public static func startsSentence(before: String) -> Bool {
        func isOpening(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.properties.generalCategory {
            case .openPunctuation, .initialPunctuation: true
            default: scalar == "\"" || scalar == "'"
            }
        }
        func isClosing(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.properties.generalCategory {
            case .closePunctuation, .finalPunctuation: true
            default: scalar == "\"" || scalar == "'"
            }
        }
        let scalars = Array(before.unicodeScalars)
        if scalars.allSatisfy({ scalar in
            ReadingText.isJavaScriptSpace(scalar) || scalar.properties.generalCategory == .dashPunctuation || isOpening(scalar)
                || scalar == "*" || scalar == "_"
        }) { return true }
        // [.!?,:;—][\p{Pe}\p{Pf}"']*\s+[\p{Ps}\p{Pi}"']+$, read from the end. The classes are
        // disjoint in turn, so each run is as long as it can be.
        var index = scalars.count
        func run(_ test: (Unicode.Scalar) -> Bool) -> Int {
            let end = index
            while index > 0, test(scalars[index - 1]) { index -= 1 }
            return end - index
        }
        guard run(isOpening) > 0, run(ReadingText.isJavaScriptSpace) > 0 else { return false }
        _ = run(isClosing)
        return index > 0 && [".", "!", "?", ",", ":", ";", "\u{2014}"].contains(scalars[index - 1])
    }

    // MARK: Dictionary forms

    /// The dictionaries asked for dictionary forms in `language`: the selected one when it covers
    /// the language and has morphology; otherwise the selected one if it covers the language, then
    /// other installed dictionaries for the language with morphology, at most `limit` in all.
    public func formsDictionaries(language: String, limit: Int = 3) -> [any ReadingDictionary] {
        let list = installed.filter { $0.covers(language) }
        let selectedID = selected?.id
        let chosen = list.first { $0.id == selectedID }
        if let chosen, chosen.capabilities.contains(.morphology) { return [chosen] }
        let others = list.filter { $0.id != selectedID && $0.capabilities.contains(.morphology) }
        return Array(((chosen.map { [$0] } ?? []) + others).prefix(limit))
    }

    /// The dictionary forms of `word`, merged from `formsDictionaries` in order. A dictionary that
    /// fails is skipped; when every one fails, there are none.
    func dictionaryForms(of word: String, language: String) async -> [String] {
        guard !word.isEmpty, word.utf8.count <= 256 else { return [] }
        let dictionaries = formsDictionaries(language: language)
        var forms: [String] = []
        var seen = Set<[UInt16]>()
        for dictionary in dictionaries {
            guard let found = try? await dictionary.dictionaryForms(of: [word], language: language) else { continue }
            for form in found[word] ?? [] where seen.insert(Array(form.utf16)).inserted { forms.append(form) }
        }
        return forms
    }

    // MARK: The word panel

    /// One dictionary's answer for a spelling, before notes.
    struct Meanings {
        var meanings: [ReadingMeaning] = []
        var otherCapitalization = false
        var ownCapitalized = false
        var lemma: String?
        var closedClass = false
        var spelling: String?
        var ownSpelling = false
    }

    private static let ukrainianReference = try! NSRegularExpression(
        pattern: "^(?:Те саме, що|Див\\.)[\\t\\n\\u000B\\f\\r \\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF]+([\\p{L}\\p{M}'’ʼ-]+)\\.?$",
        options: [.caseInsensitive]
    )
    private static let referenceRemainder = try! NSRegularExpression(
        pattern: "^\\)\\.[\\t\\n\\u000B\\f\\r \\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF]+"
    )

    private static func reference(in meaning: String) -> String? {
        let range = NSRange(meaning.startIndex..., in: meaning)
        guard let match = ukrainianReference.firstMatch(in: meaning, range: range),
              let word = Range(match.range(at: 1), in: meaning) else { return nil }
        return String(meaning[word])
    }

    /// The entries of `expression` in one dictionary and the meanings they give (`lookUpMeanings`).
    /// `written` is the base spelled like the capitalized word it comes from (Americans: American).
    func meanings(in dictionary: any ReadingDictionary, of expression: String, language: String, meaningLanguage: String,
                  initial: Bool, written: String) async throws -> Meanings {
        func search(_ word: String) async throws -> [LexicalEntry] {
            ReadingEntryRanking.inWordsAlphabet(try await dictionary.exactEntries(for: word, language: language), for: word)
        }
        let entries = ReadingEntryRanking.ranked(try await search(expression), for: expression, initial: initial)
        // Only capitalized entries for a lowercase word (it: IT; windows: Windows) are not its own.
        let other = ReadingEntryRanking.onlyOtherCapitalization(entries, for: written, initial: initial)
        var meanings: [ReadingMeaning] = []
        for gloss in ReadingMeanings.definitions(entries, language: language, meaningLanguage: meaningLanguage) {
            guard LookupText.primaryCode(gloss.language) == "uk", let reference = Self.reference(in: gloss.meaning) else {
                meanings.append(gloss)
                continue
            }
            // Follow one dictionary cross-reference and keep the original entry's example for the card.
            let referred = (try? await search(ReadingText.withoutStress(reference, language: language))) ?? []
            if let definition = ReadingMeanings.definitions(referred, language: language, meaningLanguage: meaningLanguage)
                .first(where: { Self.reference(in: $0.meaning) == nil }) {
                var value = gloss
                let text = definition.meaning
                value.meaning = "\(reference) — " + Self.referenceRemainder.stringByReplacingMatches(
                    in: text, range: NSRange(text.startIndex..., in: text), withTemplate: ""
                )
                meanings.append(value)
            }
        }
        // Only other capitals, but spelled as written (a sentence-initial Mr): a last resort that is
        // the word's own (`ownCapitalized`).
        let capitalized = other && ReadingEntryRanking.ownCapitalized(entries, for: expression)
        return Meanings(
            meanings: meanings, otherCapitalization: other, ownCapitalized: capitalized,
            lemma: !other || capitalized ? ReadingEntryRanking.lemma(of: entries, language: language) : nil,
            closedClass: ReadingEntryRanking.hasClosedClassEntry(entries), spelling: expression,
            ownSpelling: entries.contains { LookupText.same($0.lookupCanonical, expression) }
        )
    }

    /// The word panel's meanings for `expression` (`dictionaryMeanings` and `withNotes`).
    ///
    /// The selected dictionary first, then other installed dictionaries for the language. A word
    /// without meanings of its own is then looked up by its regular English base forms
    /// ("animals" → animal), then by its dictionary forms (食べました → 食べる). Meanings under
    /// another capitalization only are the last resort.
    public func panel(_ expression: String, language: String, meaningLanguage: String, initial: Bool = false) async
        -> ReadingLookupResult {
        let found = await dictionaryMeanings(expression, language: language, meaningLanguage: meaningLanguage, initial: initial)
        return Self.withNotes(found, expression: expression, language: language, initial: initial)
    }

    func dictionaryMeanings(_ expression: String, language: String, meaningLanguage: String, initial: Bool) async -> Meanings {
        guard let selected else { return Meanings() }
        let spellings = Self.spellings(expression, language: language)
        guard let word = spellings.first else { return Meanings() }
        var otherCase: Meanings?
        // A result with meanings of the word's own; one under another capitalization only is kept
        // for the end (`otherCase`).
        func own(_ result: Meanings) -> Bool {
            if !result.meanings.isEmpty, result.otherCapitalization {
                if otherCase == nil { otherCase = result }
                return false
            }
            return !result.meanings.isEmpty
        }
        let primary = LookupText.primaryCode(language)
        func inDictionaries(_ spelling: String) async -> Meanings {
            func lookup(_ dictionary: any ReadingDictionary) async -> Meanings {
                let same = LookupText.same(spelling, expression)
                return (try? await meanings(
                    in: dictionary, of: spelling, language: language, meaningLanguage: meaningLanguage,
                    initial: same ? initial : false,
                    written: same ? expression : ReadingEntryRanking.writtenLike(spelling, word: expression)
                )) ?? Meanings()
            }
            let first = await lookup(selected)
            if own(first) { return first }
            for dictionary in installed where dictionary.id != selected.id
                && dictionary.languages.contains(where: { LookupText.primaryCode($0) == primary }) {
                let fallback = await lookup(dictionary)
                if own(fallback) { return fallback }
            }
            var result = first
            if result.otherCapitalization { result.meanings = [] }
            return result
        }
        // Japanese forms come best first, and a conjugated word's own entries are often unrelated
        // (来た, the interjection "here goes!"): its first dictionary form is looked up first.
        if primary == "ja", let lemma = await dictionaryForms(of: word, language: language).first, !LookupText.same(lemma, word) {
            var found = await inDictionaries(lemma)
            if !found.meanings.isEmpty {
                found.lemma = lemma
                return found
            }
        }
        let itself = await inDictionaries(word)
        if !itself.meanings.isEmpty { return itself }
        for base in spellings.dropFirst() {
            let found = await inDictionaries(base)
            if !found.meanings.isEmpty { return found }
        }
        // A lowercase word's capitalized dictionary forms (it: IT) are other words.
        let lowercase = LookupText.isLowercase(word)
        let lemmas = await dictionaryForms(of: word, language: language).filter {
            !LookupText.same($0, word) && (!lowercase || LookupText.isLowercase($0))
        }
        var found: [Meanings] = []
        for lemma in lemmas {
            var result = await inDictionaries(lemma)
            if !result.meanings.isEmpty {
                result.lemma = result.lemma ?? lemma
                found.append(result)
            }
        }
        if found.isEmpty, var value = otherCase, value.ownCapitalized {
            value.otherCapitalization = false
            value.ownCapitalized = false
            return value
        }
        if found.isEmpty {
            guard var value = otherCase else { return itself }
            value.lemma = nil
            return value
        }
        // Several dictionary forms (いた: 居る, 射る) offer all their meanings and save no lemma.
        return Meanings(
            meanings: found.flatMap(\.meanings), lemma: found.count == 1 ? found[0].lemma : nil,
            closedClass: found.contains(where: \.closedClass), spelling: found.count == 1 ? found[0].spelling : nil
        )
    }

    /// The panel's result with its notes. An English function word whose dictionary entries are
    /// other words (it, he, will: the acronym IT, helium, the noun "will") gets a note; below the
    /// coverage threshold its meanings are not offered automatically. Meanings found only under
    /// another capitalization are not either.
    static func withNotes(_ result: Meanings, expression: String, language: String, initial: Bool) -> ReadingLookupResult {
        let ownSpelling = result.ownSpelling && result.spelling.map { LookupText.same($0, expression) } == true
        var value = ReadingLookupResult(lemma: result.lemma, meanings: result.meanings)
        if let word = ReadingFunctionWords.functionWord(of: expression, spelling: result.spelling, language: language,
                                                        initial: initial, ownSpelling: ownSpelling),
           !result.closedClass {
            value.note = ReadingFunctionWords.note(for: word, listed: !result.meanings.isEmpty)
            value.automatic = word.automatic && !result.otherCapitalization
            return value
        }
        if result.otherCapitalization {
            value.automatic = false
            value.note = "The dictionary lists this word only with other capitalization."
        }
        return value
    }

    // MARK: One-Click

    /// The exact-lookup entries One-Click takes a meaning from: those of the first spelling from
    /// `spellings` that has entries of its own, best first, where `search(spelling)` returns a
    /// dictionary's exact-lookup entries. Entries under another capitalization only are not the
    /// word's own (windows: Windows, so the base window is used; it: only IT, so nothing). An
    /// English function word below the coverage threshold gets nothing, unless the dictionary lists
    /// it as a function word itself.
    public static func oneClickEntries(
        _ text: String, language: String, initial: Bool = false,
        spellings: (String, String) -> [String] = ReadingLookup.spellings(_:language:),
        search: (String) async throws -> [LexicalEntry]
    ) async rethrows -> (spelling: String, entries: [LexicalEntry])? {
        let word = LookupText.trim(text)
        func accept(_ spelling: String, _ entries: [LexicalEntry]) -> (spelling: String, entries: [LexicalEntry])? {
            // The function word may be the base that supplied the entries (cannot: can).
            let functional = ReadingFunctionWords.functionWord(
                of: word, spelling: spelling, language: language, initial: initial,
                ownSpelling: entries.contains { LookupText.same($0.lookupCanonical, word) }
            )
            if let functional, !functional.automatic, !ReadingEntryRanking.hasClosedClassEntry(entries) { return nil }
            return (spelling, entries)
        }
        var capitalized: [LexicalEntry]?
        for spelling in spellings(word, language) {
            let isWord = LookupText.same(spelling, word)
            let options = isWord && initial
            let entries = ReadingEntryRanking.ranked(try await search(spelling), for: spelling, initial: options)
            if entries.isEmpty { continue }
            if ReadingEntryRanking.onlyOtherCapitalization(
                entries, for: ReadingEntryRanking.writtenLike(spelling, word: word), initial: options
            ) {
                // A sentence-initial Mr or Christmas: its own entries, unless a base form has some.
                if isWord, ReadingEntryRanking.ownCapitalized(entries, for: word), capitalized == nil { capitalized = entries }
                continue
            }
            return accept(spelling, entries)
        }
        return capitalized.flatMap { accept(word, $0) }
    }

    /// One-Click's meaning for a short selection (a word or phrase of up to four words) from the
    /// selected dictionary: the best ranked entry for the selection, else for its regular English
    /// base form ("animals" → animal) or the spellings of a hyphenated compound (to-morrow →
    /// tomorrow). Nil when nothing fits or the dictionary fails.
    public func oneClick(_ text: String, language: String, initial: Bool = false) async -> ReadingOneClick? {
        guard let selected, !text.isEmpty, LookupText.whitespaceParts(text) <= 4 else { return nil }
        let primary = LookupText.primaryCode(language)
        do {
            guard let found = try await Self.oneClickEntries(text, language: language, initial: initial, search: { spelling in
                ReadingEntryRanking.inWordsAlphabet(
                    try await selected.exactEntries(for: spelling, language: primary.isEmpty ? nil : primary), for: spelling
                )
            }) else { return nil }
            return ReadingOneClick(spelling: found.spelling, entryIDs: found.entries.map(\.id),
                                   meaning: ReadingMeanings.oneClickMeaning(found.entries.first))
        } catch {
            return nil
        }
    }
}
