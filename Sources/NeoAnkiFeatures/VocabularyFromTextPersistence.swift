import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiReading

public typealias VocabularyFromTextSaveRequest = VocabularyBatchRequest

public struct VocabularyFromTextWorkflow: Sendable {
    private let library: any PersonalVocabulary & LibraryLanguagePairs & LibraryVocabularyBatchSaving
    private let rootURL: URL

    init(library: any PersonalVocabulary & LibraryLanguagePairs & LibraryVocabularyBatchSaving, rootURL: URL) {
        self.library = library
        self.rootURL = rootURL
    }

    public func loadLanguages() async throws -> [LanguagePair] {
        try await library.languagePairs()
    }

    public func analyze(text: String, title: String, pair: LanguagePair) async throws -> VocabularyFromText.Analysis {
        let snapshot = try await library.vocabularySnapshot(language: pair.learningLanguage)
        return try await VocabularyFromText.analyze(text: text, title: title, pair: pair, snapshot: snapshot, packRoot: rootURL)
    }

    /// Record the word-wide judgment as an independently undoable Known Words change.
    public func markWord(_ term: VocabularyTerm, as judgment: VocabularyJudgment, id: UUID) async throws -> Bool {
        let receipt = try await library.setVocabularyWordJudgment(judgment, for: term, batchID: id)
        return receipt.recorded > 0
    }

    /// Undo only this action, then consult the current reading state before offering the word again.
    public func undoWordJudgment(_ term: VocabularyTerm, batchID: UUID, undoID: UUID) async throws -> Bool {
        _ = try await library.undoVocabularyBatch(batchID, undoID: undoID)
        let snapshot = try await library.vocabularySnapshot(language: term.language)
        // The chosen meaning's lemma is only one possible form of an ambiguous spelling.
        let state = ReadingKnownWords(snapshot).state(of: term.expression)
        return state != .known && state != .ignored
    }

    @MainActor
    public func save(_ request: VocabularyFromTextSaveRequest) async throws -> Int {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let command = NativeCommandContext(id: request.id, operation: "vocabulary-from-text",
            input: try encoder.encode(request))
        let outcome = try await NativeLibraryCommands.perform(on: library, context: command) {
            try await library.saveVocabularyBatch(request)
        }
        guard let count = outcome.value ?? outcome.affectedCount else { throw DatabaseError.decodingFailed }
        return count
    }
}
