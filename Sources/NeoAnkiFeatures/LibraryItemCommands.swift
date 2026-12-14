import Foundation
import NeoAnkiApplication
import NeoAnkiCore

/// Item commands shared by both library shells: create, edit, move, delete,
/// and source removal. Each runs under a native command, so an uncertain
/// outcome is recovered from its receipt instead of being repeated. Shells
/// keep their own error presentation and patch or refresh their read models
/// after a method returns.
@MainActor
public struct LibraryItemCommands {
    private let library: any LibraryBrowsing & LibraryItemMutating
    private let commandBoundary: @MainActor () -> Void
    private let commandFinished: @MainActor (NativeCommandReceipt?, [String]) -> Void

    /// - Parameters:
    ///   - commandBoundary: Runs immediately before and after each command,
    ///     including a failed one. The Mac browser uses it to discard read
    ///     snapshots that overlap the write.
    ///   - commandFinished: Receives the durable receipt and any recovery
    ///     warnings of each successful command.
    public init(
        library: any LibraryBrowsing & LibraryItemMutating,
        commandBoundary: @escaping @MainActor () -> Void = {},
        commandFinished: @escaping @MainActor (NativeCommandReceipt?, [String]) -> Void = { _, _ in }
    ) {
        self.library = library
        self.commandBoundary = commandBoundary
        self.commandFinished = commandFinished
    }

    /// Saves a new item drafted in either shell's New Item form. Validation
    /// and the field codec are the draft's, so both shells save the same item
    /// for the same input. The saved row, or `nil` when the outcome was
    /// recovered from a receipt.
    public func create(_ draft: ItemEditorDraft, asOf now: Date = .now) async throws -> SavedItemSummary? {
        try await create(try draft.item(), asOf: now)
    }

    /// The saved row, or `nil` when the outcome was recovered from a receipt.
    public func create(_ item: Item, asOf now: Date = .now) async throws -> SavedItemSummary? {
        try await perform("create-item", input: try JSONEncoder().encode(item)) {
            try await library.createItem(item, asOf: now)
        }.value
    }

    /// Saves an edit of `stored`, invalidating speech derived from text the
    /// edit changed. Returns the committed item and its saved row, which is
    /// `nil` when the outcome was recovered from a receipt.
    public func commitEdit(_ item: Item, stored: (item: Item, itemType: ItemType)?,
                           asOf now: Date = .now) async throws -> (item: Item, row: SavedItemSummary?) {
        let updated = stored.map {
            ContextDerivedContent.invalidatingSpeech(in: item, original: $0.item, type: $0.itemType)
        } ?? item
        let outcome = try await perform("update-item", input: try JSONEncoder().encode(updated)) {
            try await library.updateItem(updated, asOf: now)
        }
        return (updated, outcome.value)
    }

    /// Moves the selected rows as one batch, validating each row's expected
    /// deck. Undoable through `organizer` when the library supports it.
    /// Returns the number of items moved.
    public func move(_ ids: Set<UUID>, rows: [SavedItemSummary], to deckID: UUID?,
                     organizer: LibraryItemOrganizer) async throws -> Int {
        let selection = try NativeLibraryCommands.selection(ids, rows: rows)
        if organizer.isSupported {
            return try await organizer.move(selection, ids: ids, to: deckID).selectedItemCount
        }
        let outcome = try await perform("move", input: Self.input(ids), count: ids.count) {
            try await NativeLibraryCommands.move(on: library, selection: selection, to: deckID)
        }
        return outcome.value ?? outcome.affectedCount ?? 0
    }

    /// Deletes the items together. Returns the number deleted.
    public func delete(_ ids: Set<UUID>, asOf now: Date = .now) async throws -> Int {
        let outcome = try await perform("delete", input: Self.input(ids), count: ids.count) {
            try await NativeLibraryCommands.delete(on: library, ids: ids, asOf: now)
        }
        return outcome.value ?? outcome.affectedCount ?? 0
    }

    /// Removes an item's source; fields, cards, and schedules are unchanged.
    /// Throws `itemNotFound` when the item no longer exists.
    public func removeSource(itemID: UUID, asOf now: Date = .now) async throws {
        let outcome = try await perform("remove-item-source", input: Data(itemID.uuidString.utf8)) {
            try await library.setItemSource(nil, itemID: itemID, asOf: now)
        }
        guard outcome.value == true else { throw DatabaseError.itemNotFound(itemID) }
    }

    /// Runs any other library write under a native command with the same
    /// boundary and receipt handling.
    public func perform<Value: Sendable>(_ name: String, input: Data = Data(), count: Int = 1,
        _ operation: () async throws -> Value) async throws -> CommandOutcome<Value> {
        commandBoundary()
        defer { commandBoundary() }
        let outcome = try await NativeLibraryCommands.perform(on: library,
            context: NativeCommandContext(operation: name, input: input, expectedCount: count), operation: operation)
        commandFinished(outcome.receipt, outcome.warnings)
        return outcome
    }

    private static func input(_ ids: Set<UUID>) -> Data {
        Data(ids.sorted { $0.uuidString < $1.uuidString }.description.utf8)
    }
}
