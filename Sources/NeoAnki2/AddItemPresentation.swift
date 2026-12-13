import Foundation

/// What the item editor shows in each mode. Adding chooses a deck and item
/// type; editing keeps both, because an item's type is fixed once created.
/// The draft decisions themselves live in `AddItemDraftPolicy`.
enum ItemEditorMode: Equatable {
    case adding
    case editing

    var showsDeckAndTypePickers: Bool { self == .adding }
    var title: String { self == .adding ? "Add Item" : "Edit Item" }
    var saveIdentifier: String { self == .adding ? "saveAddItem" : "saveEditItem" }
    var cancelIdentifier: String { self == .adding ? "cancelAddItem" : "cancelEditItem" }
}
