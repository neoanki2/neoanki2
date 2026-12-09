import Foundation
import NeoAnkiCore
import NeoAnkiSharedUI

/// The controls and keyboard shortcuts the study surface offers at one moment of
/// a session. `StudyView` renders exactly this, so the decisions — which footer
/// control stands in for the answer, which shortcuts are live, what the actions
/// menu holds, which completion actions appear — can be checked without a window.
@MainActor
struct StudySurfacePresentation {
    /// The recording state that decides recording and audio-submission controls.
    struct Recording: Equatable {
        var state: StudyRecordingController.State = .idle
        var hasRecording = false
        var isReadyForComparison = false
        var hasSubmissionDraft = false
    }

    /// The single control set the footer shows for the current card.
    enum Footer: Equatable {
        /// Revealed: the grade buttons, one per grading-mode choice.
        case grades([ReviewRating])
        /// The one button that reveals or checks the answer.
        case primaryAction(title: String)
        case startRecording
        case stopRecording
        case revealAndCompare
        case requestingPermission
        case startAudioSubmission
        case stopAudioSubmission
        case saveAudioSubmission
        case savingSubmission
        /// A standalone exercise carries its own check control in the card.
        case exerciseOwnsControls

        /// Identifiers of the footer's buttons, in on-screen order.
        var buttonIdentifiers: [String] {
            switch self {
            case let .grades(ratings): ratings.map(\.gradeAccessibilityIdentifier)
            case .primaryAction, .revealAndCompare: ["primaryStudyAction"]
            case .startRecording: ["startRecording"]
            case .stopRecording: ["stopRecording"]
            case .startAudioSubmission: ["startAudioSubmission"]
            case .stopAudioSubmission: ["stopAudioSubmission"]
            case .saveAudioSubmission: ["saveAudioSubmission"]
            case .requestingPermission, .savingSubmission, .exerciseOwnsControls: []
            }
        }
    }

    /// Entries of the header's "More" actions menu.
    enum ActionsMenuItem: Equatable {
        case revealAndSelfGrade(isEnabled: Bool)
        case editCard(isEnabled: Bool)
        case gradeHelp

        var accessibilityIdentifier: String {
            switch self {
            case .revealAndSelfGrade: "revealAndSelfGrade"
            case .editCard: "editStudyCard"
            case .gradeHelp: "gradeHelp"
            }
        }
    }

    /// What Space does: grade Good once revealed, otherwise the primary action.
    enum SpaceAction: Equatable {
        case gradeGood
        case primaryAction
    }

    /// Secondary actions under the completion screen's Done button.
    enum FinishedSecondaryAction: Equatable {
        case statistics
        case undoLastGrade(isEnabled: Bool)

        var accessibilityIdentifier: String {
            switch self {
            case .statistics: "studySessionStatistics"
            case .undoLastGrade: "undoLastGrade"
            }
        }
    }

    /// Nil when no card is in front of the learner.
    let footer: Footer?
    let showsFooter: Bool
    let actionsMenu: [ActionsMenuItem]
    let primaryActionEnabled: Bool
    let spaceAction: SpaceAction?
    /// Right Arrow and the "Reveal & Self-Grade" menu item.
    let canRevealWithoutChecking: Bool
    /// The unmodified grade keys.
    let canUseGradeShortcuts: Bool
    /// Command-E.
    let canEditCard: Bool
    /// Command-Z.
    let canUndoLastGrade: Bool
    let canUseRecordingShortcut: Bool
    let canSkip: Bool
    /// The header's "Graded as …" banner with Undo, Change, and Dismiss.
    let showsUndoBanner: Bool
    /// Completion screen: Done is the primary action above these.
    let finishedSecondaryActions: [FinishedSecondaryAction]

    init(
        model: StudyModel,
        isEditingCard: Bool,
        recording: Recording = Recording(),
        gradingMode: StudyGradingMode = .standard
    ) {
        let card = model.currentCard
        let interaction = card?.response
        let revealed = model.isAnswerRevealed
        let recordingIsReady = interaction != .record || recording.isReadyForComparison

        primaryActionEnabled = model.canShowAnswer && recordingIsReady
            && interaction != .audioSubmission && !isEditingCard
        canUseGradeShortcuts = model.canGrade && !isEditingCard
        if isEditingCard {
            spaceAction = nil
        } else if model.canGrade {
            spaceAction = .gradeGood
        } else if card?.standaloneStudyExercise == nil, primaryActionEnabled {
            spaceAction = .primaryAction
        } else {
            spaceAction = nil
        }
        canRevealWithoutChecking = model.supportsRevealWithoutChecking && model.canShowAnswer && !isEditingCard
            && recording.state != .recording && recording.state != .requestingPermission
        canEditCard = card != nil && !isEditingCard && !model.isGrading && !model.isPreparingQueue
        canUndoLastGrade = model.canUndoLastGrade && !model.isGrading && !isEditingCard
        canUseRecordingShortcut = (interaction == .record || interaction == .audioSubmission)
            && !revealed && !isEditingCard
            && !model.isCompletingSubmission && !model.isPreparingQueue
            && recording.state != .requestingPermission
        canSkip = model.canSkip && !isEditingCard
        showsUndoBanner = model.showsUndoBanner && model.pendingGradeUndo != nil

        if let card {
            var menu: [ActionsMenuItem] = []
            if model.supportsRevealWithoutChecking && !revealed {
                menu.append(.revealAndSelfGrade(isEnabled: canRevealWithoutChecking))
            }
            menu.append(.editCard(isEnabled: !(model.isGrading || model.isPreparingQueue)))
            menu.append(.gradeHelp)
            actionsMenu = menu
            showsFooter = card.standaloneStudyExercise == nil || revealed || model.errorMessage != nil
            footer = Self.footer(
                for: card, revealed: revealed, recording: recording,
                isCompletingSubmission: model.isCompletingSubmission, gradingMode: gradingMode
            )
        } else {
            actionsMenu = []
            showsFooter = false
            footer = nil
        }

        var secondary: [FinishedSecondaryAction] = [.statistics]
        if model.pendingGradeUndo != nil {
            secondary.append(.undoLastGrade(isEnabled: model.canUndoLastGrade))
        }
        finishedSecondaryActions = secondary
    }

    static func primaryActionTitle(for interaction: ResponseMode) -> String {
        switch interaction {
        case .onYourOwn: "Show Answer"
        case .type: "Check Answer"
        case .choose: "Check Choice"
        case .record: "Reveal & Compare"
        case .audioSubmission: "Save & Complete"
        case .arrange: "Check Order"
        }
    }

    private static func footer(
        for card: DueCard,
        revealed: Bool,
        recording: Recording,
        isCompletingSubmission: Bool,
        gradingMode: StudyGradingMode
    ) -> Footer {
        if card.response == .audioSubmission {
            if isCompletingSubmission { return .savingSubmission }
            switch recording.state {
            case .requestingPermission: return .requestingPermission
            case .recording: return .stopAudioSubmission
            default: return recording.hasSubmissionDraft ? .saveAudioSubmission : .startAudioSubmission
            }
        }
        if revealed { return .grades(gradingMode.choices.map(\.rating)) }
        if card.response == .record {
            if recording.state == .requestingPermission { return .requestingPermission }
            if recording.state == .recording { return .stopRecording }
            return recording.isReadyForComparison ? .revealAndCompare : .startRecording
        }
        if card.standaloneStudyExercise == nil {
            return .primaryAction(title: primaryActionTitle(for: card.response))
        }
        return .exerciseOwnsControls
    }
}

/// What leaving a session does to the library behind it.
@MainActor
enum StudySessionExit {
    static func refreshLibrary(
        studiedItemIDs: Set<UUID>,
        decksModel: DecksModel,
        itemsModel: ItemsModel,
        schedulingModel: SchedulingModel,
        asOf now: Date = .now
    ) async {
        await decksModel.refreshCounts(asOf: now)
        await itemsModel.refreshSchedules(for: studiedItemIDs, asOf: now)
        // Last, and only after the visible surfaces are true: fitting is the
        // one thing here the learner is not waiting to see. New parameters
        // affect grades from here on, not any due time already on screen.
        await schedulingModel.requestAutomaticMaintenance()
    }
}
