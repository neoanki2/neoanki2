import NeoAnkiCore

/// What a scope home says when its scope has no items. A deck and the whole
/// library offer Add Item; Unassigned only fills when items are added without
/// a deck, so it explains that instead.
struct ScopeHomeEmptyStatePresentation: Equatable {
    let title: String
    let message: String?
    let systemImage: String
    let actionTitle: String?
    let actionIdentifier: String?
    let contentIdentifier: String

    var offersAddItem: Bool { actionTitle != nil }

    /// The home shows this state, not its due summary, once a loaded scope
    /// has no items.
    static func isShown(isLoading: Bool, itemCount: Int) -> Bool {
        !isLoading && itemCount == 0
    }

    init(scope: DeckScope) {
        switch scope {
        case .allDecks:
            title = "Nothing to Remember Yet"
            message = nil
            systemImage = "rectangle.stack.badge.plus"
            actionTitle = "Add Item"
            actionIdentifier = "addItemEmptyState"
            contentIdentifier = "emptyLibraryState"
        case .unassigned:
            title = "No Unassigned Items"
            message = "Items you add without choosing a deck collect here."
            systemImage = "tray"
            actionTitle = nil
            actionIdentifier = nil
            contentIdentifier = "emptyUnassignedState"
        case .deck:
            title = "No Items in This Deck"
            message = nil
            // Distinct from the whole-library empty state: this deck is
            // empty, the library may not be.
            systemImage = "folder.badge.plus"
            actionTitle = "Add Item"
            actionIdentifier = "addItemEmptyState"
            contentIdentifier = "emptyDeckState"
        }
    }
}
