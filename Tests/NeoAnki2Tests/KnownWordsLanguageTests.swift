import NeoAnkiCore
import NeoAnkiFeatures
import Testing
@testable import NeoAnkiSharedUI

@MainActor
struct KnownWordsLanguageTests {
    @Test func languageCatalogListsSavedLanguagesBeforeGroupingAndStoresOnlyTheOpenedLanguage() async {
        let english = VocabularyStatus(term: .init(language: "en", expression: "word"), judgment: .known)
        let japanese = VocabularyStatus(term: .init(language: "ja", expression: "学生"), hasCards: true)
        let ignored = VocabularyStatus(term: .init(language: "fr", expression: "Paris"), judgment: .ignored)
        var catalog = KnownWordsView.WordCatalog(statuses: [english, japanese, ignored])

        #expect(Set(catalog.languages) == ["en", "ja"])
        #expect(catalog.language(preferred: "ja") == "ja")
        #expect(catalog.lists.isEmpty)

        let rows = await KnownWordsIndex().groups(for: [japanese], language: "ja", packRoot: nil)
        catalog.store(rows, for: "ja", needsLookup: true)
        #expect(catalog.lists["ja"]?.list?.counts == [.unfamiliar: 1])
        #expect(catalog.lists["en"] == nil)

        // An ignored headword can mask every other form once dictionary grouping finishes.
        catalog.store([], for: "ja")
        #expect(catalog.language(preferred: "ja") == "en")
    }

    @Test func languagesWithUnreviewedWordsStillHaveLists() async {
        let index = KnownWordsIndex()
        let known = VocabularyStatus(term: .init(language: "en-GB", expression: "colour"), judgment: .known)
        let learning = VocabularyStatus(term: .init(language: "es", expression: "laguna"), hasCards: true, hasReviewedCards: true)
        let unfamiliar = VocabularyStatus(term: .init(language: "es", expression: "bosque"), judgment: .unfamiliar)
        let ignored = VocabularyStatus(term: .init(language: "fr", expression: "Paris"), judgment: .ignored)

        let knownRows = await index.groups(for: [known], language: known.term.language, packRoot: nil)
        let knownList = KnownWordsView.WordList(statuses: [known], rows: knownRows)
        #expect(knownList?.counts == [.known: 1])

        let spanish = [learning, unfamiliar]
        let spanishRows = await index.groups(for: spanish, language: "es", packRoot: nil)
        let spanishList = KnownWordsView.WordList(statuses: spanish, rows: spanishRows)
        #expect(spanishList?.counts == [.learning: 1, .unfamiliar: 1])
        #expect(spanishList?.statuses == spanish)

        let unreviewed = VocabularyStatus(term: .init(language: "ja", expression: "学生"), hasCards: true)
        let japaneseRows = await index.groups(for: [unreviewed], language: "ja", packRoot: nil)
        #expect(KnownWordsView.WordList(statuses: [unreviewed], rows: japaneseRows)?.counts == [.unfamiliar: 1])

        let ignoredRows = await index.groups(for: [ignored], language: "fr", packRoot: nil)
        #expect(KnownWordsView.WordList(statuses: [ignored], rows: ignoredRows) == nil)
        #expect(KnownWordsView.WordList(statuses: [], rows: []) == nil)
    }

    @Test func composerRecognizesAPhraseThatIsItsWholeSentence() throws {
        func preview(_ expression: String, _ sentence: String, language: String = "en") throws -> VocabularySetPreview {
            try VocabularySet.preview(.init(term: .init(language: language, expression: expression), meaning: "—",
                                            meaningLanguage: "en", sentence: sentence))
        }
        #expect(VocabularyComposerView.isWholeSentence(try preview("ごちそうさまでした", "ごちそうさまでした。", language: "ja")))
        #expect(VocabularyComposerView.isWholeSentence(try preview("thank you", "“Thank you!”")))
        #expect(!VocabularyComposerView.isWholeSentence(try preview("thank you", "Thank you, Anna.")))
    }
}
