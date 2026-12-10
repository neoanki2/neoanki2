import Foundation
import NeoAnkiCore
import Testing
@testable import NeoAnkiFeatures

// Grouping used to recompute every status's match keys for each lookup,
// grouping, and state test. It now computes each key once. This reference is
// the previous algorithm, written against the public status API.
private func referenceGroups(_ statuses: [VocabularyStatus], dictionaryForms: [String: [String]])
    -> [String: (expression: String, state: VocabularyReadingState, members: Set<String>)] {
    var recordedForms: [String: [String]] = [:]
    for status in statuses {
        if let lemma = status.term.lemma { recordedForms[status.expressionKey, default: []].append(lemma) }
    }
    let resolved = statuses.map { status -> VocabularyStatus in
        let term = status.term
        guard term.lemma == nil, !recordedForms.isEmpty || !dictionaryForms.isEmpty else { return status }
        let candidates = recordedForms[status.expressionKey] ?? dictionaryForms[status.expressionKey] ?? []
        guard let lemma = candidates.first else { return status }
        if candidates.contains(where: { $0 != lemma }) {
            let key = VocabularyTerm.matchKey(lemma, language: term.language)
            guard candidates.allSatisfy({ $0 == lemma || VocabularyTerm.matchKey($0, language: term.language) == key })
            else { return status }
        }
        return VocabularyStatus(term: .init(language: term.language, expression: term.expression, sense: term.sense, lemma: lemma),
                                judgment: status.judgment, readingMature: status.readingMature, clozeMature: status.clozeMature,
                                hasCards: status.hasCards, hasReviewedCards: status.hasReviewedCards,
                                expressionState: status.expressionState, origin: status.origin, judgedAt: status.judgedAt)
    }
    return Dictionary(grouping: resolved, by: \.lemmaKey).mapValues { members in
        let headword = members.compactMap(\.term.lemma).sorted().first
        var state: VocabularyReadingState
        if members.count == 1 { state = members[0].state } else {
            state = VocabularyStatus.lemmaState(of: members)
            if state == .unfamiliar, members.contains(where: \.hasReviewedCards) { state = .learning }
            if state == .unassessed, members.contains(where: { $0.state == .ignored }) { state = .ignored }
        }
        return (headword ?? members[0].term.expression, state, Set(members.map(\.term.id)))
    }
}

@Test func knownWordGroupingMatchesRecomputingKeysForEveryLookup() {
    let stems = ["кни\u{301}га", "книга", "книжки", "м'яч", "м\u{2019}яч", "Дім", "дім", "хата", "Word", "word"]
    let judgments: [VocabularyJudgment?] = [nil, .known, .unfamiliar, .ignored, .reviewHistory]
    var statuses: [VocabularyStatus] = []
    for index in 0..<600 {
        let stem = stems[index % stems.count]
        let expression = index % 3 == 0 ? stem : "\(stem)\(index % 13)"
        let lemma: String? = index % 5 == 0 ? stems[(index / 5) % 3] : nil
        statuses.append(VocabularyStatus(
            term: .init(language: "uk", expression: expression, sense: index % 7 == 0 ? "sense" : nil, lemma: lemma),
            judgment: judgments[index % judgments.count], readingMature: index % 4 == 0,
            hasCards: index % 2 == 0, hasReviewedCards: index % 6 == 0,
            judgedAt: Date(timeIntervalSince1970: Double(1_800_000_000 + index % 9))))
    }
    var forms: [String: [String]] = [:]
    for index in 0..<13 {
        forms["uk\u{1F}" + VocabularyTerm.matchKey("хата\(index)", language: "uk")] = ["хата"]
        forms["uk\u{1F}" + VocabularyTerm.matchKey("дім\(index)", language: "uk")] = index % 2 == 0 ? ["дім"] : ["дім", "Дім"]
    }
    let groups = KnownWordGroup.group(statuses, dictionaryForms: forms)
    let reference = referenceGroups(statuses, dictionaryForms: forms)
    #expect(groups.count == reference.count)
    #expect(Set(groups.map(\.id)) == Set(reference.keys))
    for group in groups {
        let expected = reference[group.id]
        #expect(group.term.expression == expected?.expression)
        #expect(group.state == expected?.state)
    }
    let expressions = groups.map(\.term.expression)
    #expect(expressions == expressions.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
}

// Grouping memoizes match keys across passes. A memoized key is the key, a
// second pass over the same list computes none, and the table stays bounded.
@Test func memoizedMatchKeysAreExactAndReusedAcrossGroupingPasses() {
    let spellings = ["Кни\u{301}жка", "м\u{2019}яч", "ΣΟΦΟΣ", "Word ", "straße", "ma\u{301}ti"]
    let languages = ["uk", "el", "en", "de-DE", "uk-UA"]
    var table = MatchKeyTable()
    for spelling in spellings {
        for language in languages {
            #expect(table.key(spelling, language: language) == VocabularyTerm.matchKey(spelling, language: language))
            #expect(table.key(spelling, language: language) == VocabularyTerm.matchKey(spelling, language: language))
        }
    }
    #expect(table.computed == spellings.count * languages.count)

    let statuses = (0..<300).map { index in
        VocabularyStatus(term: .init(language: "uk", expression: "\(spellings[index % 2])\(index % 40)",
                                     lemma: index % 3 == 0 ? spellings[index % 2] : nil),
                         judgment: index % 4 == 0 ? .known : nil, readingMature: false, hasCards: index % 2 == 0)
    }
    var first = MatchKeyTable()
    let keys = statuses.map { first.expressionKey(of: $0) }
    #expect(keys == statuses.map(\.expressionKey))
    let forms = ["uk\u{1F}" + VocabularyTerm.matchKey("\(spellings[1])7", language: "uk"): [spellings[1]]]
    let grouped = KnownWordGroup.group(statuses, expressionKeys: keys, dictionaryForms: forms, keys: &first)
    var second = first
    let before = second.computed
    let regrouped = KnownWordGroup.group(statuses, expressionKeys: statuses.map { second.expressionKey(of: $0) },
                                         dictionaryForms: forms, keys: &second)
    #expect(second.computed == before)
    #expect(regrouped.map(\.id) == grouped.map(\.id))
    #expect(regrouped.map(\.state) == grouped.map(\.state))
    let unmemoized = KnownWordGroup.group(statuses, dictionaryForms: forms)
    #expect(unmemoized.map(\.id) == grouped.map(\.id))

    var bounded = MatchKeyTable()
    for index in 0...MatchKeyTable.maximumEntries { _ = bounded.key("w\(index)", language: "en") }
    // The table was dropped at the bound, so an early key is computed again.
    let computed = bounded.computed
    #expect(bounded.key("w0", language: "en") == "w0")
    #expect(bounded.computed == computed + 1)
}
