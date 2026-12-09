import Foundation

extension SQLiteDatabase {
    func libraryBackupCounts() throws -> LibraryBackupCounts {
        func count(_ table: String) throws -> Int {
            Int(try query("SELECT COUNT(*) AS count FROM \(table);").first?["count"] as? Int64 ?? 0)
        }
        return LibraryBackupCounts(decks: try count("decks"), itemTypes: try count("item_types"),
            items: try count("items"), cards: try count("cards"), reviews: try count("review_logs"),
            mediaFiles: try count("media_assets"))
    }
}

extension ItemStore {
    /// Folder containing the library database, `media`, and device-local
    /// recovery files such as restore safety copies.
    public nonisolated var libraryDirectory: URL { databaseURL.deletingLastPathComponent() }

    /// Current library totals, shown beside a backup's totals before restore.
    public func libraryBackupCounts() async throws -> LibraryBackupCounts {
        try await database.libraryBackupCounts()
    }

    /// Writes a verified `.neobackup` archive: a consistent SQLite snapshot of
    /// the open library plus every local media file it catalogs. The library
    /// remains usable while the archive is written; the snapshot defines its
    /// contents. `destination` is replaced only after verification succeeds.
    @discardableResult
    public func createLibraryBackup(at destination: URL, now: Date = .now) async throws -> LibraryBackupManifest {
        _ = try await database.libraryID()
        let fileManager = FileManager.default
        let work = fileManager.temporaryDirectory
            .appendingPathComponent("neoanki-backup-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: work) }
        let snapshot = work.appendingPathComponent(LibraryBackup.databaseEntryName)
        try await database.backup(to: snapshot)
        let inspection = try await Task.detached(priority: .userInitiated) {
            try BackupDatabaseInspection.inspect(snapshot)
        }.value

        var sources: [(entry: LibraryBackupMediaEntry, url: URL)] = []
        var locallyMissing: [LibraryBackupMediaEntry] = []
        for media in inspection.media {
            guard let kind = MediaKind(rawValue: media.kind),
                  let url = try? await mediaStore?.backupFileURL(hash: media.hash, fileExtension: media.fileExtension, kind: kind),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, Int64(values.fileSize ?? -1) == media.byteSize else {
                locallyMissing.append(media)
                continue
            }
            sources.append((media, url))
        }

        let archiveURL = work.appendingPathComponent("library.\(LibraryBackup.fileExtension)")
        let counts = inspection.counts
        let libraryID = inspection.libraryID
        let schemaVersion = inspection.schemaVersion
        let initiallyMissing = locallyMissing
        let mediaSources = sources
        let manifest = try await Task.detached(priority: .userInitiated) { () throws -> LibraryBackupManifest in
            let archive = try BackupArchive.create(at: archiveURL)
            let database = try archive.add(name: LibraryBackup.databaseEntryName, contentsOf: snapshot)
            var archived: [LibraryBackupMediaEntry] = []
            var missing = initiallyMissing
            for source in mediaSources {
                try Task.checkCancellation()
                // A file whose bytes no longer match its content address is
                // damaged locally; record it as missing rather than archive it.
                guard let digest = try? LibraryBackup.sha256Hex(ofFileAt: source.url),
                      digest.hash == source.entry.hash, digest.size == source.entry.byteSize else {
                    missing.append(source.entry)
                    continue
                }
                try archive.add(name: source.entry.archiveName, contentsOf: source.url)
                archived.append(source.entry)
            }
            let manifest = LibraryBackupManifest(createdAt: now, libraryID: libraryID, schemaVersion: schemaVersion,
                databaseSHA256: database.sha256, databaseByteSize: database.size, counts: counts,
                media: archived, missingMedia: missing.sorted { $0.hash < $1.hash })
            try archive.finish(manifest: manifest)
            _ = try LibraryBackup.verifyAndExtract(at: archiveURL, into: nil)
            return manifest
        }.value
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: archiveURL)
        } else {
            try fileManager.moveItem(at: archiveURL, to: destination)
        }
        return manifest
    }

    /// Replaces the whole library with a verified backup.
    ///
    /// The archive is fully verified and staged before anything changes. A
    /// verified safety archive of the current library is written to
    /// `safetyCopy` next. Media files are installed (additively) and then the
    /// database pages are replaced through SQLite's backup API on the open
    /// connection, so the single writer is never bypassed and no live file is
    /// swapped. Finally `retiringSyncState` directories are moved into
    /// `retiredStateDirectory`, which makes the next iCloud enable a fresh
    /// first merge. Callers must stop sync before calling this.
    public func restoreLibraryBackup(
        from archiveURL: URL,
        safetyCopy: URL,
        retiringSyncState: [URL] = [],
        retiredStateDirectory: URL? = nil,
        now: Date = .now
    ) async throws -> LibraryRestoreResult {
        let fileManager = FileManager.default
        let staging = databaseURL.deletingLastPathComponent()
            .appendingPathComponent(".restore-staging-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }

        let verification = try await Task.detached(priority: .userInitiated) {
            try LibraryBackup.verifyAndExtract(at: archiveURL, into: staging)
        }.value
        let manifest = verification.manifest
        let stagedDatabase = staging.appendingPathComponent(LibraryBackup.databaseEntryName)
        do {
            // Bring an older backup to the current schema on the staged copy,
            // never on the live library.
            let staged = try SQLiteDatabase(path: stagedDatabase, createIfMissing: false)
            try await staged.migrate()
            try await staged.ensureTemplateDefinitionFormat()
        }
        if !manifest.media.isEmpty, mediaStore == nil {
            throw DatabaseError.invalidMediaAsset("Media storage is unavailable.")
        }

        automaticMaintenanceSuspended = true
        automaticMaintenanceTask?.cancel()
        automaticMaintenanceTask = nil
        await acquireExternalMutationSlot()
        defer {
            releaseExternalMutationSlot()
            automaticMaintenanceSuspended = false
            requestAutomaticSchedulingMaintenance(after: 0)
        }
        await waitForAutomaticMaintenanceIdle()

        let cursorBeforeSafetyCopy = try await database.currentChangeCursor()
        let safety = try await createLibraryBackup(at: safetyCopy, now: now)
        if let mediaStore {
            for media in manifest.media {
                guard let kind = MediaKind(rawValue: media.kind) else { continue }
                try await mediaStore.installRestoredFile(
                    from: staging.appendingPathComponent(media.archiveName),
                    hash: media.hash, fileExtension: media.fileExtension, kind: kind
                )
            }
        }
        // A write that landed after the safety snapshot would be lost; refuse.
        guard try await database.currentChangeCursor() == cursorBeforeSafetyCopy else {
            throw LibraryBackupError.libraryBusy(
                "The library changed while the restore was being prepared. Nothing was replaced. Try again."
            )
        }
        try await database.replaceContents(withDatabaseAt: stagedDatabase)
        resetDerivedStateAfterLibraryReplacement()
        try await bootstrap()

        var retired: [URL] = []
        if let retiredStateDirectory {
            for source in retiringSyncState where fileManager.fileExists(atPath: source.path) {
                try fileManager.createDirectory(at: retiredStateDirectory, withIntermediateDirectories: true)
                let destination = retiredStateDirectory.appendingPathComponent(source.lastPathComponent, isDirectory: true)
                try fileManager.moveItem(at: source, to: destination)
                retired.append(destination)
            }
        }
        return LibraryRestoreResult(restored: manifest, previousCounts: safety.counts,
                                    safetyCopyURL: safetyCopy, retiredSyncStateURLs: retired)
    }
}
