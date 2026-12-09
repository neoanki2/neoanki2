import Foundation
import NeoAnkiCore

public enum SampleDeckError: LocalizedError, Equatable, Sendable {
    case libraryNotEmpty

    public var errorDescription: String? {
        switch self {
        case .libraryNotEmpty: "The sample deck is only offered for an empty library."
        }
    }
}

/// A small, domain-neutral practice deck offered from an empty library. It is
/// created only when the learner asks for it, and afterwards it is ordinary
/// content: it syncs and can be edited or deleted like any other deck.
public enum SampleDeck {
    public static let name = "Sample Deck"

    /// Front and back pairs about studying itself, so the deck is useful in
    /// any subject and teaches the session it is used to try.
    public static let cards: [(front: String, back: String)] = [
        ("What should you do before you reveal an answer?",
         "Try to recall it first. The effort of remembering is what strengthens memory."),
        ("What happens after you grade a card?",
         "NeoAnki2 schedules its next review for shortly before you would likely forget it."),
        ("When should you choose Again?",
         "When you could not recall the answer. The card returns soon for another try."),
        ("Why keep each item small?",
         "One idea per item is quicker to review and easier to remember."),
        ("How do you remove this sample deck?",
         "Choose Remove Sample Deck. The deck is deleted with its items and cards."),
    ]

    /// Creates the deck and its items using the library's Basic item type,
    /// or a fresh Basic copy when it was removed. A failure removes any
    /// partial deck so the empty state can be offered again.
    public static func create(
        on library: any LibraryBrowsing & LibraryItemMutating & LibraryDeckManaging & LibraryItemTypeManaging,
        asOf now: Date = .now
    ) async throws -> UUID {
        guard try await library.scopeSummary(scope: .allDecks, asOf: now).itemCount == 0 else {
            throw SampleDeckError.libraryNotEmpty
        }
        let deck = try await library.createDeck(Deck(name: name))
        do {
            let type = try await basicType(on: library, deckID: deck.id)
            guard type.fields.count >= 2 else { throw DatabaseError.itemTypeNotFound(type.id) }
            for card in cards {
                _ = try await library.createItem(Item(
                    itemTypeID: type.id,
                    fields: [
                        FieldValue(fieldID: type.fields[0].id, value: .text(card.front)),
                        FieldValue(fieldID: type.fields[1].id, value: .text(card.back)),
                    ],
                    deckID: deck.id
                ), asOf: now)
            }
            return deck.id
        } catch {
            try? await library.commitDeckDeletion(id: deck.id, policy: .deleteSubtreeAndItems, asOf: now)
            throw error
        }
    }

    /// Prefers the seeded Basic type, then any type with Basic's exact schema.
    static func basicType(
        on library: any LibraryBrowsing & LibraryItemTypeManaging,
        deckID: UUID
    ) async throws -> ItemType {
        let types = try await library.loadItemTypes().itemTypes
        if let seeded = types.first(where: { $0.id == BuiltInItemTypes.basicID }),
           try seeded.portableSchemaDigest() == BuiltInItemTypes.basic.portableSchemaDigest() {
            return seeded
        }
        let digest = try BuiltInItemTypes.basic.portableSchemaDigest()
        if let match = try types.first(where: { try $0.portableSchemaDigest() == digest }) {
            return match
        }
        return try await library.createItemType(
            BuiltInItemTypes.basic.duplicated(name: BuiltInItemTypes.basic.name),
            deckID: deckID,
            availableEverywhere: false
        )
    }
}
