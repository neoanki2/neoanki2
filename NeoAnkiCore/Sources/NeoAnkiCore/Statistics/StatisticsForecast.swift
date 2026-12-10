import Foundation

public struct StatisticsForecastRequest: Sendable, Equatable {
    public var days = 30
    /// Nil preserves configured limits. Zero introduces no new cards.
    public var newCardsPerDay: Int?
    /// Nil preserves each card's effective retention.
    public var desiredRetention: Double?
    public var seed: UInt64 = 0x4E_454F_414E_4B49
    public init() {}
}
public struct StatisticsForecastPoint: Sendable, Identifiable {
    public var id: Date { date }
    public let date: Date
    public let median: Double
    public let lower: Double
    public let upper: Double
    public let minutes: Double?
    public let backlog: Double
    public let remembered: Double
}
public struct StatisticsForecast: Sendable {
    public let points: [StatisticsForecastPoint]
    public let usesGradeHistory: Bool
    public let durationSamples: Int
    public let runs: Int
    public let assumptions: String
}

public enum StatisticsSimulator {
    private struct Random {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(UInt64(1) << 53)
        }
    }

    /// One seeded run's daily totals.
    private struct RunResult: Sendable {
        var reviews: [Double]
        var backlog: [Double]
        var remembered: [Double]
    }

    /// Inputs every run shares read-only. Building them once, instead of per
    /// run and per card, removed most of the forecast's cost.
    private struct Plan: Sendable {
        let horizon: Int
        let memories: [MemoryState]
        let orderedWork: [Bool]
        /// Index into `schedulers`, `engines`, and `maximumIntervals`.
        let parameterIndex: [Int]
        let schedulers: [LearningScheduler]
        let engines: [FSRSScheduler]
        let maximumIntervals: [Int]
        let variationKeys: [String]
        /// Counters of the limited decks (own deck and ancestors) that an
        /// introduction of the card consumes.
        let limitChains: [[Int]]
        let limits: [Int]
        let dayZeroIntroduced: [Int]
        let dayZeroGlobal: Int
        let starts: [Date]
        let ends: [Date]
        /// Retrievability of each studied card's starting memory at each
        /// day's end, at `rememberedBase[card] + day`. A run reuses it for the
        /// cards it has not reviewed, which is most of them on most days.
        let startingRemembered: [Double]
        let rememberedBase: [Int]
        let asOf: Date
        let step: Double
        let hardFraction: Double
        let easyFraction: Double
        let newCap: Int?
    }

    public static func simulate(
        snapshot: StatisticsSnapshot, decks: [Deck], request: StatisticsForecastRequest,
        rollover: Int, calendar: Calendar = .autoupdatingCurrent
    ) throws -> StatisticsForecast {
        let horizon = request.days <= 30 ? 30 : 90
        // Fixed runs make cached results reproducible. Bands describe model
        // outcomes, not uncertainty about whether the model itself is correct.
        let runs = 32
        let cards = snapshot.cards.filter { !$0.card.isSuspended }.sorted {
            $0.card.id.uuidString < $1.card.id.uuidString
        }
        let durations = snapshot.reviews.map(\.log.durationMs).filter(ReviewWorkloadTimingPolicy.isUsable)
            .map(Double.init)
        let seconds = StatisticsEngine.quantile(durations, 0.5).map { $0 / 1000 }
        let successes = snapshot.reviews.filter { $0.log.phaseBefore == .review && $0.log.rating != .again }
        let useHistory = successes.count >= 50
        let hardFraction =
            useHistory
            ? Double(successes.filter { $0.log.rating == .hard }.count) / Double(successes.count) : 0
        let easyFraction =
            useHistory
            ? Double(successes.filter { $0.log.rating == .easy }.count) / Double(successes.count) : 0
        let today = StudyDay.start(for: snapshot.asOf, rolloverMinutes: rollover, calendar: calendar)
        let plan = try makePlan(
            cards: cards, snapshot: snapshot, decks: decks, request: request, horizon: horizon, today: today,
            rollover: rollover, calendar: calendar, step: max(1, seconds ?? 10), hardFraction: hardFraction,
            easyFraction: easyFraction)
        let completed = try simulateRuns(plan, runs: runs, seed: request.seed)
        let points = (0..<horizon).map { offset in
            let reviews = completed.map { $0.reviews[offset] }
            let median = StatisticsEngine.quantile(reviews, 0.5) ?? 0
            return StatisticsForecastPoint(
                date: plan.starts[offset], median: median,
                lower: StatisticsEngine.quantile(reviews, 0.1) ?? 0,
                upper: StatisticsEngine.quantile(reviews, 0.9) ?? 0,
                minutes: seconds.map { median * $0 / 60 },
                backlog: StatisticsEngine.quantile(completed.map { $0.backlog[offset] }, 0.5) ?? 0,
                remembered: StatisticsEngine.quantile(completed.map { $0.remembered[offset] }, 0.5) ?? 0)
        }
        return .init(
            points: points, usesGradeHistory: useHistory, durationSamples: durations.count, runs: runs,
            assumptions:
                "All due cards are studied each day. Current due dates are retained; changed retention applies after the next review. New cards respect deck and parent limits and available inventory. Acquisition and immediate repair assume Good. "
                + (useHistory
                    ? "Successful review grades use your selected history."
                    : "Insufficient successful review history: remembered answers assume Good.")
                + " Time uses median usable attempt duration; bands show model variation, not guarantees.")
    }

    /// Runs are independent and individually seeded, so they execute in
    /// parallel and produce exactly the results of running them in order.
    private static func simulateRuns(_ plan: Plan, runs: Int, seed: UInt64) throws -> [RunResult] {
        try Task.checkCancellation()
        final class Outcome: @unchecked Sendable {
            let lock = NSLock()
            var results: [RunResult?]
            var failure: Error?
            init(_ count: Int) { results = Array(repeating: nil, count: count) }
        }
        /// The calling task stays blocked inside `withUnsafeCurrentTask` until
        /// every run returns, so the handle outlives the workers, and reading
        /// its cancellation flag is atomic.
        struct CancellationProbe: @unchecked Sendable {
            let task: UnsafeCurrentTask?
            var isCancelled: Bool { task?.isCancelled ?? false }
        }
        let outcome = Outcome(runs)
        withUnsafeCurrentTask { task in
            let probe = CancellationProbe(task: task)
            let cancelled: @Sendable () -> Bool = { probe.isCancelled }
            DispatchQueue.concurrentPerform(iterations: runs) { run in
                do {
                    let result = try simulateRun(plan, seed: seed &+ UInt64(run), isCancelled: cancelled)
                    outcome.lock.withLock { outcome.results[run] = result }
                } catch {
                    outcome.lock.withLock { if outcome.failure == nil { outcome.failure = error } }
                }
            }
        }
        if let failure = outcome.failure { throw failure }
        try Task.checkCancellation()
        return outcome.results.compactMap { $0 }
    }

    private static func makePlan(
        cards: [StatisticsCard], snapshot: StatisticsSnapshot, decks: [Deck], request: StatisticsForecastRequest,
        horizon: Int, today: Date, rollover: Int, calendar: Calendar, step: Double, hardFraction: Double,
        easyFraction: Double
    ) throws -> Plan {
        let byID = Dictionary(uniqueKeysWithValues: decks.map { ($0.id, $0) })
        func ancestors(_ id: UUID?) -> [UUID] {
            var result: [UUID] = []
            var next = id
            while let id = next, !result.contains(id) {
                result.append(id)
                next = byID[id]?.parentID
            }
            return result
        }
        // Only limited decks can refuse an introduction. Counts for the
        // others were never read, so they are not kept.
        var counterIndex: [UUID: Int] = [:]
        var limits: [Int] = []
        func limitedChain(_ id: UUID?) -> [Int] {
            ancestors(id).compactMap { deck in
                guard let limit = byID[deck]?.newCardsPerDay else { return nil }
                if let index = counterIndex[deck] { return index }
                counterIndex[deck] = limits.count
                limits.append(limit)
                return limits.count - 1
            }
        }
        var chains: [UUID?: [Int]] = [:]
        let limitChains = cards.map { entry -> [Int] in
            if let chain = chains[entry.card.deckID] { return chain }
            let chain = limitedChain(entry.card.deckID)
            chains[entry.card.deckID] = chain
            return chain
        }
        let todayChains = snapshot.todayIntroductions.map { limitedChain($0.deckID) }
        var dayZeroIntroduced = [Int](repeating: 0, count: limits.count)
        for chain in todayChains { for index in chain { dayZeroIntroduced[index] += 1 } }
        let selectedIDs = Set(cards.map { $0.card.id })
        let dayZeroGlobal = snapshot.todayIntroductions.filter { selectedIDs.contains($0.cardID) }.count
        var uniqueParameters: [FSRSScheduler.Parameters] = []
        let parameterIndex = cards.map { entry -> Int in
            var value = entry.forecastParameters ?? entry.parameters
            if let retention = request.desiredRetention {
                value.requestRetention = min(0.99, max(0.01, retention))
            }
            if let index = uniqueParameters.firstIndex(of: value) { return index }
            uniqueParameters.append(value)
            return uniqueParameters.count - 1
        }
        let engines = uniqueParameters.map { FSRSScheduler(parameters: $0) }
        let starts = (0..<horizon).map { calendar.date(byAdding: .day, value: $0, to: today)! }
        let ends = starts.map { StudyDay.nextRollover(after: $0, rolloverMinutes: rollover, calendar: calendar) }
        let memories = cards.map { $0.forecastMemory ?? $0.card.memory }
        var startingRemembered: [Double] = []
        var rememberedBase = [Int](repeating: -1, count: memories.count)
        for (index, memory) in memories.enumerated() where memory.reps > 0 {
            if index % 256 == 0 { try Task.checkCancellation() }
            rememberedBase[index] = startingRemembered.count
            let engine = engines[parameterIndex[index]]
            for end in ends { startingRemembered.append(engine.retrievability(of: memory, asOf: end)) }
        }
        return Plan(
            horizon: horizon, memories: memories, orderedWork: cards.map(\.orderedWork),
            parameterIndex: parameterIndex, schedulers: uniqueParameters.map { LearningScheduler(parameters: $0) },
            engines: engines, maximumIntervals: uniqueParameters.map(\.maximumInterval),
            variationKeys: cards.map { ReviewIntervalVariation.cardKey($0.card.id) },
            limitChains: limitChains, limits: limits, dayZeroIntroduced: dayZeroIntroduced,
            dayZeroGlobal: dayZeroGlobal, starts: starts, ends: ends, startingRemembered: startingRemembered,
            rememberedBase: rememberedBase, asOf: snapshot.asOf, step: step, hardFraction: hardFraction,
            easyFraction: easyFraction, newCap: request.newCardsPerDay)
    }

    private static func simulateRun(
        _ plan: Plan, seed: UInt64, isCancelled: () -> Bool
    ) throws -> RunResult {
        func check() throws { if isCancelled() { throw CancellationError() } }
        try check()
        let horizon = plan.horizon
        var random = Random(state: seed)
        var memories = plan.memories
        var reviewed = [Bool](repeating: false, count: memories.count)
        var result = RunResult(
            reviews: .init(repeating: 0, count: horizon), backlog: .init(repeating: 0, count: horizon),
            remembered: .init(repeating: 0, count: horizon))
        for offset in 0..<horizon {
            try check()
            let start = plan.starts[offset]
            let end = plan.ends[offset]
            var introduced = offset == 0 ? plan.dayZeroIntroduced : [Int](repeating: 0, count: plan.limits.count)
            var globalIntroduced = offset == 0 ? plan.dayZeroGlobal : 0
            var reviews = 0
            for i in memories.indices {
                if i % 256 == 0 { try check() }
                var memory = memories[i]
                guard memory.due < end else { continue }
                let isNew = memory.reps == 0 || memory.phase == .new
                if isNew {
                    if let cap = plan.newCap, globalIntroduced >= max(0, cap) { continue }
                    let chain = plan.limitChains[i]
                    if chain.contains(where: { introduced[$0] >= plan.limits[$0] }) { continue }
                    for index in chain { introduced[index] += 1 }
                    globalIntroduced += 1
                }
                let parameters = plan.parameterIndex[i]
                let engine = plan.engines[parameters]
                let scheduler = plan.schedulers[parameters]
                var instant = max(memory.due, start, plan.asOf)
                // Production repair is immediate; after a failed prediction
                // the model is refreshed and the next attempt is evaluated
                // at its new state. No independent interval math lives here.
                while instant < end {
                    let rating: ReviewRating
                    if memory.phase != .review {
                        rating = .good
                    } else if random.next() > engine.retrievability(of: memory, asOf: instant) {
                        rating = .again
                    } else {
                        let grade = random.next()
                        rating = grade < plan.hardFraction ? .hard : grade > 1 - plan.easyFraction ? .easy : .good
                    }
                    memory = scheduler.schedule(memory, rating: rating, now: instant)
                    if rating != .again && !plan.orderedWork[i] {
                        memory = ReviewIntervalVariation.apply(
                            to: memory, cardKey: plan.variationKeys[i], now: instant,
                            maximumIntervalDays: plan.maximumIntervals[parameters])
                    }
                    reviews += 1
                    let next = max(memory.due, instant.addingTimeInterval(plan.step))
                    guard next > instant else { break }
                    instant = next
                }
                memories[i] = memory
                reviewed[i] = true
            }
            result.reviews[offset] = Double(reviews)
            var backlog = 0
            var remembered = 0.0
            for i in memories.indices where memories[i].reps > 0 {
                if memories[i].due < end { backlog += 1 }
                // Summed in card order, exactly as recomputing every card did.
                remembered +=
                    reviewed[i]
                    ? plan.engines[plan.parameterIndex[i]].retrievability(of: memories[i], asOf: end)
                    : plan.startingRemembered[plan.rememberedBase[i] + offset]
            }
            result.backlog[offset] = Double(backlog)
            result.remembered[offset] = remembered
        }
        return result
    }
}
