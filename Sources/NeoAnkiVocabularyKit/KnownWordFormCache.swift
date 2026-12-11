import CryptoKit
import Darwin
import Foundation

/// A device-local projection of the spellings the learner has looked up. Empty arrays
/// remember misses, so a word absent from a dictionary does not keep reopening the pack.
actor KnownWordFormCache {
    static let shared = KnownWordFormCache()
    private static let maximumBytes = 32_000_000

    struct PackRevision: Codable, Equatable, Sendable {
        let directory: String
        let digest: String
        let device: Int32
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init(database: URL, digest: String) throws {
            var info = stat()
            guard lstat(database.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                throw VocabularyPackError.invalidPackage("Headword lookup requires a regular database file.")
            }
            directory = database.deletingLastPathComponent().lastPathComponent
            self.digest = digest
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private struct Projection: Codable {
        let revisions: [PackRevision]
        let forms: [String: [String]]
    }

    func load(at root: URL, language: String, revisions: [PackRevision]) -> [String: [String]] {
        read(at: location(in: root, language: language), revisions: revisions)
    }

    func store(_ forms: [String: [String]], at root: URL, language: String, revisions: [PackRevision]) {
        let url = location(in: root, language: language)
        let folder = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: folder.path) {
            // Earlier resolvers' projections are never read again.
            for version in 1..<Self.resolverVersion {
                try? FileManager.default.removeItem(at: root.appendingPathComponent(".known-word-forms-v\(version)", isDirectory: true))
            }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                      attributes: [.posixPermissions: 0o700])
        }
        guard (try? FileSafety.requireDirectory(folder, label: "headword cache")) != nil else { return }
        let merged = read(at: url, revisions: revisions).merging(forms) { _, latest in latest }
        // The file is about to change; decode it again on the next read.
        decoded[url.standardizedFileURL] = nil
        let encoder = JSONEncoder()
        // Over the limit, misses go first: they are cheap to look up again, while the forms found
        // are what saves reopening the pack. Only then does the latest batch replace the rest.
        for candidate in [merged, merged.filter { !$0.value.isEmpty }, forms] {
            if let data = try? encoder.encode(Projection(revisions: revisions, forms: candidate)),
               data.count <= Self.maximumBytes {
                try? data.write(to: url, options: .atomic)
                return
            }
        }
    }

    /// The last projection decoded from each file, valid while the file's
    /// size and modification date are unchanged. Reopening Known Words then
    /// skips reading and decoding a file of up to 32 MB.
    private struct Decoded {
        let size: Int
        let modified: Date
        let projection: Projection
    }
    private var decoded: [URL: Decoded] = [:]

    private func read(at url: URL, revisions: [PackRevision]) -> [String: [String]] {
        let url = url.standardizedFileURL
        guard (try? FileSafety.requireDirectory(url.deletingLastPathComponent(), label: "headword cache")) != nil,
              let values = try? url.resourceValues(forKeys: [
                  .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
              ]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= Self.maximumBytes else {
            decoded[url] = nil
            return [:]
        }
        let modified = values.contentModificationDate ?? .distantPast
        let projection: Projection
        if let memo = decoded[url], memo.size == size, memo.modified == modified {
            projection = memo.projection
        } else {
            guard let data = try? Data(contentsOf: url),
                  let fresh = try? JSONDecoder().decode(Projection.self, from: data) else {
                decoded[url] = nil
                return [:]
            }
            projection = fresh
            decoded[url] = Decoded(size: size, modified: modified, projection: fresh)
        }
        guard projection.revisions == revisions else { return [:] }
        return projection.forms
    }

    /// The version of the dictionary-form resolver whose answers the cache holds. Bump it whenever
    /// the forms a word maps to change, so earlier answers are not reused: 2 maps Japanese
    /// conjugations to their dictionary forms; 3 ranks Japanese homophones by corpus frequency;
    /// 4 keeps forms in the word's language and alphabet, drops capitalized forms beside lowercase
    /// ones, lists headwords first, and reads older Ukrainian spellings; 5 limits the Ukrainian и → і
    /// spelling to loanword suffixes.
    static let resolverVersion = 5

    /// The folder name carries the resolver version.
    static let folderName = ".known-word-forms-v\(resolverVersion)"

    private func location(in root: URL, language: String) -> URL {
        let digest = SHA256.hash(data: Data(language.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(Self.folderName, isDirectory: true)
            .appendingPathComponent(digest + ".json")
    }
}
