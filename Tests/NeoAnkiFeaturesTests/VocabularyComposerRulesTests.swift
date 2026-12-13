import Foundation
import NeoAnkiApplication
import NeoAnkiCore
@testable import NeoAnkiFeatures
import Testing

@Suite struct VocabularyComposerRulesTests {
    private typealias Rules = VocabularyComposerRules

    private let japanese = LanguagePair(learningLanguage: "ja", meaningLanguage: "en")
    private let portuguese = LanguagePair(learningLanguage: "pt", meaningLanguage: "uk")

    private func meaning(_ text: String = "to depart", lemma: String = "take off", forms: [String] = [],
                         examples: [VocabularyExampleLookup.Example] = []) -> VocabularyExampleLookup.Meaning {
        .init(id: text, lemma: lemma, headword: lemma, text: text, language: "en", forms: forms, examples: examples)
    }

    private func example(_ id: Int, _ sentence: String, form: String? = nil) -> VocabularyExampleLookup.Example {
        .init(id: id, sentence: sentence, form: form, citation: nil)
    }

    private func input(_ word: String, _ sentence: String, exactForm: String = "",
                       forms: [String] = []) -> Rules.PlacementInput {
        .init(word: word, sentence: sentence, language: "en", exactForm: exactForm, forms: forms)
    }

    private func draft(_ expression: String = "take", sense: String? = nil, lemma: String? = nil,
                       meaning: String = "", meaningLanguage: String = "en", sentence: String = "") -> VocabularySetDraft {
        .init(term: .init(language: "en", expression: expression, sense: sense, lemma: lemma), meaning: meaning,
              meaningLanguage: meaningLanguage, sentence: sentence)
    }

    // MARK: Languages

    @Test func learningLanguagesComeFromPairsElseKnownWords() {
        #expect(Rules.learningLanguageChoices(pairs: [japanese, portuguese], knownWordLanguages: ["de"]) == ["ja", "pt"])
        #expect(Rules.learningLanguageChoices(pairs: [], knownWordLanguages: ["de", "uk"]) == ["de", "uk"])
        #expect(Rules.learningLanguageChoices(pairs: [], knownWordLanguages: []).isEmpty)
    }

    @Test func initialLearningLanguagePrefersThePairedLastUsedLanguage() {
        let pairs = [japanese, portuguese]
        #expect(Rules.initialLearningLanguage(pairs: pairs, knownWordLanguages: [], lastUsed: "pt") == "pt")
        #expect(Rules.initialLearningLanguage(pairs: pairs, knownWordLanguages: ["de"], lastUsed: "de") == "ja",
                "An unpaired last language gives way to the first pair.")
        #expect(Rules.initialLearningLanguage(pairs: pairs, knownWordLanguages: [], lastUsed: "") == "ja")
    }

    @Test func initialLearningLanguageWithoutPairsKeepsTheLastUsedLanguage() {
        #expect(Rules.initialLearningLanguage(pairs: [], knownWordLanguages: ["de", "uk"], lastUsed: "fr") == "fr",
                "The last language is kept even without words in Known Words.")
        #expect(Rules.initialLearningLanguage(pairs: [], knownWordLanguages: ["de", "uk"], lastUsed: "") == "de")
        #expect(Rules.initialLearningLanguage(pairs: [], knownWordLanguages: [], lastUsed: "").isEmpty)
    }

    @Test func initialMeaningLanguageFollowsPairsThenTheLastUsedThenTheLearningLanguage() {
        func initial(_ language: String, pairs: [LanguagePair] = [], lastUsed: String = "") -> String {
            Rules.initialMeaningLanguage(learningLanguage: language, pairs: pairs, lastUsed: lastUsed, systemLanguage: "sv")
        }
        #expect(initial("ja", pairs: [japanese], lastUsed: "de") == "en")
        #expect(initial("pt-br", pairs: [portuguese]) == "uk", "A regional language uses its primary language's pair.")
        #expect(initial("es", pairs: [japanese], lastUsed: "de") == "de")
        #expect(initial("es", pairs: [japanese]) == "es")
        #expect(initial("") == "sv", "With no learning language, the system language is used.")
        #expect(initial("", lastUsed: "de") == "de")
    }

    @Test func meaningLanguageOnLanguageChange() {
        func changed(from previous: String, to next: String, meaning: String = "", meaningLanguage: String,
                     pairs: [LanguagePair] = [], lastUsed: String = "") -> String? {
            Rules.meaningLanguage(changingLanguageFrom: previous, to: next, meaning: meaning,
                                  meaningLanguage: meaningLanguage, pairs: pairs, lastUsed: lastUsed)
        }
        #expect(changed(from: "es", to: "ja", meaning: "cat", meaningLanguage: "es", pairs: [japanese]) == nil,
                "An entered meaning keeps its language.")
        #expect(changed(from: "es", to: "ja", meaningLanguage: "de", pairs: [japanese], lastUsed: "fr") == "en",
                "A pair decides over everything else.")
        #expect(changed(from: "es", to: "de", meaningLanguage: "es", lastUsed: "fr") == nil,
                "A meaning language used before is kept.")
        #expect(changed(from: "es", to: "de", meaningLanguage: "es") == "de", "It follows the learning language.")
        #expect(changed(from: "", to: "de", meaningLanguage: "en") == "de", "Choosing the first language sets it.")
        #expect(changed(from: "es", to: "de", meaningLanguage: "en") == nil, "A chosen meaning language is kept.")
        #expect(changed(from: "es", to: "", meaningLanguage: "es") == nil)
    }

    // MARK: The word in its sentence

    @Test func withoutASentenceTheWordIsTheSentence() {
        #expect(!Rules.hasSentence(""))
        #expect(!Rules.hasSentence(" \n "))
        #expect(Rules.cardSentence(sentence: " \n ", word: "Thank you") == "Thank you")
        #expect(Rules.cardSentence(sentence: "She took it.", word: "take") == "She took it.")
    }

    @Test func formsAreTheMeaningsLemmaThenItsForms() {
        #expect(Rules.forms(of: nil).isEmpty)
        #expect(Rules.forms(of: meaning(lemma: "книжка", forms: ["книжку", "книжки"])) == ["книжка", "книжку", "книжки"])
    }

    @Test func placementFindsTheWordAsWrittenOrInflected() throws {
        let asWritten = try #require(Rules.placement(for: input("take", "Take a seat."), packForms: [:]))
        #expect(asWritten.sentenceForm == nil)
        #expect(asWritten.display == "Take")

        let inflected = try #require(Rules.placement(for: input("take", "She took the last bus."), packForms: [:]))
        #expect(inflected.sentenceForm == "took")

        let listed = try #require(Rules.placement(
            for: .init(word: "книжка", sentence: "Я читаю книжку.", language: "uk", exactForm: "", forms: ["книжку"]),
            packForms: [:]))
        #expect(listed.sentenceForm == "книжку")

        #expect(Rules.placement(for: input("dog", "She took the last bus."), packForms: [:]) == nil)
        #expect(Rules.placement(for: input("take", ""), packForms: [:]) == nil)
    }

    @Test func aTypedFormIsWhatTheSentenceWrites() throws {
        let typed = try #require(Rules.placement(for: input("take", "Take a seat.", exactForm: " Take "), packForms: [:]))
        #expect(typed.sentenceForm == "Take", "A typed form is recorded even when it is the word itself.")

        let other = try #require(Rules.placement(for: input("take", "She took the bus.", exactForm: "took"), packForms: [:]))
        #expect(other.sentenceForm == "took")

        #expect(Rules.placement(for: input("take", "She took the bus.", exactForm: "bring"), packForms: [:]) == nil,
                "A typed form missing from the sentence is not replaced by the word.")
        let blank = try #require(Rules.placement(for: input("take", "She took the bus.", exactForm: "  "), packForms: [:]))
        #expect(blank.sentenceForm == "took", "A blank typed form searches for the word.")
    }

    @Test func formFieldAppearsOnlyWhenTheSentenceNeedsIt() {
        let took = VocabularySentenceForms.Placement(sentenceForm: "took", occurrence: 0, count: 1, display: "took")
        let same = VocabularySentenceForms.Placement(sentenceForm: nil, occurrence: 0, count: 1, display: "Take")
        func shows(_ sentence: String, form: String = "", placement: VocabularySentenceForms.Placement?) -> Bool {
            Rules.showsFormField(sentence: sentence, exactForm: form, word: "take", placement: placement)
        }
        #expect(!shows(" ", placement: nil), "Without a sentence there is no form to give.")
        #expect(shows("She took it.", placement: nil), "A word the sentence does not use needs a form.")
        #expect(shows("She took it.", placement: took))
        #expect(!shows("Take a seat.", placement: same), "The word as entered, in any case, needs no form.")
        #expect(shows("Take a seat.", form: "Take", placement: same), "A typed form stays editable.")
    }

    // MARK: The cards' draft

    @Test func termKeepsTheDraftsSenseAndLemmaWhileTheWordIsUnchanged() {
        let saved = VocabularyTerm(language: "en", expression: "Take", sense: "grab", lemma: "take")
        let same = Rules.term(word: " take ", language: "en", draftTerm: saved, selectedMeaning: nil, meaningChoiceCount: 0)
        #expect(same == VocabularyTerm(language: "en", expression: "take", sense: "grab", lemma: "take"))

        let other = Rules.term(word: "make", language: "en", draftTerm: saved, selectedMeaning: nil, meaningChoiceCount: 0)
        #expect(other.sense == nil && other.lemma == nil)
        let otherLanguage = Rules.term(word: "take", language: "de", draftTerm: saved, selectedMeaning: nil,
                                       meaningChoiceCount: 0)
        #expect(otherLanguage.sense == nil && otherLanguage.lemma == nil)
    }

    @Test func termTakesTheSenseOnlyFromAChoiceAmongSeveralMeanings() {
        let saved = VocabularyTerm(language: "en", expression: "take off", sense: "remove", lemma: "take")
        let chosen = meaning("to depart", lemma: "take off")
        let only = Rules.term(word: "take off", language: "en", draftTerm: saved, selectedMeaning: chosen,
                              meaningChoiceCount: 1)
        #expect(only.sense == "remove", "A single dictionary meaning leaves the sense as it was.")
        #expect(only.lemma == "take off")
        let several = Rules.term(word: "take off", language: "en", draftTerm: saved, selectedMeaning: chosen,
                                 meaningChoiceCount: 2)
        #expect(several.sense == "to depart")
        let fresh = Rules.term(word: "take off", language: "en", draftTerm: .init(language: "en", expression: ""),
                               selectedMeaning: chosen, meaningChoiceCount: 1)
        #expect(fresh.sense == nil && fresh.lemma == "take off")
    }

    @Test func candidateRecordsThePlacementAndDropsProductionSentences() {
        var base = draft(meaning: "to depart", sentence: "typed")
        base.occurrence = 3
        base.sentenceForm = "old"
        base.productionSentence = "Production."
        base.productionForm = "form"
        base.productionOccurrence = 1
        base.source = "Book"
        let term = VocabularyTerm(language: "en", expression: "take off")
        let placement = VocabularySentenceForms.Placement(sentenceForm: "took … off", occurrence: 1, count: 2,
                                                          display: "took … off")
        let placed = Rules.candidate(draft: base, term: term, sentence: "She took it off.", placement: placement)
        #expect(placed.term == term)
        #expect(placed.sentence == "She took it off.")
        #expect(placed.sentenceForm == "took … off")
        #expect(placed.occurrence == 1)
        #expect(placed.productionSentence == nil && placed.productionForm == nil && placed.productionOccurrence == nil)
        #expect(placed.meaning == "to depart" && placed.source == "Book")

        let unplaced = Rules.candidate(draft: base, term: term, sentence: "take off", placement: nil)
        #expect(unplaced.sentenceForm == nil)
        #expect(unplaced.occurrence == 0)
    }

    @Test func previewChecksTheSentenceBeforeAMeaningIsEntered() throws {
        #expect(Rules.preview(of: draft(sentence: "Take a seat."), word: "  ", language: "en", cloze: true) == nil)
        #expect(Rules.preview(of: draft(sentence: "Take a seat."), word: "take", language: "", cloze: true) == nil)

        let placeholder = try #require(Rules.preview(of: draft(sentence: "Take a seat."), word: "take", language: "en",
                                                     cloze: true))
        #expect(throws: Never.self) { try placeholder.get() }

        let missing = try #require(Rules.preview(of: draft(sentence: "Sit down."), word: "take", language: "en", cloze: true))
        #expect(throws: VocabularySetError.notInSentence("take")) { try missing.get() }
    }

    @Test func previewChecksAMissingMeaningLanguageAsTheLearningLanguage() throws {
        let unset = draft(meaning: "to grab", meaningLanguage: "", sentence: "Take a seat.")
        #expect(throws: VocabularySetError.missingMeaning) { try VocabularySet.preview(unset) }
        let result = try #require(Rules.preview(of: unset, word: "take", language: "en", cloze: true))
        #expect(throws: Never.self) { try result.get() }
    }

    @Test func previewOfAStandalonePhrase() throws {
        let phrase = draft("thank you", sentence: Rules.cardSentence(sentence: "", word: "thank you"))
        let result = try #require(Rules.preview(of: phrase, word: "thank you", language: "en", cloze: true))
        #expect(throws: Never.self) { try result.get() }
    }

    @Test func firstUsableExampleSkipsExamplesWithoutTheWord() {
        let choice = meaning("to grab", lemma: "take", examples: [
            example(1, "Sit down, please."), example(2, "She took the last bus."), example(3, "Take a seat."),
        ])
        let found = Rules.firstUsableExample(for: choice, word: "take", language: "en", meaningLanguage: "en",
                                             packForms: [:], cloze: true)
        #expect(found?.id == 2)

        let none = meaning("to grab", lemma: "take", examples: [example(1, "Sit down, please."), example(2, "")])
        #expect(Rules.firstUsableExample(for: none, word: "take", language: "en", meaningLanguage: "en",
                                         packForms: [:], cloze: true) == nil)
        #expect(Rules.firstUsableExample(for: meaning(), word: "take", language: "en", meaningLanguage: "en",
                                         packForms: [:], cloze: true) == nil)
    }

    @Test func firstUsableExampleUsesTheExamplesOwnForm() {
        let choice = meaning("to read", lemma: "читати", examples: [
            example(1, "Я читаю книжку.", form: "книжку"), example(2, "Я читаю книжку.", form: "читаю"),
        ])
        let found = Rules.firstUsableExample(for: choice, word: "читати", language: "uk", meaningLanguage: "en",
                                             packForms: [:], cloze: true)
        #expect(found?.id == 1, "The recorded form is trusted over the word itself.")
        let wrong = meaning("to read", lemma: "читати", examples: [example(1, "Я читаю книжку.", form: "читав")])
        #expect(Rules.firstUsableExample(for: wrong, word: "читати", language: "uk", meaningLanguage: "en",
                                         packForms: [:], cloze: true) == nil)
    }

    @Test func firstUsableExampleNeedsValidCards() {
        let choice = meaning("take", lemma: "take", examples: [example(1, "Take a seat.")])
        #expect(Rules.firstUsableExample(for: choice, word: "take", language: "en", meaningLanguage: "en",
                                         packForms: [:], cloze: true) == nil,
                "A meaning that gives the word away makes no cards.")
        #expect(Rules.firstUsableExample(for: choice, word: "take", language: "en", meaningLanguage: "",
                                         packForms: [:], cloze: true) == nil,
                "Unlike the preview, the meaning language is checked as given.")
    }

    // MARK: Editing

    @Test func changingTheWordClearsTheExampleFoundForThePreviousOne() {
        func reset(from previous: String, to next: String, sourcedWord: String? = "take",
                   sentence: String = "She took it.", sourcedSentence: String? = "She took it.") -> Rules.WordChangeReset {
            Rules.reset(changingWordFrom: previous, to: next, sourcedWord: sourcedWord, sentence: sentence,
                        sourcedSentence: sourcedSentence)
        }
        #expect(reset(from: "take", to: "make") == .init(clearsForm: true, clearsSourcedSentence: true))
        #expect(reset(from: "take", to: "make", sentence: "I edited it.") == .init(clearsForm: true, clearsSourcedSentence: false),
                "An edited sentence is the learner's own.")
        #expect(reset(from: "make", to: "take") == .none, "Returning to the example's word keeps it.")
        #expect(reset(from: "", to: "take", sourcedWord: nil) == .none, "The first word clears nothing.")
        #expect(reset(from: "take", to: "make", sourcedWord: nil, sentence: "", sourcedSentence: nil)
                == .init(clearsForm: true, clearsSourcedSentence: false))
    }

    // MARK: Legacy drafts

    @Test func legacyDraftFileNames() {
        let seed = draft("take")
        var seedWithDeck = seed
        seedWithDeck.deckID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")
        #expect(Rules.legacyDraftFileName(word: "", editorDraft: nil) == "draft.json")
        #expect(Rules.legacyDraftFileName(word: "", editorDraft: seed) == "draft.json")
        #expect(Rules.legacyDraftFileName(word: "take", editorDraft: nil) == nil, "A composer opened with a word restores nothing.")
        #expect(Rules.legacyDraftFileName(word: "make", editorDraft: seed) == nil)
        #expect(Rules.legacyDraftFileName(word: "take", editorDraft: seed)
                == "draft-5263edebc0da194c5fd1a5fb69bbbf93f4726e88237e05e3246d320fa0f968e5.json")
        #expect(Rules.legacyDraftFileName(word: "take", editorDraft: seedWithDeck)
                == "draft-68077574cc7842e9ff87541d4a7da344c64b24c96c69ff2b2d5cb1ccb6428461.json")
    }

    private func legacyDraft(expression: String = "take off", meaning: String = "to remove", deckID: UUID? = nil,
                             examples: [ContextExample] = []) -> Rules.LegacyContextDraft {
        .init(target: .init(expression: expression, language: "en", meaning: meaning, forms: ["took off"]),
              sourceSentence: "Typed sentence.", deckID: deckID, examples: examples, groupID: UUID())
    }

    @Test func legacyDraftRestoresTheSelectedExample() throws {
        let deck = UUID()
        let unchecked = ContextExample(sentence: "Unchecked.", provenance: .init(origin: .generated, sourceName: "AI"),
                                       needsMeaningCheck: true)
        var unselected = ContextExample(sentence: "Unselected.", provenance: .init(origin: .manual, sourceName: "Me"))
        unselected.isSelected = false
        let selected = ContextExample(sentence: "She took her coat off.", meaning: "to undress",
                                      provenance: .init(origin: .dictionary, sourceName: "Dictionary",
                                                        attribution: "Author", sourceURL: "https://example.org"))
        let saved = legacyDraft(deckID: deck, examples: [unchecked, unselected, selected])
        let restored = try #require(Rules.restoration(of: saved, deckIDs: [deck]))
        #expect(restored.word == "take off" && restored.language == "en")
        #expect(restored.deckID == deck)
        #expect(restored.example == .init(sentence: "She took her coat off.", form: "took off",
                                          source: "Dictionary · Author · https://example.org"),
                "The draft's own forms are tried first, as written.")
        #expect(restored.sentence == "She took her coat off.")
        #expect(restored.meaning == "to undress")
        #expect(restored.meaningLanguage == "en")
    }

    @Test func legacyDraftWithoutASelectedExampleRestoresTheTypedSentence() throws {
        let gone = UUID()
        let plain = ContextExample(sentence: "Sit down.", provenance: .init(origin: .manual, sourceName: "Me"))
        let restored = try #require(Rules.restoration(of: legacyDraft(deckID: gone), deckIDs: [UUID()]))
        #expect(restored.deckID == nil, "A deleted deck is not restored.")
        #expect(restored.example == nil)
        #expect(restored.sentence == "Typed sentence.")
        #expect(restored.meaning == "to remove")

        let unplaced = try #require(Rules.restoration(of: legacyDraft(meaning: "", examples: [plain]), deckIDs: []))
        #expect(unplaced.example == .init(sentence: "Sit down.", form: nil, source: "Me"))
        #expect(unplaced.meaning.isEmpty)
        #expect(unplaced.meaningLanguage == nil, "Without a meaning, the meaning language is kept.")

        #expect(Rules.restoration(of: legacyDraft(expression: ""), deckIDs: []) == nil)
    }
}
