import Foundation
import NeoAnkiCore

/// Undoable bulk organization of selected items and library-wide tag
/// management. A separate capability keeps existing repository adapters
/// source compatible; native screens require it for these actions.
public protocol LibraryItemOrganizing: Sendable {
    func moveItemsInBatch(_ selection: [ItemMoveSelection], to deckID: UUID?) async throws -> ItemBatchReceipt
    func changeTag(_ tag: String, adding: Bool, itemIDs: Set<UUID>, asOf: Date) async throws -> ItemBatchReceipt
    func setItemsSuspended(_ itemIDs: Set<UUID>, isSuspended: Bool, asOf: Date) async throws -> ItemBatchReceipt
    func forgetItems(_ itemIDs: Set<UUID>, asOf: Date) async throws -> ItemBatchReceipt
    func forgetImpact(_ itemIDs: Set<UUID>) async throws -> ItemForgetImpact
    func renameTagInBatch(from source: String, to destination: String, asOf: Date) async throws -> ItemBatchReceipt
    func removeTagInBatch(_ tag: String, asOf: Date) async throws -> ItemBatchReceipt
    func tagUsage() async throws -> [TagUsage]
    func undoItemBatch(_ receipt: ItemBatchReceipt, asOf: Date) async throws -> ItemBatchUndoResult
}

extension SQLiteLibraryRepository: LibraryItemOrganizing {
    public func moveItemsInBatch(_ selection: [ItemMoveSelection], to deckID: UUID?) async throws -> ItemBatchReceipt {
        try await store.moveItemsInBatch(selection, to: deckID)
    }
    public func changeTag(_ tag: String, adding: Bool, itemIDs: Set<UUID>, asOf: Date) async throws -> ItemBatchReceipt {
        try await store.changeTag(tag, adding: adding, itemIDs: itemIDs, now: asOf)
    }
    public func setItemsSuspended(_ itemIDs: Set<UUID>, isSuspended: Bool, asOf: Date) async throws -> ItemBatchReceipt {
        try await store.setItemsSuspended(itemIDs, isSuspended: isSuspended, now: asOf)
    }
    public func forgetItems(_ itemIDs: Set<UUID>, asOf: Date) async throws -> ItemBatchReceipt {
        try await store.forgetItems(itemIDs, now: asOf)
    }
    public func forgetImpact(_ itemIDs: Set<UUID>) async throws -> ItemForgetImpact {
        try await store.forgetImpact(itemIDs)
    }
    public func renameTagInBatch(from source: String, to destination: String, asOf: Date) async throws -> ItemBatchReceipt {
        try await store.renameTagInBatch(from: source, to: destination, now: asOf)
    }
    public func removeTagInBatch(_ tag: String, asOf: Date) async throws -> ItemBatchReceipt {
        try await store.removeTagInBatch(tag, now: asOf)
    }
    public func tagUsage() async throws -> [TagUsage] { try await store.tagUsage() }
    public func undoItemBatch(_ receipt: ItemBatchReceipt, asOf: Date) async throws -> ItemBatchUndoResult {
        try await store.undoItemBatch(receipt, now: asOf)
    }
}

public struct LibraryOrganizationUnavailable: Error, LocalizedError, Sendable {
    public var errorDescription: String? { "This library cannot organize items in an undoable batch." }
}

/// Wording shared by both platforms for bulk organization results, undo, and
/// the forget confirmation.
public enum ItemBatchPresentation {
    public static func message(for receipt: ItemBatchReceipt) -> String {
        let items = receipt.changedItemCount
        let cards = receipt.changedCardCount
        let tag = receipt.tag.map { "“\($0)”" } ?? "the tag"
        switch receipt.kind {
        case .move:
            return items == 0 ? "The selected items were already there." : "Moved \(count(items, "item"))."
        case .addTag:
            return items == 0 ? "The selected items already have \(tag)." : "Added \(tag) to \(count(items, "item"))."
        case .removeTag:
            return items == 0 ? "No items had \(tag)." : "Removed \(tag) from \(count(items, "item"))."
        case .renameTag:
            return items == 0 ? "No items changed." : "Renamed the tag to \(tag) on \(count(items, "item"))."
        case .suspend:
            return cards == 0 ? "The selected cards were already suspended." : "Suspended \(count(cards, "card")) from \(count(items, "item"))."
        case .unsuspend:
            return cards == 0 ? "None of the selected cards were suspended." : "Unsuspended \(count(cards, "card")) from \(count(items, "item"))."
        case .forget:
            return cards == 0 ? "The selected cards were already new." : "Reset \(count(cards, "card")) to New."
        }
    }

    public static func message(for result: ItemBatchUndoResult) -> String {
        guard result.skipped > 0 else { return "Undone." }
        return "Undone, except \(count(result.skipped, "change")) made obsolete by a later edit."
    }

    public static func forgetTitle(itemCount: Int) -> String {
        itemCount == 1 ? "Forget this item?" : "Forget \(itemCount) items?"
    }

    public static func forgetMessage(_ impact: ItemForgetImpact) -> String {
        guard impact.studiedCardCount > 0 else {
            return "Every card of the selection is already new. Nothing will change."
        }
        return "\(count(impact.studiedCardCount, "studied card")) return to New and are introduced again. "
            + "Their \(count(impact.reviewCount, "review")) stay in your history and statistics "
            + "but no longer affect scheduling. You can undo this until you study them again."
    }

    public static func count(_ value: Int, _ noun: String) -> String {
        "\(value.formatted()) \(value == 1 ? noun : noun + "s")"
    }

    /// An item is suspended only when every one of its cards is; an item
    /// without cards or schedule is never shown as suspended.
    public static func isFullySuspended(_ item: SavedItemSummary) -> Bool {
        guard let schedule = item.schedule, item.cardCount > 0 else { return false }
        return schedule.suspendedCardCount >= item.cardCount
    }

    /// The distinct tags of the selected items in Finder order, for the bulk
    /// tag sheet. Tags that compare equal keep their first-seen order.
    public static func sortedTags(of ids: Set<UUID>, in items: [SavedItemSummary]) -> [String] {
        var seen: Set<String> = []
        return items.lazy.filter { ids.contains($0.id) }.flatMap(\.tags)
            .filter { seen.insert($0).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

/// Tag suggestions for editors: existing tags that match the typed text and
/// are not already on the item, best matches first.
public enum TagSuggestions {
    public static func matches(for input: String, in usage: [TagUsage], excluding current: [String], limit: Int = 8) -> [String] {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let excluded = Set(current)
        let candidates = usage.filter { !excluded.contains($0.name) }
        guard !query.isEmpty else {
            return candidates.sorted { $0.itemCount > $1.itemCount }.prefix(limit).map(\.name)
        }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let prefixed = candidates.filter { $0.name.range(of: query, options: options.union(.anchored)) != nil }
        let contained = candidates.filter {
            $0.name.range(of: query, options: options) != nil
                && $0.name.range(of: query, options: options.union(.anchored)) == nil
        }
        return Array((prefixed + contained).map(\.name).prefix(limit))
    }

    /// Normalizes typed input the way the store does, splitting on commas so
    /// a pasted list becomes several tags.
    public static func parse(_ input: String) -> [String] {
        input.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        }.filter { !$0.isEmpty }
    }

    public static func adding(_ input: String, to tags: [String]) -> [String] {
        var result = tags
        for tag in parse(input) where !result.contains(tag) { result.append(tag) }
        return result
    }
}

public extension NativeLibraryCommands {
    /// Runs one organization batch under a native command so an uncertain
    /// outcome is recovered from its receipt, including the undo token,
    /// instead of being repeated.
    @MainActor
    static func organize(
        on repository: any Sendable,
        context: NativeCommandContext,
        _ operation: (any LibraryItemOrganizing) async throws -> ItemBatchReceipt
    ) async throws -> (receipt: ItemBatchReceipt, command: NativeCommandReceipt?, warnings: [String]) {
        guard let organizer = repository as? any LibraryItemOrganizing else { throw LibraryOrganizationUnavailable() }
        let outcome = try await perform(on: repository, context: context) { try await operation(organizer) }
        if let value = outcome.value { return (value, outcome.receipt, outcome.warnings) }
        guard let data = outcome.receipt?.resultData else { throw DatabaseError.decodingFailed }
        return (try JSONDecoder().decode(ItemBatchReceipt.self, from: data), outcome.receipt, outcome.warnings)
    }

    static func organizer(_ repository: any Sendable) throws -> any LibraryItemOrganizing {
        guard let organizer = repository as? any LibraryItemOrganizing else { throw LibraryOrganizationUnavailable() }
        return organizer
    }
}
