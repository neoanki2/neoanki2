import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Observation

/// Shared Back Up / Verify / Restore workflow for both app shells. Views own
/// file choosers; this model owns validation, sequencing, and user copy.
///
/// Restore is deliberately strict: it requires iCloud sync to be off, no
/// active study session, and an explicit confirmation of the impact summary.
/// See ADR 0006 for how a restored library rejoins iCloud.
@MainActor @Observable
public final class LibraryBackupFeatureModel {
    public enum Activity: Equatable, Sendable {
        case idle, backingUp, verifying, preparingRestore, restoring
    }

    public struct Notice: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public let title: String
        public let message: String
        public let isError: Bool

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.title == rhs.title && lhs.message == rhs.message && lhs.isError == rhs.isError
        }
    }

    /// The impact summary shown before the user confirms a restore.
    public struct RestoreReview: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public let sourceName: String
        public let verification: LibraryBackupVerification
        public let current: LibraryBackupCounts
        let stagedArchive: URL

        public var backupCreatedAt: Date { verification.manifest.createdAt }
        public var backup: LibraryBackupCounts { verification.manifest.counts }

        public var impactMessage: String {
            let date = backupCreatedAt.formatted(date: .abbreviated, time: .shortened)
            var lines = [
                "Your whole library will be replaced with this backup from \(date).",
                "Backup: \(LibraryBackupFeatureModel.summary(backup)).",
                "Current library: \(LibraryBackupFeatureModel.summary(current)).",
                "Items, reviews, and media added or changed after the backup was made will be removed from this device. NeoAnki2 first saves a verified safety copy of your current library.",
            ]
            lines.append(contentsOf: verification.warnings)
            return lines.joined(separator: "\n\n")
        }
    }

    public private(set) var activity: Activity = .idle
    /// A verified archive waiting for the shell to move it to a chosen place.
    public private(set) var preparedBackup: URL?
    public var pendingRestore: RestoreReview?
    public var notice: Notice?
    public private(set) var lastResult: LibraryRestoreResult?

    public var isBusy: Bool { activity != .idle }

    private let library: any LibraryBackupManaging
    private let plan: LibraryRestorePlan
    private let isSyncEnabled: @MainActor () -> Bool
    private let restoreBlockedReason: @MainActor () -> String?
    private let onRestored: @MainActor (LibraryRestoreResult) async -> Void
    private let workDirectory: URL
    private let now: @MainActor () -> Date

    public init(
        library: any LibraryBackupManaging,
        plan: LibraryRestorePlan,
        isSyncEnabled: @escaping @MainActor () -> Bool,
        restoreBlockedReason: @escaping @MainActor () -> String? = { nil },
        onRestored: @escaping @MainActor (LibraryRestoreResult) async -> Void = { _ in },
        workDirectory: URL = FileManager.default.temporaryDirectory,
        now: @escaping @MainActor () -> Date = { .now }
    ) {
        self.library = library
        self.plan = plan
        self.isSyncEnabled = isSyncEnabled
        self.restoreBlockedReason = restoreBlockedReason
        self.onRestored = onRestored
        self.workDirectory = workDirectory
        self.now = now
    }

    public nonisolated static func summary(_ counts: LibraryBackupCounts) -> String {
        func plural(_ value: Int, _ word: String) -> String {
            "\(value.formatted()) \(word)\(value == 1 ? "" : "s")"
        }
        return [plural(counts.decks, "deck"), plural(counts.items, "item"), plural(counts.cards, "card"),
                plural(counts.reviews, "review"), plural(counts.mediaFiles, "media file")].joined(separator: ", ")
    }

    public func suggestedFileName() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "NeoAnki2 Library \(formatter.string(from: now())).\(LibraryBackup.fileExtension)"
    }

    /// Creates and verifies an archive in a private work folder. The shell
    /// then moves `preparedBackup` to the user's chosen destination.
    @discardableResult
    public func prepareBackup() async -> URL? {
        guard !isBusy else { return nil }
        activity = .backingUp
        defer { activity = .idle }
        discardPreparedBackup()
        let folder = workDirectory.appendingPathComponent("neoanki-backup-export-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent(suggestedFileName())
            _ = try await library.createLibraryBackup(at: destination)
            preparedBackup = destination
            return destination
        } catch {
            try? FileManager.default.removeItem(at: folder)
            notice = Notice(title: "Backup Failed", message: Self.message(for: error), isError: true)
            return nil
        }
    }

    /// Reports the outcome of moving the prepared archive and cleans up.
    public func finishBackupExport(_ result: Result<URL, any Error>) {
        switch result {
        case let .success(url):
            notice = Notice(title: "Backup Saved",
                message: "“\(url.lastPathComponent)” was verified and saved. Keep it somewhere other than this device.",
                isError: false)
        case let .failure(error):
            if (error as? CocoaError)?.code != .userCancelled {
                notice = Notice(title: "Backup Not Saved", message: error.localizedDescription, isError: true)
            }
        }
        discardPreparedBackup()
    }

    public func discardPreparedBackup() {
        if let preparedBackup { try? FileManager.default.removeItem(at: preparedBackup.deletingLastPathComponent()) }
        preparedBackup = nil
    }

    /// Checks a chosen archive end to end without changing the library.
    @discardableResult
    public func verifyBackup(at url: URL) async -> LibraryBackupVerification? {
        guard !isBusy else { return nil }
        activity = .verifying
        defer { activity = .idle }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let verification = try await library.verifyLibraryBackup(at: url)
            let created = verification.manifest.createdAt.formatted(date: .abbreviated, time: .shortened)
            let detail = (["Created \(created). Contains \(Self.summary(verification.manifest.counts))."]
                + verification.warnings).joined(separator: "\n\n")
            notice = Notice(title: "Backup Verified", message: detail, isError: false)
            return verification
        } catch {
            notice = Notice(title: "Backup Can’t Be Used", message: Self.message(for: error), isError: true)
            return nil
        }
    }

    /// Verifies and stages a chosen archive, then publishes its impact summary
    /// for confirmation. Nothing in the library changes here.
    public func reviewRestore(from url: URL) async {
        guard !isBusy else { return }
        if let reason = blockingReason() {
            notice = Notice(title: "Can’t Restore Now", message: reason, isError: true)
            return
        }
        activity = .preparingRestore
        defer { activity = .idle }
        cancelRestore()
        let folder = workDirectory.appendingPathComponent("neoanki-restore-source-\(UUID().uuidString)", isDirectory: true)
        do {
            // Copy first so a file-provider eviction or a removed volume cannot
            // change the archive between review and confirmation.
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let staged = folder.appendingPathComponent("restore.\(LibraryBackup.fileExtension)")
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try FileManager.default.copyItem(at: url, to: staged)
            let verification = try await library.verifyLibraryBackup(at: staged)
            let current = try await library.libraryBackupCounts()
            pendingRestore = RestoreReview(sourceName: url.lastPathComponent, verification: verification,
                                           current: current, stagedArchive: staged)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            notice = Notice(title: "Backup Can’t Be Restored", message: Self.message(for: error), isError: true)
        }
    }

    public func cancelRestore() {
        if let pendingRestore {
            try? FileManager.default.removeItem(at: pendingRestore.stagedArchive.deletingLastPathComponent())
        }
        pendingRestore = nil
    }

    /// Performs the confirmed restore.
    @discardableResult
    public func confirmRestore() async -> Bool {
        guard !isBusy, let review = pendingRestore else { return false }
        if let reason = blockingReason() {
            notice = Notice(title: "Can’t Restore Now", message: reason, isError: true)
            return false
        }
        activity = .restoring
        defer { activity = .idle }
        do {
            let result = try await library.restoreLibraryBackup(from: review.stagedArchive, plan: plan)
            cancelRestore()
            lastResult = result
            await onRestored(result)
            var message = "Your library now matches the backup from \(result.restored.createdAt.formatted(date: .abbreviated, time: .shortened)). The previous library was saved as “\(result.safetyCopyURL.lastPathComponent)” in “\(result.safetyCopyURL.deletingLastPathComponent().lastPathComponent)”."
            if !result.retiredSyncStateURLs.isEmpty {
                message += " When you turn iCloud sync back on, NeoAnki2 merges this library with iCloud as if this were a new device."
            }
            notice = Notice(title: "Library Restored", message: message, isError: false)
            return true
        } catch {
            cancelRestore()
            notice = Notice(title: "Restore Failed", message: Self.message(for: error) + " Your library was not replaced.", isError: true)
            return false
        }
    }

    private func blockingReason() -> String? {
        if isSyncEnabled() {
            return "Turn off iCloud sync on this device before restoring. A restore replaces this device’s library; turning sync back on afterwards merges it with iCloud without deleting anything there."
        }
        return restoreBlockedReason()
    }

    nonisolated static func message(for error: any Error) -> String {
        if let error = error as? LocalizedError, let description = error.errorDescription { return description }
        if error is CocoaError { return "NeoAnki2 couldn’t read or write the file. Check that it is available and that there is enough free space." }
        return "Something went wrong. Try again."
    }
}

public extension LibraryFeatureFactory {
    /// Returns nil when the library cannot be backed up as a whole.
    func makeLibraryBackup(
        plan: LibraryRestorePlan,
        isSyncEnabled: @escaping @MainActor () -> Bool,
        restoreBlockedReason: @escaping @MainActor () -> String? = { nil },
        onRestored: @escaping @MainActor (LibraryRestoreResult) async -> Void = { _ in }
    ) -> LibraryBackupFeatureModel? {
        guard let backups = backupCapability else { return nil }
        return LibraryBackupFeatureModel(library: backups, plan: plan, isSyncEnabled: isSyncEnabled,
                                         restoreBlockedReason: restoreBlockedReason, onRestored: onRestored)
    }
}

public extension LibraryFeatureModel {
    /// Shared backup workflow bound to this library's sync and study state.
    func makeLibraryBackupModel() -> LibraryBackupFeatureModel? {
        guard let plan = libraryRestorePlan else { return nil }
        return features.makeLibraryBackup(
            plan: plan,
            isSyncEnabled: { [weak self] in self?.syncEnabled ?? false },
            restoreBlockedReason: { [weak self] in
                self?.activeStudy != nil ? "End the current study session before restoring." : nil
            },
            onRestored: { [weak self] _ in await self?.libraryDidRestore() }
        )
    }

    /// Re-reads every projection after the database was replaced.
    func libraryDidRestore() async {
        dueCounts.invalidate()
        await refresh()
        await refreshSyncStatus()
    }
}
