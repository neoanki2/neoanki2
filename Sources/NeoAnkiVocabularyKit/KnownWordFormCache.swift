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
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                      attributes: [.posixPermissions: 0o700])
        }
        guard (try? FileSafety.requireDirectory(folder, label: "headword cache")) != nil else { return }
        let merged = read(at: url, revisions: revisions).merging(forms) { _, latest in latest }
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(Projection(revisions: revisions, forms: merged)),
           data.count <= Self.maximumBytes {
            try? data.write(to: url, options: .atomic)
        } else if let data = try? encoder.encode(Projection(revisions: revisions, forms: forms)),
                  data.count <= Self.maximumBytes {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func read(at url: URL, revisions: [PackRevision]) -> [String: [String]] {
        guard (try? FileSafety.requireDirectory(url.deletingLastPathComponent(), label: "headword cache")) != nil,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= Self.maximumBytes,
              let data = try? Data(contentsOf: url),
              let projection = try? JSONDecoder().decode(Projection.self, from: data),
              projection.revisions == revisions else { return [:] }
        return projection.forms
    }

    private func location(in root: URL, language: String) -> URL {
        let digest = SHA256.hash(data: Data(language.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(".known-word-forms-v1", isDirectory: true)
            .appendingPathComponent(digest + ".json")
    }
}
