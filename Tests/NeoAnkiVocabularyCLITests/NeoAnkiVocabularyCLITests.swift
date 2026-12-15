import Foundation
import NeoAnkiTestSupport
import NeoAnkiVocabularyCLI
import NeoAnkiVocabularyKit
import Testing

@Test func cliCompilesValidatesAndSearchesALocalPack() async throws {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-vocab-cli-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let input = root.appendingPathComponent("entries.jsonl")
    let destination = root.appendingPathComponent("Fixture.neovocab")
    let entry = LexicalEntry(
        id: "entry-1",
        language: "en",
        canonicalForm: .init(id: "lemma", text: .init("local", language: "en")),
        senses: [.init(id: "sense", definitions: [.init(text: .init("Available without a network.", language: "en"))])]
    )
    try (try JSONEncoder().encode(entry) + Data([0x0A])).write(to: input)
    var output: [String] = []
    var errors: [String] = []
    let cli = VocabularyCLI()

    let compileCode = await cli.run(
        arguments: [
            "compile", "--input", input.path, "--output", destination.path,
            "--id", "fixture", "--title", "Fixture", "--language", "en", "--host-language", "en",
            "--capability", "lexicon",
        ],
        output: { output.append($0) },
        errorOutput: { errors.append($0) }
    )
    #expect(compileCode == 0)
    #expect(errors.isEmpty)
    #expect(output.contains { $0.contains("Compiled 1 entries") })

    output.removeAll()
    let validateCode = await cli.run(
        arguments: ["validate", "--pack", destination.path],
        output: { output.append($0) },
        errorOutput: { errors.append($0) }
    )
    #expect(validateCode == 0)
    #expect(output.contains("Entries: 1"))
    #expect(output.contains("Target language: en"))
    #expect(output.contains("Host language: en"))

    output.removeAll()
    let searchCode = await cli.run(
        arguments: ["search", "--pack", destination.path, "--query", "loc", "--language", "en"],
        output: { output.append($0) },
        errorOutput: { errors.append($0) }
    )
    #expect(searchCode == 0)
    #expect(output.first == "Matches: 1")
    #expect(output.contains { $0.contains("\tlocal\t") })

    let installedRoot = root.appendingPathComponent("Installed")
    let installArguments = ["install", "--pack", destination.path, "--root", installedRoot.path]
    #expect(await cli.run(arguments: installArguments, output: { _ in }) == 0)
    let store = InstalledVocabularyPackStore(rootURL: installedRoot)
    let installed = try await store.installedPacks()
    #expect(installed.map(\.id) == ["fixture"])
    #expect(await cli.run(arguments: installArguments, output: { _ in }, errorOutput: { _ in }) == 1)
    #expect(try await store.installedPacks() == installed)
}

@Test func cliRejectsRemoteLocationsBeforeVocabularyIO() async {
    var errors: [String] = []
    let code = await VocabularyCLI().run(
        arguments: ["validate", "--pack", "https://example.invalid/Pack.neovocab"],
        output: { _ in },
        errorOutput: { errors.append($0) }
    )

    #expect(code == 1)
    #expect(errors.contains { $0.contains("local filesystem path") })
}

@Test func cliHelpStatesItsOfflineBoundary() async {
    var output: [String] = []
    let code = await VocabularyCLI().run(
        arguments: ["--help"],
        output: { output.append($0) },
        errorOutput: { _ in }
    )

    #expect(code == 0)
    #expect(output.joined().contains("never downloads data"))
}

@Test func cliRecordsTargetAndHostLanguagesAndRequiresTheHost() async throws {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-vocab-cli-languages-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let input = root.appendingPathComponent("entries.jsonl")
    let entry = LexicalEntry(
        id: "entry-1", language: "ru",
        canonicalForm: .init(id: "lemma", text: .init("лес", language: "ru")),
        senses: [.init(id: "sense", definitions: [.init(text: .init("ліс", language: "uk"))])]
    )
    try (try JSONEncoder().encode(entry) + Data([0x0A])).write(to: input)
    func compile(_ name: String, _ languageArguments: [String]) async -> (Int32, [String]) {
        var errors: [String] = []
        let code = await VocabularyCLI().run(
            arguments: ["compile", "--input", input.path, "--output", root.appendingPathComponent(name).path,
                        "--id", name, "--title", name, "--capability", "lexicon"] + languageArguments,
            output: { _ in }, errorOutput: { errors.append($0) }
        )
        return (code, errors)
    }

    let missingHost = await compile("NoHost.neovocab", ["--language", "ru"])
    #expect(missingHost.0 == 1)
    #expect(missingHost.1.contains { $0.contains("--host-language is required") })
    let ambiguousTarget = await compile("Ambiguous.neovocab", ["--language", "ru", "--language", "uk", "--host-language", "uk"])
    #expect(ambiguousTarget.0 == 1)
    #expect(ambiguousTarget.1.contains { $0.contains("--target-language is required") })
    let foreignTarget = await compile("Foreign.neovocab", ["--language", "ru", "--target-language", "uk", "--host-language", "uk"])
    #expect(foreignTarget.0 == 1)
    #expect(foreignTarget.1.contains { $0.contains("must be one of") })

    let compiled = await compile("Pair.neovocab",
                                 ["--language", "ru", "--language", "uk", "--target-language", "ru", "--host-language", "uk"])
    #expect(compiled.0 == 0)
    let pack = try await VocabularyPack.open(at: root.appendingPathComponent("Pair.neovocab"))
    #expect(pack.manifest.targetLanguage == "ru")
    #expect(pack.manifest.hostLanguage == "uk")
    #expect(pack.manifest.learnedLanguage == "ru")
    #expect(pack.manifest.formatVersion == 2)

    // Format 1 stays available for versions of NeoAnki2 that predate format 2.
    let legacy = await compile("Legacy.neovocab", ["--language", "ru", "--host-language", "uk", "--format-version", "1"])
    #expect(legacy.0 == 0)
    var validation: [String] = []
    _ = await VocabularyCLI().run(arguments: ["validate", "--pack", root.appendingPathComponent("Legacy.neovocab").path],
                                  output: { validation.append($0) })
    #expect(validation.contains("Format: 1"))
    let unknown = await compile("Unknown.neovocab", ["--language", "ru", "--host-language", "uk", "--format-version", "3"])
    #expect(unknown.0 == 1)
    #expect(unknown.1.contains { $0.contains("--format-version must be 1 or 2") })
}

@Test func cliExportsAPackThatCompilesBackFromItsMetadataAlone() async throws {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-vocab-cli-export-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let input = root.appendingPathComponent("entries.jsonl")
    var data = Data()
    for index in 0 ..< 12 {
        let entry = LexicalEntry(
            id: "entry-\(index)", language: "ja",
            canonicalForm: .init(id: "lemma", text: .init("語\(index)", language: "ja")),
            senses: [.init(id: "sense", definitions: [.init(text: .init("word \(index)", language: "en"))])],
            provenance: Provenance(sourceID: "jmdict", recordID: "\(index)", license: "CC BY-SA 4.0",
                                   sourceURL: "https://example.invalid/jmdict/\(index)")
        )
        data.append(try JSONEncoder().encode(entry))
        data.append(0x0A)
    }
    try data.write(to: input)
    let original = root.appendingPathComponent("Original.neovocab")
    let cli = VocabularyCLI()
    #expect(await cli.run(arguments: [
        "compile", "--input", input.path, "--output", original.path, "--id", "fixture.ja-en",
        "--title", "Fixture", "--summary", "Japanese fixture", "--language", "ja", "--host-language", "en",
        "--capability", "lexicon", "--capability", "corpus", "--source-id", "fixture",
        "--attribution", "Fixture authors", "--license", "CC BY-SA 4.0", "--source-url", "https://example.invalid",
    ], output: { _ in }) == 0)

    var output: [String] = []
    var errors: [String] = []
    let exported = root.appendingPathComponent("fixture.jsonl")
    #expect(await cli.run(arguments: ["export", "--pack", original.path, "--output", exported.path],
                          output: { output.append($0) }, errorOutput: { errors.append($0) }) == 0)
    #expect(errors.isEmpty)
    #expect(output.contains { $0.contains("Exported 12 entries") })
    let metadata = root.appendingPathComponent("fixture.metadata.json")
    #expect(FileManager.default.fileExists(atPath: metadata.path))

    output.removeAll()
    let rebuilt = root.appendingPathComponent("Rebuilt.neovocab")
    #expect(await cli.run(arguments: ["compile", "--input", exported.path, "--metadata", metadata.path,
                                      "--output", rebuilt.path],
                          output: { output.append($0) }, errorOutput: { errors.append($0) }) == 0)
    #expect(errors.isEmpty)
    #expect(output.contains("Database matches the exported pack."))
    let originalPack = try await VocabularyPack.open(at: original)
    let rebuiltPack = try await VocabularyPack.open(at: rebuilt)
    #expect(rebuiltPack.manifest == originalPack.manifest)

    // An explicit option overrides the metadata.
    output.removeAll()
    let retitled = root.appendingPathComponent("Retitled.neovocab")
    #expect(await cli.run(arguments: ["compile", "--input", exported.path, "--metadata", metadata.path,
                                      "--output", retitled.path, "--title", "Renamed", "--license", "Other",
                                      "--format-version", "1"],
                          output: { output.append($0) }) == 0)
    #expect(output.contains { $0.hasPrefix("Database differs from the exported pack") })
    let retitledManifest = try await VocabularyPack.open(at: retitled).manifest
    #expect(retitledManifest.title == "Renamed")
    #expect(retitledManifest.formatVersion == 1)
    #expect(retitledManifest.provenance?.license == "Other")
    #expect(retitledManifest.provenance?.attribution == "Fixture authors")
    #expect(retitledManifest.summary == originalPack.manifest.summary)
    #expect(retitledManifest.hostLanguage == "en")

    // Export never overwrites, and compile still needs its options without metadata.
    #expect(await cli.run(arguments: ["export", "--pack", original.path, "--output", exported.path],
                          output: { _ in }, errorOutput: { _ in }) == 1)
    errors.removeAll()
    #expect(await cli.run(arguments: ["compile", "--input", exported.path, "--output",
                                      root.appendingPathComponent("Bare.neovocab").path],
                          output: { _ in }, errorOutput: { errors.append($0) }) == 1)
    #expect(errors.contains { $0.contains("--language") })
}
