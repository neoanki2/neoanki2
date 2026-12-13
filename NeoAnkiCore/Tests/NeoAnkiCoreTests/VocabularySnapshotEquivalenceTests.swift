import CryptoKit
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

/// Reading Mode styles words with cards apart from new ones, so the snapshot lists the spellings
/// and dictionary forms with cards, and its version changes when only they change.
@Test func vocabularySnapshotListsWordsWithCards() throws {
    let judged = Date(timeIntervalSince1970: 1_800_000_000)
    let notKnown = VocabularyStatus(term: VocabularyTerm(language: "uk", expression: "Кіт"), judgment: .unfamiliar, judgedAt: judged)
    let mined = VocabularyStatus(term: VocabularyTerm(language: "uk", expression: "матері", lemma: "мати"), hasCards: true)
    let reviewed = VocabularyStatus(term: VocabularyTerm(language: "uk", expression: "книжка"), hasCards: true, hasReviewedCards: true)
    let english = VocabularyStatus(term: VocabularyTerm(language: "en", expression: "cat"), hasCards: true)
    let snapshot = VocabularySnapshot(language: "uk", statuses: [notKnown, mined, reviewed, english])
    #expect(snapshot.expressionsWithCards == ["матері", "книжка"])
    #expect(snapshot.lemmasWithCards == ["мати", "книжка"])
    #expect(snapshot.expressions["кіт"] == .unfamiliar && snapshot.expressions["матері"] == .unfamiliar)

    // Mining a word already marked not known keeps its state but changes the version.
    var minedNotKnown = notKnown
    minedNotKnown.hasCards = true
    let after = VocabularySnapshot(language: "uk", statuses: [minedNotKnown, mined, reviewed, english])
    #expect(after.expressions == snapshot.expressions && after.lemmas == snapshot.lemmas)
    #expect(after.expressionsWithCards.contains("кіт"))
    #expect(after.version != snapshot.version)

    // Without cards, the version is the one earlier releases computed from the states alone.
    let plain = VocabularySnapshot(language: "uk", statuses: [notKnown])
    var digest = SHA256()
    digest.update(data: Data("v1\u{1F}uk".utf8))
    digest.update(data: Data("\u{1E}e\u{1F}кіт\u{1F}unfamiliar".utf8))
    digest.update(data: Data("\u{1E}l\u{1F}кіт\u{1F}unfamiliar".utf8))
    #expect(plain.version == digest.finalize().prefix(16).map { String(format: "%02x", $0) }.joined())

    // A snapshot encoded without them decodes as having no cards.
    let older = Data(#"{"version":"v","language":"uk","expressions":{"кіт":"unfamiliar"},"lemmas":{}}"#.utf8)
    let decoded = try JSONDecoder().decode(VocabularySnapshot.self, from: older)
    #expect(decoded.expressionsWithCards.isEmpty && decoded.lemmasWithCards.isEmpty)
    #expect(try JSONDecoder().decode(VocabularySnapshot.self, from: JSONEncoder().encode(after)) == after)
}

/// Reading Mode lets a known dictionary form decide a spelling that is unfamiliar only because it
/// has cards not yet reviewed, so the snapshot tells those apart from words marked not known, and
/// its version changes when only that changes.
@Test func vocabularySnapshotTellsCardsOnlyUnfamiliarWordsFromWordsMarkedNotKnown() throws {
    let judged = Date(timeIntervalSince1970: 1_800_000_000)
    let spoke = VocabularyStatus(term: VocabularyTerm(language: "en", expression: "spoke", sense: "a bar of a wheel"), hasCards: true)
    let speak = VocabularyStatus(term: VocabularyTerm(language: "en", expression: "speak"), judgment: .known, judgedAt: judged)
    let cat = VocabularyStatus(term: VocabularyTerm(language: "en", expression: "cat"), judgment: .unfamiliar, hasCards: true, judgedAt: judged)
    let dogs = VocabularyStatus(term: VocabularyTerm(language: "en", expression: "dogs", lemma: "dog"), hasCards: true)
    let book = VocabularyStatus(term: VocabularyTerm(language: "en", expression: "book"), hasCards: true, hasReviewedCards: true)
    let snapshot = VocabularySnapshot(language: "en", statuses: [spoke, speak, cat, dogs, book])
    #expect(snapshot.expressions["spoke"] == .unfamiliar && snapshot.expressions["cat"] == .unfamiliar)
    #expect(snapshot.expressionsUnfamiliarFromCards == ["spoke", "dogs"])
    #expect(snapshot.lemmasUnfamiliarFromCards == ["spoke", "dog"])

    // Marking the meaning with cards not known keeps its state and cards but changes the version.
    var judgedSpoke = spoke
    judgedSpoke.judgment = .unfamiliar
    judgedSpoke.judgedAt = judged
    let after = VocabularySnapshot(language: "en", statuses: [judgedSpoke, speak, cat, dogs, book])
    #expect(after.expressions == snapshot.expressions && after.expressionsWithCards == snapshot.expressionsWithCards)
    #expect(after.expressionsUnfamiliarFromCards == ["dogs"] && after.lemmasUnfamiliarFromCards == ["dog"])
    #expect(after.version != snapshot.version)

    // A snapshot encoded without them decodes as having none.
    let older = Data(#"{"version":"v","language":"en","expressions":{"spoke":"unfamiliar"},"lemmas":{},"expressionsWithCards":["spoke"]}"#.utf8)
    let decoded = try JSONDecoder().decode(VocabularySnapshot.self, from: older)
    #expect(decoded.expressionsWithCards == ["spoke"])
    #expect(decoded.expressionsUnfamiliarFromCards.isEmpty && decoded.lemmasUnfamiliarFromCards.isEmpty)
    #expect(try JSONDecoder().decode(VocabularySnapshot.self, from: JSONEncoder().encode(snapshot)) == snapshot)
}
