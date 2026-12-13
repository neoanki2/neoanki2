import Foundation
import NeoAnkiCore
import NeoAnkiVocabularyKit
import os

public struct KnownWordGroup: Identifiable, Sendable {
    public let term: VocabularyTerm
    public let id: String
    public let state: VocabularyReadingState
    private let statuses: [VocabularyStatus]

    public var clozeMature: Bool { statuses.contains(where: \.clozeMature) }
    public var hasJudgment: Bool { statuses.contains { $0.explicitJudgment != nil } }

    private init(id: String, term: VocabularyTerm, statuses: [VocabularyStatus], own: [VocabularyStatus]) {
        self.term = term
        self.statuses = statuses
        self.id = id
        state = Self.state(of: statuses, own: own)
    }

    private static func state(of statuses: [VocabularyStatus], own: [VocabularyStatus]) -> VocabularyReadingState {
        if statuses.count == 1 { return statuses[0].state }
        let state = VocabularyStatus.lemmaState(of: statuses, own: own)
        if state == .unfamiliar, statuses.contains(where: \.hasReviewedCards) { return .learning }
        // A form can be ignored without hiding other forms in Reading Mode. Keep
        // its group accessible in the Ignored list when it has no other status.
        if state == .unassessed, statuses.contains(where: { $0.state == .ignored }) { return .ignored }
        return state
    }

    public var knownOrigin: VocabularyJudgmentOrigin? {
        markedKnown ? nil : statuses.first { $0.explicitJudgment == .known }?.origin
    }

    public var markedKnown: Bool {
        statuses.contains { $0.explicitJudgment == .known && $0.origin == nil }
    }

    public var sense: String? {
        let senses = Set(statuses.compactMap(\.term.sense).filter { !$0.isEmpty })
        return senses.count == 1 ? senses.first : nil
    }

    public func matches(_ query: String) -> Bool {
        term.expression.localizedStandardContains(query) || statuses.contains {
            $0.term.expression.localizedStandardContains(query) || ($0.term.sense?.localizedStandardContains(query) ?? false)
        }
    }

    public func entries(for judgment: VocabularyJudgment) -> [VocabularyJudgmentEntry] {
        let terms = judgment == .reviewHistory
            ? statuses.filter { $0.explicitJudgment != nil }.map(\.term)
            : [term]
        return terms.map { .init(term: $0, judgment: judgment) }
    }

    static func group(_ statuses: [VocabularyStatus], dictionaryForms: [String: [String]]) -> [Self] {
        var keys = MatchKeyTable()
        return group(statuses, expressionKeys: statuses.map { keys.expressionKey(of: $0) },
                     dictionaryForms: dictionaryForms, keys: &keys)
    }

    /// `expressionKeys[i]` is `statuses[i].expressionKey`. Match keys
    /// normalize Unicode and dominate this pass, so each is computed once.
    static func group(
        _ statuses: [VocabularyStatus], expressionKeys: [String],
        dictionaryForms: [String: [String]], keys: inout MatchKeyTable
    ) -> [Self] {
        var recordedForms: [String: [String]] = [:]
        for (status, expression) in zip(statuses, expressionKeys) {
            if let lemma = status.term.lemma {
                recordedForms[expression, default: []].append(lemma)
            }
        }
        var members: [String: [(status: VocabularyStatus, isOwn: Bool)]] = [:]
        var order: [String] = []
        for (status, expression) in zip(statuses, expressionKeys) {
            let resolved = Self.resolve(status, expression: expression, recordedForms: recordedForms,
                                        dictionaryForms: dictionaryForms, keys: &keys)
            let term = resolved.term
            let lemmaKey = term.lemma.map { term.language + "\u{1F}" + keys.key($0, language: term.language) }
                ?? expression
            if members[lemmaKey] == nil { order.append(lemmaKey) }
            members[lemmaKey, default: []].append((resolved, lemmaKey == expression))
        }
        return order.map { id in
            let group = members[id] ?? []
            let statuses = group.map(\.status)
            // A recorded dictionary headword is preferred to incidental page casing.
            let term = statuses[0].term
            let headword = statuses.compactMap(\.term.lemma).sorted().first
            return Self(id: id, term: .init(language: term.language, expression: headword ?? term.expression, lemma: headword),
                        statuses: statuses, own: group.filter(\.isOwn).map(\.status))
        }.sorted { $0.term.expression.localizedStandardCompare($1.term.expression) == .orderedAscending }
    }

    private static func resolve(
        _ status: VocabularyStatus, expression: String,
        recordedForms: [String: [String]], dictionaryForms: [String: [String]], keys: inout MatchKeyTable
    ) -> VocabularyStatus {
        let term = status.term
        guard term.lemma == nil, !recordedForms.isEmpty || !dictionaryForms.isEmpty else { return status }
        let candidates = recordedForms[expression] ?? dictionaryForms[expression] ?? []
        guard let lemma = candidates.first else { return status }
        if candidates.contains(where: { $0 != lemma }) {
            let key = keys.key(lemma, language: term.language)
            guard candidates.allSatisfy({ $0 == lemma || keys.key($0, language: term.language) == key })
            else { return status }
        }
        return VocabularyStatus(term: .init(language: term.language, expression: term.expression, sense: term.sense, lemma: lemma),
                                judgment: status.judgment, readingMature: status.readingMature, clozeMature: status.clozeMature,
                                hasCards: status.hasCards, hasReviewedCards: status.hasReviewedCards, expressionState: status.expressionState,
                                origin: status.origin, judgedAt: status.judgedAt)
    }
}

/// One language's words in Known Words, grouped into rows by reading state.
public struct KnownWordList: Sendable {
    public let statuses: [VocabularyStatus]
    public let rowsByState: [VocabularyReadingState: [KnownWordGroup]]
    public let counts: [VocabularyReadingState: Int]

    /// Nil when no row is known, learning, or unfamiliar: a language with only ignored words has no list.
    public init?(statuses: [VocabularyStatus], rows: [KnownWordGroup]) {
        let rowsByState = Dictionary(grouping: rows, by: \.state)
        let counts = rowsByState.mapValues(\.count)
        guard counts[.known] != nil || counts[.learning] != nil || counts[.unfamiliar] != nil else { return nil }
        self.statuses = statuses
        self.rowsByState = rowsByState
        self.counts = counts
    }
}

/// Every saved status by language, with the lists of the languages opened so far. The languages
/// are known before any list is grouped; a language whose grouped list turns out empty is dropped.
public struct KnownWordCatalog: Sendable {
    public enum LoadedList: Sendable {
        /// Grouped from cached dictionary forms while the missing ones are looked up.
        case resolving(KnownWordList?)
        case ready(KnownWordList)

        public var list: KnownWordList? {
            switch self {
            case let .resolving(list): list
            case let .ready(list): list
            }
        }
    }

    public let id = UUID()
    public let statusesByLanguage: [String: [VocabularyStatus]]
    public private(set) var languages: [String]
    public private(set) var lists: [String: LoadedList] = [:]

    public init(statuses: [VocabularyStatus]) {
        statusesByLanguage = Dictionary(grouping: statuses, by: \.term.language)
        languages = Self.languages(of: statuses)
    }

    /// Languages with a known, learning, or unfamiliar word, by name.
    public static func languages(of statuses: [VocabularyStatus]) -> [String] {
        Set(statuses.compactMap { status -> String? in
            switch status.state {
            case .known, .learning, .unfamiliar: status.term.language
            case .ignored, .unassessed: nil
            }
        }).sorted(by: VocabularyLanguageNames.areInIncreasingOrder)
    }

    /// `preferred` when it has words, otherwise the first language, or "" with none.
    public func language(preferred: String) -> String {
        languages.contains(preferred) ? preferred : languages.first ?? ""
    }

    public mutating func store(_ rows: [KnownWordGroup], for language: String, needsLookup: Bool = false) {
        let list = KnownWordList(statuses: statusesByLanguage[language, default: []], rows: rows)
        if needsLookup {
            lists[language] = .resolving(list)
        } else if let list {
            lists[language] = .ready(list)
        } else {
            lists[language] = nil
            languages.removeAll { $0 == language }
        }
    }
}

/// Resolves old entries for display without rewriting imported judgments or study cards.
public actor KnownWordsIndex {
    public init() {}

    public func groups(for statuses: [VocabularyStatus], language: String, packRoot: URL?) async -> [KnownWordGroup] {
        await grouped(statuses, language: language, packRoot: packRoot, resolveMissing: true).rows
    }

    public func cachedGroups(
        for statuses: [VocabularyStatus], language: String, packRoot: URL?
    ) async -> (rows: [KnownWordGroup], needsLookup: Bool) {
        await grouped(statuses, language: language, packRoot: packRoot, resolveMissing: false)
    }

    private func grouped(
        _ statuses: [VocabularyStatus], language: String, packRoot: URL?, resolveMissing: Bool
    ) async -> (rows: [KnownWordGroup], needsLookup: Bool) {
        var keys = MatchKeyTable.shared.withLock { $0 }
        defer { keys.publish() }
        let expressionKeys = statuses.map { keys.expressionKey(of: $0) }
        guard let packRoot else {
            return (KnownWordGroup.group(statuses, expressionKeys: expressionKeys, dictionaryForms: [:], keys: &keys), false)
        }
        // Recorded lemmas take precedence over dictionaries for every status with the same spelling.
        var recorded: Set<String> = []
        for (status, key) in zip(statuses, expressionKeys) where status.term.lemma != nil { recorded.insert(key) }
        var words: Set<String> = []
        var wordKeys: [String: String] = [:]
        for (status, key) in zip(statuses, expressionKeys) where status.term.lemma == nil && !recorded.contains(key) {
            words.insert(status.term.expression)
            if status.term.language == language { wordKeys[status.term.expression] = key }
        }
        let projection = try? await InstalledVocabularyPackStore(rootURL: packRoot)
            .dictionaryFormProjection(of: words, language: language, resolveMissing: resolveMissing)
        guard !Task.isCancelled else { return ([], false) }
        var forms: [String: [String]] = [:]
        for (word, candidates) in projection?.forms ?? [:] {
            let key = wordKeys[word] ?? language + "\u{1F}" + keys.key(word, language: language)
            forms[key, default: []].append(contentsOf: candidates)
        }
        let needsLookup = projection?.isComplete == false
        return (KnownWordGroup.group(statuses, expressionKeys: expressionKeys, dictionaryForms: forms, keys: &keys), needsLookup)
    }
}

/// Memoized `VocabularyTerm.matchKey` values. The function is pure, so a key
/// computed while grouping one list is valid for every later list; reopening
/// Known Words then looks keys up instead of normalizing every spelling again.
/// The shared table is bounded and dropped whole when it grows past the bound.
struct MatchKeyTable: Sendable {
    static let shared = OSAllocatedUnfairLock(initialState: MatchKeyTable())
    static let maximumEntries = 300_000

    private var byLanguage: [String: [String: String]] = [:]
    private var count = 0
    /// Keys this copy computed rather than found; published when nonzero.
    private(set) var computed = 0

    mutating func key(_ text: String, language: String) -> String {
        if let key = byLanguage[language]?[text] { return key }
        let key = VocabularyTerm.matchKey(text, language: language)
        if count >= Self.maximumEntries { byLanguage = [:]; count = 0 }
        byLanguage[language, default: [:]][text] = key
        count += 1
        computed += 1
        return key
    }

    /// The same value as `status.expressionKey`.
    mutating func expressionKey(of status: VocabularyStatus) -> String {
        status.term.language + "\u{1F}" + key(status.term.expression, language: status.term.language)
    }

    /// Stores newly computed keys for later passes.
    func publish() {
        guard computed > 0 else { return }
        var copy = self
        copy.computed = 0
        let published = copy
        Self.shared.withLock { $0 = published }
    }
}
