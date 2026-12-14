import Foundation
@testable import NeoAnkiReading
import NeoAnkiVocabularyKit
import Testing

@Test func readingExamplesCarryTheirTranslationIntoTheMeaningLanguage() throws {
    let entry = LexicalEntry(
        id: "mori", language: "ja",
        canonicalForm: LexicalForm(text: LocalizedText("森", language: "ja")),
        senses: [LexicalSense(
            id: "forest",
            definitions: [Definition(text: LocalizedText("forest", language: "en"))],
            examples: [
                UsageExample(text: LocalizedText("野獣は森に住んでいる。", language: "ja"), target: ExampleTarget(exactText: "森"),
                             translations: [LocalizedText("Un bosque.", language: "es"),
                                            LocalizedText("Wild beasts live in the forest.", language: "en-GB")]),
                UsageExample(text: LocalizedText("森へ行く。", language: "ja"), target: ExampleTarget(exactText: "森"),
                             translations: [LocalizedText(" To the woods. ")]),
                UsageExample(text: LocalizedText("森の中。", language: "ja"), target: ExampleTarget(exactText: "森"),
                             translations: [LocalizedText("Dans la forêt.", language: "fr")]),
            ]
        )]
    )
    let meaning = try #require(ReadingMeanings.definitions([entry], language: "ja", meaningLanguage: "en").first)
    // The meaning-language translation, else the only one without a language; never another language.
    #expect(meaning.examples.map(\.translation) == ["Wild beasts live in the forest.", "To the woods.", nil])
    let encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(meaning.examples[2])) as? [String: Any])
    #expect(encoded["translation"] == nil)
}
