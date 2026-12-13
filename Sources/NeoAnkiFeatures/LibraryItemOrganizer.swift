import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Observation

/// Undoable bulk organization shared by both library shells: move, tag,
/// suspend, forget, library-wide tag management, and undo of the latest batch.
///
/// Each batch runs under a native command, so an uncertain outcome is
/// recovered from its receipt instead of being repeated. The organizer owns the
/// undo token and its result message; shells keep their own error presentation
/// and refresh their read models after a method returns successfully.
@MainActor @Observable
public final class LibraryItemOrganizer {
    /// The latest undoable batch, offered until another batch replaces it or
    /// the learner dismisses it.
    public private(set) var lastBatch: ItemBatchReceipt?
    /// The result of the latest batch or undo, worded for both platforms.
    public private(set) var message: String?

    @ObservationIgnored private let library: any Sendable
    @ObservationIgnored private let commandBoundary: @MainActor () -> Void
    @ObservationIgnored private let commandFinished: @MainActor (NativeCommandReceipt?, [String]) -> Void

    /// - Parameters:
    ///   - commandBoundary: Runs immediately before and after each batch
    ///     command, including a failed one. The Mac shell uses it to invalidate
    ///     read snapshots that overlap the write.
    ///   - commandFinished: Receives the durable command receipt and any
    ///     recovery warnings of a successful batch.
    public init(
        library: any Sendable,
        commandBoundary: @escaping @MainActor () -> Void = {},
        commandFinished: @escaping @MainActor (NativeCommandReceipt?, [String]) -> Void = { _, _ in }
    ) {
        self.library = library
        self.commandBoundary = commandBoundary
        self.commandFinished = commandFinished
    }

    public var isSupported: Bool { library is any LibraryItemOrganizing }

    @discardableResult
    public func move(_ selection: [ItemMoveSelection], ids: Set<UUID>, to deckID: UUID?) async throws -> ItemBatchReceipt {
        try await run("move", ids: ids, extra: deckID?.uuidString ?? "unassigned") {
            try await $0.moveItemsInBatch(selection, to: deckID)
        }
    }

    @discardableResult
    public func changeTag(_ tag: String, adding: Bool, itemIDs: Set<UUID>, asOf now: Date = .now) async throws -> ItemBatchReceipt {
        try await run(adding ? "add-tag" : "remove-tag", ids: itemIDs, extra: tag) {
            try await $0.changeTag(tag, adding: adding, itemIDs: itemIDs, asOf: now)
        }
    }

    @discardableResult
    public func setSuspended(_ itemIDs: Set<UUID>, isSuspended: Bool, asOf now: Date = .now) async throws -> ItemBatchReceipt {
        try await run(isSuspended ? "suspend" : "unsuspend", ids: itemIDs) {
            try await $0.setItemsSuspended(itemIDs, isSuspended: isSuspended, asOf: now)
        }
    }

    public func forgetImpact(_ itemIDs: Set<UUID>) async throws -> ItemForgetImpact {
        try await NativeLibraryCommands.organizer(library).forgetImpact(itemIDs)
    }

    @discardableResult
    public func forget(_ itemIDs: Set<UUID>, asOf now: Date = .now) async throws -> ItemBatchReceipt {
        try await run("forget", ids: itemIDs) { try await $0.forgetItems(itemIDs, asOf: now) }
    }

    /// Library-wide tag counts; empty when the library cannot organize items.
    public func tagUsage() async throws -> [TagUsage] {
        guard let organizer = library as? any LibraryItemOrganizing else { return [] }
        return try await organizer.tagUsage()
    }

    /// Renaming onto an existing tag merges the two.
    @discardableResult
    public func renameTag(_ source: String, to destination: String, asOf now: Date = .now) async throws -> ItemBatchReceipt {
        try await run("rename-tag", ids: [], extra: source + "\u{0}" + destination) {
            try await $0.renameTagInBatch(from: source, to: destination, asOf: now)
        }
    }

    @discardableResult
    public func removeTag(_ tag: String, asOf now: Date = .now) async throws -> ItemBatchReceipt {
        try await run("remove-tag-everywhere", ids: [], extra: tag) {
            try await $0.removeTagInBatch(tag, asOf: now)
        }
    }

    /// Reverts the latest batch. Returns false when there was nothing to undo.
    @discardableResult
    public func undoLastBatch(asOf now: Date = .now) async throws -> Bool {
        guard let batch = lastBatch else { return false }
        let result = try await NativeLibraryCommands.organizer(library).undoItemBatch(batch, asOf: now)
        lastBatch = nil
        message = ItemBatchPresentation.message(for: result)
        return true
    }

    public func dismissMessage() {
        lastBatch = nil
        message = nil
    }

    /// The command's request hash covers every input that distinguishes one
    /// batch from another: the selection, plus the tag or destination.
    static func requestInput(ids: Set<UUID>, extra: String) -> Data {
        Data((ids.map(\.uuidString).sorted().joined(separator: ",") + "\u{0}" + extra).utf8)
    }

    private func run(_ name: String, ids: Set<UUID>, extra: String = "",
                     _ operation: (any LibraryItemOrganizing) async throws -> ItemBatchReceipt) async throws -> ItemBatchReceipt {
        commandBoundary()
        defer { commandBoundary() }
        let context = NativeCommandContext(operation: name, input: Self.requestInput(ids: ids, extra: extra),
                                           expectedCount: max(ids.count, 1))
        let (receipt, command, warnings) = try await NativeLibraryCommands.organize(on: library, context: context, operation)
        commandFinished(command, warnings)
        lastBatch = receipt.isEmpty ? nil : receipt
        message = ItemBatchPresentation.message(for: receipt)
        return receipt
    }
}
