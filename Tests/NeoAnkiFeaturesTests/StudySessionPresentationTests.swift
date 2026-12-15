import NeoAnkiCore
import NeoAnkiFeatures
import Testing

// The footer decision both study shells render: the Mac window and the
// iPhone/iPad screen show the same control set for the same state.

@MainActor
private func footer(
    _ response: ResponseMode,
    isExercise: Bool = false,
    revealed: Bool = false,
    completing: Bool = false,
    recording: StudySessionPresentation.Recording = .init(),
    gradingMode: StudyGradingMode = .standard
) -> StudySessionPresentation.Footer {
    StudySessionPresentation.footer(
        response: response, isExercise: isExercise, revealed: revealed,
        isCompletingSubmission: completing, recording: recording, gradingMode: gradingMode
    )
}

@Suite @MainActor struct StudySessionPresentationTests {
    @Test func primaryActionNamesWhatTheButtonChecks() {
        #expect(footer(.onYourOwn) == .primaryAction(title: "Show Answer"))
        #expect(footer(.type) == .primaryAction(title: "Check Answer"))
        #expect(footer(.choose) == .primaryAction(title: "Show Answer"),
                "Only a Choose card without usable options falls back to a reveal")
        #expect(footer(.arrange) == .primaryAction(title: "Check Order"))
        #expect(StudySessionPresentation.primaryActionTitle(for: .record) == "Reveal & Compare")
        #expect(footer(.type, isExercise: true) == .exerciseOwnsControls)
    }

    @Test func revealedCardsOfferTheGradingModesChoices() {
        #expect(footer(.onYourOwn, revealed: true) == .grades(StudyGradingMode.standard.choices))
        #expect(footer(.record, revealed: true, gradingMode: .passFail) == .grades(StudyGradingMode.passFail.choices))
        #expect(footer(.type, isExercise: true, revealed: true) == .grades(StudyGradingMode.standard.choices))
    }

    @Test func everyChoiceCardAnswersFromTheFooterUntilRevealed() {
        let notes = ["A", "B", "C", "D", "E", "F", "G"]
        let tiles = StudySessionPresentation.Footer.choices(notes, .tiles)
        #expect(StudySessionPresentation.footer(response: .choose, isExercise: false, revealed: false,
            isCompletingSubmission: false, recording: .init(), gradingMode: .standard, choices: notes) == tiles)
        // Standalone choice exercises use the same control instead of their own.
        #expect(StudySessionPresentation.footer(response: .choose, isExercise: true, revealed: false,
            isCompletingSubmission: false, recording: .init(), gradingMode: .standard, choices: notes) == tiles)
        #expect(StudySessionPresentation.footer(response: .choose, isExercise: true, revealed: true,
            isCompletingSubmission: false, recording: .init(), gradingMode: .standard, choices: notes)
            == .grades(StudyGradingMode.standard.choices))
    }

    @Test func choiceArrangementFollowsTheLabels() {
        #expect(StudyChoiceArrangement(labels: ["A", "B", "C", "D", "E", "F", "G"]) == .tiles)
        #expect(StudyChoiceArrangement(labels: ["Paris", "London"]) == .tiles)
        #expect(StudyChoiceArrangement(labels: ["to give up", "to take over", "to put off", "to look into"]) == .grid)
        // Fewer than four phrases read better stacked than in a half-empty grid.
        #expect(StudyChoiceArrangement(labels: ["to give up", "to take over"]) == .list)
        #expect(StudyChoiceArrangement(labels: ["I need a better version.", "I need better version."]) == .list)
        #expect(StudyChoiceArrangement(labels: ["one", "two", "three", "four\nlines"]) == .list)
        #expect(StudyChoiceArrangement(labels: ["one", "two", "three", String(repeating: "x", count: 33)]) == .list)
        #expect(StudyChoiceArrangement(labels: ["a", String(repeating: "x", count: 13)]) == .list)
    }

    @Test func practiceRecordingMovesFromStartToCompare() {
        #expect(footer(.record) == .practiceRecording(.start))
        #expect(footer(.record, recording: .init(state: .requestingPermission)) == .practiceRecording(.requestingPermission))
        #expect(footer(.record, recording: .init(state: .recording, hasRecording: true)) == .practiceRecording(.stop))
        let finished = StudySessionPresentation.Recording(state: .recorded, hasRecording: true, isReadyForComparison: true)
        #expect(footer(.record, recording: finished) == .practiceRecording(.compare))
        // A failed playback still leaves a recording to compare.
        let failed = StudySessionPresentation.Recording(state: .failed("x"), hasRecording: true, isReadyForComparison: true)
        #expect(footer(.record, recording: failed) == .practiceRecording(.compare))
        #expect(footer(.record, recording: .init(state: .failed("denied"))) == .practiceRecording(.start))
    }

    @Test func audioSubmissionSavesOnlyAFinishedDraftAndNeverGrades() {
        #expect(footer(.audioSubmission) == .audioSubmission(.start))
        #expect(footer(.audioSubmission, recording: .init(state: .requestingPermission))
            == .audioSubmission(.requestingPermission))
        #expect(footer(.audioSubmission, recording: .init(state: .recording, hasRecording: true))
            == .audioSubmission(.stop))
        let draft = StudySessionPresentation.Recording(
            state: .recorded, hasRecording: true, isReadyForComparison: true, hasSubmissionDraft: true
        )
        #expect(footer(.audioSubmission, recording: draft) == .audioSubmission(.save))
        #expect(footer(.audioSubmission, revealed: true, recording: draft) == .audioSubmission(.save))
        #expect(footer(.audioSubmission, completing: true, recording: draft) == .audioSubmission(.saving))
    }
}
