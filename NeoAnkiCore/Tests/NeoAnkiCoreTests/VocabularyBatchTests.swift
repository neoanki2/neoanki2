import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

@Test func vocabularyBatchRecognizesAnExistingCardWithAnIndependentID() async throws {
    let directory = TestTemporaryDirectory.url.appendingPathComponent("vocabulary-batch-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    let deck = try await store.createDeck(Deck(name: "English"))
    try await store.createItemType(VocabularySet.itemType)

    let draft = VocabularySetDraft(term: .init(language: "en", expression: "lantern"),
        meaning: "farol", meaningLanguage: "es", sentence: "She lit the lantern.", deckID: deck.id)
    let item = try VocabularySet.makeExampleItem(draft, id: UUID(), recognition: true, cloze: false)
    let now = Date.now
    let generated = try #require(CardGenerator.cards(for: item, type: VocabularySet.itemType, now: now).first)
    let recognition = Card(itemID: item.id, templateID: generated.templateID, skill: generated.skill,
                           deckID: deck.id, rowSelections: generated.rowSelections)
    try await store.database.insertItemWithCards(item, cards: [recognition], createdAt: now, updatedAt: now)

    let batch = VocabularyBatchRequest(destination: .existingDeck(deck.id),
        words: [.init(examples: [.init(draft: draft, cloze: true)])])
    #expect(try await store.saveVocabularyBatch(batch) == 1)
    let after = try await store.database.fetchCards(for: item.id)
    #expect(after.count == 2)
    #expect(after.contains { $0.id == recognition.id })
    #expect(try await store.saveVocabularyBatch(batch) == 0)
}

@Test func vocabularyBatchRequiresARefreshWhenASelectedWordBecameKnown() async throws {
    let directory = TestTemporaryDirectory.url.appendingPathComponent("vocabulary-batch-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    let term = VocabularyTerm(language: "en", expression: "lantern")
    let draft = VocabularySetDraft(term: term, meaning: "farol", meaningLanguage: "es", sentence: "She lit the lantern.")
    let batch = VocabularyBatchRequest(destination: .newDeck(name: "English"),
        words: [.init(examples: [.init(draft: draft, cloze: true)])])
    _ = try await store.setVocabularyJudgment(.known, for: term)
    await #expect(throws: VocabularyBatchError.knownWordsChanged) {
        try await store.saveVocabularyBatch(batch)
    }
    #expect(try await store.listDecks().isEmpty)
    #expect(try await store.countItems(itemTypeID: VocabularySet.typeID) == 0)
}

@Test func vocabularyBatchFindsExistingCardsAcrossDictionarySenseAndMultipleSets() async throws {
    let directory = TestTemporaryDirectory.url.appendingPathComponent("vocabulary-batch-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    let deck = try await store.createDeck(Deck(name: "English"))
    let manual = VocabularySetDraft(term: .init(language: "en", expression: "lantern"),
        meaning: "farol", meaningLanguage: "es", sentence: "She lit the lantern.", deckID: deck.id)
    _ = try await store.createVocabularySet(manual, now: Date(timeIntervalSince1970: 1))
    _ = try await store.createVocabularyExample(manual, id: UUID(), recognition: true, cloze: false)

    var dictionary = manual
    dictionary.term = VocabularyTerm(language: "en", expression: "lantern", sense: "farol", lemma: "lantern")
    let request = VocabularyBatchRequest(destination: .existingDeck(deck.id),
        words: [.init(examples: [.init(draft: dictionary, cloze: true)])])
    #expect(try await store.saveVocabularyBatch(request) == 0)
    let rows = try await store.listItems(scope: .deck(deck.id, includeDescendants: false))
    #expect(rows.count == 2)
    #expect(rows.map(\.cardCount).sorted() == [1, 2])
}
