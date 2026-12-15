import Foundation
import NeoAnkiApplication
import NeoAnkiVocabularyKit
import Observation

public struct VocabularyPackTransferProgress: Sendable, Equatable {
    public var isUploading: Bool
    public var completedBytes: Int64
    public var totalBytes: Int64
}

/// What a platform download activity shows: an iCloud or a catalog pack download.
public struct VocabularyPackDownloadSubject: Sendable, Equatable {
    public var title: String
    public var byteCount: Int64
    public init(title: String, byteCount: Int64) { self.title = title; self.byteCount = byteCount }
}

@MainActor public protocol VocabularyPackDownloadActivity: Sendable {
    func begin()
    func update(completedBytes: Int64, totalBytes: Int64)
    func finish(success: Bool)
}

/// Shared presentation state for independently synchronized, immutable offline dictionaries.
@MainActor @Observable
public final class VocabularyPackSyncModel {
    public typealias DownloadActivityFactory = @MainActor (
        VocabularyPackDownloadSubject, @escaping @MainActor () -> Void
    ) -> any VocabularyPackDownloadActivity

    public private(set) var catalog: [CloudVocabularyPack] = []
    public private(set) var localPacks: [InstalledVocabularyPack] = []
    public private(set) var localKeys: [String: String] = [:]
    public private(set) var localSizes: [String: Int64] = [:]
    public private(set) var isEnabled = false
    public private(set) var isRefreshing = false
    public private(set) var transfers: [String: VocabularyPackTransferProgress] = [:]
    public private(set) var errors: [String: String] = [:]
    public private(set) var catalogError: String?
    /// iCloud catalog entries this version cannot read, usually dictionaries from a newer
    /// NeoAnki2. They are not listed, and a local copy with the same identity is not uploaded again.
    public private(set) var unreadableCatalogIDs: Set<String> = []
    /// Versions deleted from iCloud. An offline copy of one is never uploaded again automatically.
    public private(set) var deletedPackIDs: Set<String> = []
    /// Catalog versions whose iCloud deletion is in progress.
    public private(set) var cloudDeletions: Set<String> = []
    public var isAvailable: Bool { transport != nil }
    /// Pack IDs that a catalog download is downloading or installing. They count as transferring,
    /// so an iCloud download or a removal of the same pack waits for it.
    var catalogDownloadPackIDs: Set<String> = []
    private let rootURL: URL
    private let store: InstalledVocabularyPackStore
    private let transport: (any VocabularyPackCloudTransport)?
    private let makeDownloadActivity: DownloadActivityFactory?
    private let transfer = VocabularyPackCloudTransfer()
    private var accountID: String?
    private var generation = 0
    private var automaticTask: Task<Void, Never>?
    private var uploadTask: Task<Void, Never>?
    private var downloads: [String: Task<Void, Never>] = [:]
    /// Versions whose iCloud deletion finished in this session, in order. A catalog fetch that
    /// began before one finished does not list it again.
    private var completedDeletions: [String] = []
    private let refreshInterval: Duration

    public init(rootURL: URL, transport: (any VocabularyPackCloudTransport)? = nil,
                refreshInterval: Duration = .seconds(60), makeDownloadActivity: DownloadActivityFactory? = nil) {
        self.rootURL = rootURL
        store = InstalledVocabularyPackStore(rootURL: rootURL)
        self.transport = transport
        self.makeDownloadActivity = makeDownloadActivity
        self.refreshInterval = refreshInterval
        let cache = rootURL.appendingPathComponent(".cloud-catalog.json")
        if let size = try? cache.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 8_000_000,
           let data = try? Data(contentsOf: cache), let saved = try? JSONDecoder().decode(Cache.self, from: data) {
            accountID = saved.accountID
            catalog = saved.packs.filter { (try? $0.validate()) != nil }
            deletedPackIDs = saved.deletedPackIDs ?? []
        }
    }

    public func setEnabled(_ enabled: Bool) {
        let enabled = enabled && isAvailable
        guard enabled != isEnabled else { return }
        generation += 1
        isEnabled = enabled
        automaticTask?.cancel(); automaticTask = nil
        uploadTask?.cancel(); uploadTask = nil
        for task in downloads.values { task.cancel() }
        downloads = [:]; transfers = [:]; isRefreshing = false
        guard enabled else { return }
        automaticTask = Task { [weak self] in
            guard let self else { return }
            await self.refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: self.refreshInterval) } catch { return }
                await self.refresh()
            }
        }
    }

    public func reloadLocal() async {
        do {
            let packs = try await store.installedPacks()
            var keys: [String: String] = [:]
            var sizes: [String: Int64] = [:]
            for pack in packs {
                // Reading a small manifest avoids rehashing large, already installed dictionaries.
                // A pack whose entry is too large to publish still maps to its catalog version.
                do {
                    let descriptor = try await transfer.describe(at: pack.packageURL, checkingEntrySize: false)
                    keys[pack.id] = descriptor.id; sizes[pack.id] = descriptor.byteCount
                }
                catch { errors[pack.id] = UserFacingErrorMessages.message(from: error) }
            }
            localPacks = packs; localKeys = keys; localSizes = sizes
        } catch { catalogError = UserFacingErrorMessages.message(from: error) }
    }

    public func refresh() async {
        guard isEnabled, !isRefreshing, let transport else { return }
        let epoch = generation
        isRefreshing = true
        defer { if epoch == generation { isRefreshing = false } }
        do {
            let account = try await transport.accountIdentifier()
            try check(epoch)
            if account != accountID {
                if accountID != nil {
                    setEnabled(false)
                    catalog = []; deletedPackIDs = []; accountID = account
                    try saveCache()
                    setEnabled(true)
                    return
                }
                catalog = []; deletedPackIDs = []; accountID = account
                try saveCache()
            }
            let deletionsBefore = completedDeletions.count
            let incoming = try await transport.catalog()
            try check(epoch)
            for pack in incoming.packs { try pack.validate() }
            guard Set(incoming.packs.map(\.id)).count == incoming.packs.count else {
                throw VocabularyPackError.invalidPackage("The dictionary catalog contains duplicate versions.")
            }
            // A deletion that finished while the catalog was read wins over what it listed.
            let deletedDuringFetch = Set(completedDeletions.dropFirst(deletionsBefore))
            catalog = sorted(incoming.packs.filter { !deletedDuringFetch.contains($0.id) }); catalogError = nil
            unreadableCatalogIDs = Set(incoming.unreadableEntries.keys)
            deletedPackIDs = incoming.deletedPackIDs.union(cloudDeletions).union(deletedDuringFetch)
            try saveCache()
            await reloadLocal()
            try check(epoch)
            startUploads(epoch: epoch)
        } catch {
            if epoch == generation, !(error is CancellationError) { catalogError = UserFacingErrorMessages.message(from: error) }
        }
    }

    public func localPacksChanged() async {
        await reloadLocal()
        await refresh()
    }

    /// Installs a validated copy of a local package. `replacingExisting` replaces an installed
    /// pack with the same ID, as a catalog update does. Either way the pack then uploads to
    /// iCloud like an import, when sync is on.
    public func installLocal(from url: URL, replacingExisting: Bool = false) async throws -> InstalledVocabularyPack {
        let installed = try await store.install(from: url, replacingExisting: replacingExisting)
        await reloadLocal()
        if let key = localKeys[installed.id] { markExplicitUpload(key, true) }
        Task { [weak self] in await self?.refresh() }
        return installed
    }

    public func isDownloaded(_ pack: CloudVocabularyPack) -> Bool { localKeys[pack.manifest.id] == pack.id }

    public func download(_ pack: CloudVocabularyPack) {
        guard isEnabled, let transport, catalog.contains(pack), downloads[pack.id] == nil, !isDownloaded(pack),
              !cloudDeletions.contains(pack.id), !isTransferring(packID: pack.manifest.id) else { return }
        do { try pack.validate() }
        catch { errors[pack.id] = UserFacingErrorMessages.message(from: error); return }
        let epoch = generation
        errors[pack.id] = nil
        transfers[pack.id] = .init(isUploading: false, completedBytes: 0, totalBytes: pack.byteCount)
        downloads[pack.id] = Task { [weak self] in
            guard let self else { return }
            var finished = false
            let activity = self.makeDownloadActivity?(.init(title: pack.manifest.title, byteCount: pack.byteCount)) { [weak self] in
                guard let self, epoch == self.generation, let task = self.downloads[pack.id], !task.isCancelled else { return }
                self.errors[pack.id] = "Download paused. Tap Download again to resume."
                task.cancel()
            }
            defer {
                if !finished { activity?.finish(success: false) }
                if epoch == self.generation { self.transfers[pack.id] = nil; self.downloads[pack.id] = nil }
            }
            do {
                try self.check(epoch)
                activity?.begin()
                try self.check(epoch)
                try pack.validate()
                let account = try await transport.accountIdentifier()
                try self.check(epoch)
                guard account == self.accountID else {
                    await self.refresh()
                    throw VocabularyPackError.ioFailure("The iCloud account changed. Refresh the dictionary list and try again.")
                }
                let staging = try await self.transfer.download(pack, into: self.rootURL, transport: transport,
                    progress: self.progress(for: pack.id, uploading: false, epoch: epoch, activity: activity))
                try self.check(epoch)
                _ = try await self.store.install(from: staging, replacingExisting: true)
                try? FileManager.default.removeItem(at: staging)
                if epoch == self.generation { self.errors[pack.id] = nil }
                finished = true
                activity?.finish(success: true)
                await self.reloadLocal()
            } catch {
                if epoch == self.generation, !Task.isCancelled, !(error is CancellationError) {
                    self.errors[pack.id] = UserFacingErrorMessages.message(from: error)
                }
            }
        }
    }

    public func cancelDownload(id: String) { downloads[id]?.cancel() }

    public func isTransferring(packID: String) -> Bool {
        if catalogDownloadPackIDs.contains(packID) { return true }
        if let key = localKeys[packID], transfers[key] != nil { return true }
        return catalog.contains { $0.manifest.id == packID && transfers[$0.id] != nil }
    }

    public func removeDownload(packID: String) async {
        guard !catalogDownloadPackIDs.contains(packID) else { return }
        if let key = localKeys[packID], transfers[key] != nil { return }
        guard !transfers.keys.contains(where: { key in catalog.first { $0.id == key }?.manifest.id == packID }) else { return }
        do { try await store.remove(id: packID); await reloadLocal() }
        catch { errors[packID] = UserFacingErrorMessages.message(from: error) }
    }

    /// Whether the offline copy of a pack no longer has an uploaded version in iCloud.
    public func isDeletedFromCloud(packID: String) -> Bool {
        guard let key = localKeys[packID] else { return false }
        return deletedPackIDs.contains(key) && !catalog.contains { $0.id == key }
    }

    /// Deletes one uploaded version from iCloud for every device. When this device holds that same
    /// version, its offline copy is removed first so the automatic upload cannot restore it.
    public func deleteFromCloud(id: String) async {
        guard isEnabled, let transport, let pack = catalog.first(where: { $0.id == id }),
              !cloudDeletions.contains(id), downloads[id] == nil, transfers[id] == nil,
              !isTransferring(packID: pack.manifest.id) else { return }
        let epoch = generation
        errors[id] = nil
        cloudDeletions.insert(id); deletedPackIDs.insert(id); markExplicitUpload(id, false)
        defer { cloudDeletions.remove(id) }
        do {
            let account = try await transport.accountIdentifier()
            try check(epoch)
            guard account == accountID else {
                throw VocabularyPackError.ioFailure("The iCloud account changed. Refresh the dictionary list and try again.")
            }
            if localKeys[pack.manifest.id] == id {
                try await store.remove(id: pack.manifest.id)
                await reloadLocal()
                try check(epoch)
            }
            try await transport.deletePack(pack)
            completedDeletions.append(id)
            try check(epoch)
            catalog.removeAll { $0.id == id }
            try saveCache()
        } catch {
            // The entry stays listed after a failure, so the deletion can be retried.
            if epoch == generation, !(error is CancellationError) {
                if catalog.contains(where: { $0.id == id }) { deletedPackIDs.remove(id) }
                errors[id] = UserFacingErrorMessages.message(from: error)
            }
        }
    }

    private func startUploads(epoch: Int) {
        guard uploadTask == nil, let transport else { return }
        uploadTask = Task { [weak self] in
            guard let self else { return }
            defer { if epoch == self.generation { self.uploadTask = nil } }
            var attempted = Set<String>()
            let explicitKeys = self.explicitUploadKeys()
            while !Task.isCancelled, epoch == self.generation,
                  let local = self.localPacks.first(where: { pack in
                      guard let key = self.localKeys[pack.id] else { return false }
                      return !attempted.contains(key) && !self.catalog.contains { $0.id == key }
                          && !self.unreadableCatalogIDs.contains(key)
                          && (!self.deletedPackIDs.contains(key) || explicitKeys.contains(key))
                  }), let key = self.localKeys[local.id] {
                attempted.insert(key)
                self.errors[local.id] = nil
                do {
                    let pack = try await self.transfer.describe(at: local.packageURL)
                    try self.check(epoch)
                    self.transfers[key] = .init(isUploading: true, completedBytes: 0, totalBytes: pack.byteCount)
                    // Only an import on this device shares a deleted version again.
                    let explicit = explicitKeys.contains(pack.id)
                    try await self.transfer.upload(pack, from: local.packageURL, transport: transport, explicit: explicit,
                        progress: self.progress(for: key, uploading: true, epoch: epoch))
                    try self.check(epoch)
                    self.catalog = self.sorted(self.catalog.filter { $0.id != pack.id } + [pack])
                    self.deletedPackIDs.remove(pack.id); self.markExplicitUpload(pack.id, false)
                    try self.saveCache()
                } catch VocabularyPackCloudError.deletedFromCloud {
                    // Another device deleted this version meanwhile; keep the offline copy unshared.
                    if epoch == self.generation { self.deletedPackIDs.insert(key); try? self.saveCache() }
                } catch {
                    if epoch == self.generation, !(error is CancellationError) { self.errors[local.id] = UserFacingErrorMessages.message(from: error) }
                }
                if epoch == self.generation { self.transfers[key] = nil }
            }
        }
    }

    private func progress(for id: String, uploading: Bool, epoch: Int,
                          activity: (any VocabularyPackDownloadActivity)? = nil) -> @Sendable (Int64, Int64) -> Void {
        { [weak self] completed, total in
            Task { @MainActor in
                guard let self, self.generation == epoch, self.transfers[id] != nil else { return }
                self.transfers[id] = .init(isUploading: uploading, completedBytes: completed, totalBytes: total)
                activity?.update(completedBytes: completed, totalBytes: total)
            }
        }
    }

    private func check(_ epoch: Int) throws {
        guard epoch == generation, isEnabled, !Task.isCancelled else { throw CancellationError() }
    }
    private func sorted(_ packs: [CloudVocabularyPack]) -> [CloudVocabularyPack] {
        packs.sorted { $0.manifest.title == $1.manifest.title ? $0.id < $1.id : $0.manifest.title.localizedStandardCompare($1.manifest.title) == .orderedAscending }
    }
    private struct Cache: Codable {
        let accountID: String?; let packs: [CloudVocabularyPack]
        // Optional so catalogs cached by earlier versions still load.
        var deletedPackIDs: Set<String>?
    }
    /// Versions imported explicitly, which may upload again after an earlier iCloud deletion. A
    /// separate file, changed one key at a time, keeps the marks of every model that shares this
    /// library folder (word capture imports through its own) and survives relaunch.
    private var explicitUploadsURL: URL { rootURL.appendingPathComponent(".explicit-uploads.json") }

    private func explicitUploadKeys() -> Set<String> {
        guard let size = try? explicitUploadsURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_000_000,
              let data = try? Data(contentsOf: explicitUploadsURL),
              let keys = try? JSONDecoder().decode(Set<String>.self, from: data) else { return [] }
        return keys
    }

    private func markExplicitUpload(_ key: String, _ marked: Bool) {
        var keys = explicitUploadKeys()
        guard keys.contains(key) != marked else { return }
        if marked { keys.insert(key) } else { keys.remove(key) }
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? JSONEncoder().encode(keys).write(to: explicitUploadsURL, options: .atomic)
    }

    private func saveCache() throws {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(Cache(accountID: accountID, packs: catalog, deletedPackIDs: deletedPackIDs)).write(to: rootURL.appendingPathComponent(".cloud-catalog.json"), options: .atomic)
    }
}
