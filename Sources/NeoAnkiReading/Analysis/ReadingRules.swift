import Foundation
import NeoAnkiCore

/// Share of word occurrences that are known. Ignored words are left out; `newWords` counts
/// distinct unassessed words.
public struct ReadingCoverage: Codable, Equatable, Sendable {
    public var counted: Int
    public var known: Int
    public var newWords: Int
    /// Whole percent known, rounded down; nil when nothing is counted.
    public var percent: Int?

    public init(counted: Int, known: Int, newWords: Int, percent: Int?) {
        self.counted = counted
        self.known = known
        self.newWords = newWords
        self.percent = percent
    }

    /// Coverage of `{ key, state }` occurrences.
    public init<Occurrences: Sequence>(_ occurrences: Occurrences) where Occurrences.Element == (key: String, state: VocabularyReadingState) {
        var counted = 0, known = 0
        var fresh = Set<String>()
        for (key, state) in occurrences where state != .ignored {
            counted += 1
            if state == .known { known += 1 }
            if state == .unassessed { fresh.insert(key) }
        }
        self.init(counted: counted, known: known, newWords: fresh.count, percent: counted > 0 ? known * 100 / counted : nil)
    }

    /// Coverage of the countable units of an analysis.
    public init(units: [ReadingUnit]) {
        self.init(units.lazy.filter(\.countable).map { (key: $0.key, state: $0.state) })
    }
}

/// "Mark the rest as known": one entry per distinct unassessed word on the page.
public struct ReadingRestEntry: Codable, Equatable, Sendable {
    public var key: String
    public var expression: String
    public var lemma: String?
    public var judgment: VocabularyJudgment

    public init(key: String, expression: String, lemma: String?, judgment: VocabularyJudgment = .known) {
        self.key = key
        self.expression = expression
        self.lemma = lemma
        self.judgment = judgment
    }
}

/// What the word panel says about one word: its status line and the facts its buttons need.
/// `POST /v1/reading/lookups` returns it as `status`.
public struct ReadingDescription: Equatable, Sendable {
    public var state: VocabularyReadingState
    public var label: String
    /// Why a known word is known; empty when there is nothing to add.
    public var detail: String
    public var clozeMature: Bool
    /// The general (sense-free) row has an explicit judgment: known, not known, or ignored.
    public var explicit: Bool
    /// The spelling has cards, reviewed or not, under any meaning.
    public var hasCards: Bool
    /// The spelling has reviewed cards, so marking it not known reads as learning.
    public var hasReviewedCards: Bool
    /// The dictionary form a sense-free row of the spelling records, if any.
    public var lemma: String?

    public init(state: VocabularyReadingState, label: String, detail: String = "", clozeMature: Bool = false, explicit: Bool = false,
                hasCards: Bool = false, hasReviewedCards: Bool = false, lemma: String? = nil) {
        self.state = state
        self.label = label
        self.detail = detail
        self.clozeMature = clozeMature
        self.explicit = explicit
        self.hasCards = hasCards
        self.hasReviewedCards = hasReviewedCards
        self.lemma = lemma
    }
}

/// The pure Reading Mode rules that do not segment text, ported from the Chrome companion's
/// former JavaScript.
public enum ReadingRules {
    static let labels: [VocabularyReadingState: String] = [
        .known: "Known", .learning: "Learning", .unfamiliar: "Not known", .unassessed: "Unassessed", .ignored: "Ignored",
    ]

    /// The packs Reading Mode asks for dictionary forms in `language`, from `GET /v1/vocabulary-packs`:
    /// the selected pack when it covers the language and has morphology; otherwise the selected pack
    /// if it covers the language, then other installed packs for the language with morphology.
    public static func formsPacks(_ packs: [(id: String, languages: [String], capabilities: [String])], selectedID: String?,
                                  language: String, limit: Int = 3) -> [String] {
        let primary = ReadingText.primaryLanguage(language)
        let list = packs.filter { pack in pack.languages.contains { ReadingText.primaryLanguage($0) == primary } }
        let morphology: ((id: String, languages: [String], capabilities: [String])) -> Bool = { $0.capabilities.contains("morphology") }
        let selected = list.first { $0.id == selectedID }
        if let selected, morphology(selected) { return [selected.id] }
        let others = list.filter { $0.id != selectedID && morphology($0) }.map(\.id)
        return Array(((selected.map { [$0.id] } ?? []) + others).prefix(max(0, limit)))
    }

    /// `text` ends with an English title or initialism whose period ends no sentence (Dr., U.S.,
    /// before any closing quotes or brackets), in English. `ReadingSegmenter.miningSentences`
    /// joins such a sentence to the next; the phrase planner (NeoAnkiTimedMedia) applies the same
    /// pattern to its phrase cuts.
    public static func endsWithAbbreviation(_ text: String, language: String) -> Bool {
        guard ReadingText.primaryLanguage(language) == "en" else { return false }
        // Only a period, perhaps before closers, can end one: skip the regular expressions otherwise.
        let scalars = text.unicodeScalars
        guard let last = scalars.last(where: { !abbreviationClosers.contains($0) }), last == "." else { return false }
        // Neither pattern crosses a space, and a word boundary at a space is one at the start of
        // the text: matching the last space-free run alone is the same, and bounded by that run.
        let run = String(scalars[(scalars.lastIndex(where: ReadingText.isJavaScriptSpace).map(scalars.index(after:)) ?? scalars.startIndex)...])
        return run.range(of: englishTitle, options: .regularExpression) != nil
            || run.range(of: englishInitialism, options: .regularExpression) != nil
    }

    private static let abbreviationClosers = Set(#""'”’»)]」』）】"#.unicodeScalars)
    private static let closers = #"["'”’»)\]」』）】]*"#
    private static let englishTitle = #"(?i)\b(dr|jr|mr|mrs|ms|prof|sr|st|vs)\."# + closers + "$"
    private static let englishInitialism = #"(?i)\b([a-z]\.){2,}"# + closers + "$"

    /// Whether a word starts its sentence, given the sentence's text before it: nothing but spaces,
    /// opening quotes, brackets, and dashes; or an opening quote after punctuation and a space,
    /// which starts quoted speech ('No,' said Lizzie, 'No, no'), but not a quoted word (in “May”).
    public static func startsSentence(_ before: String) -> Bool {
        let scalars = Array(before.unicodeScalars)
        // /^[\s\p{Ps}\p{Pi}\p{Pd}"'*_]*$/u
        if scalars.allSatisfy({ scalar in
            ReadingText.isJavaScriptSpace(scalar) || ["\"", "'", "*", "_"].contains(scalar)
                || [.openPunctuation, .initialPunctuation, .dashPunctuation].contains(scalar.properties.generalCategory)
        }) { return true }
        // /[.!?,:;—][\p{Pe}\p{Pf}"']*\s+[\p{Ps}\p{Pi}"']+$/u
        let opening: (Unicode.Scalar) -> Bool = {
            $0 == "\"" || $0 == "'" || [.openPunctuation, .initialPunctuation].contains($0.properties.generalCategory)
        }
        let closing: (Unicode.Scalar) -> Bool = {
            $0 == "\"" || $0 == "'" || [.closePunctuation, .finalPunctuation].contains($0.properties.generalCategory)
        }
        var index = scalars.count
        while index > 0, opening(scalars[index - 1]) { index -= 1 }
        guard index < scalars.count else { return false }
        let spaceEnd = index
        while index > 0, ReadingText.isJavaScriptSpace(scalars[index - 1]) { index -= 1 }
        guard index < spaceEnd else { return false }
        while index > 0, closing(scalars[index - 1]) { index -= 1 }
        guard index > 0 else { return false }
        return [".", "!", "?", ",", ":", ";", "\u{2014}"].contains(scalars[index - 1])
    }

    /// Word-like segments with at least one letter. Numbers and symbols are not vocabulary;
    /// Japanese particles and honorific prefixes are not vocabulary either.
    public static func isCountableWord(_ text: String, language: String) -> Bool {
        if ReadingText.primaryLanguage(language) == "ja", JapaneseWords.particles.contains(text) || JapaneseWords.prefixes.contains(text) {
            return false
        }
        return ReadingText.hasLetter(text)
    }

    /// Tracked phrases: the snapshot's spellings of two or more words, which Reading Mode matches
    /// before single words, and the most words one spans (at most 32). In languages written with
    /// spaces, a run of letters is one word and is not segmented.
    public static func phraseSet<Keys: Sequence>(_ keys: Keys, language: String, wordCount: (String) -> Int)
        -> (phrases: Set<String>, limit: Int) where Keys.Element == String {
        var phrases = Set<String>()
        var limit = 1
        let spaced = !["ja", "zh", "th", "lo", "km", "my"].contains(ReadingText.primaryLanguage(language))
        for key in keys {
            if spaced, !key.isEmpty, key.unicodeScalars.allSatisfy({ ReadingText.isLetter($0) || ReadingText.isMark($0) }) { continue }
            let length = wordCount(key)
            guard length >= 2 else { continue }
            phrases.insert(key)
            limit = max(limit, min(32, length))
        }
        return (phrases, limit)
    }

    /// What the word panel says about a word, from its spelling's Known Words rows (`GET
    /// /v1/known-words?expression=`). `state` is the word's state in text (`ReadingKnownWords`),
    /// which accounts for its dictionary forms (spoke reads as known speak), so it decides the
    /// status; the rows, which describe only the spelling, decide when it is missing and give the
    /// details. A word known while its spelling is not (or has no rows) is known through its
    /// dictionary form.
    public static func describe(_ rows: [VocabularyStatus], state: VocabularyReadingState? = nil) -> ReadingDescription {
        let senseFree = { (row: VocabularyStatus) in row.term.sense?.isEmpty ?? true }
        let general = rows.first(where: senseFree)
        // Rows reach clients with `expressionState` always set (it encodes `state` when nil).
        let spelling = rows.first.map { $0.expressionState ?? $0.state }
        let state = state ?? spelling ?? .unassessed
        var detail = ""
        if state == .known {
            let marked = general?.judgment == .known ? general : rows.first { $0.judgment == .known }
            if rows.isEmpty || (spelling != nil && spelling != .known) {
                detail = "Through its dictionary form"
            } else if let marked {
                detail = marked.origin == .archivedReviews ? "Kept from deleted cards" : "Marked by you"
            } else if rows.contains(where: \.readingMature) {
                detail = "From reviews"
            }
        }
        return ReadingDescription(state: state, label: labels[state] ?? "Unassessed", detail: detail,
                                  clozeMature: rows.contains(where: \.clozeMature),
                                  explicit: [.known, .unfamiliar, .ignored].contains(general?.judgment),
                                  hasCards: rows.contains(where: \.hasCards), hasReviewedCards: rows.contains(where: \.hasReviewedCards),
                                  lemma: rows.first { senseFree($0) && $0.term.lemma != nil }?.term.lemma)
    }

    /// The dictionary form of an exact pack search, when every entry agrees on one: the canonical
    /// forms (trimmed, non-empty) of `entries`, by match key.
    public static func lemma(fromCanonicalForms forms: [String?], language: String) -> String? {
        let values = forms.compactMap { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }.filter { !$0.isEmpty }
        return Set(values.map { ReadingText.matchKey($0, language: language) }).count == 1 ? values[0] : nil
    }

    /// "Mark the rest as known": each distinct unassessed single word on the page, except words
    /// the reader opened here (`touched` match keys) or whose dictionary form they opened. A word
    /// is listed lowercase when the page has it lowercase anywhere, else as first written.
    /// `formsOf` and `lemmaOf` take a match key.
    public static func restOfPage(_ units: [ReadingUnit], language: String, touched: Set<String> = [],
                                  formsOf: (String) -> [String] = { _ in [] },
                                  lemmaOf: (String) -> String? = { _ in nil }) -> [ReadingRestEntry] {
        let locale = Locale(identifier: language)
        let lower: (String) -> String = { $0.lowercased(with: locale) }
        var order: [String] = []
        var chosen: [String: String] = [:]
        for unit in units where unit.countable && unit.kind != .phrase && unit.state == .unassessed {
            if touched.contains(unit.key) || formsOf(unit.key).contains(where: { touched.contains(ReadingText.matchKey($0, language: language)) }) {
                continue
            }
            if let prior = chosen[unit.key] {
                if !prior.jsEquals(lower(prior)), unit.text.jsEquals(lower(unit.text)) { chosen[unit.key] = unit.text }
            } else {
                order.append(unit.key)
                chosen[unit.key] = unit.text
            }
        }
        return order.map { key in ReadingRestEntry(key: key, expression: chosen[key]!, lemma: lemmaOf(key).flatMap { $0.isEmpty ? nil : $0 }) }
    }
}
