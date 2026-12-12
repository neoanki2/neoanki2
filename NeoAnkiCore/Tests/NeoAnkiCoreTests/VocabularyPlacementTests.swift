import Foundation
import NeoAnkiCore
import NeoAnkiTestSupport
import Testing

@Suite struct VocabularyPlacementTests {
    private func parts(_ expression: String, _ sentence: String, language: String = "en",
                       forms: [String: [String]] = [:]) -> [[String]] {
        VocabularySet.placements(of: expression, in: sentence, language: language) { forms[$0.lowercased()] ?? [] }
            .map { $0.map { String(sentence[$0]) } }
    }

    @Test func findsTheExpressionAsWrittenFirst() {
        #expect(parts("take", "Take what you need, then take a seat.") == [["Take"], ["take"]])
        #expect(parts("art", "The party started.").isEmpty)
        #expect(parts("ice cream", "I love ice  cream.") == [["ice  cream"]])
    }

    @Test func ignoresApostropheAndStressVariants() {
        #expect(parts("don't", "I don’t know.") == [["don’t"]])
        #expect(parts("don’t", "I don't know.") == [["don't"]])
        #expect(parts("книгу", "Я читаю кни́гу.", language: "uk") == [["кни́гу"]])
        #expect(parts("кни́гу", "Я читаю книгу.", language: "ru") == [["книгу"]])
        #expect(parts("п’ять", "Мені п'ять років.", language: "uk") == [["п'ять"]])
    }

    @Test func findsAPhraseWhoseWordsTheSentenceSeparates() {
        #expect(parts("take off", "Take it off, please.") == [["Take", "off"]])
        #expect(parts("take off", "Take the old wet coat off.") == [["Take", "off"]])
        #expect(parts("pick up", "Pick up the phone.") == [["Pick up"]])
        // A phrase stays within one clause and a few words.
        #expect(parts("take off", "Take it. Off we go.").isEmpty)
        #expect(parts("take off", "Take one two three four five six off.").isEmpty)
    }

    @Test func matchesInflectedFormsThroughDictionaryForms() {
        let forms = ["took": ["take"], "taken": ["take"], "made": ["make"], "her": ["she"]]
        #expect(parts("take", "She took the bus.", forms: forms) == [["took"]])
        #expect(parts("take", "She took the bus.").isEmpty)
        #expect(parts("take off", "She took her coat off.", forms: forms) == [["took", "off"]])
        #expect(parts("take off", "The plane took off late.", forms: forms) == [["took off"]])
        #expect(parts("take sth off", "She took her coat off.", forms: forms) == [["took", "off"]])
        #expect(parts("to take off", "She took her coat off.", forms: forms) == [["took", "off"]])
        #expect(parts("make up one's mind", "She made up her mind.", forms: forms) == [["made up", "mind"]])
        #expect(parts("take [object] off", "Take the lid off.") == [["Take", "off"]])
    }

    @Test func explicitPartsAreFoundInOrder() {
        #expect(parts("took … off", "She took her coat off.") == [["took", "off"]])
        #expect(parts("took...off", "She took her coat off.") == [["took", "off"]])
        #expect(VocabularySet.form(of: VocabularySet.placements(of: "take off", in: "Take it off.", language: "en")[0],
                                   in: "Take it off.") == "Take … off")
    }

    @Test func aSeparatedPhraseBecomesBoldPartsAndOneClozeGroup() throws {
        let draft = VocabularySetDraft(term: .init(language: "en", expression: "take off"), meaning: "remove clothing",
                                       meaningLanguage: "en", sentence: "She took her coat off.", sentenceForm: "took … off")
        let preview = try VocabularySet.preview(draft)
        #expect(preview.reading.filter { $0.styles.contains(.bold) }.map(\.text) == ["took", "off"])
        #expect(preview.cloze == "She […] her coat […].")

        let item = try VocabularySet.makeItem(draft, id: UUID())
        #expect(VocabularySet.term(in: item)?.expression == "take off")
        let type = VocabularySet.itemType
        let production = try #require(CardGenerator.cards(for: item, type: type, now: .now)
            .first { $0.templateID == VocabularySet.productionID })
        let template = try #require(type.templates.first { $0.id == production.templateID })
        let card = DueCard(card: production, item: item, itemType: type, template: template)
        #expect(VocabularySet.productionAnswer(for: card) == "took … off")
        #expect(VocabularySet.check("took off", for: card) == .correct)
        #expect(VocabularySet.check("took … off", for: card) == .correct)
        #expect(VocabularySet.check("take off", for: card) == .incorrect)
    }

    private func productionCard(_ draft: VocabularySetDraft) throws -> DueCard {
        let item = try VocabularySet.makeItem(draft, id: UUID())
        let type = VocabularySet.itemType
        let production = try #require(CardGenerator.cards(for: item, type: type, now: .now)
            .first { $0.templateID == VocabularySet.productionID })
        let template = try #require(type.templates.first { $0.id == production.templateID })
        return DueCard(card: production, item: item, itemType: type, template: template)
    }

    @Test func typedAnswersIgnoreSentenceCapitalsApostrophesAndStressMarks() throws {
        let opening = try productionCard(.init(term: .init(language: "en", expression: "take off"), meaning: "remove",
                                               meaningLanguage: "en", sentence: "Take it off."))
        #expect(VocabularySet.productionAnswer(for: opening) == "Take … off")
        #expect(VocabularySet.check("take off", for: opening) == .correct)
        #expect(VocabularySet.check("Take off", for: opening) == .correct)

        let inside = try productionCard(.init(term: .init(language: "de", expression: "Essen"), meaning: "food",
                                              meaningLanguage: "en", sentence: "Das Essen ist kalt."))
        #expect(VocabularySet.check("essen", for: inside) == .incorrect)

        let apostrophe = try productionCard(.init(term: .init(language: "en", expression: "don't"), meaning: "do not",
                                                  meaningLanguage: "en", sentence: "I don’t know."))
        #expect(VocabularySet.check("don't", for: apostrophe) == .correct)

        let stressed = try productionCard(.init(term: .init(language: "uk", expression: "книгу"), meaning: "book",
                                                meaningLanguage: "en", sentence: "Я читаю кни́гу."))
        #expect(VocabularySet.check("книгу", for: stressed) == .correct)
        #expect(VocabularySet.check("книга", for: stressed) == .incorrect)
    }

    @Test func aPhraseCanBeItsOwnSentence() throws {
        let draft = VocabularySetDraft(term: .init(language: "ja", expression: "ごちそうさまでした"),
                                       meaning: "thank you for the meal", meaningLanguage: "en", sentence: "ごちそうさまでした。")
        let preview = try VocabularySet.preview(draft)
        #expect(preview.reading.filter { $0.styles.contains(.bold) }.map(\.text) == ["ごちそうさまでした"])
        #expect(preview.cloze == "[…]。")
        let card = try productionCard(draft)
        #expect(VocabularySet.productionAnswer(for: card) == "ごちそうさまでした")
        #expect(VocabularySet.check("ごちそうさまでした", for: card) == .correct)

        let bare = try productionCard(.init(term: .init(language: "en", expression: "thank you"), meaning: "gratitude",
                                            meaningLanguage: "en", sentence: "Thank you!"))
        #expect(VocabularySet.check("thank you", for: bare) == .correct)
        // A sentence of nothing but the phrase needs no punctuation either.
        #expect(throws: Never.self) {
            try VocabularySet.preview(.init(term: .init(language: "en", expression: "cheers"), meaning: "goodbye",
                                            meaningLanguage: "en", sentence: "cheers"))
        }
    }

    @Test func explainsWhyADraftCannotBecomeASet() {
        func error(_ draft: VocabularySetDraft, cloze: Bool = true) -> VocabularySetError? {
            do { _ = try VocabularySet.preview(draft, cloze: cloze); return nil }
            catch { return error as? VocabularySetError }
        }
        var draft = VocabularySetDraft(term: .init(language: "en", expression: "take"), meaning: "to grab",
                                       meaningLanguage: "en", sentence: "She took the bus.")
        #expect(error(draft) == .notInSentence("take"))
        draft.sentenceForm = "took"
        #expect(error(draft) == nil)
        draft.sentence = "Took?"
        #expect(error(draft) == nil)

        draft = VocabularySetDraft(term: .init(language: "en", expression: "take"), meaning: "to grab",
                                   meaningLanguage: "en", sentence: "Take it or take nothing.")
        #expect(error(draft) == .repeatedAnswer("Take"))
        // A recognition card alone may show the word twice.
        #expect(error(draft, cloze: false) == nil)

        draft = VocabularySetDraft(term: .init(language: "en", expression: "take off"), meaning: "to take off clothes",
                                   meaningLanguage: "en", sentence: "Take your shoes off.")
        #expect(error(draft) == .meaningRevealsAnswer("Take"))
        #expect(error(draft, cloze: false) == nil)
    }

    @Test func aRecognitionOnlyExampleKeepsARepeatedWord() throws {
        let draft = VocabularySetDraft(term: .init(language: "en", expression: "take"), meaning: "to grab",
                                       meaningLanguage: "en", sentence: "Take it or take nothing.", occurrence: 1)
        #expect(throws: VocabularySetError.repeatedAnswer("take")) {
            try VocabularySet.makeItem(draft, id: UUID())
        }
        let preview = try VocabularySet.preview(draft, cloze: false)
        #expect(preview.reading.filter { $0.styles.contains(.bold) }.map(\.text) == ["take"])
    }

    @Test func aRecognitionOnlyExampleJoinsTheSetForItsWord() async throws {
        let store = try ItemStore(databaseURL: TestTemporaryDirectory.url
            .appendingPathComponent("placement-\(UUID().uuidString).sqlite"), starterItemTypes: [])
        try await store.bootstrap()
        let first = VocabularySetDraft(term: .init(language: "en", expression: "take off"), meaning: "remove",
                                       meaningLanguage: "en", sentence: "She took her coat off.", sentenceForm: "took … off")
        let id = try await store.createVocabularyExample(first, id: UUID(), recognition: true, cloze: true)
        let repeated = VocabularySetDraft(term: .init(language: "en", expression: "take off"), meaning: "remove",
                                          meaningLanguage: "en", sentence: "Take it off, take it all off.")
        #expect(try await store.matchingVocabularySets(repeated).map(\.id) == [id])
        try await store.appendVocabularyExample(repeated, to: id, exampleID: UUID(), recognition: true, cloze: false)
        await #expect(throws: VocabularySetError.repeatedAnswer("Take")) {
            try await store.appendVocabularyExample(repeated, to: id, exampleID: UUID(), recognition: true, cloze: true)
        }
    }
}
