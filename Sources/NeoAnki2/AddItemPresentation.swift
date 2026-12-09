import Foundation
import NeoAnkiApplication
import NeoAnkiCore

/// What the item editor shows in each mode. Adding chooses a deck and item
/// type; editing keeps both, because an item's type is fixed once created.
enum ItemEditorMode: Equatable {
    case adding
    case editing

    var showsDeckAndTypePickers: Bool { self == .adding }
    var title: String { self == .adding ? "Add Item" : "Edit Item" }
    var saveIdentifier: String { self == .adding ? "saveAddItem" : "saveEditItem" }
    var cancelIdentifier: String { self == .adding ? "cancelAddItem" : "cancelEditItem" }
}

/// Decisions the Add Item form makes about its unsaved draft.
enum AddItemDraftPolicy {
    enum TypeSelection: Equatable {
        case unchanged
        /// Switch at once; the fields reset to the new type's empty draft.
        case apply
        /// Fields differ between types, so entered content would be cleared.
        case confirmClearingContent
    }

    static func hasEnteredContent(_ snapshot: ItemEditorSnapshot) -> Bool {
        snapshot.fieldSpans.values.contains {
            !SpanFormatting.plainText(from: $0)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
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

    enum DeckSelection: Equatable {
        /// Move the draft to the chosen deck. An untouched draft also takes
        /// that deck's preferred item type.
        case apply(resolvesItemType: Bool)
        /// The draft's type is unavailable in that deck; ask before changing.
        case confirmTypeUnavailable
    }

    static func deckSelection(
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

    static func typeSelection(
        from current: ItemType.ID?,
        to requested: ItemType.ID?,
        draft: ItemEditorSnapshot
    ) -> TypeSelection {
        guard requested != current else { return .unchanged }
        return hasEnteredContent(draft) ? .confirmClearingContent : .apply
    }
}
