import CoreGraphics
import Foundation
import NeoAnkiApplication
import NeoAnkiCore

/// What a study session shows at one moment, for the Mac window and the
/// iPhone/iPad screen alike: the footer control set, titles, toolbar, and
/// completion actions. Shells render these values and add only their own
/// conventions on top (Mac keyboard shortcuts and menus, iOS toolbars).
@MainActor
public struct StudySessionPresentation {
    /// The recording state that decides recording and audio-submission controls.
    public struct Recording: Equatable, Sendable {
        public var state: StudyRecordingController.State
        public var hasRecording: Bool
        public var isReadyForComparison: Bool
        public var hasSubmissionDraft: Bool

        public init(
            state: StudyRecordingController.State = .idle,
            hasRecording: Bool = false,
            isReadyForComparison: Bool = false,
            hasSubmissionDraft: Bool = false
        ) {
            self.state = state
            self.hasRecording = hasRecording
            self.isReadyForComparison = isReadyForComparison
            self.hasSubmissionDraft = hasSubmissionDraft
        }

        @MainActor public init(_ controller: StudyRecordingController, cardID: UUID?) {
            self.init(
                state: controller.state,
                hasRecording: controller.hasRecording,
                isReadyForComparison: controller.isReadyForComparison,
                hasSubmissionDraft: cardID.map { controller.submissionDraft(cardID: $0) != nil } ?? false
            )
        }
    }

    /// Record-and-compare practice before the answer is revealed.
    public enum PracticeRecordingStep: Equatable, Sendable {
        case requestingPermission
        /// Record, with reveal-and-self-grade as the no-recording path.
        case start
        case stop
        /// A finished recording: reveal the answer and compare.
        case compare
    }

    /// A private audio response that completes the card without a grade.
    public enum AudioSubmissionStep: Equatable, Sendable {
        case requestingPermission
        case start
        case stop
        /// A finished draft can be saved.
        case save
        case saving
    }

    /// The single control set the footer shows for the current card.
    public enum Footer: Equatable, Sendable {
        /// Revealed: one button per grading-mode choice. See `isSavingReview`.
        case grades([StudyGradeChoice])
        /// The one button that reveals or checks the answer.
        case primaryAction(title: String)
        /// Multiple choice: choosing an option checks it in one step, and
        /// "I don't know" reveals the answer without a response.
        case choices([String], StudyChoiceArrangement)
        case practiceRecording(PracticeRecordingStep)
        case audioSubmission(AudioSubmissionStep)
        /// A standalone exercise carries its own check control in the card.
        case exerciseOwnsControls
    }

    /// Nil when no card is in front of the learner.
    public let footer: Footer?
    /// Structured exercises keep their own Check controls until checked;
    /// choice exercises answer from the footer like every choice card.
    public let showsFooter: Bool
    /// A grade is being saved: the Mac keeps the grade buttons in place,
    /// disabled; the phone shows "Saving review…" in their place.
    public let isSavingReview: Bool
    /// A fit-to-area prompt scales to the stage until the answer is revealed.
    public let fitsPrompt: Bool
    /// Reveal or check: a card is waiting, a practice recording (if any) is
    /// finished, and the card is not an audio submission.
    public let canPerformPrimaryAction: Bool
    public let navigationTitle: String
    public let completionTitle: String
    /// "End" closes an unfinished session; a completed one offers Done instead.
    public let showsEndButton: Bool
    /// Undo and the More menu (Skip, Read Full Card, Edit Current Item).
    public let showsCardToolbar: Bool
    /// The completion screen offers extra cards from the same deck.
    public let offersExtraStudy: Bool
    public let offersUndoLastGrade: Bool

    public init(
        session: StudyFeatureModel,
        recording: Recording = Recording(),
        gradingMode: StudyGradingMode = .standard
    ) {
        let card = session.currentCard
        let revealed = session.isAnswerRevealed
        if session.currentLesson != nil {
            navigationTitle = "Lesson"
        } else if card == nil {
            navigationTitle = session.title
        } else {
            let remaining = "\(session.remainingCount) left"
            navigationTitle = session.isExtraStudy ? "Extra Study · \(remaining)" : remaining
        }
        completionTitle = session.isExtraStudy ? "Extra Session Complete" : "Session Complete"
        showsEndButton = !session.isComplete
        showsCardToolbar = card != nil && !session.isLoading
        if case .deck = session.sessionScope { offersExtraStudy = !session.isExtraStudy } else { offersExtraStudy = false }
        offersUndoLastGrade = session.pendingGradeUndo != nil
        fitsPrompt = card?.template.fitStudyArea == true && !revealed
        isSavingReview = card != nil && revealed && session.isGrading
            && card?.response != .audioSubmission
        let choices = revealed ? [] : session.choiceOptions
        showsFooter = card != nil && (card?.standaloneStudyExercise == nil || revealed || !choices.isEmpty)
        canPerformPrimaryAction = session.canShowAnswer
            && (card?.response != .record || recording.isReadyForComparison)
            && card?.response != .audioSubmission
            && choices.isEmpty
        footer = card.map {
            Self.footer(
                response: $0.response, isExercise: $0.standaloneStudyExercise != nil, revealed: revealed,
                isCompletingSubmission: session.isCompletingSubmission, recording: recording,
                gradingMode: gradingMode, choices: choices
            )
        }
    }

    public static func footer(
        response: ResponseMode,
        isExercise: Bool,
        revealed: Bool,
        isCompletingSubmission: Bool,
        recording: Recording,
        gradingMode: StudyGradingMode,
        choices: [String] = []
    ) -> Footer {
        if response == .audioSubmission {
            if isCompletingSubmission { return .audioSubmission(.saving) }
            switch recording.state {
            case .requestingPermission: return .audioSubmission(.requestingPermission)
            case .recording: return .audioSubmission(.stop)
            default: return .audioSubmission(recording.hasSubmissionDraft ? .save : .start)
            }
        }
        if revealed { return .grades(gradingMode.choices) }
        if !choices.isEmpty { return .choices(choices, StudyChoiceArrangement(labels: choices)) }
        if response == .record {
            switch recording.state {
            case .requestingPermission: return .practiceRecording(.requestingPermission)
            case .recording: return .practiceRecording(.stop)
            default: return .practiceRecording(recording.isReadyForComparison ? .compare : .start)
            }
        }
        return isExercise ? .exerciseOwnsControls : .primaryAction(title: primaryActionTitle(for: response))
    }

    public static func primaryActionTitle(for response: ResponseMode) -> String {
        switch response {
        case .onYourOwn: "Show Answer"
        case .type: "Check Answer"
        // Reached only when a Choose card has no usable options.
        case .choose: "Show Answer"
        case .record: "Reveal & Compare"
        case .audioSubmission: "Save & Complete"
        case .arrange: "Check Order"
        }
    }
}

/// Column count for the grade buttons, measured from the actual labels.
public enum StudyGradeGrid {
    /// Space each button adds around its label: 16-point insets on both sides
    /// plus the 8-point grid gap.
    public static let buttonChrome: CGFloat = 40

    public static func columnCount(
        choiceCount: Int, widestLabelWidth: CGFloat, footerWidth: CGFloat, isAccessibilitySize: Bool
    ) -> Int {
        // Preserve whole words at the user's text size, even on a 375-point
        // phone. Wider accessibility layouts keep the familiar two rows.
        let capacity = max(1, Int((footerWidth + 8) / (widestLabelWidth + buttonChrome)))
        let preferred = isAccessibilitySize ? min(2, choiceCount) : choiceCount
        if preferred > 2, capacity < preferred { return capacity >= 2 ? 2 : 1 }
        return min(preferred, capacity)
    }
}

/// The number typed into the extra-study picker.
public struct ExtraStudyBatchCount: Equatable, Sendable {
    public let available: Int
    public var text: String
    private static let inputFormat = IntegerFormatStyle<Int>.number.grouping(.never)

    public init(available: Int) {
        self.available = available
        text = min(5, available).formatted(Self.inputFormat)
    }

    public var count: Int? {
        let digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !digits.isEmpty,
              digits.unicodeScalars.allSatisfy({ $0.properties.generalCategory == .decimalNumber }) else { return nil }
        return try? Self.inputFormat.parseStrategy.parse(digits)
    }

    /// Start is enabled only for a count between one and the available cards.
    public var validCount: Int? {
        guard let count, count >= 1, count <= available else { return nil }
        return count
    }

    public var stepperValue: Int {
        get { min(max(count ?? 1, 1), max(available, 1)) }
        set { text = newValue.formatted(Self.inputFormat) }
    }

    public static func isOffered(available: Int, regularStudyReady: Bool) -> Bool {
        available > 0 && !regularStudyReady
    }
}
