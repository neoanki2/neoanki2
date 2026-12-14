import CloudKit
import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiTestSupport
import Testing
import os

@testable import NeoAnkiCloudSync

/// A transport with nothing new on the server. It counts every request.
private actor QuietTransport: CloudSyncTransport {
    private(set) var fetches = 0
    private(set) var sent: [SyncRecordEnvelope] = []
    private var incoming: [SyncRecordEnvelope] = []
    private var throttling = false
    func start() async throws {}
    func stop() async {}
    func enqueue(_ records: [SyncRecordEnvelope]) async throws { sent += records }
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] {
        fetches += 1
        if throttling {
            throw NSError(domain: CKErrorDomain, code: CKError.Code.requestRateLimited.rawValue,
                          userInfo: [CKErrorRetryAfterKey: 120.0])
        }
        defer { incoming = [] }
        return incoming
    }
    func deliver(_ records: [SyncRecordEnvelope]) { incoming += records }
    func setThrottling(_ throttling: Bool) { self.throttling = throttling }
}

/// Holds each poll sleep until the test releases it, and records its length.
private actor PollGate {
    private(set) var requests: [Duration] = []
    private(set) var cancelled = 0
    private var waiting: [Int: CheckedContinuation<Void, any Error>] = [:]

    func sleep(_ duration: Duration) async throws {
        requests.append(duration)
        let id = requests.count
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                self.park(id, continuation)
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func park(_ id: Int, _ continuation: CheckedContinuation<Void, any Error>) {
        if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
        else { waiting[id] = continuation }
    }

    private func cancel(_ id: Int) {
        guard let continuation = waiting.removeValue(forKey: id) else { return }
        cancelled += 1
        continuation.resume(throwing: CancellationError())
    }

    func release() {
        let ready = waiting
        waiting = [:]
        for continuation in ready.values { continuation.resume() }
    }

    var pending: Int { waiting.count }
}

private func waitUntil(_ condition: @Sendable () async -> Bool) async throws {
    for _ in 0..<2_000 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("Condition was not reached")
}

private func energyFixture() async throws -> (SQLiteLibraryRepository, URL) {
    let directory = TestTemporaryDirectory.url.appendingPathComponent("sync-energy-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let repository = try SQLiteLibraryRepository(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await repository.bootstrap()
    return (repository, directory)
}

private func pollingService(
    _ repository: SQLiteLibraryRepository, _ directory: URL, gate: PollGate, statistics: QuietTransport,
    library: QuietTransport = QuietTransport(), learningTime: QuietTransport? = nil, knownWords: QuietTransport? = nil
) -> OfflineFirstSyncService {
    OfflineFirstSyncService(
        repository: repository, adapter: SQLiteLibrarySyncAdapter(repository: repository), transport: library,
        metadataStore: SyncMetadataStore(directory: directory.appendingPathComponent("library-sync")),
        timing: SyncTiming(now: { .now }, sleep: { duration, reason in
            switch reason {
            case .activityPoll: try await gate.sleep(duration)
            // The library recovery poll keeps its contract (see the
            // convergence campaign); it is not under test here.
            case .recoveryPoll: throw CancellationError()
            default: try await Task.sleep(for: .seconds(86_400))
            }
        }),
        statistics: StatisticsSyncService(repository: repository, transport: statistics,
            metadataStore: SyncMetadataStore(directory: directory.appendingPathComponent("stats-sync"))),
        learningTime: learningTime.map {
            LearningTimeSyncService(repository: repository, transport: $0,
                metadataStore: SyncMetadataStore(directory: directory.appendingPathComponent("time-sync")))
        },
        knownWords: knownWords.map {
            VocabularyJudgmentSyncService(repository: repository, transport: $0,
                metadata: SyncMetadataStore(directory: directory.appendingPathComponent("known-words-sync")))
        },
        backupURL: { directory.appendingPathComponent("backup.sqlite") })
}

/// Releases idle activity polls until the interval has slowed to 120 s.
private func slowActivityPoll(_ gate: PollGate) async throws {
    for count in 1...2 {
        try await waitUntil {
            let pending = await gate.pending
            return await gate.requests.count == count && pending == 1
        }
        await gate.release()
    }
    try await waitUntil {
        let pending = await gate.pending
        return await gate.requests.count == 3 && pending == 1
    }
    #expect(await gate.requests.last == .seconds(120))
}

enum SyncEnergyLocalActivity: CaseIterable, Sendable { case knownWords, learningTime }

struct SyncPollingEnergyTests {
    /// Activity zones have their own pushes. With nothing to receive, the
    /// foreground safety-net poll slows down instead of asking iCloud for
    /// three zones every 30 seconds indefinitely.
    @Test func idleActivityPollsBackOffAndAPushRestoresTheBaseInterval() async throws {
        let (repository, directory) = try await energyFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = PollGate()
        let statistics = QuietTransport()
        let service = pollingService(repository, directory, gate: gate, statistics: statistics)
        await service.start()
        var expected: [Duration] = []
        for interval in [30, 60, 120, 240, 300, 300] {
            expected.append(.seconds(interval))
            let count = expected.count
            try await waitUntil {
                let pending = await gate.pending
                return await gate.requests.count == count && pending == 1
            }
            #expect(await gate.requests == expected)
            await gate.release()
        }
        // A missed-push recovery still happens at the cap.
        let total = expected.count + 1
        try await waitUntil { await gate.requests.count == total }
        let fetchesBeforePush = await statistics.fetches
        #expect(fetchesBeforePush >= 7, "Every released poll read the zone")

        // A push (or a local commit, activation, or Sync Now) restores 30 s.
        _ = await service.receiveRemoteChanges(.statistics)
        try await waitUntil { await gate.requests.last == .seconds(30) }
        #expect(await statistics.fetches == fetchesBeforePush + 1)
        await service.stop()
    }

    @Test func aPollThatReceivesActivityKeepsTheBaseInterval() async throws {
        let (repository, directory) = try await energyFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = PollGate()
        let statistics = QuietTransport()
        let service = pollingService(repository, directory, gate: gate, statistics: statistics)
        await service.start()
        try await waitUntil { await gate.requests.count == 1 }
        await gate.release()
        try await waitUntil { await gate.requests.count == 2 }
        #expect(await gate.requests.last == .seconds(60))
        let event = StatisticsEvent(id: "created:\(UUID())", kind: "created", occurredAt: .now, cardID: UUID())
        await statistics.deliver([SyncRecordEnvelope(id: event.id, resourceKind: "statistics", revision: 1,
            deviceID: "phone", order: 1, isTombstone: false, payload: try JSONEncoder().encode(event))])
        await gate.release()
        try await waitUntil { await gate.requests.count == 3 }
        #expect(await gate.requests.last == .seconds(30), "New activity keeps polling at the base interval")
        await service.stop()
    }

    @Test func noPollTimerRunsInTheBackground() async throws {
        let (repository, directory) = try await energyFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = PollGate()
        let service = pollingService(repository, directory, gate: gate, statistics: QuietTransport())
        await service.start()
        try await waitUntil { await gate.pending == 1 }
        // Leaving the foreground cancels the sleeping poll.
        await service.setForeground(false)
        try await waitUntil { await gate.cancelled == 1 }
        for _ in 0..<50 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await gate.requests.count == 1)
        #expect(await gate.pending == 0)
        // Returning restores the base interval at once.
        await service.setForeground(true)
        try await waitUntil { await gate.requests.count == 2 }
        #expect(await gate.requests.last == .seconds(30))
        await service.stop()
    }

    /// The guide promises that a local change restores the 30-second
    /// interval. Known Words and learning time commit outside the library
    /// journal, so their own change streams must reset it too.
    @Test(arguments: SyncEnergyLocalActivity.allCases)
    func aLocalActivityChangeIsSentAtOnceAndRestoresTheBaseInterval(_ activity: SyncEnergyLocalActivity) async throws {
        let (repository, directory) = try await energyFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let type = try #require(try await repository.loadItemTypes().itemTypes.first)
        let item = Item(itemTypeID: type.id, fields: type.fields.map { FieldValue(fieldID: $0.id, value: .text("Word")) })
        _ = try await repository.createItem(item, asOf: .now)
        let gate = PollGate()
        let learningTime = QuietTransport()
        let knownWords = QuietTransport()
        let service = pollingService(repository, directory, gate: gate, statistics: QuietTransport(),
                                     learningTime: learningTime, knownWords: knownWords)
        await service.start()
        try await slowActivityPoll(gate)
        let zone = activity == .knownWords ? knownWords : learningTime
        let before = await zone.fetches
        switch activity {
        case .knownWords:
            _ = try await repository.setVocabularyJudgment(.known, for: VocabularyTerm(language: "de", expression: "Gift"),
                                                           changeID: UUID())
        case .learningTime:
            let start = Date.now.addingTimeInterval(-60)
            try await repository.recordLearningTime([LearningTimeSegment(sessionID: UUID(), deviceID: UUID(),
                sourceLibraryID: UUID(), itemID: item.id, cardID: UUID(), startedAt: start,
                endedAt: start.addingTimeInterval(10), durationMilliseconds: 10_000)])
        }
        // The slowed poll is replaced by one at the base interval.
        try await waitUntil {
            let cancelled = await gate.cancelled
            return await gate.requests.count == 4 && cancelled == 1
        }
        #expect(await gate.requests.last == .seconds(30))
        // A zone pass reads first, then sends; wait for the send itself.
        try await waitUntil { await zone.sent.count == 1 }
        #expect(await zone.fetches > before, "The zone was checked without waiting for a poll")
        await service.stop()
    }

    /// Another device's reviews also wrote statistics and learning time. When
    /// they arrive in the library, both zones are read at once and the poll
    /// returns to 30 s, so a lost activity push cannot delay them minutes.
    @Test func receivingAnotherDevicesReviewsReadsActivityAtOnce() async throws {
        let (phone, phoneDirectory) = try await energyFixture()
        let (mac, macDirectory) = try await energyFixture()
        defer {
            try? FileManager.default.removeItem(at: phoneDirectory)
            try? FileManager.default.removeItem(at: macDirectory)
        }
        let type = try #require(try await phone.loadItemTypes().itemTypes.first)
        let item = Item(itemTypeID: type.id, fields: type.fields.map { FieldValue(fieldID: $0.id, value: .text("Word")) })
        _ = try await phone.createItem(item, asOf: .now)
        let card = try #require(try await phone.cards().first { $0.itemID == item.id })
        let review = try await phone.submitReview(cardID: card.id, rating: .good, asOf: .now, durationMilliseconds: 800)
        let phoneCloud = QuietTransport()
        let phoneService = OfflineFirstSyncService(
            repository: phone, adapter: SQLiteLibrarySyncAdapter(repository: phone), transport: phoneCloud,
            metadataStore: SyncMetadataStore(directory: phoneDirectory.appendingPathComponent("library-sync")),
            timing: SyncTiming(now: { .now }, sleep: { _, reason in
                if reason == .recoveryPoll || reason == .activityPoll { throw CancellationError() }
                try await Task.sleep(for: .seconds(86_400))
            }), backupURL: { phoneDirectory.appendingPathComponent("backup.sqlite") })
        await phoneService.synchronizeAndWait()
        await phoneService.stop()
        let uploaded = await phoneCloud.sent
        #expect(uploaded.contains { $0.isReviewHistory })

        let gate = PollGate()
        let library = QuietTransport()
        let statistics = QuietTransport()
        let learningTime = QuietTransport()
        let service = pollingService(mac, macDirectory, gate: gate, statistics: statistics, library: library,
                                     learningTime: learningTime)
        await service.start()
        try await slowActivityPoll(gate)
        let statisticsBefore = await statistics.fetches
        let learningTimeBefore = await learningTime.fetches
        await library.deliver(uploaded)
        #expect(await service.receiveRemoteChanges(.library) == .changed)
        _ = try await mac.reviewLog(id: review.reviewLogID)
        try await waitUntil {
            let cancelled = await gate.cancelled
            return await gate.requests.count == 4 && cancelled == 1
        }
        #expect(await gate.requests.last == .seconds(30))
        try await waitUntil {
            let time = await learningTime.fetches
            return await statistics.fetches > statisticsBefore && time > learningTimeBefore
        }
        await service.stop()
    }

    /// Status is polled every 10 seconds on iPhone. Each query must come from
    /// memory: no decode of the queues and no write.
    @Test func statusAndMediaQueriesDoNoMetadataIO() async throws {
        let (repository, directory) = try await energyFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let writes = OSAllocatedUnfairLock(initialState: 0)
        let metadata = SyncMetadataStore(directory: directory.appendingPathComponent("library-sync"),
                                         observeWrite: { _ in writes.withLock { $0 += 1 } })
        let service = OfflineFirstSyncService(
            repository: repository, adapter: SQLiteLibrarySyncAdapter(repository: repository), transport: QuietTransport(),
            metadataStore: metadata,
            timing: SyncTiming(now: { .now }, sleep: { _, reason in
                if reason == .recoveryPoll || reason == .activityPoll { throw CancellationError() }
                try await Task.sleep(for: .seconds(86_400))
            }), backupURL: { directory.appendingPathComponent("backup.sqlite") })
        await service.synchronizeAndWait()
        _ = await service.status()
        let reads = await metadata.fullReads
        let written = writes.withLock { $0 }
        for _ in 0..<200 {
            _ = await service.status()
            _ = await service.issues()
            _ = await service.mediaProgress()
            _ = await service.mediaAvailability(hashes: ["a", "b"])
        }
        #expect(await metadata.fullReads == reads)
        #expect(writes.withLock { $0 } == written)
        await service.stop()
    }

    /// Before, every pass re-sent the alias snapshot (a CloudKit lookup) and
    /// rewrote the metadata three times, every 15–30 seconds while studying.
    @Test func idleLearningTimeSyncMakesNoRequestAndNoWrite() async throws {
        let (local, localDirectory) = try await energyFixture()
        let (remote, remoteDirectory) = try await energyFixture()
        defer {
            try? FileManager.default.removeItem(at: localDirectory)
            try? FileManager.default.removeItem(at: remoteDirectory)
        }
        let type = try #require(try await local.loadItemTypes().itemTypes.first)
        let item = Item(itemTypeID: type.id, fields: type.fields.map { FieldValue(fieldID: $0.id, value: .text("Local")) })
        _ = try await local.createItem(item, asOf: .now)
        // A collision with another library creates an alias to upload.
        _ = try await remote.createItem(Item(id: item.id, itemTypeID: item.itemTypeID,
            fields: item.fields.map { .init(fieldID: $0.fieldID, value: .text("Remote")) }), asOf: .now)
        let records = try await SQLiteLibrarySyncAdapter(repository: remote).initialMerge(remote: [], deviceID: "remote")
        _ = try await SQLiteLibrarySyncAdapter(repository: local).initialMerge(remote: records, deviceID: "local")
        #expect(try await !local.learningTimeItemAliases().isEmpty)
        let start = Date.now.addingTimeInterval(-60)
        try await local.recordLearningTime((0..<3).map { _ in
            LearningTimeSegment(sessionID: UUID(), deviceID: UUID(), sourceLibraryID: UUID(), itemID: item.id,
                cardID: UUID(), startedAt: start, endedAt: start.addingTimeInterval(10), durationMilliseconds: 10_000)
        })

        let writes = OSAllocatedUnfairLock(initialState: 0)
        let transport = QuietTransport()
        let metadata = SyncMetadataStore(directory: localDirectory.appendingPathComponent("time-sync"),
                                         observeWrite: { _ in writes.withLock { $0 += 1 } })
        let service = LearningTimeSyncService(repository: local, transport: transport, metadataStore: metadata)
        try await service.synchronize()
        let sent = await transport.sent
        #expect(sent.filter { $0.resourceKind == "learningTimeItemAlias" }.count == 1)
        #expect(sent.filter { $0.resourceKind == "learningTime" }.count == 3)
        // Each upload is two commits: queued, then accepted with its cursor.
        #expect(writes.withLock { $0 } == 4)

        writes.withLock { $0 = 0 }
        for _ in 0..<5 { try await service.synchronize() }
        #expect(await transport.sent.count == sent.count, "Nothing new to send")
        #expect(writes.withLock { $0 } == 0, "An idle pass writes nothing")

        // New study time is still sent, once.
        try await local.recordLearningTime([LearningTimeSegment(sessionID: UUID(), deviceID: UUID(),
            sourceLibraryID: UUID(), itemID: item.id, cardID: UUID(), startedAt: start,
            endedAt: start.addingTimeInterval(5), durationMilliseconds: 5_000)])
        try await service.synchronize()
        #expect(await transport.sent.count == sent.count + 1)
    }

    @Test func routineDiagnosticsCountersAreCoalesced() async throws {
        let (repository, directory) = try await energyFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_790_000_000))
        let metadata = SyncMetadataStore(directory: directory.appendingPathComponent("library-sync"))
        let diagnostics = directory.appendingPathComponent("library-sync/cloud-sync-diagnostics.plist")
        let service = OfflineFirstSyncService(
            repository: repository, adapter: SQLiteLibrarySyncAdapter(repository: repository), transport: QuietTransport(),
            metadataStore: metadata,
            timing: SyncTiming(now: { clock.withLock { $0 } }, sleep: { _, reason in
                if reason == .recoveryPoll || reason == .activityPoll { throw CancellationError() }
                try await Task.sleep(for: .seconds(86_400))
            }), diagnosticsSaveInterval: 60, backupURL: { directory.appendingPathComponent("backup.sqlite") })
        await service.synchronizeAndWait()
        try await waitUntil { FileManager.default.fileExists(atPath: diagnostics.path) }
        @Sendable func modified() throws -> Date {
            try #require(try FileManager.default.attributesOfItem(atPath: diagnostics.path)[.modificationDate] as? Date)
        }
        let first = try modified()
        let saved = await metadata.loadTransferMetrics()
        for _ in 0..<10 { await service.synchronizeAndWait() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(try modified() == first, "Routine counters wait for the interval")
        #expect(await metadata.loadTransferMetrics()?.operations == saved?.operations)
        clock.withLock { $0 = $0.addingTimeInterval(61) }
        await service.synchronizeAndWait()
        try await waitUntil { (try? modified()) != first }
        // Stopping saves the rest.
        await service.stop()
        let final = try #require(await metadata.loadTransferMetrics())
        #expect((final.operations["download"]?.requests ?? 0) >= 12)
    }

    /// iOS may suspend the app as soon as a short background wake returns,
    /// long before the 60-second diagnostics interval. Both wakes save first.
    @Test func backgroundWakesSaveDiagnosticsBeforeReturning() async throws {
        let (repository, directory) = try await energyFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_790_000_000))
        let metadata = SyncMetadataStore(directory: directory.appendingPathComponent("library-sync"))
        let service = OfflineFirstSyncService(
            repository: repository, adapter: SQLiteLibrarySyncAdapter(repository: repository), transport: QuietTransport(),
            metadataStore: metadata,
            timing: SyncTiming(now: { clock.withLock { $0 } }, sleep: { _, reason in
                if reason == .recoveryPoll || reason == .activityPoll { throw CancellationError() }
                try await Task.sleep(for: .seconds(86_400))
            }), diagnosticsSaveInterval: 60, backupURL: { directory.appendingPathComponent("backup.sqlite") })
        await service.start()
        try await waitUntil { await metadata.loadTransferMetrics() != nil }
        func savedDownloads() async -> Int { await metadata.loadTransferMetrics()?.operations["download"]?.requests ?? 0 }
        let before = await savedDownloads()
        clock.withLock { $0 = $0.addingTimeInterval(5) }
        #expect(await service.synchronizeInBackground(includeMedia: false))
        #expect(await savedDownloads() == before + 1, "Saved before the wake returned")
        // A local change sent on leaving the app is counted the same way.
        let type = try #require(try await repository.loadItemTypes().itemTypes.first)
        _ = try await repository.createItem(Item(itemTypeID: type.id,
            fields: type.fields.map { FieldValue(fieldID: $0.id, value: .text("Word")) }), asOf: clock.withLock { $0 })
        let uploads = await metadata.loadTransferMetrics()?.operations["upload"]?.requests ?? 0
        clock.withLock { $0 = $0.addingTimeInterval(5) }
        #expect(await service.finishLocalChanges())
        #expect((await metadata.loadTransferMetrics()?.operations["upload"]?.requests ?? 0) > uploads)
        await service.stop()
    }

    /// iOS's long processing task is requested only while work remains.
    @Test func backgroundProcessingIsNeededOnlyWhileWorkRemains() async throws {
        let (repository, directory) = try await energyFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = QuietTransport()
        let service = OfflineFirstSyncService(
            repository: repository, adapter: SQLiteLibrarySyncAdapter(repository: repository), transport: transport,
            metadataStore: SyncMetadataStore(directory: directory.appendingPathComponent("library-sync")),
            timing: SyncTiming(now: { .now }, sleep: { _, reason in
                if reason == .recoveryPoll || reason == .activityPoll { throw CancellationError() }
                try await Task.sleep(for: .seconds(86_400))
            }), backupURL: { directory.appendingPathComponent("backup.sqlite") })
        #expect(await service.needsBackgroundProcessing(), "Unknown before the service starts")
        await service.start()
        _ = await service.finishLocalChanges()
        #expect(!(await service.needsBackgroundProcessing()), "Nothing queued, unsent, or retrying")
        // A committed change not yet sent.
        let type = try #require(try await repository.loadItemTypes().itemTypes.first)
        _ = try await repository.createItem(Item(itemTypeID: type.id,
            fields: type.fields.map { FieldValue(fieldID: $0.id, value: .text("Word")) }), asOf: .now)
        #expect(await service.needsBackgroundProcessing())
        #expect(await service.finishLocalChanges())
        #expect(!(await service.needsBackgroundProcessing()))
        // A CloudKit retry deadline still needs another attempt.
        await transport.setThrottling(true)
        _ = await service.synchronizeInBackground(includeMedia: false)
        #expect(await service.needsBackgroundProcessing())
        await service.stop()
    }

    /// With the production 60-second diagnostics interval, a CloudKit
    /// throttle inside the window after a save is written at once. A process
    /// that iOS ends without `stop()` relaunches into CloudKit's deadline.
    @Test func aThrottleInsideTheDiagnosticsWindowIsSavedAtOnceAndHonoredAfterRelaunch() async throws {
        let (repository, directory) = try await energyFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let clock = OSAllocatedUnfairLock(initialState: start)
        let transport = QuietTransport()
        let metadataDirectory = directory.appendingPathComponent("library-sync")
        func makeService() -> OfflineFirstSyncService {
            OfflineFirstSyncService(
                repository: repository, adapter: SQLiteLibrarySyncAdapter(repository: repository), transport: transport,
                metadataStore: SyncMetadataStore(directory: metadataDirectory),
                timing: SyncTiming(now: { clock.withLock { $0 } }, sleep: { _, reason in
                    if reason == .recoveryPoll || reason == .activityPoll { throw CancellationError() }
                    try await Task.sleep(for: .seconds(86_400))
                }), pacing: .standard, diagnosticsSaveInterval: 60,
                backupURL: { directory.appendingPathComponent("backup.sqlite") })
        }
        @Sendable func saved() async -> SyncTransferMetrics? {
            await SyncMetadataStore(directory: metadataDirectory).loadTransferMetrics()
        }
        let first = makeService()
        await first.start()
        try await waitUntil { await saved() != nil }
        #expect(await saved()?.cloudRetryUntil == nil)

        // Ten seconds later, inside the window, CloudKit throttles a read.
        clock.withLock { $0 = start.addingTimeInterval(10) }
        await transport.setThrottling(true)
        await first.synchronizeAndWait()
        let throttledFetches = await transport.fetches
        guard case let .waitingForCloud(deadline) = await first.status() else {
            Issue.record("The throttle must set CloudKit's deadline")
            return
        }
        #expect(deadline >= start.addingTimeInterval(130))
        try await waitUntil { await saved()?.cloudRetryUntil == deadline }

        // iOS ends the process: no `stop()`, so nothing else is saved.
        clock.withLock { $0 = start.addingTimeInterval(40) }
        let relaunched = makeService()
        await relaunched.start()
        await relaunched.synchronizeAndWait()
        #expect(await transport.fetches == throttledFetches, "No request before CloudKit's saved deadline")
        guard case let .waitingForCloud(retryAt) = await relaunched.status() else {
            Issue.record("The relaunched service must report the saved deadline")
            return
        }
        #expect(retryAt == deadline)

        await transport.setThrottling(false)
        clock.withLock { $0 = deadline }
        await relaunched.synchronizeAndWait()
        #expect(await transport.fetches == throttledFetches + 1)
        await relaunched.stop()
        await first.stop()
    }
}

struct WidgetPublicationTests {
    @Test func onlyAVisibleChangeNeedsATimelineReload() {
        let deck = DueWidgetDeckSummary(id: UUID(), name: "Japanese", dueCount: 3, nextDueAt: nil)
        let snapshot = DueWidgetSnapshot(totalDueCount: 3, nextDueAt: nil, decks: [deck], updatedAt: .now)
        let later = DueWidgetSnapshot(totalDueCount: 3, nextDueAt: nil, decks: [deck],
                                      updatedAt: .now.addingTimeInterval(600))
        #expect(snapshot.hasSameDisplay(as: later))
        #expect(!snapshot.hasSameDisplay(as: DueWidgetSnapshot(totalDueCount: 2, nextDueAt: nil, decks: [deck])))
        #expect(!snapshot.hasSameDisplay(as: DueWidgetSnapshot(totalDueCount: 3, nextDueAt: .now, decks: [deck])))
        #expect(!snapshot.hasSameDisplay(as: DueWidgetSnapshot(totalDueCount: 3, nextDueAt: nil, decks: [])))
    }
}

/// Bytes this process has written to disk, as the kernel accounts them.
private func diskBytesWritten() -> UInt64 {
    var usage = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    return result == 0 ? usage.ri_diskio_byteswritten : 0
}

/// Measurement only (run alone, not in parallel):
/// `NEOANKI_SYNC_ENERGY_MEASURE=1 swift test --filter largeLibrarySyncCycleCost`
struct SyncEnergyMeasurement {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEOANKI_SYNC_ENERGY_MEASURE"] != nil))
    func largeLibrarySyncCycleCost() async throws {
        let root = TestTemporaryDirectory.url.appendingPathComponent("sync-measure-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        // 50,000 cards and 200,000 reviews already accepted by iCloud, with
        // payload sizes like the production JSON records.
        var baseline: [String: SyncRecordEnvelope] = [:]
        for index in 0..<250_000 {
            let isCard = index < 50_000
            let id = UUID().uuidString
            let body = Data("{\"id\":\"\(id)\",\"index\":\(index),\"state\":\"review\"}".utf8)
                + Data(repeating: UInt8(index % 251), count: isCard ? 360 : 200)
            let record = SyncRecordEnvelope(id: id, resourceKind: isCard ? "card" : "review", revision: 1,
                deviceID: "mac", order: Int64(index), isTombstone: false, payload: body)
            baseline[record.syncKey] = record
        }
        let legacy = SyncMetadata(deviceID: "mac", outboundCursor: 250_000, pendingOutbound: [],
            serverBaseline: baseline, didCreateInitialBackup: true, didCompleteInitialMerge: true)
        let cards = baseline.values.filter { $0.resourceKind == "card" }.prefix(10).map { $0 }

        func measure(_ format: SyncMetadataStore.Format) async throws -> String {
            let directory = root.appendingPathComponent("\(format)")
            try SyncMetadataStore.writeLegacyPropertyList(legacy, in: directory)
            let fileBytes = try FileManager.default.attributesOfItem(
                atPath: directory.appendingPathComponent("cloud-sync-metadata.plist").path)[.size] as? Int ?? 0
            let logical = OSAllocatedUnfairLock(initialState: 0)
            let store = SyncMetadataStore(directory: directory, format: format,
                                          observeWrite: { write in logical.withLock { $0 += write.bytes } })
            var clock = ContinuousClock.now
            let migrationDisk = diskBytesWritten()
            _ = try await store.load()
            let migration = ContinuousClock.now - clock
            let migrationWritten = diskBytesWritten() - migrationDisk
            logical.withLock { $0 = 0 }
            let cycles = 5
            let disk = diskBytesWritten()
            clock = .now
            for cycle in 0..<cycles {
                // One review: queue the review and its card, send, acknowledge.
                let base = Int64(300_000 + cycle * 2)
                let review = SyncRecordEnvelope(id: UUID().uuidString, resourceKind: "review", revision: 1,
                    deviceID: "mac", order: base, isTombstone: false, payload: Data(repeating: 7, count: 240))
                let card = SyncRecordEnvelope(id: cards[cycle].id, resourceKind: "card", revision: 2,
                    deviceID: "mac", order: base + 1, isTombstone: false, payload: Data(repeating: 8, count: 400))
                try await store.appendOutgoing([review, card], cursor: base + 1)
                try await store.beginUpload([review, card])
                try await store.acknowledge([review, card], outgoing: [review, card])
                await store.endUpload([review, card])
                // Another device's review arrives and is applied.
                let incoming = SyncRecordEnvelope(id: UUID().uuidString, resourceKind: "review", revision: 1,
                    deviceID: "phone", order: base, isTombstone: false, payload: Data(repeating: 9, count: 240))
                try await store.receiveZonePage([incoming], token: Data([UInt8(cycle)]))
                _ = try await store.completeIncoming([incoming], metadata: try await store.load())
            }
            let cycleTime = (ContinuousClock.now - clock) / cycles
            let cycleDisk = (diskBytesWritten() - disk) / UInt64(cycles)
            let cycleLogical = logical.withLock { $0 } / cycles
            let reads = await store.fullReads
            clock = .now
            for _ in 0..<100 { _ = try await store.queueSummary(); _ = try await store.load() }
            let statusTime = (ContinuousClock.now - clock) / 100
            let statusReads = await store.fullReads - reads
            return "\(format): legacy file \(fileBytes) B; first open \(migration) writing \(migrationWritten) B; "
                + "per review cycle \(cycleLogical) B encoded, \(cycleDisk) B disk, \(cycleTime); "
                + "per status query \(statusTime), \(statusReads) full reads in 100 queries"
        }
        print("SYNC_ENERGY_MEASURE " + (try await measure(.propertyList)))
        print("SYNC_ENERGY_MEASURE " + (try await measure(.indexed)))
    }
}
