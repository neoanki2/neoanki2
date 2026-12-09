import Foundation

/// One week of a simulated daily workload, averaged across its days.
public struct DeckWorkloadWeek: Sendable, Equatable, Identifiable {
    public var id: Int { index }
    public let index: Int
    public let start: Date
    /// Median simulated reviews per day, with the 10th–90th percentile band.
    public let reviews: Double
    public let reviewsLower: Double
    public let reviewsUpper: Double
    /// Nil until usable attempt durations exist for the scope.
    public let minutes: Double?
    public let minutesLower: Double?
    public let minutesUpper: Double?
}

public struct DeckWorkloadPreview: Sendable, Equatable {
    public let newCardsPerDay: Int?
    public let weeks: [DeckWorkloadWeek]
    /// New cards not yet introduced in the scope; the limit stops mattering
    /// once these run out.
    public let unintroducedCards: Int
    /// Median seconds per graded attempt, when the history supports one.
    public let secondsPerReview: Double?

    /// The busiest week's median minutes per day.
    public var peakMinutes: Double? { weeks.compactMap(\.minutes).max() }
    public var peakReviews: Double { weeks.map(\.reviews).max() ?? 0 }
}

public enum DeckWorkloadSuggestion: Sendable, Equatable {
    /// The largest tested limit whose busiest projected week fits the budget.
    case limit(Int, peakMinutes: Double)
    /// Already-scheduled reviews alone exceed the budget.
    case reviewsExceedBudget(peakMinutes: Double)
    /// No usable attempt durations: time cannot be estimated.
    case needsTimingHistory
}

/// Projects how a deck's new-card limit shapes its coming weeks. Reviews are
/// never limited; only the pace of new material changes. This is a read-only
/// model built on `StatisticsSimulator` and never mutates the library.
public enum DeckWorkloadProjection {
    public static let weekCount = 4
    /// The suggestion search never proposes more than this many new cards a day.
    public static let maximumSuggestedLimit = 200

    public static func project(
        snapshot: StatisticsSnapshot, decks: [Deck], deckID: UUID, newCardsPerDay: Int?,
        rollover: Int, calendar: Calendar = .autoupdatingCurrent
    ) throws -> DeckWorkloadPreview {
        let edited = decks.map { deck -> Deck in
            guard deck.id == deckID else { return deck }
            var copy = deck
            copy.newCardsPerDay = newCardsPerDay.map { max(0, $0) }
            return copy
        }
        var request = StatisticsForecastRequest()
        request.days = 30
        let forecast = try StatisticsSimulator.simulate(
            snapshot: snapshot, decks: edited, request: request, rollover: rollover, calendar: calendar)
        // The simulator times work with the same median attempt duration.
        let resolvedSeconds = secondsPerReview(snapshot)
        let weeks = (0..<weekCount).compactMap { index -> DeckWorkloadWeek? in
            let days = forecast.points.dropFirst(index * 7).prefix(7)
            guard let first = days.first else { return nil }
            func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(max(values.count, 1)) }
            let reviews = mean(days.map(\.median))
            let lower = mean(days.map(\.lower))
            let upper = mean(days.map(\.upper))
            let perMinute = resolvedSeconds.map { $0 / 60 }
            return DeckWorkloadWeek(
                index: index, start: first.date, reviews: reviews, reviewsLower: lower, reviewsUpper: upper,
                minutes: perMinute.map { reviews * $0 }, minutesLower: perMinute.map { lower * $0 },
                minutesUpper: perMinute.map { upper * $0 })
        }
        let unintroduced = snapshot.cards.filter {
            !$0.card.isSuspended && ($0.card.memory.reps == 0 || $0.card.memory.phase == .new)
        }.count
        return DeckWorkloadPreview(
            newCardsPerDay: newCardsPerDay, weeks: weeks, unintroducedCards: unintroduced,
            secondsPerReview: resolvedSeconds)
    }

    /// Finds the largest new-card limit whose busiest projected week stays
    /// within `budgetMinutes` per day. Simulations are seeded, so the search is
    /// reproducible; it assumes more new cards never mean less work.
    public static func suggestLimit(
        snapshot: StatisticsSnapshot, decks: [Deck], deckID: UUID, budgetMinutes: Double,
        rollover: Int, calendar: Calendar = .autoupdatingCurrent
    ) throws -> DeckWorkloadSuggestion {
        func peak(_ limit: Int) throws -> Double? {
            try project(snapshot: snapshot, decks: decks, deckID: deckID, newCardsPerDay: limit,
                        rollover: rollover, calendar: calendar).peakMinutes
        }
        guard let floor = try peak(0) else { return .needsTimingHistory }
        guard floor <= budgetMinutes else { return .reviewsExceedBudget(peakMinutes: floor) }
        let unintroduced = snapshot.cards.filter {
            !$0.card.isSuspended && ($0.card.memory.reps == 0 || $0.card.memory.phase == .new)
        }.count
        var low = 0, lowPeak = floor
        var high = min(maximumSuggestedLimit, max(unintroduced, 0))
        if high > 0, let top = try peak(high), top <= budgetMinutes { return .limit(high, peakMinutes: top) }
        // Invariant: `low` fits the budget and `high` (when above low) does not.
        while high - low > 1 {
            try Task.checkCancellation()
            let middle = (low + high) / 2
            if let value = try peak(middle), value <= budgetMinutes {
                low = middle
                lowPeak = value
            } else {
                high = middle
            }
        }
        return .limit(low, peakMinutes: lowPeak)
    }

    private static func secondsPerReview(_ snapshot: StatisticsSnapshot) -> Double? {
        let durations = snapshot.reviews.map(\.log.durationMs).filter(ReviewWorkloadTimingPolicy.isUsable)
            .map(Double.init)
        return StatisticsEngine.quantile(durations, 0.5).map { $0 / 1000 }
    }
}
