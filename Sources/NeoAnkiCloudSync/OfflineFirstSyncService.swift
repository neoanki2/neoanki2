import CloudKit
import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Network

/// The scheduler is replaceable inside tests so debounce/recovery contracts can
/// advance virtual time without turning a busy CI runner into a latency failure.
struct SyncTiming: Sendable {
    enum Reason: Sendable, Equatable {
        case localChange(cursor: Int64)
        case recoveryPoll
        case activityPoll
        case retry
        /// Bulk CloudKit work waits for the shared request budget.
        case pacing
    }

    let now: @Sendable () -> Date
    let sleep: @Sendable (Duration, Reason) async throws -> Void
    var didFinishSynchronization: @Sendable () -> Void = {}

    static let continuous = SyncTiming(now: { .now }, sleep: { duration, _ in try await Task.sleep(for: duration) })
}

/// Coordinates a local-authoritative repository and an independent CloudKit
/// transport. Transport failure changes status but never prevents local work.
public actor OfflineFirstSyncService: SyncService {
    private let repository: any LibraryChangePersisting
    private let adapter: any LibrarySyncAdapter
    private let transport: any CloudSyncTransport
    private let metadataStore: SyncMetadataStore
    private let statistics: StatisticsSyncService?
    private let knownWords: VocabularyJudgmentSyncService?
    private let learningTime: LearningTimeSyncService?
    private let backupURL: @Sendable () -> URL
    private let recoveryPollInterval: Duration
    private let inactiveRecoveryPollInterval: Duration?
    private let timing: SyncTiming
    private let timingUsesSystemNetwork: Bool
    private var currentStatus: SyncStatus = .offline
    private var currentIssues: [SyncIssue] = []
    private enum Work: Hashable, CaseIterable {
        case upload, download, media, statistics, learningTime, knownWords

        var usesLibraryTransport: Bool { self == .upload || self == .download || self == .media }

        /// Library work that may probe CloudKit after a throttle, in rotation.
        /// Activity zones are not urgent: they wait until recovery finishes.
        static let probeOrder: [Work] = [.upload, .download, .media]
    }

    /// A relaunch restores at most this much of the saved throttle streak.
    /// 1.0.371 also counted activity-zone throttles in the streak and can have
    /// saved a 15-minute bulk hold that no longer reflects the library. The
    /// saved CloudKit deadline is still honored exactly, and real library
    /// throttles rebuild the backoff within a few episodes.
    static let restoredThrottleStreakLimit = 3

    private struct Waiter {
        let work: Set<Work>
        let continuation: CheckedContinuation<Void, Never>
    }

    private var workers: [Work: Task<Void, Never>] = [:]
    private var requested: Set<Work> = []
    private var completionWaiters: [UUID: Waiter] = [:]
    private var retryUntil: [Work: Date] = [:]
    private var retryTasks: [Work: Task<Void, Never>] = [:]
    private var retryAttempts: [Work: Int] = [:]
    private var cloudRetryUntil: Date?
    private var cloudRetryTask: Task<Void, Never>?
    private var cloudProbe: Work?
    private var nextCloudProbe = 0
    /// Consecutive throttles of each activity zone. They back off on their
    /// own and never extend the library's bulk hold.
    private var activityThrottles: [Work: Int] = [:]
    private var failures: [Work: SyncStatus] = [:]
    private var failedWork: Set<Work> = []
    private var appliedGenerations: [Work: Int] = [:]
    private var automaticSyncTask: Task<Void, Never>?
    private var activityPollTask: Task<Void, Never>?
    private var localChangeMonitor: Task<Void, Never>?
    private var knownWordsMonitor: Task<Void, Never>?
    private var learningTimeMonitor: Task<Void, Never>?
    private var localSyncTask: Task<Void, Never>?
    private var networkMonitor: NWPathMonitor?
    private var networkAvailable: Bool?
    private var foreground = true
    private var isStarted = false
    private let libraryChangeEvents = SyncLibraryChanges()
    private var preparation: Task<Void, any Error>?
    private var localWork: Task<Void, Never>?
    private var transportStarted = false
    private var libraryReady = false
    private var didFetchLibrary = false
    private var lifecycle = 0
    // Shared CloudKit request budget and device-local transfer metrics.
    private var pacer: CloudRequestPacer
    private var metrics: SyncTransferMetrics
    private var metricsLoaded = false
    private var metricsDirty = false
    private var metricsSave: Task<Void, Never>?
    /// Minimum time between routine diagnostics writes. Pacing changes
    /// (CloudKit deadlines, holds, and streaks) are always saved at once.
    private let diagnosticsSaveInterval: TimeInterval
    private var lastMetricsSave: Date?
    private var savedPacing: PacingCheckpoint?
    private struct PacingCheckpoint: Equatable {
        let cloudRetryUntil: Date?
        let bulkHoldUntil: Date?
        let throttleStreak: Int
    }
    /// The activity-zone safety-net poll doubles while it finds nothing, up
    /// to `idleActivityPollLimit`. Pushes, local commits, activation, and
    /// Sync Now restore the base interval.
    static let activityPollInterval: Duration = .seconds(30)
    static let idleActivityPollLimit: Duration = .seconds(300)
    private var activityPollDelay: Duration = OfflineFirstSyncService.activityPollInterval
    private var pacingWakes: [Work: (deadline: Date, task: Task<Void, Never>)] = [:]
    private var admittedRequests: [Work: Int] = [:]
    private var currentOperation: [Work: CloudOperationKind] = [:]
    private var currentClass: [Work: CloudRequestClass] = [:]
    private var prefetchedMedia: Set<String> = []
    private var commitTimes: [(cursor: Int64, at: Date)] = []

    public init(
        repository: any LibraryChangePersisting,
        adapter: any LibrarySyncAdapter,
        transport: any CloudSyncTransport,
        metadataStore: SyncMetadataStore,
        learningTime: LearningTimeSyncService? = nil,
        statistics: StatisticsSyncService? = nil,
        knownWords: VocabularyJudgmentSyncService? = nil,
        recoveryPollInterval: Duration = .seconds(3),
        inactiveRecoveryPollInterval: Duration? = nil,
        backupURL: @escaping @Sendable () -> URL
    ) {
        self.repository = repository
        self.adapter = adapter
        self.transport = transport
        self.metadataStore = metadataStore
        self.learningTime = learningTime
        self.statistics = statistics
        self.knownWords = knownWords
        self.backupURL = backupURL
        self.recoveryPollInterval = recoveryPollInterval
        self.inactiveRecoveryPollInterval = inactiveRecoveryPollInterval
        self.timing = .continuous
        self.timingUsesSystemNetwork = true
        self.diagnosticsSaveInterval = 60
        self.pacer = CloudRequestPacer(policy: .standard)
        self.metrics = SyncTransferMetrics(since: .now)
    }

    /// Internal scheduling seam; production callers retain the public initializer.
    init(
        repository: any LibraryChangePersisting,
        adapter: any LibrarySyncAdapter,
        transport: any CloudSyncTransport,
        metadataStore: SyncMetadataStore,
        recoveryPollInterval: Duration = .seconds(3),
        inactiveRecoveryPollInterval: Duration? = nil,
        timing: SyncTiming,
        pacing: CloudRequestPacingPolicy = .unlimited,
        statistics: StatisticsSyncService? = nil,
        learningTime: LearningTimeSyncService? = nil,
        knownWords: VocabularyJudgmentSyncService? = nil,
        diagnosticsSaveInterval: TimeInterval = 0,
        backupURL: @escaping @Sendable () -> URL
    ) {
        self.repository = repository
        self.adapter = adapter
        self.transport = transport
        self.metadataStore = metadataStore
        self.learningTime = learningTime
        self.statistics = statistics
        self.knownWords = knownWords
        self.backupURL = backupURL
        self.recoveryPollInterval = recoveryPollInterval
        self.inactiveRecoveryPollInterval = inactiveRecoveryPollInterval
        self.timing = timing
        self.timingUsesSystemNetwork = false
        self.diagnosticsSaveInterval = diagnosticsSaveInterval
        self.pacer = CloudRequestPacer(policy: pacing)
        self.metrics = SyncTransferMetrics(since: timing.now())
    }

    public func start() async {
        await startMonitoring()
        guard isStarted else { return }
        request(.upload, .download, .media, .statistics, .learningTime, .knownWords)
        await wait(for: [.upload, .download])
    }

    private func startMonitoring() async {
        let generation = lifecycle
        if !isStarted {
            isStarted = true
            await restoreTransferMetrics()
            guard generation == lifecycle else { return }
            let stream = await repository.changeNotifications()
            guard generation == lifecycle else { return }
            localChangeMonitor = Task { [weak self] in
                for await cursor in stream {
                    guard !Task.isCancelled else { return }
                    await self?.scheduleLocalSync(after: cursor)
                }
            }
            if let knownWords {
                let changes = await knownWords.committedChanges()
                guard generation == lifecycle else { return }
                knownWordsMonitor = Task { [weak self] in
                    for await _ in changes {
                        guard !Task.isCancelled else { return }
                        await self?.localActivityCommitted(.knownWords)
                    }
                }
            }
            if let learningTime {
                let changes = await learningTime.committedChanges()
                guard generation == lifecycle else { return }
                learningTimeMonitor = Task { [weak self] in
                    for await _ in changes {
                        guard !Task.isCancelled else { return }
                        await self?.localActivityCommitted(.learningTime)
                    }
                }
            }
            if timingUsesSystemNetwork { monitorConnectivity() }
            configurePollTimers()
        }
    }

    public func setForeground(_ foreground: Bool) async {
        guard self.foreground != foreground else { return }
        self.foreground = foreground
        if foreground { activityPollDelay = Self.activityPollInterval }
        // Leaving the foreground saves diagnostics a suspended app could lose.
        else { persistTransferMetrics(force: true) }
        configurePollTimers()
        if foreground, isStarted { request(.download, .upload, .media, .statistics, .learningTime, .knownWords) }
    }

    public func receiveRemoteChanges(_ scope: SyncRemoteScope) async -> SyncRemoteResult {
        let generation = lifecycle
        await startMonitoring()
        guard generation == lifecycle, isStarted, !Task.isCancelled else { return .noData }
        let work: Work = switch scope {
        case .library: .download
        case .statistics: .statistics
        case .learningTime: .learningTime
        case .knownWords: .knownWords
        }
        let before = appliedGenerations[work, default: 0]
        if work != .download { resetActivityPoll() }
        request(work)
        await wait(for: [work])
        guard generation == lifecycle, !Task.isCancelled else { return .noData }
        if appliedGenerations[work, default: 0] > before { return .changed }
        return failedWork.contains(work) ? .failed : .noData
    }

    public func synchronize() async {
        resetActivityPoll()
        let core: Set<Work> = [.upload, .download]
        let alreadyRunning = core.contains { workers[$0] != nil }
        request(.upload, .download, .media, .statistics, .learningTime, .knownWords)
        if !alreadyRunning { await wait(for: Set(Work.allCases)) }
    }

    public func synchronizeAndWait() async {
        resetActivityPoll()
        request(.upload, .download, .media, .statistics, .learningTime, .knownWords)
        await wait(for: Set(Work.allCases))
    }

    public func synchronizeInBackground(includeMedia: Bool) async -> Bool {
        let generation = lifecycle
        await startMonitoring()
        guard generation == lifecycle, isStarted, !Task.isCancelled else { return false }
        // A short iOS wake waits for review data and library records. The
        // processing task can also wait for the separate attachment queue.
        var work: Set<Work> = [.upload, .download, .statistics, .learningTime, .knownWords]
        request(.upload, .download, .statistics, .learningTime, .knownWords)
        if includeMedia {
            work.insert(.media)
            request(.media)
        }
        await wait(for: work)
        // iOS may suspend the process as soon as this wake returns.
        await flushTransferMetrics()
        let now = timing.now()
        return generation == lifecycle && !Task.isCancelled && failedWork.isDisjoint(with: work)
            && cloudRetryUntil == nil
            && work.allSatisfy { retryUntil[$0].map { $0 <= now } ?? true }
    }

    /// Called as the app leaves the foreground. iOS suspends the process when
    /// the caller's background time ends, and no retry timer or local-change
    /// window can fire while it is suspended. So this sends every committed
    /// library change now and keeps waiting through CloudKit's retry deadline,
    /// a failure backoff, or a recovery probe until nothing committed remains
    /// unsent. Zone reads are not requested and are never waited for.
    /// Cancellation (the caller's expiration) ends the wait, not the work.
    public func finishLocalChanges() async -> Bool {
        let generation = lifecycle
        await startMonitoring()
        guard generation == lifecycle, isStarted, !Task.isCancelled else { return false }
        let finished = await sendCommittedChanges(generation: generation)
        // iOS may suspend the process as soon as this returns, on any path.
        await flushTransferMetrics()
        return finished
    }

    private func sendCommittedChanges(generation: Int) async -> Bool {
        func live() -> Bool { generation == lifecycle && !Task.isCancelled }
        // The window only batches edits in the foreground; nothing else is coming.
        localSyncTask?.cancel()
        localSyncTask = nil
        // An ordinary failure's backoff would outlast the background time.
        // Try once now; a new failure schedules its backoff again. CloudKit's
        // own retry deadline is still honored below.
        if retryAttempts[.upload] != nil, retryUntil[.upload] != nil {
            retryUntil[.upload] = nil
            retryTasks.removeValue(forKey: .upload)?.cancel()
        }
        preferUploadProbe()
        request(.upload)
        // Activity zones carry the same grades. They run alongside the upload
        // and never ahead of it.
        request(.statistics, .learningTime, .knownWords)
        var idlePasses = 0
        while true {
            await wait(for: [.upload])
            guard live(), let unsent = await unsentLibraryChanges(), live() else { return false }
            if unsent == 0 { break }
            if workers[.upload] != nil { continue }
            let now = timing.now()
            let blockers = [cloudRetryUntil, retryUntil[.upload], pacingWakes[.upload]?.deadline]
                .compactMap { $0 }.filter { $0 > now }
            if let deadline = blockers.max() {
                do { try await timing.sleep(.seconds(deadline.timeIntervalSince(now)), .retry) }
                catch { return false }
                guard live() else { return false }
                idlePasses = 0
            } else if cloudRetryUntil != nil, workers.keys.contains(where: { $0 != .upload }) {
                // Recovery sends one probe at a time.
                await wait(for: Set(workers.keys))
                guard live() else { return false }
                idlePasses = 0
            } else {
                // A failure with no retry scheduled (for example, no iCloud
                // account) cannot succeed in the background.
                if failedWork.contains(.upload), retryUntil[.upload] == nil, cloudRetryUntil == nil { return false }
                idlePasses += 1
                if idlePasses > 2 { return false }
            }
            preferUploadProbe()
            request(.upload)
        }
        await wait(for: [.statistics, .learningTime, .knownWords])
        return live()
    }

    /// iOS grants a long processing task rarely and wakes the app for it.
    /// It is worth requesting only when work remains: queued or unsent
    /// library changes, attachments in either direction, staged changes not
    /// yet applied, or work that is running, requested, failed, or waiting
    /// for a retry (including an activity zone's). Any doubt answers `true`.
    /// Downloads of changes not yet fetched do not depend on it: the hourly
    /// app refresh, pushes, and activation all read the zones.
    public func needsBackgroundProcessing() async -> Bool {
        guard isStarted, let summary = try? await metadataStore.queueSummary(),
              let cursor = try? await repository.currentChangeCursor() else { return true }
        let queued = summary.depth.total > 0 || summary.depth.awaitingConfirmation > 0
            || cursor > summary.outboundCursor
        let unfinished = !workers.isEmpty || !requested.isEmpty || !failedWork.isEmpty
            || cloudRetryUntil != nil || !retryUntil.isEmpty || !pacingWakes.isEmpty
        return queued || unfinished
    }

    /// The next recovery probe should send local changes, not read the zone.
    private func preferUploadProbe() {
        guard cloudRetryUntil != nil, let index = Work.probeOrder.firstIndex(of: .upload) else { return }
        nextCloudProbe = index
    }

    /// Library records committed locally but not yet acknowledged by CloudKit.
    /// Attachments use their own queue when the transport separates them.
    private func unsentLibraryChanges() async -> Int? {
        guard let metadata = try? await metadataStore.load(),
              let highWater = try? await repository.currentChangeCursor() else { return nil }
        let separatesMedia = transport is any IncrementalLibraryTransport
        let queued = (metadata.pendingOutbound ?? []).filter { !separatesMedia || !$0.isMedia }.count
        return queued + (highWater > metadata.outboundCursor ? 1 : 0)
    }

    private func wait(for work: Set<Work>) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || work.allSatisfy({ workers[$0] == nil }) { continuation.resume() }
                else { completionWaiters[id] = Waiter(work: work, continuation: continuation) }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) { completionWaiters.removeValue(forKey: id)?.continuation.resume() }

    private func finishWaiters() {
        let completed = completionWaiters.filter { _, waiter in
            waiter.work.allSatisfy { workers[$0] == nil }
        }
        for id in completed.keys { cancelWaiter(id) }
    }

    private func configurePollTimers() {
        automaticSyncTask?.cancel()
        automaticSyncTask = nil
        configureActivityPoll()
        guard isStarted else { return }
        let scheduler = timing
        if let interval = foreground ? recoveryPollInterval : inactiveRecoveryPollInterval {
            automaticSyncTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await scheduler.sleep(interval, .recoveryPoll) }
                    catch { return }
                    await self?.pollLibrary()
                }
            }
        }
    }

    /// The activity zones have their own pushes. This foreground poll only
    /// recovers missed ones, so it slows down while it finds nothing.
    private func configureActivityPoll() {
        activityPollTask?.cancel()
        activityPollTask = nil
        guard isStarted, foreground, statistics != nil || learningTime != nil || knownWords != nil else { return }
        let scheduler = timing
        activityPollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = await self?.activityPollDelay else { return }
                do { try await scheduler.sleep(delay, .activityPoll) }
                catch { return }
                guard !Task.isCancelled else { return }
                await self?.pollActivity()
            }
        }
    }

    private func resetActivityPoll() {
        guard activityPollDelay != Self.activityPollInterval else { return }
        activityPollDelay = Self.activityPollInterval
        configureActivityPoll()
    }

    /// A committed Known Words or learning-time change is sent at once and,
    /// like a library commit, restores the 30-second activity poll.
    private func localActivityCommitted(_ work: Work) {
        resetActivityPoll()
        request(work)
    }

    private func pollLibrary() {
        guard !Task.isCancelled, workers[.download] == nil else { return }
        request(.download)
    }

    private func pollActivity() async {
        guard foreground else { return }
        let zones: Set<Work> = [.statistics, .learningTime, .knownWords]
        func applied() -> Int { zones.reduce(0) { $0 + appliedGenerations[$1, default: 0] } }
        let before = applied()
        request(.statistics, .learningTime, .knownWords)
        await wait(for: zones)
        guard !Task.isCancelled else { return }
        activityPollDelay = applied() > before ? Self.activityPollInterval
            : min(activityPollDelay * 2, Self.idleActivityPollLimit)
    }

    private func monitorConnectivity() {
        let monitor = NWPathMonitor()
        networkMonitor = monitor
        let generation = lifecycle
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { await self?.connectivityChanged(available, generation: generation) }
        }
        monitor.start(queue: DispatchQueue(label: "com.neoanki2.sync.network"))
    }

    private func connectivityChanged(_ available: Bool, generation: Int) {
        guard generation == lifecycle else { return }
        let reconnected = networkAvailable == false && available
        networkAvailable = available
        if reconnected, foreground {
            for work in Work.allCases where retryAttempts[work] != nil {
                retryUntil[work] = nil
            }
            request(.download, .upload, .media, .statistics, .learningTime, .knownWords)
        }
    }

    private func request(_ work: Work...) {
        for operation in work {
            if (operation == .statistics && statistics == nil)
                || (operation == .knownWords && knownWords == nil)
                || (operation == .learningTime && learningTime == nil) { continue }
            if operation == .media && !(transport is any IncrementalLibraryTransport) { continue }
            requested.insert(operation)
        }
        startRequestedWork()
    }

    private func startRequestedWork() {
        let now = timing.now()
        let recovering = cloudRetryUntil != nil
        let allWork = Work.allCases
        if recovering {
            guard cloudRetryUntil.map({ $0 <= now }) == true, workers.isEmpty else { return }
        }
        if recovering {
            // Only library work proves CloudKit is accepting requests again.
            // If just activity work is waiting, a zone read is the probe.
            let probes = Work.probeOrder
            let ready = probes.filter { requested.contains($0) && retryUntil[$0].map { $0 <= now } ?? true }
            if ready.isEmpty, requested.contains(where: { !$0.usesLibraryTransport }) {
                requested.insert(.download)
            }
            for step in probes.indices {
                let index = (step + nextCloudProbe) % probes.count
                let operation = probes[index]
                guard requested.contains(operation), workers[operation] == nil else { continue }
                if let deadline = retryUntil[operation], deadline > now { continue }
                let generation = lifecycle
                cloudProbe = operation
                nextCloudProbe = (index + 1) % probes.count
                workers[operation] = Task { [weak self] in await self?.run(operation, generation: generation) }
                break
            }
        } else {
            for operation in allWork {
                guard requested.contains(operation), workers[operation] == nil else { continue }
                if let deadline = retryUntil[operation], deadline > now { continue }
                let generation = lifecycle
                workers[operation] = Task { [weak self] in await self?.run(operation, generation: generation) }
            }
        }
        if workers[.download] != nil || workers[.upload] != nil || cloudProbe != nil { refreshStatus() }
    }

    private func run(_ work: Work, generation: Int) async {
        while generation == lifecycle && requested.contains(work) {
            if let deadline = cloudRetryUntil, deadline > timing.now() || cloudProbe != work { break }
            if let deadline = retryUntil[work], deadline > timing.now() { break }
            requested.remove(work)
            admittedRequests[work] = nil
            currentOperation[work] = nil
            currentClass[work] = nil
            do {
                if work.usesLibraryTransport { try await prepareLibrary(generation: generation) }
                try checkLifecycle(generation)
                if let deadline = cloudRetryUntil, deadline > timing.now() || cloudProbe != work {
                    requested.insert(work)
                    break
                }
                switch work {
                case .upload: try await uploadLibrary(generation: generation)
                case .download: try await downloadLibrary(generation: generation)
                case .media: try await transferMedia(generation: generation)
                // Activity zones are the lowest priority: they share the bulk
                // budget and wait out any bulk hold.
                case .statistics:
                    if try admit(1, .bulk, .statistics, for: work),
                       try await statistics?.synchronize() == true { appliedGenerations[work, default: 0] += 1 }
                case .knownWords:
                    if try admit(1, .bulk, .knownWords, for: work),
                       try await knownWords?.synchronize() == true { appliedGenerations[work, default: 0] += 1 }
                case .learningTime:
                    if try admit(1, .bulk, .learningTime, for: work),
                       try await learningTime?.synchronize() == true { appliedGenerations[work, default: 0] += 1 }
                }
                try checkLifecycle(generation)
                failures[work] = nil
                failedWork.remove(work)
                retryAttempts[work] = nil
                if retryUntil[work].map({ $0 <= timing.now() }) ?? true {
                    retryUntil[work] = nil
                    retryTasks.removeValue(forKey: work)?.cancel()
                }
                let identifier = failureID(for: work)
                let updatedIssues = try await metadataStore.updateIssues {
                    $0.removeAll { $0.resourceID == identifier && $0.conflictCopy == nil }
                }
                try checkLifecycle(generation)
                currentIssues = updatedIssues
                let madeRequests = admittedRequests[work, default: 0]
                if madeRequests > 0 {
                    if work.usesLibraryTransport { pacer.recordSuccess(1) } else { activityThrottles[work] = nil }
                }
                // A probe postponed by the bulk budget proved nothing about
                // CloudKit. Keep the deadline until a request succeeds.
                if cloudProbe == work, madeRequests > 0, cloudRetryUntil.map({ $0 <= timing.now() }) == true {
                    cloudProbe = nil
                    cloudRetryUntil = nil
                    cloudRetryTask?.cancel()
                    cloudRetryTask = nil
                    checkpointPacing()
                    startRequestedWork()
                }
            } catch is CancellationError {
                guard generation == lifecycle else { return }
                requested.remove(work)
                break
            } catch is CloudRetryPending {
                // Resumes with the other queued work when the deadline passes.
                guard generation == lifecycle else { return }
                requested.insert(work)
                break
            } catch {
                guard generation == lifecycle else { return }
                requested.remove(work)
                await preserveFailure(error, for: work, generation: generation)
                break
            }
        }
        guard generation == lifecycle else { return }
        workers[work] = nil
        if cloudProbe == work { cloudProbe = nil }
        persistTransferMetrics()
        startRequestedWork()
        refreshStatus()
        finishWaiters()
        if work == .download || work == .upload { timing.didFinishSynchronization() }
    }

    private func refreshStatus() {
        if let deadline = cloudRetryUntil {
            currentStatus = deadline > timing.now() ? .waitingForCloud(retryAt: deadline) : .syncing
        } else if let failure = failures[.download] ?? failures[.upload] {
            currentStatus = failure
        } else if !currentIssues.isEmpty {
            currentStatus = .needsAttention(issueCount: currentIssues.count)
        } else if workers[.download] != nil || workers[.upload] != nil || workers[.media] != nil {
            currentStatus = .syncing
        } else {
            currentStatus = .current(lastSync: timing.now())
        }
    }

    private func prepareLibrary(generation: Int) async throws {
        guard !libraryReady else { return }
        if let preparation { return try await preparation.value }
        let task = Task { try await self.prepareLibraryOnce(generation: generation) }
        preparation = task
        defer { if generation == lifecycle { preparation = nil } }
        try await task.value
    }

    private func prepareLibraryOnce(generation: Int) async throws {
        await restoreTransferMetrics()
        try checkLifecycle(generation)
        if !transportStarted {
            try await transport.start()
            try checkLifecycle(generation)
            transportStarted = true
        }
        var metadata = try await metadataStore.load()
        currentIssues = metadata.issues
        if metadata.didCreateInitialBackup != true {
            let destination = backupURL()
            try await repository.createBackup(at: destination)
            try await repository.verifyBackup(at: destination)
            try checkLifecycle(generation)
            metadata.didCreateInitialBackup = true
            try await metadataStore.save(metadata)
        }
        if metadata.didCompleteInitialMerge != true {
            let incoming = try await transport.fetchPendingChanges()
            try checkLifecycle(generation)
            try await metadataStore.receive(incoming)
            metadata = try await metadataStore.load()
            let recovered = metadata.stagedInbound
            let localCursor = try await repository.currentChangeCursor()
            try await consumeIncoming(recovered, metadata: &metadata)
            try checkLifecycle(generation)
            metadata.outboundCursor = localCursor
            metadata.issues = currentIssues
            _ = try await metadataStore.completeIncoming(recovered, metadata: metadata)
            if !recovered.isEmpty {
                appliedGenerations[.download, default: 0] += 1
                await libraryChangeEvents.publish()
            }
        }
        libraryReady = true
        // Changes staged before the last quit apply before any CloudKit read.
        await applyReadyInbound(generation: generation)
        try checkLifecycle(generation)
    }

    /// Applies remote changes already staged on this device. This is local
    /// work: conflict replacements staged by an upload and pages left from an
    /// earlier launch must not wait for a CloudKit-throttled zone read.
    /// Records still awaiting a confirmation read stay staged. A failure here
    /// is left for the zone read to report, so it never fails the caller.
    private func applyReadyInbound(generation: Int) async {
        guard transport is any IncrementalLibraryTransport,
              let metadata = try? await metadataStore.load() else { return }
        let confirming = metadata.inboundNeedingConfirmation ?? []
        guard metadata.stagedInbound.contains(where: { !$0.isMedia && !confirming.contains($0.syncKey) }) else { return }
        try? await withLocalWork(generation: generation) {
            try await self.applyInbox(generation: generation, allowMissingDependencies: true)
        }
    }

    public func libraryChanges() async -> AsyncStream<Void> { await libraryChangeEvents.stream() }

    public func prioritizeMedia(in scope: DeckScope?) async {
        await (adapter as? any MediaSyncAdapter)?.prioritizeMedia(in: scope)
    }

    private func scheduleLocalSync(after cursor: Int64) {
        resetActivityPoll()
        // Review delivery latency starts at the commit, not at staging.
        if commitTimes.count < SyncTransferMetrics.pendingReviewLimit { commitTimes.append((cursor, timing.now())) }
        guard localSyncTask == nil else { return }
        let generation = lifecycle
        let scheduler = timing
        // Start one bounded window at the first commit. Continuous edits
        // must not keep moving the deadline or cancel a running upload.
        localSyncTask = Task { [weak self] in
            do { try await scheduler.sleep(.milliseconds(250), .localChange(cursor: cursor)) }
            catch { return }
            await self?.localWindowElapsed(generation: generation)
        }
    }

    private func localWindowElapsed(generation: Int) {
        guard generation == lifecycle else { return }
        localSyncTask = nil
        request(.upload, .statistics)
    }

    private func withLocalWork(
        generation: Int, _ action: @Sendable @escaping () async throws -> Void
    ) async throws {
        let previous = localWork
        let next = Task {
            await previous?.value
            try self.checkLifecycle(generation)
            try await action()
        }
        localWork = Task { _ = await next.result }
        try await next.value
    }

    private func stageLocalChanges(generation: Int) async throws {
        let metadata = try await metadataStore.load()
        let highWater = try await repository.currentChangeCursor()
        guard highWater > metadata.outboundCursor else { return }
        var latest: [String: LibraryChange] = [:]
        var cursor = metadata.outboundCursor
        while cursor < highWater {
            try checkLifecycle(generation)
            let page = try await repository.changes(after: cursor, limit: 1_000).prefix { $0.cursor <= highWater }
            guard let last = page.last else { break }
            for change in page { latest["\(change.resourceType):\(change.resourceID)"] = change }
            cursor = last.cursor
        }
        let changes = latest.values.sorted { $0.cursor < $1.cursor }
        if let mediaAdapter = adapter as? any MediaSyncAdapter,
           transport is any IncrementalLibraryTransport {
            // Only the changed records' accepted versions are read.
            let acknowledged = try await metadataStore.baseline(
                for: Set(changes.lazy.map { "\($0.resourceType):\($0.resourceID)" }))
            let outbound = try await mediaAdapter.encodeForIncrementalSync(changes: changes, deviceID: metadata.deviceID,
                baseline: acknowledged)
            try checkLifecycle(generation)
            try await metadataStore.appendOutgoing(outbound, cursor: cursor)
            recordQueuedReviews(outbound, changes: changes, through: cursor)
        } else {
            let outbound = try await encodeLegacyChanges(changes, metadata: metadata)
            try checkLifecycle(generation)
            try await metadataStore.appendOutgoing(outbound, cursor: cursor)
            recordQueuedReviews(outbound, changes: changes, through: cursor)
        }
    }

    private func recordQueuedReviews(_ outbound: [SyncRecordEnvelope], changes: [LibraryChange], through cursor: Int64) {
        let reviews = outbound.filter(\.isReviewHistory)
        if !reviews.isEmpty {
            let now = timing.now()
            let cursors = Dictionary(changes.map { ("\($0.resourceType):\($0.resourceID)", $0.cursor) },
                                     uniquingKeysWith: max)
            for review in reviews {
                let committed = cursors[review.syncKey].flatMap { changeCursor in
                    commitTimes.first { $0.cursor >= changeCursor }?.at
                }
                metrics.queueReviews([review.syncKey], at: min(committed ?? now, now))
            }
            metricsDirty = true
        }
        commitTimes.removeAll { $0.cursor <= cursor }
    }

    private func encodeLegacyChanges(_ changes: [LibraryChange], metadata: SyncMetadata) async throws -> [SyncRecordEnvelope] {
        guard let mediaAdapter = adapter as? any MediaSyncAdapter else {
            return try await adapter.encode(changes: changes, deviceID: metadata.deviceID)
        }
        let staged = Dictionary(metadata.stagedInbound.filter(\.isMedia).map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest })
        var knownMedia: [String: SyncAssetDescriptor] = [:]
        let media = changes.filter { $0.resourceKind == .media && !$0.isTombstone }
        let acknowledged = try await metadataStore.baseline(for: Set(media.map { "media:\($0.resourceID)" }))
        for change in media {
            let record = staged[change.resourceID] ?? acknowledged["media:\(change.resourceID)"]
            if let record, !record.isTombstone { knownMedia[change.resourceID] = record.asset }
        }
        return try await mediaAdapter.encode(changes: changes, deviceID: metadata.deviceID, knownMedia: knownMedia)
    }

    private func uploadLibrary(generation: Int) async throws {
        try await withLocalWork(generation: generation) { try await self.stageLocalChanges(generation: generation) }
        let separatesMedia = transport is any IncrementalLibraryTransport
        let queued = try await metadataStore.compactPendingCardUpdates()
        let superseded = await metadataStore.takeSupersededCardSnapshots()
        if superseded > 0 {
            metrics.supersededCardSnapshots += superseded
            metricsDirty = true
        }
        let candidates = queued.pendingOutbound ?? []
        let pending = candidates.filter { !separatesMedia || !$0.isMedia }
        if separatesMedia, candidates.contains(where: \.isMedia) { request(.media) }
        // Keep later versions of a resource queued until its in-flight
        // version has been acknowledged. CKSyncEngine keys writes by ID.
        // Batch selection needs only whether each queued record was accepted
        // and deleted, not its accepted payload.
        let states = try await metadataStore.baselineStates(for: pending.lazy.map(\.syncKey))
        let acknowledgedTombstone: (String) -> Bool? = { states[$0]?.isTombstone }
        let prioritized = queued.prioritizedCardKeys ?? []
        var batch = Self.uploadBatch(pending, acknowledgedTombstone: acknowledgedTombstone, prioritizedCards: prioritized)
        await observeQueue()
        guard !batch.isEmpty else { return }
        // One lookup and one send. Reviews, undos, and the card schedules they
        // changed lead the batch and never wait for bulk work.
        let urgent = batch.prefix {
            Self.isUrgentUpload($0, acknowledgedTombstone: acknowledgedTombstone, prioritizedCards: prioritized)
        }.count
        if urgent == 0 {
            guard try admit(2, .bulk, .upload, for: .upload) else { return }
        } else {
            if let deadline = cloudRetryUntil, deadline > timing.now() { throw CloudRetryPending() }
            var trial = pacer
            if urgent < batch.count, let wake = trial.admit(2, .bulk, at: timing.now()) {
                // The bulk budget or hold would postpone the rest. Send the
                // urgent part now and resume the backlog when it allows.
                batch = Array(batch.prefix(urgent))
                metrics.recordDeferral(for: .upload)
                schedulePacingWake(.upload, at: wake)
            }
            _ = try admit(2, .priority, .upload, for: .upload)
            // A rejected batch that also carried backlog records is a bulk
            // throttle episode (see `preserveFailure`).
            if urgent < batch.count { currentClass[.upload] = .bulk }
        }
        CKSyncEngineTransport.latencyLog.info("Library upload started records=\(batch.count)")
        if separatesMedia {
            batch = try await metadataStore.beginUpload(batch)
            guard !batch.isEmpty else {
                // Everything was settled against newer remote versions. No
                // request was made, so this attempt proves nothing to recovery.
                admittedRequests[.upload] = max(0, admittedRequests[.upload, default: 0] - 2)
                request(.upload)
                return
            }
        }
        do {
            try await transport.enqueue(batch)
            try checkLifecycle(generation)
            try await metadataStore.finishOutgoing(batch)
        } catch {
            if separatesMedia { await metadataStore.endUpload(batch) }
            // Conflicts are staged before the send, so a throttled send can
            // still leave newer server versions ready to apply.
            if !(error is CancellationError) { await applyReadyInbound(generation: generation) }
            throw error
        }
        if separatesMedia { await metadataStore.endUpload(batch) }
        metrics.deliverReviews(batch.filter(\.isReviewHistory).map(\.syncKey), at: timing.now())
        metricsDirty = true
        let metadata = try await metadataStore.load()
        await observeQueue()
        if !metadata.stagedInbound.isEmpty {
            await applyReadyInbound(generation: generation)
            try checkLifecycle(generation)
            request(.download)
        }
        if pending.count > batch.count { request(.upload) }
    }

    /// Review history and the queued schedule of a card already in iCloud
    /// that a local grade or undo changed.
    static func isUrgentUpload(_ record: SyncRecordEnvelope, baseline: [String: SyncRecordEnvelope],
                               prioritizedCards: Set<String>) -> Bool {
        isUrgentUpload(record, acknowledgedTombstone: { baseline[$0]?.isTombstone }, prioritizedCards: prioritizedCards)
    }

    /// `acknowledgedTombstone` is `nil` for a record iCloud has not accepted,
    /// otherwise whether the accepted version is a deletion.
    static func isUrgentUpload(_ record: SyncRecordEnvelope, acknowledgedTombstone: (String) -> Bool?,
                               prioritizedCards: Set<String>) -> Bool {
        if record.isReviewHistory { return true }
        return record.isCardUpdate && prioritizedCards.contains(record.syncKey)
            && acknowledgedTombstone(record.syncKey) == false
    }

    static func uploadBatch(
        _ pending: [SyncRecordEnvelope], baseline: [String: SyncRecordEnvelope],
        prioritizedCards: Set<String> = []
    ) -> [SyncRecordEnvelope] {
        uploadBatch(pending, acknowledgedTombstone: { baseline[$0]?.isTombstone }, prioritizedCards: prioritizedCards)
    }

    static func uploadBatch(
        _ pending: [SyncRecordEnvelope], acknowledgedTombstone: (String) -> Bool?,
        prioritizedCards: Set<String> = []
    ) -> [SyncRecordEnvelope] {
        // Bulk scheduling snapshots can wait behind reviews and records a
        // receiver needs to create a deck. Keep the oldest version for each key.
        let limit = 200
        let unpublishedItems = Set(pending.filter {
            $0.resourceKind == LibraryResourceKind.item.rawValue && !$0.isTombstone
                && acknowledgedTombstone($0.syncKey) != false
        }.map { $0.id.lowercased() })
        let decoder = JSONDecoder()
        var seen: Set<String> = []
        var reviews: [SyncRecordEnvelope] = []
        var gradedCards: [SyncRecordEnvelope] = []
        var newContent: [SyncRecordEnvelope] = []
        var contentEdits: [SyncRecordEnvelope] = []
        var dependentCards: [SyncRecordEnvelope] = []
        var newCards: [SyncRecordEnvelope] = []
        var remaining: [SyncRecordEnvelope] = []
        for record in pending where seen.insert(record.syncKey).inserted {
            switch LibraryResourceKind(rawValue: record.resourceKind) {
            case .review, .reviewRevert:
                reviews.append(record)
                if reviews.count == limit { return reviews }
            case .deck, .item, .itemType, .itemTypeMembership, .portableTypeMapping,
                 .schedulingSettings, .library, .course, .lessonProgress:
                if !record.isTombstone && acknowledgedTombstone(record.syncKey) != false {
                    if newContent.count < limit { newContent.append(record) }
                } else if contentEdits.count < limit {
                    contentEdits.append(record)
                }
            case .card where gradedCards.count < limit
                && isUrgentUpload(record, acknowledgedTombstone: acknowledgedTombstone, prioritizedCards: prioritizedCards):
                // A grade's schedule travels with its review, never behind
                // a migration or import backlog.
                gradedCards.append(record)
            case .card where !record.isTombstone && !unpublishedItems.isEmpty
                && dependentCards.count < limit && SQLiteLibrarySyncAdapter.queuedCardItemID(record, decoder: decoder)
                    .map(unpublishedItems.contains) == true:
                dependentCards.append(record)
            case .card where !record.isTombstone && acknowledgedTombstone(record.syncKey) != false:
                if newCards.count < limit { newCards.append(record) }
            default:
                if remaining.count < limit { remaining.append(record) }
            }
        }
        return Array((reviews + gradedCards + newContent + dependentCards + contentEdits + newCards + remaining).prefix(limit))
    }

    private func downloadLibrary(generation: Int) async throws {
        let incremental = transport as? any IncrementalLibraryTransport
        await metadataStore.beginZoneRead()
        do {
            _ = try admit(1, .priority, .download, for: .download)
            if let incremental {
                try await incremental.fetchLibraryChanges { [weak self] in
                    // Each staged page may be followed by another page request.
                    try await self?.chargeZonePage()
                    try await self?.processInbox(generation: generation, allowMissingDependencies: true)
                }
            } else {
                let incoming = try await transport.fetchPendingChanges()
                try checkLifecycle(generation)
                try await metadataStore.receive(incoming)
            }
        } catch {
            await metadataStore.endZoneRead()
            throw error
        }
        await metadataStore.endZoneRead()
        try checkLifecycle(generation)
        try await processInbox(generation: generation, allowMissingDependencies: false)
        try checkLifecycle(generation)
        didFetchLibrary = true
    }

    private func processInbox(generation: Int, allowMissingDependencies: Bool) async throws {
        var metadata = try await metadataStore.load()
        if metadata.stagedInbound.isEmpty && !metadata.issues.contains(where: { $0.conflictCopy != nil }) { return }
        if let incremental = transport as? any IncrementalLibraryTransport {
            // Retire echoes and apply newer remote card schedules held by a
            // queued local snapshot before any CloudKit read.
            if try await metadataStore.settleHeldInbound(localDeviceID: metadata.deviceID) > 0 {
                metadata = try await metadataStore.load()
            }
            let localDeviceID = metadata.deviceID
            let blocked = Set((metadata.pendingOutbound ?? []).map(\.syncKey))
            // Another device's card that waits behind a queued local snapshot
            // is confirmed first, so its schedule is not held by the backlog.
            func heldRemoteCard(_ record: SyncRecordEnvelope) -> Bool {
                record.isCardUpdate && record.deviceID != localDeviceID && blocked.contains(record.syncKey)
            }
            let confirmation = metadata.stagedInbound.filter {
                !$0.isMedia && (!blocked.contains($0.syncKey) || heldRemoteCard($0))
                    && metadata.inboundNeedingConfirmation?.contains($0.syncKey) == true
            }.sorted { heldRemoteCard($0) && !heldRemoteCard($1) }
            if !confirmation.isEmpty {
                // Apply already-safe changes before a CloudKit read can delay them.
                // A missing dependency may still be in the confirmation queue.
                try await withLocalWork(generation: generation) {
                    try await self.applyInbox(generation: generation, allowMissingDependencies: true)
                }
                let limit = CKSyncEngineTransport.confirmationBatchLimit
                for offset in stride(from: 0, to: confirmation.count, by: limit) {
                    try checkLifecycle(generation)
                    let batch = Array(confirmation[offset..<min(offset + limit, confirmation.count)])
                    // Unconfirmed bulk records wait; reviews already applied above.
                    let requestClass: CloudRequestClass = batch.contains { $0.isReviewHistory || heldRemoteCard($0) }
                        ? .priority : .bulk
                    guard try admit(1, requestClass, .confirmation, for: .download) else { break }
                    let confirmed = try await incremental.confirmLibraryChanges(batch)
                    try checkLifecycle(generation)
                    // Keep successful confirmations when CloudKit throttles a later batch.
                    try await metadataStore.confirmIncoming(batch, current: confirmed)
                }
            }
        }
        try await withLocalWork(generation: generation) {
            try await self.applyInbox(generation: generation, allowMissingDependencies: allowMissingDependencies)
        }
    }

    private func applyInbox(generation: Int, allowMissingDependencies: Bool) async throws {
        let incremental = transport as? any IncrementalLibraryTransport
        var metadata = try await metadataStore.load()
        if incremental != nil, metadata.stagedInbound.contains(where: \.isMedia) { request(.media) }
        if metadata.stagedInbound.contains(where: { incremental == nil || !$0.isMedia }) {
            try await stageLocalChanges(generation: generation)
            metadata = try await metadataStore.load()
            if incremental != nil, try await metadataStore.settleHeldInbound(localDeviceID: metadata.deviceID) > 0 {
                metadata = try await metadataStore.load()
            }
        }
        let blocked = Set((metadata.pendingOutbound ?? []).map(\.syncKey))
        let incoming = metadata.stagedInbound.filter { record in
            !blocked.contains(record.syncKey) && (incremental == nil || (!record.isMedia
                && metadata.inboundNeedingConfirmation?.contains(record.syncKey) != true))
        }
        if !incoming.isEmpty {
            let baseline = try await metadataStore.baseline(for: Set(incoming.map(\.syncKey)))
            let changes = incoming.filter { record in
                guard let prior = baseline[record.syncKey] else { return true }
                return !SyncMetadataStore.sameContent(prior, record)
            }
            var journalCursor: Int64?
            do {
                if !changes.isEmpty {
                    if let mediaAdapter = adapter as? any MediaSyncAdapter, !changes.contains(where: \.isMedia) {
                        journalCursor = try await mediaAdapter.applyLibraryChanges(changes, expectedCursor: metadata.outboundCursor)
                    } else {
                        try await adapter.applyRemote(changes, origin: .cloud)
                    }
                }
            } catch is SynchronizedSnapshotChanged {
                request(.upload, .download)
                return
            } catch let error as DatabaseError {
                guard isMissingDependency(error) else { throw error }
                // A page may carry a new item before its parent. Its missing
                // dependency must not delay reviews of cards already here.
                if let mediaAdapter = adapter as? any MediaSyncAdapter {
                    let ready = try await mediaAdapter.reviewsWithLocalDependencies(changes)
                    if !ready.isEmpty {
                        do {
                            let cursor = try await mediaAdapter.applyLibraryChanges(ready, expectedCursor: metadata.outboundCursor)
                            try await completeReceived(ready, changed: ready.count, cursor: cursor, generation: generation)
                        } catch is SynchronizedSnapshotChanged {
                            request(.upload, .download)
                            return
                        }
                    }
                }
                if allowMissingDependencies || !blocked.isEmpty { return }
                throw error
            }
            try await completeReceived(incoming, changed: changes.count, cursor: journalCursor, generation: generation)
        }
        try await resolveConflictsAutomatically(generation: generation)
        metadata = try await metadataStore.load()
        await observeQueue()
        currentIssues = metadata.issues
        if incremental != nil, metadata.stagedInbound.contains(where: \.isMedia) { request(.media) }
        if workers[.upload] == nil, !failedWork.contains(.upload),
           (metadata.pendingOutbound ?? []).contains(where: { incremental == nil || !$0.isMedia }) {
            request(.upload)
        }
    }

    private func completeReceived(_ incoming: [SyncRecordEnvelope], changed: Int, cursor: Int64?, generation: Int) async throws {
        try checkLifecycle(generation)
        try await metadataStore.finishApplying(incoming, journalCursor: cursor)
        if changed > 0 {
            appliedGenerations[.download, default: 0] += 1
            await libraryChangeEvents.publish()
            CKSyncEngineTransport.latencyLog.info("Receiver SQLite applied records=\(changed)")
            // Another device's reviews also wrote statistics and learning
            // time. Read them now instead of relying on their own pushes,
            // which iOS may drop, or a slowed safety-net poll.
            if incoming.contains(where: \.isReviewHistory) {
                resetActivityPoll()
                request(.statistics, .learningTime)
            }
        }
    }

    private func isMissingDependency(_ error: DatabaseError) -> Bool {
        switch error {
        case .deckNotFound, .itemNotFound, .itemTypeNotFound, .cardNotFound, .reviewLogNotFound: true
        case let .executeFailed(message): message.contains("FOREIGN KEY constraint failed")
        default: false
        }
    }

    private func transferMedia(generation: Int) async throws {
        guard let incremental = transport as? any IncrementalLibraryTransport,
              let mediaAdapter = adapter as? any MediaSyncAdapter else { return }
        var metadata = try await metadataStore.load()
        let outgoing = (metadata.pendingOutbound ?? []).filter(\.isMedia)
        if let uploaded = outgoing.first {
            // A newer deletion or replacement makes an older unmaterialized
            // descriptor unnecessary, even after local garbage collection.
            if outgoing.dropFirst().contains(where: { $0.syncKey == uploaded.syncKey }) {
                try await metadataStore.finishOutgoing([uploaded])
            } else {
                if outgoing.count > 1, !prefetchedMedia.contains(uploaded.syncKey) {
                    // One lookup covers the next attachments instead of one each.
                    guard try admit(1, .bulk, .mediaLookup, for: .media) else { return }
                    let lookahead = Array(outgoing.prefix(CKSyncEngineTransport.confirmationBatchLimit))
                    let looked = try await incremental.prefetchMediaRecords(lookahead)
                    try checkLifecycle(generation)
                    prefetchedMedia.formUnion(lookahead.prefix(looked).map(\.syncKey))
                }
                let withFile = try await mediaAdapter.materializeUpload(uploaded)
                defer {
                    if uploaded.stagedFileURL == nil, let url = withFile.stagedFileURL {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
                try checkLifecycle(generation)
                let cost = prefetchedMedia.contains(uploaded.syncKey) ? 1 : 2
                guard try admit(cost, .bulk, .mediaUpload, for: .media) else { return }
                prefetchedMedia.remove(uploaded.syncKey)
                try await metadataStore.beginUpload([uploaded])
                do {
                    try await incremental.enqueueMedia(withFile)
                    try checkLifecycle(generation)
                    try await metadataStore.finishOutgoing([uploaded])
                } catch {
                    await metadataStore.endUpload([uploaded])
                    throw error
                }
                await metadataStore.endUpload([uploaded])
            }
            metadata = try await metadataStore.load()
        }
        let locallyQueued = Set((metadata.pendingOutbound ?? []).map(\.syncKey))
        let ready = metadata.stagedInbound.filter { $0.isMedia && !locallyQueued.contains($0.syncKey) }
        if let record = try await mediaAdapter.orderedMedia(ready).first {
            var installed = record
            if !record.isTombstone {
                let baseline = try await metadataStore.baseline(for: [record.syncKey])[record.syncKey]
                let confirmed = await mediaAdapter.hasLocalMedia(record)
                if !confirmed || baseline.map({ !SyncMetadataStore.sameContent($0, record) }) != false {
                    if record.stagedFileURL == nil {
                        guard try admit(1, .bulk, .mediaDownload, for: .media) else { return }
                        guard let downloaded = try await incremental.fetchMediaAsset(record) else { return }
                        try checkLifecycle(generation)
                        guard let staged = try await metadataStore.stageDownloadedMedia(downloaded, replacing: record) else { return }
                        installed = staged
                    }
                    try checkLifecycle(generation)
                    try await mediaAdapter.applyRemote([installed], origin: .cloud)
                }
            }
            try checkLifecycle(generation)
            try await metadataStore.finishApplying([installed])
        }
        await observeQueue()
        if outgoing.count > 1 || ready.count > 1 { request(.media) }
    }

    private func checkLifecycle(_ generation: Int) throws {
        guard generation == lifecycle, !Task.isCancelled else { throw CancellationError() }
    }

    private func resolveConflictsAutomatically(generation: Int) async throws {
        let snapshot = try await metadataStore.load()
        // Recover dependencies before items that may reference them.
        let priority = ["itemType": 0, "deck": 1, "item": 2]
        let issues = snapshot.issues.sorted {
            (priority[$0.conflictCopy?.resourceKind ?? ""] ?? 3) < (priority[$1.conflictCopy?.resourceKind ?? ""] ?? 3)
        }
        var archiveOnly: [SyncIssue] = []
        let stillStaged = Set(snapshot.stagedInbound.map(\.syncKey))
        for issue in issues {
            guard let copy = issue.conflictCopy else { continue }
            try checkLifecycle(generation)
            guard LibraryResourceKind(rawValue: copy.resourceKind) != nil else { continue }
            if stillStaged.contains("\(copy.resourceKind):\(copy.originalResourceID)") { continue }
            guard copy.isRestorable else {
                archiveOnly.append(issue)
                continue
            }
            // The adapter uses the copy's stable identity. A crash between
            // the domain commit and metadata commit cannot duplicate it.
            try await adapter.restoreConflictCopy(copy)
            try checkLifecycle(generation)
            let latest = try await metadataStore.completeConflicts([issue])
            currentIssues = latest.issues
        }
        if !archiveOnly.isEmpty {
            let latest = try await metadataStore.completeConflicts(archiveOnly)
            currentIssues = latest.issues
        }
    }

    public func stop() async {
        lifecycle += 1
        isStarted = false
        for wake in pacingWakes.values { wake.task.cancel() }
        pacingWakes.removeAll()
        admittedRequests.removeAll()
        currentOperation.removeAll()
        currentClass.removeAll()
        prefetchedMedia.removeAll()
        commitTimes.removeAll()
        automaticSyncTask?.cancel()
        automaticSyncTask = nil
        activityPollTask?.cancel()
        activityPollTask = nil
        localChangeMonitor?.cancel()
        localChangeMonitor = nil
        knownWordsMonitor?.cancel()
        knownWordsMonitor = nil
        learningTimeMonitor?.cancel()
        learningTimeMonitor = nil
        localSyncTask?.cancel()
        localSyncTask = nil
        networkMonitor?.cancel()
        networkMonitor = nil
        networkAvailable = nil
        preparation?.cancel()
        preparation = nil
        localWork?.cancel()
        localWork = nil
        for worker in workers.values { worker.cancel() }
        for task in retryTasks.values { task.cancel() }
        cloudRetryTask?.cancel()
        cloudRetryTask = nil
        cloudRetryUntil = nil
        cloudProbe = nil
        nextCloudProbe = 0
        workers.removeAll()
        retryTasks.removeAll()
        retryUntil.removeAll()
        retryAttempts.removeAll()
        failures.removeAll()
        failedWork.removeAll()
        appliedGenerations.removeAll()
        requested.removeAll()
        finishWaiters()
        transportStarted = false
        libraryReady = false
        didFetchLibrary = false
        currentStatus = .offline
        // Keep the pacing checkpoint and metrics; a restart restores them.
        persistTransferMetrics(force: true)
        await metricsSave?.value
        metricsLoaded = false
        await transport.stop()
        await knownWords?.stop()
        await learningTime?.stop()
        await statistics?.stop()
    }

    public func status() async -> SyncStatus {
        guard libraryReady, didFetchLibrary, failures.isEmpty else { return currentStatus }
        let generation = lifecycle
        // A pending local commit may still be inside the debounce window.
        // Check the journal before claiming the library itself is current.
        // An in-memory summary, recomputed only after a queue change.
        guard let summary = try? await metadataStore.queueSummary(),
              let backlog = summary.cardUpdateBacklog,
              (try? await repository.currentChangeCursor()) == summary.outboundCursor,
              generation == lifecycle, libraryReady, failures.isEmpty else { return currentStatus }
        let retryAt = cloudRetryUntil.flatMap { $0 > timing.now() ? $0 : nil }
        return .reconcilingCardUpdates(pendingUploads: backlog.uploads, pendingIncoming: backlog.incoming,
                                       retryAt: retryAt)
    }
    public func issues() async -> [SyncIssue] { currentIssues }

    public func retryIssue(id: UUID) async {
        await removeIssue(id)
        for work in Work.allCases where retryAttempts[work] != nil { retryUntil[work] = nil }
        await synchronize()
    }

    public func dismissIssue(id: UUID) async {
        await removeIssue(id)
        currentStatus = currentIssues.isEmpty ? .current(lastSync: timing.now()) : .needsAttention(issueCount: currentIssues.count)
    }

    public func restoreConflictCopy(forIssueID id: UUID) async throws {
        guard let issue = currentIssues.first(where: { $0.id == id }), let copy = issue.conflictCopy else {
            throw UserFacingError(title: "Conflict Can’t Be Restored", message: "The preserved copy is no longer available.")
        }
        try await adapter.restoreConflictCopy(copy)
        await removeIssue(id)
        await synchronize()
    }

    private func removeIssue(_ id: UUID) async {
        do {
            currentIssues = try await metadataStore.updateIssues { $0.removeAll { $0.id == id } }
        } catch { currentIssues.removeAll { $0.id == id } }
    }

    private func conflictKind(_ resourceKind: String) -> SyncIssueKind {
        switch resourceKind {
        case LibraryResourceKind.deck.rawValue: .deckConflict
        case LibraryResourceKind.itemType.rawValue: .itemTypeConflict
        default: .itemConflict
        }
    }

    private func conflictKind(_ copy: SyncConflictCopy) -> SyncIssueKind {
        if copy.wasTombstone || copy.acceptedWasTombstone { return .deleteVersusEdit }
        return conflictKind(copy.resourceKind)
    }

    private func consumeIncoming(
        _ records: [SyncRecordEnvelope],
        metadata: inout SyncMetadata
    ) async throws {
        if metadata.didCompleteInitialMerge != true {
            let merged = try await adapter.initialMerge(
                remote: records,
                deviceID: metadata.deviceID
            )
            let copies = await adapter.preservedConflictCopies()
            for copy in copies where !currentIssues.contains(where: { $0.conflictCopy?.id == copy.id }) {
                currentIssues.append(SyncIssue(
                    kind: conflictKind(copy),
                    resourceID: copy.originalResourceID,
                    summary: "A change from another device was accepted. Your prior version is preserved.",
                    conflictCopy: copy
                ))
            }
            metadata.pendingOutbound = (metadata.pendingOutbound ?? []) + (try await metadataStore.stageOutbound(merged))
            metadata.didCompleteInitialMerge = true
        } else {
            try await adapter.applyRemote(records, origin: .cloud)
        }
    }

    private func preserveFailure(_ error: any Error, for work: Work, generation: Int) async {
        failedWork.insert(work)
        let cloud = error as? CKError
        let partial = cloud?.partialErrorsByItemID?.values.compactMap { ($0 as? CKError)?.retryAfterSeconds }.max()
        let serverDelay = max(cloud?.retryAfterSeconds ?? 0, partial ?? 0)
        if (serverDelay.isFinite && serverDelay > 0) || cloud?.code == .requestRateLimited {
            let now = timing.now()
            metrics.recordThrottle(for: currentOperation[work] ?? defaultOperation(for: work))
            requested.insert(work)
            if !work.usesLibraryTransport {
                deferThrottledActivity(work, serverDelay: serverDelay, generation: generation)
                return
            }
            if cloudRetryUntil == nil, let index = Work.probeOrder.firstIndex(of: work) {
                // A repeatedly throttled upload must leave the next recovery
                // attempt available to downloads and other queued work.
                nextCloudProbe = (index + 1) % Work.probeOrder.count
            }
            // Concurrent workers rejected together are one throttle episode.
            let newEpisode = cloudRetryUntil.map { $0 <= now } ?? true
            let delay = serverDelay.isFinite && serverDelay > 0 ? max(serverDelay, 5)
                : CloudRequestPacer.defaultRetryDelay(streak: pacer.throttleStreak + (newEpisode ? 1 : 0))
            scheduleCloudRetry(after: delay, generation: generation)
            // Only a rejected bulk request extends the bulk backoff. A throttled
            // zone read or review upload still honors CloudKit's deadline, but
            // must not keep postponing a backlog that has not had a turn;
            // otherwise frequent priority traffic could hold it forever.
            if newEpisode, currentClass[work] != .priority {
                pacer.recordThrottle(at: now, serverDeadline: cloudRetryUntil ?? now.addingTimeInterval(delay))
            }
            checkpointPacing()
            return
        }
        if cloudProbe == work {
            cloudRetryUntil = nil
            cloudRetryTask?.cancel()
            cloudRetryTask = nil
        }
        if isStarted, cloud?.code != .notAuthenticated {
            let attempt = min(retryAttempts[work, default: 0] + 1, 5)
            retryAttempts[work] = attempt
            scheduleRetry(work, after: Double(1 << attempt), generation: generation)
        }
        if cloud?.code == .internalError {
            switch work {
            case .statistics: await statistics?.stop()
            case .knownWords: await knownWords?.stop()
            case .learningTime: await learningTime?.stop()
            default:
                libraryReady = false
                let otherLibraryWork = Work.allCases.filter { $0.usesLibraryTransport && $0 != work }
                requested.subtract(otherLibraryWork + [work])
                for operation in otherLibraryWork { workers[operation]?.cancel() }
                if transportStarted {
                    transportStarted = false
                    await transport.stop()
                }
            }
        }
        guard generation == lifecycle else { return }
        if let status = cloudStatus(for: error) {
            failures[work] = status
            return
        }
        let identifier = failureID(for: work)
        let isMediaFailure: Bool
        if case .invalidAsset? = error as? SQLiteLibrarySyncError { isMediaFailure = true }
        else { isMediaFailure = work == .media }
        let kind: SyncIssueKind = isMediaFailure ? .mediaFailure : .invalidRemoteChange
        let cause = Self.failureCause(error)
        let issue = SyncIssue(
            kind: kind,
            resourceID: identifier,
            summary: SyncIssuePresentation.summary(kind: kind, resourceID: identifier, cause: cause),
            detail: Self.technicalDetail(error),
            cause: cause
        )
        do {
            currentIssues = try await metadataStore.updateIssues {
                $0.removeAll { $0.resourceID == identifier && $0.conflictCopy == nil }
                $0.append(issue)
            }
        } catch {
            currentIssues.removeAll { $0.resourceID == identifier && $0.conflictCopy == nil }
            currentIssues.append(issue)
        }
    }

    static func failureCause(_ error: any Error) -> SyncIssueCause {
        if let cloud = error as? CKError {
            let codes = [cloud.code] + (cloud.partialErrorsByItemID?.values.compactMap { ($0 as? CKError)?.code } ?? [])
            if codes.contains(.quotaExceeded) { return .storageFull }
        }
        switch error {
        case SQLiteLibrarySyncError.unknownResourceKind: return .newerFormat
        case SQLiteLibrarySyncError.missingResource: return .missingDependency
        case SQLiteLibrarySyncError.invalidPayload, SQLiteLibrarySyncError.invalidAsset: return .invalidData
        case is DecodingError: return .invalidData
        default: break
        }
        if let database = error as? DatabaseError {
            switch database {
            case .deckNotFound, .itemNotFound, .itemTypeNotFound, .cardNotFound, .reviewLogNotFound:
                return .missingDependency
            case let .executeFailed(message) where message.contains("FOREIGN KEY constraint failed"):
                return .missingDependency
            case .invalidMediaAsset: return .invalidData
            default: break
            }
        }
        return .unknown
    }

    /// Error text kept for troubleshooting. It contains identifiers and error
    /// codes, never record payloads.
    static func technicalDetail(_ error: any Error) -> String {
        let described = String(describing: error)
        let localized = (error as NSError).localizedDescription
        let type = String(reflecting: Swift.type(of: error))
        return localized.isEmpty || described.contains(localized)
            ? "\(type): \(described)" : "\(type): \(described)\n\(localized)"
    }

    public func mediaProgress() async -> SyncMediaProgress {
        guard isStarted, let summary = try? await metadataStore.queueSummary() else { return .none }
        let downloads = summary.mediaDownloads.subtracting(summary.mediaUploads)
        return SyncMediaProgress(pendingDownloads: downloads.count, pendingUploads: summary.mediaUploads.count)
    }

    public func mediaAvailability(hashes: Set<String>) async -> [String: SyncMediaAvailability] {
        guard isStarted, let summary = try? await metadataStore.queueSummary() else {
            return Dictionary(uniqueKeysWithValues: hashes.map { ($0, .syncUnavailable) })
        }
        let uploads = summary.mediaUploads
        let downloads = summary.mediaDownloads
        let canRequest = transport is any IncrementalLibraryTransport
        return Dictionary(uniqueKeysWithValues: hashes.map { hash in
            let state: SyncMediaAvailability = downloads.contains(hash) ? .pendingDownload
                : uploads.contains(hash) ? .pendingUpload
                : canRequest ? .notQueued : .syncUnavailable
            return (hash, state)
        })
    }

    /// Looks up attachment records on the server by content hash and stages any
    /// that exist in the durable inbox, so the ordinary media worker downloads,
    /// verifies, and installs them. Never deletes or replaces local data.
    public func requestMedia(hashes: Set<String>) async -> SyncMediaRequestReport {
        guard !hashes.isEmpty else { return SyncMediaRequestReport() }
        guard isStarted, let incremental = transport as? any IncrementalLibraryTransport else {
            return SyncMediaRequestReport(unavailable: hashes)
        }
        let generation = lifecycle
        do {
            try await prepareLibrary(generation: generation)
            try checkLifecycle(generation)
            let metadata = try await metadataStore.load()
            let staged = Set(metadata.stagedInbound.filter { $0.isMedia && !$0.isTombstone }.map(\.id))
            var report = SyncMediaRequestReport(queued: hashes.intersection(staged))
            let remaining = hashes.subtracting(staged)
            if !remaining.isEmpty {
                let lookups = remaining.sorted().map {
                    SyncRecordEnvelope(id: $0, resourceKind: LibraryResourceKind.media.rawValue, revision: 0,
                                       deviceID: "", order: 0, isTombstone: false, payload: Data())
                }
                let current = try await incremental.confirmLibraryChanges(lookups)
                try checkLifecycle(generation)
                let found = current.filter { $0.isMedia && !$0.isTombstone && $0.asset != nil && remaining.contains($0.id) }
                try await metadataStore.receive(found)
                try checkLifecycle(generation)
                report.queued.formUnion(found.map(\.id))
                report.notInCloud = remaining.subtracting(found.map(\.id))
            }
            if !report.queued.isEmpty {
                // A learner request overrides automatic backoff for attachments.
                retryUntil[.media] = nil
                retryTasks.removeValue(forKey: .media)?.cancel()
                request(.media)
            }
            return report
        } catch {
            let offline = cloudStatus(for: error) != nil
            return SyncMediaRequestReport(unavailable: hashes, failureMessage: offline
                ? "iCloud isn’t reachable right now. Try again when you’re online."
                : "iCloud couldn’t be checked right now. Try again later.")
        }
    }

    /// An activity zone (statistics, learning time, Known Words) was
    /// throttled. The zone waits for its own CloudKit deadline and then backs
    /// off progressively, but the throttle is not a library episode: it sets
    /// no shared deadline, takes no recovery probe, and neither grows the
    /// throttle streak nor extends the bulk hold. In the December 9, 2026
    /// diagnostics CloudKit rejected every activity-zone call while library
    /// reads succeeded; sharing those deadlines kept the library waiting.
    /// A library request CloudKit throttles still sets the shared deadline.
    private func deferThrottledActivity(_ work: Work, serverDelay: TimeInterval, generation: Int) {
        let streak = activityThrottles[work, default: 0] + 1
        activityThrottles[work] = streak
        let delay = serverDelay.isFinite && serverDelay > 0 ? max(serverDelay, 5)
            : CloudRequestPacer.defaultRetryDelay(streak: streak)
        let backoff = CloudRequestPacer.bulkBackoff(streak: streak, policy: pacer.policy)
        scheduleRetry(work, after: delay + backoff, generation: generation)
        metricsDirty = true
    }

    private func scheduleCloudRetry(after delay: TimeInterval, generation: Int) {
        // Every worker uses the same CloudKit container. Honor the service's
        // deadline and stagger the next probe from other installations.
        let wait = delay + (timingUsesSystemNetwork ? Double.random(in: 1...4) : 1)
        armCloudRetry(until: timing.now().addingTimeInterval(wait), generation: generation)
    }

    private func armCloudRetry(until deadline: Date, generation: Int) {
        guard cloudRetryUntil.map({ $0 < deadline }) ?? true else { return }
        let wait = max(0, deadline.timeIntervalSince(timing.now()))
        cloudRetryUntil = deadline
        cloudRetryTask?.cancel()
        let scheduler = timing
        cloudRetryTask = Task { [weak self] in
            do { try await scheduler.sleep(.seconds(wait), .retry) }
            catch { return }
            await self?.resumeCloudWork(at: deadline, generation: generation)
        }
    }

    private func resumeCloudWork(at deadline: Date, generation: Int) {
        guard generation == lifecycle, cloudRetryUntil == deadline else { return }
        cloudRetryTask = nil
        if isStarted { startRequestedWork() }
    }

    // MARK: Shared request budget and transfer metrics

    private struct CloudRetryPending: Error {}

    /// Charges the shared CloudKit budget. A bulk request that does not fit is
    /// postponed with one wake-up for its worker and returns `false`; any
    /// later request (for example a new review) re-evaluates immediately.
    private func admit(_ cost: Int, _ requestClass: CloudRequestClass, _ operation: CloudOperationKind,
                       for work: Work) throws -> Bool {
        let now = timing.now()
        // Another worker may have been throttled while this one was preparing
        // its request. No new CloudKit call may start before the deadline.
        if let deadline = cloudRetryUntil, deadline > now { throw CloudRetryPending() }
        if let wake = pacer.admit(cost, requestClass, at: now) {
            metrics.recordDeferral(for: operation)
            metricsDirty = true
            schedulePacingWake(work, at: wake)
            return false
        }
        metrics.recordRequests(cost, for: operation)
        metricsDirty = true
        currentOperation[work] = operation
        currentClass[work] = requestClass
        admittedRequests[work, default: 0] += cost
        return true
    }

    private func chargeZonePage() throws { _ = try admit(1, .priority, .download, for: .download) }

    private func defaultOperation(for work: Work) -> CloudOperationKind {
        switch work {
        case .upload: .upload
        case .download: .download
        case .media: .mediaUpload
        case .statistics: .statistics
        case .learningTime: .learningTime
        case .knownWords: .knownWords
        }
    }

    private func schedulePacingWake(_ work: Work, at deadline: Date) {
        if let existing = pacingWakes[work], existing.deadline <= deadline { return }
        pacingWakes[work]?.task.cancel()
        let generation = lifecycle
        let scheduler = timing
        let delay = max(0, deadline.timeIntervalSince(timing.now()))
        let task = Task { [weak self] in
            do { try await scheduler.sleep(.seconds(delay), .pacing) }
            catch { return }
            await self?.pacingWakeDue(work, deadline: deadline, generation: generation)
        }
        pacingWakes[work] = (deadline, task)
    }

    private func pacingWakeDue(_ work: Work, deadline: Date, generation: Int) {
        guard generation == lifecycle, pacingWakes[work]?.deadline == deadline else { return }
        pacingWakes[work] = nil
        request(work)
    }

    private func observeQueue() async {
        guard let summary = try? await metadataStore.queueSummary() else { return }
        metrics.observeQueueDepth(summary.depth.total, at: timing.now())
        metricsDirty = true
    }

    private func checkpointPacing() {
        metrics.cloudRetryUntil = cloudRetryUntil
        metrics.bulkHoldUntil = pacer.bulkHoldUntil
        metrics.throttleStreak = pacer.throttleStreak
        metricsDirty = true
    }

    /// Restores saved metrics and the pacing checkpoint once per start, so an
    /// interrupted app still honors CloudKit's retry deadline after relaunch.
    private func restoreTransferMetrics() async {
        guard !metricsLoaded else { return }
        metricsLoaded = true
        guard var saved = await metadataStore.loadTransferMetrics() else { return }
        saved.absorb(metrics)
        let now = timing.now()
        // Honor CloudKit's saved deadline exactly, but cap the saved bulk
        // backoff (see `restoredThrottleStreakLimit`). State from this
        // process is kept as is.
        let savedStreak = min(saved.throttleStreak, Self.restoredThrottleStreakLimit)
        let savedDeadline = saved.cloudRetryUntil.flatMap { $0 > now ? $0 : nil } ?? now
        let holdLimit = savedDeadline.addingTimeInterval(CloudRequestPacer.bulkBackoff(streak: savedStreak, policy: pacer.policy))
        let savedHold = saved.bulkHoldUntil.map { min($0, holdLimit) }
        pacer.restore(throttleStreak: max(savedStreak, pacer.throttleStreak),
                      bulkHoldUntil: [savedHold, pacer.bulkHoldUntil].compactMap { $0 }.filter { $0 > now }.max())
        metrics = saved
        if let deadline = saved.cloudRetryUntil, deadline > now {
            armCloudRetry(until: deadline, generation: lifecycle)
            refreshStatus()
        }
        checkpointPacing()
    }

    /// Saves diagnostics now and waits for the write. Short iOS background
    /// wakes call this before returning, so their counters are not lost to
    /// the routine save interval.
    private func flushTransferMetrics() async {
        persistTransferMetrics(force: true)
        await metricsSave?.value
    }

    private func persistTransferMetrics(force: Bool = false) {
        guard metricsDirty else { return }
        let pacing = PacingCheckpoint(cloudRetryUntil: metrics.cloudRetryUntil, bulkHoldUntil: metrics.bulkHoldUntil,
                                      throttleStreak: metrics.throttleStreak)
        let now = timing.now()
        // Every recovery poll changes request counters. Save those at most
        // once per interval; a changed retry deadline is saved immediately so
        // a relaunch still honors it.
        if !force, diagnosticsSaveInterval > 0, pacing == savedPacing,
           let last = lastMetricsSave, now.timeIntervalSince(last) < diagnosticsSaveInterval { return }
        lastMetricsSave = now
        savedPacing = pacing
        metricsDirty = false
        let snapshot = metrics
        let store = metadataStore
        let previous = metricsSave
        metricsSave = Task {
            await previous?.value
            try? await store.saveTransferMetrics(snapshot)
        }
    }

    /// A privacy-preserving plain-text summary for troubleshooting.
    public func diagnosticsReport() async -> String? {
        await restoreTransferMetrics()
        let queue = (try? await metadataStore.queueSummary())?.depth ?? SyncQueueDepth()
        let current = await status()
        return metrics.report(status: Self.describe(current), queue: queue, now: timing.now())
    }

    static func describe(_ status: SyncStatus) -> String {
        switch status {
        case .offline: "Offline"
        case let .waitingForCloud(retryAt): "Waiting for iCloud until \(retryAt.ISO8601Format())"
        case .syncing: "Syncing"
        case let .current(lastSync): lastSync.map { "Current (\($0.ISO8601Format()))" } ?? "Current"
        case let .reconcilingCardUpdates(uploads, incoming, _):
            "Library and reviews up to date; \(uploads) card updates to upload, \(incoming) to apply"
        case .accountUnavailable: "iCloud unavailable"
        case let .needsAttention(count): "\(count) sync issues"
        }
    }

    private func failureID(for work: Work) -> String {
        switch work {
        case .download: "sync-batch"
        case .media: "sync-media"
        default: "sync-\(work)"
        }
    }

    private func scheduleRetry(_ work: Work, after delay: TimeInterval, generation: Int) {
        let deadline = timing.now().addingTimeInterval(delay)
        guard retryUntil[work].map({ $0 < deadline }) ?? true else { return }
        retryUntil[work] = deadline
        retryTasks[work]?.cancel()
        let scheduler = timing
        retryTasks[work] = Task { [weak self] in
            do { try await scheduler.sleep(.seconds(delay), .retry) }
            catch { return }
            await self?.retryDue(work, generation: generation)
        }
    }

    private func retryDue(_ work: Work, generation: Int) {
        guard generation == lifecycle else { return }
        retryTasks[work] = nil
        retryUntil[work] = nil
        if isStarted { request(work) }
    }

    private func cloudStatus(for error: any Error) -> SyncStatus? {
        let nsError = error as NSError
        if nsError.domain == CKErrorDomain,
           let code = CKError.Code(rawValue: nsError.code) {
            switch code {
            case .networkUnavailable, .networkFailure, .serviceUnavailable, .serverResponseLost,
                 .requestRateLimited, .zoneBusy:
                return .offline
            case .notAuthenticated, .accountTemporarilyUnavailable,
                 .permissionFailure, .managedAccountRestricted:
                return .accountUnavailable
            default:
                break
            }
        }
        return nil
    }
}
