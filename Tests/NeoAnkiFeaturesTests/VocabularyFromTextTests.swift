import NeoAnkiCore
@testable import NeoAnkiFeatures
import Testing

private let englishSpanish = LanguagePair(learningLanguage: "en", meaningLanguage: "es")

private func dictionaryMeaning(_ lemma: String, _ text: String,
                               examples: [VocabularyExampleLookup.Example] = []) -> VocabularyExampleLookup.Meaning {
    .init(id: text, lemma: lemma, headword: lemma, text: text, language: "es", forms: [], examples: examples)
}

@Test func vocabularyFromTextUsesKnownWordsAndKeepsTheMinedPhrase() async throws {
    let snapshot = VocabularySnapshot(language: "en", statuses: [
        .init(term: .init(language: "en", expression: "captain"), judgment: .known),
        .init(term: .init(language: "en", expression: "Ferryville"), judgment: .ignored),
        .init(term: .init(language: "en", expression: "squall"), hasCards: true),
    ])
    let forms = ["called": ["call"], "call off": ["call off"], "captains": ["captain"], "squall": ["squall"]]
    let result = try await VocabularyFromText.analyze(
        text: "Ferryville captains called off\nthe crossing. A squall came.",
        title: "The Last Ferry", pair: englishSpanish, snapshot: snapshot,
        forms: { keys in forms.filter { keys.contains($0.key) } },
        meanings: { word in
            switch word {
            case "call off": [dictionaryMeaning(word, "cancelar")]
            case "squall": [dictionaryMeaning(word, "ráfaga")]
            default: []
            }
        })
    #expect(!result.candidates.contains { ["captain", "captains", "ferryville"].contains($0.id) })
    let phrase = try #require(result.candidates.first { $0.id == "call off" })
    #expect(phrase.term.expression == "call off")
    #expect(phrase.sentence == "Ferryville captains called off\nthe crossing.")
    #expect(phrase.exactForm == "called off")
    #expect(phrase.source?.title == "The Last Ferry")
    #expect(phrase.source?.excerpt == phrase.sentence)
    #expect(result.defaultSelectedIDs == [phrase.id])
    let squall = try #require(result.candidates.first { $0.id == "squall" })
    #expect(squall.hasExistingCards)
    #expect(!result.defaultSelectedIDs.contains(squall.id))
    let primary = try phrase.primary(meaning: phrase.defaultMeaning, addCloze: true)
    let preview = try VocabularySet.preview(primary.draft, cloze: primary.cloze)
    #expect(primary.cardCount == 2)
    #expect(!preview.cloze.contains("called off"))
}

@Test func vocabularyFromTextDefaultsToTheTopSenseAndKeepsAlternativesWithTheirExamples() async throws {
    let machinery = VocabularyExampleLookup.Example(id: 1, sentence: "A crane lifted the beam.", form: "crane", citation: "Example source")
    let bird = VocabularyExampleLookup.Example(id: 1, sentence: "A crane left the marsh.", form: "crane", citation: nil,
                                               translation: "Una grulla salió del pantano.")
    let result = try await VocabularyFromText.analyze(
        text: "A crane flew over the marsh as a crane lifted a beam nearby.", title: "", pair: englishSpanish,
        snapshot: VocabularySnapshot(language: "en", statuses: []),
        forms: { _ in ["crane": ["crane"]] },
        meanings: { word in
            word == "crane" ? [dictionaryMeaning(word, "grúa", examples: [machinery]),
                               dictionaryMeaning(word, "grulla", examples: [bird])] : []
        })
    let crane = try #require(result.candidates.first { $0.id == "crane" })
    #expect(crane.meaningText(for: crane.defaultMeaning) == "grúa")
    #expect(crane.term.sense == "grúa")
    #expect(result.defaultSelectedIDs == ["crane"])
    #expect(crane.sentence == "A crane flew over the marsh as a crane lifted a beam nearby.")
    #expect(crane.dictionaryMeanings.map(\.text) == ["grúa", "grulla"])
    let additional = try crane.additional(exampleID: machinery.id, meaning: crane.defaultMeaning, addCloze: false)
    #expect(additional.cardCount == 1)
    #expect(additional.draft.source == "Example source")
    #expect(additional.itemSource == nil)
    let birdMeaning = VocabularyFromText.MeaningSelection.dictionary("grulla")
    let corrected = try crane.primary(meaning: birdMeaning, addCloze: false)
    #expect(corrected.draft.meaning == "grulla")
    #expect(corrected.draft.term.sense == "grulla")
    #expect(corrected.draft.sentence == crane.sentence)
    #expect(corrected.itemSource == crane.source)
    let birdExample = try crane.additional(exampleID: bird.id, meaning: birdMeaning, addCloze: false)
    #expect(birdExample.draft.sentence == bird.sentence)
    #expect(birdExample.draft.term == corrected.draft.term)
    #expect(crane.dictionaryMeaning(for: birdMeaning)?.examples.first?.translation == bird.translation)
    let edited = try crane.primary(meaning: .custom("ave zancuda"), addCloze: false)
    #expect(edited.draft.term.sense == "ave zancuda")
    #expect(throws: VocabularyFromText.Failure.exampleMeaningChanged) {
        try crane.additional(exampleID: bird.id, meaning: .custom("ave zancuda"), addCloze: false)
    }
}

@Test func vocabularyFromTextPreselectsAllNewSuggestionsWithMeanings() async throws {
    let newWords: Set<String> = [
        "abbey", "basin", "chimney", "deer", "elm", "fountain", "garden",
        "harbor", "island", "jetty", "kettle", "lantern", "near",
    ]
    let dictionaryWords = newWords.union(["squall", "the"])
    let passage = (newWords.sorted() + ["squall", "unlisted", "the"]).joined(separator: ", ") + "."
    let result = try await VocabularyFromText.analyze(
        text: passage, title: "", pair: englishSpanish,
        snapshot: VocabularySnapshot(language: "en", statuses: [
            .init(term: .init(language: "en", expression: "squall"), hasCards: true),
        ]),
        forms: { _ in [:] },
        meanings: { word in dictionaryWords.contains(word) ? [dictionaryMeaning(word, "definición")] : [] })

    #expect(result.defaultSelectedIDs == newWords)
    #expect(result.candidates.contains { $0.id == "squall" && $0.hasExistingCards })
    #expect(result.candidates.contains { $0.id == "unlisted" && $0.dictionaryMeanings.isEmpty })
}

@Test func vocabularyFromTextKeepsRecognitionWhenItsClozeWouldGiveAwayTheAnswer() async throws {
    let result = try await VocabularyFromText.analyze(
        text: """
        1
        00:00:01,000 --> 00:00:02,000
        A squall came,

        2
        00:00:02,001 --> 00:00:03,000
        then another squall.
        """, title: "", pair: englishSpanish, snapshot: VocabularySnapshot(language: "en", statuses: []),
        forms: { _ in ["squall": ["squall"]] },
        meanings: { word in word == "squall" ? [dictionaryMeaning(word, "ráfaga"), dictionaryMeaning(word, "chubasco")] : [] })
    let squall = try #require(result.candidates.first { $0.id == "squall" })
    #expect(squall.meaningText(for: squall.defaultMeaning) == "ráfaga")
    #expect(squall.sentence == "A squall came, then another squall.")
    #expect(!squall.isSourceExcerpt)
    let draft = try squall.primary(meaning: squall.defaultMeaning, addCloze: true)
    #expect(draft.cardCount == 1)
    if case .textQuote = squall.source?.locator {} else { Issue.record("Expected a text quote without a timestamp") }
}

@Test func vocabularyFromTextMinesAWordWindowFromLongUnpunctuatedSubtitles() async throws {
    let cue = "Clouds and mist drift slowly before lanterns glow beside the silent harbor"
    let time = { (seconds: Int) in
        let minute = seconds / 60
        let second = seconds % 60
        return "00:0\(minute):\(second < 10 ? "0" : "")\(second),000"
    }
    let subtitles = (0..<90).map { index in
        "\(index + 1)\n\(time(index)) --> \(time(index + 1))\n\(cue)"
    }.joined(separator: "\n\n")
    let result = try await VocabularyFromText.analyze(
        text: subtitles, title: "Harbor", pair: englishSpanish, snapshot: .init(language: "en", statuses: []),
        forms: { _ in ["lanterns": ["lantern"]] },
        meanings: { word in word == "lantern" ? [dictionaryMeaning(word, "farol")] : [] })
    let lantern = try #require(result.candidates.first { $0.id == "lantern" })
    #expect(lantern.isSourceExcerpt)
    #expect(lantern.sentence == "mist drift slowly before lanterns glow beside the silent")
    #expect(lantern.exactForm == "lanterns")
    #expect(lantern.source?.excerpt == lantern.sentence)
    if case .textQuote = lantern.source?.locator {} else { Issue.record("Expected a text quote without a timestamp") }
    let card = try lantern.primary(meaning: lantern.defaultMeaning, addCloze: true)
    #expect(card.cardCount == 2)
    #expect(card.draft.sentence == lantern.sentence)
}

@Test func vocabularyFromTextSubtitleWindowsDoNotCrossPausesOrSpeakerChanges() async throws {
    let result = try await VocabularyFromText.analyze(
        text: """
        WEBVTT

        00:00:00.000 --> 00:00:01.000
        Mind the step

        00:01:00.000 --> 00:01:01.000
        Our expedition begins here

        00:01:01.001 --> 00:01:02.000
        >> I see a lighthouse
        """, title: "", pair: englishSpanish, snapshot: .init(language: "en", statuses: []),
        forms: { _ in [:] }, meanings: { _ in [] })
    #expect(result.candidates.first { $0.id == "step" }?.sentence == "Mind the step")
    #expect(result.candidates.first { $0.id == "expedition" }?.sentence == "Our expedition begins here")
    #expect(result.candidates.first { $0.id == "lighthouse" }?.sentence == "I see a lighthouse")
}

@Test func vocabularyFromTextRejectsEmptyOversizedAndMalformedInput() {
    #expect(throws: VocabularyFromText.Failure.noText) { try VocabularyFromText.dialogue(in: " \n ", language: "en") }
    let tooLarge = String(repeating: "a", count: VocabularyFromText.maximumSourceBytes + 1)
    #expect(throws: VocabularyFromText.Failure.sourceTooLarge) { try VocabularyFromText.dialogue(in: tooLarge, language: "en") }
    #expect(throws: VocabularyFromText.Failure.invalidSubtitles) {
        try VocabularyFromText.dialogue(in: "WEBVTT\n\n00:00:01.000 --> 00:00:.\nA squall came.", language: "en")
    }
}

@Test func vocabularyFromTextSkipsNamesAndIncompleteEnglishPhrases() async throws {
    let passage = """
        “Boh! Madam Mope!” cried the voice of John Reed; then he paused.
        “Jane, I don’t like cavillers or questioners.”
        “She is in the window-seat, to be sure, Jack.”
        John had not much affection for his mother and sisters.
        They looked out over the Atlantic surge.
        Do you want to go to the drawing room and see what’s on the shelf?
        A reed rose above the marsh.
        Turkey is commonly served in November.
        He had a Napoleon complex.
        """
    let dictionary = ["john", "reed", "jane", "jack", "atlantic", "to the", "on the", "do you", "drawing room",
                      "turkey", "napoleon complex"]
    let forms = Dictionary(uniqueKeysWithValues: dictionary.map { ($0, [$0]) })
    let result = try await VocabularyFromText.analyze(
        text: passage, title: "", pair: englishSpanish, snapshot: VocabularySnapshot(language: "en", statuses: [
            .init(term: .init(language: "en", expression: "napoleon complex"), hasCards: true)
        ]),
        forms: { keys in forms.filter { keys.contains($0.key) } },
        meanings: { word in dictionary.contains(word) ? [dictionaryMeaning(word, "definición")] : [] })

    #expect(result.defaultSelectedIDs == ["reed", "turkey"])
    #expect(result.candidates.contains { $0.id == "napoleon complex" && $0.hasExistingCards })
    let reed = try #require(result.candidates.first { $0.id == "reed" })
    #expect(reed.exactForm == "reed")
    #expect(reed.sentence == "A reed rose above the marsh.")
    let excluded: Set<String> = ["john", "jane", "jack", "atlantic", "to the", "on the", "do you", "drawing room"]
    #expect(result.candidates.allSatisfy { !excluded.contains($0.id) })
}

@Test func vocabularyFromTextRecognizesRepeatedNamesAndTitlesAcrossSentences() async throws {
    let passage = """
        Miss Abbot had visited Dr. Haversham. The nurse spoke to Bessie Miller.
        “What a dreadful noise!” exclaimed Abbot. Bessie now returned.
        I glanced at Haversham’s notes. Mrs. Rose smiled, and they helped Rose climb up.
        A rose bloomed. The abbot presided. I was unhappy inside Gateshead Hall.
        I found a candle in the hall. Turkey was served at dinner.
        """
    let words: Set<String> = ["abbot", "bessie", "haversham", "haversham’s", "rose", "gateshead", "hall", "miss", "mrs", "dr", "turkey"]
    let result = try await VocabularyFromText.analyze(
        text: passage, title: "", pair: englishSpanish, snapshot: VocabularySnapshot(language: "en", statuses: []),
        forms: { keys in Dictionary(uniqueKeysWithValues: words.intersection(keys).map { ($0, [$0]) }) },
        meanings: { word in words.contains(word) ? [dictionaryMeaning(word, "definición")] : [] })

    #expect(result.defaultSelectedIDs == ["abbot", "rose", "hall", "turkey"])
    let abbot = try #require(result.candidates.first { $0.id == "abbot" })
    let rose = try #require(result.candidates.first { $0.id == "rose" })
    let hall = try #require(result.candidates.first { $0.id == "hall" })
    #expect(abbot.sentence == "The abbot presided.")
    #expect(rose.sentence == "A rose bloomed.")
    #expect(hall.sentence == "I found a candle in the hall.")
    let names: Set<String> = ["bessie", "haversham", "haversham's", "haversham’s", "gateshead", "miss", "mrs", "dr"]
    #expect(result.candidates.allSatisfy { !names.contains($0.id) })
}

@Test func vocabularyFromTextKeepsDialogueWithItsAttribution() async throws {
    let sentence = "“Boh! Madam Mope!” cried the voice of John Reed; then he paused."
    let result = try await VocabularyFromText.analyze(
        text: "The room fell quiet. \(sentence) Then he left.", title: "", pair: englishSpanish,
        snapshot: VocabularySnapshot(language: "en", statuses: []),
        forms: { _ in ["cried": ["cry"]] },
        meanings: { word in word == "cry" ? [dictionaryMeaning(word, "exclamar")] : [] })
    let cry = try #require(result.candidates.first { $0.id == "cry" })
    #expect(cry.sentence == sentence)
    if case .textQuote(let prefix, let exact, let suffix) = cry.source?.locator {
        #expect(prefix.contains("The room fell quiet."))
        #expect(exact == sentence)
        #expect(suffix.contains("Then he left."))
    } else {
        Issue.record("Expected a text quote")
    }
}

@Test func vocabularyFromTextKeepsComponentWordsOfGenericEnglishPhrases() async throws {
    let passage = """
        I came home with nipped fingers and toes. I will bring with me a blanket.
        She sat in the window-seat and rested her fingers on the window seat.
        She was cross-legged, with a blanket on the shelf.
        """
    let forms = [
        "fingers and toes": ["fingers and toes"], "bring with": ["bring with"], "on the shelf": ["on the shelf"],
        "window-seat": ["window seat"], "window seat": ["window seat"], "fingers": ["finger"], "toes": ["toe"],
        "window": ["window"], "seat": ["seat"], "shelf": ["shelf"], "cross-legged": ["cross-legged"]
    ]
    let result = try await VocabularyFromText.analyze(
        text: passage, title: "", pair: englishSpanish, snapshot: VocabularySnapshot(language: "en", statuses: []),
        forms: { keys in forms.filter { keys.contains($0.key) } },
        meanings: { word in
            switch word {
            case "finger": [dictionaryMeaning(word, "dedo de la mano")]
            case "toe": [dictionaryMeaning(word, "dedo del pie")]
            case "window": [dictionaryMeaning(word, "ventana")]
            case "seat": [dictionaryMeaning(word, "asiento")]
            case "shelf": [dictionaryMeaning(word, "estante")]
            case "cross-legged": [dictionaryMeaning(word, "con las piernas cruzadas")]
            default: []
            }
        })
    let phrases: Set<String> = ["fingers and toes", "bring with", "on the shelf", "window seat", "window-seat"]
    #expect(result.candidates.allSatisfy { !phrases.contains($0.id) })
    #expect(result.defaultSelectedIDs == ["finger", "toe", "window", "seat", "shelf", "cross-legged"])
    let seat = try #require(result.candidates.first { $0.id == "seat" })
    #expect(seat.exactForm == "seat")
    #expect(seat.sentence.contains("window-seat"))
}
