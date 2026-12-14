import CloudKit
import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
@testable import NeoAnkiCloudSync
import NeoAnkiCore
import os
import Testing

private actor EmptyJournal: LibraryChangePersisting {
    func currentChangeCursor() async throws -> Int64 { 0 }
    func changes(after cursor: Int64, limit: Int) async throws -> [LibraryChange] { [] }
    func createBackup(at destination: URL) async throws { try Data("backup".utf8).write(to: destination) }
}

private actor NoopAdapter: LibrarySyncAdapter {
    func encode(changes: [LibraryChange], deviceID: String) async throws -> [SyncRecordEnvelope] { [] }
    func applyRemote(_ records: [SyncRecordEnvelope], origin: LibraryChangeOrigin) async throws {}
    func initialMerge(remote: [SyncRecordEnvelope], deviceID: String) async throws -> [SyncRecordEnvelope] { remote }
}

/// Throttles every fetch until told otherwise and counts calls.
private actor ThrottlingFetchTransport: CloudSyncTransport {
    private(set) var fetches = 0
    private var throttling = true
    func allow() { throttling = false }
    func start() async throws {}
    func stop() async {}
    func enqueue(_ records: [SyncRecordEnvelope]) async throws {}
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] {
        fetches += 1
        if throttling {
            throw NSError(domain: CKErrorDomain, code: CKError.Code.requestRateLimited.rawValue,
                          userInfo: [CKErrorRetryAfterKey: 120.0])
        }
        return []
    }
}

struct CloudRequestPacerTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let policy = CloudRequestPacingPolicy(burst: 10, requestsPerSecond: 1, priorityReserve: 4,
                                                  bulkBackoffBase: 15, bulkBackoffLimit: 60, successesPerRecovery: 3)

    @Test func bulkRequestsLeaveTheReserveForReviewsAndWaitForRefill() {
        var pacer = CloudRequestPacer(policy: policy)
        #expect(pacer.admit(2, .bulk, at: start) == nil)
        #expect(pacer.admit(2, .bulk, at: start) == nil)
        #expect(pacer.admit(2, .bulk, at: start) == nil)
        // Four tokens remain: exactly the reserve, so bulk work must wait two
        // seconds for its next two-request batch.
        #expect(pacer.admit(2, .bulk, at: start) == start.addingTimeInterval(2))
        for _ in 0..<10 { #expect(pacer.admit(2, .priority, at: start) == nil) }
        // Priority overdraw delays bulk work instead of the next review.
        let wake = pacer.admit(2, .bulk, at: start)
        #expect(wake.map { $0 > start.addingTimeInterval(2) } == true)
        #expect(pacer.admit(1, .priority, at: start) == nil)
    }

    @Test func repeatedThrottlingHoldsBulkWorkProgressivelyAndSuccessForgivesIt() {
        var pacer = CloudRequestPacer(policy: policy)
        let deadline = start.addingTimeInterval(30)
        #expect(pacer.recordThrottle(at: start, serverDeadline: deadline) == deadline)
        #expect(pacer.admit(1, .bulk, at: deadline.addingTimeInterval(-1)) == deadline)
        #expect(pacer.admit(1, .priority, at: deadline.addingTimeInterval(-1)) == nil)
        let second = deadline.addingTimeInterval(30)
        #expect(pacer.recordThrottle(at: deadline, serverDeadline: second) == second.addingTimeInterval(15))
        let third = second.addingTimeInterval(30)
        #expect(pacer.recordThrottle(at: second, serverDeadline: third) == third.addingTimeInterval(30))
        let fourth = third.addingTimeInterval(30)
        #expect(pacer.recordThrottle(at: third, serverDeadline: fourth) == fourth.addingTimeInterval(60))
        let fifth = fourth.addingTimeInterval(90)
        #expect(pacer.recordThrottle(at: fourth, serverDeadline: fifth) == fifth.addingTimeInterval(60), "Capped")
        #expect(pacer.throttleStreak == 5)
        pacer.recordSuccess(7)
        #expect(pacer.throttleStreak == 3)
        #expect(CloudRequestPacer.defaultRetryDelay(streak: 1) == 5)
        #expect(CloudRequestPacer.defaultRetryDelay(streak: 3) == 20)
        #expect(CloudRequestPacer.defaultRetryDelay(streak: 9) == 60)
    }

    @Test func unlimitedPacingNeverDefers() {
        var pacer = CloudRequestPacer(policy: .unlimited)
        for _ in 0..<1_000 { #expect(pacer.admit(2, .bulk, at: start) == nil) }
    }

    @Test func reportsAreAggregateAndOmitRecordIdentifiers() {
        var metrics = SyncTransferMetrics(since: start)
        metrics.recordRequests(3, for: .upload)
        metrics.recordThrottle(for: .upload)
        metrics.queueReviews(["review:SECRET-ID"], at: start)
        metrics.deliverReviews(["review:SECRET-ID"], at: start.addingTimeInterval(2))
        metrics.queueReviews(["review:OTHER-ID"], at: start)
        metrics.observeQueueDepth(500, at: start)
        metrics.observeQueueDepth(0, at: start.addingTimeInterval(90))
        let report = metrics.report(status: "Current", queue: SyncQueueDepth(uploads: 1, reviewUploads: 1),
                                    now: start.addingTimeInterval(120))
        #expect(!report.contains("SECRET") && !report.contains("OTHER"))
        #expect(report.contains("upload: 3 requests, 1 throttled, 0 deferred"))
        #expect(report.contains("Review delivery: 1 sent"))
        #expect(report.contains("Oldest unsent review"))
        #expect(metrics.lastBulkTransfer?.finishedAt == start.addingTimeInterval(90))
        #expect(metrics.lastBulkTransfer?.peakQueueDepth == 500)
    }

    @Test func aRelaunchedServiceHonorsTheSavedCloudKitDeadline() async throws {
        let directory = TestTemporaryDirectory.url.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = OSAllocatedUnfairLock(initialState: start)
        let timing = SyncTiming(now: { clock.withLock { $0 } }, sleep: { _, _ in try await Task.sleep(for: .seconds(86_400)) })
        let metadata = SyncMetadataStore(directory: directory)
        try await metadata.save(SyncMetadata(didCreateInitialBackup: true, didCompleteInitialMerge: true))
        let transport = ThrottlingFetchTransport()
        func makeService() -> OfflineFirstSyncService {
            OfflineFirstSyncService(repository: EmptyJournal(), adapter: NoopAdapter(), transport: transport,
                metadataStore: SyncMetadataStore(directory: directory), timing: timing, pacing: .standard,
                backupURL: { directory.appendingPathComponent("backup.sqlite") })
        }
        let first = makeService()
        await first.start()
        #expect(await transport.fetches == 1)
        await first.stop()

        clock.withLock { $0 = start.addingTimeInterval(60) }
        let relaunched = makeService()
        await relaunched.start()
        await relaunched.synchronizeAndWait()
        #expect(await transport.fetches == 1, "A relaunch must not retry before CloudKit's deadline")
        guard case let .waitingForCloud(retryAt) = await relaunched.status() else {
            Issue.record("The relaunched service must report the saved deadline")
            return
        }
        #expect(retryAt > start.addingTimeInterval(120))
        let report = try #require(await relaunched.diagnosticsReport())
        #expect(report.contains("iCloud retry at:"))
        #expect(report.contains("download: 1 requests, 1 throttled"))

        await transport.allow()
        clock.withLock { $0 = retryAt }
        await relaunched.synchronizeAndWait()
        #expect(await transport.fetches == 2)
        await relaunched.stop()
    }
}
