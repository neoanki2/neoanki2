import Foundation
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiSharedUI

/// The Mac study surface at one moment of a session: the shared
/// `StudySessionPresentation` (footer, completion actions) plus the Mac-only
/// keyboard shortcuts and header actions menu. `StudyView` renders exactly
/// this, so the decisions can be checked without a window.
@MainActor
struct StudySurfacePresentation {
    typealias Recording = StudySessionPresentation.Recording
    typealias Footer = StudySessionPresentation.Footer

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

    let session: StudySessionPresentation
    /// Nil when no card is in front of the learner.
    var footer: Footer? { session.footer }
    /// The footer also carries the save-error banner on the Mac.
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
    /// The typed field to focus when the card appears; nil while the editor
    /// sheet, the Grade Help popover, or a confirmation is over the card.
    let typedResponseFocus: StudySessionPresentation.TypedResponseFocus?

    init(
        model: StudyModel,
        isEditingCard: Bool,
        isPresentingOverlay: Bool = false,
        recording: Recording = Recording(),
        gradingMode: StudyGradingMode = .standard
    ) {
        session = StudySessionPresentation(session: model.session, recording: recording, gradingMode: gradingMode)
        typedResponseFocus = session.typedResponseFocus(isCovered: isEditingCard || isPresentingOverlay)
        let card = model.currentCard
        let interaction = card?.response
        let revealed = model.isAnswerRevealed

        primaryActionEnabled = session.canPerformPrimaryAction && !isEditingCard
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

        if card != nil {
            var menu: [ActionsMenuItem] = []
            if model.supportsRevealWithoutChecking && !revealed {
                menu.append(.revealAndSelfGrade(isEnabled: canRevealWithoutChecking))
            }
            menu.append(.editCard(isEnabled: !(model.isGrading || model.isPreparingQueue)))
            menu.append(.gradeHelp)
            actionsMenu = menu
            showsFooter = session.showsFooter || model.errorMessage != nil
        } else {
            actionsMenu = []
            showsFooter = false
        }

        var secondary: [FinishedSecondaryAction] = [.statistics]
        if session.offersUndoLastGrade {
            secondary.append(.undoLastGrade(isEnabled: model.canUndoLastGrade))
        }
        finishedSecondaryActions = secondary
    }
}

extension StudySessionPresentation.Footer {
    /// Identifiers of the Mac footer's buttons, in on-screen order.
    var buttonIdentifiers: [String] {
        switch self {
        case let .grades(choices): choices.map(\.rating.gradeAccessibilityIdentifier)
        case .primaryAction, .practiceRecording(.compare): ["primaryStudyAction"]
        case let .choices(options, _): options.indices.map { "choiceOption\($0)" } + ["declineChoice"]
        case .practiceRecording(.start): ["startRecording"]
        case .practiceRecording(.stop): ["stopRecording"]
        case .audioSubmission(.start): ["startAudioSubmission"]
        case .audioSubmission(.stop): ["stopAudioSubmission"]
        case .audioSubmission(.save): ["saveAudioSubmission"]
        case .practiceRecording(.requestingPermission), .audioSubmission(.requestingPermission),
             .audioSubmission(.saving), .exerciseOwnsControls: []
        }
    }
}

/// What leaving a session does to the library behind it.
@MainActor
enum StudySessionExit {
    static func refreshLibrary(
        studiedItemIDs: Set<UUID>,
        decksModel: DeckListFeatureModel,
        itemsModel: ItemBrowserFeatureModel,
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
