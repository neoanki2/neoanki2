import Foundation
import NeoAnkiCore

/// Field-aware search and duplicate lookups. A separate capability keeps
/// existing repository adapters source compatible; without it, search falls
/// back to the visible prompt, answer, and type name, and editors show no
/// duplicate notice.
public protocol LibrarySearching: Sendable {
    func resolveSearch(_ query: LibrarySearchQuery, asOf: Date) async throws -> LibrarySearchResolution
    func possibleDuplicates(of item: Item, limit: Int) async throws -> [ItemDuplicateMatch]
}

/// Native JSON/CSV import that reports rows skipped as already present.
public protocol LibraryImportReporting: Sendable {
    func importItemOutcome(_ data: Data, format: NativeImportFormat, itemTypeID: UUID?,
        destinationDeckID: UUID?, context: ImportContext, asOf: Date) async throws -> ItemImportOutcome
}

extension SQLiteLibraryRepository: LibrarySearching {
    public func resolveSearch(_ query: LibrarySearchQuery, asOf: Date) async throws -> LibrarySearchResolution {
        try await store.resolveSearch(query, asOf: asOf)
    }

    public func possibleDuplicates(of item: Item, limit: Int) async throws -> [ItemDuplicateMatch] {
        try await store.possibleDuplicates(of: item, limit: limit)
    }

    public func duplicateItemIDs(of id: UUID) async throws -> [UUID] {
        try await store.duplicateItemIDs(of: id)
    }
}

extension SQLiteLibraryRepository: LibraryImportReporting {
    public func importItemOutcome(_ data: Data, format: NativeImportFormat, itemTypeID: UUID?,
        destinationDeckID: UUID?, context: ImportContext, asOf: Date) async throws -> ItemImportOutcome {
        // Native import sheets report every row-level problem in one pass.
        switch format {
        case .json:
            try await store.importItemOutcome(from: data, adapter: JSONImportAdapter(),
                itemTypeID: itemTypeID, context: context, destinationDeckID: destinationDeckID,
                collectingRowIssues: true, now: asOf)
        case let .csv(name):
            try await store.importItemOutcome(from: data, adapter: CSVImportAdapter(itemTypeName: name),
                itemTypeID: itemTypeID, context: context, destinationDeckID: destinationDeckID,
                collectingRowIssues: true, now: asOf)
        }
    }
}

public enum LibrarySearchExecution {
    /// Resolves library facts through `library` when it can search, then
    /// filters `items` off the caller's actor. Returns nil when cancelled.
    public static func filter(
        _ items: [SavedItemSummary],
        query: LibrarySearchQuery,
        library: any Sendable,
        asOf now: Date = .now
    ) async -> [SavedItemSummary]? {
        guard !query.isEmpty else { return items }
        var resolution = LibrarySearchResolution.unresolved
        if let searcher = library as? any LibrarySearching,
           let resolved = try? await searcher.resolveSearch(query, asOf: now) {
            resolution = resolved
        }
        guard !Task.isCancelled else { return nil }
        let worker = Task.detached(priority: .userInitiated) { () -> [SavedItemSummary]? in
            let matcher = LibrarySearchMatcher(query: query, resolution: resolution, now: now)
            var matched: [SavedItemSummary] = []
            for (offset, item) in items.enumerated() {
                if offset.isMultiple(of: 256), Task.isCancelled { return nil }
                if matcher.matches(item) { matched.append(item) }
            }
            return matched
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    /// Possible duplicates of a draft being created, or none when the
    /// library cannot answer.
    public static func possibleDuplicates(of item: Item, library: any Sendable, limit: Int = 3) async -> [ItemDuplicateMatch] {
        guard let searcher = library as? any LibrarySearching else { return [] }
        return (try? await searcher.possibleDuplicates(of: item, limit: limit)) ?? []
    }

    /// Filter-menu choices: `::` paths for nested decks so each is unique.
    public static func deckPaths(_ decks: [DeckSummary]) -> [String] {
        let byID = Dictionary(uniqueKeysWithValues: decks.map { ($0.id, $0) })
        return decks.map { deck in
            var components = [deck.name]
            var visited: Set<UUID> = [deck.id]
            var parentID = deck.parentID
            while let id = parentID, let parent = byID[id], visited.insert(id).inserted {
                components.insert(parent.name, at: 0)
                parentID = parent.parentID
            }
            return components.joined(separator: LibrarySearchQuery.pathSeparator)
        }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

public extension NativeLibraryCommands {
    /// Imports with skipped-row reporting when the library supports it.
    @MainActor
    static func importItemOutcome(on repository: any LibraryImporting, data: Data,
        format: NativeImportFormat, itemTypeID: UUID?, deckID: UUID?,
        context: ImportContext, asOf: Date) async throws -> ItemImportOutcome {
        if let reporting = repository as? any LibraryImportReporting {
            return try await reporting.importItemOutcome(data, format: format, itemTypeID: itemTypeID,
                destinationDeckID: deckID, context: context, asOf: asOf)
        }
        return ItemImportOutcome(imported: try await importItems(on: repository, data: data, format: format,
            itemTypeID: itemTypeID, deckID: deckID, context: context, asOf: asOf))
    }

    /// Command identity includes the skip choice, so a receipt for one
    /// variant never answers the other.
    static func importOperationName(_ format: String, skipsExistingItems: Bool) -> String {
        "import-\(format)" + (skipsExistingItems ? "-skip-existing" : "")
    }
}

/// Wording shared by both platforms for skipped import rows.
public enum ImportSkipPresentation {
    public static func summary(imported: Int, skipped: Int) -> String {
        let items = imported == 1 ? "1 item" : "\(imported.formatted()) items"
        let rows = skipped == 1 ? "1 row" : "\(skipped.formatted()) rows"
        return "Imported \(items). Skipped \(rows) already in your library."
    }

    public static let reason = "Already in your library"
}
