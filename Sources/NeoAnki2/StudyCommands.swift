import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiSharedUI
import SwiftUI

struct StudyCommandHandlers {
    var startStudy: (() -> Void)?
    var endSession: (() -> Void)?
    var editCurrentCard: (() -> Void)?
    var grade: ((ReviewRating) -> Void)?
    var undoLastGrade: (() -> Void)?
    var changeLastGrade: ((ReviewRating) -> Void)?
    var lastGradeRating: ReviewRating?
    var canStartStudy = false
    var canEndSession = false
    var canEditCurrentCard = false
    var canGrade = false
    var canUndoLastGrade = false
}

extension StudyCommandHandlers {
    /// Handlers while the library is showing: only Start Study, and only when
    /// something is due.
    static func library(dueCount: Int, isStudying: Bool = false, startStudy: @escaping () -> Void) -> StudyCommandHandlers {
        StudyCommandHandlers(
            startStudy: startStudy,
            endSession: nil,
            editCurrentCard: nil,
            grade: nil,
            undoLastGrade: nil,
            canStartStudy: dueCount > 0 && !isStudying,
            canEndSession: false,
            canEditCurrentCard: false,
            canGrade: false,
            canUndoLastGrade: false
        )
    }

    /// Handlers during a session. Ending is immediate — there is no
    /// confirmation step — and every command stands down while the card editor
    /// is open.
    @MainActor
    static func studying(
        _ studyModel: StudyModel,
        isEditingCard: Bool,
        endSession: @escaping () -> Void,
        editCurrentCard: @escaping () -> Void
    ) -> StudyCommandHandlers {
        StudyCommandHandlers(
            startStudy: nil,
            endSession: endSession,
            editCurrentCard: editCurrentCard,
            grade: { rating in
                Task { await studyModel.grade(rating) }
            },
            undoLastGrade: {
                Task { await studyModel.undoLastGrade() }
            },
            changeLastGrade: { rating in
                Task { await studyModel.changeLastGrade(to: rating) }
            },
            lastGradeRating: studyModel.pendingGradeUndo?.rating,
            canStartStudy: false,
            canEndSession: !isEditingCard,
            canEditCurrentCard: studyModel.currentCard != nil
                && !studyModel.isGrading
                && !studyModel.isPreparingQueue
                && !isEditingCard,
            canGrade: canGrade(studyModel, isEditingCard: isEditingCard),
            canUndoLastGrade: studyModel.canUndoLastGrade
                && !studyModel.isGrading
                && !isEditingCard
        )
    }

    @MainActor
    private static func canGrade(_ studyModel: StudyModel, isEditingCard: Bool) -> Bool {
        studyModel.currentCard != nil
            && studyModel.isAnswerRevealed
            && !studyModel.isGrading
            && !studyModel.isPreparingQueue
            && !isEditingCard
    }
}

/// The Study menu's entries in order. Scheduling has one entry, its settings:
/// fitting runs automatically after sessions, so there is nothing to optimize,
/// restore, or roll back from here.
enum StudyMenuItem: Equatable {
    case startStudy(isEnabled: Bool)
    case endSession(isEnabled: Bool)
    case editCard(isEnabled: Bool)
    case continueAction(isEnabled: Bool)
    case grade(StudyGradeChoice, isEnabled: Bool)
    case undoLastGrade(isEnabled: Bool)
    case changeLastGrade([StudyGradeChoice], isEnabled: Bool)
    case studyDaySettings(isEnabled: Bool)
    case divider

    static let menuTitle = "Study"

    var title: String? {
        switch self {
        case .startStudy: "Start Study"
        case .endSession: "End Session"
        case .editCard: "Edit Card…"
        case .continueAction: "Continue"
        case let .grade(choice, _): "Grade: \(choice.title)"
        case .undoLastGrade: "Undo Last Grade"
        case .changeLastGrade: "Change Last Grade"
        case .studyDaySettings: "Study Day Settings…"
        case .divider: nil
        }
    }

    var isEnabled: Bool {
        switch self {
        case let .startStudy(isEnabled), let .endSession(isEnabled), let .editCard(isEnabled),
             let .continueAction(isEnabled), let .grade(_, isEnabled), let .undoLastGrade(isEnabled),
             let .changeLastGrade(_, isEnabled), let .studyDaySettings(isEnabled):
            isEnabled
        case .divider:
            false
        }
    }

    static func items(
        handlers: StudyCommandHandlers?,
        primaryAction: StudyPrimaryActionHandler?,
        gradingMode: StudyGradingMode,
        hasScheduling: Bool
    ) -> [StudyMenuItem] {
        var items: [StudyMenuItem] = [
            .startStudy(isEnabled: handlers?.canStartStudy ?? false),
            .endSession(isEnabled: handlers?.canEndSession ?? false),
            .divider,
            .editCard(isEnabled: handlers?.canEditCurrentCard ?? false),
            .divider,
        ]
        if handlers?.canGrade != true {
            items += [.continueAction(isEnabled: primaryAction?.isEnabled == true), .divider]
        }
        items += gradingMode.choices.map { .grade($0, isEnabled: handlers?.canGrade ?? false) }
        let canUndo = handlers?.canUndoLastGrade ?? false
        items += [
            .divider,
            .undoLastGrade(isEnabled: canUndo),
            .changeLastGrade(
                gradingMode.choices.filter { $0.rating != handlers?.lastGradeRating },
                isEnabled: canUndo && handlers?.changeLastGrade != nil
            ),
            .divider,
            .studyDaySettings(isEnabled: hasScheduling),
        ]
        return items
    }
}


struct StudyPrimaryActionHandler {
    var action: (() -> Void)?
    var isEnabled = false

    func invoke() {
        guard isEnabled else { return }
        action?()
    }
}

private struct StudyPrimaryActionHandlerKey: FocusedValueKey {
    typealias Value = StudyPrimaryActionHandler
    static var defaultValue: StudyPrimaryActionHandler? { nil }
}

private struct StudyCommandHandlersKey: FocusedValueKey {
    typealias Value = StudyCommandHandlers
    static var defaultValue: StudyCommandHandlers? { nil }
}

extension FocusedValues {
    var studyCommandHandlers: StudyCommandHandlers? {
        get { self[StudyCommandHandlersKey.self] }
        set { self[StudyCommandHandlersKey.self] = newValue }
    }

    var studyPrimaryActionHandler: StudyPrimaryActionHandler? {
        get { self[StudyPrimaryActionHandlerKey.self] }
        set { self[StudyPrimaryActionHandlerKey.self] = newValue }
    }
}

/// Keyboard equivalents for the Study menu's commands.
enum StudyCommandShortcut {
    static let startStudy = KeyboardShortcut("s", modifiers: [.command, .shift])
}

struct StudyCommands: Commands {
    let schedulingModel: SchedulingModel?
    @FocusedValue(\.studyCommandHandlers) private var handlers
    @FocusedValue(\.studyPrimaryActionHandler) private var primaryAction
    @AppStorage(StudyPreferences.usesPassFailGrades) private var usesPassFailGrades = false

    var body: some Commands {
        CommandMenu(StudyMenuItem.menuTitle) {
            ForEach(Array(menuItems.enumerated()), id: \.offset) { _, item in
                menuEntry(item)
            }
        }
    }

    private var menuItems: [StudyMenuItem] {
        StudyMenuItem.items(handlers: handlers, primaryAction: primaryAction, gradingMode: gradingMode,
                            hasScheduling: schedulingModel != nil)
    }

    @ViewBuilder
    private func menuEntry(_ item: StudyMenuItem) -> some View {
        switch item {
        case .divider:
            Divider()
        case .startStudy:
            Button(item.title ?? "") { handlers?.startStudy?() }
                .keyboardShortcut(StudyCommandShortcut.startStudy)
                .disabled(!item.isEnabled)
        case .endSession:
            Button(item.title ?? "") { handlers?.endSession?() }
                .disabled(!item.isEnabled)
        case .editCard:
            Button(item.title ?? "") { handlers?.editCurrentCard?() }
                .disabled(!item.isEnabled)
        case .continueAction:
            Button(item.title ?? "") { primaryAction?.invoke() }
                .disabled(!item.isEnabled)
        case let .grade(choice, _):
            Button(item.title ?? "") { handlers?.grade?(choice.rating) }
                .disabled(!item.isEnabled)
        case .undoLastGrade:
            Button(item.title ?? "") { handlers?.undoLastGrade?() }
                .disabled(!item.isEnabled)
        case let .changeLastGrade(choices, _):
            Menu(item.title ?? "") {
                ForEach(choices, id: \.rating) { choice in
                    Button(choice.title) {
                        handlers?.changeLastGrade?(choice.rating)
                    }
                }
            }
            .disabled(!item.isEnabled)
        case .studyDaySettings:
            Button(item.title ?? "") { schedulingModel?.openSettings() }
                .disabled(!item.isEnabled)
        }
    }

    private var gradingMode: StudyGradingMode {
        StudyGradingMode(usesPassFailGrades: usesPassFailGrades)
    }
}
