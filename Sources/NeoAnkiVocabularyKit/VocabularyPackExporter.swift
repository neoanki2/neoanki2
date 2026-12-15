import Foundation

/// Everything compiling a pack takes besides its entries: the pack's manifest without what the
/// compiler computes. `VocabularyPackExporter` writes it next to the entry JSONL, and
/// `neoanki-vocab compile --metadata` reads it back, so the two rebuild the pack.
public struct VocabularyPackMetadata: Codable, Hashable, Sendable {
    public static let formatName = "neoanki-vocabulary-pack-metadata"
    public static let currentFormatVersion = 1

    public var format: String
    public var formatVersion: Int
    /// The pack format to compile, the manifest's `formatVersion`.
    public var packFormatVersion: Int
    public var id: String
    public var title: String
    public var summary: String?
    public var languages: [String]
    public var targetLanguage: String?
    public var hostLanguage: String?
    /// Sorted by name, so the file is the same for the same pack.
    public var capabilities: [VocabularyCapability]
    public var provenance: Provenance?
    /// The entry count of the pack this was exported from. Compiling ignores it.
    public var entryCount: Int?
    /// The database SHA-256 of the pack this was exported from, which compiling the exported
    /// entries with this metadata reproduces. Compiling ignores it.
    public var databaseSHA256: String?

    public init(
        packFormatVersion: Int = VocabularyPackManifest.currentFormatVersion,
        id: String,
        title: String,
        summary: String? = nil,
        languages: [String],
        targetLanguage: String? = nil,
        hostLanguage: String? = nil,
        capabilities: Set<VocabularyCapability>,
        provenance: Provenance? = nil,
        entryCount: Int? = nil,
        databaseSHA256: String? = nil
    ) {
        format = Self.formatName
        formatVersion = Self.currentFormatVersion
        self.packFormatVersion = packFormatVersion
        self.id = id
        self.title = title
        self.summary = summary
        self.languages = languages
        self.targetLanguage = targetLanguage
        self.hostLanguage = hostLanguage
        self.capabilities = capabilities.sorted { $0.rawValue < $1.rawValue }
        self.provenance = provenance
        self.entryCount = entryCount
        self.databaseSHA256 = databaseSHA256
    }

    public init(manifest: VocabularyPackManifest) {
        self.init(
            packFormatVersion: manifest.formatVersion,
            id: manifest.id,
            title: manifest.title,
            summary: manifest.summary,
            languages: manifest.languages,
            targetLanguage: manifest.targetLanguage,
            hostLanguage: manifest.hostLanguage,
            capabilities: manifest.capabilities,
            provenance: manifest.provenance,
            entryCount: manifest.entryCount,
            databaseSHA256: manifest.databaseSHA256
        )
    }

    public var descriptor: VocabularyPackDescriptor {
        VocabularyPackDescriptor(
            id: id,
            title: title,
            summary: summary,
            languages: languages,
            targetLanguage: targetLanguage,
            hostLanguage: hostLanguage,
            capabilities: Set(capabilities),
            provenance: provenance
        )
    }

    /// Pretty-printed JSON with sorted keys and a final newline.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self) + Data([0x0A])
    }

    public static func read(from url: URL, limits: VocabularyPackLimits = .default) throws -> VocabularyPackMetadata {
        guard url.isFileURL else { throw VocabularyPackError.nonLocalURL }
        let file = url.standardizedFileURL
        try FileSafety.requireRegularFile(file, label: "metadata")
        guard try FileSafety.fileSize(file) <= Int64(limits.maximumManifestBytes) else {
            throw VocabularyPackError.limitExceeded("metadata is too large")
        }
        let metadata: VocabularyPackMetadata
        do { metadata = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file)) }
        catch { throw VocabularyPackError.invalidPackage("Metadata is malformed: \(error.localizedDescription)") }
        guard metadata.format == formatName else {
            throw VocabularyPackError.invalidPackage("Unknown metadata format.")
        }
        guard metadata.formatVersion == currentFormatVersion else {
            throw VocabularyPackError.invalidPackage("Metadata format version \(metadata.formatVersion) is not supported.")
        }
        return metadata
    }
}

/// Writes a pack back out as the JSONL and metadata `VocabularyPackCompiler` reads, so compiling
/// them reproduces the pack: a format 2 pack's database byte for byte.
public enum VocabularyPackExporter {
    public struct Result: Sendable, Equatable {
        public var metadata: VocabularyPackMetadata
        public var entryCount: Int
    }

    /// Streams every entry of the pack at `packURL`, in the compiler's order (format 2) or by ID
    /// (format 1, which does not record the order), as one sorted-key JSON line each, the encoding
    /// the compiler stores. Neither output may already exist. Fails rather than drop JSON members
    /// this version's entry model does not know.
    @discardableResult
    public static func export(
        packAt packURL: URL,
        jsonlURL: URL,
        metadataURL: URL,
        limits: VocabularyPackLimits = .default
    ) async throws -> Result {
        guard packURL.isFileURL, jsonlURL.isFileURL, metadataURL.isFileURL else {
            throw VocabularyPackError.nonLocalURL
        }
        let jsonl = jsonlURL.standardizedFileURL
        let metadataFile = metadataURL.standardizedFileURL
        guard jsonl != metadataFile else {
            throw VocabularyPackError.invalidPackage("The JSONL and metadata outputs must differ.")
        }
        let fileManager = FileManager.default
        for output in [jsonl, metadataFile] {
            guard !fileManager.fileExists(atPath: output.path(percentEncoded: false)) else {
                throw VocabularyPackError.invalidPackage("Export destination \(output.lastPathComponent) already exists.")
            }
            try FileSafety.requireDirectory(output.deletingLastPathComponent(), label: "export destination parent")
        }
        let pack = try await VocabularyPack.open(at: packURL, limits: limits)
        let metadata = VocabularyPackMetadata(manifest: pack.manifest)
        let metadataData = try metadata.encoded()

        let staging = jsonl.deletingLastPathComponent()
            .appendingPathComponent(".\(jsonl.lastPathComponent)-\(UUID().uuidString).tmp", isDirectory: false)
        guard fileManager.createFile(atPath: staging.path(percentEncoded: false), contents: nil) else {
            throw VocabularyPackError.ioFailure("Cannot create \(staging.lastPathComponent).")
        }
        var keepStaging = false
        defer { if !keepStaging { try? fileManager.removeItem(at: staging) } }
        let handle: FileHandle
        do { handle = try FileHandle(forWritingTo: staging) }
        catch { throw VocabularyPackError.ioFailure(error.localizedDescription) }
        defer { try? handle.close() }

        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        // The compiler's entry encoding, which it stores as each entry's JSON.
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var buffer = Data()
        var count = 0
        func flush() throws {
            do { try handle.write(contentsOf: buffer) }
            catch { throw VocabularyPackError.ioFailure(error.localizedDescription) }
            buffer.removeAll(keepingCapacity: true)
        }
        try pack.database.forEachEntryJSON(maximumEntryBytes: limits.maximumEncodedEntryBytes) { stored in
            let entry: LexicalEntry
            do { entry = try decoder.decode(LexicalEntry.self, from: stored) }
            catch { throw VocabularyPackError.invalidPackage("Entry payload is malformed: \(error.localizedDescription)") }
            let line = try encoder.encode(entry)
            guard try PayloadJSON.parse(line).isEquivalent(to: PayloadJSON.parse(stored)) else {
                throw VocabularyPackError.invalidPackage(
                    "Entry \(entry.id) holds data this version of NeoAnki2 does not know; export it with a newer version."
                )
            }
            buffer.append(line)
            buffer.append(0x0A)
            count += 1
            if buffer.count >= 4 * 1024 * 1024 { try flush() }
        }
        try flush()
        guard count == pack.manifest.entryCount else {
            throw VocabularyPackError.invalidPackage("Manifest entry count does not match database.")
        }
        do {
            try handle.synchronize()
            try metadataData.write(to: metadataFile, options: [.withoutOverwriting])
            try fileManager.moveItem(at: staging, to: jsonl)
            keepStaging = true
        } catch {
            try? fileManager.removeItem(at: metadataFile)
            throw VocabularyPackError.ioFailure(error.localizedDescription)
        }
        return Result(metadata: metadata, entryCount: count)
    }
}

extension PayloadJSON {
    /// Whether two JSON values hold the same data: object members in any order, a null member the
    /// same as an absent one, and numbers equal by text or value.
    func isEquivalent(to other: PayloadJSON) -> Bool {
        switch (self, other) {
        case (.null, .null): true
        case let (.bool(left), .bool(right)): left == right
        case let (.number(left), .number(right)): left == right || (Double(left).map { $0 == Double(right) } ?? false)
        case let (.string(left), .string(right)): left == right
        case let (.array(left), .array(right)):
            left.count == right.count && zip(left, right).allSatisfy { $0.isEquivalent(to: $1) }
        case let (.object(left), .object(right)):
            Self.present(left).elementsEqual(Self.present(right)) { $0.key == $1.key && $0.value.isEquivalent(to: $1.value) }
        default: false
        }
    }

    private static func present(_ members: [(key: String, value: PayloadJSON)]) -> [(key: String, value: PayloadJSON)] {
        members.filter { if case .null = $0.value { false } else { true } }
            .sorted { Array($0.key.utf8).lexicographicallyPrecedes(Array($1.key.utf8)) }
    }
}
