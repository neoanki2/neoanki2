import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiVocabularyKit
import Testing
@testable import NeoAnkiMobile
@testable import NeoAnkiSharedUI

/// Headless coverage of the iOS Add Word, Known Words, Vocabulary Packs, and
/// Quick Word Capture journeys in `Platforms/iOSUITests/NeoAnki2MobileUITests.swift`.
/// The tests seed the same visual fixtures as the UI scenarios and drive the
/// composer's lookup policy, the personal vocabulary, the pack sync model, and
/// the Word Capture model against a real SQLite library.
@MainActor
struct IOSVocabularyJourneyTests {
    /// The Simulator's sentence generator: Apple Intelligence is unavailable there.
    private struct SimulatorContextGenerator: ContextGenerating {
        func availability(language: String) async -> ContextCapability {
            .unavailable("Apple Intelligence cannot create sentences in Simulator.")
        }
        func examples(for target: ContextTarget, count: Int, excluding: [String], simpler: Bool) async throws -> [ContextExample] { [] }
    }

    private func seededPacks(_ fixture: MobileVocabularyLibraryModel.VisualFixture,
                             in library: IOSJourneyLibrary) async throws -> MobileVocabularyLibraryModel {
        let packs = MobileVocabularyLibraryModel(rootURL: library.packsURL)
        try await packs.seedVisualFixture(fixture, library: library.repository)
        return packs
    }

    @Test func addWordOpensContextualCaptureAndExplainsUnavailableGeneration() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        _ = try await seededPacks(.vocabulary, in: library)
        // Create offers Add Word, not a separate vocabulary set action.
        #expect(MobileCreateAction.addWord.accessibilityIdentifier == "create-add-word")
        #expect(!MobileCreateAction.allCases.map(\.title).contains("Create Vocabulary Set"))

        #expect(VocabularyExampleLookupPresentation.canFindExamples(word: "swift", language: "en", meaningLanguage: "en",
                                                                    isSearching: false))
        let lookup = VocabularyExampleLookup(generator: SimulatorContextGenerator())
        let choices = try await lookup.meanings(for: "swift", language: "en", meaningLanguage: "en", root: library.packsURL)
        let meaningID = try #require(VocabularyExampleLookupPresentation.automaticMeaningID(in: choices))
        let meaning = choices.first { $0.id == meaningID }
        // The only meaning has no dictionary example.
        #expect(VocabularyExampleLookupPresentation.showsMissingDictionaryExample(for: meaning))
        let capability = await lookup.generationAvailability(language: "en")
        let generation = VocabularyExampleLookupPresentation.generation(
            hasUsableDictionaryExample: false, choiceCount: choices.count, hasSelectedMeaning: true, capability: capability)
        guard case let .unavailable(explanation) = generation else {
            Issue.record("Generation should explain why it is unavailable")
            return
        }
        #expect(explanation.contains("Apple Intelligence"))
        #expect(explanation.contains("Enter an example sentence below."))
        // The sentence field stays for manual entry and Find Examples stays enabled.
        #expect(VocabularyExampleLookupPresentation.canFindExamples(word: "swift", language: "en", meaningLanguage: "en",
                                                                    isSearching: false))
    }

    @Test func knownWordsAndContextualVocabularyCapture() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        let vocabulary = try #require(library.model.features.personalVocabulary)
        func list() async throws -> KnownWordsView.WordList? {
            let statuses = try await vocabulary.vocabularyStatuses(language: "es", expression: nil)
            let rows = await KnownWordsIndex().groups(for: statuses, language: "es", packRoot: nil)
            return KnownWordsView.WordList(statuses: statuses, rows: rows)
        }

        // Mark Known lists "hola" under Known.
        _ = try await vocabulary.setVocabularyJudgment(.known, for: .init(language: "es", expression: "hola"), changeID: UUID())
        #expect(try await list()?.rowsByState[.known]?.map(\.term.expression) == ["hola"])

        // Create Cards saves "laguna" with its sentence and meaning.
        let draft = VocabularySetDraft(term: .init(language: "es", expression: "laguna"), meaning: "lagoon",
                                       meaningLanguage: "en", sentence: "La laguna queda cerca de la casa.")
        _ = try await vocabulary.createVocabularyExample(draft, id: UUID(), recognition: true, cloze: true)
        let words = try #require(try await list())
        #expect(!(words.rowsByState[.known] ?? []).contains { $0.term.expression == "laguna" })
        // The word stays listed rather than disappearing. The UI journey finds it
        // under the "Learning" filter; with no reviews yet the shared grouping
        // reports the unreviewed word as `.unfamiliar`, so this asserts only
        // that it is listed outside Known.
        #expect(words.rowsByState.values.joined().contains { $0.term.expression == "laguna" })

        // Study shows the sentence, reveal shows the meaning, Good completes.
        await library.model.refresh()
        await library.model.beginStudy(scope: .allDecks, title: "All Decks")
        let study = try #require(library.model.activeStudy)
        try await waitForObservedCondition { study.currentCard != nil || study.isComplete }
        let card = try #require(study.currentCard)
        #expect(iosJourneyStudyText(card, revealed: false).contains { $0.contains("queda cerca de la casa.") })
        study.revealAnswer()
        #expect(study.isAnswerRevealed)
        #expect(iosJourneyStudyText(card, revealed: true).contains("lagoon"))
        await study.grade(.good)
        #expect(study.completion.reviews == 1)
        try await waitForObservedCondition { !study.isPreparingQueue && !study.isGrading }
        #expect(study.isComplete, "Session Complete follows the only card of the day")
    }

    @Test func vocabularyPackPersistenceWithoutLegacyBuilder() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        // Add Word lives in Create; there is no legacy Vocabulary Deck builder.
        #expect(MobileCreateAction.allCases.contains(.addWord))
        #expect(!MobileDeckBuilder.allCases.map(\.title).contains("Vocabulary Deck"))
        #expect(MobileLibraryTool.vocabularyPacks.title == "Vocabulary Packs")

        let packs = try await seededPacks(.vocabulary, in: library)
        #expect(packs.installedPacks.contains { $0.title.contains("Acceptance Lexicon") })
        #expect(!MobileVocabularyPacksPresentation(isLoading: false, installedCount: packs.installedPacks.count,
                                                   catalogCount: 0).showsEmptyState)

        // A relaunch reads the installed pack again.
        let relaunched = MobileVocabularyLibraryModel(rootURL: library.packsURL)
        await relaunched.load()
        #expect(relaunched.installedPacks.contains { $0.title.contains("Acceptance Lexicon") })
    }

    @Test func cloudVocabularyCatalogDownloadsAndRemovesOnlyLocalCopy() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        let transport = try #require(MobileVocabularyCloudUITestTransport.make())
        let packs = MobileVocabularyLibraryModel(rootURL: library.packsURL, cloudTransport: transport)
        let sync = packs.sync
        defer { sync.setEnabled(false) }
        sync.setEnabled(true)
        try await waitForObservedCondition { sync.catalog.count == 1 && !sync.isRefreshing }
        let pack = try #require(sync.catalog.first)
        #expect(pack.manifest.id == "acceptance.cloud")
        #expect(!sync.isDownloaded(pack))

        // Download makes it available offline.
        sync.download(pack)
        try await waitForObservedCondition { sync.localPacks.count == 1 && sync.transfers.isEmpty }
        #expect(sync.isDownloaded(pack))
        #expect(sync.errors.isEmpty)

        // Remove from Device keeps the iCloud copy downloadable.
        await sync.removeDownload(packID: "acceptance.cloud")
        #expect(sync.localPacks.isEmpty)
        #expect(sync.catalog.count == 1)
        #expect(!sync.isDownloaded(pack))
        sync.download(pack)
        try await waitForObservedCondition { sync.localPacks.count == 1 && sync.transfers.isEmpty }

        // Turning sync off offers Enable iCloud Sync… and keeps the local copy.
        await library.model.setSyncEnabled(false)
        sync.setEnabled(library.model.syncEnabled)
        #expect(!library.model.syncEnabled)
        #expect(MobileSyncConsent.enableAction == "Enable iCloud Sync…")
        let relaunched = MobileVocabularyLibraryModel(rootURL: library.packsURL, cloudTransport: transport)
        await relaunched.load()
        #expect(relaunched.installedPacks.map(\.id) == ["acceptance.cloud"])
    }

    // Quick Word Capture. The UI journeys use the "mobile-item-lookup" fixture:
    // the Наголос type and Наголоси deck, a Words deck, and the Acceptance
    // Lexicon with "swift" and "начинка".

    private func makeCapture(_ library: IOSJourneyLibrary) async -> WordCaptureModel {
        let capture = library.model.features.makeWordCapture(rootURL: library.packsURL)
        await capture.start()
        return capture
    }

    private func setUp(_ capture: WordCaptureModel, type: ItemType,
                       adjust: (inout [VocabularyFieldBinding]) -> Void = { _ in }) throws {
        var bindings = VocabularyFieldBinding.setupDefaults(for: type, current: capture.configuration)
        adjust(&bindings)
        let configuration = VocabularyDeckConfiguration(dictionaryID: try #require(capture.dictionaryID),
                                                        deckID: try #require(capture.deckID),
                                                        itemTypeID: type.id, bindings: bindings)
        #expect(capture.saveConfiguration(configuration), "\(capture.errorMessage ?? "")")
    }

    @Test func quickWordCaptureRemembersPairAndSavesStressWithoutDefinition() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        _ = try await seededPacks(.itemLookup, in: library)
        let capture = await makeCapture(library)
        let deck = try #require(capture.decks.first { $0.name == "Наголоси" })
        capture.selectDeck(deck.id)
        capture.query = "начинка"
        await capture.search()

        // Set Up This Pair: Наголос, with the stressed form from pronunciation text.
        let type = try await library.itemType(named: "Наголос")
        let stress = try #require(type.fields.first { $0.name == "Форма з наголосом" })
        let phrase = try #require(type.fields.first { $0.name == "Фраза" })
        try setUp(capture, type: type) { bindings in
            if let index = bindings.firstIndex(where: { $0.fieldID == stress.id }) { bindings[index].source = .pronunciationText }
        }
        await capture.search()
        #expect(capture.text[stress.id] == "НА\u{301}ЧИНКА")
        // The required phrase is still empty, so Add is disabled.
        #expect(!capture.canSave)
        capture.setText("Начинка для пирога.", fieldID: phrase.id)
        #expect(capture.canSave)
        await capture.save()
        #expect(capture.errorMessage == nil)
        #expect(capture.successMessage != nil)
        #expect(capture.query.isEmpty)
        let rows = try await library.repository.items(scope: .deck(deck.id), sort: .createdAscending, search: "")
        #expect(rows.count == 1)
        let saved = try #require(try await library.repository.item(id: rows[0].id)?.item)
        #expect(saved.value(for: stress.id) == .text("НА\u{301}ЧИНКА"))
        // No definition is saved for a type without a meaning field binding to it.
        #expect(saved.value(for: phrase.id) == .text("Начинка для пирога."))

        // The next word reuses the setup.
        capture.query = "начинка"
        await capture.search()
        #expect(capture.text[stress.id] == "НА\u{301}ЧИНКА")

        // Reopening Add Word remembers the deck and the pair's item type.
        let reopened = await makeCapture(library)
        #expect(reopened.deckID == deck.id)
        #expect(reopened.destinationName == "Наголоси")
        #expect(reopened.itemType?.name == "Наголос")
        reopened.query = "начинка"
        await reopened.search()
        #expect(reopened.text[stress.id] == "НА\u{301}ЧИНКА")
        #expect(reopened.hasDraft, "Done with a draft asks to discard it")
    }

    @Test func quickWordCaptureGenericMeaningAndManualFallback() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        _ = try await seededPacks(.itemLookup, in: library)
        let capture = await makeCapture(library)
        let words = try #require(capture.decks.first { $0.name == "Words" })
        capture.selectDeck(words.id)
        capture.query = "swift"
        await capture.search()

        // Basic takes the dictionary meaning on its Back field by default.
        let basic = try await library.itemType(named: "Basic")
        let back = try #require(basic.fields.first { $0.name == "Back" })
        try setUp(capture, type: basic)
        await capture.search()
        #expect(capture.text[back.id] == "Moving quickly and smoothly.")
        await capture.save()
        #expect(capture.successMessage != nil)

        // An unknown word falls back to a manual answer.
        capture.query = "notaword"
        await capture.search()
        #expect(capture.results.isEmpty)
        #expect(!capture.canSave)
        capture.enterManually()
        capture.setText("My own definition", fieldID: back.id)
        #expect(capture.text[back.id] == "My own definition")
        #expect(capture.canSave)
        await capture.save()
        #expect(capture.errorMessage == nil)
        #expect(try await library.repository.items(scope: .deck(words.id), sort: .createdAscending, search: "").count == 2)

        // Add Word from the Words deck reopens with the Basic setup.
        let fromDeck = library.model.features.makeWordCapture(rootURL: library.packsURL)
        await fromDeck.start(deckID: words.id)
        #expect(fromDeck.itemType?.name == "Basic")
        fromDeck.query = "swift"
        #expect(fromDeck.query == "swift")
    }
}
