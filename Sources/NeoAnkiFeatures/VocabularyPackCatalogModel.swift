import Foundation
import NeoAnkiApplication
import NeoAnkiVocabularyKit
import Observation

/// Ready-made packs from the public catalog, shared by the Mac and iOS Vocabulary Packs screens.
///
/// Nothing contacts the network until `load()`, which the Download Packs screen calls when it
/// opens. A download streams and verifies every file, then installs through the same
/// `VocabularyPackSyncModel.installLocal` as an import: full validation, replacement of an
/// older build with the same ID, and the automatic private iCloud upload when sync is on.
@MainActor @Observable
public final class VocabularyPackCatalogModel {
    public private(set) var catalog: VocabularyPackCatalog?
    public private(set) var isLoading = false
    public private(set) var loadError: String?
    /// Running downloads by pack ID. `completedBytes == totalBytes` means verifying and installing.
    public private(set) var transfers: [String: VocabularyPackTransferProgress] = [:]
    /// The last failure of each pack's download, by pack ID.
    public private(set) var errors: [String: String] = [:]
    public var packs: [VocabularyPackCatalogEntry] { catalog?.packs ?? [] }
    public var isAvailable: Bool { client != nil }

    public let sync: VocabularyPackSyncModel
    private let rootURL: URL
    private let client: VocabularyPackCatalogClient?
    private let makeDownloadActivity: VocabularyPackSyncModel.DownloadActivityFactory?
    private var downloads: [String: Task<Void, Never>] = [:]

    public init(rootURL: URL, sync: VocabularyPackSyncModel, client: VocabularyPackCatalogClient?,
                makeDownloadActivity: VocabularyPackSyncModel.DownloadActivityFactory? = nil) {
        self.rootURL = rootURL
        self.sync = sync
        self.client = client
        self.makeDownloadActivity = makeDownloadActivity
    }

    /// Fetches the catalog. A failure keeps the last catalog listed.
    public func load() async {
        guard let client, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        if downloads.isEmpty { VocabularyPackCatalogStaging.removeAbandoned(in: rootURL, keeping: []) }
        do {
            let fetched = try await client.fetchCatalog()
            catalog = fetched
            loadError = nil
        } catch is CancellationError {
        } catch {
            loadError = UserFacingErrorMessages.message(from: error)
        }
        await sync.reloadLocal()
    }

    public func state(of entry: VocabularyPackCatalogEntry) -> VocabularyPackCatalogState {
        entry.state(installed: sync.localPacks)
    }

    public func isDownloading(id: String) -> Bool { downloads[id] != nil }

    /// Whether `entry` can start downloading now: not installed in this build, and no download,
    /// iCloud transfer, or removal of the same pack is running.
    public func canDownload(_ entry: VocabularyPackCatalogEntry) -> Bool {
        client != nil && downloads[entry.id] == nil && !sync.isTransferring(packID: entry.id) && state(of: entry) != .installed
    }

    /// Starts downloading `entry`; the returned task finishes when it is installed, failed, or cancelled.
    @discardableResult
    public func download(_ entry: VocabularyPackCatalogEntry) -> Task<Void, Never>? {
        guard let client, canDownload(entry), packs.contains(entry) else { return nil }
        let id = entry.id
        errors[id] = nil
        transfers[id] = .init(isUploading: false, completedBytes: 0, totalBytes: entry.downloadSize)
        sync.catalogDownloadPackIDs.insert(id)
        let rootURL = rootURL
        let task = Task { [weak self] in
            guard let self else { return }
            var finished = false
            let activity = self.makeDownloadActivity?(.init(title: entry.title, byteCount: entry.downloadSize)) { [weak self] in
                guard let self, let task = self.downloads[id], !task.isCancelled else { return }
                self.errors[id] = "The download stopped while NeoAnki2 was in the background. Download it again to restart."
                task.cancel()
            }
            defer {
                if !finished { activity?.finish(success: false) }
                self.transfers[id] = nil
                self.downloads[id] = nil
                self.sync.catalogDownloadPackIDs.remove(id)
            }
            do {
                activity?.begin()
                let progress = self.progressHandler(id: id, activity: activity)
                let staging = try await client.download(entry, into: rootURL, progress: progress)
                defer { staging.remove() }
                try Task.checkCancellation()
                _ = try await self.sync.installLocal(from: staging.packageURL, replacingExisting: true)
                finished = true
                activity?.finish(success: true)
            } catch {
                if !Task.isCancelled, !(error is CancellationError) {
                    self.errors[id] = UserFacingErrorMessages.message(from: error)
                }
            }
        }
        downloads[id] = task
        return task
    }

    public func cancelDownload(id: String) { downloads[id]?.cancel() }

    private func progressHandler(id: String, activity: (any VocabularyPackDownloadActivity)?) -> @Sendable (Int64, Int64) -> Void {
        { [weak self] completed, total in
            Task { @MainActor in
                guard let self, self.transfers[id] != nil else { return }
                self.transfers[id] = .init(isUploading: false, completedBytes: completed, totalBytes: total)
                activity?.update(completedBytes: completed, totalBytes: total)
            }
        }
    }
}
