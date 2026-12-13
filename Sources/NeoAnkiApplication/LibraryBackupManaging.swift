import Foundation
import NeoAnkiCore

/// Whole-library backup and restore. Optional so compatibility repositories
/// and test doubles remain source compatible.
public protocol LibraryBackupManaging: Sendable {
    /// The folder holding the library, beside which restore keeps safety copies.
    var libraryDirectory: URL { get }
    func libraryBackupCounts() async throws -> LibraryBackupCounts
    func createLibraryBackup(at destination: URL) async throws -> LibraryBackupManifest
    func verifyLibraryBackup(at url: URL) async throws -> LibraryBackupVerification
    func restoreLibraryBackup(from url: URL, plan: LibraryRestorePlan) async throws -> LibraryRestoreResult
}

/// Device-local locations owned by the platform composition root.
public struct LibraryRestorePlan: Sendable, Equatable {
    /// Directory receiving the pre-restore safety archive and retired sync state.
    public let safetyDirectory: URL
    /// Sync metadata directories to retire so the next iCloud enable performs
    /// a fresh first merge rather than resuming against replaced contents.
    public let syncStateDirectories: [URL]

    public init(safetyDirectory: URL, syncStateDirectories: [URL]) {
        self.safetyDirectory = safetyDirectory
        self.syncStateDirectories = syncStateDirectories
    }

    /// Standard locations inside the library folder. `syncStateNames` are
    /// files or folders in that folder owned by the platform's sync services.
    public static func beside(libraryDirectory: URL, syncStateNames: [String]) -> LibraryRestorePlan {
        LibraryRestorePlan(
            safetyDirectory: libraryDirectory.appendingPathComponent("Restore Safety Copies", isDirectory: true),
            syncStateDirectories: syncStateNames.map { libraryDirectory.appendingPathComponent($0) }
        )
    }
}

extension SQLiteLibraryRepository: LibraryBackupManaging {
    public nonisolated var libraryDirectory: URL { store.libraryDirectory }

    public func libraryBackupCounts() async throws -> LibraryBackupCounts {
        try await store.libraryBackupCounts()
    }

    public func createLibraryBackup(at destination: URL) async throws -> LibraryBackupManifest {
        try await store.createLibraryBackup(at: destination)
    }

    public func verifyLibraryBackup(at url: URL) async throws -> LibraryBackupVerification {
        try await LibraryBackup.verify(at: url)
    }

    public func restoreLibraryBackup(from url: URL, plan: LibraryRestorePlan) async throws -> LibraryRestoreResult {
        let stamp = Self.safetyStamp(.now)
        return try await store.restoreLibraryBackup(
            from: url,
            safetyCopy: plan.safetyDirectory.appendingPathComponent("Before restore \(stamp).\(LibraryBackup.fileExtension)"),
            retiringSyncState: plan.syncStateDirectories,
            retiredStateDirectory: plan.safetyDirectory.appendingPathComponent("Sync state before restore \(stamp)", isDirectory: true)
        )
    }

    private static func safetyStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        return formatter.string(from: date)
    }
}
