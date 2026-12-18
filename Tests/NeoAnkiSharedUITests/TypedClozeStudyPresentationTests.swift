import Foundation
import NeoAnkiCore
import SwiftUI
import Testing
@testable import NeoAnkiSharedUI

@Test func typedClozeKeepsTaskInstructionAndAccentsOnlyTheGeneratedCue() throws {
    let instructionID = UUID(), questionID = UUID(), answerID = UUID()
    let template = Template(name: "Grammar typed cloze", layout: .focus, components: [
        .init(region: .label, purpose: .supporting, source: .field(instructionID)),
        .init(region: .primary, purpose: .question, source: .field(questionID)),
        .init(region: .secondary, purpose: .expectedAnswer, source: .field(answerID),
              presentation: .init(reveal: .hiddenUntilAnswer)),
    ], interaction: .type, skill: .init(input: .text, output: .freeResponse, operation: .recall))
    let instruction: ContentValue = .rich([Span("Use the present continuous.", styles: [.bold], textSize: .small)])
    let prefix = "[13] 👩🏽‍💻 "
    let answer = "The weather’s changing"
    let blank = ClozeSpan(group: 1, start: prefix.count, length: answer.count, hint: "the weather / change")
    let item = Item(itemTypeID: UUID(), fields: [
        .init(fieldID: instructionID, value: instruction),
        .init(fieldID: questionID, value: .cloze(prefix + answer + ". Look at those clouds.", blanks: [blank])),
        .init(fieldID: answerID, value: .text(answer)),
    ], tags: [])
    let components = TypedClozeStudyPresentation.components(for: template, item: item, clozeGroup: 1, isAnswerRevealed: false)
    let heading = try #require(components.first(where: { $0.region == .label }))
    #expect(heading.value == .rich([Span("Use the present continuous.")]))
    #expect(item.value(for: instructionID) == instruction)
    let visible = CardWireframeDescriptor.descriptor(for: template.layout)
        .renderedComponents(from: components, answerRevealed: false)
    #expect(visible.map(\.hole) == [.instruction, .question])

    guard let question = visible.last?.component.value, case let .cloze(text, blanks) = question else {
        Issue.record("Expected a cloze question")
        return
    }
    let prompt = TypedClozeStudyPresentation.clozePrompt(from: text, blanks: blanks, group: 1)
    #expect(String(prompt.characters) == prefix + "[the weather / change]. Look at those clouds.")
    let accented = prompt.runs.filter { $0.foregroundColor == Color.accentColor }
    #expect(accented.map { String(prompt[$0.range].characters) } == ["[the weather / change]"])
    #expect(ClozeValidation.displayText(from: text, blanks: blanks, revealed: true, group: 1) == text)
}

@Test func correctionPromptUsesSquareBracketsWithoutChangingItsAnswer() throws {
    let exercise = StudyExercise(
        mode: .target, parts: ["The bicycle has lost ", " bell."],
        targets: [.init(original: "it’s")], answers: [["its"]]
    )
    let prompt = try #require(TypedClozeStudyPresentation.structuredPrompt(exercise))
    #expect(String(prompt.characters) == "The bicycle has lost [it’s] bell.")
    #expect(exercise.accepts(["its"]))
    #expect(!exercise.accepts(["it’s"]))
}

@Test func structuredArticlePromptKeepsTheEmptyAnswer() throws {
    var omitted = StudyExercise(
        mode: .target, parts: ["Children start ", " school at age five."],
        targets: [.init(allowsOmission: true)], answers: [[""]]
    )
    #expect(TypedClozeStudyPresentation.structuredPrompt(omitted) == nil)
    #expect(omitted.usesBlankSubmissionForOmission)
    #expect(omitted.accepts([""]))
    omitted.targets[0].hint = "article"
    let articlePrompt = try #require(TypedClozeStudyPresentation.structuredPrompt(omitted))
    #expect(String(articlePrompt.characters) == "Children start [article] school at age five.")
    #expect(omitted.accepts([""]))
    #expect(!omitted.accepts(["article"]))
}

@Test(arguments: [
    "fragments of inferior material discarded after use",
    String(repeating: "fragments of inferior material discarded after use. ", count: 8) + "Worthless scraps",
])
func vocabularyPresentationUsesMeaningForBlanksWithoutAnAuthoredCue(meaning: String) throws {
    let sentence = "The antique watch parts were little more than dross, worthless scraps from a forgotten era."
    let item = try VocabularySet.makeItem(.init(
        term: .init(language: "en", expression: "dross"), meaning: meaning, meaningLanguage: "en",
        sentence: sentence
    ), id: UUID())
    let type = VocabularySet.itemType
    let template = try #require(type.templates.first(where: { $0.id == VocabularySet.productionID }))
    let card = try #require(CardGenerator.cards(for: item, type: type).first(where: { $0.templateID == template.id }))
    let bound = try #require(CardGenerator.boundItem(item, type: type, selections: card.rowSelections))
    let source = VocabularySet.studyComponents(for: template, from: bound, clozeGroup: card.clozeGroup)
    let front = TypedClozeStudyPresentation.components(
        for: template, item: bound, clozeGroup: card.clozeGroup, isAnswerRevealed: false
    )
    #expect(front.first?.value == .rich([Span("Recall the missing word.")]))
    #expect(!front.contains { $0.value == .text(meaning, lang: "en") })
    let question = try #require(front.first(where: { $0.purpose == .question }))
    guard case let .cloze(text, blanks) = question.value else {
        Issue.record("Expected a vocabulary cloze question")
        return
    }
    #expect(blanks.first?.hint == meaning)
    #expect(ClozeValidation.displayText(from: text, blanks: blanks, revealed: false, group: card.clozeGroup)
        == sentence.replacingOccurrences(of: "dross", with: "[\(meaning)]"))
    let reveal = TypedClozeStudyPresentation.components(
        for: template, item: bound, clozeGroup: card.clozeGroup, isAnswerRevealed: true
    )
    #expect(Array(reveal.dropFirst()) == source)
    let mismatch = VocabularySet.applyingStudyMeaningHint(to: source, template: template, clozeGroup: 99)
    #expect(mismatch == source)

    let questionIndex = try #require(source.firstIndex(where: { $0.purpose == .question }))
    var authored = source
    authored[questionIndex].value = .cloze(text, blanks: blanks.map { blank in
        var blank = blank
        blank.hint = "scraps"
        return blank
    })
    let authoredPrompt = VocabularySet.applyingStudyMeaningHint(to: authored, template: template, clozeGroup: card.clozeGroup)
    #expect(authoredPrompt == authored.filter { $0.value != .text(meaning, lang: "en") })

    var multiple = source
    multiple[questionIndex].value = .cloze(text, blanks: [
        .init(group: 1, start: 0, length: 3, hint: "determiner"),
        .init(group: 1, start: blanks[0].start, length: blanks[0].length),
    ])
    let multiPrompt = VocabularySet.applyingStudyMeaningHint(to: multiple, template: template, clozeGroup: card.clozeGroup)
    let multiQuestion = try #require(multiPrompt.first { $0.purpose == .question })
    guard case let .cloze(_, multiBlanks) = multiQuestion.value else {
        Issue.record("Expected a vocabulary cloze question")
        return
    }
    #expect(multiBlanks.map(\.hint) == ["determiner", meaning])
}
