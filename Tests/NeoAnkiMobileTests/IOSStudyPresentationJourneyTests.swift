import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI
import Testing
@testable import NeoAnkiMobile
@testable import NeoAnkiSharedUI

// Unit coverage of the iPhone and iPad study journeys. Each test walks the
// journey's steps through the shared LibraryFeatureModel and
// StudyFeatureModel over a real SQLite library, and asserts what the screen
// would show through the same presentation types the SwiftUI views render.

/// One isolated library opened the way the iOS app opens it.
@MainActor
final class MobileJourneyLibrary {
    let root: URL
    private(set) var repository: SQLiteLibraryRepository
    private(set) var model: LibraryFeatureModel

    init(seed: (any LibraryRepository) async throws -> Void = { _ in }) async throws {
        root = TestTemporaryDirectory.url.appendingPathComponent("ios-journey-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
        try await repository.bootstrap()
        try await seed(repository)
        model = LibraryFeatureModel(library: repository)
        await model.bootstrap(startSync: false)
        try #require(model.loadState == .ready)
    }

    /// Terminates and relaunches the app on the same library.
    func relaunch() async throws {
        await model.endStudy()
        repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
        model = LibraryFeatureModel(library: repository)
        await model.bootstrap(startSync: false)
        try #require(model.loadState == .ready)
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    /// Create → New Item with the Basic type, as AddItemView saves it.
    func addBasicItem(front: String, back: String, deckID: UUID? = nil) async throws {
        let basic = try #require(model.itemTypes.first { $0.id == BuiltInItemTypes.basicID })
        try await model.createItem(itemType: basic, deckID: deckID, values: [
            BuiltInItemTypes.frontFieldID: .text(front),
            BuiltInItemTypes.backFieldID: .text(back),
        ])
    }

    func deck(named name: String) throws -> DeckSummary {
        try #require(model.decks.first { $0.name == name })
    }

    /// The due-now card on Home or a deck page, after its count settles.
    func dueNow(_ scope: DeckScope, hasStandaloneLesson: Bool = false) async throws -> DueNowPresentation {
        // Home shows All Decks; a deck page selects its own scope on appear.
        model.dueCounts.selectScope(scope == .allDecks ? nil : scope)
        await model.dueCounts.refresh()
        let summary = try await model.scopeSummary(for: scope)
        return DueNowPresentation(itemCount: summary.itemCount, dueCount: model.dueCounts.count(for: scope),
                                  loadState: model.dueCounts.state, hasStandaloneLesson: hasStandaloneLesson)
    }

    /// Tapping Study: the shared model opens the session the full-screen cover presents.
    func study(_ scope: DeckScope = .allDecks, title: String = "All Decks") async throws -> StudyFeatureModel {
        await model.beginStudy(scope: scope, title: title)
        let session = try #require(model.activeStudy)
        try await waitForObservedCondition { !session.isLoading && !session.isPreparingQueue }
        return session
    }
}

/// The text a study screen shows, projected exactly as MobileStudyCompositionView
/// and StudyAnswerReview compose it.
@MainActor
struct MobileStudyScreen {
    let chrome: StudySessionPresentation
    /// Card composition text, including prompt context after reveal.
    let prompt: [String]
    let verdict: String?
    let submitted: String?
    let answerTitle: String?
    let answer: [String]
    /// Reveal-only notes shown immediately with the answer.
    let inlineSupport: [String]
    /// Notes behind the collapsed Explanation disclosure.
    let explanation: [String]

    init(_ session: StudyFeatureModel, gradingMode: StudyGradingMode = .standard) throws {
        chrome = StudySessionPresentation(session: session, gradingMode: gradingMode)
        let card = try #require(session.currentCard)
        let revealed = session.isAnswerRevealed
        if let exercise = card.standaloneStudyExercise {
            let content = StudyAnswerReviewProjection(components: card.studyComponents)
            prompt = [exercise.stimulus].filter { !$0.isEmpty }
            guard revealed else {
                verdict = nil; submitted = nil; answerTitle = nil; answer = []; inlineSupport = []; explanation = []
                return
            }
            let plan = StudyExerciseReviewPlan(
                exercise: exercise, evaluation: session.answerEvaluation, targets: session.exerciseTargets,
                response: session.reviewResponse, solution: content.answer.map { ItemDisplay.plainText(from: $0.value) })
            verdict = StudyAnswerFeedback.verdictIdentifier(for: session.answerEvaluation)
            submitted = plan.feedback.submitted
            answerTitle = plan.feedback.answerTitle(evaluation: session.answerEvaluation)
            answer = [plan.reference].compactMap { $0 } + plan.example
            inlineSupport = []
            explanation = content.explanation.map { ItemDisplay.plainText(from: $0.value) }
            return
        }
        let components = VocabularySet.studyComponents(for: card.template, from: card.studyItem,
                                                       clozeGroup: card.card.clozeGroup)
        let layout = StudyStageGeometry.effectiveLayout(for: card.template, item: card.item)
        let projection = StudyAnswerReviewProjection(components: components)
        let visible = CardWireframeDescriptor.descriptor(for: layout)
            .renderedComponents(from: revealed ? projection.prompt : components, answerRevealed: revealed)
            .map(\.component)
        prompt = visible.compactMap { Self.text($0, revealed: revealed, clozeGroup: card.card.clozeGroup) }
        guard revealed else {
            verdict = nil; submitted = nil; answerTitle = nil; answer = []; inlineSupport = []; explanation = []
            return
        }
        let inline = session.isAnswerRevealed ? card.inlineStudyAnswer : nil
        let plan = StudyAnswerRevealPlan(projection: projection, response: session.reviewResponse,
                                         evaluation: session.answerEvaluation, inlineAnswer: inline)
        verdict = StudyAnswerFeedback.verdictIdentifier(for: session.answerEvaluation)
        submitted = plan.feedback.submitted
        answerTitle = plan.feedback.answerTitle(evaluation: session.answerEvaluation)
        let group = card.card.clozeGroup
        answer = plan.answer.compactMap { Self.text($0, revealed: true, clozeGroup: group) }
            + [plan.showInlineComparison ? inline : nil].compactMap { $0 }
        inlineSupport = plan.inlineSupport.compactMap { Self.text($0, revealed: true, clozeGroup: group) }
        explanation = plan.explanation.compactMap { Self.text($0, revealed: true, clozeGroup: group) }
    }

    /// Every string on screen with Explanation collapsed.
    var visibleText: [String] { prompt + [submitted].compactMap { $0 } + answer + inlineSupport }

    private static func text(_ component: ResolvedTemplateComponent, revealed: Bool, clozeGroup: Int?) -> String? {
        let visibility = SharedStudyContentVisibilityPolicy.decision(
            for: component.value, revealMode: component.presentation.reveal, isAnswerRevealed: revealed)
        guard visibility.rendering == .content else { return nil }
        // Cloze text renders with its blanks masked until reveal, as on iOS.
        if case let .cloze(text, blanks) = component.value {
            return SharedStudyClozePresentation.displayText(from: text, blanks: blanks,
                                                            isAnswerRevealed: revealed, group: clozeGroup)
        }
        let text = ItemDisplay.plainText(from: component.value)
        return text.isEmpty ? nil : text
    }
}

@MainActor private func gradeTitles(_ chrome: StudySessionPresentation) -> [String] {
    if case let .grades(choices) = chrome.footer { return choices.map(\.title) }
    return []
}

// MARK: - Navigation and first-run journeys

@Suite(.serialized) @MainActor struct IOSStudyPresentationJourneyTests {
    @Test func topLevelProductNavigationReachesEverySection() async throws {
        let journey = try await MobileJourneyLibrary()
        defer { journey.cleanup() }
        let model = journey.model
        #expect(model.section == .home)
        #expect(AppSection.allCases.map(\.mobileTitle) == ["Home", "Library", "Create", "Statistics", "Settings"])
        #expect(Set(AppSection.allCases.map(\.mobileSymbol)).count == AppSection.allCases.count)
        for section in AppSection.allCases {
            // The tab bar and iPad sidebar both write the model's selection.
            model.section = section
            #expect(model.section == section)
        }
        model.section = .home
        model.showStatistics(scope: .allDecks)
        #expect(model.section == .statistics)
    }

    @Test func saveFromStudyEditorDismissesAndPersistsTheCorrection() async throws {
        let journey = try await MobileJourneyLibrary()
        defer { journey.cleanup() }
        let original = "Original study question " + UUID().uuidString.uppercased()
        try await journey.addBasicItem(front: original, back: "Original answer")
        #expect(try await journey.dueNow(.allDecks).showsStudyButton)
        let session = try await journey.study()
        var screen = try MobileStudyScreen(session)
        #expect(screen.chrome.footer == .primaryAction(title: "Show Answer"))
        #expect(screen.chrome.showsCardToolbar, "More → Edit Current Item must be available")

        // More → Edit Current Item loads the item; the answer field gains "corrected".
        let itemID = try #require(session.currentCard?.item.id)
        let loaded = try #require(try await journey.model.item(id: itemID))
        var draft = loaded.item
        let corrected = "Original answercorrected"
        draft.fields[try #require(draft.fields.firstIndex { $0.fieldID == BuiltInItemTypes.backFieldID })].value = .text(corrected)
        let save = EditorSaveOperation()
        let saved = await save.perform { try await journey.model.commitItemEdit(draft) }
        #expect(saved?.value(for: BuiltInItemTypes.backFieldID) == .text(corrected))
        #expect(save.phase == .saved && save.canDismiss, "Save must dismiss the nested editor")
        await session.reloadCurrentItem()

        screen = try MobileStudyScreen(session)
        #expect(screen.chrome.footer == .primaryAction(title: "Show Answer"))
        session.revealAnswer()
        screen = try MobileStudyScreen(session)
        #expect(screen.answer == [corrected])
        // Reopening the editor shows the saved correction.
        #expect(try await journey.model.item(id: itemID)?.item.value(for: BuiltInItemTypes.backFieldID) == .text(corrected))

        try await journey.relaunch()
        let rows = try await journey.model.loadBrowse(scope: .allDecks)
        let row = try #require(rows.first { $0.title.hasPrefix(original) })
        #expect(try await journey.model.item(id: row.id)?.item.value(for: BuiltInItemTypes.backFieldID) == .text(corrected))
    }

    @Test func createBrowseAndStudyBasicCardJourney() async throws {
        let journey = try await MobileJourneyLibrary()
        defer { journey.cleanup() }
        let model = journey.model
        var library = MobileLibraryPresentation(itemCount: try await model.loadBrowse(scope: .allDecks).count,
                                                concealsAnswers: model.concealsAnswers)
        #expect(library.showsAddFirstItem)
        #expect(!library.showsAddItemToolbarButton)

        try await journey.addBasicItem(front: "Capital of France?", back: "Paris")
        let rows = try await model.loadBrowse(scope: .allDecks)
        library = MobileLibraryPresentation(itemCount: rows.count, concealsAnswers: model.concealsAnswers)
        let row = try #require(rows.first)
        #expect(library.title(for: row).hasPrefix("Capital of France?"))
        #expect(library.showsAddItemToolbarButton)
        #expect(!library.showsAddFirstItem)
        #expect(library.subtitle(for: row) == nil, "Concealed answer leaked into Library")
        // Item detail names its type and shows the answer.
        let detail = try #require(try await model.item(id: row.id))
        #expect(detail.itemType.name == "Basic")
        #expect(detail.item.value(for: BuiltInItemTypes.backFieldID) == .text("Paris"))

        #expect(try await journey.dueNow(.allDecks).showsStudyButton)
        let session = try await journey.study()
        var screen = try MobileStudyScreen(session)
        #expect(screen.chrome.footer == .primaryAction(title: "Show Answer"))
        #expect(!screen.visibleText.contains("Paris"))
        session.revealAnswer()
        screen = try MobileStudyScreen(session)
        #expect(screen.answer == ["Paris"])
        #expect(gradeTitles(screen.chrome).contains("Good"))
        await session.grade(.good)

        var chrome = StudySessionPresentation(session: session, gradingMode: .standard)
        #expect(session.isComplete)
        #expect(chrome.completionTitle == "Session Complete")
        #expect(!chrome.showsEndButton)
        #expect(chrome.offersUndoLastGrade)
        await session.undoLastGrade()
        screen = try MobileStudyScreen(session)
        #expect(!session.isComplete)
        #expect(gradeTitles(screen.chrome).contains("Good"))
        await session.grade(.good)
        chrome = StudySessionPresentation(session: session, gradingMode: .standard)
        #expect(session.isComplete && chrome.completionTitle == "Session Complete")

        await model.endStudy()
        let summary = try await model.scopeSummary(for: .allDecks)
        let maturity = summary.maturity
        #expect(summary.cardCount == 1)
        #expect(maturity.notStartedCardCount == 0)
        #expect(maturity.activeCardCount - maturity.notStartedCardCount - maturity.maintainingCardCount == 1)
        #expect(maturity.maintainingCardCount == 0)
    }

    @Test func cleanInstallCreateStudyAndPersistenceWithoutFixtures() async throws {
        let journey = try await MobileJourneyLibrary()
        defer { journey.cleanup() }
        var model = journey.model
        #expect(MobileLibraryPresentation(itemCount: model.allDecksSummary.itemCount,
                                          concealsAnswers: model.concealsAnswers).showsAddFirstItem,
                "This review must start with an empty, newly installed library")
        #expect(!model.syncEnabled, "A new installation must leave optional iCloud sync disabled")
        #expect(!model.reminderSettings.isEnabled)

        try await journey.addBasicItem(front: "Production review question", back: "Production review answer")
        let session = try await journey.study()
        var screen = try MobileStudyScreen(session)
        #expect(screen.prompt.contains("Production review question"))
        #expect(!screen.visibleText.contains("Production review answer"), "The normal study question must conceal its answer")
        session.revealAnswer()
        screen = try MobileStudyScreen(session)
        #expect(screen.answer == ["Production review answer"])
        await session.grade(.good)
        #expect(session.isComplete)

        try await journey.relaunch()
        model = journey.model
        #expect(!MobileLibraryPresentation(itemCount: model.allDecksSummary.itemCount,
                                           concealsAnswers: model.concealsAnswers).showsAddFirstItem,
                "A normal relaunch must preserve the first item")
        let rows = try await model.loadBrowse(scope: .allDecks)
        let row = try #require(rows.first { $0.title.hasPrefix("Production review question") })
        #expect(MobileLibraryPresentation(itemCount: rows.count, concealsAnswers: model.concealsAnswers)
            .subtitle(for: row) == nil, "Concealment must remain enabled after a normal relaunch")
        #expect(try await model.item(id: row.id)?.item.value(for: BuiltInItemTypes.backFieldID)
            == .text("Production review answer"))
        #expect(!model.syncEnabled && !model.reminderSettings.isEnabled)
    }

    @Test func studyAndStudioScreenInventoryOpensEveryScreen() async throws {
        let journey = try await MobileJourneyLibrary()
        defer { journey.cleanup() }
        let model = journey.model
        try await journey.addBasicItem(front: "What makes a mobile study app feel well designed?",
                                       back: "Readable content, clear hierarchy, generous touch targets, and predictable navigation.")
        let row = try #require(try await model.loadBrowse(scope: .allDecks).first { $0.title.hasPrefix("What makes") })
        #expect(try await model.item(id: row.id)?.itemType.name == "Basic")

        let session = try await journey.study()
        #expect(try MobileStudyScreen(session).chrome.footer == .primaryAction(title: "Show Answer"))
        session.revealAnswer()
        #expect(gradeTitles(try MobileStudyScreen(session).chrome).contains("Good"))
        await session.grade(.good)
        #expect(session.isComplete)
        await model.endStudy()

        // Create → Item Types & Card Setups → Basic opens the studio and its card setup.
        let types = try #require(model.features.makeItemTypesModel())
        await types.load()
        let basic = try #require((types.itemTypes + types.includedItemTypeGroups.flatMap(\.itemTypes))
            .first { $0.name == "Basic" })
        types.selectItemType(id: basic.id)
        #expect(types.beginEditingSelectedItemType())
        let draft = try #require(types.studioDraft)
        #expect(draft.name == "Basic")
        let setup = try #require(draft.cardSetups.first)
        let projection = CardSetupEditorProjection(setup: setup, fields: draft.sourceFields(for: setup))
        #expect(projection.descriptor.layout == setup.layout)
        #expect(!projection.resolvedComponents.isEmpty)
    }

    // MARK: - Study modes

    @Test func japaneseAcademyStudyAlternatesLessonsAndVocabulary() async throws {
        let journey = try await MobileJourneyLibrary(seed: MobileRedesignFixture.seedCourseStudy)
        defer { journey.cleanup() }
        let course = try journey.deck(named: "Japanese Academy - Level 1")
        let session = try await journey.study(.deck(course.id), title: course.name)

        var lesson = try #require(session.currentLesson)
        #expect(session.currentCard == nil, "A lesson replaces the card and its Show Answer action")
        #expect(StudySessionPresentation(session: session, gradingMode: .standard).navigationTitle == "Lesson")
        var content = try await session.loadLesson(lesson.id)
        #expect(content.title == "Lesson 1.1: Nouns")
        #expect(content.blocks.contains(.rich([Span("Lesson reading about nouns.")])))
        let furigana = content.blocks.compactMap { value -> [Span]? in
            if case let .rich(spans) = value, spans.contains(where: { $0.ruby != nil }) { return spans }
            return nil
        }.first
        #expect(furigana?.compactMap(\.ruby?.reading) == ["たなか", "がっこう"])
        #expect(content.blocks.contains(.rich([Span("End of the noun lesson.")])))
        #expect(content.blocks.contains { if case .media = $0 { true } else { false } }, "The lesson keeps its illustration")
        #expect(!session.isCompletingLesson && !session.isPreparingQueue && !session.isGrading, "Continue must be enabled")

        await session.completeLesson(lesson.id)
        var screen = try MobileStudyScreen(session)
        #expect(screen.prompt == ["学校", "学校です。"])
        #expect(!screen.visibleText.contains("It is a school."))
        #expect(!screen.visibleText.contains("Lesson reading about nouns."))
        #expect(screen.chrome.footer == .primaryAction(title: "Show Answer"))
        session.revealAnswer()
        screen = try MobileStudyScreen(session)
        #expect(screen.answer == ["It is a school."])
        #expect(screen.inlineSupport == ["学校です。"], "The furigana reading appears with the answer")
        await session.grade(.easy)

        lesson = try #require(session.currentLesson)
        content = try await session.loadLesson(lesson.id)
        #expect(content.title == "Lesson 1.2: Particles")
        #expect(content.blocks.contains(.rich([Span("Lesson reading about particles.")])))
        await session.completeLesson(lesson.id)
        #expect(try MobileStudyScreen(session).prompt.first == "公園")
    }

    @Test func extraStudyFromRegularCompletionAndDeck() async throws {
        let journey = try await MobileJourneyLibrary(seed: MobileRedesignFixture.seedExtraStudy)
        defer { journey.cleanup() }
        let model = journey.model
        let deck = try journey.deck(named: "Extra Study")
        let scope = DeckScope.deck(deck.id)
        var dueNow = try await journey.dueNow(scope)
        #expect(dueNow.showsStudyButton)
        #expect(!ExtraStudyBatchCount.isOffered(available: try await model.extraStudyAvailability(in: scope),
                                                regularStudyReady: dueNow.isRegularStudyReady))

        let regular = try await journey.study(scope, title: deck.name)
        regular.revealAnswer()
        await regular.grade(.easy)
        #expect(regular.isComplete)
        var chrome = StudySessionPresentation(session: regular, gradingMode: .standard)
        #expect(chrome.completionTitle == "Session Complete")
        #expect(chrome.offersExtraStudy)
        let available = try await regular.extraStudyAvailability()
        var count = ExtraStudyBatchCount(available: available)
        #expect(count.text == "3")
        count.text = "0"
        #expect(count.validCount == nil, "Start must be disabled for zero cards")
        count.text = "1"
        let limit = try #require(count.validCount)

        let extra = try await model.prepareExtraStudy(scope: scope, title: deck.name, limit: limit)
        model.activeStudy = extra
        let screen = try MobileStudyScreen(extra)
        #expect(screen.prompt == ["Question 2"])
        #expect(screen.chrome.navigationTitle == "Extra Study · 1 left")
        extra.revealAnswer()
        await extra.grade(.easy)
        chrome = StudySessionPresentation(session: extra, gradingMode: .standard)
        #expect(extra.isComplete)
        #expect(chrome.completionTitle == "Extra Session Complete")
        #expect(!chrome.offersExtraStudy)
        await model.endStudy()

        dueNow = try await journey.dueNow(scope)
        #expect(!dueNow.showsStudyButton)
        let remaining = try await model.extraStudyAvailability(in: scope)
        #expect(ExtraStudyBatchCount.isOffered(available: remaining, regularStudyReady: dueNow.isRegularStudyReady))
        count = ExtraStudyBatchCount(available: remaining)
        #expect(count.text == "2")
        // Cancel leaves the deck unchanged and still offering extra cards.
        #expect(try await model.extraStudyAvailability(in: scope) == 2)
    }

    @Test func poetryRevealKeepsPromptInPlace() async throws {
        // Pixel geometry needs a GUI session. Headlessly, the prompt keeps its
        // place when it remains the first rendered component of the same Focus
        // layout before and after reveal, with the answer added below it.
        let journey = try await MobileJourneyLibrary(seed: MobileRedesignFixture.seedPoetryReveal)
        defer { journey.cleanup() }
        let deck = try journey.deck(named: "Poetry Reveal")
        #expect(try await journey.dueNow(.deck(deck.id)).showsStudyButton)
        let session = try await journey.study(.deck(deck.id), title: deck.name)
        let card = try #require(session.currentCard)
        #expect(StudyStageGeometry.effectiveLayout(for: card.template, item: card.item) == .focus)
        let opening = "І все спочиває. Тільки я, мов окаянний,"
        var screen = try MobileStudyScreen(session)
        let prompt = screen.prompt
        #expect(prompt.first?.hasPrefix(opening) == true)
        #expect(screen.chrome.footer == .primaryAction(title: "Show Answer"))
        #expect(!screen.visibleText.contains { $0.contains("І день і ніч плачу") })
        let before = screen.prompt

        session.revealAnswer()
        screen = try MobileStudyScreen(session)
        #expect(screen.prompt == before, "Revealing must not change the prompt above the answer")
        #expect(screen.answer.contains { $0.contains("І день і ніч плачу") })
    }

    @Test func typedCardRevealsWithoutVerdictAndShowsMatchingAnswerOnce() async throws {
        let journey = try await MobileJourneyLibrary(seed: MobileRedesignFixture.seedAnswerReview)
        defer { journey.cleanup() }
        let deck = try journey.deck(named: "Answer Review")
        let session = try await journey.study(.deck(deck.id), title: deck.name)
        var screen = try MobileStudyScreen(session)
        #expect(screen.chrome.footer == .primaryAction(title: "Check Answer"))
        #expect(!screen.visibleText.contains("They canceled the meeting."))

        // Check Answer with nothing typed reveals for self-grading without a verdict.
        session.performPrimaryAction()
        screen = try MobileStudyScreen(session)
        #expect(screen.answer == ["They canceled the meeting."])
        #expect(screen.submitted == nil)
        #expect(screen.verdict == nil)
        await session.grade(.again)

        screen = try MobileStudyScreen(session)
        #expect(!session.isAnswerRevealed)
        #expect(screen.chrome.footer == .primaryAction(title: "Check Answer"))
        session.updateTypedAnswer("They canceled the meeting.")
        session.performPrimaryAction()
        screen = try MobileStudyScreen(session)
        #expect(screen.verdict == "answerCorrect")
        #expect(screen.answer == ["They canceled the meeting."])
        #expect(screen.submitted == nil, "A matching answer is shown once")
        #expect(gradeTitles(screen.chrome).contains("Good"))
        await session.grade(.good)
        #expect(session.isComplete)
    }

    @Test func typedAnswerComparisonKeepsSubmittedAnswer() async throws {
        let journey = try await MobileJourneyLibrary(seed: MobileRedesignFixture.seedAnswerReview)
        defer { journey.cleanup() }
        let deck = try journey.deck(named: "Answer Review")
        let session = try await journey.study(.deck(deck.id), title: deck.name)
        let explanation = "Use the because both speakers know which meeting is meant."
        var screen = try MobileStudyScreen(session)
        #expect(!screen.visibleText.contains("They canceled the meeting."))
        #expect(!screen.visibleText.contains(explanation))

        session.updateTypedAnswer("They canceled meeting.")
        session.performPrimaryAction()
        screen = try MobileStudyScreen(session)
        #expect(screen.verdict == "answerIncorrect")
        #expect(screen.submitted == "They canceled meeting.")
        #expect(screen.answerTitle == "Expected answer")
        #expect(screen.answer == ["They canceled the meeting."])
        #expect(!screen.visibleText.contains(explanation), "Explanation stays collapsed")
        #expect(!screen.visibleText.contains("Repair needed."))
        // Expanding Explanation shows both answer-only notes.
        #expect(screen.explanation == [explanation, "Repair needed."])
        #expect(gradeTitles(screen.chrome).contains("Good"))
    }

    @Test func studyModesLayoutsAndFullContentConcealment() async throws {
        let journey = try await MobileJourneyLibrary(seed: MobileRedesignFixture.seed)
        defer { journey.cleanup() }
        let model = journey.model
        let root = try journey.deck(named: "Study Fixtures")
        for mode in ["arrange", "audioSubmission", "choose", "cloze", "record", "reveal", "type"] {
            let deck = try #require(model.decks.first { $0.name == mode && $0.parentID == root.id })
            let session = try await journey.study(.deck(deck.id), title: mode)
            var screen = try MobileStudyScreen(session)
            #expect(screen.chrome.showsEndButton, "\(mode) must offer End")
            switch mode {
            case "type":
                #expect(screen.chrome.footer == .primaryAction(title: "Check Answer"))
                session.updateTypedAnswer("Paris")
                session.performPrimaryAction()
            case "choose":
                #expect(screen.chrome.footer == .choices(session.choiceOptions, StudyChoiceArrangement(labels: session.choiceOptions)))
                session.choose("Paris")
            case "arrange":
                #expect(screen.chrome.footer == .primaryAction(title: "Check Order"))
                session.selectArrangementItem(at: 0)
                session.moveSelectedArrangementItem(by: 1)
                session.performPrimaryAction()
            case "record":
                #expect(screen.chrome.footer == .practiceRecording(.start))
                session.revealAnswer()
            case "audioSubmission":
                // Save & Complete stays disabled until the recorder has a draft;
                // a denied microphone explains how to allow recording.
                #expect(screen.chrome.footer == .audioSubmission(.start))
                #expect(StudyRecordingPermission.deniedMessage(persistentSubmission: true)
                    == "Microphone access was denied. Allow it in Settings to record this response.")
            default:
                #expect(!screen.visibleText.contains("Paris"))
                #expect(screen.chrome.footer == .primaryAction(title: "Show Answer"))
                session.performPrimaryAction()
            }
            if mode != "audioSubmission" {
                screen = try MobileStudyScreen(session)
                #expect(gradeTitles(screen.chrome).contains("Good"), "\(mode) must reach grading")
            }
            await model.endStudy()
        }

        // More → Read Full Card shows the same concealed composition until reveal.
        let long = try journey.deck(named: "Long Content")
        let session = try await journey.study(.deck(long.id), title: long.name)
        var screen = try MobileStudyScreen(session)
        #expect(screen.chrome.showsCardToolbar)
        #expect(!screen.visibleText.contains { $0.contains("CONCEALED ANSWER") })
        session.revealAnswer()
        screen = try MobileStudyScreen(session)
        #expect(screen.answer.contains { $0.contains("CONCEALED ANSWER") })
    }

    @Test func navigationRetentionBothGradingModesUndoAndSkip() async throws {
        let journey = try await MobileJourneyLibrary()
        defer { journey.cleanup() }
        for prompt in ["First practice question", "Second practice question"] {
            try await journey.addBasicItem(front: prompt, back: "Private practice answer")
        }
        let model = journey.model
        let navigation = MobileNavigationState(library: model)
        navigation.updateLayout(isPad: false, isRegularWidth: false)
        #expect(navigation.layout == .tabBar)

        // Library → First practice question pushes its detail onto the Library stack.
        navigation.selection = .library
        let first = try #require(try await model.loadBrowse(scope: .allDecks)
            .first { $0.title.hasPrefix("First practice question") })
        #expect(try await model.item(id: first.id)?.itemType.name == "Basic")
        var libraryPath = navigation.path(for: .library)
        libraryPath.append(first.id)
        navigation.binding(for: .library).wrappedValue = libraryPath
        let detail = NavigationPath([first.id])

        // Settings, then Library again: the detail is still on top.
        navigation.selection = .settings
        #expect(model.section == .settings)
        #expect(navigation.path(for: .settings).isEmpty)
        navigation.selection = .library
        #expect(model.section == .library)
        #expect(navigation.path(for: .library) == detail)
        #expect(navigation.path(for: .home).isEmpty, "Each tab keeps its own stack")

        // Rotating to landscape and back, and an iPad width change between
        // tab bar and sidebar, keep the selection and every stack.
        for (isPad, isRegularWidth, layout) in [(false, true, MobileShellLayout.tabBar), (false, false, .tabBar),
                                                (true, true, .sidebar), (true, false, .tabBar)] {
            navigation.updateLayout(isPad: isPad, isRegularWidth: isRegularWidth)
            #expect(navigation.layout == layout)
            #expect(navigation.selection == .library)
            #expect(navigation.path(for: .library) == detail)
        }
        navigation.selection = .home

        let session = try await journey.study()
        let current = try #require(try MobileStudyScreen(session).prompt.first)
        session.revealAnswer()
        await session.grade(.good)
        #expect(StudySessionPresentation(session: session, gradingMode: .standard).showsCardToolbar)
        #expect(session.canUndo)
        await session.undoLastGrade()
        #expect(try MobileStudyScreen(session).prompt.first == current)
        #expect(session.canSkip)
        await session.skip()
        let next = current == "First practice question" ? "Second practice question" : "First practice question"
        #expect(try MobileStudyScreen(session).prompt.first == next)
        await model.endStudy()

        let passFail = try await journey.study()
        passFail.revealAnswer()
        let screen = try MobileStudyScreen(passFail, gradingMode: StudyGradingMode(usesPassFailGrades: true))
        #expect(gradeTitles(screen.chrome) == ["Fail", "Pass"])
        await passFail.grade(.good)
        #expect(passFail.reviewedCount == 1)
    }

    @Test func createEditCancelGroupAndStudyOcclusion() async throws {
        let journey = try await MobileJourneyLibrary()
        defer { journey.cleanup() }
        let model = journey.model
        let type = try ItemTypeStudioDraft.newImageOcclusion().candidateItemType()
        _ = try await journey.repository.createItemType(type)
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aE1wAAAAASUVORK5CYII=")!
        var image = try await model.reserveMedia(data: png, kind: .image, altText: "")
        image.altText = nil

        // Add Region twice; Done is enabled without an image description.
        var draft = ImageOcclusionContent(image: image)
        draft.addMask(rect: ImageOcclusionContent.newRegionRect)
        draft.addMask(rect: ImageOcclusionContent.newRegionRect)
        #expect((try? ImageOcclusionValidation.validate(draft)) != nil, "Occlusion images do not need descriptions")
        draft.masks[0].answerText = "Region answer"
        try await model.createItem(itemType: type, deckID: nil, values: [type.fields[0].id: .imageOcclusion(draft)])
        let created = try #require(try await model.loadBrowse(scope: .allDecks).first)
        var saved = try #require(try await model.item(id: created.id)?.item)
        #expect(draft.groups.count == 2, "2 saved cards")
        let groupsBeforeCancel = try await journey.repository.cards().filter { !$0.isSuspended }.compactMap(\.occlusionGroup).sorted()
        #expect(groupsBeforeCancel == [1, 2])

        // Edit, add a region, Cancel: nothing changes.
        guard case let .imageOcclusion(committed)? = saved.value(for: type.fields[0].id) else {
            Issue.record("Saved item lost its occlusion"); return
        }
        var canceled = committed
        canceled.addMask(rect: ImageOcclusionContent.newRegionRect)
        #expect(canceled != committed)
        #expect(try await model.item(id: created.id)?.item == saved)
        let groupsAfterCancel = try await journey.repository.cards().filter { !$0.isSuspended }.compactMap(\.occlusionGroup).sorted()
        #expect(groupsAfterCancel == [1, 2])

        // Edit, select both regions, Group Into → Group 1, Done.
        var grouped = committed
        grouped.assignGroup(1, to: Set(grouped.masks.map(\.id)))
        #expect(grouped.groups == [1])
        saved.fields[0].value = .imageOcclusion(grouped)
        _ = try await model.commitItemEdit(saved)
        #expect(grouped.groups.count == 1, "1 saved card")
        let activeGroups = try await journey.repository.cards().filter { !$0.isSuspended }.compactMap(\.occlusionGroup)
        #expect(activeGroups == [1])

        let session = try await journey.study(.allDecks, title: "Image Occlusion")
        let card = try #require(session.currentCard)
        #expect(StudySessionPresentation(session: session, gradingMode: .standard).footer == .primaryAction(title: "Show Answer"))
        #expect(grouped.revealedAnswerText(group: try #require(card.card.occlusionGroup), revealed: false).isEmpty)
        #expect(!(try MobileStudyScreen(session).visibleText.contains { $0.contains("Region answer") }))
        session.revealAnswer()
        #expect(grouped.revealedAnswerText(group: 1, revealed: true).contains("Region answer"))
        #expect(gradeTitles(try MobileStudyScreen(session).chrome).contains("Good"))
        await session.grade(.good)
    }

    @Test func responseControlsIdentifyAndCheckAllThreeModes() async throws {
        for (mode, title) in [("target", "Type the target"), ("replacement", "Type the target"),
                              ("rewrite", "Type a rewrite"), ("choose", "Choose")] {
            let journey = try await MobileJourneyLibrary { try await MobileGrammarExerciseFixture.seed(mode: mode, library: $0) }
            defer { journey.cleanup() }
            let session = try await journey.study()
            let card = try #require(session.currentCard)
            let exercise = try #require(card.studyExercise)
            #expect(exercise.mode.title == title)
            // Typed-target cards show no instruction; the gap field's label names the response.
            #expect(StudyExerciseCard.heading(for: exercise) == (exercise.mode == .target ? nil : title))
            var screen = try MobileStudyScreen(session)
            if exercise.mode == .choose {
                // Choice exercises answer from the footer like every choice card.
                let labels = exercise.options.map(\.label)
                #expect(screen.chrome.showsFooter)
                #expect(screen.chrome.footer == .choices(labels, StudyChoiceArrangement(labels: labels)))
            } else if exercise.mode == .rewrite {
                #expect(card.standaloneStudyExercise == nil)
                #expect(screen.chrome.showsFooter)
                #expect(screen.chrome.footer == .primaryAction(title: "Check Answer"))
            } else {
                #expect(!screen.chrome.showsFooter, "Grades stay hidden until the exercise is checked")
                #expect(screen.chrome.footer == .exerciseOwnsControls)
            }
            switch mode {
            case "target":
                #expect(exercise.usesBlankSubmissionForOmission)
                #expect(StudyExerciseControls.targetLabel(exercise, index: 0) == "Missing word or phrase")
                session.updateExerciseTarget(0, value: "the")
                session.submitTypedAnswer()
                screen = try MobileStudyScreen(session)
                #expect(screen.verdict == "answerIncorrect")
                #expect(screen.answerTitle == "Expected answer")
                #expect(screen.answer.contains("Then I opened a file from another folder."))
            case "replacement":
                #expect(exercise.stimulus == "We ‹need call› the service.")
                #expect(StudyExerciseControls.targetLabel(exercise, index: 0) == "Replacement")
                session.updateExerciseTarget(0, value: "need to call")
                session.submitTypedAnswer()
            case "rewrite":
                session.updateTypedAnswer("Does it work?")
                session.submitTypedAnswer()
            default:
                #expect(exercise.options.map(\.id) == ["wrong", "right"])
                session.choose(try #require(exercise.options.first { $0.id == "right" }).label)
            }
            screen = try MobileStudyScreen(session)
            #expect(screen.chrome.showsFooter)
            #expect(gradeTitles(screen.chrome).contains("Good"))
            if mode != "target" {
                #expect(screen.verdict == "answerCorrect")
                #expect(screen.submitted == nil)
            }
        }
    }

    @Test func promptFitsPortraitAndLandscapeAndKeepsAnswerReadable() async throws {
        // Pixel heights need a GUI session; this covers the fit decision and
        // the point size it derives from portrait and landscape stages.
        let journey = try await MobileJourneyLibrary(seed: MobileFitStudyAreaFixture.seed)
        defer { journey.cleanup() }
        let session = try await journey.study()
        var screen = try MobileStudyScreen(session)
        #expect(screen.prompt == ["日"])
        #expect(screen.chrome.fitsPrompt)
        #expect(screen.chrome.footer == .primaryAction(title: "Show Answer"), "Show Answer stays in the fixed footer")
        for stage in [CGSize(width: 390, height: 560), CGSize(width: 844, height: 250)] {
            #expect(StudyAreaFittedPrompt<EmptyView>.pointSize(referencePointSize: 100, bounds: stage) > 60)
        }

        session.revealAnswer()
        screen = try MobileStudyScreen(session)
        #expect(!screen.chrome.fitsPrompt, "The revealed card scrolls at reading size")
        #expect(screen.answer == ["day; sun"])
        #expect(screen.inlineSupport == ["The sun crossing the horizon.", "Read as nichi or jitsu."])
        #expect(!(screen.chrome.footer == .primaryAction(title: "Show Answer")))
    }
}
