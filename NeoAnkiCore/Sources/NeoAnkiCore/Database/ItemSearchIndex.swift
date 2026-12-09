import Foundation

/// An existing item that a draft may duplicate.
public struct ItemDuplicateMatch: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let title: String
    public let deckID: UUID?
    /// True when every field matches after normalization, not only the
    /// first field.
    public let hasSameContent: Bool

    public init(id: UUID, title: String, deckID: UUID?, hasSameContent: Bool) {
        self.id = id
        self.title = title
        self.deckID = deckID
        self.hasSameContent = hasSameContent
    }
}

/// An import row left out because the library already holds its content.
public struct ImportSkippedRow: Sendable, Equatable, Hashable {
    public let row: Int
    public let existingItemID: UUID

    public init(row: Int, existingItemID: UUID) {
        self.row = row
        self.existingItemID = existingItemID
    }
}

/// The result of a JSON or CSV import.
public struct ItemImportOutcome: Sendable, Equatable {
    public let imported: [SavedItemSummary]
    public let skippedRows: [ImportSkippedRow]

    public init(imported: [SavedItemSummary], skippedRows: [ImportSkippedRow] = []) {
        self.imported = imported
        self.skippedRows = skippedRows
    }
}

public extension ItemStore {
    /// Resolves the parts of a search that need library data: free text
    /// through the content index, deck names (with subdecks), and card
    /// states. Tags and item types are answered from the browse rows.
    func resolveSearch(_ query: LibrarySearchQuery, asOf now: Date = .now) async throws -> LibrarySearchResolution {
        try await database.resolveSearch(query, asOf: now)
    }

    /// Items with the same item type and normalized first field as `item`,
    /// excluding `item` itself, oldest first. Exact content matches lead.
    func possibleDuplicates(of item: Item, limit: Int = 5) async throws -> [ItemDuplicateMatch] {
        guard limit > 0, let itemType = try await database.fetchValidatedItemType(id: item.itemTypeID) else { return [] }
        return try await database.possibleDuplicates(of: item, itemType: itemType, limit: limit)
    }

    /// Other items whose normalized content equals the stored item's.
    func duplicateItemIDs(of id: UUID) async throws -> [UUID] {
        guard let persisted = try await database.fetchItem(id: id) else { throw DatabaseError.itemNotFound(id) }
        guard let fingerprint = ItemSearchIndexEntry.fingerprint(of: persisted.item) else { return [] }
        return try await database.itemIDs(
            withFingerprints: [fingerprint],
            itemTypeID: persisted.item.itemTypeID
        )[fingerprint, default: []].filter { $0 != id }
            .sorted { $0.uuidString.lowercased() < $1.uuidString.lowercased() }
    }
}

extension SQLiteDatabase {
    func upsertItemSearchIndex(_ item: Item, itemType: ItemType) throws {
        guard itemSearchIndexReady else { return }
        let entry = ItemSearchIndexEntry(item: item, itemType: itemType)
        try execute(
            """
            INSERT INTO item_search_index (item_id, item_type_id, search_text, content_fingerprint, first_field_key)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(item_id) DO UPDATE SET
                item_type_id = excluded.item_type_id,
                search_text = excluded.search_text,
                content_fingerprint = excluded.content_fingerprint,
                first_field_key = excluded.first_field_key;
            """,
            bindings: [
                .text(item.id.uuidString),
                .text(itemType.id.uuidString),
                .text(entry.searchText),
                entry.contentFingerprint.map { .text($0) } ?? .null,
                entry.firstFieldKey.map { .text($0) } ?? .null,
            ]
        )
    }

    func deleteItemSearchIndex(itemTypeID: UUID) throws {
        guard itemSearchIndexReady else { return }
        try execute("DELETE FROM item_search_index WHERE item_type_id = ?;", bindings: [.text(itemTypeID.uuidString)])
    }

    /// Rebuilds the index from every item whose type still validates. Items
    /// of an unreadable type stay out, matching the browse projection.
    func backfillItemSearchIndex() throws {
        try execute("DELETE FROM item_search_index;")
        let itemTypes = try fetchItemTypesWithCorruption().itemTypes
        let itemTypesByID = Dictionary(uniqueKeysWithValues: itemTypes.map { ($0.id, $0) })
        for entry in try fetchItems() {
            guard let itemType = itemTypesByID[entry.item.itemTypeID] else { continue }
            try upsertItemSearchIndex(entry.item, itemType: itemType)
        }
    }

    func resolveSearch(_ query: LibrarySearchQuery, asOf now: Date) throws -> LibrarySearchResolution {
        try inReadTransaction(refreshRelations: false) {
            var resolution = LibrarySearchResolution()
            let text = query.textClauses
            if !text.isEmpty, itemSearchIndexReady {
                var conditions: [String] = []
                var bindings: [Binding] = []
                for clause in text {
                    guard case let .text(value) = clause.term else { continue }
                    conditions.append(clause.isNegated ? "instr(search_text, ?) = 0" : "instr(search_text, ?) > 0")
                    bindings.append(.text(LibrarySearchNormalization.normalize(value)))
                }
                var matches: Set<UUID> = []
                try forEachRow(
                    "SELECT item_id FROM item_search_index WHERE \(conditions.joined(separator: " AND "));",
                    bindings: bindings
                ) { row in
                    if let id = (row["item_id"] as? String).flatMap(UUID.init(uuidString:)) { matches.insert(id) }
                }
                resolution.textMatches = matches
            }
            let deckNames = query.deckNames
            if !deckNames.isEmpty {
                resolution.deckIDs = try deckIDs(named: deckNames)
            }
            let states = query.states
            if !states.isEmpty {
                var matches: [LibraryItemState: Set<UUID>] = [:]
                for state in states { matches[state] = try itemIDs(in: state, asOf: now) }
                resolution.stateMatches = matches
            }
            return resolution
        }
    }

    private func deckIDs(named names: [String]) throws -> [String: Set<UUID>] {
        let decks = try fetchAllDecks()
        let byID = Dictionary(uniqueKeysWithValues: decks.map { ($0.id, $0) })
        var children: [UUID: [UUID]] = [:]
        for deck in decks { if let parent = deck.parentID { children[parent, default: []].append(deck.id) } }
        func path(_ deck: Deck) -> String {
            var components = [deck.name]
            var visited: Set<UUID> = [deck.id]
            var parentID = deck.parentID
            while let id = parentID, let parent = byID[id], visited.insert(id).inserted {
                components.insert(parent.name, at: 0)
                parentID = parent.parentID
            }
            return components.joined(separator: LibrarySearchQuery.pathSeparator)
        }
        func descendants(of id: UUID) -> Set<UUID> {
            var result: Set<UUID> = [id]
            var pending = [id]
            while let next = pending.popLast() {
                for child in children[next, default: []] where result.insert(child).inserted { pending.append(child) }
            }
            return result
        }
        let normalize = LibrarySearchNormalization.normalize
        let keyed = decks.map { (deck: $0, name: normalize($0.name), path: normalize(path($0))) }
        var result: [String: Set<UUID>] = [:]
        for name in names {
            let key = normalize(name)
            var ids: Set<UUID> = []
            for entry in keyed where entry.name == key || entry.path == key {
                ids.formUnion(descendants(of: entry.deck.id))
            }
            result[key] = ids
        }
        return result
    }

    private func itemIDs(in state: LibraryItemState, asOf now: Date) throws -> Set<UUID> {
        let condition: String
        var bindings: [Binding] = []
        switch state {
        case .due:
            condition = "is_suspended = 0 AND phase != 'new' AND due_at <= ?"
            bindings = [.double(now.timeIntervalSince1970)]
        case .new:
            condition = "is_suspended = 0 AND phase = 'new'"
        case .learning:
            condition = "is_suspended = 0 AND phase IN ('learning', 'relearning')"
        case .suspended:
            condition = "is_suspended = 1"
        }
        var ids: Set<UUID> = []
        try forEachRow("SELECT DISTINCT item_id FROM cards WHERE \(condition);", bindings: bindings) { row in
            if let id = (row["item_id"] as? String).flatMap(UUID.init(uuidString:)) { ids.insert(id) }
        }
        return ids
    }

    func possibleDuplicates(of item: Item, itemType: ItemType, limit: Int) throws -> [ItemDuplicateMatch] {
        guard itemSearchIndexReady, let key = ItemSearchIndexEntry.firstFieldKey(of: item, in: itemType) else {
            return []
        }
        let fingerprint = ItemSearchIndexEntry.fingerprint(of: item)
        return try inReadTransaction(refreshRelations: false) {
            try query(
                """
                SELECT item_search_index.item_id, item_search_index.content_fingerprint,
                       item_browse_rows.title, item_browse_rows.deck_id
                FROM item_search_index
                JOIN item_browse_rows ON item_browse_rows.item_id = item_search_index.item_id
                WHERE item_search_index.item_type_id = ?
                  AND item_search_index.first_field_key = ?
                  AND item_search_index.item_id != ?
                ORDER BY (item_search_index.content_fingerprint IS ?) DESC,
                         item_browse_rows.created_at ASC, item_search_index.item_id ASC
                LIMIT ?;
                """,
                bindings: [
                    .text(itemType.id.uuidString), .text(key), .text(item.id.uuidString),
                    fingerprint.map { .text($0) } ?? .null, .int(Int64(limit)),
                ]
            ).compactMap { row in
                guard let id = (row["item_id"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
                let stored = row["content_fingerprint"] as? String
                return ItemDuplicateMatch(
                    id: id,
                    title: row["title"] as? String ?? "",
                    deckID: (row["deck_id"] as? String).flatMap(UUID.init(uuidString:)),
                    hasSameContent: fingerprint != nil && stored == fingerprint
                )
            }
        }
    }

    /// Existing item identifiers for each requested fingerprint within one
    /// item type. Lookups use the `(item_type_id, content_fingerprint)` index.
    func itemIDs(withFingerprints fingerprints: Set<String>, itemTypeID: UUID) throws -> [String: [UUID]] {
        guard itemSearchIndexReady, !fingerprints.isEmpty else { return [:] }
        return try inReadTransaction(refreshRelations: false) {
            var result: [String: [UUID]] = [:]
            let ordered = fingerprints.sorted()
            for start in stride(from: 0, to: ordered.count, by: 400) {
                let chunk = Array(ordered[start ..< min(start + 400, ordered.count)])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                try forEachRow(
                    """
                    SELECT item_id, content_fingerprint FROM item_search_index
                    WHERE item_type_id = ? AND content_fingerprint IN (\(placeholders));
                    """,
                    bindings: [.text(itemTypeID.uuidString)] + chunk.map { .text($0) }
                ) { row in
                    guard let id = (row["item_id"] as? String).flatMap(UUID.init(uuidString:)),
                          let fingerprint = row["content_fingerprint"] as? String else { return }
                    result[fingerprint, default: []].append(id)
                }
            }
            return result
        }
    }
}
