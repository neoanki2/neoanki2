import Foundation

/// The published list of ready-made packs (`neoanki2/vocabulary-packs`'s `catalog.json`).
///
/// The catalog is untrusted input. Decoding rejects a catalog of an unknown format or version,
/// and skips any entry this version cannot install safely: an unsupported pack format or
/// compression, an unsafe path or URL, a malformed checksum, or sizes beyond the pack limits.
/// Unknown keys are ignored. This type only describes packs; fetching them is the app's job.
public struct VocabularyPackCatalog: Sendable, Equatable {
    public static let format = "neoanki-vocabulary-catalog"
    public static let supportedFormatVersion = 1
    /// The official catalog. Release assets it lists redirect to GitHub's object storage.
    public static let officialURL = URL(string: "https://raw.githubusercontent.com/neoanki2/vocabulary-packs/main/catalog.json")!
    /// Bounds the catalog download; the real catalog is a few kilobytes.
    public static let maximumBytes = 1_000_000
    public static let maximumPacks = 500
    /// Bounds each downloaded or installed file, as `VocabularyPackLimits.maximumPackBytes` bounds a pack.
    public static let maximumFileBytes: Int64 = 4_000_000_000

    public var packs: [VocabularyPackCatalogEntry]
    /// Entries left out, with the reason, in catalog order. Usually packs for a newer NeoAnki2.
    public var skipped: [Skipped]

    public struct Skipped: Sendable, Equatable {
        public var id: String?
        public var reason: String
    }

    public init(packs: [VocabularyPackCatalogEntry], skipped: [Skipped] = []) {
        self.packs = packs
        self.skipped = skipped
    }

    public static func decode(_ data: Data, limits: VocabularyPackLimits = .default) throws -> VocabularyPackCatalog {
        guard data.count <= maximumBytes else { throw VocabularyPackCatalogError.catalogTooLarge }
        let header: Header
        do { header = try JSONDecoder().decode(Header.self, from: data) }
        catch { throw VocabularyPackCatalogError.invalidCatalog("The pack list is not a valid catalog.") }
        guard header.format == format, header.formatVersion == supportedFormatVersion else {
            throw VocabularyPackCatalogError.unsupportedCatalog
        }
        guard header.packs.count <= maximumPacks else {
            throw VocabularyPackCatalogError.invalidCatalog("The pack list has too many packs.")
        }
        var packs: [VocabularyPackCatalogEntry] = []
        var skipped: [Skipped] = []
        var ids = Set<String>()
        for candidate in header.packs {
            guard let entry = candidate.entry else {
                skipped.append(.init(id: candidate.id, reason: "The entry is malformed."))
                continue
            }
            do {
                try entry.validate(limits: limits)
                guard ids.insert(entry.id).inserted else { throw VocabularyPackCatalogError.invalidEntry("The pack is listed twice.") }
                packs.append(entry)
            } catch let error as VocabularyPackCatalogError {
                skipped.append(.init(id: entry.id, reason: error.errorDescription ?? "The entry is not supported."))
            }
        }
        return VocabularyPackCatalog(packs: packs, skipped: skipped)
    }

    private struct Header: Decodable {
        var format: String
        var formatVersion: Int
        var packs: [LenientEntry]
    }

    /// Decodes one entry without failing the catalog when it is malformed.
    private struct LenientEntry: Decodable {
        var entry: VocabularyPackCatalogEntry?
        var id: String?
        private struct Identity: Decodable { var id: String? }

        init(from decoder: any Decoder) throws {
            entry = try? VocabularyPackCatalogEntry(from: decoder)
            id = (try? Identity(from: decoder))?.id.map { String($0.prefix(256)) }
        }
    }
}

public struct VocabularyPackCatalogEntry: Codable, Sendable, Equatable, Identifiable {
    public struct File: Codable, Sendable, Equatable {
        /// Relative to the `.neovocab` directory.
        public var path: String
        public var url: URL
        /// The installed (uncompressed) file.
        public var size: Int64
        public var sha256: String
        /// `none` or `gzip`.
        public var compression: String
        /// The downloaded bytes, for a compressed file.
        public var compressedSize: Int64?
        public var compressedSHA256: String?

        public init(path: String, url: URL, size: Int64, sha256: String, compression: String = "none",
                    compressedSize: Int64? = nil, compressedSHA256: String? = nil) {
            self.path = path; self.url = url; self.size = size; self.sha256 = sha256
            self.compression = compression; self.compressedSize = compressedSize; self.compressedSHA256 = compressedSHA256
        }

        public var isGzip: Bool { compression == "gzip" }
        /// The bytes the download transfers.
        public var downloadSize: Int64 { isGzip ? compressedSize ?? 0 : size }
        /// The SHA-256 of the bytes the download transfers.
        public var downloadSHA256: String { (isGzip ? compressedSHA256 ?? "" : sha256).lowercased() }
    }

    public var id: String
    public var title: String
    public var summary: String?
    public var targetLanguage: String?
    public var hostLanguage: String?
    public var languages: [String]
    public var capabilities: [String]
    public var packFormatVersion: Int
    public var version: String
    public var entryCount: Int
    public var license: String?
    public var attribution: String?
    public var sourceURL: String?
    public var databaseSHA256: String
    public var files: [File]

    public init(id: String, title: String, summary: String? = nil, targetLanguage: String? = nil,
                hostLanguage: String? = nil, languages: [String], capabilities: [String] = [],
                packFormatVersion: Int = VocabularyPackManifest.currentFormatVersion, version: String,
                entryCount: Int, license: String? = nil, attribution: String? = nil, sourceURL: String? = nil,
                databaseSHA256: String, files: [File]) {
        self.id = id; self.title = title; self.summary = summary; self.targetLanguage = targetLanguage
        self.hostLanguage = hostLanguage; self.languages = languages; self.capabilities = capabilities
        self.packFormatVersion = packFormatVersion; self.version = version; self.entryCount = entryCount
        self.license = license; self.attribution = attribution; self.sourceURL = sourceURL
        self.databaseSHA256 = databaseSHA256; self.files = files
    }

    /// The bytes a download transfers.
    public var downloadSize: Int64 { files.reduce(0) { $0 + $1.downloadSize } }
    /// The bytes the installed pack takes.
    public var installedSize: Int64 { files.reduce(0) { $0 + $1.size } }
    /// The one top-level file that is not the manifest: the pack's database.
    public var databaseFile: String? { files.first { $0.path != "manifest.json" && !$0.path.contains("/") }?.path }

    public var languagePair: VocabularyLanguagePair {
        VocabularyLanguagePair(languages: languages, target: targetLanguage, host: hostLanguage)
    }

    /// "Japanese → English"; see `VocabularyLanguagePair.title`.
    public func languagePairTitle(locale: Locale = .current) -> String { languagePair.title(locale: locale) }

    /// Whether `installed` (the packs on this device) holds this pack, an older or newer build of
    /// it, or neither. Builds are identified by their database checksum.
    public func state(installed: [InstalledVocabularyPack]) -> VocabularyPackCatalogState {
        guard let pack = installed.first(where: { $0.id == id }) else { return .notInstalled }
        return pack.databaseSHA256?.lowercased() == databaseSHA256.lowercased() ? .installed : .updateAvailable
    }

    /// Checks everything the download will rely on. Throws `VocabularyPackCatalogError`.
    public func validate(limits: VocabularyPackLimits = .default) throws {
        func invalid(_ reason: String) -> VocabularyPackCatalogError { .invalidEntry(reason) }
        guard VocabularyPackManifest.supportedFormatVersions.contains(packFormatVersion) else {
            throw VocabularyPackCatalogError.unsupportedEntry("It needs a newer version of NeoAnki2 (pack format \(packFormatVersion)).")
        }
        guard Self.isPlainText(id, maximumBytes: 256), Self.isPlainText(title, maximumBytes: 1_000),
              Self.isPlainText(version, maximumBytes: 256) else { throw invalid("The pack's name is not valid.") }
        guard !languages.isEmpty, languages.count <= 64,
              languages.allSatisfy({ Self.isPlainText($0, maximumBytes: 64) }),
              capabilities.count <= 64 else { throw invalid("The pack's languages are not valid.") }
        if let targetLanguage, !languages.contains(targetLanguage) { throw invalid("The target language is not one of the pack's languages.") }
        if let hostLanguage, !Self.isPlainText(hostLanguage, maximumBytes: 64) { throw invalid("The host language is not valid.") }
        guard entryCount >= 0, entryCount <= limits.maximumEntries else { throw invalid("The entry count is not valid.") }
        guard FileSafety.isSHA256Hex(databaseSHA256) else { throw invalid("The database checksum is not valid.") }
        guard !files.isEmpty, files.count <= limits.maximumMediaFiles + 2 else { throw invalid("The pack lists too many files.") }

        var paths = Set<String>()
        var total: Int64 = 0
        var topLevel: [String] = []
        for file in files {
            guard file.compression == "none" || file.compression == "gzip" else {
                throw VocabularyPackCatalogError.unsupportedEntry("It uses a compression this version cannot read (\(file.compression.prefix(32))).")
            }
            try Self.validatePath(file.path, limits: limits)
            // Paths differing only in case are the same file on the default file systems.
            guard paths.insert(file.path.lowercased()).inserted else { throw invalid("A file is listed twice.") }
            if !file.path.contains("/") { topLevel.append(file.path) }
            else if !file.path.hasPrefix("media/") { throw invalid("A file is outside the pack's media folder.") }
            guard Self.isAllowedDownloadURL(file.url) else { throw invalid("A file is not served over HTTPS.") }
            guard (0 ... VocabularyPackCatalog.maximumFileBytes).contains(file.size), FileSafety.isSHA256Hex(file.sha256) else {
                throw invalid("A file's size or checksum is not valid.")
            }
            if file.isGzip {
                guard let size = file.compressedSize, (0 ... VocabularyPackCatalog.maximumFileBytes).contains(size),
                      let digest = file.compressedSHA256, FileSafety.isSHA256Hex(digest) else {
                    throw invalid("A compressed file's size or checksum is not valid.")
                }
            }
            let (sum, overflow) = total.addingReportingOverflow(file.size)
            guard !overflow, sum <= limits.maximumPackBytes else { throw invalid("The pack is too large.") }
            total = sum
        }
        guard topLevel.count == 2, topLevel.contains("manifest.json"),
              let manifest = files.first(where: { $0.path == "manifest.json" }),
              manifest.size <= Int64(limits.maximumManifestBytes) else {
            throw invalid("The pack must list its manifest and one database.")
        }
        guard let database = files.first(where: { $0.path == databaseFile }),
              database.sha256.lowercased() == databaseSHA256.lowercased() else {
            throw invalid("The database checksum does not match the pack's.")
        }
    }

    /// A safe path inside a `.neovocab` directory: relative, without empty, `.`, `..`, or
    /// backslash components, control characters, or overlong components.
    public static func validatePath(_ path: String, limits: VocabularyPackLimits = .default) throws {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard FileSafety.isSafeRelativePath(path), path.utf8.count <= 4_096,
              components.count <= limits.maximumMediaPathDepth,
              components.allSatisfy({ $0.utf8.count <= 255 }),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw VocabularyPackCatalogError.invalidEntry("A file path is not safe.")
        }
    }

    /// HTTPS with a host and without credentials.
    public static func isAllowedDownloadURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && !(url.host ?? "").isEmpty && url.user == nil && url.password == nil
    }

    private static func isPlainText(_ value: String, maximumBytes: Int) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= maximumBytes
            && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

/// How a catalog pack relates to the packs on this device.
public enum VocabularyPackCatalogState: Sendable, Equatable {
    case notInstalled
    /// The same build (database checksum) is installed.
    case installed
    /// A pack with the same identifier but a different build is installed.
    case updateAvailable
}

public enum VocabularyPackCatalogError: Error, Sendable, Equatable, LocalizedError {
    case catalogTooLarge
    case unsupportedCatalog
    case invalidCatalog(String)
    /// An entry this version cannot install, such as a newer pack format.
    case unsupportedEntry(String)
    case invalidEntry(String)
    case offline
    case network(String)
    case insecureAddress
    case insecureRedirect
    case httpStatus(Int)
    case sizeMismatch(String)
    case checksumMismatch(String)
    case corruptDownload(String)
    case packMismatch(String)
    case insufficientSpace(required: Int64, available: Int64)

    public var errorDescription: String? {
        let size = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        switch self {
        case .catalogTooLarge: return "The pack list is larger than expected, so NeoAnki2 did not read it."
        case .unsupportedCatalog: return "The pack list needs a newer version of NeoAnki2."
        case let .invalidCatalog(reason), let .unsupportedEntry(reason), let .invalidEntry(reason): return reason
        case .offline: return "You appear to be offline. Connect to the internet and try again."
        case let .network(reason): return "The download failed: \(reason)"
        case .insecureAddress: return "NeoAnki2 downloads packs only from secure (HTTPS) addresses."
        case .insecureRedirect: return "The download was redirected to an insecure address, so it was stopped."
        case let .httpStatus(status): return "The server answered with status \(status). Try again later."
        case let .sizeMismatch(file): return "\(file) did not have the expected size. Try again."
        case let .checksumMismatch(file): return "\(file) failed its checksum, so it was discarded. Try again."
        case let .corruptDownload(file): return "\(file) could not be decompressed. Try again."
        case let .packMismatch(reason): return "The downloaded pack does not match the pack list: \(reason)"
        case let .insufficientSpace(required, available):
            return "Not enough free space: the download needs \(size(required)), and \(size(available)) is available."
        }
    }
}
