import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

private actor StartupSyncService: SyncService {
    private(set) var starts = 0
    private var entered = false
    private var observer: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?
    func start() async {
        starts += 1
        guard starts == 1 else { return }
        await withCheckedContinuation { continuation in
            release = continuation
            entered = true
            observer?.resume(); observer = nil
        }
    }
    func waitUntilStarted() async {
        if entered { return }
        await withCheckedContinuation { observer = $0 }
    }
    func finish() { release?.resume(); release = nil }
    func synchronize() async {}
    func stop() async {}
    func status() async -> SyncStatus { .current(lastSync: nil) }
    func issues() async -> [SyncIssue] { [] }
}

@MainActor
@Test func backgroundPushAndSceneBootstrapShareOneInitialization() async throws {
    let root = TestTemporaryDirectory.url.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
    let service = StartupSyncService()
    let model = LibraryFeatureModel(library: repository, syncService: service)
    let scene = Task { await model.bootstrap(startSync: true) }
    await service.waitUntilStarted()
    let (entries, entered) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    defer { entered.finish() }
    let background = Task {
        entered.yield(())
        await model.bootstrap(startSync: true)
    }
    var entry = entries.makeAsyncIterator()
    guard await entry.next() != nil else {
        await service.finish()
        await scene.value
        await background.value
        Issue.record("Background initialization entry was cancelled before it arrived")
        return
    }
    await service.finish()
    await scene.value
    await background.value
    #expect(await service.starts == 1)
    #expect(model.loadState == .ready)
}

@MainActor
@Test func cancelledSceneWaiterDoesNotCancelStartupOrReopenOnReappearance() async throws {
    let root = TestTemporaryDirectory.url.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
    let service = StartupSyncService()
    let model = LibraryFeatureModel(library: repository, syncService: service)
    let scene = Task { await model.bootstrap(startSync: true) }
    await service.waitUntilStarted()
    scene.cancel()
    await service.finish()
    await scene.value
    await model.bootstrap(startSync: true)
    #expect(await service.starts == 1)
    #expect(model.loadState == .ready)
    #expect(model.recoveryMessage == nil)
}

@MainActor
@Test func postSyncReadFailureCannotInvalidateSuccessfulLocalStartup() async throws {
    let root = TestTemporaryDirectory.url.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
    let reads = HeldNativeLibraryReads(base: repository)
    let service = StartupSyncService()
    let model = LibraryFeatureModel(library: repository, syncService: service,
        reads: NativeLibraryReadCoordinator(library: reads))
    let scene = Task { await model.bootstrap(startSync: true) }
    await service.waitUntilStarted()
    #expect(model.loadState == .ready)
    let gate = await reads.arm(offsets: [1], firstFails: true)[0]
    await service.finish()
    await reads.waitUntilHeld(gate)
    await reads.release(gate)
    await scene.value
    #expect(model.loadState == .ready)
    #expect(model.recoveryMessage?.hasSuffix(UserFacingErrorMessages.message(from: DatabaseError.executeFailed(""))) == true)
    #expect(model.recoveryMessage?.contains("Obsolete held home read failed") == false)
    #expect(await reads.readCount == gate)
}
