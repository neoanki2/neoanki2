import Foundation
import NeoAnkiCore
@testable import NeoAnkiFeatures
import Testing

@Suite struct VocabularySentenceFormsTests {
    private func found(_ expression: String, _ sentence: String, language: String = "en", forms: [String] = [],
                       dictionaryForms: [String: [String]] = [:]) -> VocabularySentenceForms.Placement? {
        VocabularySentenceForms.locate(expression, in: sentence, language: language, forms: forms,
                                       dictionaryForms: dictionaryForms)
    }

    /// Every placement must also be what saving the draft finds, without a lemmatizer.
    private func savedParts(_ expression: String, _ sentence: String, language: String = "en",
                            placement: VocabularySentenceForms.Placement) throws -> [String] {
        let draft = VocabularySetDraft(term: .init(language: language, expression: expression), meaning: "—",
                                       meaningLanguage: "en", sentence: sentence, occurrence: placement.occurrence,
                                       sentenceForm: placement.sentenceForm)
        return try VocabularySet.preview(draft).reading.filter { $0.styles.contains(.bold) }.map(\.text)
    }

    @Test func aWordWrittenAsEnteredNeedsNoSentenceForm() throws {
        let placement = try #require(found("take", "Take a seat."))
        #expect(placement.sentenceForm == nil)
        #expect(placement.display == "Take")
        #expect(try savedParts("take", "Take a seat.", placement: placement) == ["Take"])
    }

    @Test func findsIrregularAndRegularInflections() throws {
        for (word, sentence, form) in [("take", "She took the last bus.", "took"),
                                       ("go", "We went home early.", "went"),
                                       ("child", "The children are asleep.", "children"),
                                       ("try", "He tried again.", "tried")] {
            let placement = try #require(found(word, sentence), "\(word) in \(sentence)")
            #expect(placement.sentenceForm == form)
            #expect(try savedParts(word, sentence, placement: placement) == [form])
        }
    }

    @Test func findsPhrasesWhoseWordsAreInflectedOrSeparated() throws {
        let separated = try #require(found("take off", "She took her coat off."))
        #expect(separated.sentenceForm == "took … off")
        #expect(try savedParts("take off", "She took her coat off.", placement: separated) == ["took", "off"])

        let together = try #require(found("give up", "He never gives up."))
        #expect(together.sentenceForm == "gives up")

        let objectInside = try #require(found("take off", "Take it off."))
        #expect(objectInside.sentenceForm == nil)
        #expect(objectInside.display == "Take … off")
        #expect(try savedParts("take off", "Take it off.", placement: objectInside) == ["Take", "off"])
    }

    @Test func dictionaryFormsCoverWordsTheLemmatizerDoesNotKnow() throws {
        let placement = try #require(found("читати", "Я читаю книжку.", language: "uk",
                                           dictionaryForms: ["читаю": ["читати"]]))
        #expect(placement.sentenceForm == "читаю")
        #expect(try savedParts("читати", "Я читаю книжку.", language: "uk", placement: placement) == ["читаю"])
        let listed = try #require(found("книжка", "Я читаю книжку.", language: "uk", forms: ["книжку", "книжки"]))
        #expect(listed.sentenceForm == "книжку")
    }

    @Test func findsSeparableVerbsWithTheirPrefixMoved() throws {
        let placement = try #require(found("anrufen", "Ich rufe dich morgen an.", language: "de",
                                           dictionaryForms: ["rufe": ["rufen"]]))
        #expect(placement.sentenceForm == "rufe … an")
        #expect(try savedParts("anrufen", "Ich rufe dich morgen an.", language: "de", placement: placement) == ["rufe", "an"])
    }

    @Test func countsRepeatedUses() throws {
        let placement = try #require(found("take", "Take it or take nothing."))
        #expect(placement.count == 2)
        #expect(placement.occurrence == 0)
    }

    @Test func listsTheWordsPacksMayResolve() {
        #expect(VocabularySentenceForms.words(in: ["Don’t take it off!", "take off"]) == ["Don’t", "take", "it", "off"])
    }
}
