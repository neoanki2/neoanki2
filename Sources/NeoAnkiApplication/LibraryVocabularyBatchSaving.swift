import NeoAnkiCore

public protocol LibraryVocabularyBatchSaving: Sendable {
    func saveVocabularyBatch(_ request: VocabularyBatchRequest) async throws -> Int
}

extension SQLiteLibraryRepository: LibraryVocabularyBatchSaving {
    public func saveVocabularyBatch(_ request: VocabularyBatchRequest) async throws -> Int {
        try await store.saveVocabularyBatch(request)
    }
}
