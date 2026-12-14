import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiVocabularyKit

/// Headless-journey fixture for the vocabulary screens.
enum MobileVocabularyVisualFixture {
    case vocabulary
    case itemLookup

    /// Installs the acceptance dictionary; the item-lookup scenario also adds
    /// its photo, stress, and deck fixtures to `library`.
    @MainActor
    func seed(into packs: VocabularyPackLibraryModel, library: (any LibraryRepository)? = nil) async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("vocabulary-visual-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let entries = workspace.appendingPathComponent("entries.jsonl")
        var entry = LexicalEntry(id: "en:swift", language: "en", canonicalForm: .init(text: .init("swift", language: "en")),
            senses: [.init(id: "quick", definitions: [.init(text: .init("Moving quickly and smoothly.", language: "en"))])])
        var fixtureEntries: [LexicalEntry] = []
        if self == .itemLookup, let library {
            entry.pronunciations = [.init(scheme: "ipa", representations: [.text(.init("ˈswɪft"))])]
            let photo = FieldDef(name: "Photo", type: .image, isRequired: false)
            let name = FieldDef(name: "Name", type: .text, isRequired: true)
            _ = try await library.createItemType(ItemType(name: "Photo Names", fields: [photo, name], templates: [
                Template(name: "Name it", prompt: Side(slots: [Slot(source: .field(photo.id))]),
                         answer: Side(slots: [Slot(source: .field(name.id))]), interaction: .reveal,
                         skill: Skill(input: .image, output: .text, operation: .recognize))
            ]))
            _ = try await library.createDeck(Deck(name: "Words"))
            let word = FieldDef(name: "Слово без наголосу", type: .text, isRequired: true)
            let stress = FieldDef(name: "Форма з наголосом", type: .text, isRequired: true)
            let phrase = FieldDef(name: "Фраза", type: .text, isRequired: true)
            _ = try await library.createItemType(ItemType(name: "Наголос", fields: [word, stress, phrase], templates: [
                Template(name: "Поставити наголос", prompt: Side(slots: [Slot(source: .field(word.id))]),
                         answer: Side(slots: [Slot(source: .field(stress.id))]), interaction: .reveal,
                         skill: Skill(input: .text, output: .text, operation: .recall))
            ]))
            _ = try await library.createDeck(Deck(name: "Наголоси"))
            fixtureEntries.append(LexicalEntry(id: "uk:nachynka", language: "uk", canonicalForm: .init(text: .init("начинка")),
                pronunciations: [.init(scheme: "orthographic-respelling", representations: [.text(.init("НА\u{301}ЧИНКА"))])],
                senses: [.init(id: "filling", definitions: [.init(text: .init("Те, чим начиняють що-небудь, готуючи їстівне."))])]))
        }
        fixtureEntries.insert(entry, at: 0)
        try fixtureEntries.reduce(into: Data()) { data, entry in
            data += try JSONEncoder().encode(entry) + Data([0x0A])
        }.write(to: entries)
        let package = workspace.appendingPathComponent("Acceptance.neovocab", isDirectory: true)
        _ = try VocabularyPackCompiler.compile(jsonlURL: entries, to: package,
            descriptor: .init(id: "visual.en", title: "Acceptance Lexicon", languages: ["en"], capabilities: [.lexicon]))
        _ = try await packs.sync.installLocal(from: package)
    }
}
