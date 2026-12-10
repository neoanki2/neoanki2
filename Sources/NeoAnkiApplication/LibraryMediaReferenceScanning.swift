import Foundation
import NeoAnkiCore

/// Pages through only the items that have attachment fields. A separate
/// capability keeps existing repository adapters source compatible; without
/// it, the missing-media check pages through every item record.
public protocol LibraryMediaReferenceScanning: Sendable {
    /// Up to `limit` items with an attachment field, in creation order after
    /// `cursor`, and the cursor for the next page (nil after the last page).
    func itemsReferencingMediaPage(
        after cursor: ItemCreationCursor?, limit: Int
    ) async throws -> (items: [Item], next: ItemCreationCursor?)
}

extension SQLiteLibraryRepository: LibraryMediaReferenceScanning {
    public func itemsReferencingMediaPage(
        after cursor: ItemCreationCursor?, limit: Int
    ) async throws -> (items: [Item], next: ItemCreationCursor?) {
        try await store.itemsReferencingMediaPage(after: cursor, limit: limit)
    }
}
