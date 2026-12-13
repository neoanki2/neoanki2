import Foundation
import NeoAnkiCore

/// Starts and stops access to a user-selected, security-scoped file or folder.
@MainActor
public protocol SecurityScopedResourceAccessing {
    func startAccessing(_ url: URL) -> Bool
    func stopAccessing(_ url: URL)
}

@MainActor
public struct SystemSecurityScopedResourceAccess: SecurityScopedResourceAccessing {
    public init() {}

    public func startAccessing(_ url: URL) -> Bool {
        url.startAccessingSecurityScopedResource()
    }

    public func stopAccessing(_ url: URL) {
        url.stopAccessingSecurityScopedResource()
    }
}

/// A row file a bulk import can read.
public enum ImportFileFormat: String, Sendable, CaseIterable {
    case json = "JSON"
    case csv = "CSV"

    /// The format named by a file's extension, if it is a row file.
    public init?(url: URL) {
        switch url.pathExtension.lowercased() {
        case "json": self = .json
        case "csv": self = .csv
        default: return nil
        }
    }
}

public struct ImportFileInspection: Sendable {
    public let containsRelativeMediaPaths: Bool

    public init(containsRelativeMediaPaths: Bool) {
        self.containsRelativeMediaPaths = containsRelativeMediaPaths
    }
}

/// Checks a selected row file before review and reads its payload for import.
public protocol ImportFileInspecting: Sendable {
    func inspectSelection(at url: URL, format: ImportFileFormat) async throws -> ImportFileInspection
    func readPayload(at url: URL) async throws -> Data
}

/// Enforces `ImportLimits.maxPayloadBytes` from the file's size before any
/// full read, then repeats the check on a bounded read. Work runs off the main
/// actor.
public struct SystemImportFileInspector: ImportFileInspecting {
    private let relativeMediaProbe: @Sendable (Data) -> Bool

    public init(
        relativeMediaProbe: @escaping @Sendable (Data) -> Bool = SystemImportFileInspector.containsRelativePath
    ) {
        self.relativeMediaProbe = relativeMediaProbe
    }

    public func inspectSelection(at url: URL, format: ImportFileFormat) async throws -> ImportFileInspection {
        let relativeMediaProbe = self.relativeMediaProbe
        return try await Task.detached(priority: .userInitiated) {
            try Self.validateFileSize(at: url)
            guard format == .json else {
                return ImportFileInspection(containsRelativeMediaPaths: false)
            }
            let data = try Self.readBoundedPayload(at: url)
            return ImportFileInspection(containsRelativeMediaPaths: relativeMediaProbe(data))
        }.value
    }

    public func readPayload(at url: URL) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            try Self.validateFileSize(at: url)
            return try Self.readBoundedPayload(at: url)
        }.value
    }

    private static func validateFileSize(at url: URL) throws {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else {
            throw ImportError.invalidFormat("Choose a regular JSON or CSV file.")
        }
        if let size = values.fileSize, size > ImportLimits.maxPayloadBytes {
            throw oversizedFileError
        }
    }

    private static func readBoundedPayload(at url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let maximumProbeBytes = ImportLimits.maxPayloadBytes + 1
        let data = try handle.read(upToCount: maximumProbeBytes) ?? Data()
        guard data.count <= ImportLimits.maxPayloadBytes else {
            throw oversizedFileError
        }
        return data
    }

    private static var oversizedFileError: ImportError {
        .invalidFormat("The file is larger than \(ImportLimits.maxPayloadBytes / 1_000_000) MB.")
    }

    /// Whether any JSON object names a relative media `path`, which needs the
    /// containing folder to resolve.
    public static func containsRelativePath(in data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            return false
        }
        return containsRelativePath(in: object)
    }

    private static func containsRelativePath(in value: Any) -> Bool {
        if let dictionary = value as? [String: Any] {
            if let path = dictionary["path"] as? String,
               !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !NSString(string: path).isAbsolutePath {
                return true
            }
            return dictionary.values.contains(where: containsRelativePath)
        }
        if let array = value as? [Any] {
            return array.contains(where: containsRelativePath)
        }
        return false
    }
}
