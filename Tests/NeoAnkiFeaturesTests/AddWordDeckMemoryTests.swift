import Foundation
import NeoAnkiCore
@testable import NeoAnkiFeatures
import Testing

@MainActor @Suite struct AddWordDeckMemoryTests {
    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AddWordDeckMemory-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func remembersOneDeckPerLanguageInEachLibrary() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileVocabularyDeckConfigurationStore(packRoot: root)
        let library = UUID(), otherLibrary = UUID()
        let english = UUID(), ukrainian = UUID(), japanese = UUID()
        let memory = AddWordDeckMemory(store: store, libraryID: library)

        try memory.remember(english, forLanguage: "en")
        try memory.remember(ukrainian, forLanguage: "uk")
        try memory.remember(japanese, forLanguage: " JA ")

        let reopened = AddWordDeckMemory(store: FileVocabularyDeckConfigurationStore(packRoot: root), libraryID: library)
        #expect(reopened.deck(forLanguage: "en") == english)
        #expect(reopened.deck(forLanguage: "uk") == ukrainian)
        #expect(reopened.deck(forLanguage: "ja") == japanese, "Language tags are normalized.")
        #expect(reopened.deck(forLanguage: "de") == nil)
        #expect(AddWordDeckMemory(store: store, libraryID: otherLibrary).deck(forLanguage: "en") == nil,
                "Another library has its own decks.")

        try memory.remember(japanese, forLanguage: "en")
        #expect(reopened.deck(forLanguage: "en") == japanese, "Choosing another deck replaces the language's deck.")
        try memory.remember(nil, forLanguage: "en")
        #expect(reopened.deck(forLanguage: "en") == nil, "Unassigned forgets it.")
    }

    @Test func keepsTheCaptureSetupStoredBesideIt() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileVocabularyDeckConfigurationStore(packRoot: root)
        let library = UUID(), deck = UUID()
        var preferences = VocabularyCapturePreferences()
        preferences.set(.init(dictionaryID: "uk-uk", deckID: deck, itemTypeID: UUID(), bindings: []))
        try store.save(preferences, libraryID: library)

        try AddWordDeckMemory(store: store, libraryID: library).remember(deck, forLanguage: "uk")

        let stored = try store.load(libraryID: library)
        #expect(stored.configurations == preferences.configurations)
        #expect(stored.lastDeckID == deck)
        #expect(stored.lastDeck(forLanguage: "uk") == deck)
    }

    @Test func preferencesSavedBeforeLanguageDecksStillLoad() throws {
        let deck = UUID()
        let legacy = #"{"configurations":[],"lastDeckID":"\#(deck.uuidString)","lastDictionaryByDeck":[]}"#
        let preferences = try JSONDecoder().decode(VocabularyCapturePreferences.self, from: Data(legacy.utf8))
        #expect(preferences.lastDeckID == deck)
        #expect(preferences.lastDeckByLanguage.isEmpty)
        #expect(try JSONDecoder().decode(VocabularyCapturePreferences.self, from: Data("{}".utf8)) == .init())
    }
}
