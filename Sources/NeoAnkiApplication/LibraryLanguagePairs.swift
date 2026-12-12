import Foundation
import NeoAnkiCore

/// The learner's language pairs (learning language → meaning language), set once in Known Words →
/// Languages and synced between devices with Known Words. Clients reach them by casting a library,
/// so a library without pairs simply has none.
public protocol LibraryLanguagePairs: Sendable {
    func languagePairs() async throws -> [LanguagePair]
    func setLanguagePairs(_ pairs: [LanguagePair]) async throws
}

extension SQLiteLibraryRepository: LibraryLanguagePairs {
    public func languagePairs() async throws -> [LanguagePair] {
        try await store.languagePairs()
    }

    public func setLanguagePairs(_ pairs: [LanguagePair]) async throws {
        try await store.setLanguagePairs(pairs)
    }

    /// The local edit iCloud does not have yet.
    public func unsyncedLanguagePairsChange() async throws -> LanguagePairsChange? {
        try await store.unsyncedLanguagePairsChange()
    }

    public func markLanguagePairsChangeSynced(_ id: UUID) async throws {
        try await store.markLanguagePairsChangeSynced(id)
    }

    /// Adopt the latest edit from other devices when it is newer than this one.
    @discardableResult
    public func mergeLanguagePairsChanges(_ changes: [LanguagePairsChange]) async throws -> Bool {
        try await store.mergeLanguagePairsChanges(changes)
    }
}
