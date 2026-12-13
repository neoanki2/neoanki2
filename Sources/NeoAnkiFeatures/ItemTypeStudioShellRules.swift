import Foundation
import NeoAnkiApplication
import NeoAnkiCore

/// Field-list edits both Item Type Studio shells offer. The Mac and iOS views
/// bind controls to these and keep only focus, navigation, and dialogs.
public extension ItemTypeStudioDraft {
    func field(id: UUID) -> ItemTypeFieldDraft? {
        fields.first { $0.id == id }
    }

    func canMoveField(_ id: UUID, _ direction: ItemTypeStudioFieldMoveDirection) -> Bool {
        guard let index = fields.firstIndex(where: { $0.id == id }) else { return false }
        switch direction {
        case .up: return index > fields.startIndex
        case .down: return index < fields.index(before: fields.endIndex)
        }
    }

    /// Appends an optional text field named "Field N" and returns its identity
    /// for focus. N starts at the new field count and skips names already in
    /// use, so adding after a removal never proposes a duplicate name.
    @discardableResult
    mutating func appendNewField() -> UUID {
        let used = Set(fields.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var number = fields.count + 1
        while used.contains("field \(number)") { number += 1 }
        let field = ItemTypeFieldDraft(name: "Field \(number)", type: .text, isRequired: false)
        fields.append(field)
        return field.id
    }

    mutating func renameField(id: UUID, to name: String) {
        guard let index = fields.firstIndex(where: { $0.id == id }) else { return }
        fields[index].name = name
    }

    mutating func setField(id: UUID, isRequired: Bool) {
        guard let index = fields.firstIndex(where: { $0.id == id }) else { return }
        fields[index].isRequired = isRequired
    }

    /// Names of the Card setups whose mappings removing the field would clear.
    /// Computed through the same mutation that confirmation applies, so it
    /// includes references held in reversible editing state, such as an Audio
    /// Submission setup's stashed expected answers.
    func cardSetupNamesAffected(byRemovingField fieldID: UUID) -> [String] {
        var preview = self
        let changes = preview.removeField(id: fieldID)
        return cardSetups.compactMap { setup in
            changes.affectedCardSetupIDs.contains(setup.id) ? setup.name : nil
        }
    }
}

/// Document-level decisions and confirmation copy shared by the Mac and iOS
/// Item Type Studio shells.
public enum ItemTypeStudioShellRules {
    /// A pristine creation draft is still unsaved work: dismissing it loses
    /// the new stable identity, fields, and prefilled Card setup together.
    public static func requiresDiscardConfirmation(_ draft: ItemTypeStudioDraft?) -> Bool {
        guard let draft else { return false }
        return draft.originalSnapshot == nil || draft.isDirty
    }

    /// commitSave rebases edits made while persistence was awaiting the
    /// repository. Close only the clean saved draft; retain any newer or
    /// different draft so a reentrant edit is never erased.
    public static func closesAfterSave(active: ItemTypeStudioDraft?, saved: ItemType) -> Bool {
        guard let active else { return false }
        return active.id == saved.id
            && active.originalSnapshot == saved
            && active.isDirty == false
    }

    public static func fieldCountValue(_ count: Int) -> String {
        count == 1 ? "1 field" : "\(count) fields"
    }

    /// The field-removal confirmation's explanation.
    public static func fieldRemovalMessage(affectedSetupNames: [String]) -> String {
        guard !affectedSetupNames.isEmpty else {
            return "The field is not currently used by a Card setup."
        }
        return "Mappings will be cleared in \(affectedSetupNames.joined(separator: ", ")). Repair those Card setups before saving."
    }

    public static let fieldMappingsClearedNotice =
        "Field mappings were cleared. Repair the affected Card setups before saving."

    /// The save confirmation's explanation, led by the shared decks it affects.
    public static func saveConfirmationMessage(_ impact: ItemTypeStudioSaveImpact) -> String {
        let decks = impact.linkedDeckPaths.isEmpty
            ? ""
            : "Changes affect: " + impact.linkedDeckPaths.joined(separator: ", ") + ".\n"
        return decks + saveImpactMessage(impact)
    }

    /// What saving will do, one sentence per consequence.
    public static func saveImpactMessage(_ impact: ItemTypeStudioSaveImpact) -> String {
        var messages: [String] = []
        if let preview = impact.cardCreationPreview {
            messages.append(CardCreationExplanation.message(for: preview))
        }
        if !impact.removedFields.isEmpty {
            messages.append("Remove \(impact.removedFields.map(\.name).joined(separator: ", ")).")
        }
        if !impact.changedFields.isEmpty {
            messages.append("Change \(impact.changedFields.count) field definition\(impact.changedFields.count == 1 ? "" : "s").")
        }
        if impact.schemaChange.affectedItemCount > 0 {
            let count = impact.schemaChange.affectedItemCount
            messages.append("Affect \(count) populated item\(count == 1 ? "" : "s").")
        }
        if !impact.removedCardSetups.isEmpty {
            messages.append("Remove Card setups \(impact.removedCardSetups.map(\.name).joined(separator: ", ")).")
        }
        if impact.cardCreationPreview == nil, impact.generatedCardRetirementCount > 0 {
            let count = impact.generatedCardRetirementCount
            messages.append("Retire \(count) generated card\(count == 1 ? "" : "s").")
        }
        if impact.persistentSpokenResponseCount > 0 {
            let count = impact.persistentSpokenResponseCount
            messages.append("Permanently delete \(count) saved spoken response\(count == 1 ? "" : "s").")
        }
        return messages.isEmpty
            ? "Save the complete item type and its Card setups together?"
            : messages.joined(separator: " ")
    }

    /// The unlock confirmation's explanation for a deck-provided item type.
    public static func unlockImpactMessage(_ impact: ItemTypeEditingImpact) -> String {
        let items = impact.itemCount == 1 ? "1 existing item" : "\(impact.itemCount) existing items"
        let decks = impact.deckCount == 1 ? "1 deck" : "\(impact.deckCount) decks"
        return "This definition is used by \(items) across \(decks). Unlocking makes it editable without changing its stable identity, so future edits affect all of them."
    }
}
