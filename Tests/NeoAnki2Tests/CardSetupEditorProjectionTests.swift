import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI
import Testing

@testable import NeoAnkiSharedUI

@Test("Fit study area is an explicit template setting")
func fitStudyAreaSettingRoundTripsThroughTheEditorDraft() throws {
    let front = FieldDef(name: "Character", type: .text, isRequired: true)
    let back = FieldDef(name: "Keyword", type: .text, isRequired: true)
    let template = Template(
        name: "Character → keyword",
        layout: .focus,
        components: [
            TemplateComponent(region: .primary, purpose: .question, source: .field(front.id)),
            TemplateComponent(region: .secondary, purpose: .expectedAnswer, source: .field(back.id)),
        ],
        interaction: .reveal,
        skill: Skill(input: .image, output: .text, operation: .recall),
        fitStudyArea: true
    )
    let itemType = ItemType(name: "Kanji Academy", fields: [front, back], templates: [template])
    var draft = ItemTypeStudioDraft(itemType: itemType)
    let setupID = try #require(draft.cardSetups.first?.id)

    #expect(draft.cardSetups[0].fitStudyArea)
    #expect(try draft.cardSetups[0].template().fitStudyArea)
    #expect(CardSetupEditorReducer.apply(.setFitStudyArea(false), to: &draft, cardSetupID: setupID))
    let templateAfterToggle = try draft.cardSetups[0].template()
    #expect(!templateAfterToggle.fitStudyArea)
}

@Test("Card setup editor projection preserves order and separates noncanonical mappings")
func cardSetupEditorProjectionPreservesLegacyMappings() {
    let front = ItemTypeFieldDraft(name: "Front", type: .text)
    let back = ItemTypeFieldDraft(name: "Back", type: .text)
    let canonicalQuestion = CardSetupComponentDraft(
        source: .field(front.id),
        region: .primary,
        purpose: .question
    )
    let legacySupporting = CardSetupComponentDraft(
        source: .fixedText("Legacy hint"),
        region: .primary,
        purpose: .supporting
    )
    let answer = CardSetupComponentDraft(
        source: .field(back.id),
        region: .secondary,
        purpose: .expectedAnswer,
        reveal: .hiddenUntilAnswer
    )
    let setup = CardSetupDraft(
        name: "Legacy",
        layout: .focus,
        interaction: .reveal,
        learningRoute: Skill(input: .text, output: .text, operation: .recognize),
        components: [canonicalQuestion, legacySupporting, answer]
    )

    let projection = CardSetupEditorProjection(setup: setup, fields: [front, back])

    #expect(projection.resolvedComponents.map(\.id) == setup.components.map(\.id))
    #expect(projection.canonicalComponentIDs == [canonicalQuestion.id, answer.id])
    #expect(projection.additionalComponentIDs == [legacySupporting.id])
    #expect(projection.resolvedComponents.map { component in
        if case let .text(value, _) = component.value { return value }
        return ""
    } == ["Front", "Legacy hint", "Back"])
}

@Test("Editor preview concealment follows purpose even for an unusual region")
func cardSetupEditorProjectionConcealsNoncanonicalAnswer() {
    let field = ItemTypeFieldDraft(name: "Answer", type: .text)
    let unusualAnswer = CardSetupComponentDraft(
        source: .field(field.id),
        region: .media,
        purpose: .expectedAnswer,
        reveal: .hiddenUntilAnswer
    )
    let setup = CardSetupDraft(
        name: "Unusual",
        layout: .mediaAside,
        interaction: .reveal,
        learningRoute: Skill(input: .text, output: .text, operation: .recall),
        components: [unusualAnswer]
    )
    let projection = CardSetupEditorProjection(setup: setup, fields: [field])

    #expect(projection.additionalComponentIDs == [unusualAnswer.id])
    #expect(projection.descriptor.renderedComponents(
        from: projection.resolvedComponents,
        answerRevealed: false
    ).isEmpty)
    #expect(projection.descriptor.renderedComponents(
        from: projection.resolvedComponents,
        answerRevealed: true
    ).map(\.id) == [unusualAnswer.id])
}

@Test("New Studio drafts expose Front, Back, and a fillable Basic setup")
func newStudioDraftFeedsSharedEditor() throws {
    var draft = ItemTypeStudioDraft.new()
    draft.name = "Vocabulary"
    let setup = try #require(draft.cardSetups.first)
    let projection = CardSetupEditorProjection(setup: setup, fields: draft.fields)

    #expect(draft.fields.map(\.name) == ["Front", "Back"])
    #expect(setup.interaction == .reveal)
    #expect(projection.canonicalComponentIDs == Set(setup.components.map(\.id)))
    #expect(projection.descriptor.layout == setup.layout)
    #expect(try draft.candidateItemType().templates.first?.id == setup.id)
}

@Test("Authoring preview follows production reveal semantics for every purpose")
func cardSetupPreviewPresentationIsTruthful() {
    #expect(CardSetupEditorPreviewPolicy.rendering(
        purpose: .question,
        revealMode: .hiddenUntilAnswer,
        fieldType: .text,
        isAnswerRevealed: false
    ) == .concealed)
    #expect(CardSetupEditorPreviewPolicy.rendering(
        purpose: .supporting,
        revealMode: .blurred,
        fieldType: .image,
        isAnswerRevealed: false
    ) == .blurred)
    #expect(CardSetupEditorPreviewPolicy.rendering(
        purpose: .supporting,
        revealMode: .blurred,
        fieldType: .text,
        isAnswerRevealed: false
    ) == .concealed)
    #expect(CardSetupEditorPreviewPolicy.rendering(
        purpose: .question,
        revealMode: .hiddenUntilAnswer,
        fieldType: .cloze,
        isAnswerRevealed: false
    ) == .content)

    // Purpose-based answer concealment remains stronger than malformed legacy
    // presentation metadata.
    #expect(CardSetupEditorPreviewPolicy.rendering(
        purpose: .expectedAnswer,
        revealMode: .always,
        fieldType: .text,
        isAnswerRevealed: false
    ) == .concealed)
    #expect(CardSetupEditorPreviewPolicy.rendering(
        purpose: .expectedAnswer,
        revealMode: .hiddenUntilAnswer,
        fieldType: .text,
        isAnswerRevealed: true
    ) == .content)
}

@Test("Shared mobile visibility projection stays identical to Core study semantics")
func sharedStudyVisibilityParity() {
    let secret = "PRIVATE_ANSWER"
    let values: [ContentValue] = [
        .text(secret, lang: "en"),
        .rich([Span(secret)]),
        .number(42),
        .cloze(secret, blanks: [ClozeSpan(group: 1, start: 0, length: secret.count)]),
        .media(editorMediaRef(kind: .audio, altText: secret)),
        .media(editorMediaRef(kind: .image, altText: secret)),
        .media(editorMediaRef(kind: .gif, altText: secret)),
        .media(editorMediaRef(kind: .video, altText: secret)),
        .empty,
    ]

    for value in values {
        for reveal in RevealMode.allCases {
            for answerRevealed in [false, true] {
                let core = ContentVisibilityPolicy.decision(
                    for: value,
                    revealMode: reveal,
                    isAnswerRevealed: answerRevealed
                )
                let shared = SharedStudyContentVisibilityPolicy.decision(
                    for: value,
                    revealMode: reveal,
                    isAnswerRevealed: answerRevealed
                )
                #expect(shared.rendering == core.rendering)
                #expect(shared.shouldResolveMedia == core.shouldResolveMedia)
                if shared.rendering == .content {
                    #expect(shared.accessibilityLabel == nil)
                } else {
                    #expect(shared.accessibilityLabel?.contains(secret) == false)
                }
            }
        }
    }

    let cloze = values[3]
    #expect(SharedStudyContentVisibilityPolicy.decision(
        for: cloze,
        revealMode: .hiddenUntilAnswer,
        isAnswerRevealed: false
    ).rendering == .content)
    #expect(SharedStudyContentVisibilityPolicy.decision(
        for: values[5],
        revealMode: .blurred,
        isAnswerRevealed: false
    ).rendering == .blurredMedia)
    #expect(SharedStudyContentVisibilityPolicy.decision(
        for: values[4],
        revealMode: .blurred,
        isAnswerRevealed: false
    ).shouldResolveMedia == false)
}

@Test("Reveal controls offer only contextual values and repair legacy values explicitly")
func revealControlPolicyAndRepair() throws {
    #expect(CardSetupRevealControlPolicy.allowedModes(
        purpose: .expectedAnswer,
        fieldType: .text
    ) == [.hiddenUntilAnswer])
    #expect(CardSetupRevealControlPolicy.allowedModes(
        purpose: .expectedAnswer,
        fieldType: .image
    ) == [.hiddenUntilAnswer])
    #expect(CardSetupRevealControlPolicy.allowedModes(
        purpose: .expectedAnswer,
        fieldType: .gif
    ) == [.hiddenUntilAnswer])
    #expect(CardSetupRevealControlPolicy.allowedModes(
        purpose: .supporting,
        fieldType: .text
    ) == [.always, .hiddenUntilAnswer])
    #expect(CardSetupRevealControlPolicy.allowedModes(
        purpose: .supporting,
        fieldType: .gif
    ) == [.always, .hiddenUntilAnswer, .blurred])

    let answerField = ItemTypeFieldDraft(name: "Answer", type: .text)
    let legacyAnswer = CardSetupComponentDraft(
        source: .field(answerField.id),
        region: .secondary,
        purpose: .expectedAnswer,
        reveal: .always
    )
    let legacyBlurredText = CardSetupComponentDraft(
        source: .field(answerField.id),
        region: .supporting,
        purpose: .supporting,
        reveal: .blurred
    )
    let setup = CardSetupDraft(
        name: "Legacy",
        layout: .focus,
        interaction: .reveal,
        learningRoute: Skill(input: .text, output: .text, operation: .recall),
        components: [legacyAnswer, legacyBlurredText]
    )
    var draft = ItemTypeStudioDraft.new()
    draft.fields = [answerField]
    draft.cardSetups = [setup]

    // Merely loading or rejecting another invalid choice remains lossless.
    #expect(!CardSetupEditorReducer.apply(
        .setReveal(componentID: legacyAnswer.id, .always),
        to: &draft,
        cardSetupID: setup.id
    ))
    #expect(draft.cardSetups[0].components[0].reveal == .always)

    #expect(CardSetupEditorReducer.apply(
        .setReveal(componentID: legacyAnswer.id, .hiddenUntilAnswer),
        to: &draft,
        cardSetupID: setup.id
    ))
    #expect(draft.cardSetups[0].components[0].reveal == .hiddenUntilAnswer)

    #expect(!CardSetupEditorReducer.apply(
        .setReveal(componentID: legacyBlurredText.id, .blurred),
        to: &draft,
        cardSetupID: setup.id
    ))
    #expect(draft.cardSetups[0].components[1].reveal == .blurred)
    #expect(CardSetupEditorReducer.apply(
        .setReveal(componentID: legacyBlurredText.id, .always),
        to: &draft,
        cardSetupID: setup.id
    ))
    #expect(draft.cardSetups[0].components[1].reveal == .always)
}

@Test("Projection derives blurred preview compatibility from the selected field")
func projectionPreviewUsesFieldType() throws {
    let image = ItemTypeFieldDraft(name: "Image", type: .image)
    let component = CardSetupComponentDraft(
        source: .field(image.id),
        region: .media,
        purpose: .supporting,
        reveal: .blurred
    )
    let setup = CardSetupDraft(
        name: "Visual",
        layout: .mediaHero,
        interaction: .reveal,
        learningRoute: Skill(input: .image, output: .text, operation: .recognize),
        components: [component]
    )
    let projection = CardSetupEditorProjection(setup: setup, fields: [image])
    let resolved = try #require(projection.resolvedComponents.first)

    #expect(projection.previewRendering(for: resolved, isAnswerRevealed: false) == .blurred)
    #expect(projection.previewRendering(for: resolved, isAnswerRevealed: true) == .content)
}

@Test("Explicit source and reversible field-type changes repair playback and refresh recommendations")
func reducerNormalizesPlaybackOnExplicitChanges() throws {
    let audio = ItemTypeFieldDraft(name: "Audio", type: .audio)
    let text = ItemTypeFieldDraft(name: "Text", type: .text)
    let legacyText = ItemTypeFieldDraft(name: "Legacy Text", type: .text)
    let component = CardSetupComponentDraft(
        source: .field(audio.id),
        region: .primary,
        purpose: .question,
        mediaBehavior: .autoplay
    )
    let sourceChangeComponent = CardSetupComponentDraft(
        source: .field(audio.id),
        region: .supporting,
        purpose: .supporting,
        mediaBehavior: .loop
    )
    let answer = CardSetupComponentDraft(
        source: .field(text.id),
        region: .secondary,
        purpose: .expectedAnswer,
        reveal: .hiddenUntilAnswer
    )
    let setup = CardSetupDraft(
        name: "Audio",
        layout: .focus,
        interaction: .reveal,
        learningRoute: Skill(input: .audio, output: .text, operation: .recognize),
        components: [component, sourceChangeComponent, answer]
    )
    var draft = ItemTypeStudioDraft.new()
    draft.name = "Playback"
    draft.fields = [audio, text, legacyText]
    draft.cardSetups = [setup]
    let untouchedLegacyComponent = CardSetupComponentDraft(
        source: .field(legacyText.id),
        region: .supporting,
        purpose: .supporting,
        mediaBehavior: .autoplay
    )
    draft.cardSetups[0].components.append(untouchedLegacyComponent)

    #expect(CardSetupEditorReducer.apply(
        .changeSource(componentID: sourceChangeComponent.id, source: .field(text.id)),
        to: &draft,
        cardSetupID: setup.id
    ))
    #expect(draft.cardSetups[0].components[1].mediaBehavior == .default)

    let storedRoute = draft.cardSetups[0].learningRoute
    let changes = ItemTypeStudioDraftReducer.changeFieldType(
        fieldID: audio.id,
        to: .text,
        in: &draft
    )
    #expect(changes.fieldTypeChanges == [
        ItemTypeStudioFieldTypeChange(fieldID: audio.id, oldType: .audio, newType: .text),
    ])
    #expect(draft.cardSetups[0].components[0].mediaBehavior == .default)
    #expect(draft.cardSetups[0].components[3].mediaBehavior == .autoplay)
    #expect(draft.cardSetups[0].recommendation?.learningRoute.input == .text)
    #expect(draft.cardSetups[0].learningRoute == storedRoute)

    let reversedChanges = ItemTypeStudioDraftReducer.changeFieldType(
        fieldID: audio.id,
        to: .audio,
        in: &draft
    )
    #expect(reversedChanges.affectedCardSetupIDs == [setup.id])
    #expect(draft.cardSetups[0].components[0].mediaBehavior == .autoplay)
    #expect(draft.cardSetups[0].components[1].mediaBehavior == .default)
    #expect(draft.cardSetups[0].recommendation?.learningRoute.input == .audio)
    #expect(draft.cardSetups[0].learningRoute == storedRoute)
}

@Test("Untouched invalid legacy playback remains lossless until explicit repair")
func reducerPreservesUntouchedLegacyPlayback() {
    let text = ItemTypeFieldDraft(name: "Text", type: .text)
    let component = CardSetupComponentDraft(
        source: .field(text.id),
        region: .primary,
        purpose: .question,
        mediaBehavior: .autoplay
    )
    let setup = CardSetupDraft(
        name: "Legacy",
        layout: .focus,
        interaction: .reveal,
        learningRoute: Skill(input: .text, output: .text, operation: .recognize),
        components: [component]
    )
    var draft = ItemTypeStudioDraft.new()
    draft.name = "Legacy"
    draft.fields = [text]
    draft.cardSetups = [setup]

    #expect(draft.cardSetups[0].components[0].mediaBehavior == .autoplay)
    #expect(CardSetupEditorReducer.apply(
        .repairMediaBehavior(component.id),
        to: &draft,
        cardSetupID: setup.id
    ))
    #expect(draft.cardSetups[0].components[0].mediaBehavior == .default)
}

@Test("Explicit fixed-text editor actions revoke persisted literal preservation")
func reducerExplicitLiteralEditsBecomeIncomplete() throws {
    let persisted = TemplateComponent(
        region: .supporting,
        purpose: .supporting,
        source: .literal("  \n")
    )
    let component = CardSetupComponentDraft(component: persisted)
    let setup = CardSetupDraft(
        name: "Legacy literal",
        layout: .focus,
        interaction: .reveal,
        learningRoute: Skill(input: .text, output: .text, operation: .recognize),
        components: [component]
    )
    var draft = ItemTypeStudioDraft.new()
    draft.cardSetups = [setup]

    #expect(try draft.cardSetups[0].components[0].templateComponent().source == .literal("  \n"))
    #expect(CardSetupEditorReducer.apply(
        .editFixedText(componentID: component.id, value: "  \n"),
        to: &draft,
        cardSetupID: setup.id
    ))
    #expect(throws: ItemTypeStudioDraftError.self) {
        try draft.cardSetups[0].components[0].templateComponent()
    }

    var sourceDraft = ItemTypeStudioDraft.new()
    sourceDraft.cardSetups = [setup]
    #expect(CardSetupEditorReducer.apply(
        .changeSource(componentID: component.id, source: .fixedText(" \t")),
        to: &sourceDraft,
        cardSetupID: setup.id
    ))
    #expect(throws: ItemTypeStudioDraftError.self) {
        try sourceDraft.cardSetups[0].components[0].templateComponent()
    }
}

@Test("Shared editor reducer wires content lifecycle and canonical movement")
func reducerContentLifecycle() throws {
    var draft = ItemTypeStudioDraft.new()
    let setupID = try #require(draft.cardSetups.first?.id)

    #expect(CardSetupEditorReducer.apply(
        .addComponent(source: .fixedText("First"), hole: .context),
        to: &draft,
        cardSetupID: setupID
    ))
    let firstID = try #require(draft.cardSetups[0].components.last?.id)
    #expect(CardSetupEditorReducer.apply(
        .editFixedText(componentID: firstID, value: "Edited"),
        to: &draft,
        cardSetupID: setupID
    ))
    #expect(CardSetupEditorReducer.apply(
        .addComponent(source: .fixedText("Second"), hole: .context),
        to: &draft,
        cardSetupID: setupID
    ))
    let secondID = try #require(draft.cardSetups[0].components.last?.id)
    #expect(CardSetupEditorReducer.apply(
        .duplicateComponent(secondID),
        to: &draft,
        cardSetupID: setupID
    ))
    let duplicate = try #require(draft.cardSetups[0].components.last)
    #expect(duplicate.id != secondID)
    #expect(duplicate.source == .fixedText("Second"))
    #expect(duplicate.region == .supporting)
    #expect(duplicate.purpose == .supporting)
    #expect(duplicate.reveal == .always)
    #expect(CardSetupEditorReducer.apply(
        .removeComponent(duplicate.id),
        to: &draft,
        cardSetupID: setupID
    ))
    #expect(CardSetupEditorReducer.apply(
        .moveComponent(secondID, .earlier),
        to: &draft,
        cardSetupID: setupID
    ))
    let contextIDs = draft.cardSetups[0].components
        .filter { $0.region == .supporting && $0.purpose == .supporting }
        .map(\.id)
    #expect(contextIDs == [secondID, firstID])

    draft.cardSetups[0].components.append(CardSetupComponentDraft(
        source: .fixedText("Legacy"),
        region: .label,
        purpose: .question
    ))
    let legacyID = try #require(draft.cardSetups[0].components.last?.id)
    #expect(CardSetupEditorReducer.apply(
        .canonicalize(componentID: legacyID, hole: .answer),
        to: &draft,
        cardSetupID: setupID
    ))
    let canonicalized = try #require(draft.cardSetups[0].components.first { $0.id == legacyID })
    #expect(canonicalized.region == .secondary)
    #expect(canonicalized.purpose == .expectedAnswer)
    #expect(canonicalized.reveal == .hiddenUntilAnswer)

    #expect(CardSetupEditorReducer.apply(
        .removeComponent(firstID),
        to: &draft,
        cardSetupID: setupID
    ))
    #expect(!draft.cardSetups[0].components.contains { $0.id == firstID })
}

@Test("Additional content edits and reorders without canonicalizing its placement")
func reducerPreservesAdditionalPlacementUntilExplicitMove() throws {
    let replacement = ItemTypeFieldDraft(name: "Replacement", type: .text)
    let first = CardSetupComponentDraft(
        source: .fixedText("First legacy"),
        region: .label,
        purpose: .question
    )
    let second = CardSetupComponentDraft(
        source: .fixedText("Second legacy"),
        region: .label,
        purpose: .expectedAnswer,
        reveal: .hiddenUntilAnswer
    )
    let setup = CardSetupDraft(
        name: "Legacy",
        layout: .focus,
        interaction: .reveal,
        learningRoute: Skill(input: .text, output: .text, operation: .recognize),
        components: [first, second]
    )
    var draft = ItemTypeStudioDraft.new()
    draft.fields.append(replacement)
    draft.cardSetups = [setup]

    #expect(CardSetupEditorReducer.apply(
        .moveAdditionalComponent(second.id, .earlier),
        to: &draft,
        cardSetupID: setup.id
    ))
    #expect(draft.cardSetups[0].components.map(\.id) == [second.id, first.id])
    #expect(draft.cardSetups[0].components[0].region == .label)
    #expect(draft.cardSetups[0].components[0].purpose == .expectedAnswer)
    #expect(draft.cardSetups[0].components[1].region == .label)
    #expect(draft.cardSetups[0].components[1].purpose == .question)

    #expect(CardSetupEditorReducer.apply(
        .changeSource(componentID: second.id, source: .field(replacement.id)),
        to: &draft,
        cardSetupID: setup.id
    ))
    let edited = try #require(draft.cardSetups[0].components.first { $0.id == second.id })
    #expect(edited.source == .field(replacement.id))
    #expect(edited.region == .label)
    #expect(edited.purpose == .expectedAnswer)

    #expect(CardSetupEditorReducer.apply(
        .removeComponent(first.id),
        to: &draft,
        cardSetupID: setup.id
    ))
    #expect(!draft.cardSetups[0].components.contains { $0.id == first.id })

    #expect(CardSetupEditorReducer.apply(
        .canonicalize(componentID: second.id, hole: .question),
        to: &draft,
        cardSetupID: setup.id
    ))
    let canonical = try #require(draft.cardSetups[0].components.first { $0.id == second.id })
    #expect(canonical.region == .primary)
    #expect(canonical.purpose == .question)
}

@Test("Shared editor reducer keeps layout sticky and supports availability, recommendations, and audio reversal")
func reducerSetupActions() throws {
    var draft = ItemTypeStudioDraft.new()
    let setupID = try #require(draft.cardSetups.first?.id)
    let fieldID = try #require(draft.fields.first?.id)

    #expect(CardSetupEditorReducer.apply(
        .chooseLayout(.split),
        to: &draft,
        cardSetupID: setupID
    ))
    #expect(draft.cardSetups[0].layout == .split)
    #expect(draft.cardSetups[0].isLayoutManuallySelected)

    let availability = CardSetupAvailabilityDraft.any([
        .fieldPresent(fieldID),
        .all([.fieldAbsent(fieldID)]),
    ])
    #expect(CardSetupEditorReducer.apply(
        .setAvailability(availability),
        to: &draft,
        cardSetupID: setupID
    ))
    #expect(draft.cardSetups[0].availability == availability)

    let answerIDs = draft.cardSetups[0].components
        .filter { $0.purpose == .expectedAnswer }
        .map(\.id)
    #expect(!CardSetupEditorReducer.apply(
        .setInteraction(.audioSubmission, confirmAudioAnswerRemoval: false),
        to: &draft,
        cardSetupID: setupID
    ))
    #expect(draft.cardSetups[0].components.contains { answerIDs.contains($0.id) })
    #expect(CardSetupEditorReducer.apply(
        .setInteraction(.audioSubmission, confirmAudioAnswerRemoval: true),
        to: &draft,
        cardSetupID: setupID
    ))
    #expect(!draft.cardSetups[0].components.contains { answerIDs.contains($0.id) })
    #expect(CardSetupEditorReducer.apply(
        .setInteraction(.reveal, confirmAudioAnswerRemoval: false),
        to: &draft,
        cardSetupID: setupID
    ))
    #expect(draft.cardSetups[0].components.filter { answerIDs.contains($0.id) }.map(\.id) == answerIDs)

    let storedRoute = draft.cardSetups[0].learningRoute
    draft.cardSetups[0].refreshRecommendation(fields: draft.fields)
    #expect(draft.cardSetups[0].learningRoute == storedRoute)
    #expect(CardSetupEditorReducer.apply(
        .useRecommendation,
        to: &draft,
        cardSetupID: setupID
    ))
    #expect(draft.cardSetups[0].layout == .split)
    #expect(draft.cardSetups[0].isLayoutManuallySelected)
}

@Test("Simple recommended starters keep optional Advanced customization collapsed")
func advancedDisclosurePolicyIsOptional() throws {
    let draft = ItemTypeStudioDraft.new()
    _ = try #require(draft.cardSetups.first)
    _ = try CardSetupStarter.reverse.makeCardSetup(fields: draft.fields)
    _ = try CardSetupStarter.typeAnswer.makeCardSetup(fields: draft.fields)

    #expect(!CardSetupEditorAdvancedPolicy.startsExpanded)
    #expect(ItemTypeStudioAccessibilityID.advanced == "cardSetupEditor.advanced")
}

@Test("Mobile Cloze projection matches macOS for groups, hints, and malformed spans")
func sharedStudyClozeGroupParity() {
    let text = "alpha beta gamma"
    let blanks = [
        ClozeSpan(group: 1, start: 0, length: 5, hint: "first"),
        ClozeSpan(group: 1, start: 1, length: 3, hint: "overlap"),
        ClozeSpan(group: 2, start: 6, length: 4),
        ClozeSpan(group: 1, start: 999, length: 2, hint: "invalid"),
    ]

    for group in [nil, 1, 2, 999] as [Int?] {
        for revealed in [false, true] {
            #expect(SharedStudyClozePresentation.displayText(
                from: text,
                blanks: blanks,
                isAnswerRevealed: revealed,
                group: group
            ) == ClozeValidation.displayText(
                from: text,
                blanks: blanks,
                revealed: revealed,
                group: group
            ))
        }
    }

    #expect(SharedStudyClozePresentation.displayText(
        from: text,
        blanks: blanks,
        isAnswerRevealed: false,
        group: 1
    ) == "[first] beta gamma")
    #expect(SharedStudyClozePresentation.displayText(
        from: text,
        blanks: blanks,
        isAnswerRevealed: false,
        group: 2
    ) == "alpha […] gamma")
    #expect(SharedStudyClozePresentation.displayText(
        from: text,
        blanks: blanks,
        isAnswerRevealed: true,
        group: 1
    ) == text)
}

@Test("Editor sizing metrics guarantee touch targets and cap nested indentation")
func editorSizingMetrics() {
    #expect(CardSetupEditorLayoutMetrics.minimumTouchTarget == 44)
    #expect(CardSetupEditorLayoutMetrics.maximumAvailabilityIndentation == 16)
    #expect(CardSetupEditorLayoutMetrics.macSourcePickerMinimumDimension == 420)
    #expect(CardSetupEditorLayoutMetrics.workspaceInspectorThreshold == 960)
    #expect(CardSetupEditorLayoutMetrics.availabilityIndentation(depth: -1) == 0)
    #expect(CardSetupEditorLayoutMetrics.availabilityIndentation(depth: 1) == 8)
    #expect(CardSetupEditorLayoutMetrics.availabilityIndentation(depth: 5) == 16)
    let cumulativeIndentation = (0..<20).reduce(CGFloat.zero) { indentation, parentDepth in
        indentation + CardSetupEditorLayoutMetrics.availabilityIndentationIncrement(
            parentDepth: parentDepth
        )
    }
    #expect(cumulativeIndentation == CardSetupEditorLayoutMetrics.maximumAvailabilityIndentation)
    #expect(CardSetupEditorLayoutMetrics.usesVerticalAvailabilityControls(
        isAccessibilitySize: true,
        availableWidth: 900
    ))
    #expect(CardSetupEditorLayoutMetrics.usesVerticalAvailabilityControls(
        isAccessibilitySize: false,
        availableWidth: 320
    ))
    #expect(!CardSetupEditorLayoutMetrics.usesVerticalAvailabilityControls(
        isAccessibilitySize: false,
        availableWidth: 600
    ))
}

@Test("Editor bindings ignore delayed writes after their stable targets disappear")
@MainActor
func editorBindingsAreTeardownSafe() throws {
    let setupBox = EditorDraftBox(ItemTypeStudioDraft.new())
    let setupID = try #require(setupBox.value.cardSetups.first?.id)
    let setupName = try #require(setupBox.value.cardSetups.first?.name)
    let setupBinding = CardSetupEditorBindingFactory.setupValue(
        draft: setupBox.binding,
        cardSetupID: setupID,
        keyPath: \.name,
        fallback: setupName
    )
    setupBox.value.cardSetups.removeAll()
    setupBinding.wrappedValue = "Delayed setup write"
    #expect(setupBox.value.cardSetups.isEmpty)
    #expect(setupBinding.wrappedValue == setupName)

    let componentBox = EditorDraftBox(ItemTypeStudioDraft.new())
    let componentSetupID = try #require(componentBox.value.cardSetups.first?.id)
    let component = try #require(componentBox.value.cardSetups.first?.components.first)
    let mediaBinding = CardSetupEditorBindingFactory.componentValue(
        draft: componentBox.binding,
        cardSetupID: componentSetupID,
        componentID: component.id,
        keyPath: \.mediaBehavior,
        fallback: component.mediaBehavior
    )
    componentBox.value.cardSetups[0].components.removeAll { $0.id == component.id }
    mediaBinding.wrappedValue = .autoplay
    #expect(componentBox.value.cardSetups[0].components.allSatisfy { $0.id != component.id })
    #expect(mediaBinding.wrappedValue == component.mediaBehavior)

    let fixedTextBox = EditorDraftBox(ItemTypeStudioDraft.new())
    let fixedTextSetupID = try #require(fixedTextBox.value.cardSetups.first?.id)
    let fixedText = CardSetupComponentDraft(
        source: .fixedText("Before"),
        region: .primary,
        purpose: .supporting
    )
    fixedTextBox.value.cardSetups[0].components.append(fixedText)
    let fixedTextBinding = CardSetupEditorBindingFactory.fixedText(
        draft: fixedTextBox.binding,
        cardSetupID: fixedTextSetupID,
        componentID: fixedText.id,
        fallback: "Before"
    )
    let fixedTextIndex = fixedTextBox.value.cardSetups[0].components.count - 1
    fixedTextBox.value.cardSetups[0].components[fixedTextIndex].setSource(.field(
        fixedTextBox.value.fields.first?.id
    ))
    fixedTextBinding.wrappedValue = "Delayed text write"
    #expect(fixedTextBinding.wrappedValue == "Before")
    #expect(fixedTextBox.value.cardSetups[0].components[fixedTextIndex].source.fieldID
        == fixedTextBox.value.fields.first?.id)

    let revealBox = EditorDraftBox(ItemTypeStudioDraft.new())
    let revealSetupID = try #require(revealBox.value.cardSetups.first?.id)
    let revealComponent = try #require(revealBox.value.cardSetups.first?.components.first)
    let revealBinding = CardSetupEditorBindingFactory.reveal(
        draft: revealBox.binding,
        cardSetupID: revealSetupID,
        componentID: revealComponent.id,
        fallback: revealComponent.reveal
    )
    revealBox.value.cardSetups[0].components.removeAll { $0.id == revealComponent.id }
    revealBinding.wrappedValue = .hiddenUntilAnswer
    #expect(revealBox.value.cardSetups[0].components.allSatisfy { $0.id != revealComponent.id })
    #expect(revealBinding.wrappedValue == revealComponent.reveal)

    let availabilityBox = EditorDraftBox(ItemTypeStudioDraft.new())
    let availabilitySetupID = try #require(availabilityBox.value.cardSetups.first?.id)
    let originalAvailability = CardSetupAvailabilityDraft.fieldPresent(
        availabilityBox.value.fields.first?.id
    )
    availabilityBox.value.cardSetups[0].availability = originalAvailability
    let availabilityBinding = CardSetupEditorBindingFactory.availability(
        draft: availabilityBox.binding,
        cardSetupID: availabilitySetupID,
        fallback: originalAvailability
    )
    availabilityBox.value.cardSetups[0].availability = nil
    availabilityBinding.wrappedValue = .fieldAbsent(availabilityBox.value.fields.last?.id)
    #expect(availabilityBox.value.cardSetups[0].availability == nil)
    #expect(availabilityBinding.wrappedValue == originalAvailability)
}

@Test("Availability row identities preserve the surviving neighbor after edge removals")
func availabilityRowIdentityEdgeRemovals() throws {
    var removeFirst = AvailabilityRuleEditorIdentityState(childCount: 3)
    let originalFirstIDs = removeFirst.childIDs
    let firstID = try #require(originalFirstIDs.first)
    #expect(removeFirst.removeChild(id: firstID) == 0)
    #expect(removeFirst.childIDs == Array(originalFirstIDs.dropFirst()))

    var removeLast = AvailabilityRuleEditorIdentityState(childCount: 3)
    let originalLastIDs = removeLast.childIDs
    let lastID = try #require(originalLastIDs.last)
    #expect(removeLast.removeChild(id: lastID) == 2)
    #expect(removeLast.childIDs == Array(originalLastIDs.dropLast()))
}

@Test("Mounted editor consumes only its own preexisting validation focus")
func editorInitialFocusRouting() {
    let setupID = UUID()
    let componentID = UUID()
    let requested = ItemTypeStudioValidationTarget.component(
        cardSetupID: setupID,
        componentID: componentID
    )
    #expect(CardSetupEditorFocusPolicy.target(
        for: requested,
        cardSetupID: setupID
    ) == requested)
    #expect(CardSetupEditorFocusPolicy.target(
        for: requested,
        cardSetupID: UUID()
    ) == nil)
    #expect(CardSetupEditorFocusPolicy.target(
        for: .itemTypeName,
        cardSetupID: setupID
    ) == nil)

    let structuralTargets: [ItemTypeStudioValidationTarget] = [
        .answerMethod(cardSetupID: setupID),
        .layout(cardSetupID: setupID),
        .recipe(cardSetupID: setupID, purpose: .question),
        .recipe(cardSetupID: setupID, purpose: .expectedAnswer),
    ]
    for target in structuralTargets {
        #expect(CardSetupEditorFocusPolicy.target(
            for: target,
            cardSetupID: setupID
        ) == target)
        #expect(CardSetupEditorFocusPolicy.target(
            for: target,
            cardSetupID: UUID()
        ) == nil)
        #expect(CardSetupEditorFocusPolicy.disclosures(
            for: target,
            cardSetupID: setupID,
            additionalComponentIDs: []
        ) == .init(showsAdvanced: false, showsAdditionalContent: false))
    }

    #expect(CardSetupEditorFocusPolicy.disclosures(
        for: .availability(cardSetupID: setupID),
        cardSetupID: setupID,
        additionalComponentIDs: []
    ) == .init(showsAdvanced: true, showsAdditionalContent: false))
    #expect(CardSetupEditorFocusPolicy.disclosures(
        for: requested,
        cardSetupID: setupID,
        additionalComponentIDs: [componentID]
    ) == .init(showsAdvanced: false, showsAdditionalContent: true))
    #expect(CardSetupEditorFocusPolicy.disclosures(
        for: requested,
        cardSetupID: setupID,
        additionalComponentIDs: []
    ) == .init(showsAdvanced: false, showsAdditionalContent: false))
}

@Test("Structural validation targets route to recipe, answer method, and layout controls")
func editorStructuralValidationTargets() throws {
    let valid = ItemTypeStudioDraft.new()
    let setupID = try #require(valid.cardSetups.first?.id)

    var missingQuestion = valid
    missingQuestion.cardSetups[0].components.removeAll { $0.purpose == .question }
    #expect(missingQuestion.validationIssues.contains {
        $0.target == .recipe(cardSetupID: setupID, purpose: .question)
    })

    var missingAnswer = valid
    missingAnswer.cardSetups[0].components.removeAll { $0.purpose == .expectedAnswer }
    #expect(missingAnswer.validationIssues.contains {
        $0.target == .recipe(cardSetupID: setupID, purpose: .expectedAnswer)
    })

    var missingMedia = valid
    missingMedia.cardSetups[0].chooseLayout(.mediaAside)
    #expect(missingMedia.validationIssues.contains {
        $0.target == .layout(cardSetupID: setupID)
    })

    var invalidAudio = valid
    invalidAudio.cardSetups[0].interaction = .audioSubmission
    #expect(invalidAudio.validationIssues.contains {
        $0.target == .answerMethod(cardSetupID: setupID)
    })
}

@Test("Studio production controls expose stable Advanced child identifiers")
func editorAdvancedAccessibilityIdentifiers() {
    let componentID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
    let fieldID = UUID(uuidString: "20000000-0000-0000-0000-000000000002")!
    #expect(ItemTypeStudioAccessibilityID.availability == "cardSetupEditor.availability")
    #expect(ItemTypeStudioAccessibilityID.learningRoute == "cardSetupEditor.learningRoute")
    #expect(ItemTypeStudioAccessibilityID.additionalContent == "cardSetupEditor.additionalContent")
    #expect(ItemTypeStudioAccessibilityID.sourcePicker(
        componentID: componentID,
        hole: .question
    ) == "cardSetupEditor.sourcePicker.component.\(componentID)")
    #expect(ItemTypeStudioAccessibilityID.sourcePickerField(
        componentID: nil,
        hole: .media,
        fieldID: fieldID
    ) == "cardSetupEditor.sourcePicker.hole.media.field.\(fieldID)")
    #expect(ItemTypeStudioAccessibilityID.sourcePickerFixedText(
        componentID: nil,
        hole: .context
    ) == "cardSetupEditor.sourcePicker.hole.context.fixedText")
    #expect(ItemTypeStudioAccessibilityID.sourcePickerCancel(
        componentID: componentID,
        hole: .answer
    ) == "cardSetupEditor.sourcePicker.component.\(componentID).cancel")
}

@MainActor
private final class EditorDraftBox {
    var value: ItemTypeStudioDraft

    init(_ value: ItemTypeStudioDraft) {
        self.value = value
    }

    var binding: Binding<ItemTypeStudioDraft> {
        Binding(
            get: { self.value },
            set: { self.value = $0 }
        )
    }
}

private func editorMediaRef(kind: MediaKind, altText: String) -> MediaRef {
    let fileExtension: String = switch kind {
    case .audio: "m4a"
    case .image: "png"
    case .gif: "gif"
    case .video: "mp4"
    }
    return MediaRef(
        kind: kind,
        assetHash: String(repeating: "b", count: 64),
        fileExtension: fileExtension,
        altText: altText
    )
}

@Test("Canonical move buttons enable within a hole's canonical siblings only")
func moveAvailabilityPinsCanonicalSiblingOrder() throws {
    var draft = ItemTypeStudioDraft.new()
    let setupID = try #require(draft.cardSetups.first?.id)
    for text in ["First", "Middle", "Last"] {
        #expect(CardSetupEditorReducer.apply(
            .addComponent(source: .fixedText(text), hole: .context),
            to: &draft,
            cardSetupID: setupID
        ))
    }
    let setup = draft.cardSetups[0]
    let context = setup.components.filter { $0.source.fieldID == nil }
    #expect(context.count == 3)
    let unavailable = CardSetupEditorMoveAvailability(canMoveEarlier: false, canMoveLater: false)

    #expect(CardSetupEditorReducer.moveAvailability(componentID: context[0].id, in: setup)
        == CardSetupEditorMoveAvailability(canMoveEarlier: false, canMoveLater: true))
    #expect(CardSetupEditorReducer.moveAvailability(componentID: context[1].id, in: setup)
        == CardSetupEditorMoveAvailability(canMoveEarlier: true, canMoveLater: true))
    #expect(CardSetupEditorReducer.moveAvailability(componentID: context[2].id, in: setup)
        == CardSetupEditorMoveAvailability(canMoveEarlier: true, canMoveLater: false))
    // A hole's lone canonical component and a missing component cannot move.
    for component in setup.components where component.source.fieldID != nil {
        #expect(CardSetupEditorReducer.moveAvailability(componentID: component.id, in: setup) == unavailable)
    }
    #expect(CardSetupEditorReducer.moveAvailability(componentID: UUID(), in: setup) == unavailable)
}

@Test("Additional move buttons enable across all Additional content in setup order")
func moveAvailabilityPinsAdditionalContentOrder() throws {
    let canonical = CardSetupComponentDraft(source: .fixedText("Prompt"), region: .primary, purpose: .question)
    let first = CardSetupComponentDraft(source: .fixedText("First legacy"), region: .label, purpose: .question)
    let middle = CardSetupComponentDraft(
        source: .fixedText("Middle legacy"),
        region: .primary,
        purpose: .expectedAnswer,
        reveal: .hiddenUntilAnswer
    )
    let last = CardSetupComponentDraft(source: .fixedText("Last legacy"), region: .supporting, purpose: .question)
    let setup = CardSetupDraft(
        name: "Legacy",
        layout: .focus,
        interaction: .reveal,
        learningRoute: Skill(input: .text, output: .text, operation: .recognize),
        components: [first, canonical, middle, last]
    )
    let projection = CardSetupEditorProjection(setup: setup, fields: [])
    #expect(projection.additionalComponentIDs == [first.id, middle.id, last.id])

    #expect(CardSetupEditorReducer.moveAvailability(componentID: first.id, in: setup)
        == CardSetupEditorMoveAvailability(canMoveEarlier: false, canMoveLater: true))
    #expect(CardSetupEditorReducer.moveAvailability(componentID: middle.id, in: setup)
        == CardSetupEditorMoveAvailability(canMoveEarlier: true, canMoveLater: true))
    #expect(CardSetupEditorReducer.moveAvailability(componentID: last.id, in: setup)
        == CardSetupEditorMoveAvailability(canMoveEarlier: true, canMoveLater: false))
    // The canonical prompt shares the primary region with `middle` but is the
    // only canonical component of its hole, so it stays in place.
    #expect(CardSetupEditorReducer.moveAvailability(componentID: canonical.id, in: setup)
        == CardSetupEditorMoveAvailability(canMoveEarlier: false, canMoveLater: false))
}

/// The editor's move-button rules before they moved into the reducer. A
/// canonical row compared the component with the canonical siblings of its
/// hole; an Additional content row compared it with all Additional content.
private func legacyViewMoveAvailability(
    componentID: UUID,
    in setup: CardSetupDraft
) -> CardSetupEditorMoveAvailability {
    let descriptor = CardWireframeDescriptor.descriptor(for: setup.layout)
    let components = setup.components
    guard let index = components.firstIndex(where: { $0.id == componentID }) else {
        return CardSetupEditorMoveAvailability(canMoveEarlier: false, canMoveLater: false)
    }
    func isCanonical(_ component: CardSetupComponentDraft) -> Bool {
        let insertion = descriptor.canonicalInsertion(for: descriptor.hole(for: component.region))
        return insertion.region == component.region && insertion.purpose == component.purpose
    }
    let siblings: [Int]
    if isCanonical(components[index]) {
        let insertion = descriptor.canonicalInsertion(for: descriptor.hole(for: components[index].region))
        siblings = components.indices.filter {
            components[$0].region == insertion.region && components[$0].purpose == insertion.purpose
        }
    } else {
        siblings = components.indices.filter { !isCanonical(components[$0]) }
    }
    let localIndex = siblings.firstIndex(of: index)
    return CardSetupEditorMoveAvailability(
        canMoveEarlier: !(localIndex == nil || localIndex == siblings.startIndex),
        canMoveLater: !(localIndex == nil || localIndex == siblings.index(before: siblings.endIndex))
    )
}

@Test("Move availability matches the legacy editor rules and the reducer's moves")
func moveAvailabilityMatchesLegacyViewRulesAndReducer() throws {
    for layout in CardLayoutID.allCases {
        // Two components per region and purpose: every layout then has
        // canonical siblings and Additional content interleaved.
        var components: [CardSetupComponentDraft] = []
        for _ in 0..<2 {
            for region in ComponentRegion.allCases {
                for purpose in ComponentPurpose.allCases {
                    components.append(CardSetupComponentDraft(
                        source: .fixedText("\(region.rawValue) \(purpose.rawValue)"),
                        region: region,
                        purpose: purpose
                    ))
                }
            }
        }
        let setup = CardSetupDraft(
            name: layout.rawValue,
            layout: layout,
            interaction: .reveal,
            learningRoute: Skill(input: .text, output: .text, operation: .recognize),
            components: components
        )
        var draft = ItemTypeStudioDraft.new()
        draft.cardSetups = [setup]
        let projection = CardSetupEditorProjection(setup: setup, fields: [])

        for component in components {
            let availability = CardSetupEditorReducer.moveAvailability(componentID: component.id, in: setup)
            #expect(availability == legacyViewMoveAvailability(componentID: component.id, in: setup))

            let isAdditional = projection.isAdditional(component.id)
            for (direction, enabled) in [
                (CardSetupEditorMoveDirection.earlier, availability.canMoveEarlier),
                (.later, availability.canMoveLater),
            ] {
                var copy = draft
                let action: CardSetupEditorAction = isAdditional
                    ? .moveAdditionalComponent(component.id, direction)
                    : .moveComponent(component.id, direction)
                #expect(CardSetupEditorReducer.apply(action, to: &copy, cardSetupID: setup.id) == enabled)
            }
        }
    }
}
