import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

/// Stable identifiers shared by the macOS and iOS Item Type Studio journeys.
public enum ItemTypeStudioAccessibilityID {
    public static let cardSetupList = "itemTypeStudio.cardSetups"
    public static let cardSetupListScroll = "itemTypeStudio.cardSetupListScroll"
    public static let addBasicCardSetup = "itemTypeStudio.addBasicCardSetup"
    public static let addCardSetupMenu = "itemTypeStudio.addCardSetupMenu"
    public static let undoCardSetupRemoval = "itemTypeStudio.undoCardSetupRemoval"
    public static let cardSetupEditor = "cardSetupEditor"
    public static let canvas = "cardSetupEditor.canvas"
    public static let inspector = "cardSetupEditor.inspector"
    public static let inspectorButton = "cardSetupEditor.inspectorButton"
    public static let inspectorDone = "cardSetupEditor.inspectorDone"
    public static let validationSummary = "itemTypeStudioValidationSummary"
    public static let addContent = "cardSetupEditor.addContent"
    public static let cardSetupName = "cardSetupEditor.name"
    public static let answerMethod = "cardSetupEditor.answerMethod"
    public static let recipeQuestion = "cardSetupEditor.recipe.question"
    public static let recipeAnswer = "cardSetupEditor.recipe.answer"
    public static let showAnswer = "cardSetupEditor.showAnswer"
    public static let layoutPicker = "cardSetupEditor.layoutPicker"
    public static let advanced = "cardSetupEditor.advanced"
    public static let additionalContent = "cardSetupEditor.additionalContent"
    public static let availability = "cardSetupEditor.availability"
    public static let availabilityCombination = "cardSetupEditor.availabilityCombination"
    public static let learningRoute = "cardSetupEditor.learningRoute"
    public static let auditPreview = "cardSetupEditor.audit.preview"
    public static let selectLists = "cardSetupEditor.cardCreation.selectLists"
    public static let cardCreationPreview = "cardSetupEditor.cardCreation.preview"
    public static let stageOrder = "cardSetupEditor.cardCreation.stageOrder"
    public static let unlockRule = "cardSetupEditor.cardCreation.unlockRule"
    public static let cleanAttempt = "cardSetupEditor.cardCreation.cleanAttempt"
    public static let newCardsFromOneItem = "cardSetupEditor.cardCreation.newCardsFromOneItem"
    public static let newCardsPerDay = "cardSetupEditor.cardCreation.newCardsPerDay"
    public static let newCardsNote = "cardSetupEditor.cardCreation.newCardsNote"
    public static func listRole(_ id: UUID) -> String { "cardSetupEditor.cardCreation.role.\(id)" }
    public static func listSharing(_ id: UUID) -> String { "cardSetupEditor.cardCreation.sharing.\(id)" }
    public static func showListInPrompt(_ id: UUID) -> String { "cardSetupEditor.cardCreation.showInPrompt.\(id)" }

    public static func cardSetup(_ id: UUID) -> String { "itemTypeStudio.cardSetup.\(id)" }
    public static func auditSection(_ section: CardSetupEditorAuditSection) -> String {
        "cardSetupEditor.auditSection.\(section.rawValue)"
    }
    public static func layout(_ layout: CardLayoutID) -> String {
        "cardSetupEditor.layout.\(layout.rawValue)"
    }
    public static func hole(_ hole: CardWireframeHole) -> String {
        "cardSetupEditor.hole.\(hole.rawValue)"
    }
    public static func component(_ id: UUID) -> String { "cardSetupEditor.component.\(id)" }
    public static func fixedText(_ id: UUID) -> String { "cardSetupEditor.fixedText.\(id)" }
    public static func reveal(_ id: UUID) -> String { "cardSetupEditor.reveal.\(id)" }
    public static func playback(_ id: UUID) -> String { "cardSetupEditor.playback.\(id)" }
    public static func additionalSource(_ id: UUID) -> String {
        "cardSetupEditor.additionalSource.\(id)"
    }
    public static func additionalMoveUp(_ id: UUID) -> String {
        "cardSetupEditor.additionalMoveUp.\(id)"
    }
    public static func additionalMoveDown(_ id: UUID) -> String {
        "cardSetupEditor.additionalMoveDown.\(id)"
    }
    public static func revealRepair(_ id: UUID) -> String {
        "cardSetupEditor.revealRepair.\(id)"
    }
    public static func sourcePicker(
        componentID: UUID?,
        hole: CardWireframeHole
    ) -> String {
        if let componentID {
            return "cardSetupEditor.sourcePicker.component.\(componentID)"
        }
        return "cardSetupEditor.sourcePicker.hole.\(hole.rawValue)"
    }
    public static func sourcePickerField(
        componentID: UUID?,
        hole: CardWireframeHole,
        fieldID: UUID
    ) -> String {
        "\(sourcePicker(componentID: componentID, hole: hole)).field.\(fieldID)"
    }
    public static func sourcePickerFixedText(
        componentID: UUID?,
        hole: CardWireframeHole
    ) -> String {
        "\(sourcePicker(componentID: componentID, hole: hole)).fixedText"
    }
    public static func sourcePickerCancel(
        componentID: UUID?,
        hole: CardWireframeHole
    ) -> String {
        "\(sourcePicker(componentID: componentID, hole: hole)).cancel"
    }
}

/// Test-host sections rendered through the shared editor. Production platform
/// shells never select one, so ordinary editor interaction and UI journeys
/// continue to use the complete, natively scrolling editor.
public enum CardSetupEditorAuditSection: String, CaseIterable, Sendable {
    case preview
    case additional
    case advanced
    case availability
    case learningRoute

    var displayName: String {
        switch self {
        case .preview: "Preview"
        case .additional: "Additional content"
        case .advanced: "Advanced"
        case .availability: "Availability"
        case .learningRoute: "Learning route"
        }
    }
}
