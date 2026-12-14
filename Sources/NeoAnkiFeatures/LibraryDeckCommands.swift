import Foundation
import NeoAnkiApplication
import NeoAnkiCore

/// What deleting a deck does with its contents. Each shell keeps its own
/// established behavior: the Mac deletes the subtree and every item in it,
/// iOS unassigns the items.
public enum DeckRemoval: Sendable, Equatable {
    /// Deletes the deck, every nested subdeck, and every item they contain,
    /// then collects media no remaining item references.
    case deleteSubtreeAndItems
    /// Commits one of the repository's deletion policies, such as
    /// unassigning the items.
    case policy(DeckDeletionPolicy)

    /// The policy whose impact a confirmation describes.
    public var impactPolicy: DeckDeletionPolicy {
        switch self {
        case .deleteSubtreeAndItems: .deleteSubtreeAndItems
        case let .policy(policy): policy
        }
    }
}

/// Deck input that is rejected before anything is written.
public enum DeckCommandError: LocalizedError, Sendable, Equatable {
    case emptyName
    case negativeNewCardLimit
    case parentNotFound

    public var errorDescription: String? {
        switch self {
        case .emptyName: "Deck name can't be empty."
        case .negativeNewCardLimit: "New cards per day cannot be negative."
        case .parentNotFound: "Parent deck could not be found."
        }
    }
}

/// Deck commands shared by both library shells: create, edit, move, delete,
/// and reset progress, each validated and run under a native command so an
/// uncertain outcome is recovered from its receipt rather than repeated.
/// Shells keep their own error presentation and refresh their read models
/// after a method returns.
@MainActor
public struct LibraryDeckCommands {
    private let library: any LibraryDeckManaging
    private let commandFinished: @MainActor (NativeCommandReceipt?, [String]) -> Void

    /// - Parameter commandFinished: Receives the durable receipt and any
    ///   recovery warnings of each successful command.
    public init(
        library: any LibraryDeckManaging,
        commandFinished: @escaping @MainActor (NativeCommandReceipt?, [String]) -> Void = { _, _ in }
    ) {
        self.library = library
        self.commandFinished = commandFinished
    }

    /// The trimmed name, or `emptyName` when nothing remains.
    public static func validatedName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DeckCommandError.emptyName }
        return trimmed
    }

    public static func validateNewCardLimit(_ limit: Int?) throws {
        if let limit, limit < 0 { throw DeckCommandError.negativeNewCardLimit }
    }

    /// Creates a deck after checking its name, limit, and parent.
    @discardableResult
    public func create(name: String, parentID: UUID?, newCardsPerDay: Int? = nil) async throws -> Deck {
        let trimmed = try Self.validatedName(name)
        try Self.validateNewCardLimit(newCardsPerDay)
        if let parentID {
            do { _ = try await library.deck(id: parentID) } catch { throw DeckCommandError.parentNotFound }
        }
        let deck = Deck(name: trimmed, parentID: parentID, newCardsPerDay: newCardsPerDay)
        let outcome = try await perform("create-deck") { try await library.createDeck(deck) }
        return outcome.value ?? deck
    }

    /// Applies `change` to the stored deck, then validates and saves it.
    public func update(id: UUID, _ change: (inout Deck) -> Void) async throws {
        var deck = try await library.deck(id: id)
        change(&deck)
        deck.name = try Self.validatedName(deck.name)
        try Self.validateNewCardLimit(deck.newCardsPerDay)
        let saved = deck
        _ = try await perform("update-deck", input: try JSONEncoder().encode(saved)) {
            try await library.updateDeck(saved)
        }
    }

    /// Returns false when the deck no longer exists.
    public func move(id: UUID, to destination: DeckMoveDestination) async throws -> Bool {
        let outcome = try await perform("move-deck", input: Data(id.uuidString.utf8)) {
            try await library.moveDeck(id: id, to: destination)
        }
        return outcome.value ?? (outcome.receipt != nil)
    }

    public func deletionImpact(id: UUID, removal: DeckRemoval) async throws -> DeckDeletionImpact {
        try await library.deckDeletionImpact(id: id, policy: removal.impactPolicy)
    }

    /// Returns false when the deck no longer exists.
    public func delete(id: UUID, removal: DeckRemoval, asOf now: Date = .now) async throws -> Bool {
        switch removal {
        case .deleteSubtreeAndItems:
            let outcome = try await perform("delete-deck", input: Data(id.uuidString.utf8)) {
                try await library.deleteDeck(id: id)
            }
            return outcome.value ?? (outcome.receipt != nil)
        case let .policy(policy):
            _ = try await perform("delete-deck", input: Data(id.uuidString.utf8)) {
                try await library.commitDeckDeletion(id: id, policy: policy, asOf: now)
            }
            return true
        }
    }

    /// Returns the number of cards returned to new.
    public func resetProgress(id: UUID, asOf now: Date = .now) async throws -> Int {
        let outcome = try await perform("reset-deck", input: Data(id.uuidString.utf8)) {
            try await library.resetDeckProgress(id: id, asOf: now)
        }
        return outcome.value ?? outcome.affectedCount ?? 0
    }

    private func perform<Value: Sendable>(_ name: String, input: Data = Data(),
        _ operation: () async throws -> Value) async throws -> CommandOutcome<Value> {
        let outcome = try await NativeLibraryCommands.perform(on: library,
            context: NativeCommandContext(operation: name, input: input), operation: operation)
        commandFinished(outcome.receipt, outcome.warnings)
        return outcome
    }
}
