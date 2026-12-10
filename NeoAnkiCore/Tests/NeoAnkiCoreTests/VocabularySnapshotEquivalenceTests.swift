import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

// The reading-highlight snapshot computed each status's match keys several
// times while grouping. It now computes them once per status and is cached
// until the vocabulary changes. Both must give the same snapshot.

private func referenceSnapshotMaps(language: String, statuses: [VocabularyStatus])
    -> (expressions: [String: VocabularyReadingState], lemmas: [String: VocabularyReadingState]) {
    let rows = statuses.filter { $0.term.language == language }
    return (Dictionary(grouping: rows, by: \.term.matchKey).mapValues(VocabularyStatus.combinedState(of:)),
            Dictionary(grouping: rows, by: \.term.lemmaKey).mapValues(VocabularyStatus.lemmaState(of:)))
}

private func syntheticStatuses(count: Int) -> [VocabularyStatus] {
    let stems = ["кни\u{301}г", "кніг", "сло\u{300}в", "м'яч", "м\u{2019}яч", "Дім", "дім", "Σοφός", "word", "Word"]
    let judgments: [VocabularyJudgment?] = [nil, .known, .unfamiliar, .ignored, .reviewHistory, .unrecognized]
    var result: [VocabularyStatus] = []
    for index in 0..<count {
        let language = index % 9 == 0 ? "en" : "uk"
        let stem = stems[index % stems.count]
        let expression = index % 3 == 0 ? stem : "\(stem)\(index % 17)"
        let lemma: String? = index % 4 == 0 ? nil : (index % 4 == 1 ? expression : stem)
        let sense: String? = index % 11 == 0 ? "sense \(index % 5)" : nil
        result.append(VocabularyStatus(
            term: VocabularyTerm(language: language, expression: expression, sense: sense, lemma: lemma),
            judgment: judgments[index % judgments.count],
            readingMature: index % 7 == 0, clozeMature: index % 13 == 0,
            hasCards: index % 2 == 0, hasReviewedCards: index % 5 == 0,
            judgedAt: index % 6 == 0 ? nil : Date(timeIntervalSince1970: Double(1_800_000_000 + index % 23))))
    }
    return result
}

@Test func vocabularySnapshotMatchesGroupingByRecomputedKeys() {
    let statuses = syntheticStatuses(count: 2_000)
    for language in ["uk", "en", "de"] {
        let snapshot = VocabularySnapshot(language: language, statuses: statuses)
        let reference = referenceSnapshotMaps(language: language, statuses: statuses)
        #expect(snapshot.expressions == reference.expressions)
        #expect(snapshot.lemmas == reference.lemmas)
    }
    #expect(Set(VocabularySnapshot(language: "uk", statuses: statuses).lemmas.values).count > 2)
}

@Test func cachedVocabularySnapshotIsReusedUntilVocabularyChanges() async throws {
    let directory = TestTemporaryDirectory.url.appendingPathComponent("vocabulary-snapshot-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    let term = VocabularyTerm(language: "uk", expression: "книга")
    _ = try await store.setVocabularyJudgment(.known, for: term)
    let first = try await store.vocabularySnapshot(language: "uk")
    #expect(first.expressions[term.matchKey] == .known)
    #expect(try await store.vocabularySnapshot(language: "uk") == first)
    _ = try await store.setVocabularyJudgment(.ignored, for: term)
    let changed = try await store.vocabularySnapshot(language: "uk")
    #expect(changed.expressions[term.matchKey] == .ignored)
    #expect(changed.version != first.version)
    #expect(changed == VocabularySnapshot(language: "uk", statuses: try await store.vocabularyStatuses()))
}
