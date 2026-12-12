import Foundation
import NeoAnkiCore

/// The learner's language pairs (learning language → meaning language), set once in Known Words →
/// Languages. Clients reach them by casting a library, so a library without pairs simply has none.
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
}
