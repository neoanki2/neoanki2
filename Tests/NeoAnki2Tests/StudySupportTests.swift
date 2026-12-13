import Foundation
import NeoAnkiCore
import Testing

@testable import NeoAnki2

private let promptFieldID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
private let answerFieldID = UUID(uuidString: "10000000-0000-0000-0000-000000000002")!
private let recallSkill = Skill(input: .text, output: .freeResponse, operation: .recall)

private func supportCard(
    interaction: Interaction,
    prompt: ContentValue = .text("Capital of France"),
    answer: ContentValue = .text("Paris"),
    extraValues: [ContentValue] = [.text("Lyon"), .text("Berlin")]
) -> DueCard {
    let extraFields = extraValues.enumerated().map { index, value in
        FieldValue(
            fieldID: UUID(uuidString: "20000000-0000-0000-0000-\(String(format: "%012d", index + 1))")!,
            value: value
        )
    }
    let item = Item(
        id: UUID(uuidString: "30000000-0000-0000-0000-000000000001")!,
        itemTypeID: UUID(uuidString: "40000000-0000-0000-0000-000000000001")!,
        fields: [
            FieldValue(fieldID: promptFieldID, value: prompt),
            FieldValue(fieldID: answerFieldID, value: answer),
        ] + extraFields
    )
    let template = Template(
        id: UUID(uuidString: "50000000-0000-0000-0000-000000000001")!,
        name: "Test",
        prompt: Side(slots: [Slot(source: .field(promptFieldID))]),
        answer: Side(slots: [Slot(source: .field(answerFieldID))]),
        interaction: interaction,
        skill: recallSkill
    )
    let type = ItemType(id: item.itemTypeID, name: "Test", fields: [], templates: [template])
    return DueCard(
        card: Card(itemID: item.id, templateID: template.id, skill: recallSkill),
        item: item,
        itemType: type,
        template: template
    )
}

@Test func typedAnswersNormalizeCaseWhitespaceAndDiacritics() {
    let card = supportCard(interaction: .type, answer: .text("  Café au lait "))

    #expect(StudyResponseEvaluator.evaluate("cafe   AU LAIT", for: card) == .correct)
    #expect(StudyResponseEvaluator.evaluate("tea", for: card) == .incorrect)
}

@Test func explicitZeroArticleIsAUsableTypedAnswer() {
    let card = supportCard(interaction: .type, answer: .text("0"))

    #expect(StudyResponseEvaluator.evaluate("0", for: card) == .correct)
    #expect(StudyResponseEvaluator.evaluate("", for: card) == .incorrect)
    #expect(StudyResponseEvaluator.evaluate("the", for: card) == .incorrect)
}

@Test func typedPossessivesDoNotIgnoreInternalApostrophes() {
    let card = supportCard(interaction: .type, answer: .text("its"))

    #expect(StudyResponseEvaluator.evaluate("ITS", for: card) == .correct)
    #expect(StudyResponseEvaluator.evaluate("it's", for: card) == .incorrect)
}

@Test func typedVariantsAreAcceptedWithoutTreatingExplanationsAsAnswers() {
    let explanation = "Both forms are standard in this construction."
    var card = supportCard(
        interaction: .type,
        answer: .text("0"),
        extraValues: [.text("the"), .text(explanation)]
    )
    let alternative = card.item.fields[2].fieldID
    let supporting = card.item.fields[3].fieldID
    card.template.components = [
        TemplateComponent(region: .primary, purpose: .question, source: .field(promptFieldID)),
        TemplateComponent(region: .secondary, purpose: .expectedAnswer, source: .field(answerFieldID),
                          presentation: Presentation(reveal: .hiddenUntilAnswer)),
        TemplateComponent(region: .secondary, purpose: .expectedAnswer, source: .field(alternative),
                          presentation: Presentation(reveal: .hiddenUntilAnswer)),
        TemplateComponent(region: .supporting, purpose: .supporting, source: .field(supporting),
                          presentation: Presentation(reveal: .hiddenUntilAnswer)),
    ]

    #expect(StudyResponseEvaluator.evaluate("0", for: card) == .correct)
    #expect(StudyResponseEvaluator.evaluate("the", for: card) == .correct)
    #expect(StudyResponseEvaluator.evaluate(explanation, for: card) == .incorrect)
}

@Test func choicesAreDeterministicAndIncludeCorrectAnswer() {
    let card = supportCard(interaction: .choose)

    let first = StudyResponseEvaluator.choiceOptions(for: card)
    let second = StudyResponseEvaluator.choiceOptions(for: card)

    #expect(first == second)
    #expect(first.contains("Paris"))
    #expect(Set(first).count == first.count)
}

@Test func choicesRecoverWhenOnlyAnswerContentExists() {
    let card = supportCard(
        interaction: .choose,
        prompt: .empty,
        answer: .text("Paris"),
        extraValues: []
    )

    let options = StudyResponseEvaluator.choiceOptions(for: card)

    #expect(options.count == 2)
    #expect(options.contains("Paris"))
}

@Test func arrangementIsDeterministicAndCompletable() {
    let card = supportCard(interaction: .arrange, answer: .text("one two three"))

    let arrangement = StudyResponseEvaluator.arrangement(for: card)

    #expect(arrangement?.expected == ["one", "two", "three"])
    #expect(arrangement?.initial != arrangement?.expected)
    #expect(StudyResponseEvaluator.isCorrectArrangement(["one", "two", "three"], for: card) == .correct)
}

@Test func malformedAndMissingAnswersDegradeToSelfGrade() {
    let emptyCard = supportCard(interaction: .type, answer: .empty)
    let singleUnit = supportCard(interaction: .arrange, answer: .text("🧠"))

    #expect(StudyResponseEvaluator.evaluate("anything", for: emptyCard) == .unavailable)
    #expect(StudyResponseEvaluator.choiceOptions(for: emptyCard).isEmpty)
    #expect(StudyResponseEvaluator.arrangement(for: singleUnit) == nil)
}

@Test func referenceAudioDetectionDoesNotInventAudioForTextAnswers() {
    let textCard = supportCard(interaction: .record, answer: .text("кача́лка", lang: "uk"))
    let audioReference = MediaRef(
        kind: .audio,
        assetHash: String(repeating: "a", count: 64),
        fileExtension: "m4a",
        altText: "Ukrainian pronunciation"
    )
    let audioCard = supportCard(interaction: .record, answer: .media(audioReference))

    #expect(StudyResponseEvaluator.hasReferenceAudio(for: textCard) == false)
    #expect(StudyResponseEvaluator.hasReferenceAudio(for: audioCard))
}
