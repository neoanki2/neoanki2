import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiVocabularyKit
import Testing

@testable import NeoAnki2
@testable import NeoAnkiSharedUI

/// FastFunctionalJourneyTests.testVocabularyJourney
/// (UITests/NeoAnki2UITests/VocabularyUITests.swift), headless.
///
/// The steps run through the models behind the windows: VocabularyLibraryModel
/// (Vocabulary Packs…), WordCaptureModel with the setup sheet's suggested
/// bindings (File > Add Word… > Use Custom Item Type…), ItemsModel/DecksModel
/// (Browse and the sidebar), and PersonalVocabulary with KnownWordsView's
/// catalog, filter labels, and empty-state text (Known Words). The pack is
/// compiled from the UI fixture's JSONL entry with the same descriptor the UI
/// test passes to `neoanki-vocab compile`. Menu item presence (no "Create
/// Vocabulary Set…" item) is not observable headlessly: LibraryCommands
/// declares no such command.
@Test @MainActor func vocabularyPackWordCaptureAndKnownWordsJourney() async throws {
    let journey = try await ImportLaunchJourneyLibrary()
    let ukrainian = try await journey.library.createDeck(Deck(name: "Ukrainian"))
    await journey.decks.load()
    journey.decks.selectedScope = .deck(ukrainian.id)

    // Library > Vocabulary Packs… > Import, then Done.
    #expect(journey.commands.canUseVocabularyUI)
    let packs = VocabularyLibraryModel(rootURL: journey.root.appendingPathComponent("Vocabulary Packs", isDirectory: true))
    await packs.load()
    #expect(packs.installedPacks.isEmpty, "The sheet starts with its import empty state")
    #expect(await packs.importPack(from: try compileUkrainianFixturePack(in: journey.root)))
    #expect(packs.installedPacks.map(\.title) == ["Ukrainian UI Fixture"])

    // File > Add Word… > Use Custom Item Type…, set up the pair with Basic.
    journey.session.show(.wordCapture(deckID: journey.decks.selectedDeckID))
    #expect(!journey.commands.canUseVocabularyUI, "Add Word… is open")
    func openCapture() async -> WordCaptureModel {
        // LibraryFeatureFactory.makeWordCapture with an immediate lookup.
        let capture = WordCaptureModel(library: journey.library, rootURL: packs.rootURL,
                                       lookup: DictionaryLookupModel(delay: .zero))
        await capture.start(deckID: journey.decks.selectedDeckID)
        return capture
    }
    let capture = await openCapture()
    #expect(capture.destinationName == "Ukrainian")
    #expect(capture.selectedPack?.title == "Ukrainian UI Fixture")
    capture.query = "слово"
    await capture.search()
    #expect(capture.configuration == nil, "Set Up is offered before the first capture")
    let basic = try #require(capture.authoringTypes.first { $0.name == "Basic" })
    let dictionaryID = try #require(capture.dictionaryID)
    #expect(capture.saveConfiguration(VocabularyDeckConfiguration(
        dictionaryID: dictionaryID, deckID: ukrainian.id, itemTypeID: basic.id,
        bindings: VocabularyDeckConfiguration.suggestedBindings(for: basic, existing: capture.configuration)
    )))
    #expect(capture.itemType?.name == "Basic")

    for addition in 1...2 {
        if addition > 1 {
            capture.query = "слово"
            await capture.search()
        }
        #expect(capture.canSave, "Add is enabled for capture \(addition)")
        await capture.save()
        #expect(capture.errorMessage == nil)
        #expect(capture.successMessage?.contains("Ukrainian") == true)
        #expect(capture.query.isEmpty, "The flow stays open for another word")
    }
    await capture.awaitSavedNotifications()
    journey.session.dismissPresentation()

    // Reopening remembers the pair's setup.
    let reopened = await openCapture()
    #expect(reopened.itemType?.name == "Basic")

    // Browse: both captured items are in the deck, and no child deck was made.
    await journey.decks.load()
    await journey.items.load(scope: journey.decks.studyScope)
    #expect(journey.items.items.count == 2, "Items 1–2 of 2")
    #expect(journey.decks.summaries.map(\.name) == ["Ukrainian"])

    // Known Words: add книга as known in Ukrainian.
    let vocabulary = try #require(LibraryFeatureFactory(library: journey.library).personalVocabulary)
    _ = try await vocabulary.setVocabularyJudgment(
        .known, for: VocabularyTerm(language: "uk", expression: "книга").withoutSense, changeID: UUID())
    let statuses = try await vocabulary.vocabularyStatuses(language: nil, expression: nil)
    var catalog = KnownWordsView.WordCatalog(statuses: statuses)
    #expect(catalog.languages == ["uk"], "The language picker offers Ukrainian and not English")
    let language = catalog.language(preferred: "uk")
    let rows = await KnownWordsIndex().groups(for: catalog.statusesByLanguage[language, default: []],
                                              language: language, packRoot: packs.rootURL)
    catalog.store(rows, for: language)
    let list = try #require(catalog.lists[language]?.list)

    #expect(KnownWordsView.filterLabel(.ignored, in: list) == "Ignored (0)")
    #expect((list.rowsByState[.ignored] ?? []).isEmpty)
    #expect(KnownWordsView.emptyMessage(language: language, filter: .ignored).title == "No Ignored Words")
    #expect(KnownWordsView.filterLabel(.known, in: list).hasPrefix("Known ("))
    #expect((list.rowsByState[.known] ?? []).contains { $0.term.expression == "книга" })
}

/// Compiles the UI journey's fixture entry the way `neoanki-vocab compile`
/// does in VocabularyUITests.makeVocabularyPackFixture.
private func compileUkrainianFixturePack(in root: URL) throws -> URL {
    let source = root.appendingPathComponent("entries.jsonl")
    let entry = """
    {"id":"uk:слово:ui","language":"uk","canonicalForm":{"text":{"value":"слово","language":"uk"},"kind":"lemma","grammaticalFeatures":[]},"forms":[],"pronunciations":[{"id":"stress","scheme":"orthographic-respelling","label":"Stress","representations":[{"text":{"_0":{"value":"сло́во","language":"uk"}}}]}],"senses":[{"id":"sense-1","definitions":[{"id":"definition-1","text":{"value":"Одиниця мови, що служить для називання понять.","language":"uk"}}],"examples":[{"id":"example-1","text":{"value":"Це важливе слово.","language":"uk"},"target":{"exactText":"слово"}}],"labels":[]}]}
    """
    try Data((entry + "\n").utf8).write(to: source, options: .atomic)
    let pack = root.appendingPathComponent("Ukrainian-UI.neovocab", isDirectory: true)
    _ = try VocabularyPackCompiler.compile(
        jsonlURL: source,
        to: pack,
        descriptor: .init(id: "ui.fixture.uk", title: "Ukrainian UI Fixture", languages: ["uk"],
                          capabilities: [.lexicon, .pronunciation, .corpus])
    )
    return pack
}

@Test func addWordOffersOnlyLearningLanguagesFromPairs() {
    #expect(VocabularyLanguagePicker.options(choices: ["ja", "uk"], selection: "ja") == ["ja", "uk"])
    #expect(VocabularyLanguagePicker.options(choices: ["ja", "uk"], selection: "") == ["ja", "uk"])
    #expect(VocabularyLanguagePicker.options(choices: ["ja", "uk"], selection: "de") == ["ja", "uk", "de"],
            "A word captured in an unpaired language keeps its language.")
    #expect(VocabularyLanguagePicker.options(choices: [], selection: "").count > 100,
            "Without pairs or Known Words, every language is offered.")
}

@Test func addWordWithoutPairsOffersTheLanguagesInKnownWords() {
    let pairs = [LanguagePair(learningLanguage: "ja", meaningLanguage: "en")]
    #expect(VocabularyComposerView.learningLanguageChoices(pairs: pairs, knownWordLanguages: ["en", "uk"]) == ["ja"],
            "Pairs decide when they are set.")
    #expect(VocabularyComposerView.learningLanguageChoices(pairs: [], knownWordLanguages: ["en", "uk"]) == ["en", "uk"])
    func status(_ language: String, _ judgment: VocabularyJudgment?) -> VocabularyStatus {
        .init(term: .init(language: language, expression: "w\(language)"), judgment: judgment)
    }
    let languages = VocabularyComposerView.knownWordLanguages([
        status("uk", .known), status("en", .unfamiliar), status("uk", .unfamiliar), status("de", .ignored), status("fr", nil),
    ])
    #expect(languages == ["en", "uk"], "Languages with only ignored or unassessed words are left out.")
}
