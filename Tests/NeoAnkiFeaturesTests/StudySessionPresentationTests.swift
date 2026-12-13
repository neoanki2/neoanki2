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
        #expect(footer(.choose) == .primaryAction(title: "Check Choice"))
        #expect(footer(.arrange) == .primaryAction(title: "Check Order"))
        #expect(StudySessionPresentation.primaryActionTitle(for: .record) == "Reveal & Compare")
        #expect(footer(.type, isExercise: true) == .exerciseOwnsControls)
    }

    @Test func revealedCardsOfferTheGradingModesChoices() {
        #expect(footer(.onYourOwn, revealed: true) == .grades(StudyGradingMode.standard.choices))
        #expect(footer(.record, revealed: true, gradingMode: .passFail) == .grades(StudyGradingMode.passFail.choices))
        #expect(footer(.type, isExercise: true, revealed: true) == .grades(StudyGradingMode.standard.choices))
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
