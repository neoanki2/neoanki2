import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiSharedUI
import PoemDeckBuilder
import ProseDeckBuilder
import Testing

@testable import NeoAnki2

@Test @MainActor func bundledRegistryHasPoemAndProseBuilders() {
    let registry = DeckBuilderRegistry.bundled

    #expect(registry.features.map(\.id) == ["poem", "prose"])
    #expect(registry.feature(id: "poem")?.descriptor.title == "Poem Deck")
    #expect(registry.feature(id: "prose")?.descriptor.title == "Prose Deck")
    #expect(registry.feature(id: "vocabulary") == nil)
    #expect(registry.feature(id: "missing") == nil)
}

@Test @MainActor func pastedVocabularySavesOnceWithOriginalSourceAndReusesInheritedType() async throws {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki2-vocabulary-builder-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    let factory = LibraryFeatureFactory(library: SQLiteLibraryRepository(store: store))
    let workflow = try #require(factory.makeVocabularyFromText(rootURL: directory))
    let registry = DeckBuilderRegistry.bundled.includingVocabularyFromText(workflow, decks: [], onSaved: { _ in })
    #expect(registry.features.map(\.id) == ["poem", "prose", "vocabulary-from-text"])

    let source = ItemSource(title: "The Last Ferry", excerpt: "The captain called off the crossing.")
    let primary = VocabularyBatchExample(draft: .init(term: .init(language: "en", expression: "call off"),
        meaning: "cancelar", meaningLanguage: "es", sentence: source.excerpt ?? "", sentenceForm: "called off",
        source: source.title), itemSource: source, cloze: false)
    let request = VocabularyBatchRequest(destination: .newDeck(name: "The Last Ferry"),
        words: [.init(examples: [primary])])
    #expect(try await workflow.save(request) == 1)
    #expect(try await workflow.save(request) == 1)
    let deck = try await store.deck(id: request.deckID)
    let rows = try await store.listItems(scope: .deck(deck.id, includeDescendants: false))
    let row = try #require(rows.first)
    let saved = try #require(try await store.fetchItem(id: row.id))
    #expect(rows.count == 1)
    #expect(saved.itemType.id == VocabularySet.typeID)
    #expect(saved.item.source == source)
    let types = try #require(try await store.effectiveItemTypePolicy(for: deck.id))
    #expect(types.itemTypes.contains { $0.id == VocabularySet.typeID })
    #expect(types.itemTypes.contains { $0.id == BuiltInItemTypes.basicID })

    let originalCards = try await store.fetchDueCards(scope: .deck(deck.id, includeDescendants: false))
    let recognition = try #require(originalCards.first)
    let second = VocabularyBatchExample(draft: primary.draft, itemSource: source, cloze: true)
    let extra = VocabularyBatchExample(draft: .init(term: primary.draft.term, meaning: "cancelar",
        meaningLanguage: "es", sentence: "They will call off the parade.", source: "Dictionary"), cloze: false)
    let more = VocabularyBatchRequest(destination: .existingDeck(deck.id), words: [.init(examples: [second, extra])])
    #expect(try await workflow.save(more) == 2)
    let later = try await store.fetchDueCards(scope: .deck(deck.id, includeDescendants: false))
    #expect(later.contains { $0.id == recognition.id })
    let updated = try await store.listItems(scope: .deck(deck.id, includeDescendants: false))
    #expect(updated.map(\.cardCount) == [3])

    let child = try await store.createDeck(Deck(name: "Chapter Two", parentID: deck.id))
    _ = try await workflow.save(.init(destination: .existingDeck(child.id), words: [.init(examples: [primary])]))
    #expect(try await store.effectiveItemTypePolicy(for: child.id)?.sourceDeckID == deck.id)
}

@Test @MainActor func invalidVocabularyBatchCreatesNeitherDeckNorCards() async throws {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki2-vocabulary-builder-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    let workflow = try #require(LibraryFeatureFactory(library: SQLiteLibraryRepository(store: store))
        .makeVocabularyFromText(rootURL: directory))
    let valid = VocabularySetDraft(term: .init(language: "en", expression: "lantern"),
        meaning: "farol", meaningLanguage: "es", sentence: "She lit the lantern.")
    var invalid = valid
    invalid.sentence = "The lamp burned brightly."
    let request = VocabularyBatchRequest(destination: .newDeck(name: "Chapter One"),
        words: [.init(examples: [.init(draft: valid, cloze: true)]),
                .init(examples: [.init(draft: invalid, cloze: true)])])
    await #expect(throws: VocabularySetError.self) { try await workflow.save(request) }
    #expect(try await store.listDecks().isEmpty)
    #expect(try await store.countItems(itemTypeID: VocabularySet.typeID) == 0)
}

@Test(arguments: [VocabularyJudgment.known, .ignored])
@MainActor func vocabularyFromTextWritesAndRestoresAWordWideJudgment(_ judgment: VocabularyJudgment) async throws {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki2-vocabulary-known-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    let workflow = try #require(LibraryFeatureFactory(library: SQLiteLibraryRepository(store: store))
        .makeVocabularyFromText(rootURL: directory))
    let term = VocabularyTerm(language: "en", expression: "bank", sense: "financial institution")
    let original = try await store.setVocabularyJudgment(.unfamiliar, for: term.withoutSense)
    let pair = LanguagePair(learningLanguage: "en", meaningLanguage: "es")
    let text = "She waited by the bank."
    let batchID = UUID()

    let before = try await workflow.analyze(text: text, title: "", pair: pair)
    #expect(before.candidates.contains { $0.id == "bank" })
    #expect(try await workflow.markWord(term, as: judgment, id: batchID))
    #expect(try await workflow.markWord(term, as: judgment, id: batchID))
    #expect(try await !workflow.markWord(term, as: judgment, id: UUID()))
    let opposite: VocabularyJudgment = judgment == .known ? .ignored : .known
    await #expect(throws: VocabularySetError.idConflict) {
        try await workflow.markWord(term, as: opposite, id: batchID)
    }
    let marked = try #require(try await store.vocabularyStatuses(language: "en", expression: "bank").first)
    #expect(marked.term == term.withoutSense)
    #expect(marked.explicitJudgment == judgment)
    let filtered = try await workflow.analyze(text: text, title: "", pair: pair)
    #expect(!filtered.candidates.contains { $0.id == "bank" })
    let published = try await store.vocabularyJudgments(after: 0, limit: 10)
    #expect(published.map(\.change.batchID) == [nil, batchID])

    let undoID = UUID()
    #expect(try await workflow.undoWordJudgment(term, batchID: batchID, undoID: undoID))
    #expect(try await workflow.undoWordJudgment(term, batchID: batchID, undoID: undoID))
    let restored = try #require(try await store.vocabularyStatuses(language: "en", expression: "bank").first)
    #expect(restored.explicitJudgment == original.judgment)
    let after = try await workflow.analyze(text: text, title: "", pair: pair)
    #expect(after.candidates.contains { $0.id == "bank" })
    #expect(try await store.listDecks().isEmpty)
    #expect(try await store.countItems(itemTypeID: VocabularySet.typeID) == 0)
}

@Test @MainActor func vocabularyFromTextUndoRestoresAnAmbiguousSpellingWithAKnownLemma() async throws {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki2-vocabulary-known-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    let workflow = try #require(LibraryFeatureFactory(library: SQLiteLibraryRepository(store: store))
        .makeVocabularyFromText(rootURL: directory))
    _ = try await store.setVocabularyJudgment(.known, for: .init(language: "es", expression: "venir"))
    let term = VocabularyTerm(language: "es", expression: "vino", sense: "came", lemma: "venir")
    let batchID = UUID()
    #expect(try await workflow.markWord(term, as: .known, id: batchID))
    #expect(try await workflow.undoWordJudgment(term, batchID: batchID, undoID: UUID()))

    let draft = VocabularySetDraft(term: term, meaning: "came", meaningLanguage: "en", sentence: "Ella vino temprano.")
    let request = VocabularyBatchRequest(destination: .newDeck(name: "Spanish reading"),
        words: [.init(examples: [.init(draft: draft, cloze: true)])])
    #expect(try await workflow.save(request) == 2)
}

@Test(arguments: [VocabularyJudgment.known, .ignored], [VocabularyJudgment.known, .ignored, .unfamiliar])
@MainActor func vocabularyFromTextUndoKeepsANewerSyncedJudgment(_ markedAs: VocabularyJudgment,
                                                               _ judgment: VocabularyJudgment) async throws {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki2-vocabulary-known-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    let workflow = try #require(LibraryFeatureFactory(library: SQLiteLibraryRepository(store: store))
        .makeVocabularyFromText(rootURL: directory))
    let term = VocabularyTerm(language: "en", expression: "squall", sense: "brief storm")
    let batchID = UUID()
    #expect(try await workflow.markWord(term, as: markedAs, id: batchID))
    let marked = try #require(try await store.vocabularyStatuses(language: "en", expression: "squall").first)
    let markedAt = try #require(marked.judgedAt)
    let later = VocabularyJudgmentChange(id: UUID(), term: term.withoutSense, judgment: judgment,
        changedAt: markedAt.addingTimeInterval(1))
    try await store.mergeVocabularyJudgments([later])

    let isEligible = try await workflow.undoWordJudgment(term, batchID: batchID, undoID: UUID())
    #expect(isEligible == (judgment == .unfamiliar))
    let remaining = try #require(try await store.vocabularyStatuses(language: "en", expression: "squall").first)
    #expect(remaining.explicitJudgment == judgment)
    #expect(remaining.judgedAt == later.changedAt)
}

@Test @MainActor func generatedPoemUsesNativeCreationAndRefreshesModels() async throws {
    let destination = Deck(name: "Poetry")
    let generated = try PoemDeckGenerator.prepare(
        input: PoemDeckInput(
            destinationDeckID: destination.id,
            author: "Author",
            title: "Title",
            text: "one\ntwo\nthree"
        )
    )

    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki2-builder-app-tests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    try await store.createDeck(destination)
    let creation = NativeDeckCreation(library: SQLiteLibraryRepository(store: store))
    let decksModel = DeckListFeatureModel(store: store)
    let itemsModel = ItemBrowserFeatureModel(store: store, mediaStore: await store.media)

    let result = try await creation.create(generated.prepared, parentDeckID: generated.parentDeckID,
                                           context: generated.command).result
    let poem = try await store.deck(id: try #require(result.deckIDs.first))
    await decksModel.load()
    await itemsModel.load()

    #expect(result.itemCount == 3)
    #expect(poem.parentID == destination.id)
    #expect(decksModel.deckTree.count == 1)
    #expect(decksModel.deckTree.first?.summary.name == "Poetry")
    #expect(decksModel.deckTree.first?.children.first?.summary.name == "Title")
    #expect(itemsModel.items.count == 3)
    #expect(itemsModel.dueCount == 3)
    let importedItems = try await store.listItems(
        scope: .deck(poem.id, includeDescendants: false)
    )
    #expect(importedItems.count == 3)
    for summary in importedItems {
        let loaded = try #require(await store.fetchItem(id: summary.id))
        let attribution = try #require(loaded.itemType.field(named: "Attribution"))
        #expect(loaded.item.value(for: attribution.id) == .text("Title · Author"))
        let template = try #require(loaded.itemType.templates.first)
        let resolved = SideContent.resolvedComponents(for: template, from: loaded.item)
        #expect(resolved.first?.region == .label)
        #expect(resolved.first?.purpose == .supporting)
        #expect(resolved.first?.value == .text("Title · Author"))
        #expect(resolved.first?.presentation.reveal == .always)
    }
}
