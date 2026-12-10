import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

@MainActor
private final class BackupHarness {
    let root: URL
    let library: URL
    let repository: SQLiteLibraryRepository
    let work: URL
    var syncEnabled = false
    var blockedReason: String?
    var restoredCount = 0
    private(set) var model: LibraryBackupFeatureModel!

    init() async throws {
        root = TestTemporaryDirectory.url.appendingPathComponent("backup-feature-\(UUID().uuidString)")
        library = root.appendingPathComponent("Library", isDirectory: true)
        work = root.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        repository = try SQLiteLibraryRepository(databaseURL: library.appendingPathComponent("library.sqlite"))
        try await repository.bootstrap()
        model = LibraryBackupFeatureModel(
            library: repository,
            plan: .beside(libraryDirectory: library, syncStateNames: ["sync"]),
            isSyncEnabled: { [unowned self] in syncEnabled },
            restoreBlockedReason: { [unowned self] in blockedReason },
            onRestored: { [unowned self] _ in restoredCount += 1 },
            workDirectory: work,
            now: { Date(timeIntervalSince1970: 1_760_000_000) }
        )
    }

    func addItem(_ front: String) async throws {
        _ = try await repository.createItem(Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text(front)),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
        ]), asOf: .now)
    }

    func savedBackup() async throws -> URL {
        let prepared = try #require(await model.prepareBackup())
        let destination = root.appendingPathComponent(prepared.lastPathComponent)
        try FileManager.default.moveItem(at: prepared, to: destination)
        model.finishBackupExport(.success(destination))
        return destination
    }

    func workLeftovers() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: work.path) }

    deinit { try? FileManager.default.removeItem(at: root) }
}

@MainActor
@Test func backupThenConfirmedRestoreReplacesLaterChangesAndKeepsSafetyCopy() async throws {
    let harness = try await BackupHarness()
    try await harness.addItem("Before")
    let backup = try await harness.savedBackup()
    #expect(harness.model.notice?.title == "Backup Saved")
    let name = harness.model.suggestedFileName()
    #expect(name.hasPrefix("NeoAnki2 Library 2025-10-") && name.hasSuffix(".neobackup"))
    #expect(try harness.workLeftovers().isEmpty)

    #expect(await harness.model.verifyBackup(at: backup)?.manifest.counts.items == 1)
    #expect(harness.model.notice?.title == "Backup Verified")

    try await harness.addItem("After")
    await harness.model.reviewRestore(from: backup)
    let review = try #require(harness.model.pendingRestore)
    #expect(review.backup.items == 1)
    #expect(review.current.items == 2)
    #expect(review.impactMessage.contains("1 item,"))
    #expect(review.impactMessage.contains("2 items,"))
    #expect(review.impactMessage.contains("will be removed from this device"))
    #expect(try await harness.repository.listItems().count == 2, "Reviewing a restore must not change the library")

    #expect(await harness.model.confirmRestore())
    #expect(harness.model.notice?.title == "Library Restored")
    #expect(harness.restoredCount == 1)
    #expect(try await harness.repository.listItems().count == 1)
    let safety = try #require(harness.model.lastResult?.safetyCopyURL)
    #expect(safety.deletingLastPathComponent().lastPathComponent == "Restore Safety Copies")
    #expect(try await LibraryBackup.verify(at: safety).manifest.counts.items == 2)
    #expect(harness.model.pendingRestore == nil)
    #expect(try harness.workLeftovers().isEmpty)
}

@MainActor
@Test func restoreIsRefusedWhileSyncIsOnOrStudyIsActive() async throws {
    let harness = try await BackupHarness()
    try await harness.addItem("Kept")
    let backup = try await harness.savedBackup()

    harness.syncEnabled = true
    await harness.model.reviewRestore(from: backup)
    #expect(harness.model.pendingRestore == nil)
    #expect(harness.model.notice?.title == "Can’t Restore Now")
    #expect(harness.model.notice?.message.hasPrefix("Turn off iCloud sync") == true)

    harness.syncEnabled = false
    await harness.model.reviewRestore(from: backup)
    #expect(harness.model.pendingRestore != nil)
    // Study started between review and confirmation.
    harness.blockedReason = "End the current study session before restoring."
    #expect(await harness.model.confirmRestore() == false)
    #expect(harness.model.notice?.message == "End the current study session before restoring.")
    #expect(harness.restoredCount == 0)

    harness.model.cancelRestore()
    #expect(harness.model.pendingRestore == nil)
    #expect(try harness.workLeftovers().isEmpty)
}

@MainActor
@Test func damagedBackupIsRejectedWithoutTouchingTheLibrary() async throws {
    let harness = try await BackupHarness()
    try await harness.addItem("Kept")
    let backup = try await harness.savedBackup()
    var bytes = try Data(contentsOf: backup)
    bytes = bytes.prefix(bytes.count / 2)
    try bytes.write(to: backup)

    #expect(await harness.model.verifyBackup(at: backup) == nil)
    #expect(harness.model.notice?.title == "Backup Can’t Be Used")
    await harness.model.reviewRestore(from: backup)
    #expect(harness.model.pendingRestore == nil)
    #expect(harness.model.notice?.title == "Backup Can’t Be Restored")
    #expect(try await harness.repository.listItems().count == 1)
    #expect(try harness.workLeftovers().isEmpty)
}
