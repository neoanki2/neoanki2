import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Observation

/// What a JSON or CSV import added and which rows it left out.
public struct ImportReport: Sendable, Equatable {
    public let importedCount: Int
    public let skippedRows: [ImportSkippedRow]

    public init(importedCount: Int, skippedRows: [ImportSkippedRow] = []) {
        self.importedCount = importedCount
        self.skippedRows = skippedRows
    }

    public var summary: String {
        skippedRows.isEmpty
            ? "Imported \(importedCount) \(importedCount == 1 ? "item" : "items")"
            : ImportSkipPresentation.summary(imported: importedCount, skipped: skippedRows.count)
    }
}

/// A named library search.
public struct SavedLibraryFilter: Sendable, Equatable, Codable, Identifiable, Hashable {
    public var id: UUID
    public var name: String
    public var query: String

    public init(id: UUID = UUID(), name: String, query: String) {
        self.id = id
        self.name = name
        self.query = query
    }
}

/// Saved searches, kept on this device.
///
/// Device-local by design: a saved filter is a view preference, not library
/// content. Keeping it out of SQLite avoids a new synchronized record type
/// and the conflict rules that would come with it, and a filter that names a
/// tag or deck missing on another device would only match nothing there.
@MainActor @Observable
public final class SavedLibraryFiltersModel {
    public static let defaultsKey = "NeoAnkiSavedLibraryFilters"
    public private(set) var filters: [SavedLibraryFilter] = []
    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([SavedLibraryFilter].self, from: data) {
            filters = decoded
        }
    }

    /// Saves the canonical form of `query` under `name`. Reusing a name
    /// replaces that filter. Empty names or queries are ignored.
    @discardableResult
    public func save(name: String, query: String) -> SavedLibraryFilter? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonical = LibrarySearchQuery(parsing: query).text
        guard !name.isEmpty, !canonical.isEmpty else { return nil }
        if let index = filters.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            filters[index].query = canonical
            filters[index].name = name
            persist()
            return filters[index]
        }
        let filter = SavedLibraryFilter(name: name, query: canonical)
        filters.append(filter)
        filters.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        persist()
        return filter
    }

    public func delete(_ id: SavedLibraryFilter.ID) {
        filters.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(filters) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

/// Choices offered by the filter menus, gathered from the loaded library.
public struct LibraryFilterOptions: Sendable, Equatable {
    public var tags: [String]
    public var itemTypes: [String]
    public var decks: [String]

    public init(tags: [String] = [], itemTypes: [String] = [], decks: [String] = []) {
        self.tags = tags
        self.itemTypes = itemTypes
        self.decks = decks
    }

    public init(rows: [SavedItemSummary], itemTypes: [ItemType], decks: [DeckSummary]) {
        self.init(facets: LibraryFilterRowFacets(rows: rows), itemTypes: itemTypes, decks: decks)
    }

    /// Cheap enough for a view body: the row scan happened in `facets`.
    public init(facets: LibraryFilterRowFacets, itemTypes: [ItemType], decks: [DeckSummary]) {
        let order: (String, String) -> Bool = { $0.localizedStandardCompare($1) == .orderedAscending }
        tags = facets.tags
        self.itemTypes = Array(facets.itemTypeNames.union(itemTypes.map(\.name))).sorted(by: order)
        self.decks = LibrarySearchExecution.deckPaths(decks)
    }
}

/// The part of the filter menus that depends on every loaded row. Computing it
/// scans and sorts the whole library, so views derive it once per load, off
/// the main actor, instead of on every body evaluation.
public struct LibraryFilterRowFacets: Sendable, Equatable {
    public var tags: [String]
    public var itemTypeNames: Set<String>

    public init(tags: [String] = [], itemTypeNames: Set<String> = []) {
        self.tags = tags
        self.itemTypeNames = itemTypeNames
    }

    public init(rows: [SavedItemSummary]) {
        tags = Array(Set(rows.lazy.flatMap(\.tags))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        itemTypeNames = Set(rows.lazy.map(\.itemTypeName))
    }
}
