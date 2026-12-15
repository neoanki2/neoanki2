import Foundation
import NeoAnkiVocabularyKit

public struct VocabularyCLI {
    public static let usage = """
    neoanki-vocab — local-only vocabulary pack tools

    Commands:
      compile  --input entries.jsonl --output Pack.neovocab --id ID --title TITLE
               --language CODE [--language CODE ...] --host-language CODE
               [--target-language CODE] --capability NAME [...]
               [--media-directory DIR] [--source-id ID] [--source-name NAME]
               [--attribution TEXT] [--license TEXT] [--source-url URL]
               [--format-version 1|2]
      compile  --input entries.jsonl --metadata entries.metadata.json
               --output Pack.neovocab [any option above, which overrides it]
      export   --pack Pack.neovocab --output entries.jsonl
               [--metadata entries.metadata.json]
      validate --pack Pack.neovocab
      install  --pack Pack.neovocab --root "Vocabulary Packs"
      search   --pack Pack.neovocab --query TEXT [--exact] [--language CODE]
               [--limit 1...500] [--json]

    This executable never downloads data. Every input, output, pack, and media
    argument must be a local filesystem path.
    """

    public init() {}

    public func run(
        arguments: [String],
        output: @escaping (String) -> Void = { print($0) },
        errorOutput: @escaping (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
    ) async -> Int32 {
        do {
            guard let command = arguments.first, !["help", "--help", "-h"].contains(command) else {
                output(Self.usage)
                return 0
            }
            let options = try ParsedOptions(Array(arguments.dropFirst()))
            switch command {
            case "compile":
                try compile(options: options, output: output)
            case "export":
                try await export(options: options, output: output)
            case "validate":
                try await validate(options: options, output: output)
            case "install":
                try await install(options: options, output: output)
            case "search":
                try await search(options: options, output: output)
            default:
                throw CLIError.usage("Unknown command \(command).")
            }
            return 0
        } catch {
            errorOutput("error: \(error.localizedDescription)")
            if error is CLIError { errorOutput("Run neoanki-vocab --help for usage.") }
            return 1
        }
    }

    private func compile(options: ParsedOptions, output: (String) -> Void) throws {
        try options.rejectUnknown([
            "input", "output", "metadata", "id", "title", "summary", "language", "target-language", "host-language",
            "capability", "media-directory", "source-id", "source-name", "record-id", "attribution",
            "license", "source-url", "format-version",
        ])
        let input = try localURL(options.required("input"), label: "input")
        let destination = try localURL(options.required("output"), label: "output")
        let mediaDirectory = try options.first("media-directory").map {
            try localURL($0, label: "media directory")
        }
        // Exported metadata supplies every other option; an explicit option overrides it.
        let metadata = try options.first("metadata").map {
            try VocabularyPackMetadata.read(from: localURL($0, label: "metadata"))
        }
        let flagLanguages = options.values("language")
        let languages = flagLanguages.isEmpty ? metadata?.languages ?? [] : flagLanguages
        guard !languages.isEmpty else { throw CLIError.usage("At least one --language is required.") }
        let targetLanguage: String?
        if let flag = options.first("target-language") {
            targetLanguage = flag
        } else if let metadata, flagLanguages.isEmpty {
            // As exported: a pack compiled before target languages existed keeps none.
            targetLanguage = metadata.targetLanguage
        } else {
            // The learned language defaults to the only --language; a multilingual pack names it.
            guard languages.count == 1 else {
                throw CLIError.usage("--target-language is required when the pack has more than one --language.")
            }
            targetLanguage = languages[0]
        }
        if let targetLanguage, !languages.contains(targetLanguage) {
            throw CLIError.usage("--target-language must be one of the pack's --language values.")
        }
        let hostLanguage = options.first("host-language") ?? metadata?.hostLanguage
        if metadata == nil || options.first("host-language") != nil {
            guard let hostLanguage, !hostLanguage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CLIError.usage("--host-language is required: the language the pack's meanings are written in.")
            }
        }
        // Format 2 is the default; format 1 opens in older versions of NeoAnki2.
        let formatVersion = try options.first("format-version").map { raw in
            guard let version = Int(raw), VocabularyPackManifest.supportedFormatVersions.contains(version) else {
                throw CLIError.usage("--format-version must be 1 or 2.")
            }
            return version
        } ?? metadata?.packFormatVersion ?? VocabularyPackManifest.currentFormatVersion
        let rawCapabilities = options.values("capability")
        let capabilities = try rawCapabilities.isEmpty ? Set(metadata?.capabilities ?? []) : Set(rawCapabilities.map { raw in
            guard let capability = VocabularyCapability(rawValue: raw) else {
                throw CLIError.usage(
                    "Unknown capability \(raw). Expected: \(VocabularyCapability.allCases.map(\.rawValue).joined(separator: ", "))."
                )
            }
            return capability
        })
        guard !capabilities.isEmpty else { throw CLIError.usage("At least one --capability is required.") }
        var provenance = metadata?.provenance
        if let sourceID = options.first("source-id") {
            if provenance == nil { provenance = Provenance(sourceID: sourceID) }
            provenance?.sourceID = sourceID
        }
        if provenance != nil {
            if let value = options.first("source-name") { provenance?.sourceName = value }
            if let value = options.first("record-id") { provenance?.recordID = value }
            if let value = options.first("attribution") { provenance?.attribution = value }
            if let value = options.first("license") { provenance?.license = value }
            if let value = options.first("source-url") { provenance?.sourceURL = value }
        }
        guard let id = options.first("id") ?? metadata?.id, !id.isEmpty else {
            throw CLIError.usage("Missing required option --id.")
        }
        guard let title = options.first("title") ?? metadata?.title, !title.isEmpty else {
            throw CLIError.usage("Missing required option --title.")
        }
        let manifest = try VocabularyPackCompiler.compile(
            jsonlURL: input,
            to: destination,
            descriptor: VocabularyPackDescriptor(
                id: id,
                title: title,
                summary: options.first("summary") ?? metadata?.summary,
                languages: languages,
                targetLanguage: targetLanguage,
                hostLanguage: hostLanguage,
                capabilities: capabilities,
                provenance: provenance
            ),
            options: .init(mediaDirectoryURL: mediaDirectory, formatVersion: formatVersion)
        )
        output("Compiled \(manifest.entryCount) entries to \(destination.path)")
        output("SHA-256: \(manifest.databaseSHA256)")
        if let exported = metadata?.databaseSHA256 {
            output(exported.lowercased() == manifest.databaseSHA256
                ? "Database matches the exported pack."
                : "Database differs from the exported pack (SHA-256 \(exported)).")
        }
    }

    private func export(options: ParsedOptions, output: (String) -> Void) async throws {
        try options.rejectUnknown(["pack", "output", "metadata"])
        let packURL = try localURL(options.required("pack"), label: "pack")
        let jsonlURL = try localURL(options.required("output"), label: "output")
        let metadataURL = try options.first("metadata").map { try localURL($0, label: "metadata") }
            ?? VocabularyCLI.defaultMetadataURL(forJSONL: jsonlURL)
        let result = try await VocabularyPackExporter.export(packAt: packURL, jsonlURL: jsonlURL, metadataURL: metadataURL)
        output("Exported \(result.entryCount) entries to \(jsonlURL.path)")
        output("Metadata: \(metadataURL.path)")
    }

    /// `NAME.metadata.json` beside `NAME.jsonl`.
    static func defaultMetadataURL(forJSONL jsonlURL: URL) -> URL {
        let base = jsonlURL.pathExtension.lowercased() == "jsonl" ? jsonlURL.deletingPathExtension() : jsonlURL
        return base.deletingLastPathComponent().appendingPathComponent(base.lastPathComponent + ".metadata.json")
    }

    private func validate(options: ParsedOptions, output: (String) -> Void) async throws {
        try options.rejectUnknown(["pack"])
        let packURL = try localURL(options.required("pack"), label: "pack")
        let pack = try await VocabularyPack.open(at: packURL)
        try await pack.validateEntries()
        output("Valid offline vocabulary pack: \(pack.manifest.title)")
        output("ID: \(pack.manifest.id)")
        output("Entries: \(pack.manifest.entryCount)")
        output("Format: \(pack.manifest.formatVersion)")
        output("Languages: \(pack.manifest.languages.joined(separator: ", "))")
        output("Target language: \(pack.manifest.learnedLanguage)")
        output("Host language: \(pack.manifest.hostLanguage ?? "not declared")")
        output("Capabilities: \(pack.manifest.capabilities.map(\.rawValue).sorted().joined(separator: ", "))")
    }

    private func install(options: ParsedOptions, output: (String) -> Void) async throws {
        try options.rejectUnknown(["pack", "root"])
        let packURL = try localURL(options.required("pack"), label: "pack")
        let rootURL = try localURL(options.required("root"), label: "root")
        let installed = try await InstalledVocabularyPackStore(rootURL: rootURL).install(from: packURL)
        output("Installed \(installed.title) (\(installed.id))")
        output(installed.packageURL.path)
    }

    private func search(options: ParsedOptions, output: (String) -> Void) async throws {
        try options.rejectUnknown(["pack", "query", "language", "limit", "exact", "json"])
        let packURL = try localURL(options.required("pack"), label: "pack")
        let query = try options.required("query")
        let limit: Int
        if let rawLimit = options.first("limit") {
            guard let parsed = Int(rawLimit), (1 ... 500).contains(parsed) else {
                throw CLIError.usage("--limit must be an integer from 1 through 500.")
            }
            limit = parsed
        } else {
            limit = 50
        }
        let pack = try await VocabularyPack.open(at: packURL)
        let entries = try await pack.search(
            query: query,
            mode: options.hasFlag("exact") ? .exact : .prefix,
            limit: limit,
            language: options.first("language")
        )
        if options.hasFlag("json") {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            for entry in entries {
                guard let line = String(data: try encoder.encode(entry), encoding: .utf8) else {
                    throw CLIError.invalidValue("Could not encode search result as UTF-8.")
                }
                output(line)
            }
        } else {
            output("Matches: \(entries.count)")
            for entry in entries {
                output(
                    [
                        entry.id,
                        entry.language,
                        entry.canonicalForm.text.value,
                        "\(entry.senses.count) senses",
                        "\(entry.pronunciations.count) pronunciations",
                    ].joined(separator: "\t")
                )
            }
        }
    }

    private func localURL(_ path: String, label: String) throws -> URL {
        guard !path.contains("://") else {
            throw CLIError.invalidValue("The \(label) must be a local filesystem path, not a URL.")
        }
        return URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
            .standardizedFileURL
    }
}

private enum CLIError: Error, LocalizedError {
    case usage(String)
    case invalidValue(String)

    var errorDescription: String? {
        switch self {
        case let .usage(message), let .invalidValue(message): message
        }
    }
}

private struct ParsedOptions {
    private var valuesByName: [String: [String]] = [:]
    private var flags: Set<String> = []

    init(_ arguments: [String]) throws {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            guard argument.hasPrefix("--"), argument.count > 2 else {
                throw CLIError.usage("Unexpected positional argument \(argument).")
            }
            let name = String(argument.dropFirst(2))
            if ["exact", "json"].contains(name) {
                flags.insert(name)
                index += 1
                continue
            }
            guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") else {
                throw CLIError.usage("Option --\(name) requires a value.")
            }
            valuesByName[name, default: []].append(arguments[index + 1])
            index += 2
        }
    }

    func values(_ name: String) -> [String] { valuesByName[name] ?? [] }
    func first(_ name: String) -> String? { valuesByName[name]?.last }
    func hasFlag(_ name: String) -> Bool { flags.contains(name) }

    func required(_ name: String) throws -> String {
        guard let value = first(name), !value.isEmpty else {
            throw CLIError.usage("Missing required option --\(name).")
        }
        return value
    }

    func rejectUnknown(_ allowed: Set<String>) throws {
        let unknown = Set(valuesByName.keys).union(flags).subtracting(allowed)
        guard unknown.isEmpty else {
            throw CLIError.usage("Unknown option(s): \(unknown.sorted().map { "--\($0)" }.joined(separator: ", ")).")
        }
    }
}
