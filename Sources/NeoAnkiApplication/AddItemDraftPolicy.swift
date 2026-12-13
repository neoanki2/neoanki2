import Foundation
import NeoAnkiCore

/// Decisions every New Item form makes about its unsaved draft: when a type
/// or deck change must ask first, and which draft the duplicate lookup reads.
public enum AddItemDraftPolicy {
    public enum TypeSelection: Sendable, Equatable {
        case unchanged
        /// Switch at once; the fields reset to the new type's empty draft.
        case apply
        /// Fields differ between types, so entered content would be cleared.
        case confirmClearingContent
    }

    /// Whether anything that a type change would clear has been entered.
    /// Tags are not counted: they survive type and deck changes.
    public static func hasEnteredContent(_ snapshot: ItemEditorSnapshot) -> Bool {
        snapshot.fieldSpans.values.contains {
            !$0.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
            || snapshot.fieldText.values.contains {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            || snapshot.listRows.values.contains { !$0.isEmpty }
            || !snapshot.fieldOcclusions.isEmpty
            || !snapshot.fieldMedia.isEmpty
            || snapshot.fieldMediaAltText.values.contains {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            || snapshot.fieldClozeBlanks.values.contains { !$0.isEmpty }
    }

    public enum DeckSelection: Sendable, Equatable {
        /// Move the draft to the chosen deck. An untouched draft also takes
        /// that deck's preferred item type.
        case apply(resolvesItemType: Bool)
        /// The draft's type is unavailable in that deck; ask before changing.
        case confirmTypeUnavailable
    }

    public static func deckSelection(
        draft: ItemEditorSnapshot,
        currentItemTypeID: ItemType.ID?,
        availableItemTypeIDs: [ItemType.ID]
    ) -> DeckSelection {
        let hasContent = hasEnteredContent(draft)
        if hasContent, let currentItemTypeID, !availableItemTypeIDs.contains(currentItemTypeID) {
            return .confirmTypeUnavailable
        }
        return .apply(resolvesItemType: !hasContent)
    }

    public static func typeSelection(
        from current: ItemType.ID?,
        to requested: ItemType.ID?,
        draft: ItemEditorSnapshot
    ) -> TypeSelection {
        guard requested != current else { return .unchanged }
        return hasEnteredContent(draft) ? .confirmClearingContent : .apply
    }

    /// The item a new draft would save, used only to look for duplicates.
    /// It is nil until the draft is complete and has a first-field key. The
    /// identity is the type's, so the candidate is stable while typing.
    public static func duplicateCandidate(
        _ snapshot: ItemEditorSnapshot,
        itemType: ItemType,
        locale: Locale = .current
    ) -> Item? {
        guard let fields = try? ItemEditorState.fields(from: snapshot, itemType: itemType, preserving: nil, locale: locale)
        else { return nil }
        let item = Item(id: itemType.id, itemTypeID: itemType.id, fields: fields)
        return ItemSearchIndexEntry.firstFieldKey(of: item, in: itemType) == nil ? nil : item
    }
}
