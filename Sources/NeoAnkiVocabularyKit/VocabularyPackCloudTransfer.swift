import CryptoKit
import Foundation

/// Immutable catalog entries identify a whole validated pack, independently of its local folder.
public struct CloudVocabularyPack: Codable, Equatable, Sendable, Identifiable {
    public struct File: Codable, Equatable, Sendable {
        public var path: String
        public var byteCount: Int64
        public var sha256: String
        public init(path: String, byteCount: Int64, sha256: String) {
            self.path = path; self.byteCount = byteCount; self.sha256 = sha256
        }
    }
    public var id: String
    public var manifest: VocabularyPackManifest
    /// The exact `manifest.json` bytes the upload carries as its first file, when they hold keys
    /// this version does not know. The identity and checksums are verified against these bytes,
    /// so an app that does not know a newer manifest key can still list and download the pack.
    /// It is omitted when the bytes are the re-encoding of `manifest` (`manifestData`), as for
    /// entries published before this field existed, so an entry of known keys stays as small and
    /// as readable by earlier versions as before.
    public var manifestJSON: Data?
    public var files: [File]
    public var byteCount: Int64 { files.reduce(0) { $0 + $1.byteCount } }
    // Eight MiB bounds memory and individual CKAssets even for multi-gigabyte dictionaries.
    public static let chunkBytes = 8 * 1_024 * 1_024
    public static let maximumCatalogEntryBytes = 900_000

    public init(manifest: VocabularyPackManifest, files: [File]) throws {
        self.manifest = manifest
        self.files = files
        id = Self.digest(try Self.manifestData(manifest))
    }

    /// An entry for the canonical manifest bytes (`canonicalManifestData`) of a package.
    public init(manifestJSON: Data, files: [File]) throws {
        manifest = try JSONDecoder().decode(VocabularyPackManifest.self, from: manifestJSON)
        self.manifestJSON = manifestJSON == (try? Self.manifestData(manifest)) ? nil : manifestJSON
        self.files = files
        id = Self.digest(manifestJSON)
    }

    /// The bytes of the uploaded `manifest.json`.
    public func manifestBytes() throws -> Data { try manifestJSON ?? Self.manifestData(manifest) }

    public func chunkID(file: Int, chunk: Int64) -> String { "\(id)-\(file)-\(chunk)" }

    /// Every chunk record an upload of this pack creates, in upload order. Empty files have none.
    public var chunkIDs: [String] {
        files.enumerated().flatMap { index, file in
            let count = (max(0, file.byteCount) + Int64(Self.chunkBytes) - 1) / Int64(Self.chunkBytes)
            return (0..<count).map { chunkID(file: index, chunk: $0) }
        }
    }

    /// Checks the entry as a catalog record. `checkingEntrySize` false skips only the record size
    /// limit, so a local pack too large to publish still finds the identity of its catalog entry.
    public func validate(checkingEntrySize: Bool = true) throws {
        let limits = VocabularyPackLimits.default
        let data = try manifestBytes()
        if let manifestJSON {
            // The listed manifest is the one the bytes carry, read by this version.
            guard (try? JSONDecoder().decode(VocabularyPackManifest.self, from: manifestJSON)) == manifest else {
                throw invalid("Dictionary catalog manifest does not match its bytes.")
            }
        }
        guard manifest.format == "neoanki-vocabulary-pack",
              VocabularyPackManifest.supportedFormatVersions.contains(manifest.formatVersion),
              FileSafety.isSafeSingleFilename(manifest.databaseFile),
              manifest.entryCount >= 0, manifest.entryCount <= limits.maximumEntries,
              data.count <= limits.maximumManifestBytes,
              id == Self.digest(data), manifest.mediaFiles.count <= limits.maximumMediaFiles,
              files.count == manifest.mediaFiles.count + 2,
              try !checkingEntrySize || JSONEncoder().encode(self).count <= Self.maximumCatalogEntryBytes else {
            throw invalid("Unsupported dictionary catalog entry.")
        }
        let expected = ["manifest.json", manifest.databaseFile] + manifest.mediaFiles.sorted { $0.path < $1.path }.map { "media/" + $0.path }
        guard files.map(\.path) == expected, Set(expected).count == expected.count else {
            throw invalid("Dictionary file list does not match its manifest.")
        }
        var total: Int64 = 0
        for file in files {
            guard FileSafety.isSafeRelativePath(file.path), FileSafety.isSHA256Hex(file.sha256),
                  file.byteCount >= 0, file.byteCount <= limits.maximumPackBytes else {
                throw invalid("Unsafe dictionary file.")
            }
            total += file.byteCount
            guard total <= limits.maximumPackBytes else { throw invalid("Dictionary is too large.") }
        }
        guard files[0].sha256 == Self.digest(data), files[0].byteCount == Int64(data.count),
              files[1].sha256 == manifest.databaseSHA256.lowercased() else {
            throw invalid("Dictionary checksums do not match its manifest.")
        }
        for (file, media) in zip(files.dropFirst(2), manifest.mediaFiles.sorted { $0.path < $1.path }) {
            guard file.sha256 == media.sha256.lowercased(), file.byteCount == media.byteSize else {
                throw invalid("Dictionary media does not match its manifest.")
            }
        }
    }

    /// A package's `manifest.json` as uploaded: every key it has, including ones this version does
    /// not know, with sorted keys, sorted capabilities and media, and no null values. For a
    /// manifest of known keys these are exactly the bytes of `manifestData`, so the identity of a
    /// pack already in iCloud does not change.
    public static func canonicalManifestData(_ raw: Data) throws -> Data {
        guard var object = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            throw VocabularyPackError.invalidPackage("Dictionary manifest is not a JSON object.")
        }
        object = withoutNulls(object)
        if let capabilities = object["capabilities"] as? [String] { object["capabilities"] = Array(Set(capabilities)).sorted() }
        if let media = object["mediaFiles"] as? [[String: Any]] {
            object["mediaFiles"] = media.sorted { ($0["path"] as? String ?? "") < ($1["path"] as? String ?? "") }
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private static func withoutNulls(_ object: [String: Any]) -> [String: Any] {
        object.compactMapValues { value -> Any? in
            if value is NSNull { return nil }
            if let nested = value as? [String: Any] { return withoutNulls(nested) }
            if let array = value as? [Any] {
                return array.compactMap { element -> Any? in
                    if element is NSNull { return nil }
                    return (element as? [String: Any]).map(withoutNulls) ?? element
                }
            }
            return value
        }
    }

    /// Sets have nondeterministic Codable order; normalize them before deriving cross-device identity.
    public static func manifestData(_ manifest: VocabularyPackManifest) throws -> Data {
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)) as! [String: Any]
        object["capabilities"] = manifest.capabilities.map(\.rawValue).sorted()
        object["mediaFiles"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest.mediaFiles.sorted { $0.path < $1.path }))
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    public static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private func invalid(_ message: String) -> VocabularyPackError { .invalidPackage(message) }
}

/// The published dictionaries plus tombstones for versions deleted from iCloud.
public struct VocabularyPackCloudCatalog: Sendable, Equatable {
    public var packs: [CloudVocabularyPack]
    /// Devices that still hold a deleted version offline must not upload it again on their own.
    public var deletedPackIDs: Set<String>
    /// Catalog entries this version cannot read or verify, by record name, with the reason. They
    /// are left out of `packs` instead of failing the whole catalog.
    public var unreadableEntries: [String: String]

    public init(packs: [CloudVocabularyPack], deletedPackIDs: Set<String> = [], unreadableEntries: [String: String] = [:]) {
        self.packs = packs
        self.deletedPackIDs = deletedPackIDs
        self.unreadableEntries = unreadableEntries
    }
}

public enum VocabularyPackCloudError: Error, Equatable, LocalizedError {
    /// Another device deleted this version from iCloud; only an explicit import shares it again.
    case deletedFromCloud
    /// Chunks of an upload were still missing in iCloud after it re-sent them.
    case incompleteUpload

    public var errorDescription: String? {
        switch self {
        case .deletedFromCloud: "This dictionary was deleted from iCloud on another device. Import it again to share it."
        case .incompleteUpload: "The dictionary upload is incomplete. Try again."
        }
    }
}

/// Catalog fetching must never fetch chunk assets. Implementations store chunks under deterministic IDs.
public protocol VocabularyPackCloudTransport: Sendable {
    func accountIdentifier() async throws -> String
    func catalog() async throws -> VocabularyPackCloudCatalog
    /// Publishes a version's catalog entry once its chunks are uploaded. An automatic upload
    /// (`clearingDeletion` false) must not publish a version with a deletion tombstone, checked
    /// before and after publishing, and throws `VocabularyPackCloudError.deletedFromCloud`. An
    /// explicit re-import (`clearingDeletion` true) clears the tombstone and shares it again.
    func publish(_ pack: CloudVocabularyPack, clearingDeletion: Bool) async throws
    /// The IDs among `ids` that have no uploaded chunk.
    func missingChunks(_ ids: [String]) async throws -> [String]
    func uploadChunk(id: String, data: Data) async throws
    func downloadChunk(id: String, maximumBytes: Int) async throws -> Data
    /// Deletes every chunk, records a tombstone, then removes the catalog entry. Each step is
    /// idempotent, and the entry stays listed until the last step, so an interrupted deletion can be retried.
    func deletePack(_ pack: CloudVocabularyPack) async throws
}

public actor VocabularyPackCloudTransfer {
    public init() {}

    /// The catalog entry of a local package. `checkingEntrySize` false gives the identity of a pack
    /// whose entry is too large to publish.
    public func describe(at package: URL, checkingEntrySize: Bool = true) throws -> CloudVocabularyPack {
        let manifestURL = package.appendingPathComponent("manifest.json")
        let size = try manifestURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
        guard size <= VocabularyPackLimits.default.maximumManifestBytes else {
            throw VocabularyPackError.invalidPackage("Dictionary manifest is too large.")
        }
        let data = try CloudVocabularyPack.canonicalManifestData(Data(contentsOf: manifestURL))
        let manifest = try JSONDecoder().decode(VocabularyPackManifest.self, from: data)
        guard FileSafety.isSafeSingleFilename(manifest.databaseFile) else {
            throw VocabularyPackError.invalidPackage("Unsafe dictionary database filename.")
        }
        var files = [CloudVocabularyPack.File(path: "manifest.json", byteCount: Int64(data.count), sha256: CloudVocabularyPack.digest(data))]
        let databaseSize = try package.appendingPathComponent(manifest.databaseFile).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        files.append(.init(path: manifest.databaseFile, byteCount: Int64(databaseSize), sha256: manifest.databaseSHA256.lowercased()))
        files += manifest.mediaFiles.sorted { $0.path < $1.path }.map { .init(path: "media/" + $0.path, byteCount: $0.byteSize, sha256: $0.sha256.lowercased()) }
        let descriptor = try CloudVocabularyPack(manifestJSON: data, files: files)
        try descriptor.validate(checkingEntrySize: checkingEntrySize)
        return descriptor
    }

    /// Uploads every chunk, then publishes the entry. An explicit upload (an import on this device)
    /// clears a deletion tombstone, so it first makes sure no chunk went missing meanwhile, as a
    /// deletion elsewhere removes them, and sends any missing chunk again.
    public func upload(_ pack: CloudVocabularyPack, from package: URL, transport: any VocabularyPackCloudTransport,
                       explicit: Bool = false, progress: @Sendable (Int64, Int64) -> Void) async throws {
        try pack.validate()
        _ = try await VocabularyPack.open(at: package)
        let uploaded = try pack.manifestBytes()
        let current = try CloudVocabularyPack.canonicalManifestData(Data(contentsOf: package.appendingPathComponent("manifest.json")))
        guard current == uploaded else {
            throw VocabularyPackError.invalidPackage("Dictionary changed during upload.")
        }
        var completed: Int64 = 0
        var chunkDigests: [String: String] = [:]
        for (index, file) in pack.files.enumerated() {
            let manifest = index == 0 ? uploaded : nil
            let handle = index == 0 ? nil : try FileHandle(forReadingFrom: package.appendingPathComponent(file.path))
            defer { try? handle?.close() }
            var offset: Int64 = 0
            var hasher = SHA256()
            while offset < file.byteCount {
                try Task.checkCancellation()
                let count = Int(min(Int64(CloudVocabularyPack.chunkBytes), file.byteCount - offset))
                let bytes = try manifest.map { Data($0[Int(offset)..<Int(offset) + count]) } ?? handle!.read(upToCount: count) ?? Data()
                guard bytes.count == count else { throw VocabularyPackError.invalidPackage("Dictionary changed during upload.") }
                hasher.update(data: bytes)
                let chunkID = pack.chunkID(file: index, chunk: offset / Int64(CloudVocabularyPack.chunkBytes))
                chunkDigests[chunkID] = CloudVocabularyPack.digest(bytes)
                try await transport.uploadChunk(id: chunkID, data: bytes)
                offset += Int64(count); completed += Int64(count)
                progress(completed, pack.byteCount)
            }
            guard hasher.finalize().map({ String(format: "%02x", $0) }).joined() == file.sha256 else {
                throw VocabularyPackError.invalidPackage("Dictionary changed during upload.")
            }
        }
        try Task.checkCancellation()
        if explicit {
            var missing = try await transport.missingChunks(pack.chunkIDs)
            for _ in 0 ..< 3 where !missing.isEmpty {
                for chunkID in missing {
                    try Task.checkCancellation()
                    let bytes = try chunk(chunkID, of: pack, from: package, manifest: uploaded)
                    guard CloudVocabularyPack.digest(bytes) == chunkDigests[chunkID] else {
                        throw VocabularyPackError.invalidPackage("Dictionary changed during upload.")
                    }
                    try await transport.uploadChunk(id: chunkID, data: bytes)
                }
                missing = try await transport.missingChunks(pack.chunkIDs)
            }
            guard missing.isEmpty else { throw VocabularyPackCloudError.incompleteUpload }
        }
        try Task.checkCancellation()
        // Publishing last prevents other devices from offering incomplete uploads.
        try await transport.publish(pack, clearingDeletion: explicit)
    }

    private func chunk(_ chunkID: String, of pack: CloudVocabularyPack, from package: URL, manifest: Data) throws -> Data {
        for (index, file) in pack.files.enumerated() {
            let count = (max(0, file.byteCount) + Int64(CloudVocabularyPack.chunkBytes) - 1) / Int64(CloudVocabularyPack.chunkBytes)
            for chunk in 0 ..< count where pack.chunkID(file: index, chunk: chunk) == chunkID {
                let offset = chunk * Int64(CloudVocabularyPack.chunkBytes)
                let length = Int(min(Int64(CloudVocabularyPack.chunkBytes), file.byteCount - offset))
                if index == 0 { return Data(manifest[Int(offset) ..< Int(offset) + length]) }
                let handle = try FileHandle(forReadingFrom: package.appendingPathComponent(file.path))
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(offset))
                return try handle.read(upToCount: length) ?? Data()
            }
        }
        throw VocabularyPackError.invalidPackage("Unknown dictionary chunk.")
    }

    public func download(_ pack: CloudVocabularyPack, into root: URL, transport: any VocabularyPackCloudTransport,
                         progress: @Sendable (Int64, Int64) -> Void) async throws -> URL {
        try pack.validate()
        let staging = root.appendingPathComponent(".download-\(pack.id).neovocab", isDirectory: true)
        try checkLocalPath(staging, inside: staging)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try protectDownloadWhileLocked(staging)
        var completed: Int64 = 0
        for (index, file) in pack.files.enumerated() {
            try Task.checkCancellation()
            let url = staging.appendingPathComponent(file.path)
            try checkLocalPath(url, inside: staging)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                    throw VocabularyPackError.ioFailure("Could not create the dictionary download.")
                }
            }
            try protectDownloadWhileLocked(url)
            let handle = try FileHandle(forUpdating: url)
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            var offset = min(Int64(min(size, UInt64(file.byteCount))), file.byteCount)
            if offset == file.byteCount {
                if try SHA256File.hexDigest(of: url) != file.sha256 { offset = 0 }
            } else {
                offset -= offset % Int64(CloudVocabularyPack.chunkBytes)
            }
            try handle.truncate(atOffset: UInt64(offset))
            try handle.seek(toOffset: UInt64(offset))
            completed += offset; progress(completed, pack.byteCount)
            while offset < file.byteCount {
                try Task.checkCancellation()
                let count = Int(min(Int64(CloudVocabularyPack.chunkBytes), file.byteCount - offset))
                let bytes = try await transport.downloadChunk(id: pack.chunkID(file: index, chunk: offset / Int64(CloudVocabularyPack.chunkBytes)), maximumBytes: count)
                try Task.checkCancellation()
                guard bytes.count == count else { throw VocabularyPackError.invalidPackage("Incomplete dictionary download. Try again.") }
                try handle.write(contentsOf: bytes)
                try handle.synchronize()
                offset += Int64(count); completed += Int64(count)
                progress(completed, pack.byteCount)
            }
            guard try SHA256File.hexDigest(of: url) == file.sha256 else {
                try handle.truncate(atOffset: 0)
                throw VocabularyPackError.invalidPackage("Dictionary download failed its checksum. Try again.")
            }
        }
        let opened = try await VocabularyPack.open(at: staging)
        guard try CloudVocabularyPack.manifestData(opened.manifest) == CloudVocabularyPack.manifestData(pack.manifest) else {
            throw VocabularyPackError.invalidPackage("Downloaded dictionary does not match its catalog entry.")
        }
        return staging
    }

    private func protectDownloadWhileLocked(_ url: URL) throws {
        #if os(iOS)
        // Dictionary chunks can finish after the screen locks. Keep only the
        // download staging accessible after the device's first unlock.
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                              ofItemAtPath: url.path)
        #endif
    }

    private func checkLocalPath(_ url: URL, inside root: URL) throws {
        var current = url
        while current.path.count >= root.path.count {
            if FileManager.default.fileExists(atPath: current.path),
               try current.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                throw VocabularyPackError.invalidPackage("Dictionary download contains a symbolic link.")
            }
            if current == root { return }
            current.deleteLastPathComponent()
        }
        throw VocabularyPackError.invalidPackage("Unsafe dictionary download path.")
    }
}
