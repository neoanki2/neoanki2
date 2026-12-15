import CryptoKit
import Foundation
import zlib

/// The working directory of one catalog pack download, inside the vocabulary library root.
///
/// The app downloads each catalog file to `downloadFile(at:)`; `accept(fileAt:)` checks the
/// downloaded size and SHA-256 against the catalog before anything reads the bytes, decompresses
/// a gzip file by streaming it, and checks the installed size and SHA-256. `finish()` then
/// checks the assembled manifest against the catalog entry and returns the `.neovocab`
/// directory, which `InstalledVocabularyPackStore.install` validates fully like any import.
/// The directory is hidden, so neither the library nor the API lists it.
public struct VocabularyPackCatalogStaging: Sendable {
    public static let containerName = ".catalog-downloads"
    public let entry: VocabularyPackCatalogEntry
    public let directory: URL
    public var packageURL: URL { directory.appendingPathComponent("Pack.neovocab", isDirectory: true) }

    /// Starts a fresh working directory for `entry`, discarding any earlier one for the same pack.
    public static func prepare(_ entry: VocabularyPackCatalogEntry, in root: URL) throws -> VocabularyPackCatalogStaging {
        try entry.validate()
        let container = root.appendingPathComponent(containerName, isDirectory: true)
        let staging = VocabularyPackCatalogStaging(
            entry: entry, directory: container.appendingPathComponent(directoryName(for: entry.id), isDirectory: true))
        let manager = FileManager.default
        try manager.createDirectory(at: container, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileSafety.requireDirectory(container, label: "download folder")
        if manager.fileExists(atPath: staging.directory.path) { try manager.removeItem(at: staging.directory) }
        try manager.createDirectory(at: staging.packageURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try protectWhileLocked(staging.directory)
        try protectWhileLocked(staging.packageURL)
        return staging
    }

    /// A fixed name per pack ID that no catalog text can steer outside the container.
    static func directoryName(for id: String) -> String { String(CloudVocabularyPack.digest(Data(id.utf8)).prefix(32)) }

    /// Removes the working directories of downloads that are not running, such as those an
    /// interrupted app left behind. `activeIDs` are the pack IDs still downloading.
    public static func removeAbandoned(in root: URL, keeping activeIDs: Set<String>) {
        let container = root.appendingPathComponent(containerName, isDirectory: true)
        let kept = Set(activeIDs.map(directoryName(for:)))
        guard let children = try? FileManager.default.contentsOfDirectory(at: container, includingPropertiesForKeys: nil) else { return }
        for child in children where !kept.contains(child.lastPathComponent) {
            try? FileManager.default.removeItem(at: child)
        }
    }

    /// The free space a download needs: every installed file, again for the copy that
    /// installation validates, and the largest file's download, which is deleted once decompressed.
    public static func requiredSpace(for entry: VocabularyPackCatalogEntry) -> Int64 {
        entry.installedSize * 2 + (entry.files.map(\.downloadSize).max() ?? 0)
    }

    /// Throws `insufficientSpace` when the volume holding `root` cannot fit the download.
    /// A volume that does not report its capacity is not checked.
    public static func checkFreeSpace(for entry: VocabularyPackCatalogEntry, in root: URL) throws {
        var probe = root
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 { probe.deleteLastPathComponent() }
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        guard let available = values?.volumeAvailableCapacityForImportantUsage ?? values?.volumeAvailableCapacity.map(Int64.init) else { return }
        let required = requiredSpace(for: entry)
        if available < required { throw VocabularyPackCatalogError.insufficientSpace(required: required, available: available) }
    }

    /// An empty file to stream the download of `entry.files[index]` into.
    public func downloadFile(at index: Int) throws -> URL {
        let url = directory.appendingPathComponent("download-\(index)", isDirectory: false)
        try? FileManager.default.removeItem(at: url)
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw VocabularyPackError.ioFailure("Could not create the download file.")
        }
        try Self.protectWhileLocked(url)
        return url
    }

    /// Verifies the downloaded file and moves or decompresses it into the package.
    public func accept(fileAt index: Int) throws {
        let file = entry.files[index]
        let name = (file.path as NSString).lastPathComponent
        let downloaded = directory.appendingPathComponent("download-\(index)", isDirectory: false)
        try FileSafety.requireRegularFile(downloaded, label: "download")
        guard try FileSafety.fileSize(downloaded) == file.downloadSize else { throw VocabularyPackCatalogError.sizeMismatch(name) }
        guard try SHA256File.hexDigest(of: downloaded) == file.downloadSHA256 else {
            try? FileManager.default.removeItem(at: downloaded)
            throw VocabularyPackCatalogError.checksumMismatch(name)
        }
        try VocabularyPackCatalogEntry.validatePath(file.path)
        let target = packageURL.appendingPathComponent(file.path, isDirectory: false)
        let parent = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let folder = (file.path as NSString).deletingLastPathComponent
        if !folder.isEmpty { try FileSafety.requireNoSymlinkComponents(relativePath: folder, below: packageURL) }
        guard !FileManager.default.fileExists(atPath: target.path) else { throw VocabularyPackCatalogError.invalidEntry("A file is listed twice.") }
        if file.isGzip {
            do {
                try GzipFile.inflate(downloaded, to: target, expectedSize: file.size, expectedSHA256: file.sha256.lowercased(), name: name)
            } catch {
                try? FileManager.default.removeItem(at: target)
                throw error
            }
            try? FileManager.default.removeItem(at: downloaded)
        } else {
            try FileManager.default.moveItem(at: downloaded, to: target)
        }
        try Self.protectWhileLocked(target)
    }

    /// Checks the assembled pack's manifest against the catalog and returns the package.
    public func finish() throws -> URL {
        let (manifest, _) = try VocabularyPack.readManifest(in: packageURL, limits: .default)
        guard manifest.id == entry.id else { throw VocabularyPackCatalogError.packMismatch("its identifier differs.") }
        guard manifest.databaseSHA256.lowercased() == entry.databaseSHA256.lowercased(),
              manifest.databaseFile == entry.databaseFile else {
            throw VocabularyPackCatalogError.packMismatch("its database differs.")
        }
        guard manifest.formatVersion == entry.packFormatVersion else { throw VocabularyPackCatalogError.packMismatch("its format differs.") }
        let listedMedia = Set(entry.files.map(\.path).filter { $0.hasPrefix("media/") })
        guard Set(manifest.mediaFiles.map { "media/" + $0.path }) == listedMedia else {
            throw VocabularyPackCatalogError.packMismatch("its media files differ.")
        }
        return packageURL
    }

    public func remove() { try? FileManager.default.removeItem(at: directory) }

    private static func protectWhileLocked(_ url: URL) throws {
        #if os(iOS)
        // Downloads can continue after the screen locks, as iCloud dictionary downloads do.
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                              ofItemAtPath: url.path)
        #endif
    }
}

/// Streaming gzip decompression of a file, never holding more than a buffer in memory.
public enum GzipFile {
    static let chunkBytes = 1_048_576

    /// Decompresses `source` (one or more gzip members) into a new file at `destination`,
    /// failing as soon as the output exceeds `expectedSize`, and checks its size and SHA-256.
    public static func inflate(_ source: URL, to destination: URL, expectedSize: Int64, expectedSHA256: String, name: String) throws {
        let input: FileHandle
        do { input = try FileHandle(forReadingFrom: source) } catch { throw VocabularyPackError.ioFailure(error.localizedDescription) }
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw VocabularyPackError.ioFailure("Could not create \(name).")
        }
        let output: FileHandle
        do { output = try FileHandle(forWritingTo: destination) } catch { throw VocabularyPackError.ioFailure(error.localizedDescription) }
        defer { try? output.close() }

        let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
        stream.initialize(to: z_stream())
        defer { inflateEnd(stream); stream.deinitialize(count: 1); stream.deallocate() }
        // 16 + MAX_WBITS: a gzip wrapper, not zlib or raw DEFLATE.
        guard inflateInit2_(stream, 16 + MAX_WBITS, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw VocabularyPackCatalogError.corruptDownload(name)
        }
        var buffer = [UInt8](repeating: 0, count: chunkBytes)
        var hasher = SHA256()
        var written: Int64 = 0
        var ended = false
        var sawInput = false
        while true {
            try Task.checkCancellation()
            let finished: Bool = try autoreleasepool {
                let chunk: Data
                do { chunk = try input.read(upToCount: chunkBytes) ?? Data() }
                catch { throw VocabularyPackError.ioFailure(error.localizedDescription) }
                if chunk.isEmpty { return true }
                sawInput = true
                try chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    stream.pointee.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: Bytef.self).baseAddress)
                    stream.pointee.avail_in = uInt(raw.count)
                    while stream.pointee.avail_in > 0 {
                        if ended {
                            // Another gzip member follows, as `gunzip` reads concatenated files.
                            guard inflateReset(stream) == Z_OK else { throw VocabularyPackCatalogError.corruptDownload(name) }
                            ended = false
                        }
                        let produced: Int = try buffer.withUnsafeMutableBufferPointer { out in
                            stream.pointee.next_out = out.baseAddress
                            stream.pointee.avail_out = uInt(out.count)
                            let status = zlib.inflate(stream, Z_NO_FLUSH)
                            switch status {
                            case Z_STREAM_END: ended = true
                            case Z_OK, Z_BUF_ERROR: break
                            default: throw VocabularyPackCatalogError.corruptDownload(name)
                            }
                            return out.count - Int(stream.pointee.avail_out)
                        }
                        if produced > 0 {
                            written += Int64(produced)
                            guard written <= expectedSize else { throw VocabularyPackCatalogError.sizeMismatch(name) }
                            let bytes = Data(buffer[0 ..< produced])
                            hasher.update(data: bytes)
                            do { try output.write(contentsOf: bytes) } catch { throw VocabularyPackError.ioFailure(error.localizedDescription) }
                        } else if !ended, stream.pointee.avail_in > 0 {
                            // No progress with input left means the stream is damaged.
                            throw VocabularyPackCatalogError.corruptDownload(name)
                        }
                    }
                }
                return false
            }
            if finished { break }
        }
        // Drain output that zlib still holds after the input ran out.
        while sawInput, !ended {
            let produced: Int = try buffer.withUnsafeMutableBufferPointer { out in
                stream.pointee.next_in = nil
                stream.pointee.avail_in = 0
                stream.pointee.next_out = out.baseAddress
                stream.pointee.avail_out = uInt(out.count)
                let status = zlib.inflate(stream, Z_NO_FLUSH)
                if status == Z_STREAM_END { ended = true } else if status != Z_OK { throw VocabularyPackCatalogError.corruptDownload(name) }
                return out.count - Int(stream.pointee.avail_out)
            }
            if produced == 0, !ended { throw VocabularyPackCatalogError.corruptDownload(name) }
            written += Int64(produced)
            guard written <= expectedSize else { throw VocabularyPackCatalogError.sizeMismatch(name) }
            let bytes = Data(buffer[0 ..< produced])
            hasher.update(data: bytes)
            do { try output.write(contentsOf: bytes) } catch { throw VocabularyPackError.ioFailure(error.localizedDescription) }
        }
        guard sawInput, ended else { throw VocabularyPackCatalogError.corruptDownload(name) }
        guard written == expectedSize else { throw VocabularyPackCatalogError.sizeMismatch(name) }
        guard hasher.finalize().map({ String(format: "%02x", $0) }).joined() == expectedSHA256.lowercased() else {
            throw VocabularyPackCatalogError.checksumMismatch(name)
        }
        do { try output.synchronize() } catch { throw VocabularyPackError.ioFailure(error.localizedDescription) }
    }
}
