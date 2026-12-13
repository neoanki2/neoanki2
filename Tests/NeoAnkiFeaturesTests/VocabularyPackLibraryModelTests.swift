import Foundation
import NeoAnkiFeatures
import NeoAnkiTestSupport
import NeoAnkiVocabularyKit
import Testing

@Test @MainActor func vocabularyPackImportCopiesValidatesPersistsAndRejectsDuplicateID() async throws {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-vocabulary-library-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }

    let source = root.appendingPathComponent("Source.neovocab", isDirectory: true)
    let entries = root.appendingPathComponent("entries.jsonl")
    let entry = LexicalEntry(
        id: "uk:слово:1",
        language: "uk",
        canonicalForm: .init(text: .init("слово", language: "uk")),
        senses: [.init(id: "sense", definitions: [.init(text: .init("Одиниця мови.", language: "uk"))])]
    )
    try (try JSONEncoder().encode(entry) + Data([0x0A])).write(to: entries)
    _ = try VocabularyPackCompiler.compile(
        jsonlURL: entries,
        to: source,
        descriptor: .init(
            id: "fixture.uk",
            title: "Ukrainian Fixture",
            languages: ["uk"],
            capabilities: [.lexicon]
        )
    )

    let installedRoot = root.appendingPathComponent("Installed", isDirectory: true)
    let model = VocabularyPackLibraryModel(rootURL: installedRoot)
    #expect(await model.importPack(from: source))
    #expect(model.notice == .init(
        title: "Vocabulary Pack Imported",
        message: "Ukrainian Fixture is available for offline vocabulary lookup.",
        isFailure: false
    ))
    #expect(model.installedPacks.count == 1)
    #expect(model.installedPacks.first?.id == "fixture.uk")
    #expect(model.installedPacks.first?.packageURL != source)
    #expect(FileManager.default.fileExists(atPath: source.path))

    let reloaded = VocabularyPackLibraryModel(rootURL: installedRoot)
    await reloaded.load()
    #expect(reloaded.installedPacks.map(\.title) == ["Ukrainian Fixture"])
    #expect(!(await reloaded.importPack(from: source)))
    #expect(reloaded.notice?.message.contains("already installed") == true)
    #expect(reloaded.notice?.isFailure == true)
    #expect(reloaded.installedPacks.count == 1)
}

@Test @MainActor func vocabularyPackImportRejectsAnythingButANeoVocabPackageUnlessValidationIsReplaced() async throws {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-vocabulary-validation-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let notAPack = root.appendingPathComponent("Words.txt")
    try Data("words".utf8).write(to: notAPack)

    let model = VocabularyPackLibraryModel(rootURL: root.appendingPathComponent("Installed", isDirectory: true))
    #expect(!(await model.importPack(from: notAPack)))
    #expect(model.notice == .init(
        title: VocabularyPackLibraryModel.importFailureTitle,
        message: "Choose a local directory whose name ends in .neovocab.",
        isFailure: true
    ))
    #expect(!model.isImporting)
    #expect(VocabularyPackLibraryModel.requiresNeoVocabPackage(root.appendingPathComponent("Pack.NEOVOCAB")) == nil)
    #expect(VocabularyPackLibraryModel.requiresNeoVocabPackage(URL(string: "https://example.com/Pack.neovocab")!) != nil)

    // A shell that already filtered its picker can skip the extension check;
    // the store still validates the package itself.
    let unchecked = VocabularyPackLibraryModel(
        rootURL: root.appendingPathComponent("Unchecked", isDirectory: true),
        validateImport: { _ in nil }
    )
    #expect(!(await unchecked.importPack(from: notAPack)))
    #expect(unchecked.notice?.isFailure == true)
    #expect(unchecked.notice?.message != "Choose a local directory whose name ends in .neovocab.")
    #expect(unchecked.installedPacks.isEmpty)
}
