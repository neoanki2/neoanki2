import Foundation
import NeoAnkiCore

/// A block of page text Reading Mode analyzes: a paragraph, list item, or table cell.
public struct ReadingBlock: Codable, Equatable, Sendable {
    public var id: String
    public var text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

/// One unit of a block as Reading Mode underlines it.
public struct ReadingUnit: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A segmenter word, or Japanese pieces joined into a dictionary word.
        case word
        /// A hyphenated compound the dictionary knows (door-nail), joined into one word.
        case compound
        /// A tracked phrase: a multi-word spelling in Known Words, matched before single words.
        case phrase
    }

    /// UTF-16 offsets into the block's text, as JavaScript and DOM ranges count.
    public var start: Int
    public var end: Int
    public var text: String
    /// The match key Known Words use for `text`.
    public var key: String
    public var kind: Kind
    /// The dictionary forms the packs resolve `text` to, best first in Japanese.
    public var forms: [String]
    /// The dictionary form, when the packs agree on one (in Japanese, the best one).
    public var lemma: String?
    /// The dictionary form a judgment of this unit saves: `lemma`, unless it is the word itself in
    /// other capitals (it: IT).
    public var judgmentLemma: String?
    public var state: VocabularyReadingState
    /// Whether the vocabulary that decides `state` has cards, reviewed or not
    /// (`ReadingKnownWords.status(of:forms:)`). Always true for a learning unit.
    public var cards: Bool
    /// Counted as vocabulary and underlined. Numbers, symbols, and Japanese particles are not.
    public var countable: Bool

    public init(start: Int, end: Int, text: String, key: String, kind: Kind, forms: [String], lemma: String?,
                judgmentLemma: String?, state: VocabularyReadingState, cards: Bool = false, countable: Bool) {
        self.start = start
        self.end = end
        self.text = text
        self.key = key
        self.kind = kind
        self.forms = forms
        self.lemma = lemma
        self.judgmentLemma = judgmentLemma
        self.state = state
        self.cards = cards
        self.countable = countable
    }
}

/// The units of one block.
public struct ReadingBlockAnalysis: Codable, Equatable, Sendable {
    public var id: String
    public var units: [ReadingUnit]
}

/// The analysis of a batch of blocks.
public struct ReadingAnalysis: Codable, Equatable, Sendable {
    public var blocks: [ReadingBlockAnalysis]
    /// Coverage of the countable units of these blocks.
    public var coverage: ReadingCoverage
}

/// Dictionary forms the packs resolve match keys to: `POST /v1/vocabulary-packs/{id}/dictionary-forms`
/// over the packs Reading Mode reads (`ReadingRules.formsPacks`). Keys without forms may be left out.
public typealias ReadingFormsResolver = @Sendable (_ keys: [String]) async throws -> [String: [String]]

/// Dictionary forms already resolved, by match key, for one language and set of packs. Share one
/// across analyses so that analyzing again after a judgment asks the packs nothing new.
///
/// A cache holds at most `limit` keys; the oldest answers go first, so one long Japanese page,
/// which asks about tens of thousands of spans, does not empty it.
public final class ReadingFormsCache: @unchecked Sendable {
    private let lock = NSLock()
    private var forms: [String: [String]] = [:]
    /// Keys in the order they were first stored; `head` is the oldest still cached.
    private var order: [String] = []
    private var head = 0
    public let limit: Int

    public init(limit: Int = 200_000) {
        self.limit = max(1, limit)
    }

    public var count: Int { lock.withLock { forms.count } }

    func values(for keys: some Sequence<String>) -> (known: [String: [String]], missing: [String]) {
        lock.withLock {
            var known: [String: [String]] = [:]
            var missing: [String] = []
            for key in keys {
                if let value = forms[key] { known[key] = value } else { missing.append(key) }
            }
            return (known, missing)
        }
    }

    func store(_ values: [String: [String]]) {
        lock.withLock {
            for (key, value) in values {
                if forms.updateValue(value, forKey: key) == nil { order.append(key) }
            }
            while forms.count > limit, head < order.count {
                forms.removeValue(forKey: order[head])
                head += 1
            }
            if head > 4_096, head * 2 > order.count {
                order.removeFirst(head)
                head = 0
            }
        }
    }
}

/// Reading Mode's analysis of page text, ported from the Chrome companion's former JavaScript
/// (ReadingParityTests holds it to that JavaScript's frozen goldens): ICU word segmentation, Japanese pieces joined into dictionary words, hyphenated
/// compounds the dictionary knows, tracked phrases, each unit's dictionary forms and Known Words
/// state, and coverage. Each block is analyzed on its own, so a page can be analyzed in
/// screen-sized batches, the visible blocks first, with the same result as all at once.
public struct ReadingAnalyzer: Sendable {
    public let language: String
    public let knownWords: ReadingKnownWords
    private let resolveForms: ReadingFormsResolver
    private let cache: ReadingFormsCache
    private let segmenter: ReadingSegmenter
    private let japanese: Bool
    private let phrases: Set<String>
    private let phraseLimit: Int
    /// The most keys one `resolveForms` call asks about.
    public var batchLimit = 20000
    /// Allow a hyphenated spelling to join even if its dictionary entries are spaced phrases.
    public var joinsSpacedCompoundForms = true

    public init(language: String, knownWords: ReadingKnownWords, cache: ReadingFormsCache = ReadingFormsCache(),
                resolveForms: @escaping ReadingFormsResolver) {
        self.language = language
        self.knownWords = knownWords
        self.resolveForms = resolveForms
        self.cache = cache
        let segmenter = ReadingSegmenter(language: language)
        self.segmenter = segmenter
        japanese = ReadingText.primaryLanguage(language) == "ja"
        (phrases, phraseLimit) = ReadingRules.phraseSet(knownWords.expressions.keys, language: language, wordCount: segmenter.wordCount)
    }

    /// The units of each block, in block order, and their coverage.
    public func analyze(_ blocks: [ReadingBlock]) async throws -> ReadingAnalysis {
        var prepared = blocks.map(prepare)
        // Every text joining may consult, then each unit's own spelling and compound spellings.
        var texts = Set<String>()
        for block in prepared { texts.formUnion(block.lookups) }
        // Match keys are the costliest step; each text's key is computed once per call.
        var keyOfText: [String: String] = [:]
        keyOfText.reserveCapacity(texts.count)
        for text in texts { keyOfText[text] = key(text) }
        var forms = try await resolve(Set(keyOfText.values))
        var formsOfText: [String: [String]] = [:]
        if japanese {
            formsOfText.reserveCapacity(keyOfText.count)
            for (text, key) in keyOfText { formsOfText[text] = forms[key] ?? [] }
        }
        var units: [[Token]] = []
        units.reserveCapacity(prepared.count)
        for index in prepared.indices {
            try Task.checkCancellation()
            units.append(tokens(of: &prepared[index], forms: forms, formsOfText: formsOfText, keyOfText: keyOfText))
        }
        var later = Set<String>()
        for (index, tokens) in units.enumerated() {
            for unit in phraseUnits(tokens, block: prepared[index].units) where forms[unit.key] == nil && unit.countable {
                later.insert(unit.key)
            }
        }
        if !later.isEmpty { forms.merge(try await resolve(later)) { old, _ in old } }
        var result: [ReadingBlockAnalysis] = []
        result.reserveCapacity(prepared.count)
        var all: [ReadingUnit] = []
        for (index, tokens) in units.enumerated() {
            let block = prepared[index]
            let analysed = phraseUnits(tokens, block: block.units).map { unit(of: $0, forms: forms, compounds: block.compoundForms) }
            all.append(contentsOf: analysed)
            result.append(ReadingBlockAnalysis(id: block.id, units: analysed))
        }
        return ReadingAnalysis(blocks: result, coverage: ReadingCoverage(units: all))
    }

    // MARK: - Segmentation

    private struct Prepared {
        var id: String
        var units: UTF16Text
        var pieces: [ReadingSegment]
        var japanesePieces: [JapanesePiece] = []
        var chains: [(first: Int, last: Int, key: String, spellings: [String])] = []
        var lookups = Set<String>()
        /// Compound key → the forms of its first spelling the packs know.
        var compoundForms: [String: [String]] = [:]
    }

    /// A word-like token after joining, before phrases: UTF-16 offsets and text.
    struct Token {
        var index: Int
        var end: Int
        var text: String
        var compound = false
    }

    private func key(_ text: String) -> String { ReadingText.matchKey(text, language: language) }

    private func prepare(_ block: ReadingBlock) -> Prepared {
        let units = UTF16Text(block.text)
        let pieces = segmenter.words(units: units.units).filter(\.isWordLike)
        var prepared = Prepared(id: block.id, units: units, pieces: pieces)
        if japanese {
            prepared.japanesePieces = pieces.map { JapanesePiece(index: $0.index, length: $0.length, text: units.slice($0.index, $0.end)) }
            JapaneseWords.lookupTexts(prepared.japanesePieces, block: units, into: &prepared.lookups)
            return prepared
        }
        for piece in pieces {
            let text = units.slice(piece.index, piece.end)
            if ReadingRules.isCountableWord(text, language: language) { prepared.lookups.insert(text) }
        }
        for chain in ReadingCompounds.hyphenChains(pieces, block: units) {
            let chainKey = key(chain.text)
            var spellings = [chainKey]
            for spelling in EnglishMorphology.compoundSpellings(chainKey, language: language).map(key) where !spellings.contains(spelling) {
                spellings.append(spelling)
            }
            prepared.chains.append((chain.first, chain.last, chainKey, spellings))
            prepared.lookups.formUnion(spellings)
        }
        return prepared
    }

    private func tokens(of block: inout Prepared, forms: [String: [String]], formsOfText: [String: [String]],
                        keyOfText: [String: String]) -> [Token] {
        if japanese {
            var cache: [String: [String]] = [:]
            let formsOf: (String) -> [String] = { text in
                if let value = formsOfText[text] ?? cache[text] { return value }
                let value = forms[key(text)] ?? []
                cache[text] = value
                return value
            }
            let expressions = knownWords.expressions
            let marked: (String) -> Bool = { text in
                guard !expressions.isEmpty else { return false }
                return expressions[keyOfText[text] ?? key(text)] != nil
            }
            return JapaneseWords.words(block.japanesePieces, block: block.units, formsOf: formsOf, marked: marked)
                .map { Token(index: $0.index, end: $0.index + $0.length, text: $0.text) }
        }
        var tokens = block.pieces.map { Token(index: $0.index, end: $0.end, text: block.units.slice($0.index, $0.end)) }
        // A compound the dictionary knows under one of its spellings joins into one word with that
        // spelling's forms (door-nail: doornail); otherwise its parts stay apart.
        for chain in block.chains.reversed() {
            let found = chain.spellings.lazy.compactMap { spelling in
                forms[spelling].map { options in
                    joinsSpacedCompoundForms ? options : options.filter { !$0.contains(where: \.isWhitespace) }
                }
            }.first(where: { !$0.isEmpty })
            guard let found else { continue }
            block.compoundForms[chain.key] = found
            let joined = Token(index: tokens[chain.first].index, end: tokens[chain.last].end,
                               text: block.units.slice(tokens[chain.first].index, tokens[chain.last].end), compound: true)
            tokens.replaceSubrange(chain.first ... chain.last, with: [joined])
        }
        return tokens
    }

    // MARK: - Units

    struct PhraseUnit {
        var start: Int
        var end: Int
        var text: String
        var key: String
        var kind: ReadingUnit.Kind
        var countable: Bool
    }

    /// The tokens as reading units, the longest Known Words phrase starting at a token joined into
    /// one, keeping the tokens Reading Mode does not count as well.
    private func phraseUnits(_ tokens: [Token], block: UTF16Text) -> [PhraseUnit] {
        var units: [PhraseUnit] = []
        units.reserveCapacity(tokens.count)
        var index = 0
        while index < tokens.count {
            let head = tokens[index]
            var last = index
            if !phrases.isEmpty {
                var candidate = min(tokens.count - 1, index + phraseLimit - 1)
                while candidate > index {
                    if phrases.contains(key(block.slice(head.index, tokens[candidate].end))) {
                        last = candidate
                        break
                    }
                    candidate -= 1
                }
            }
            if last != index {
                let text = block.slice(head.index, tokens[last].end)
                units.append(PhraseUnit(start: head.index, end: tokens[last].end, text: text, key: key(text), kind: .phrase, countable: true))
            } else {
                units.append(PhraseUnit(start: head.index, end: head.end, text: head.text, key: key(head.text),
                                        kind: head.compound ? .compound : .word,
                                        countable: ReadingRules.isCountableWord(head.text, language: language)))
            }
            index = last + 1
        }
        return units
    }

    private func unit(of unit: PhraseUnit, forms: [String: [String]], compounds: [String: [String]]) -> ReadingUnit {
        let resolved = (unit.kind == .compound ? compounds[unit.key] : nil) ?? forms[unit.key] ?? []
        let lemma = Self.lemma(of: resolved, japanese: japanese)
        let status = knownWords.status(of: unit.key, forms: resolved)
        return ReadingUnit(start: unit.start, end: unit.end, text: unit.text, key: unit.key, kind: unit.kind, forms: resolved,
                           lemma: lemma, judgmentLemma: Self.judgmentLemma(lemma, key: unit.key, language: language),
                           state: status.state, cards: status.cards, countable: unit.countable)
    }

    /// The dictionary form of a word with `forms`: the one form, or in Japanese the best one.
    public static func lemma(of forms: [String], japanese: Bool) -> String? {
        forms.count == 1 || (japanese && !forms.isEmpty) ? forms[0] : nil
    }

    /// The lemma a judgment saves: a form that is the word itself in other capitals (it: IT) is not a lemma.
    public static func judgmentLemma(_ lemma: String?, key: String, language: String) -> String? {
        guard let lemma else { return nil }
        return ReadingText.matchKey(lemma, language: language) == key && !lemma.jsEquals(lemma.lowercased()) ? nil : lemma
    }

    // MARK: - Dictionary forms

    /// The dictionary forms of match keys, through the cache; keys without forms map to [].
    public func forms(ofKeys keys: some Sequence<String>) async throws -> [String: [String]] {
        try await resolve(Set(keys))
    }

    private func resolve(_ keys: Set<String>) async throws -> [String: [String]] {
        var (known, missing) = cache.values(for: keys)
        guard !missing.isEmpty else { return known }
        missing.sort()
        var index = 0
        while index < missing.count {
            try Task.checkCancellation()
            let batch = Array(missing[index ..< min(missing.count, index + max(1, batchLimit))])
            let answer = try await resolveForms(batch)
            var stored: [String: [String]] = [:]
            for key in batch { stored[key] = answer[key] ?? [] }
            cache.store(stored)
            known.merge(stored) { _, new in new }
            index += batch.count
        }
        return known
    }
}

/// Hyphenated compounds. ICU splits door-nail into door | nail; Reading Mode joins the parts again
/// when the dictionary knows the compound, and otherwise keeps them apart (whisk-tailed). Parts are
/// joined by exactly one hyphen (U+002D, U+2010, U+2011); "--" and dashes separate words.
enum ReadingCompounds {
    /// Runs of 2 to `EnglishMorphology.compoundParts` word pieces joined by single hyphens, with
    /// indexes into `pieces`.
    static func hyphenChains(_ pieces: [ReadingSegment], block: UTF16Text) -> [(first: Int, last: Int, text: String)] {
        var chains: [(first: Int, last: Int, text: String)] = []
        func hyphenBetween(_ left: ReadingSegment, _ right: ReadingSegment) -> Bool {
            right.index - left.end == 1 && [0x2D, 0x2010, 0x2011].contains(block.units[left.end])
        }
        func letters(_ piece: ReadingSegment) -> Bool { ReadingText.hasLetter(block.slice(piece.index, piece.end)) }
        var first = 0
        while first < pieces.count {
            var last = first
            while last + 1 < pieces.count, hyphenBetween(pieces[last], pieces[last + 1]) { last += 1 }
            let size = last - first + 1
            if size >= 2, size <= EnglishMorphology.compoundParts, pieces[first ... last].allSatisfy(letters) {
                chains.append((first, last, block.slice(pieces[first].index, pieces[last].end)))
            }
            first = last + 1
        }
        return chains
    }
}
