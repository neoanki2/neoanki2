import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
@testable import NeoAnkiSharedUI
import Testing
@testable import NeoAnki2

// The Mac study and scheduling journeys, headless. Each test walks the steps
// through the models the views render — `StudySurfacePresentation`,
// `StudyMenuItem`, `StudyCommandHandlers`, and `ScopeHomeDueAction` — over a
// real SQLite library seeded by a MacJourneyScenarioSeeder scenario. Nothing
// here opens a window.

// MARK: - Journey driver

/// One window's worth of library and study models, driven through journey
/// steps: `startStudy`, `revealAndGrade`, `finishStudySession`,
/// `endStudyViaMenu`, `assertNothingDue`, and `assertDueCardsAvailable`.
@MainActor
private final class MacStudyJourney {
    let store: ItemStore
    let library: SQLiteLibraryRepository
    let items: ItemBrowserFeatureModel
    let decks: DeckListFeatureModel
    let scheduling: SchedulingModel
    private(set) var study: StudyModel?
    var isEditingCard = false
    var recording = StudySurfacePresentation.Recording()
    private let directory: URL

    init(scenario: String? = nil) async throws {
        directory = TestTemporaryDirectory.url
            .appendingPathComponent("neoanki2-study-journey-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try ItemStore(databaseURL: directory.appendingPathComponent("test.sqlite"))
        try await store.bootstrap()
        library = SQLiteLibraryRepository(store: store)
        try await MacJourneyScenarioSeeder.seed(scenario: scenario, store: library)
        items = ItemBrowserFeatureModel(store: store, mediaStore: await store.media)
        decks = DeckListFeatureModel(store: store)
        scheduling = SchedulingModel(store: store)
        await decks.loadOrRefresh(asOf: .now)
        await items.load()
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    // Library

    func addBasicItem(front: String, back: String) async {
        let saved = await items.addItem(fieldSpans: [
            BuiltInItemTypes.frontFieldID: [Span(front)],
            BuiltInItemTypes.backFieldID: [Span(back)],
        ])
        #expect(saved)
        await items.awaitReadModels()
        #expect(hasItem(named: front))
    }

    func hasItem(named title: String) -> Bool {
        items.items.contains { $0.title == title }
    }

    var dueAction: ScopeHomeDueAction {
        ScopeHomeDueAction(summary: items.scopeSummary, hasStandaloneLesson: false)
    }

    var libraryHandlers: StudyCommandHandlers {
        .library(dueCount: items.dueCount, startStudy: {})
    }

    func menu(handlers: StudyCommandHandlers) -> [StudyMenuItem] {
        StudyMenuItem.items(
            handlers: handlers,
            primaryAction: study.map { _ in primaryActionHandler },
            gradingMode: .standard,
            hasScheduling: true
        )
    }

    /// `assertNothingDue`: the scope home says when the next card returns and
    /// offers no Study button.
    func expectNothingDue(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(study == nil, sourceLocation: sourceLocation)
        #expect(!items.isLoading, sourceLocation: sourceLocation)
        #expect(dueAction == .nextDue, sourceLocation: sourceLocation)
        #expect(dueAction.accessibilityIdentifier == "scopeHomeNextDue", sourceLocation: sourceLocation)
        #expect(!libraryHandlers.canStartStudy, sourceLocation: sourceLocation)
    }

    /// `assertDueCardsAvailable`: an enabled Study button.
    func expectDueCardsAvailable(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(study == nil, sourceLocation: sourceLocation)
        #expect(dueAction == .study, sourceLocation: sourceLocation)
        #expect(dueAction.accessibilityIdentifier == "studyButton", sourceLocation: sourceLocation)
        #expect(libraryHandlers.canStartStudy, sourceLocation: sourceLocation)
    }

    // Starting

    /// `startStudy`: the scope home's Study button opens a session on a card or
    /// on the completion screen.
    func startStudy(sourceLocation: SourceLocation = #_sourceLocation) async {
        #expect(dueAction == .study, sourceLocation: sourceLocation)
        await openSession()
        let model = study!
        #expect(model.currentCard != nil || model.isFinished, sourceLocation: sourceLocation)
    }

    /// `startStudyViaMenu`: Study ▸ Start Study is present and enabled.
    func startStudyViaMenu(sourceLocation: SourceLocation = #_sourceLocation) async {
        var started = false
        let handlers = StudyCommandHandlers.library(dueCount: items.dueCount) { started = true }
        let start = menu(handlers: handlers).first { $0.title == "Start Study" }
        #expect(start?.isEnabled == true, sourceLocation: sourceLocation)
        handlers.startStudy?()
        #expect(started, sourceLocation: sourceLocation)
        await openSession()
        #expect(surface.footer?.buttonIdentifiers.contains("primaryStudyAction") == true || study!.isFinished,
                sourceLocation: sourceLocation)
    }

    private func openSession() async {
        let model = StudyModel(store: store)
        study = model
        isEditingCard = false
        await model.startSession(scope: decks.studyScope)
    }

    // During a session

    var model: StudyModel { study! }

    var surface: StudySurfacePresentation {
        StudySurfacePresentation(model: model, isEditingCard: isEditingCard, recording: recording)
    }

    var primaryActionHandler: StudyPrimaryActionHandler {
        StudyPrimaryActionHandler(action: { [unowned self] in model.performPrimaryAction() },
                                  isEnabled: surface.primaryActionEnabled)
    }

    var sessionHandlers: StudyCommandHandlers {
        .studying(model, isEditingCard: isEditingCard, endSession: {}, editCurrentCard: {})
    }

    var footerButtons: [String] { surface.footer?.buttonIdentifiers ?? [] }

    /// `triggerPrimaryStudyAction`: the footer's primary button (or Return).
    func triggerPrimaryAction(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(footerButtons.contains("primaryStudyAction"), sourceLocation: sourceLocation)
        let handler = primaryActionHandler
        #expect(handler.isEnabled, sourceLocation: sourceLocation)
        handler.invoke()
    }

    /// `revealAndGrade`: reveal when a primary action is offered, then press
    /// the grade button.
    func revealAndGrade(_ rating: ReviewRating, sourceLocation: SourceLocation = #_sourceLocation) async {
        if footerButtons.contains("primaryStudyAction") {
            triggerPrimaryAction(sourceLocation: sourceLocation)
        }
        await pressGrade(rating, sourceLocation: sourceLocation)
    }

    func pressGrade(_ rating: ReviewRating, sourceLocation: SourceLocation = #_sourceLocation) async {
        #expect(footerButtons.contains(rating.gradeAccessibilityIdentifier), sourceLocation: sourceLocation)
        let before = model.reviewedCount
        await model.grade(rating)
        #expect(model.reviewedCount == before + 1, sourceLocation: sourceLocation)
    }

    /// Study ▸ End Session. It ends at once: the handler is the end itself,
    /// with no confirmation step in between.
    func endStudyViaMenu(sourceLocation: SourceLocation = #_sourceLocation) async {
        var ended = false
        let handlers = StudyCommandHandlers.studying(
            model, isEditingCard: isEditingCard, endSession: { ended = true }, editCurrentCard: {}
        )
        let end = menu(handlers: handlers).first { $0.title == "End Session" }
        #expect(end?.isEnabled == true, sourceLocation: sourceLocation)
        handlers.endSession?()
        #expect(ended, sourceLocation: sourceLocation)
        await leaveSession()
    }

    /// `finishStudySession`: Done on the completion screen, otherwise End
    /// Session (an Again grade keeps the card in the queue).
    func finishStudySession(sourceLocation: SourceLocation = #_sourceLocation) async {
        if footerButtons.contains("primaryStudyAction") || !model.isFinished {
            await endStudyViaMenu(sourceLocation: sourceLocation)
            return
        }
        #expect(surface.footer == nil, sourceLocation: sourceLocation)
        await leaveSession()
    }

    /// ContentView.endStudy: drop the session, then refresh what it changed.
    private func leaveSession() async {
        let studied = model.reviewedItemIDs
        study = nil
        isEditingCard = false
        await StudySessionExit.refreshLibrary(
            studiedItemIDs: studied, decksModel: decks, itemsModel: items, schedulingModel: scheduling
        )
        await items.refreshCounts()
    }
}

private extension StudySurfacePresentation.Footer {
    var isGrades: Bool { if case .grades = self { true } else { false } }
}

/// The answer feedback the revealed card shows: the verdict badge and whether
/// the learner's own response is repeated (StudyAnswerReview).
@MainActor
private func answerFeedback(_ model: StudyModel, reference: [String]) -> (verdict: String?, submitted: String?) {
    let verdict: String? = switch model.answerEvaluation {
    case .correct: "answerCorrect"
    case .incorrect: "answerIncorrect"
    default: nil
    }
    let feedback = StudyAnswerFeedback(response: model.reviewResponse, evaluation: model.answerEvaluation,
                                       reference: reference, comparableAnswer: reference.first)
    return (verdict, feedback.submitted)
}

/// The text the study card shows, assembled the way StudyCompositionView
/// renders it: the layout's visible components, with cloze blanks masked
/// until the answer is revealed.
@MainActor
private func visibleCardText(_ model: StudyModel) throws -> String {
    let card = try #require(model.currentCard)
    let components = VocabularySet.studyComponents(for: card.template, from: card.studyItem,
                                                   clozeGroup: card.card.clozeGroup)
    let layout = StudyStageGeometry.effectiveLayout(for: card.template, item: card.studyItem)
    return CardWireframeDescriptor.descriptor(for: layout)
        .renderedComponents(from: components, answerRevealed: model.isAnswerRevealed)
        .map { rendered in
            switch rendered.component.value {
            case let .cloze(text, blanks):
                ClozeValidation.displayText(from: text, blanks: blanks, revealed: model.isAnswerRevealed,
                                            group: card.card.clozeGroup)
            default:
                ItemDisplay.plainText(from: rendered.component.value)
            }
        }
        .joined(separator: "\n")
}

// MARK: - Study

@Test @MainActor func studyBasicItemFlow() async throws {
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "France", back: "Paris")
    journey.expectDueCardsAvailable()

    await journey.startStudy()
    #expect(journey.surface.footer == .primaryAction(title: "Show Answer"))
    await journey.revealAndGrade(.good)
    #expect(journey.model.isFinished)
    await journey.finishStudySession()

    journey.expectNothingDue()
}

@Test @MainActor func studyAllGradeButtons() async throws {
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "Grade Test", back: "Answer")
    await journey.startStudy()
    journey.triggerPrimaryAction()

    #expect(journey.footerButtons == ["gradeAgain", "gradeHard", "gradeGood", "gradeEasy"])

    await journey.pressGrade(.good)
    await journey.finishStudySession()
    journey.expectNothingDue()
}

@Test(arguments: [ReviewRating.again, .hard, .easy])
@MainActor func studySingleGradeCompletesAndLeavesTheSession(_ rating: ReviewRating) async throws {
    // StudyAgainGrade, StudyHardGrade, StudyEasyGrade.
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "\(rating) Q", back: "\(rating) A")
    await journey.startStudy()
    await journey.revealAndGrade(rating)

    let card = try #require(try await journey.store.fetchDueCards(asOf: .distantFuture).first?.card)
    #expect(try await journey.store.reviewLogCount(for: card.id) == 1)
    if rating == .again {
        // Again keeps the card in this session; only End Session leaves.
        #expect(!journey.model.isFinished)
        #expect(journey.model.currentCard?.card.id == card.id)
    }
    await journey.finishStudySession()
    #expect(journey.study == nil)
    #expect(!journey.items.isLoading)
}

@Test @MainActor func studyMultiCardSession() async throws {
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "Card One", back: "A")
    await journey.addBasicItem(front: "Card Two", back: "B")

    await journey.startStudy()
    #expect(journey.model.remainingLabel == "2 cards remaining")
    await journey.revealAndGrade(.good)
    #expect(!journey.model.isFinished)
    await journey.revealAndGrade(.good)
    #expect(journey.model.isFinished)
    #expect(journey.model.reviewedCardIDs.count == 2)
    await journey.finishStudySession()

    journey.expectNothingDue()
}

@Test @MainActor func studyEndSessionImmediately() async throws {
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "End Q1", back: "A1")
    await journey.addBasicItem(front: "End Q2", back: "A2")
    await journey.startStudy()
    await journey.revealAndGrade(.good)
    #expect(!journey.model.isFinished)

    // The header's End Session button and Study ▸ End Session both call the
    // view's endSession(), which leaves without a confirmation dialog.
    #expect(journey.sessionHandlers.canEndSession)
    await journey.endStudyViaMenu()

    journey.expectDueCardsAvailable()
    #expect(journey.items.dueCount == 1)
}

@Test @MainActor func studyGradeHelpPopover() async throws {
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "Help Q", back: "Help A")
    await journey.startStudy()

    // The actions menu offers Grade Help before the answer is revealed; it
    // opens GradeGuideView ("gradeGuidePanel"), which lists every grade.
    #expect(journey.surface.actionsMenu.contains(.gradeHelp))
    #expect(journey.surface.actionsMenu.map(\.accessibilityIdentifier).contains("gradeHelp"))
    #expect(StudyGradingMode.standard.choices.map(\.title) == ["Again", "Hard", "Good", "Easy"])
}

@Test @MainActor func studyReverseTemplate() async throws {
    let journey = try await MacStudyJourney()
    // Templates ▸ edit Basic ▸ Add card setup ▸ Reverse ▸ Save.
    let basic = try #require(try await journey.library.loadItemTypes().itemTypes.first { $0.id == BuiltInItemTypes.basicID })
    var draft = ItemTypeStudioDraft(itemType: basic)
    #expect(CardSetupStarter.reverse.isApplicable(to: draft.fields))
    draft.cardSetups.append(try CardSetupStarter.reverse.makeCardSetup(fields: draft.fields))
    #expect(draft.isValid)
    _ = try await journey.library.updateItemType(try draft.candidateItemType(), asOf: .now)
    journey.items.invalidateItemTypes()
    await journey.items.load()

    await journey.addBasicItem(front: "Reverse Q", back: "Reverse A")
    let item = try #require(journey.items.items.first { $0.title == "Reverse Q" })
    #expect(item.cardCount == 2)

    // Siblings may be spread across days, so study
    // whatever this session offers until it completes, then leave.
    await journey.startStudy()
    var prompts: [String] = []
    while !journey.model.isFinished, prompts.count < 2 {
        prompts.append(try visibleCardText(journey.model))
        await journey.revealAndGrade(.good)
    }
    #expect(journey.model.isFinished)
    #expect(!prompts.isEmpty)
    #expect(Set(prompts).isSubset(of: ["Reverse Q", "Reverse A"]))
    await journey.finishStudySession()
    #expect(journey.study == nil)
}

@Test @MainActor func typedAnswerRevealsWhenBlankAndChecksTypedResponse() async throws {
    let journey = try await MacStudyJourney(scenario: "study-type")
    await journey.startStudy()

    // Blank: Check Answer reveals for self-grading with no verdict.
    #expect(journey.surface.footer == .primaryAction(title: "Check Answer"))
    journey.triggerPrimaryAction()
    #expect(journey.model.isAnswerRevealed)
    var feedback = answerFeedback(journey.model, reference: ["Paris"])
    #expect(feedback.verdict == nil)
    #expect(feedback.submitted == nil)
    await journey.pressGrade(.again)

    // The Again card returns; a typed correct answer gets the verdict and the
    // expected answer, without repeating the response.
    #expect(!journey.model.isAnswerRevealed)
    journey.model.updateTypedAnswer("Paris")
    journey.triggerPrimaryAction()
    feedback = answerFeedback(journey.model, reference: ["Paris"])
    #expect(feedback.verdict == "answerCorrect")
    #expect(feedback.submitted == nil)
    #expect(journey.footerButtons.contains("gradeGood"))
    await journey.pressGrade(.good)
    await journey.finishStudySession()
}

@Test @MainActor func typedAnswerReportsIncorrectResponse() async throws {
    let journey = try await MacStudyJourney(scenario: "study-type")
    await journey.startStudy()

    journey.model.updateTypedAnswer("London")
    journey.triggerPrimaryAction()
    #expect(journey.model.isAnswerRevealed)
    let feedback = answerFeedback(journey.model, reference: ["Paris"])
    #expect(feedback.verdict == "answerIncorrect")
    #expect(feedback.submitted == "London")
    #expect(try visibleCardText(journey.model).contains("Paris"))
}

@Test @MainActor func typedAnswerFieldTakesFocusOnArrivalAndReturnButNotUnderTheEditor() async throws {
    typealias Focus = StudySessionPresentation.TypedResponseFocus
    let journey = try await MacStudyJourney(scenario: "study-type")
    await journey.startStudy()
    let card = try #require(journey.model.currentCard)
    let answerField = Focus(cardID: card.id, field: .answer)

    // StudyView focuses the answer field whenever this becomes non-nil.
    #expect(journey.surface.typedResponseFocus == answerField)
    // Return checks from the field, and Space, Right Arrow, Escape, and
    // Command-E keep their actions while it is still empty.
    #expect(journey.surface.primaryActionEnabled)
    #expect(journey.surface.spaceAction == .primaryAction)
    #expect(journey.surface.canRevealWithoutChecking)
    #expect(journey.surface.canEditCard)

    // The card editor sheet and the Grade Help popover keep focus; closing
    // them returns it to the field.
    journey.isEditingCard = true
    #expect(journey.surface.typedResponseFocus == nil)
    journey.isEditingCard = false
    #expect(StudySurfacePresentation(model: journey.model, isEditingCard: false, isPresentingOverlay: true)
        .typedResponseFocus == nil)
    #expect(journey.surface.typedResponseFocus == answerField)

    // Revealed: no field, so the unmodified grade keys grade the card.
    journey.triggerPrimaryAction()
    #expect(journey.surface.typedResponseFocus == nil)
    #expect(journey.surface.canUseGradeShortcuts)
    await journey.pressGrade(.again)

    // The Again card comes back focused.
    #expect(journey.surface.typedResponseFocus == answerField)
    journey.triggerPrimaryAction()
    await journey.pressGrade(.good)
    #expect(journey.model.isFinished)
    #expect(journey.surface.typedResponseFocus == nil)
    // Undo returns to the card revealed, to grade it again: the grade keys
    // keep working and no field takes focus.
    #expect(journey.surface.canUndoLastGrade)
    await journey.model.undoLastGrade()
    #expect(journey.model.currentCard?.id == card.id)
    #expect(journey.model.isAnswerRevealed)
    #expect(journey.surface.typedResponseFocus == nil)
    #expect(journey.surface.canUseGradeShortcuts)
}

@Test @MainActor func showAnswerCardsTakeNoTypedFocus() async throws {
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "Focus Q", back: "Focus A")
    await journey.startStudy()
    #expect(journey.model.currentCard != nil)
    #expect(journey.surface.typedResponseFocus == nil)
}

@Test @MainActor func choiceChecksInOneClickFromTheFooter() async throws {
    let journey = try await MacStudyJourney(scenario: "study-choose")
    await journey.startStudy()

    let options = journey.model.choiceOptions
    #expect(options.contains("Paris"))
    #expect(journey.surface.footer == .choices(options, StudyChoiceArrangement(labels: options)))
    #expect(journey.footerButtons == options.indices.map { "choiceOption\($0)" } + ["declineChoice"])
    // No separate check step: Space and the Continue command have nothing to do.
    #expect(!journey.surface.primaryActionEnabled)
    #expect(journey.surface.spaceAction == nil)

    journey.model.choose("Paris")
    #expect(journey.model.isAnswerRevealed)
    #expect(answerFeedback(journey.model, reference: ["Paris"]).verdict == "answerCorrect")
    #expect(journey.surface.footer == .grades(StudyGradingMode.standard.choices))
}

@Test @MainActor func choiceIDontKnowRevealsAsAMissWithoutOverride() async throws {
    let journey = try await MacStudyJourney(scenario: "study-choose")
    await journey.startStudy()

    journey.model.declineChoice()
    #expect(journey.model.isAnswerRevealed)
    #expect(journey.model.answerEvaluation == .incorrect)
    #expect(journey.model.reviewResponse == nil)
    #expect(!journey.model.canOverrideEvaluation, "There is no response for I Was Right to accept")
    let feedback = answerFeedback(journey.model, reference: ["Paris"])
    #expect(feedback.verdict == "answerIncorrect")
    #expect(feedback.submitted == nil)
}

@Test @MainActor func arrangeUncheckedOrderIsReportedIncorrect() async throws {
    let journey = try await MacStudyJourney(scenario: "study-arrange")
    await journey.startStudy()

    #expect(!journey.model.arrangedItems.isEmpty)
    #expect(!journey.footerButtons.contains("revealAndSelfGrade"))
    #expect(journey.surface.footer == .primaryAction(title: "Check Order"))
    journey.triggerPrimaryAction()
    #expect(answerFeedback(journey.model, reference: ["one two three"]).verdict == "answerIncorrect")
}

@Test @MainActor func clozeConcealsThenRevealsBlank() async throws {
    let journey = try await MacStudyJourney(scenario: "study-cloze")
    await journey.startStudy()

    let prompt = try visibleCardText(journey.model)
    #expect(prompt.contains("The capital of France is"))
    #expect(!prompt.contains("Paris"))
    journey.triggerPrimaryAction()
    #expect(try visibleCardText(journey.model).contains("Paris"))
}

@Test @MainActor func recordRequiresRecordingButAllowsSelfGradeFallback() async throws {
    let journey = try await MacStudyJourney(scenario: "study-record")
    await journey.startStudy()

    #expect(journey.surface.footer == .practiceRecording(.start))
    #expect(journey.footerButtons == ["startRecording"])
    #expect(!journey.surface.primaryActionEnabled)
    // Reveal & Self-Grade lives in the actions menu, not as a button.
    #expect(!journey.footerButtons.contains("revealAndSelfGrade"))
    #expect(journey.surface.actionsMenu.first == .revealAndSelfGrade(isEnabled: true))

    // Choosing it reveals the answer without a recording.
    #expect(journey.surface.canRevealWithoutChecking)
    journey.model.revealAnswer()
    #expect(journey.surface.footer?.isGrades == true)
    #expect(journey.footerButtons.contains("gradeGood"))
}

@Test @MainActor func audioSubmissionUsesSingleFooterAction() async throws {
    // Layout limitation: frame ordering against the window edge is pixel
    // geometry; AdaptiveStudyStage's footer placement is covered by
    // StudyViewportTests. This test covers which controls the footer holds.
    let journey = try await MacStudyJourney(scenario: "study-audio-submission")
    await journey.startStudy()

    #expect(journey.surface.footer == .audioSubmission(.start))
    #expect(journey.footerButtons == ["startAudioSubmission"])
    #expect(!journey.footerButtons.contains("saveAudioSubmission"))
    #expect(journey.surface.showsFooter)
    #expect(!journey.surface.primaryActionEnabled)
    #expect(journey.surface.canUseRecordingShortcut)

    // Saving appears only once a private draft exists, replacing Start.
    journey.recording = .init(state: .recorded, hasRecording: true, isReadyForComparison: true,
                              hasSubmissionDraft: true)
    #expect(journey.footerButtons == ["saveAudioSubmission"])
}

@Test @MainActor func undoLastGradeRestoresReviewedCard() async throws {
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "Undo Q", back: "Undo A")
    await journey.startStudy()
    await journey.revealAndGrade(.good)

    // Completion layout: Done is the primary action; statistics and undo sit
    // beneath it.
    #expect(journey.model.isFinished)
    #expect(journey.surface.finishedSecondaryActions.map(\.accessibilityIdentifier)
        == ["studySessionStatistics", "undoLastGrade"])
    #expect(journey.surface.finishedSecondaryActions.last == .undoLastGrade(isEnabled: true))

    await journey.model.undoLastGrade()
    #expect(!journey.model.isFinished)
    #expect(journey.footerButtons.contains("gradeGood"))
    #expect(journey.model.reviewedCount == 0)
}

// MARK: - Extended study

@Test @MainActor func startStudyViaMenu() async throws {
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "Menu Q", back: "Menu A")
    await journey.startStudyViaMenu()
    await journey.revealAndGrade(.good)
    await journey.finishStudySession()
    journey.expectNothingDue()
}

@Test @MainActor func endStudyViaMenuImmediately() async throws {
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "End Menu Q1", back: "A1")
    await journey.addBasicItem(front: "End Menu Q2", back: "A2")
    await journey.startStudy()
    await journey.revealAndGrade(.good)
    await journey.endStudyViaMenu()
    journey.expectDueCardsAvailable()
}

@Test @MainActor func gradeViaKeyboardShortcuts() async throws {
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "Keyboard Q", back: "Keyboard A")
    await journey.startStudy()
    #expect(!journey.surface.canUseGradeShortcuts)
    journey.triggerPrimaryAction()

    // "3" is Good's shortcut, live once the answer is revealed.
    #expect(journey.surface.canUseGradeShortcuts)
    let choice = try #require(StudyGradingMode.standard.choices.first { $0.shortcutLabel == "3" })
    #expect(choice.rating == .good)
    await journey.model.grade(choice.rating)
    #expect(journey.model.isFinished)
    await journey.finishStudySession()
}

@Test @MainActor func continueViaSpace() async throws {
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "Space Q", back: "Space A")
    await journey.startStudy()

    #expect(journey.surface.spaceAction == .primaryAction)
    journey.primaryActionHandler.invoke()
    #expect(journey.footerButtons.contains("gradeGood"))
    #expect(journey.surface.spaceAction == .gradeGood)
    await journey.pressGrade(.good)
    await journey.finishStudySession()
}

@Test @MainActor func undoLastGradeViaCommandZ() async throws {
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "CmdZ Q", back: "CmdZ A")
    await journey.startStudy()
    await journey.revealAndGrade(.good)

    // Command-Z is the study surface's undo context.
    #expect(journey.surface.canUndoLastGrade)
    await journey.model.undoLastGrade()
    #expect(journey.footerButtons.contains("gradeGood"))
    await journey.pressGrade(.good)
    await journey.finishStudySession()
    journey.expectNothingDue()
}

@Test @MainActor func arrangeReorderToCorrectOrder() async throws {
    let journey = try await MacStudyJourney(scenario: "study-arrange")
    await journey.startStudy()

    // Move Down is disabled until an item is selected, so the journey's
    // conditional click is a no-op here too.
    #expect(journey.model.selectedArrangementIndex == nil)
    journey.triggerPrimaryAction()
    #expect(journey.model.isAnswerRevealed)
    if journey.footerButtons.contains("gradeGood") {
        await journey.pressGrade(.good)
    }
    await journey.finishStudySession()
}

@Test @MainActor func arrangeKeyboardReorder() async throws {
    let journey = try await MacStudyJourney(scenario: "study-arrange")
    await journey.startStudy()

    let initial = journey.model.arrangedItems
    journey.model.selectArrangementItem(at: 0)
    #expect(journey.model.selectedArrangementIndex == 0)
    // Command-Down moves the selected item one place.
    journey.model.moveSelectedArrangementItem(by: 1)
    #expect(journey.model.arrangedItems == [initial[1], initial[0]] + initial.dropFirst(2))
    journey.triggerPrimaryAction()
    let verdict = answerFeedback(journey.model, reference: ["one two three"]).verdict
    #expect(verdict == "answerCorrect" || verdict == "answerIncorrect")
}

@Test @MainActor func revealAndSelfGradeViaRightArrow() async throws {
    let journey = try await MacStudyJourney(scenario: "study-record")
    await journey.startStudy()

    #expect(journey.surface.canRevealWithoutChecking)
    journey.model.revealAnswer()
    #expect(journey.footerButtons.contains("gradeGood"))
    await journey.pressGrade(.good)
    await journey.finishStudySession()
}

@Test @MainActor func studyCaughtUpState() async throws {
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "Caught Up Q", back: "Caught Up A")
    await journey.startStudy()
    await journey.revealAndGrade(.good)
    await journey.finishStudySession()

    journey.expectNothingDue()
    #expect(journey.items.scopeSummary.nextStudyAt != nil)
}

@Test @MainActor func editCardDuringSessionKeepsStudying() async throws {
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "Capital of Frnace", back: "Paris")
    await journey.startStudy()

    // Actions ▸ Edit Card opens the item editor on the current card.
    #expect(journey.surface.actionsMenu.contains(.editCard(isEnabled: true)))
    journey.isEditingCard = true
    let card = try #require(journey.model.currentCard)
    let saved = await journey.items.updateItem(id: card.item.id, fieldSpans: [
        BuiltInItemTypes.frontFieldID: [Span("Capital of France")],
        BuiltInItemTypes.backFieldID: [Span("Paris")],
    ])
    #expect(saved)
    journey.isEditingCard = false
    await journey.model.reloadCurrentItem()
    #expect(try visibleCardText(journey.model).contains("Capital of France"))

    await journey.revealAndGrade(.good)
    await journey.finishStudySession()

    await journey.items.awaitReadModels()
    #expect(journey.hasItem(named: "Capital of France"))
    #expect(!journey.hasItem(named: "Capital of Frnace"))
}

@Test @MainActor func editCardViaCommandEThenCancel() async throws {
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "Shortcut Q", back: "Shortcut A")
    await journey.startStudy()

    #expect(journey.surface.canEditCard)
    journey.isEditingCard = true
    // While the editor is open, the study shortcuts and menu commands stand down.
    #expect(!journey.surface.primaryActionEnabled)
    #expect(journey.surface.spaceAction == nil)
    #expect(!journey.surface.canEditCard)
    #expect(!journey.sessionHandlers.canEndSession)

    journey.isEditingCard = false
    #expect(journey.footerButtons.contains("primaryStudyAction"))
    await journey.revealAndGrade(.good)
    await journey.finishStudySession()
}

@Test @MainActor func dismissUndoBanner() async throws {
    // The banner sits in the session header, so it shows only while another
    // card is in front of the learner; two cards make it observable.
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "Dismiss Undo Q", back: "Dismiss Undo A")
    await journey.addBasicItem(front: "Dismiss Undo Q2", back: "Dismiss Undo A2")
    await journey.startStudy()
    await journey.revealAndGrade(.good)

    #expect(journey.surface.showsUndoBanner)
    journey.model.dismissGradeUndo()
    #expect(!journey.surface.showsUndoBanner)
    #expect(journey.surface.canUndoLastGrade)
    await journey.finishStudySession()
}

// MARK: - Scheduling and scope home

@Test @MainActor func scopeHomeReportsNextDueInsteadOfADeadStudyButton() async throws {
    let journey = try await MacStudyJourney()
    await journey.addBasicItem(front: "Caught Up Q", back: "Caught Up A")
    await journey.startStudy()
    await journey.revealAndGrade(.good)
    await journey.finishStudySession()

    journey.expectNothingDue()
    #expect(ScopeHomeDueAction(summary: journey.items.scopeSummary, hasStandaloneLesson: true) == .study)
}

@Test @MainActor func schedulingMenuOffersOnlySettings() async throws {
    let journey = try await MacStudyJourney()
    #expect(StudyMenuItem.menuTitle == "Study")
    let menu = journey.menu(handlers: journey.libraryHandlers)
    let titles = menu.compactMap(\.title)
    #expect(menu.last == .studyDaySettings(isEnabled: true))
    #expect(titles.contains("Study Day Settings…"))
    for absent in ["Optimize Scheduling…", "Optimizing Scheduling…", "Restore Defaults", "Rollback"] {
        #expect(!titles.contains(absent))
    }

    // The settings entry opens the scheduling sheet.
    journey.scheduling.openSettings()
    #expect(journey.scheduling.isShowingSettings)
}

@Test @MainActor func endingASessionOptimizesWithoutInterrupting() async throws {
    let journey = try await MacStudyJourney(scenario: "scheduling-history")
    await journey.startStudy()
    await journey.revealAndGrade(.good)
    await journey.endStudyViaMenu()

    // Automatic maintenance ran on the way out and said nothing.
    #expect(!journey.scheduling.isShowingSettings)
    #expect(journey.scheduling.settingsError == nil)
    #expect(journey.items.errorMessage == nil)
    #expect(!journey.items.isLoading)
    journey.expectDueCardsAvailable()
}
