import Foundation
import Testing

@testable import NeoAnkiCore

// The forecast used to rebuild schedulers for every card in every run, look
// deck limits up by identifier for every new card on every simulated day,
// recompute every card's retrievability daily, and run on one thread. The
// original implementation below is the oracle: the parallel, precomputed
// simulator must return exactly the same points.

private func forecastCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return calendar
}

private let forecastNow = forecastCalendar().date(from: DateComponents(year: 2026, month: 10, day: 20, hour: 19))!

/// Nested limited and unlimited decks, new, learning, and review cards with
/// two parameter sets, ordered work, suspensions, today's introductions, and
/// enough graded history to use the hard/easy mix.
private func forecastFixture(cards count: Int = 500) -> (StatisticsSnapshot, [Deck]) {
    let root = Deck(name: "Root", newCardsPerDay: 12)
    let child = Deck(name: "Child", parentID: root.id, newCardsPerDay: 5)
    let free = Deck(name: "Free")
    let grandchild = Deck(name: "Grandchild", parentID: child.id)
    let decks = [root, child, free, grandchild]
    var generator = SystemRandomNumberGeneratorSeeded(seed: 42)
    var source = StatisticsSource(
        events: [], segments: [], cards: [], decks: decks, itemDecks: [:], liveItems: [], deletedItems: [],
        aliases: [], trackingStartedAt: forecastNow.addingTimeInterval(-200 * 86_400), rollover: 240,
        itemTypeNames: [:], templateNames: [:])
    let tuned = FSRSScheduler.Parameters(
        weights: FSRSScheduler.Parameters.defaultWeights.enumerated().map { $0.offset == 0 ? $0.element * 1.3 : $0.element },
        requestRetention: 0.85, maximumInterval: 400)
    for index in 0..<count {
        let item = UUID()
        let deck = decks[index % decks.count].id
        source.liveItems.insert(item)
        source.itemDecks[item] = deck
        let memory: MemoryState
        switch index % 5 {
        case 0, 1:
            memory = .new(due: forecastNow.addingTimeInterval(-Double(index) * 60))
        case 2:
            memory = MemoryState(
                stability: 0.4, difficulty: 5, due: forecastNow.addingTimeInterval(Double(index % 7) * 3_600),
                lastReview: forecastNow.addingTimeInterval(-3_600), reps: 1, phase: .learning, stepIndex: 0)
        default:
            let stability = 1 + Double(generator.next() % 600) / 10
            let last = forecastNow.addingTimeInterval(-Double(generator.next() % 40) * 86_400)
            memory = MemoryState(
                stability: stability, difficulty: 1 + Double(generator.next() % 90) / 10,
                due: last.addingTimeInterval(stability * 86_400), lastReview: last,
                reps: 2 + Int(generator.next() % 8), lapses: Int(generator.next() % 3), phase: .review)
        }
        source.cards.append(StatisticsCard(
            card: Card(
                itemID: item, templateID: UUID(), skill: .init(input: .text, output: .text, operation: .recall),
                memory: memory, isSuspended: index % 37 == 0, deckID: deck),
            itemTypeID: UUID(), interaction: "reveal", maintaining: false,
            parameters: index.isMultiple(of: 3) ? tuned : .init(), newCardsPerDay: nil,
            forecastParameters: index.isMultiple(of: 4) ? tuned : nil,
            orderedWork: index % 11 == 0))
    }
    let today = StudyDay.key(for: forecastNow, rolloverMinutes: 240, calendar: forecastCalendar())
    source.introductions = source.cards.prefix(6).map {
        .init(cardID: $0.card.id, deckID: $0.card.deckID, studyDay: today)
    } + [.init(cardID: UUID(), deckID: child.id, studyDay: today)]
    let ratings: [ReviewRating] = [.good, .good, .hard, .easy, .good, .again]
    source.events = (0..<240).map { index in
        let date = forecastNow.addingTimeInterval(Double(-index - 1) * 1_800)
        let log = ReviewLog(
            cardID: UUID(), reviewedAt: date, rating: ratings[index % ratings.count], elapsedDays: 3,
            scheduledDays: 3, phaseBefore: .review, durationMs: 4_000 + index * 37)
        return StatisticsEvent(
            id: "review:" + log.id.uuidString, kind: "review", occurredAt: date, cardID: log.cardID,
            log: log, memoryBefore: .init(due: date.addingTimeInterval(-3_600)))
    }
    let snapshot = StatisticsEngine.snapshot(
        source: source, query: .init(), now: forecastNow, calendar: forecastCalendar())
    return (snapshot, decks)
}

/// A small deterministic generator so the fixture is identical on every run.
private struct SystemRandomNumberGeneratorSeeded {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
    }
}

private func rows(_ forecast: StatisticsForecast) -> [String] {
    forecast.points.map {
        "\($0.date.timeIntervalSince1970)|\($0.median)|\($0.lower)|\($0.upper)|\($0.minutes ?? -1)|\($0.backlog)|\($0.remembered)"
    } + ["\(forecast.usesGradeHistory)|\(forecast.durationSamples)|\(forecast.runs)|\(forecast.assumptions)"]
}

@Test func parallelForecastEqualsTheSequentialOriginalForEveryScenario() throws {
    let (snapshot, decks) = forecastFixture()
    var scenarios: [StatisticsForecastRequest] = [.init()]
    var capped = StatisticsForecastRequest()
    capped.newCardsPerDay = 7
    scenarios.append(capped)
    var none = StatisticsForecastRequest()
    none.newCardsPerDay = 0
    scenarios.append(none)
    var retention = StatisticsForecastRequest()
    retention.desiredRetention = 0.95
    retention.days = 90
    scenarios.append(retention)
    var seeded = StatisticsForecastRequest()
    seeded.seed = 7
    scenarios.append(seeded)
    for request in scenarios {
        let optimized = try StatisticsSimulator.simulate(
            snapshot: snapshot, decks: decks, request: request, rollover: 240, calendar: forecastCalendar())
        let reference = try ReferenceStatisticsSimulator.simulate(
            snapshot: snapshot, decks: decks, request: request, rollover: 240, calendar: forecastCalendar())
        #expect(rows(optimized) == rows(reference), "\(request)")
        #expect(optimized.points.contains { $0.median > 0 })
    }
}

@Test func deckWorkloadProjectionMatchesTheOriginalSimulator() throws {
    let (snapshot, decks) = forecastFixture(cards: 400)
    let preview = try DeckWorkloadProjection.project(
        snapshot: snapshot, decks: decks, deckID: decks[1].id, newCardsPerDay: 2, rollover: 240,
        calendar: forecastCalendar())
    let edited = decks.map { deck -> Deck in
        var copy = deck
        if deck.id == decks[1].id { copy.newCardsPerDay = 2 }
        return copy
    }
    let reference = try ReferenceStatisticsSimulator.simulate(
        snapshot: snapshot, decks: edited, request: .init(), rollover: 240, calendar: forecastCalendar())
    let firstWeek = reference.points.prefix(7).map(\.median).reduce(0, +) / 7
    #expect(preview.weeks.first?.reviews == firstWeek)
}

@Test func cancellingAForecastStopsItsParallelRuns() async throws {
    let (snapshot, decks) = forecastFixture(cards: 3_000)
    let task = Task.detached {
        try StatisticsSimulator.simulate(
            snapshot: snapshot, decks: decks, request: .init(), rollover: 240, calendar: forecastCalendar())
    }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
}

private enum ReferenceStatisticsSimulator {
    private struct Random {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(UInt64(1) << 53)
        }
    }
    static func simulate(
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
        let limitChains = cards.map { ancestors($0.card.deckID) }
        var reviewRuns = Array(repeating: [Double](), count: horizon)
        var backlogRuns = reviewRuns
        var rememberedRuns = reviewRuns
        let today = StudyDay.start(for: snapshot.asOf, rolloverMinutes: rollover, calendar: calendar)
        for run in 0..<runs {
            try Task.checkCancellation()
            var random = Random(state: request.seed &+ UInt64(run))
            var memories = cards.map { $0.forecastMemory ?? $0.card.memory }
            let parameters = cards.map { entry -> FSRSScheduler.Parameters in
                var value = entry.forecastParameters ?? entry.parameters
                if let retention = request.desiredRetention {
                    value.requestRetention = min(0.99, max(0.01, retention))
                }
                return value
            }
            let schedulers = parameters.map { LearningScheduler(parameters: $0) }
            let engines = parameters.map { FSRSScheduler(parameters: $0) }
            for offset in 0..<horizon {
                try Task.checkCancellation()
                let start = calendar.date(byAdding: .day, value: offset, to: today)!
                let end = StudyDay.nextRollover(after: start, rolloverMinutes: rollover, calendar: calendar)
                var introduced: [UUID: Int] = [:]
                var globalIntroduced = 0
                var reviews = 0
                if offset == 0 {
                    let selectedIDs = Set(cards.map { $0.card.id })
                    for intro in snapshot.todayIntroductions {
                        for id in ancestors(intro.deckID) { introduced[id, default: 0] += 1 }
                        if selectedIDs.contains(intro.cardID) { globalIntroduced += 1 }
                    }
                }
                for i in cards.indices {
                    if i % 256 == 0 { try Task.checkCancellation() }
                    var memory = memories[i]
                    guard memory.due < end else { continue }
                    let isNew = memory.reps == 0 || memory.phase == .new
                    if isNew {
                        if let cap = request.newCardsPerDay, globalIntroduced >= max(0, cap) { continue }
                        if limitChains[i].contains(where: { id in
                            byID[id]?.newCardsPerDay.map { introduced[id, default: 0] >= $0 } ?? false
                        }) {
                            continue
                        }
                        for id in limitChains[i] { introduced[id, default: 0] += 1 }
                        globalIntroduced += 1
                    }
                    var instant = max(memory.due, start, snapshot.asOf)
                    // Production repair is immediate; after a failed prediction
                    // the model is refreshed and the next attempt is evaluated
                    // at its new state. No independent interval math lives here.
                    while instant < end {
                        let rating: ReviewRating
                        if memory.phase != .review {
                            rating = .good
                        } else if random.next() > engines[i].retrievability(of: memory, asOf: instant) {
                            rating = .again
                        } else {
                            let grade = random.next()
                            rating = grade < hardFraction ? .hard : grade > 1 - easyFraction ? .easy : .good
                        }
                        memory = schedulers[i].schedule(memory, rating: rating, now: instant)
                        if rating != .again && !cards[i].orderedWork {
                            memory = ReviewIntervalVariation.apply(
                                to: memory, cardID: cards[i].card.id, now: instant,
                                maximumIntervalDays: parameters[i].maximumInterval)
                        }
                        reviews += 1
                        let next = max(memory.due, instant.addingTimeInterval(max(1, seconds ?? 10)))
                        guard next > instant else { break }
                        instant = next
                    }
                    memories[i] = memory
                }
                reviewRuns[offset].append(Double(reviews))
                backlogRuns[offset].append(Double(memories.filter { $0.reps > 0 && $0.due < end }.count))
                var remembered = 0.0
                for i in cards.indices where memories[i].reps > 0 {
                    remembered += engines[i].retrievability(of: memories[i], asOf: end)
                }
                rememberedRuns[offset].append(remembered)
            }
        }
        let points = (0..<horizon).map { offset in
            let median = StatisticsEngine.quantile(reviewRuns[offset], 0.5) ?? 0
            return StatisticsForecastPoint(
                date: calendar.date(byAdding: .day, value: offset, to: today)!, median: median,
                lower: StatisticsEngine.quantile(reviewRuns[offset], 0.1) ?? 0,
                upper: StatisticsEngine.quantile(reviewRuns[offset], 0.9) ?? 0,
                minutes: seconds.map { median * $0 / 60 },
                backlog: StatisticsEngine.quantile(backlogRuns[offset], 0.5) ?? 0,
                remembered: StatisticsEngine.quantile(rememberedRuns[offset], 0.5) ?? 0)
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
}
