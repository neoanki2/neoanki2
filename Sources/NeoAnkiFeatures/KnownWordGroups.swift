import Foundation
import NeoAnkiCore
import NeoAnkiVocabularyKit

public struct KnownWordGroup: Identifiable, Sendable {
    public let term: VocabularyTerm
    public let id: String
    public let state: VocabularyReadingState
    private let statuses: [VocabularyStatus]

    public var clozeMature: Bool { statuses.contains(where: \.clozeMature) }
    public var hasJudgment: Bool { statuses.contains { $0.explicitJudgment != nil } }

    private init(id: String, term: VocabularyTerm, statuses: [VocabularyStatus]) {
        self.term = term
        self.statuses = statuses
        self.id = id
        state = Self.state(of: statuses)
    }

    private static func state(of statuses: [VocabularyStatus]) -> VocabularyReadingState {
        if statuses.count == 1 { return statuses[0].state }
        let state = VocabularyStatus.lemmaState(of: statuses)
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
        var recordedForms: [String: [String]] = [:]
        for status in statuses {
            if let lemma = status.term.lemma {
                recordedForms[status.expressionKey, default: []].append(lemma)
            }
        }
        let resolved = statuses.map { status in
            let term = status.term
            guard term.lemma == nil, !recordedForms.isEmpty || !dictionaryForms.isEmpty else { return status }
            let expression = status.expressionKey
            let candidates = recordedForms[expression] ?? dictionaryForms[expression] ?? []
            guard let lemma = candidates.first else { return status }
            if candidates.contains(where: { $0 != lemma }) {
                let key = VocabularyTerm.matchKey(lemma, language: term.language)
                guard candidates.allSatisfy({ $0 == lemma || VocabularyTerm.matchKey($0, language: term.language) == key })
                else { return status }
            }
            return VocabularyStatus(term: .init(language: term.language, expression: term.expression, sense: term.sense, lemma: lemma),
                                    judgment: status.judgment, readingMature: status.readingMature, clozeMature: status.clozeMature,
                                    hasCards: status.hasCards, hasReviewedCards: status.hasReviewedCards, expressionState: status.expressionState,
                                    origin: status.origin, judgedAt: status.judgedAt)
        }
        return Dictionary(grouping: resolved, by: \.lemmaKey).map { id, members in
            // A recorded dictionary headword is preferred to incidental page casing.
            let term = members[0].term
            let headword = members.compactMap(\.term.lemma).sorted().first
            return Self(id: id, term: .init(language: term.language, expression: headword ?? term.expression, lemma: headword),
                        statuses: members)
        }.sorted { $0.term.expression.localizedStandardCompare($1.term.expression) == .orderedAscending }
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
        guard let packRoot else { return (KnownWordGroup.group(statuses, dictionaryForms: [:]), false) }
        // Recorded lemmas take precedence over dictionaries for every status with the same spelling.
        let recorded = Set(statuses.lazy.filter { $0.term.lemma != nil }.map(\.expressionKey))
        let words = Set(statuses.lazy.filter { $0.term.lemma == nil && (recorded.isEmpty || !recorded.contains($0.expressionKey)) }
            .map(\.term.expression))
        let projection = try? await InstalledVocabularyPackStore(rootURL: packRoot)
            .dictionaryFormProjection(of: words, language: language, resolveMissing: resolveMissing)
        guard !Task.isCancelled else { return ([], false) }
        var forms: [String: [String]] = [:]
        for (word, candidates) in projection?.forms ?? [:] {
            let key = language + "\u{1F}" + VocabularyTerm.matchKey(word, language: language)
            forms[key, default: []].append(contentsOf: candidates)
        }
        let needsLookup = projection?.isComplete == false
        return (KnownWordGroup.group(statuses, dictionaryForms: forms), needsLookup)
    }
}
