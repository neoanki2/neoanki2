import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI

/// Field-editor control bindings shared by the Mac and iOS Item Type Studio
/// shells. Each writes one complete draft back through `draft`, so a shell's
/// own guard (such as the Mac mounted-draft check) still applies.
public enum ItemTypeStudioFieldBindings {
    public static func name(_ fieldID: UUID, in draft: Binding<ItemTypeStudioDraft>) -> Binding<String> {
        Binding(
            get: { draft.wrappedValue.field(id: fieldID)?.name ?? "" },
            set: { value in
                var current = draft.wrappedValue
                guard current.field(id: fieldID) != nil else { return }
                current.renameField(id: fieldID, to: value)
                draft.wrappedValue = current
            }
        )
    }

    /// Changing a type also refreshes the recommendations of affected setups.
    public static func type(_ fieldID: UUID, in draft: Binding<ItemTypeStudioDraft>) -> Binding<FieldType> {
        Binding(
            get: { draft.wrappedValue.field(id: fieldID)?.type ?? .text },
            set: { value in
                var current = draft.wrappedValue
                guard current.field(id: fieldID) != nil else { return }
                ItemTypeStudioDraftReducer.changeFieldType(fieldID: fieldID, to: value, in: &current)
                draft.wrappedValue = current
            }
        )
    }

    public static func isRequired(_ fieldID: UUID, in draft: Binding<ItemTypeStudioDraft>) -> Binding<Bool> {
        Binding(
            get: { draft.wrappedValue.field(id: fieldID)?.isRequired ?? false },
            set: { value in
                var current = draft.wrappedValue
                guard current.field(id: fieldID) != nil else { return }
                current.setField(id: fieldID, isRequired: value)
                draft.wrappedValue = current
            }
        )
    }
}
