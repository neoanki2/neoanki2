import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI
import Testing

@testable import NeoAnki2
@testable import NeoAnkiSharedUI

// Headless versions of the macOS Item Type Studio journeys in
// UITests/NeoAnki2UITests/TemplatesUITests.swift and
// TemplatesAdvancedUITests.swift. Each test walks the journey's steps through
// ItemTypesFeatureModel on a real SQLite library, plus the policy types the
// Templates navigator, Studio shell, and shared Card setup editor use for
// their decisions, identifiers, and labels.

@MainActor
private struct TemplatesJourney {
    let root: URL
    let repository: SQLiteLibraryRepository
    let model: ItemTypesFeatureModel

    /// Library > Item Types… on a fresh (optionally seeded) library.
    static func open(scenario: String? = nil) async throws -> TemplatesJourney {
        let root = TestTemporaryDirectory.url
            .appendingPathComponent("neoanki-templates-journey-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
        try await repository.bootstrap()
        try await UITestScenarioSeeder.seed(scenario: scenario, environment: [:], store: repository)
        let model = try #require(LibraryFeatureFactory(library: repository).makeItemTypesModel())
        await model.load()
        #expect(model.loadState == .ready)
        return TemplatesJourney(root: root, repository: repository, model: model)
    }

    /// Opens Templates and chooses Add > Basic, as `launchNewStudio` does.
    static func newStudio(scenario: String? = nil) async throws -> TemplatesJourney {
        let journey = try await open(scenario: scenario)
        journey.model.beginCreatingItemType(starter: .basic)
        try journey.assertPrefilledStudio()
        return journey
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    var draft: ItemTypeStudioDraft {
        get throws { try #require(model.studioDraft) }
    }

    /// Navigator rows exposed while the navigator is shown: the main section
    /// plus, in the global catalog, the Needs Organization group.
    var visibleItemTypeRowIDs: [String] {
        guard !TemplatesNavigatorPolicy.showsStudio(model) else { return [] }
        let organizing = model.destinationDeckID == nil ? model.needsOrganization : []
        return (model.itemTypes + organizing).map {
            TemplatesNavigatorPolicy.itemTypeRowID($0.name, readOnly: false)
        }
    }

    var selectedCardSetupRowIDs: [String] {
        guard !TemplatesNavigatorPolicy.showsStudio(model), let selected = model.selectedItemType else { return [] }
        return selected.templates.map {
            TemplatesNavigatorPolicy.cardSetupRowID($0.name, readOnly: model.isSelectedItemTypeReadOnly)
        }
    }

    /// The new Studio replaces the navigator and is prefilled with Front,
    /// Back, and one Basic Card setup.
    func assertPrefilledStudio() throws {
        #expect(TemplatesNavigatorPolicy.showsStudio(model))
        #expect(visibleItemTypeRowIDs.isEmpty)
        let draft = try draft
        #expect(draft.originalSnapshot == nil)
        #expect(draft.fields.map(\.name) == ["Front", "Back"])
        #expect(draft.cardSetups.map(\.name) == ["Basic"])
    }

    func edit(_ change: (inout ItemTypeStudioDraft) throws -> Void) throws {
        var draft = try draft
        try change(&draft)
        model.studioDraft = draft
    }

    /// Save (Command-S) without a confirmation step, then close the clean draft.
    @discardableResult
    func save() async throws -> ItemType {
        let preparation = try await model.prepareSave()
        #expect(!preparation.impact.requiresConfirmation)
        let saved = try await model.commitSave(preparation)
        if MacItemTypeStudioPolicy.closesAfterSave(active: model.studioDraft, saved: saved) {
            model.discardStudioDraft()
        }
        #expect(model.studioDraft == nil)
        return saved
    }

    func selectItemType(named name: String) throws {
        let type = try #require(model.itemTypes.first { $0.name == name })
        model.selectItemType(id: type.id)
        #expect(model.selectedItemType?.name == name)
    }
}

// MARK: TemplatesUITests

@Test @MainActor func templatesOpensAndShowsBasicTemplate() async throws {
    let journey = try await TemplatesJourney.open()
    defer { journey.cleanUp() }

    #expect(!TemplatesNavigatorPolicy.showsStudio(journey.model))
    #expect(journey.visibleItemTypeRowIDs.contains("itemTypeRow-Basic"))
    try journey.selectItemType(named: "Basic")
    #expect(journey.selectedCardSetupRowIDs.contains("cardSetupRow-Card"))
}

/// Pixel frames need a GUI session; this covers the column split the Studio
/// shell proposes to the outline and the Card canvas editor.
@Test func templatesLayoutDoesNotOverlapColumns() {
    for width in stride(from: CGFloat(600), through: 2_400, by: 50) {
        let columns = MacItemTypeStudioPolicy.columnWidths(totalWidth: width)
        let editorMinX = columns.outline + MacItemTypeStudioPolicy.dividerWidth
        #expect(columns.outline >= 232 && columns.outline <= 272)
        #expect(columns.outline < editorMinX)
        #expect(columns.editor > 0)
        #expect(editorMinX + columns.editor == width)
    }
}

@Test @MainActor func templatesAddReverseTemplate() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }

    var selection: UUID? = try journey.draft.cardSetups.first?.id
    #expect(CardSetupCollectionPolicy.alternativeStarters(for: try journey.draft.fields).contains(.reverse))
    #expect(CardSetupCollectionPolicy.starterTitle(.reverse) == "Reverse")
    try journey.edit { selection = CardSetupCollectionPolicy.add(.reverse, to: &$0) }

    let setups = try journey.draft.cardSetups
    #expect(setups.map(\.name) == ["Basic", "Reverse"])
    #expect(selection == setups[1].id)
    #expect(setups.map(CardSetupCollectionPolicy.removeLabel(for:)).contains("Remove Reverse Card setup"))
    // Selecting each setup shows its own name in the Card setup editor.
    #expect(setups.first { $0.id == setups[0].id }?.name == "Basic")
    #expect(setups.first { $0.id == selection }?.name == "Reverse")
}

@Test @MainActor func newTemplateKeepsAdvancedSettingsCollapsedByDefault() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }

    #expect(!CardSetupEditorAdvancedPolicy.startsExpanded)
    #expect(CardSetupEditorAdvancedPolicy.accessibilityValue(
        isExpanded: CardSetupEditorAdvancedPolicy.startsExpanded
    ) == "Collapsed")
    #expect(ItemTypeStudioAccessibilityID.advanced == "cardSetupEditor.advanced")
}

@Test @MainActor func templatesCreateItemType() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }

    try journey.edit { $0.name = "Created Type" }
    let saved = try await journey.save()

    #expect(journey.visibleItemTypeRowIDs.contains("itemTypeRow-Created Type"))
    #expect(try await journey.repository.loadItemTypeCatalog().itemTypes.contains { $0.id == saved.id })
}

@Test @MainActor func templatesEditItemType() async throws {
    let journey = try await TemplatesJourney.open()
    defer { journey.cleanUp() }

    try journey.selectItemType(named: "Basic")
    #expect(!journey.model.isSelectedItemTypeReadOnly)
    #expect(journey.model.beginEditingSelectedItemType())
    try journey.edit { $0.name = "Edited Basic" }
    try await journey.save()

    #expect(journey.visibleItemTypeRowIDs.contains("itemTypeRow-Edited Basic"))
    #expect(!journey.visibleItemTypeRowIDs.contains("itemTypeRow-Basic"))
}

@Test @MainActor func templatesDeleteBasicStarter() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }

    #expect(!CardSetupCollectionPolicy.canRemove(from: try journey.draft))
    var selection: UUID? = try journey.draft.cardSetups[0].id
    let setupID = try journey.draft.cardSetups[0].id
    try journey.edit {
        let removed = CardSetupCollectionPolicy.remove(setupID, from: &$0, selection: &selection)
        #expect(!removed)
    }
    #expect(try journey.draft.cardSetups.map(\.name) == ["Basic"])
    #expect(selection == setupID)
}

@Test @MainActor func templatesDeleteCustomItemType() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }
    try journey.edit { $0.name = "Delete Me" }
    try await journey.save()
    #expect(journey.model.selectedItemType?.name == "Delete Me")

    let decision = TemplatesNavigatorPolicy.deletionDecision(
        itemCount: try await journey.model.selectedItemTypeDeletionImpact()
    )
    #expect(decision == .confirm)
    try await journey.model.deleteSelectedItemType()

    #expect(!journey.visibleItemTypeRowIDs.contains("itemTypeRow-Delete Me"))
    #expect(try await !journey.repository.loadItemTypeCatalog().itemTypes.contains { $0.name == "Delete Me" })
}

@Test @MainActor func templatesEditTemplateName() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }

    try journey.edit { $0.cardSetups[0].name = "Question and Answer" }
    #expect(try journey.draft.cardSetups[0].name == "Question and Answer")
    #expect(try journey.draft.cardSetups[0].template().name == "Question and Answer")
}

@Test @MainActor func templatesDeleteTemplate() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }

    var selection: UUID?
    try journey.edit { selection = CardSetupCollectionPolicy.add(.reverse, to: &$0) }
    #expect(!CardSetupCollectionPolicy.showsUndoRemoval(in: try journey.draft))
    let reverseID = try #require(selection)
    try journey.edit {
        let removed = CardSetupCollectionPolicy.remove(reverseID, from: &$0, selection: &selection)
        #expect(removed)
    }

    #expect(selection == nil)
    #expect(try journey.draft.cardSetups.map(\.name) == ["Basic"])
    #expect(CardSetupCollectionPolicy.showsUndoRemoval(in: try journey.draft))
}

@Test @MainActor func templatesCancelTemplateEditor() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }

    // A pristine new draft is unsaved work, so Escape asks before discarding.
    #expect(try !journey.draft.isDirty)
    #expect(MacItemTypeStudioPolicy.requiresDiscardConfirmation(journey.model.studioDraft))
    #expect(journey.model.studioDraft != nil)
}

@Test @MainActor func itemTypeValidationDisablesSaveForBlankName() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }

    // Save stays enabled (it is disabled only while saving) and reports the
    // blank name in the validation summary instead of persisting.
    #expect(try journey.draft.name.isEmpty)
    let error = await #expect(throws: ItemTypesFeatureError.self) {
        _ = try await journey.model.prepareSave()
    }
    guard case let .invalidDraft(issues)? = error else {
        Issue.record("Expected invalid draft, got \(String(describing: error))")
        return
    }
    let first = try #require(issues.first)
    #expect(first.target == .itemTypeName)
    #expect(!first.message.isEmpty)
    #expect(ItemTypeStudioAccessibilityID.validationSummary == "itemTypeStudioValidationSummary")
    #expect(journey.model.studioDraft != nil)
    let draftID = try journey.draft.id
    #expect(try await journey.repository.loadItemTypeCatalog().itemTypes.allSatisfy { $0.id != draftID })
}

@Test @MainActor func dirtyItemTypeCanKeepEditingThenDiscard() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }

    try journey.edit { $0.name = "Unsaved" }
    // Escape: confirmation, then Keep Editing leaves the draft untouched.
    #expect(MacItemTypeStudioPolicy.requiresDiscardConfirmation(journey.model.studioDraft))
    #expect(try journey.draft.name == "Unsaved")
    // Escape again and Discard Changes closes the Studio.
    #expect(MacItemTypeStudioPolicy.requiresDiscardConfirmation(journey.model.studioDraft))
    journey.model.discardStudioDraft()
    #expect(journey.model.studioDraft == nil)
    #expect(!TemplatesNavigatorPolicy.showsStudio(journey.model))
    #expect(!MacItemTypeStudioPolicy.requiresDiscardConfirmation(journey.model.studioDraft))
}

@Test @MainActor func itemTypeFieldsCanBeAddedReorderedAndRemoved() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }

    var extraID = UUID()
    try journey.edit {
        extraID = MacItemTypeStudioPolicy.addField(to: &$0)
        $0.fields[2].name = "Extra"
    }
    #expect(try journey.draft.fields.map(\.name) == ["Front", "Back", "Extra"])
    #expect(MacItemTypeStudioPolicy.fieldCountValue(try journey.draft.fields.count) == "3 fields")

    let fields = try journey.draft.fields
    #expect(!MacItemTypeStudioPolicy.canMoveField(fields[0].id, .up, in: fields))
    #expect(!MacItemTypeStudioPolicy.canMoveField(fields[2].id, .down, in: fields))
    #expect(MacItemTypeStudioPolicy.canMoveField(fields[2].id, .up, in: fields))
    try journey.edit { let changed = $0.moveField(id: extraID, .up); #expect(changed) }
    #expect(try journey.draft.fields.map(\.name) == ["Front", "Extra", "Back"])

    let moved = try journey.draft.fields
    #expect(MacItemTypeStudioPolicy.canMoveField(moved[1].id, .down, in: moved))
    try journey.edit { let changed = $0.moveField(id: moved[1].id, .down); #expect(changed) }
    #expect(try journey.draft.fields.map(\.name) == ["Front", "Back", "Extra"])

    let removed = try journey.draft.fields[2]
    #expect(MacItemTypeStudioFieldRemovalPolicy.affectedSetupNames(
        removing: removed.id,
        from: try journey.draft
    ).isEmpty)
    try journey.edit { _ = $0.removeField(id: removed.id) }
    #expect(try journey.draft.fields.map(\.name) == ["Front", "Back"])
    #expect(MacItemTypeStudioPolicy.fieldCountValue(try journey.draft.fields.count) == "2 fields")
}

@Test @MainActor func templateValidationAndDiscardConfirmation() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }

    #expect(!journey.visibleItemTypeRowIDs.contains("itemTypeRow-Basic"))
    try journey.edit { $0.name = "Unsaved" }
    #expect(try journey.draft.isDirty)
    #expect(MacItemTypeStudioPolicy.requiresDiscardConfirmation(journey.model.studioDraft))
}

@Test @MainActor func deleteTemplateCanBeCancelled() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }

    var selection: UUID?
    try journey.edit { selection = CardSetupCollectionPolicy.add(.reverse, to: &$0) }
    let reverseID = try #require(selection)
    for _ in 0..<6 {
        try journey.edit { selection = CardSetupCollectionPolicy.add(.basic, to: &$0) }
    }
    #expect(try journey.draft.cardSetups.count == 8)

    try journey.edit {
        let removed = CardSetupCollectionPolicy.remove(reverseID, from: &$0, selection: &selection)
        #expect(removed)
    }
    #expect(try !journey.draft.cardSetups.contains { $0.id == reverseID })
    #expect(CardSetupCollectionPolicy.showsUndoRemoval(in: try journey.draft))
    try journey.edit { let changed = $0.undoLastCardSetupRemoval(); #expect(changed) }

    let restored = try #require(try journey.draft.cardSetups.first { $0.id == reverseID })
    #expect(CardSetupCollectionPolicy.removeLabel(for: restored) == "Remove Reverse Card setup")
    #expect(try journey.draft.cardSetups[1].id == reverseID)
    #expect(!CardSetupCollectionPolicy.showsUndoRemoval(in: try journey.draft))
}

// MARK: TemplatesAdvancedUITests

@Test @MainActor func templateInteractionPickerAllTypes() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }
    let setupID = try journey.draft.cardSetups[0].id

    // The Response picker offers every answer method for a standard prompt;
    // Cloze is the Prompt format, which narrows Response to its own modes.
    #expect(CardSetupAnswerMethodPolicy.responseModes(for: .reveal) == ResponseMode.allCases)
    #expect(CardSetupAnswerMethodPolicy.responseModes(for: .cloze) == [.onYourOwn, .type])
    #expect(ItemTypeStudioAccessibilityID.answerMethod == "cardSetupEditor.answerMethod")

    let choices: [Interaction] = [.type, .choose, .record, .cloze, .arrange, .reveal]
    for interaction in choices {
        let current = try #require(try journey.draft.cardSetups.first { $0.id == setupID })
        #expect(!CardSetupAnswerMethodPolicy.requiresAudioAnswerRemovalConfirmation(
            choosing: interaction,
            current: current
        ))
        try journey.edit {
            let applied = CardSetupEditorReducer.apply(
                .setInteraction(interaction, confirmAudioAnswerRemoval: false),
                to: &$0,
                cardSetupID: setupID
            )
            #expect(applied)
        }
        #expect(try journey.draft.cardSetups[0].interaction == interaction)
    }
    for mode in ResponseMode.allCases where mode != .audioSubmission {
        #expect(CardSetupAnswerMethodPolicy.standardInteraction(for: mode) != .audioSubmission)
    }

    // Choosing Audio Submission asks to remove the expected answer first.
    let audio = CardSetupAnswerMethodPolicy.standardInteraction(for: .audioSubmission)
    #expect(audio == .audioSubmission)
    #expect(CardSetupAnswerMethodPolicy.title(for: .audioSubmission) == "Audio Submission")
    #expect(CardSetupAnswerMethodPolicy.requiresAudioAnswerRemovalConfirmation(
        choosing: audio,
        current: try journey.draft.cardSetups[0]
    ))
    try journey.edit {
        let applied = CardSetupEditorReducer.apply(
            .setInteraction(audio, confirmAudioAnswerRemoval: false),
            to: &$0,
            cardSetupID: setupID
        )
            #expect(!applied)
    }
    #expect(try journey.draft.cardSetups[0].interaction == .reveal)
}

@Test @MainActor func templateAdvancedSettingsExpand() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }
    let setup = try journey.draft.cardSetups[0]

    #expect(CardSetupEditorAdvancedPolicy.accessibilityValue(isExpanded: true) == "Expanded")
    // Expanded Advanced holds the Availability rule and the Learning route,
    // whose recommendation is offered for the prefilled Basic setup.
    #expect(CardSetupEditorAdvancedPolicy.showsRecommendedRoute(for: setup))
    #expect(ItemTypeStudioAccessibilityID.availability == "cardSetupEditor.availability")
    let fieldID = try journey.draft.fields[0].id
    try journey.edit {
        let applied = CardSetupEditorReducer.apply(
            .setAvailability(.fieldPresent(fieldID)),
            to: &$0,
            cardSetupID: setup.id
        )
            #expect(applied)
    }
    #expect(try journey.draft.cardSetups[0].availability == .fieldPresent(fieldID))
    #expect(CardSetupEditorAdvancedPolicy.showsRecommendedRoute(for: try journey.draft.cardSetups[0]))
}

@Test @MainActor func repairCorruptedItemType() async throws {
    let journey = try await TemplatesJourney.open(scenario: "corrupted-item-type")
    defer { journey.cleanUp() }

    let damaged = try #require(journey.model.corruptedDefinitions.first { $0.name == "Damaged" })
    #expect(TemplatesNavigatorPolicy.repairButtonID(damaged.name) == "repairItemType-Damaged")
    #expect(!journey.visibleItemTypeRowIDs.contains("itemTypeRow-Damaged"))

    let repaired = try await journey.model.repairDefinition(damaged)
    #expect(repaired.name == "Damaged")
    #expect(journey.visibleItemTypeRowIDs.contains("itemTypeRow-Damaged"))
    await journey.model.awaitCatalogRefresh()
    #expect(journey.visibleItemTypeRowIDs.contains("itemTypeRow-Damaged"))
    #expect(!journey.model.corruptedDefinitions.contains { $0.name == "Damaged" })
}

@Test @MainActor func fieldTypePicker() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }

    #expect(FieldType.allCases.map(\.studioDisplayName).contains("Image"))
    var pictureID = UUID()
    try journey.edit {
        pictureID = MacItemTypeStudioPolicy.addField(to: &$0)
        $0.fields[2].name = "Picture"
        _ = ItemTypeStudioDraftReducer.changeFieldType(fieldID: pictureID, to: .image, in: &$0)
    }
    let fields = try journey.draft.fields
    #expect(fields.count == 3)
    #expect(fields.first { $0.id == pictureID }?.type == .image)
    #expect(fields.first { $0.id == pictureID }?.name == "Picture")
}

@Test @MainActor func deleteTemplateCancel() async throws {
    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }

    var selection: UUID?
    try journey.edit { selection = CardSetupCollectionPolicy.add(.reverse, to: &$0) }
    let reverseID = try #require(selection)
    try journey.edit {
        let removed = CardSetupCollectionPolicy.remove(reverseID, from: &$0, selection: &selection)
        #expect(removed)
    }
    #expect(CardSetupCollectionPolicy.showsUndoRemoval(in: try journey.draft))
    try journey.edit { let changed = $0.undoLastCardSetupRemoval(); #expect(changed) }
    #expect(try journey.draft.cardSetups.map(\.name) == ["Basic", "Reverse"])
}

@Test @MainActor func cannotDeleteItemTypeWithItems() async throws {
    let journey = try await TemplatesJourney.open(scenario: "deck-with-due-items")
    defer { journey.cleanUp() }

    try journey.selectItemType(named: "Basic")
    let decision = TemplatesNavigatorPolicy.deletionDecision(
        itemCount: try await journey.model.selectedItemTypeDeletionImpact()
    )
    // The action error is shown and no delete confirmation is offered.
    #expect(decision == .blocked("Remove the 3 existing items before deleting this Item Type."))
    await #expect(throws: ItemTypesFeatureError.itemTypeHasItems(3)) {
        try await journey.model.deleteSelectedItemType()
    }
    #expect(journey.visibleItemTypeRowIDs.contains("itemTypeRow-Basic"))
}

/// The XCUITest accessibility audit (contrast, element descriptions) needs a
/// GUI session; this covers the shortcut bindings and the descriptive labels
/// and values the Studio publishes for the fields it adds.
@Test @MainActor func templatesKeyboardShortcut() async throws {
    #expect(TemplatesNavigatorPolicy.openShortcut == KeyboardShortcut("t", modifiers: [.command, .shift]))
    #expect(MacItemTypeStudioPolicy.addFieldShortcut == KeyboardShortcut("f", modifiers: [.command, .shift]))
    #expect(MacItemTypeStudioPolicy.saveShortcut == KeyboardShortcut("s", modifiers: .command))

    let journey = try await TemplatesJourney.newStudio()
    defer { journey.cleanUp() }
    try journey.edit { MacItemTypeStudioPolicy.addField(to: &$0) }

    let draft = try journey.draft
    #expect(draft.fields.count == 3)
    #expect(draft.fields[2].name == "Field 3")
    #expect(MacItemTypeStudioPolicy.fieldCountValue(draft.fields.count) == "3 fields")
    #expect(draft.cardSetups.map(CardSetupCollectionPolicy.removeLabel(for:)) == ["Remove Basic Card setup"])
}
