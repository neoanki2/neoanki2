import Foundation
import NeoAnkiCore
import NeoAnkiFeatures
import Testing
@testable import NeoAnkiMobile

// The typed field that StudySessionView and StudyExerciseControls focus as a
// card appears (raising the iPhone keyboard), read from the shared
// presentation the views render. Focus itself needs a running app.

@MainActor
@Suite struct IOSTypedResponseFocusJourneyTests {
    private typealias Focus = StudySessionPresentation.TypedResponseFocus
    private typealias Field = StudySessionPresentation.TypedResponseField

    private func focus(_ session: StudyFeatureModel, isCovered: Bool = false) -> Focus? {
        StudySessionPresentation(session: session).typedResponseFocus(isCovered: isCovered)
    }

    @Test func typeAnswerFieldIsFocusedOnEveryArrivalButNotUnderASheetOrAfterReveal() async throws {
        let journey = try await MobileJourneyLibrary(seed: MobileRedesignFixture.seedAnswerReview)
        defer { journey.cleanup() }
        let session = try await journey.study()
        let card = try #require(session.currentCard)
        let answerField = Focus(cardID: card.id, field: .answer)

        // The first card of the session lands in the answer field.
        #expect(focus(session) == answerField)
        // Edit Current Item, Read Full Card, or an alert over the card keeps
        // the keyboard out of their way; closing them focuses the card again.
        #expect(focus(session, isCovered: true) == nil)
        #expect(focus(session) == answerField)
        // Typing does not re-request focus.
        session.updateTypedAnswer("They canceled")
        #expect(focus(session) == answerField)

        // Once checked, nothing is focused, so grading never types into a field.
        session.performPrimaryAction()
        #expect(session.isAnswerRevealed)
        #expect(focus(session) == nil)

        // The Again card is presented again: the field is focused again.
        await session.grade(.again)
        #expect(!session.isAnswerRevealed)
        #expect(focus(session) == answerField)

        // Undo returns to the card revealed, to grade it again, so the
        // keyboard stays down.
        session.performPrimaryAction()
        await session.grade(.good)
        #expect(session.isComplete)
        #expect(focus(session) == nil)
        await session.undoLastGrade()
        #expect(session.currentCard?.id == card.id)
        #expect(session.isAnswerRevealed)
        #expect(focus(session) == nil)
    }

    @Test func showAnswerCardsRequestNoFocus() async throws {
        let journey = try await MobileJourneyLibrary()
        defer { journey.cleanup() }
        try await journey.addBasicItem(front: "Basic prompt", back: "Basic answer")
        let session = try await journey.study()
        #expect(session.currentCard != nil)
        #expect(focus(session) == nil)
    }

    @Test func typedExercisesFocusTheirFirstFieldAndChoiceExercisesNone() async throws {
        let modes: [(String, Field?)] = [("target", .exerciseTarget(0)), ("replacement", .exerciseTarget(0)),
                                         ("rewrite", .answer), ("choose", nil)]
        for (mode, expected) in modes {
            let journey = try await MobileJourneyLibrary { try await MobileGrammarExerciseFixture.seed(mode: mode, library: $0) }
            defer { journey.cleanup() }
            let session = try await journey.study()
            let card = try #require(session.currentCard)
            #expect(card.studyExercise != nil)
            #expect((card.standaloneStudyExercise == nil) == (mode == "rewrite"))
            #expect(focus(session)?.field == expected, "\(mode)")
            #expect(focus(session)?.cardID == (expected == nil ? nil : card.id), "\(mode)")
            #expect(focus(session, isCovered: true) == nil, "\(mode)")

            if mode == "target" {
                // A draft from the old No word toggle still lets the learner type.
                session.updateExerciseTarget(0, value: "")
                #expect(focus(session)?.field == .exerciseTarget(0))
                session.updateExerciseTarget(0, value: nil)
                #expect(focus(session)?.field == .exerciseTarget(0))
            }
            if mode != "choose" {
                session.submitTypedAnswer()
                #expect(session.isAnswerRevealed, "\(mode)")
                #expect(focus(session) == nil, "\(mode)")
            }
        }
    }
}
