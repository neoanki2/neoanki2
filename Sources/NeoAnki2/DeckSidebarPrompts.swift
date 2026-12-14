import Foundation
import NeoAnkiCore
import NeoAnkiFeatures
import Observation

/// The sidebar's New Deck, Rename, and Delete dialogs. The view presents
/// them; this owns what each one is about and what Cancel and Confirm do, so
/// a cancelled dialog provably leaves the library alone.
@MainActor
@Observable
final class DeckSidebarPrompts {
    var isCreatingDeck = false
    var newDeckName = ""
    private(set) var newDeckParentID: UUID?

    private(set) var deckToRename: DeckSummary?
    var renameText = ""

    private(set) var deckToDelete: DeckSummary?
    private(set) var affectedResponseCount = 0

    var isRenaming: Bool {
        get { deckToRename != nil }
        set { if !newValue { deckToRename = nil } }
    }

    var isConfirmingDeletion: Bool {
        get { deckToDelete != nil }
        set { if !newValue { deckToDelete = nil } }
    }

    var createMessage: String {
        newDeckParentID == nil
            ? "Create a top-level deck for organizing items."
            : "Create a subdeck inside the selected deck."
    }

    var deletionTitle: String {
        deckToDelete.map { "Delete \"\($0.name)\"?" } ?? "Delete deck?"
    }

    var deletionMessage: String {
        let count = affectedResponseCount
        guard count > 0 else {
            return "This permanently deletes the deck, all subdecks, and every item they contain."
        }
        return "This permanently deletes the deck, all subdecks, every item they contain, and \(count) saved spoken \(count == 1 ? "response" : "responses")."
    }

    // MARK: New deck

    func beginNewDeck() {
        newDeckParentID = nil
        newDeckName = ""
        isCreatingDeck = true
    }

    func beginNewSubdeck(parentID: UUID) {
        newDeckParentID = parentID
        newDeckName = ""
        isCreatingDeck = true
    }

    /// The alert's Cancel button; the alert itself clears `isCreatingDeck`.
    func cancelNewDeck() {
        isCreatingDeck = false
    }

    /// Each confirmation reads its dialog's state before returning: SwiftUI
    /// clears the presentation binding as the dialog closes, before the
    /// returned task runs.
    func confirmNewDeck(in decksModel: DeckListFeatureModel) -> Task<Deck?, Never> {
        let name = newDeckName
        let parentID = newDeckParentID
        isCreatingDeck = false
        return Task { await decksModel.createDeck(name: name, parentID: parentID) }
    }

    // MARK: Rename

    func beginRename(_ summary: DeckSummary) {
        deckToRename = summary
        renameText = summary.name
    }

    func cancelRename() {
        deckToRename = nil
    }

    /// The dialog stays bound to its deck when the name is rejected, so the
    /// model's error is shown against the deck being renamed.
    func confirmRename(in decksModel: DeckListFeatureModel) -> Task<Bool, Never> {
        let deck = deckToRename
        let name = renameText
        return Task {
            guard let deck else { return false }
            let renamed = await decksModel.renameDeck(id: deck.id, name: name)
            if renamed { deckToRename = nil }
            return renamed
        }
    }

    // MARK: Delete

    /// Reads what the deletion would remove before asking, so the
    /// confirmation can count saved spoken responses.
    func prepareDeletion(of summary: DeckSummary, in decksModel: DeckListFeatureModel) async {
        guard let impact = await decksModel.deletionImpact(id: summary.id) else { return }
        affectedResponseCount = impact.studyResponseCount
        deckToDelete = summary
    }

    func cancelDeletion() {
        deckToDelete = nil
    }

    func confirmDeletion(in decksModel: DeckListFeatureModel) -> Task<Bool, Never> {
        let deck = deckToDelete
        return Task {
            guard let deck else { return false }
            let deleted = await decksModel.deleteDeck(id: deck.id)
            deckToDelete = nil
            return deleted
        }
    }
}

/// Whether a parent deck row shows its subdecks. The learner opens and closes
/// it; selection only ever opens it, and only to reveal a selected subdeck.
struct DeckDisclosure: Equatable {
    var isExpanded = false

    mutating func reveal(_ selection: DeckListSelection, in node: DeckNode) {
        guard case let .deck(selectedID) = selection,
              Self.contains(selectedID, below: node)
        else { return }
        isExpanded = true
    }

    static func contains(_ id: UUID, below node: DeckNode) -> Bool {
        node.children.contains { $0.id == id || contains(id, below: $0) }
    }
}
