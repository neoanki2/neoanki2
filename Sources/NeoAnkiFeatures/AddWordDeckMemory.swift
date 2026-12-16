import Foundation
import NeoAnkiApplication
import NeoAnkiCore

/// The deck Add Word last put cards in for each learning language, so English, Ukrainian, and
/// Japanese words each open in their own deck. It lives with the library's other device-local
/// capture preferences (`VocabularyCapturePreferences`), so deck IDs never leak between libraries.
@MainActor public struct AddWordDeckMemory {
    private let store: any VocabularyDeckConfigurationStoring
    private let libraryID: UUID

    public init(store: any VocabularyDeckConfigurationStoring, libraryID: UUID) {
        self.store = store
        self.libraryID = libraryID
    }

    /// The memory for the library behind `library`, kept beside the vocabulary packs at
    /// `packRoot`, or nil when either is unavailable.
    public static func load(library: any LibraryDeckManaging, packRoot: URL?) async -> AddWordDeckMemory? {
        guard let packRoot, let library = library as? any LibraryRepository,
              let libraryID = try? await library.libraryID() else { return nil }
        return .init(store: FileVocabularyDeckConfigurationStore(packRoot: packRoot), libraryID: libraryID)
    }

    /// The deck last used for `language`. Unreadable preferences read as none.
    public func deck(forLanguage language: String) -> UUID? {
        (try? store.load(libraryID: libraryID))?.lastDeck(forLanguage: language)
    }

    /// Remember the deck cards for `language` were just added to; no deck forgets it. Reads the
    /// stored preferences first so a capture setup saved meanwhile is kept.
    public func remember(_ deckID: UUID?, forLanguage language: String) throws {
        var preferences = try store.load(libraryID: libraryID)
        guard preferences.lastDeck(forLanguage: language) != deckID else { return }
        preferences.rememberDeck(deckID, forLanguage: language)
        try store.save(preferences, libraryID: libraryID)
    }
}
