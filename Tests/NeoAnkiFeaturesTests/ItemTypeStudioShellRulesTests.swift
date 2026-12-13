import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

/// Field-list rules and confirmation copy the Mac and iOS Item Type Studio
/// shells each kept a copy of before.
struct ItemTypeStudioShellRulesTests {
    @Test func newFieldsAreNamedFieldNAndSkipNamesInUse() throws {
        var draft = ItemTypeStudioDraft.new()
        let added = draft.appendNewField()
        #expect(draft.fields.map(\.name) == ["Front", "Back", "Field 3"])
        let field = try #require(draft.field(id: added))
        #expect(field.type == .text)
        #expect(!field.isRequired)

        // Removing "Back" leaves two fields; the next proposal must not repeat "Field 3".
        _ = draft.removeField(id: draft.fields[1].id)
        draft.appendNewField()
        #expect(draft.fields.map(\.name) == ["Front", "Field 3", "Field 4"])
    }

    @Test func fieldsMoveOnlyWithinTheList() {
        var draft = ItemTypeStudioDraft.new()
        draft.appendNewField()
        let ids = draft.fields.map(\.id)
        #expect(!draft.canMoveField(ids[0], .up))
        #expect(draft.canMoveField(ids[0], .down))
        #expect(draft.canMoveField(ids[2], .up))
        #expect(!draft.canMoveField(ids[2], .down))
        #expect(!draft.canMoveField(UUID(), .up))
    }

    @Test func renameAndRequiredEditOnlyTheNamedField() {
        var draft = ItemTypeStudioDraft.new()
        let id = draft.fields[1].id
        draft.renameField(id: id, to: "Answer")
        draft.setField(id: id, isRequired: false)
        draft.renameField(id: UUID(), to: "Ignored")
        #expect(draft.fields.map(\.name) == ["Front", "Answer"])
        #expect(draft.fields.map(\.isRequired) == [true, false])
    }

    @Test func fieldRemovalPreviewNamesTheSetupsItWouldClear() throws {
        let draft = ItemTypeStudioDraft.new()
        let setup = try #require(draft.cardSetups.first)
        #expect(draft.cardSetupNamesAffected(byRemovingField: draft.fields[0].id) == [setup.name])
        #expect(draft.cardSetupNamesAffected(byRemovingField: UUID()).isEmpty)

        #expect(ItemTypeStudioShellRules.fieldRemovalMessage(affectedSetupNames: [])
            == "The field is not currently used by a Card setup.")
        #expect(ItemTypeStudioShellRules.fieldRemovalMessage(affectedSetupNames: ["Basic", "Reverse"])
            == "Mappings will be cleared in Basic, Reverse. Repair those Card setups before saving.")
    }

    @Test func discardAndCloseDecisions() throws {
        #expect(!ItemTypeStudioShellRules.requiresDiscardConfirmation(nil))
        // A pristine creation draft is still unsaved work.
        #expect(ItemTypeStudioShellRules.requiresDiscardConfirmation(.new()))

        var fresh = ItemTypeStudioDraft.new()
        fresh.name = "Vocabulary"
        let saved = try fresh.candidateItemType()
        var reopened = ItemTypeStudioDraft(itemType: saved)
        #expect(!ItemTypeStudioShellRules.requiresDiscardConfirmation(reopened))
        #expect(ItemTypeStudioShellRules.closesAfterSave(active: reopened, saved: saved))
        reopened.name = "Edited while saving"
        #expect(ItemTypeStudioShellRules.requiresDiscardConfirmation(reopened))
        #expect(!ItemTypeStudioShellRules.closesAfterSave(active: reopened, saved: saved))
        #expect(!ItemTypeStudioShellRules.closesAfterSave(active: nil, saved: saved))
    }

    @Test func saveConfirmationListsEveryConsequence() {
        let removed = FieldDef(name: "Notes", type: .text, isRequired: false)
        let previous = FieldDef(name: "Back", type: .text, isRequired: true)
        let impact = ItemTypeStudioSaveImpact(
            removedFields: [removed],
            changedFields: [.init(previous: previous, updated: FieldDef(id: previous.id, name: "Back", type: .richText, isRequired: true))],
            schemaChange: .init(affectedItemCount: 2, removedPopulatedFields: ["Notes"], typeChangedPopulatedFields: []),
            removedCardSetups: [.init(id: UUID(), name: "Reverse")],
            generatedCardRetirementCount: 3,
            persistentSpokenResponseCount: 1,
            linkedDeckPaths: ["Spanish", "Spanish › Verbs"]
        )
        #expect(ItemTypeStudioShellRules.saveImpactMessage(impact) == "Remove Notes. Change 1 field definition. "
            + "Affect 2 populated items. Remove Card setups Reverse. Retire 3 generated cards. "
            + "Permanently delete 1 saved spoken response.")
        #expect(ItemTypeStudioShellRules.saveConfirmationMessage(impact)
            == "Changes affect: Spanish, Spanish › Verbs.\n" + ItemTypeStudioShellRules.saveImpactMessage(impact))

        let quiet = ItemTypeStudioSaveImpact(
            removedFields: [], changedFields: [],
            schemaChange: .init(affectedItemCount: 0, removedPopulatedFields: [], typeChangedPopulatedFields: []),
            removedCardSetups: [], generatedCardRetirementCount: 0, persistentSpokenResponseCount: 0
        )
        #expect(ItemTypeStudioShellRules.saveConfirmationMessage(quiet)
            == "Save the complete item type and its Card setups together?")
    }

    @Test func unlockMessageCountsItemsAndDecks() {
        #expect(ItemTypeStudioShellRules.unlockImpactMessage(.init(itemCount: 1, deckCount: 1, unassignedItemCount: 0))
            == "This definition is used by 1 existing item across 1 deck. Unlocking makes it editable without changing its stable identity, so future edits affect all of them.")
        #expect(ItemTypeStudioShellRules.unlockImpactMessage(.init(itemCount: 4, deckCount: 2, unassignedItemCount: 0))
            .hasPrefix("This definition is used by 4 existing items across 2 decks."))
        #expect(ItemTypeStudioShellRules.fieldCountValue(1) == "1 field")
        #expect(ItemTypeStudioShellRules.fieldCountValue(3) == "3 fields")
    }
}
