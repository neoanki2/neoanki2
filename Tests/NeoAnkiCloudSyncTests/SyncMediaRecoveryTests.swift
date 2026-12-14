import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
@testable import NeoAnkiCloudSync
import NeoAnkiCore
import Testing

/// A server that owns attachment bytes. Metadata lookups never include the
/// file; a separate asset fetch does, as with production CloudKit reads.
private actor MediaRecoveryCloud: IncrementalLibraryTransport {
    private let metadata: SyncMetadataStore
    private let directory: URL
    private var records: [String: SyncRecordEnvelope] = [:]
    private var blobs: [String: URL] = [:]
    private(set) var assetFetches = 0
    private var holdsAssetFetch = false
    private var heldFetch: CheckedContinuation<Void, Never>?
    private var fetchObserver: CheckedContinuation<Void, Never>?

    func holdNextAssetFetch() { holdsAssetFetch = true }
    func waitUntilAssetFetchIsHeld() async {
        guard heldFetch == nil else { return }
        await withCheckedContinuation { fetchObserver = $0 }
    }
    func releaseAssetFetch() {
        heldFetch?.resume()
        heldFetch = nil
    }

    init(metadata: SyncMetadataStore, directory: URL) {
        self.metadata = metadata
        self.directory = directory
    }

    func seed(_ seeded: [SyncRecordEnvelope]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for record in seeded { try store(record) }
    }

    private func store(_ record: SyncRecordEnvelope) throws {
        if let file = record.stagedFileURL {
            let blob = directory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.copyItem(at: file, to: blob)
            blobs[record.syncKey] = blob
        }
        records[record.syncKey] = Self.withoutFile(record)
    }

    private static func withoutFile(_ record: SyncRecordEnvelope) -> SyncRecordEnvelope {
        SyncRecordEnvelope(id: record.id, resourceKind: record.resourceKind, revision: record.revision,
                           deviceID: record.deviceID, order: record.order, isTombstone: record.isTombstone,
                           payload: record.payload, asset: record.asset)
    }

    func start() async throws {}
    func stop() async {}
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] { [] }
    func fetchLibraryChanges(didStagePage: @escaping @Sendable () async throws -> Void) async throws {}

    func enqueue(_ sent: [SyncRecordEnvelope]) async throws {
        for record in sent { try store(record) }
        try await metadata.acknowledge(sent)
    }

    func enqueueMedia(_ record: SyncRecordEnvelope) async throws {
        try store(record)
        try await metadata.acknowledge([record])
    }

    func confirmLibraryChanges(_ lookups: [SyncRecordEnvelope]) async throws -> [SyncRecordEnvelope] {
        lookups.map { lookup in
            records[lookup.syncKey] ?? SyncRecordEnvelope(id: lookup.id, resourceKind: lookup.resourceKind,
                revision: 0, deviceID: "cloud", order: 0, isTombstone: true, payload: Data())
        }
    }

    func fetchMediaAsset(_ record: SyncRecordEnvelope) async throws -> SyncRecordEnvelope? {
        assetFetches += 1
        if holdsAssetFetch {
            holdsAssetFetch = false
            await withCheckedContinuation { continuation in
                heldFetch = continuation
                fetchObserver?.resume()
                fetchObserver = nil
            }
        }
        guard let server = records[record.syncKey], let blob = blobs[record.syncKey],
              server.isSameVersion(as: record) else { return nil }
        let lease = directory.appendingPathComponent("lease-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: blob, to: lease)
        return SyncRecordEnvelope(id: server.id, resourceKind: server.resourceKind, revision: server.revision,
                                  deviceID: server.deviceID, order: server.order, isTombstone: false,
                                  payload: server.payload, asset: server.asset, stagedFileURL: lease)
    }
}

struct SyncMediaRecoveryTests {
    private let png = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!

    @Test func requestingALostAttachmentDownloadsItAgainWithoutTouchingItems() async throws {
        let root = TestTemporaryDirectory.url.appendingPathComponent("media-recovery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceDirectory = root.appendingPathComponent("source"), destinationDirectory = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let source = try SQLiteLibraryRepository(databaseURL: sourceDirectory.appendingPathComponent("library.sqlite"))
        try await source.bootstrap()
        let destination = try SQLiteLibraryRepository(databaseURL: destinationDirectory.appendingPathComponent("library.sqlite"))
        try await destination.bootstrap()

        let type = try ItemTypeStudioDraft.newImageOcclusion().candidateItemType()
        _ = try await source.createItemType(type)
        let image = try await source.reserveMedia(data: png, kind: .image, altText: "Diagram",
                                                  reservationID: UUID(), asOf: .now).reference
        var content = ImageOcclusionContent(image: image)
        content.addMask(rect: .init(x: 0.1, y: 0.1, width: 0.3, height: 0.2))
        let item = Item(itemTypeID: type.id, fields: [.init(fieldID: type.fields[0].id, value: .imageOcclusion(content))])
        _ = try await source.createItem(item, asOf: .now)
        let records = try await SQLiteLibrarySyncAdapter(repository: source)
            .encode(changes: source.changes(after: 0, limit: 1_000), deviceID: "source")
        #expect(records.contains { $0.resourceKind == "media" && $0.id == image.assetHash })

        let metadata = SyncMetadataStore(directory: destinationDirectory.appendingPathComponent("sync"))
        try await metadata.save(SyncMetadata(outboundCursor: try await destination.currentChangeCursor(),
                                             didCreateInitialBackup: true, didCompleteInitialMerge: true))
        let cloud = MediaRecoveryCloud(metadata: metadata, directory: root.appendingPathComponent("server"))
        try await cloud.seed(records)
        try await metadata.receive(records)
        let service = OfflineFirstSyncService(repository: destination,
            adapter: SQLiteLibrarySyncAdapter(repository: destination), transport: cloud, metadataStore: metadata,
            backupURL: { destinationDirectory.appendingPathComponent("backup.sqlite") })
        #expect(await service.mediaAvailability(hashes: [image.assetHash]) == [image.assetHash: .syncUnavailable])
        await service.start()
        await service.synchronizeAndWait()
        #expect(await service.mediaProgress() == .none)
        #expect(try await destination.item(id: item.id) != nil)

        // Simulate a file lost from this device's media store.
        let store = try #require(await destination.mediaStore())
        try FileManager.default.removeItem(at: try await store.resolve(image))
        #expect(await service.mediaAvailability(hashes: [image.assetHash]) == [image.assetHash: .notQueued])

        let unknown = String(repeating: "0", count: 64)
        await cloud.holdNextAssetFetch()
        let report = await service.requestMedia(hashes: [image.assetHash, unknown])
        #expect(report.queued == [image.assetHash])
        #expect(report.notInCloud == [unknown])
        #expect(report.failureMessage == nil)
        // The download is in flight: status reports it as pending.
        await cloud.waitUntilAssetFetchIsHeld()
        #expect(await service.mediaProgress() == SyncMediaProgress(pendingDownloads: 1))
        #expect(await service.mediaAvailability(hashes: [image.assetHash]) == [image.assetHash: .pendingDownload])
        await cloud.releaseAssetFetch()
        await service.synchronizeAndWait()

        let restored = try await store.resolve(image)
        #expect(try Data(contentsOf: restored) == png)
        #expect(try await destination.item(id: item.id)?.item == item)
        #expect(await service.mediaProgress() == .none)
        #expect(await service.issues().isEmpty)
        #expect(await cloud.assetFetches >= 1)
        await service.stop()
    }

    @Test func requestsWithoutRunningSyncReportThatSyncIsUnavailable() async {
        let report = await DisabledSyncService().requestMedia(hashes: ["a"])
        #expect(report.unavailable == ["a"])
        #expect(report.availability(for: "a") == .syncUnavailable)
    }
}
