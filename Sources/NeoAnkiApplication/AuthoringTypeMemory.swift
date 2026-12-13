import Foundation
import NeoAnkiCore

/// The item type last used to add an item, remembered per library and
/// destination deck so both platforms reopen the add flow on the same type.
public struct AuthoringTypeMemory {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Unassigned items share one remembered type per library.
    public static func key(libraryID: UUID, deckID: UUID?) -> String {
        "authoring.type.\(libraryID).\(deckID?.uuidString ?? "unassigned")"
    }

    /// A remembered type is kept only while the deck still offers it;
    /// otherwise the deck's automatic type applies, which may be none.
    public static func resolve(remembered: UUID?, choices: AuthoringItemTypes) -> UUID? {
        remembered.flatMap { id in choices.itemTypes.contains { $0.id == id } ? id : nil } ?? choices.automaticItemTypeID
    }

    public func rememberedTypeID(libraryID: UUID, deckID: UUID?) -> UUID? {
        defaults.string(forKey: Self.key(libraryID: libraryID, deckID: deckID)).flatMap(UUID.init(uuidString:))
    }

    public func selection(libraryID: UUID, deckID: UUID?, choices: AuthoringItemTypes) -> UUID? {
        Self.resolve(remembered: rememberedTypeID(libraryID: libraryID, deckID: deckID), choices: choices)
    }

    public func remember(_ itemTypeID: UUID, libraryID: UUID, deckID: UUID?) {
        defaults.set(itemTypeID.uuidString, forKey: Self.key(libraryID: libraryID, deckID: deckID))
    }
}
