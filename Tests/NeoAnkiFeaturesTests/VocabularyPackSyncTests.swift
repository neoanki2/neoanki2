import Foundation
import NeoAnkiTestSupport
import Observation
import Testing
@testable import NeoAnkiFeatures
import NeoAnkiVocabularyKit

private actor MemoryPackCloud: VocabularyPackCloudTransport {
    var packs: [String: CloudVocabularyPack] = [:]
    var chunks: [String: Data] = [:]
    var reads: [String: Int] = [:]
    var failedDownload: String?
    var failedUpload: String?
    var account = "account-one"
    var pauseCatalog = false
    var catalogRequests = 0
    var gate: CheckedContinuation<Void, Never>?
    private var catalogObservers: [CheckedContinuation<Void, Never>] = []
    private var publicationObservers: [CheckedContinuation<Void, Never>] = []
    private var pausedDownload: String?
    private var downloadGate: CheckedContinuation<Void, Never>?
    private var downloadObservers: [CheckedContinuation<Void, Never>] = []
    func accountIdentifier() -> String { account }
    var deletedPackIDs: Set<String> = []
    var deletedChunks: [String] = []
    var failedChunkDeletion: String?
    func catalog() async -> VocabularyPackCloudCatalog {
        catalogRequests += 1
        let observers = catalogObservers; catalogObservers = []
        for observer in observers { observer.resume() }
        // Like a real fetch, the result reflects the cloud when the request was answered.
        let result = VocabularyPackCloudCatalog(packs: Array(packs.values), deletedPackIDs: deletedPackIDs, unreadableEntries: unreadable)
        if pauseCatalog { await withCheckedContinuation { gate = $0 } }
        return result
    }
    var unreadable: [String: String] = [:]
    func setUnreadable(_ id: String) { unreadable[id] = "A newer format." }
    // Mirrors the CloudKit rules: an automatic upload never publishes over a tombstone.
    func publish(_ pack: CloudVocabularyPack, clearingDeletion: Bool) throws {
        try pack.validate()
        if !clearingDeletion, deletedPackIDs.contains(pack.id) { throw VocabularyPackCloudError.deletedFromCloud }
        publications.append((pack.id, clearingDeletion))
        deletedPackIDs.remove(pack.id); packs[pack.id] = pack
        let observers = publicationObservers; publicationObservers = []
        for observer in observers { observer.resume() }
    }
    var publications: [(id: String, clearingDeletion: Bool)] = []
    var missingChunkChecks = 0
    /// Runs once, when an upload asks which chunks are missing, as a deletion elsewhere would.
    var beforeMissingCheck: (@Sendable (isolated MemoryPackCloud) -> Void)?
    func missingChunks(_ ids: [String]) -> [String] {
        missingChunkChecks += 1
        if let hook = beforeMissingCheck { beforeMissingCheck = nil; hook(self) }
        return ids.filter { chunks[$0] == nil }
    }
    /// Runs once, after the next chunk upload, so a test can act while an upload is under way.
    var afterChunkUpload: (@Sendable (isolated MemoryPackCloud) -> Void)?
    func onNextChunkUpload(_ hook: @escaping @Sendable (isolated MemoryPackCloud) -> Void) { afterChunkUpload = hook }
    func onMissingCheck(_ hook: @escaping @Sendable (isolated MemoryPackCloud) -> Void) { beforeMissingCheck = hook }
    func removeChunk(_ id: String) { chunks[id] = nil }
    func recordDeletion(_ pack: CloudVocabularyPack) { try? removePack(pack) }
    func waitForCatalogRequests(_ count: Int) async {
        while catalogRequests < count {
            await withCheckedContinuation { catalogObservers.append($0) }
        }
    }
    func waitForPublishedPacks(_ count: Int) async {
        while packs.count < count {
            await withCheckedContinuation { publicationObservers.append($0) }
        }
    }
    func uploadChunk(id: String, data: Data) throws {
        if id == failedUpload { throw TestCloudError.offline }
        if let prior = chunks[id] { #expect(prior == data) }
        chunks[id] = data
        if let hook = afterChunkUpload { afterChunkUpload = nil; hook(self) }
    }
    func downloadChunk(id: String, maximumBytes: Int) async throws -> Data {
        if id == failedDownload { throw TestCloudError.offline }
        reads[id, default: 0] += 1
        if id == pausedDownload {
            await withCheckedContinuation { gate in
                downloadGate = gate
                for observer in downloadObservers { observer.resume() }
                downloadObservers = []
            }
        }
        let data = try #require(chunks[id])
        #expect(data.count <= maximumBytes)
        return data
    }
    // Mirrors the CloudKit order: chunks, then the tombstone, then the catalog entry.
    func deletePack(_ pack: CloudVocabularyPack) async throws {
        if pauseDeletion {
            await withCheckedContinuation { gate in
                deletionGate = gate
                for observer in deletionObservers { observer.resume() }
                deletionObservers = []
            }
        }
        try removePack(pack)
    }
    private var pauseDeletion = false
    private var deletionGate: CheckedContinuation<Void, Never>?
    private var deletionObservers: [CheckedContinuation<Void, Never>] = []
    func setPauseDeletion() { pauseDeletion = true }
    func waitForPausedDeletion() async {
        if deletionGate == nil { await withCheckedContinuation { deletionObservers.append($0) } }
    }
    func releaseDeletion() { pauseDeletion = false; deletionGate?.resume(); deletionGate = nil }
    private func removePack(_ pack: CloudVocabularyPack) throws {
        for id in pack.chunkIDs {
            if id == failedChunkDeletion { throw TestCloudError.offline }
            if chunks.removeValue(forKey: id) != nil { deletedChunks.append(id) }
        }
        deletedPackIDs.insert(pack.id)
        packs[pack.id] = nil
    }
    func failChunkDeletion(_ id: String?) { failedChunkDeletion = id }
    func pauseDownload(_ id: String) { pausedDownload = id }
    func waitForPausedDownload() async {
        if downloadGate == nil { await withCheckedContinuation { downloadObservers.append($0) } }
    }
    func releaseDownload() {
        pausedDownload = nil
        downloadGate?.resume()
        downloadGate = nil
    }
    func failDownload(_ id: String?) { failedDownload = id }
    func failUpload(_ id: String?) { failedUpload = id }
    func setPauseCatalog(_ value: Bool) { pauseCatalog = value }
    func releaseCatalog() { pauseCatalog = false; gate?.resume(); gate = nil }
    func changeAccount() { account = "account-two"; packs = [:]; chunks = [:] }
}
private enum TestCloudError: Error { case offline }

@MainActor private final class DownloadActivityProbe: VocabularyPackDownloadActivity {
    let expire: @MainActor () -> Void
    private(set) var progress: Int64 = 0
    private(set) var finishedSuccessfully: Bool?

    init(expire: @escaping @MainActor () -> Void) { self.expire = expire }
    func begin() {}
    func update(completedBytes: Int64, totalBytes: Int64) { progress = completedBytes }
    func finish(success: Bool) { finishedSuccessfully = success }
}

private func fixturePack(at root: URL, large: Bool = false, definition: String = "Одиниця мови.") throws -> URL {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let jsonl = root.appendingPathComponent("entries.jsonl")
    let media = root.appendingPathComponent("source-media")
    try FileManager.default.createDirectory(at: media.appendingPathComponent("speaker"), withIntermediateDirectories: true)
    try Data([1, 2, 3]).write(to: media.appendingPathComponent("speaker/word.ogg"))
    var lines = Data()
    for index in 0..<(large ? 500 : 1) {
        let entry = LexicalEntry(id: "word-\(index)", language: "uk", canonicalForm: .init(text: .init("слово\(index)")),
            pronunciations: [.init(scheme: "stress", representations: [.text(.init("сло\u{301}во\(index)")), .audio(.init(path: "speaker/word.ogg"))])],
            senses: [.init(id: "sense", definitions: [.init(text: .init(large ? String(repeating: "meaning ", count: 3_000) : definition))])])
        lines += try JSONEncoder().encode(entry); lines.append(0x0A)
    }
    try lines.write(to: jsonl)
    let url = root.appendingPathComponent("Fixture.neovocab")
    _ = try VocabularyPackCompiler.compile(jsonlURL: jsonl, to: url,
        descriptor: .init(id: "fixture.uk", title: "My dictionary", languages: ["uk"], capabilities: [.lexicon, .pronunciation]),
        // The large pack spans several transfer chunks; format 1 keeps its repetitive text uncompressed.
        options: .init(mediaDirectoryURL: media, formatVersion: large ? 1 : VocabularyPackManifest.currentFormatVersion))
    return url
}

private func workspace() throws -> URL {
    let root = TestTemporaryDirectory.url.appendingPathComponent("pack-sync-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

@MainActor private func waitForPackState(_ condition: () -> Bool) async {
    // The model and both condition reads run on MainActor, so no mutation can
    // fall between the initial check and registering the observation. onChange
    // fires before mutation; the resumed task rechecks after the setter returns.
    while !condition() {
        await withCheckedContinuation { continuation in
            withObservationTracking { _ = condition() } onChange: { continuation.resume() }
        }
    }
}

@Test @MainActor func packCatalogSyncsAutomaticallyButBytesDownloadOnlyOnDemand() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"))
    let cloud = MemoryPackCloud()
    let first = VocabularyPackSyncModel(rootURL: root.appendingPathComponent("first"), transport: cloud)
    let secondRoot = root.appendingPathComponent("second", isDirectory: true)
    let second = VocabularyPackSyncModel(rootURL: secondRoot, transport: cloud)
    defer { first.setEnabled(false); second.setEnabled(false) }
    _ = try await first.installLocal(from: source)
    #expect(await cloud.packs.isEmpty)
    first.setEnabled(true)
    await cloud.waitForPublishedPacks(1)
    second.setEnabled(true)
    await waitForPackState { second.catalog.count == 1 && !second.isRefreshing }
    #expect(second.localPacks.isEmpty)
    #expect(await cloud.reads.isEmpty)
    let descriptor = try #require(second.catalog.first)
    second.download(descriptor)
    await waitForPackState { second.localPacks.count == 1 && second.transfers.isEmpty }
    #expect(second.errors.isEmpty)
    let installed = try #require(second.localPacks.first)
    let opened = try await VocabularyPack.open(at: installed.packageURL)
    let result = try #require(try await opened.search(query: "слово0", mode: .exact).first)
    #expect(DictionaryEntryText.render(result).contains("сло\u{301}во0"))
    #expect(try Data(contentsOf: await opened.mediaURL(for: .init(path: "speaker/word.ogg"))) == Data([1, 2, 3]))
    let readCount = await cloud.reads.values.reduce(0, +)
    await second.removeDownload(packID: installed.id)
    #expect(second.localPacks.isEmpty)
    #expect(second.catalog.count == 1)
    #expect(await cloud.packs.count == 1)
    second.setEnabled(false)
    let restarted = VocabularyPackSyncModel(rootURL: secondRoot, transport: cloud)
    #expect(restarted.catalog == second.catalog)
    #expect(!restarted.isEnabled)
    await restarted.refresh()
    #expect(await cloud.reads.values.reduce(0, +) == readCount)
}

@Test func interruptedPackTransfersResumeWithoutPublishingPartialPacks() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"), large: true)
    let transfer = VocabularyPackCloudTransfer()
    let pack = try await transfer.describe(at: source)
    #expect(pack.files[1].byteCount > Int64(CloudVocabularyPack.chunkBytes))
    let cloud = MemoryPackCloud()
    let interruption = pack.chunkID(file: 1, chunk: 1)
    await cloud.failUpload(interruption)
    await #expect(throws: TestCloudError.offline) {
        try await transfer.upload(pack, from: source, transport: cloud) { _, _ in }
    }
    #expect(await cloud.packs.isEmpty)
    await cloud.failUpload(nil)
    try await transfer.upload(pack, from: source, transport: cloud) { _, _ in }
    #expect(await cloud.packs.count == 1)
    await cloud.failDownload(interruption)
    let downloads = root.appendingPathComponent("downloads")
    await #expect(throws: TestCloudError.offline) {
        _ = try await transfer.download(pack, into: downloads, transport: cloud) { _, _ in }
    }
    #expect(try await InstalledVocabularyPackStore(rootURL: downloads).installedPacks().isEmpty)
    await cloud.failDownload(nil)
    let completed = try await transfer.download(pack, into: downloads, transport: cloud) { _, _ in }
    #expect(await cloud.reads[pack.chunkID(file: 1, chunk: 0)] == 1)
    #expect(try await VocabularyPack.open(at: completed).manifest.id == pack.manifest.id)
}

@Test @MainActor func expiredDownloadActivityRetainsCompleteChunksForAnExplicitResume() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"), large: true)
    let cloud = MemoryPackCloud()
    let transfer = VocabularyPackCloudTransfer()
    let pack = try await transfer.describe(at: source)
    try #require(pack.files[1].byteCount > Int64(CloudVocabularyPack.chunkBytes))
    try await transfer.upload(pack, from: source, transport: cloud) { _, _ in }
    let interruptedChunk = pack.chunkID(file: 1, chunk: 1)
    await cloud.pauseDownload(interruptedChunk)
    defer { Task { await cloud.releaseDownload() } }

    var activities: [DownloadActivityProbe] = []
    let installedRoot = root.appendingPathComponent("installed")
    let model = VocabularyPackSyncModel(rootURL: installedRoot, transport: cloud) { _, expire in
        let activity = DownloadActivityProbe(expire: expire)
        activities.append(activity)
        return activity
    }
    model.setEnabled(true)
    defer { model.setEnabled(false) }
    await waitForPackState { model.catalog.contains(pack) && !model.isRefreshing }
    model.download(pack)
    await cloud.waitForPausedDownload()
    let initialProgress = pack.files[0].byteCount + Int64(CloudVocabularyPack.chunkBytes)
    await waitForPackState { model.transfers[pack.id]?.completedBytes == initialProgress }
    let first = try #require(activities.first)
    #expect(first.progress == initialProgress)
    first.expire()
    await cloud.releaseDownload()
    await waitForPackState { model.transfers.isEmpty }
    #expect(first.finishedSuccessfully == false)
    #expect(model.errors[pack.id]?.contains("Download paused") == true)
    #expect(model.localPacks.isEmpty)
    await model.refresh()
    #expect(activities.count == 1, "Refreshing after a canceled system activity must leave the download paused.")

    model.download(pack)
    await waitForPackState { model.transfers.isEmpty && model.isDownloaded(pack) }
    #expect(activities.count == 2)
    #expect(activities.last?.finishedSuccessfully == true)
    #expect(model.errors[pack.id] == nil)
    #expect(await cloud.reads[pack.chunkID(file: 1, chunk: 0)] == 1)
    #expect(await cloud.reads[interruptedChunk] == 2)
}

@Test @MainActor func disablingPackSyncRejectsLateCatalogAndDoesNotUpload() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"))
    let cloud = MemoryPackCloud()
    await cloud.setPauseCatalog(true)
    let model = VocabularyPackSyncModel(rootURL: root.appendingPathComponent("installed"), transport: cloud)
    _ = try await model.installLocal(from: source)
    // Call refresh in the same MainActor turn as enabling. It takes ownership
    // before the automatic task can enter, so we can join this exact late work.
    let refresh = Task { @MainActor in
        model.setEnabled(true)
        await model.refresh()
    }
    await cloud.waitForCatalogRequests(1)
    model.setEnabled(false)
    await cloud.releaseCatalog()
    await refresh.value
    #expect(!model.isEnabled)
    #expect(model.catalog.isEmpty)
    #expect(await cloud.chunks.isEmpty)
    #expect(model.localPacks.count == 1)
}

@Test func unsafePackCatalogAndFailedReplacementKeepLocalPackIntact() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"))
    let transfer = VocabularyPackCloudTransfer()
    let valid = try await transfer.describe(at: source)
    var invalid = valid
    invalid.files[1].path = "../escape.sqlite"
    #expect(throws: (any Error).self) { try invalid.validate() }
    invalid = valid; invalid.files[1].byteCount = .max
    #expect(throws: (any Error).self) { try invalid.validate() }
    let store = InstalledVocabularyPackStore(rootURL: root.appendingPathComponent("installed"))
    let original = try await store.install(from: source)
    let corrupt = root.appendingPathComponent("Corrupt.neovocab")
    try FileManager.default.copyItem(at: source, to: corrupt)
    try Data("corrupt".utf8).write(to: corrupt.appendingPathComponent("lexicon.sqlite"))
    await #expect(throws: (any Error).self) { _ = try await store.install(from: corrupt, replacingExisting: true) }
    let retained = try await store.installedPacks()
    #expect(retained.map(\.id) == [original.id])
    #expect(retained.first?.packageURL.resolvingSymlinksInPath().path == original.packageURL.resolvingSymlinksInPath().path)
    #expect(try await VocabularyPack.open(at: original.packageURL).manifest.id == valid.manifest.id)
}

@Test @MainActor func onDemandReplacementRetainsOfflineVersionUntilDownloadSucceeds() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let original = try fixturePack(at: root.appendingPathComponent("original"))
    let updated = try fixturePack(at: root.appendingPathComponent("updated"), definition: "Updated definition.")
    let cloud = MemoryPackCloud()
    let transfer = VocabularyPackCloudTransfer()
    let replacement = try await transfer.describe(at: updated)
    try await transfer.upload(replacement, from: updated, transport: cloud) { _, _ in }
    let model = VocabularyPackSyncModel(rootURL: root.appendingPathComponent("installed"), transport: cloud)
    _ = try await model.installLocal(from: original)
    let oldKey = try #require(model.localKeys["fixture.uk"])
    model.setEnabled(true)
    defer { model.setEnabled(false) }
    // Finish the automatic upload of the existing offline version as well as
    // catalog refresh before starting the competing version's download.
    await waitForPackState {
        model.catalog.contains(replacement) && model.catalog.contains { $0.id == oldKey }
            && !model.isRefreshing && model.transfers.isEmpty
    }
    await cloud.failDownload(replacement.chunkID(file: 1, chunk: 0))
    model.download(replacement)
    await waitForPackState { model.errors[replacement.id] != nil && model.transfers.isEmpty }
    #expect(model.localKeys["fixture.uk"] == oldKey)
    await cloud.failDownload(nil)
    model.download(replacement)
    await waitForPackState { model.isDownloaded(replacement) && model.transfers.isEmpty }
    #expect(model.localPacks.count == 1)
    let installed = try #require(model.localPacks.first)
    let pack = try await VocabularyPack.open(at: installed.packageURL)
    #expect(try await pack.search(query: "слово0", mode: .exact).first?.senses.first?.definitions.first?.text.value == "Updated definition.")
}

@Test @MainActor func changingICloudAccountInvalidatesCachedPackCatalogAndStaleDownload() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"))
    let cloud = MemoryPackCloud()
    let transfer = VocabularyPackCloudTransfer()
    let original = try await transfer.describe(at: source)
    try await transfer.upload(original, from: source, transport: cloud) { _, _ in }
    let installedRoot = root.appendingPathComponent("installed")
    let model = VocabularyPackSyncModel(rootURL: installedRoot, transport: cloud)
    model.setEnabled(true)
    defer { model.setEnabled(false) }
    // Catalog publication precedes local-pack scanning. Wait for that refresh to
    // finish so the explicit account-change refresh below is not coalesced away.
    await waitForPackState { model.catalog.count == 1 && !model.isRefreshing }
    let initialCatalogRequests = await cloud.catalogRequests
    await cloud.changeAccount()
    await model.refresh()
    await cloud.waitForCatalogRequests(initialCatalogRequests + 1)
    await waitForPackState { model.catalog.isEmpty && !model.isRefreshing }
    let restarted = VocabularyPackSyncModel(rootURL: installedRoot, transport: cloud)
    #expect(restarted.catalog.isEmpty, "Account invalidation must also replace the persisted catalog cache.")
    model.download(original)
    #expect(model.transfers.isEmpty)
    #expect(await cloud.reads.isEmpty)
}

@Test func packChunkIDsCoverEveryUploadedChunkExactlyOnce() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"), large: true)
    let pack = try await VocabularyPackCloudTransfer().describe(at: source)
    let cloud = MemoryPackCloud()
    try await VocabularyPackCloudTransfer().upload(pack, from: source, transport: cloud) { _, _ in }
    #expect(Set(pack.chunkIDs) == Set(await cloud.chunks.keys))
    #expect(pack.chunkIDs.count == Set(pack.chunkIDs).count)
}

@Test @MainActor func deletingFromICloudRemovesEveryDeviceCopyFromUploadWithoutResurrection() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"), large: true)
    let cloud = MemoryPackCloud()
    let first = VocabularyPackSyncModel(rootURL: root.appendingPathComponent("first", isDirectory: true), transport: cloud)
    let second = VocabularyPackSyncModel(rootURL: root.appendingPathComponent("second", isDirectory: true), transport: cloud)
    defer { first.setEnabled(false); second.setEnabled(false) }
    _ = try await first.installLocal(from: source)
    first.setEnabled(true)
    await cloud.waitForPublishedPacks(1)
    await waitForPackState { first.catalog.count == 1 && first.transfers.isEmpty && !first.isRefreshing }
    second.setEnabled(true)
    await waitForPackState { second.catalog.count == 1 && !second.isRefreshing }
    let uploaded = try #require(second.catalog.first)
    second.download(uploaded)
    await waitForPackState { second.isDownloaded(uploaded) && second.transfers.isEmpty }
    let chunkCount = await cloud.chunks.count

    // The first device holds the same version, so its offline copy goes too.
    await first.deleteFromCloud(id: uploaded.id)
    #expect(first.errors.isEmpty)
    #expect(first.catalog.isEmpty)
    #expect(first.localPacks.isEmpty)
    #expect(await cloud.packs.isEmpty)
    #expect(await cloud.chunks.isEmpty)
    #expect(await cloud.deletedChunks.count == chunkCount)
    await first.refresh()
    #expect(first.catalog.isEmpty)
    #expect(first.deletedPackIDs == [uploaded.id])
    let restarted = VocabularyPackSyncModel(rootURL: root.appendingPathComponent("first", isDirectory: true), transport: cloud)
    #expect(restarted.catalog.isEmpty && restarted.deletedPackIDs == [uploaded.id])

    // Another device keeps its download offline but never uploads it again on its own.
    await second.refresh()
    await waitForPackState { !second.isRefreshing && second.transfers.isEmpty }
    #expect(second.catalog.isEmpty)
    #expect(second.localPacks.count == 1)
    #expect(second.isDeletedFromCloud(packID: uploaded.manifest.id))
    await second.refresh()
    #expect(await cloud.packs.isEmpty)
    #expect(await cloud.chunks.isEmpty)
}

@Test @MainActor func explicitReimportAfterICloudDeletionUploadsAgain() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"))
    let cloud = MemoryPackCloud()
    let model = VocabularyPackSyncModel(rootURL: root.appendingPathComponent("installed", isDirectory: true), transport: cloud)
    defer { model.setEnabled(false) }
    _ = try await model.installLocal(from: source)
    model.setEnabled(true)
    await cloud.waitForPublishedPacks(1)
    await waitForPackState { model.catalog.count == 1 && model.transfers.isEmpty && !model.isRefreshing }
    let id = try #require(model.catalog.first?.id)
    await model.deleteFromCloud(id: id)
    #expect(await cloud.packs.isEmpty)
    #expect(model.localPacks.isEmpty)
    _ = try await model.installLocal(from: source)
    await cloud.waitForPublishedPacks(1)
    await waitForPackState { model.catalog.count == 1 && model.transfers.isEmpty && !model.isRefreshing }
    #expect(await cloud.deletedPackIDs.isEmpty)
    #expect(!model.deletedPackIDs.contains(id))
}

@Test @MainActor func iCloudDeletionWaitsForTransfersAndCanBeRetriedAfterFailure() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"), large: true)
    let cloud = MemoryPackCloud()
    let transfer = VocabularyPackCloudTransfer()
    let pack = try await transfer.describe(at: source)
    try await transfer.upload(pack, from: source, transport: cloud) { _, _ in }
    let model = VocabularyPackSyncModel(rootURL: root.appendingPathComponent("installed", isDirectory: true), transport: cloud)
    model.setEnabled(true)
    defer { model.setEnabled(false) }
    await waitForPackState { model.catalog.contains(pack) && !model.isRefreshing }

    await cloud.pauseDownload(pack.chunkID(file: 1, chunk: 1))
    model.download(pack)
    await cloud.waitForPausedDownload()
    await model.deleteFromCloud(id: pack.id)
    #expect(await cloud.packs[pack.id] != nil, "A pack must not be deleted while it is transferring.")
    #expect(model.catalog.contains(pack))
    await cloud.releaseDownload()
    await waitForPackState { model.isDownloaded(pack) && model.transfers.isEmpty }

    await cloud.failChunkDeletion(pack.chunkID(file: 1, chunk: 1))
    await model.deleteFromCloud(id: pack.id)
    #expect(model.errors[pack.id] != nil)
    #expect(model.catalog.contains(pack), "A failed deletion stays listed so it can be retried.")
    #expect(await cloud.packs[pack.id] != nil)
    #expect(!model.deletedPackIDs.contains(pack.id))
    await cloud.failChunkDeletion(nil)
    await model.deleteFromCloud(id: pack.id)
    #expect(model.errors[pack.id] == nil)
    #expect(model.catalog.isEmpty && model.localPacks.isEmpty)
    #expect(await cloud.packs.isEmpty)
    #expect(await cloud.chunks.isEmpty)
}

@Test @MainActor func unreadableCatalogEntriesAreReportedAndNotUploadedAgain() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"))
    let key = try await VocabularyPackCloudTransfer().describe(at: source).id
    let cloud = MemoryPackCloud()
    await cloud.setUnreadable(key)
    let model = VocabularyPackSyncModel(rootURL: root.appendingPathComponent("device"), transport: cloud)
    defer { model.setEnabled(false) }
    _ = try await model.installLocal(from: source)
    model.setEnabled(true)
    await waitForPackState { !model.unreadableCatalogIDs.isEmpty && !model.isRefreshing }
    #expect(model.unreadableCatalogIDs == [key])
    #expect(model.catalogError == nil)
    await model.refresh()
    #expect(await cloud.packs.isEmpty, "A version iCloud already holds is not uploaded again.")
}

@Test @MainActor func manifestKeysFromALaterVersionSurviveUploadAndDownload() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"))
    let manifestURL = source.appendingPathComponent("manifest.json")
    var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
    object["aKeyFromALaterVersion"] = "kept"
    try JSONSerialization.data(withJSONObject: object).write(to: manifestURL)
    let cloud = MemoryPackCloud()
    let first = VocabularyPackSyncModel(rootURL: root.appendingPathComponent("first"), transport: cloud)
    let second = VocabularyPackSyncModel(rootURL: root.appendingPathComponent("second"), transport: cloud)
    defer { first.setEnabled(false); second.setEnabled(false) }
    _ = try await first.installLocal(from: source)
    first.setEnabled(true)
    await cloud.waitForPublishedPacks(1)
    second.setEnabled(true)
    await waitForPackState { second.catalog.count == 1 && !second.isRefreshing }
    second.download(try #require(second.catalog.first))
    await waitForPackState { second.localPacks.count == 1 && second.transfers.isEmpty }
    #expect(second.errors.isEmpty)
    let installed = try #require(second.localPacks.first)
    let downloaded = try #require(JSONSerialization.jsonObject(
        with: Data(contentsOf: installed.packageURL.appendingPathComponent("manifest.json"))) as? [String: Any])
    #expect(downloaded["aKeyFromALaterVersion"] as? String == "kept")
}

@Test @MainActor func anAutomaticUploadStopsWhenTheVersionIsDeletedMeanwhile() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"), large: true)
    let pack = try await VocabularyPackCloudTransfer().describe(at: source)
    let installed = root.appendingPathComponent("installed", isDirectory: true)
    // A copy that was never imported on this device (as from an earlier version) uploads automatically.
    _ = try await InstalledVocabularyPackStore(rootURL: installed).install(from: source)
    let cloud = MemoryPackCloud()
    // Another device deletes this version while its chunks are uploading.
    await cloud.onNextChunkUpload { cloud in cloud.recordDeletion(pack) }
    let model = VocabularyPackSyncModel(rootURL: installed, transport: cloud)
    defer { model.setEnabled(false) }
    model.setEnabled(true)
    await waitForPackState { model.deletedPackIDs.contains(pack.id) && model.transfers.isEmpty && !model.isRefreshing }
    #expect(await cloud.publications.isEmpty, "An automatic upload never publishes over a deletion.")
    #expect(await cloud.packs.isEmpty)
    #expect(await cloud.deletedPackIDs == [pack.id])
    #expect(model.errors.isEmpty)
    #expect(model.localPacks.count == 1)
    #expect(model.isDeletedFromCloud(packID: pack.manifest.id))
    await model.refresh()
    #expect(await cloud.publications.isEmpty)
}

@Test @MainActor func anExplicitReimportSendsChunksThatWentMissingBeforeItClearsTheDeletion() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"), large: true)
    let pack = try await VocabularyPackCloudTransfer().describe(at: source)
    #expect(pack.chunkIDs.count > 2)
    let cloud = MemoryPackCloud()
    try await VocabularyPackCloudTransfer().upload(pack, from: source, transport: cloud) { _, _ in }
    await cloud.recordDeletion(pack)
    let model = VocabularyPackSyncModel(rootURL: root.appendingPathComponent("installed", isDirectory: true), transport: cloud)
    defer { model.setEnabled(false) }
    model.setEnabled(true)
    await waitForPackState { model.deletedPackIDs.contains(pack.id) && !model.isRefreshing }
    // A deletion still finishing elsewhere removes chunks this upload already sent.
    let lost = [pack.chunkIDs[0], pack.chunkIDs[2]]
    await cloud.onMissingCheck { cloud in for id in lost { cloud.removeChunk(id) } }
    _ = try await model.installLocal(from: source)
    await cloud.waitForPublishedPacks(1)
    await waitForPackState { model.catalog.contains(pack) && model.transfers.isEmpty && !model.isRefreshing }
    #expect(Set(await cloud.chunks.keys) == Set(pack.chunkIDs), "Every chunk exists when the deletion is cleared.")
    #expect(await cloud.missingChunkChecks == 2)
    // The first publication is the setup upload; only the import clears the deletion.
    #expect(await cloud.publications.map(\.clearingDeletion) == [false, true])
    #expect(await cloud.deletedPackIDs.isEmpty)
    #expect(model.errors.isEmpty)
}

@Test @MainActor func aRefreshThatBeganBeforeADeletionFinishedDoesNotListItAgain() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"))
    let pack = try await VocabularyPackCloudTransfer().describe(at: source)
    let cloud = MemoryPackCloud()
    try await VocabularyPackCloudTransfer().upload(pack, from: source, transport: cloud) { _, _ in }
    let model = VocabularyPackSyncModel(rootURL: root.appendingPathComponent("device", isDirectory: true), transport: cloud)
    defer { model.setEnabled(false) }
    model.setEnabled(true)
    await waitForPackState { model.catalog.contains(pack) && !model.isRefreshing }
    let requests = await cloud.catalogRequests
    await cloud.setPauseCatalog(true)
    // The fetch is answered while the version is still listed, then delivered after the deletion.
    let refresh = Task { @MainActor in await model.refresh() }
    await cloud.waitForCatalogRequests(requests + 1)
    await model.deleteFromCloud(id: pack.id)
    #expect(model.errors.isEmpty)
    #expect(await cloud.packs.isEmpty)
    await cloud.releaseCatalog()
    await refresh.value
    #expect(model.catalog.isEmpty)
    #expect(model.deletedPackIDs.contains(pack.id))
    let restarted = VocabularyPackSyncModel(rootURL: root.appendingPathComponent("device", isDirectory: true), transport: cloud)
    #expect(restarted.catalog.isEmpty)
}

@Test @MainActor func anImportMarksItsVersionForUploadAcrossModelsAndRelaunch() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"))
    let pack = try await VocabularyPackCloudTransfer().describe(at: source)
    let cloud = MemoryPackCloud()
    try await VocabularyPackCloudTransfer().upload(pack, from: source, transport: cloud) { _, _ in }
    await cloud.recordDeletion(pack)
    let library = root.appendingPathComponent("library", isDirectory: true)
    // Word capture imports through a model of its own, without iCloud.
    _ = try await VocabularyPackSyncModel(rootURL: library).installLocal(from: source)
    // The library's model, created after a relaunch, still knows the version was imported.
    let model = VocabularyPackSyncModel(rootURL: library, transport: cloud)
    defer { model.setEnabled(false) }
    model.setEnabled(true)
    await cloud.waitForPublishedPacks(1)
    await waitForPackState { model.catalog.contains(pack) && model.transfers.isEmpty && !model.isRefreshing }
    // The first publication is the setup upload; only the import clears the deletion.
    #expect(await cloud.publications.map(\.clearingDeletion) == [false, true])
    #expect(!model.deletedPackIDs.contains(pack.id))

    // A finished upload clears the mark, so a later deletion keeps this copy offline only.
    await cloud.recordDeletion(pack)
    model.setEnabled(false)
    let relaunched = VocabularyPackSyncModel(rootURL: library, transport: cloud)
    defer { relaunched.setEnabled(false) }
    relaunched.setEnabled(true)
    await waitForPackState { relaunched.deletedPackIDs.contains(pack.id) && relaunched.transfers.isEmpty && !relaunched.isRefreshing }
    #expect(await cloud.packs.isEmpty)
    #expect(await cloud.publications.count == 2)
}

@Test @MainActor func aVersionBeingDeletedFromICloudCannotBeDownloaded() async throws {
    let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try fixturePack(at: root.appendingPathComponent("source"))
    let pack = try await VocabularyPackCloudTransfer().describe(at: source)
    let cloud = MemoryPackCloud()
    try await VocabularyPackCloudTransfer().upload(pack, from: source, transport: cloud) { _, _ in }
    let model = VocabularyPackSyncModel(rootURL: root.appendingPathComponent("device", isDirectory: true), transport: cloud)
    defer { model.setEnabled(false) }
    model.setEnabled(true)
    await waitForPackState { model.catalog.contains(pack) && !model.isRefreshing }
    await cloud.setPauseDeletion()
    let deletion = Task { @MainActor in await model.deleteFromCloud(id: pack.id) }
    await cloud.waitForPausedDeletion()
    model.download(pack)
    #expect(model.transfers[pack.id] == nil, "A download must not start while its version is being deleted.")
    await cloud.releaseDeletion()
    await deletion.value
    #expect(await cloud.reads.isEmpty)
    #expect(model.catalog.isEmpty && model.localPacks.isEmpty)
    #expect(model.errors.isEmpty)
}
