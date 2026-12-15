import Foundation
import NeoAnkiCore

public struct InstalledVocabularyPack: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let languages: [String]
    /// The manifest's declared target and host languages; nil for packs compiled without them.
    public let targetLanguage: String?
    public let hostLanguage: String?
    public let entryCount: Int
    public let packageURL: URL
    /// The manifest's database checksum, which identifies the build of the pack.
    public let databaseSHA256: String?

    public init(
        id: String,
        title: String,
        languages: [String],
        targetLanguage: String? = nil,
        hostLanguage: String? = nil,
        entryCount: Int,
        packageURL: URL,
        databaseSHA256: String? = nil
    ) {
        self.id = id
        self.title = title
        self.languages = languages
        self.targetLanguage = targetLanguage
        self.hostLanguage = hostLanguage
        self.entryCount = entryCount
        self.packageURL = packageURL
        self.databaseSHA256 = databaseSHA256
    }

    /// "Japanese → English"; see `VocabularyLanguagePair`.
    public func languagePairTitle(locale: Locale = .current) -> String {
        VocabularyLanguagePair(languages: languages, target: targetLanguage, host: hostLanguage).title(locale: locale)
    }

    /// The pack as a picker lists it: "NeoAnki Japanese Dictionary · Japanese → English".
    public func titleWithLanguages(locale: Locale = .current) -> String {
        let pair = languagePairTitle(locale: locale)
        return pair.isEmpty ? title : "\(title) · \(pair)"
    }

    /// How well the pack fits a learner's pair; see `VocabularyLanguagePair.score`.
    public func pairScore(learning: String, meaning: String?) -> Int {
        VocabularyLanguagePair(languages: languages, target: targetLanguage, host: hostLanguage)
            .score(learning: learning, meaning: meaning)
    }
}

public enum InstalledVocabularyPackStoreError: LocalizedError, Equatable {
    case invalidSelection
    case alreadyInstalled(String)
    case notInstalled

    public var errorDescription: String? {
        switch self {
        case .invalidSelection:
            "Choose a local package whose name ends in .neovocab."
        case let .alreadyInstalled(title):
            "\(title) is already installed."
        case .notInstalled:
            "That vocabulary pack is no longer installed."
        }
    }
}

/// Device-local, offline storage for validated `.neovocab` packages.
///
/// Packages are copied through a staging directory and opened by `VocabularyPack`
/// before becoming visible. This keeps partial or corrupt imports out of the
/// installed collection and intentionally has no synchronization dependency.
public actor InstalledVocabularyPackStore {
    public let rootURL: URL
    private let fileManager: FileManager
    private struct HeadwordPack: Sendable {
        let database: URL
        let entryCount: Int
        let revision: KnownWordFormCache.PackRevision

        func resolve(_ batches: [[String]], language: String) throws -> [String: [String]] {
            try Task.checkCancellation()
            let database = try VocabularySQLiteDatabase(url: database, readOnly: true)
            try database.validateSchema()
            var forms: [String: [String]] = [:]
            for batch in batches {
                try Task.checkCancellation()
                let matches = try database.resolveDictionaryForms(of: batch, language: language, entryCount: entryCount)
                forms.merge(matches, uniquingKeysWith: +)
            }
            return forms
        }
    }

    public init(rootURL: URL, fileManager: FileManager = .default) {
        self.rootURL = rootURL
        self.fileManager = fileManager
    }

    public func installedPacks() throws -> [InstalledVocabularyPack] {
        guard fileManager.fileExists(atPath: rootURL.path) else { return [] }
        return try fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )
        .filter { $0.pathExtension.lowercased() == "neovocab" }
        .map { try installedPack(at: $0) }
        .sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.packageURL.lastPathComponent < $1.packageURL.lastPathComponent
                : order == .orderedAscending
        }
    }

    /// Looks up headwords in device-local packs that were validated at install time.
    /// The read-only lookup checks the paths and SQLite schema and touches only the search indexes
    /// and matching rows. Import and full pack opens still validate the database and media contents.
    package func dictionaryForms(of words: Set<String>, language: String) async throws -> [String: [String]] {
        try await dictionaryFormProjection(of: words, language: language, resolveMissing: true).forms
    }

    package func dictionaryFormProjection(
        of words: Set<String>, language: String, resolveMissing: Bool
    ) async throws -> (forms: [String: [String]], isComplete: Bool) {
        let words = Set(words.filter { !$0.isEmpty && $0.utf8.count <= 256 })
        guard !words.isEmpty else { return ([:], true) }
        let primary = VocabularyTerm.primaryLanguage(language)
        let packs = try headwordPacks(language: primary)
        guard !packs.isEmpty else { return ([:], true) }

        let cache = KnownWordFormCache.shared
        let revisions = packs.map(\.revision)
        let cached = await cache.load(at: rootURL, language: primary, revisions: revisions)
        let missing = words.filter { cached[$0] == nil }
        var forms: [String: [String]] = [:]
        for word in words {
            if let candidates = cached[word], !candidates.isEmpty { forms[word] = candidates }
        }
        guard !missing.isEmpty, resolveMissing else { return (forms, missing.isEmpty) }

        let batches = headwordBatches(missing)
        var resolved: [String: [String]] = [:]
        var completed = true
        // Pack files are independent. Bound concurrent readers and merge in pack order
        // so equivalent headwords keep the same preferred display spelling.
        let parallelReaders = 2
        for start in stride(from: 0, to: packs.count, by: parallelReaders) {
            let range = start..<min(start + parallelReaders, packs.count)
            let results = await withTaskGroup(of: (Int, [String: [String]]?).self) { group in
                for index in range {
                    let pack = packs[index]
                    group.addTask { (index, try? pack.resolve(batches, language: language)) }
                }
                var results: [Int: [String: [String]]] = [:]
                for await (index, matches) in group { results[index] = matches }
                return results
            }
            for index in range {
                if let matches = results[index] {
                    resolved.merge(matches, uniquingKeysWith: +)
                } else {
                    completed = false
                }
            }
        }
        try Task.checkCancellation()
        if completed, (try? headwordPacks(language: primary).map(\.revision)) == revisions {
            let filled = Dictionary(uniqueKeysWithValues: missing.map { ($0, resolved[$0] ?? []) })
            await cache.store(filled, at: rootURL, language: primary, revisions: revisions)
        }
        forms.merge(resolved, uniquingKeysWith: +)
        return (forms, completed)
    }

    private func headwordPacks(language: String) throws -> [HeadwordPack] {
        let limits = VocabularyPackLimits.default
        return try installedPacks()
            .filter { $0.pairScore(learning: language, meaning: nil) > 0 }
            .compactMap { pack in
                let url = pack.packageURL
                guard let (manifest, _) = try? VocabularyPack.readManifest(in: url, limits: limits),
                      let (databaseURL, _) = try? VocabularyPack.databaseFile(in: url, manifest: manifest, limits: limits),
                      let revision = try? KnownWordFormCache.PackRevision(
                        database: databaseURL, digest: manifest.databaseSHA256
                      ) else { return nil }
                return HeadwordPack(database: databaseURL, entryCount: manifest.entryCount, revision: revision)
            }
    }

    private func headwordBatches(_ words: Set<String>) -> [[String]] {
        // Budget by input bytes because longer words can generate more stress and spelling variants.
        let batchBytes = 256_000
        var batches: [[String]] = []
        var batch: [String] = []
        var bytes = 0
        for word in words.sorted() {
            let size = word.utf8.count
            if bytes + size > batchBytes {
                batches.append(batch)
                batch = []
                bytes = 0
            }
            batch.append(word)
            bytes += size
        }
        if !batch.isEmpty { batches.append(batch) }
        return batches
    }

    @discardableResult
    public func install(from sourceURL: URL, replacingExisting: Bool = false) async throws -> InstalledVocabularyPack {
        guard sourceURL.isFileURL,
              sourceURL.pathExtension.lowercased() == "neovocab" else {
            throw InstalledVocabularyPackStoreError.invalidSelection
        }

        try fileManager.createDirectory(
            at: rootURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let openedSource = try await VocabularyPack.open(at: sourceURL)
        try Task.checkCancellation()
        var current = try installedPacks()
        if !replacingExisting, current.contains(where: { $0.id == openedSource.manifest.id }) {
            throw InstalledVocabularyPackStoreError.alreadyInstalled(openedSource.manifest.title)
        }

        let stagingURL = rootURL.appendingPathComponent(
            ".import-\(UUID().uuidString).neovocab",
            isDirectory: true
        )
        let destinationURL = rootURL.appendingPathComponent(
            "\(UUID().uuidString).neovocab",
            isDirectory: true
        )
        defer { try? fileManager.removeItem(at: stagingURL) }

        try fileManager.copyItem(at: sourceURL, to: stagingURL)
        let stagedPack = try await VocabularyPack.open(at: stagingURL)
        try Task.checkCancellation()
        try await stagedPack.validateEntries()
        try Task.checkCancellation()
        current = try installedPacks()
        if !replacingExisting, current.contains(where: { $0.id == stagedPack.manifest.id }) {
            throw InstalledVocabularyPackStoreError.alreadyInstalled(stagedPack.manifest.title)
        }
        try fileManager.moveItem(at: stagingURL, to: destinationURL)
        if replacingExisting, let previous = current.first(where: { $0.id == stagedPack.manifest.id }) {
            let superseded = rootURL.appendingPathComponent(".superseded-\(UUID()).neovocab")
            // Rename before cleanup: a failed recursive delete must never damage
            // the old version and then cause the newly validated copy to be discarded.
            do { try fileManager.moveItem(at: previous.packageURL, to: superseded) }
            catch {
                try? fileManager.removeItem(at: destinationURL)
                throw error
            }
            try? fileManager.removeItem(at: superseded)
        }
        return installedPack(manifest: stagedPack.manifest, packageURL: destinationURL)
    }

    public func remove(id: String) throws {
        guard let pack = try installedPacks().first(where: { $0.id == id }) else {
            throw InstalledVocabularyPackStoreError.notInstalled
        }
        let root = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let package = pack.packageURL.resolvingSymlinksInPath().standardizedFileURL
        guard package.deletingLastPathComponent() == root else {
            throw InstalledVocabularyPackStoreError.notInstalled
        }
        try fileManager.removeItem(at: package)
    }

    private func installedPack(at packageURL: URL) throws -> InstalledVocabularyPack {
        let values = try packageURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw VocabularyPackError.invalidPackage("Installed package is not a regular directory.")
        }
        let manifestURL = packageURL.appendingPathComponent("manifest.json")
        let manifestValues = try manifestURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard manifestValues.isRegularFile == true,
              manifestValues.isSymbolicLink != true,
              let size = manifestValues.fileSize,
              size <= VocabularyPackLimits.default.maximumManifestBytes else {
            throw VocabularyPackError.invalidPackage("manifest.json is missing or too large.")
        }
        let manifest = try JSONDecoder().decode(
            VocabularyPackManifest.self,
            from: Data(contentsOf: manifestURL, options: [.mappedIfSafe])
        )
        guard manifest.format == "neoanki-vocabulary-pack",
              VocabularyPackManifest.supportedFormatVersions.contains(manifest.formatVersion) else {
            throw VocabularyPackError.invalidPackage("manifest format is not supported.")
        }
        return installedPack(manifest: manifest, packageURL: packageURL)
    }

    private func installedPack(
        manifest: VocabularyPackManifest,
        packageURL: URL
    ) -> InstalledVocabularyPack {
        InstalledVocabularyPack(
            id: manifest.id,
            title: manifest.title,
            languages: manifest.languages,
            targetLanguage: manifest.targetLanguage,
            hostLanguage: manifest.hostLanguage,
            entryCount: manifest.entryCount,
            packageURL: packageURL,
            databaseSHA256: manifest.databaseSHA256.lowercased()
        )
    }
}
