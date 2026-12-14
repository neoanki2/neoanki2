import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Observation

/// Deck Settings' read-only projection of how a new-card limit shapes the
/// coming weeks. Evidence loads once; the first projection starts at once,
/// later limit changes are briefly debounced, each run is simulated off the
/// main actor while the previous preview stays visible, and a newer edit
/// cancels the older run.
@MainActor @Observable
public final class DeckWorkloadPreviewModel {
    public private(set) var preview: DeckWorkloadPreview?
    public private(set) var isProjecting = false
    public private(set) var message: String?
    public private(set) var suggestion: DeckWorkloadSuggestion?
    public private(set) var isSuggesting = false
    /// The learner's chosen daily study time for the suggestion.
    public var budgetMinutes = 15 {
        didSet { if oldValue != budgetMinutes { cancelSuggestion() } }
    }

    private struct Evidence: Sendable {
        let snapshot: StatisticsSnapshot
        let decks: [Deck]
        let rollover: Int
    }

    private let statistics: (any LibraryStatistics)?
    private let deckID: UUID
    private let debounce: Duration
    private let clock: @Sendable () -> Date
    private var evidence: Evidence?
    private var projection: Task<Void, Never>?
    private var suggestionTask: Task<Void, Never>?
    private var generation = 0

    public init(
        statistics: (any LibraryStatistics)?, deckID: UUID, debounce: Duration = .milliseconds(100),
        clock: @escaping @Sendable () -> Date = { .now }
    ) {
        self.statistics = statistics
        self.deckID = deckID
        self.debounce = debounce
        self.clock = clock
    }

    /// Schedules a projection for `limit`; nil projects an unlimited deck.
    public func update(limit: Int?) {
        generation += 1
        let token = generation
        projection?.cancel()
        cancelSuggestion()
        isProjecting = true
        // Nothing is shown yet, so the first projection is not delayed.
        let debounce = preview == nil ? .zero : debounce
        projection = Task { [debounce, deckID] in
            if debounce > .zero {
                do { try await Task.sleep(for: debounce) } catch { return }
            }
            do {
                let evidence = try await self.loadEvidence()
                try Task.checkCancellation()
                let work = Task.detached(priority: .userInitiated) {
                    try DeckWorkloadProjection.project(
                        snapshot: evidence.snapshot, decks: evidence.decks, deckID: deckID,
                        newCardsPerDay: limit, rollover: evidence.rollover)
                }
                let result = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: { work.cancel() }
                guard token == self.generation else { return }
                self.preview = result
                self.message = nil
            } catch is CancellationError {
                return
            } catch {
                guard token == self.generation else { return }
                self.message = "Workload preview is unavailable. \(UserFacingErrorMessages.message(from: error))"
            }
            if token == self.generation { self.isProjecting = false }
        }
    }

    /// Waits for the latest scheduled projection; used by tests and callers
    /// that need a settled preview.
    public func settle() async {
        await projection?.value
        await suggestionTask?.value
    }

    public func suggestLimit() {
        cancelSuggestion()
        isSuggesting = true
        let budget = Double(budgetMinutes)
        suggestionTask = Task { [deckID] in
            do {
                let evidence = try await self.loadEvidence()
                let work = Task.detached(priority: .userInitiated) {
                    try DeckWorkloadProjection.suggestLimit(
                        snapshot: evidence.snapshot, decks: evidence.decks, deckID: deckID,
                        budgetMinutes: budget, rollover: evidence.rollover)
                }
                let result = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: { work.cancel() }
                self.suggestion = result
            } catch is CancellationError {
                return
            } catch {
                self.message = "Could not suggest a limit. \(UserFacingErrorMessages.message(from: error))"
            }
            self.isSuggesting = false
        }
    }

    public func cancel() {
        projection?.cancel()
        cancelSuggestion()
        isProjecting = false
    }

    private func cancelSuggestion() {
        suggestionTask?.cancel()
        suggestionTask = nil
        suggestion = nil
        isSuggesting = false
    }

    private func loadEvidence() async throws -> Evidence {
        if let evidence { return evidence }
        guard let statistics else {
            throw DeckWorkloadPreviewError.unavailable
        }
        let source = try await statistics.statisticsSource()
        var query = StatisticsQuery(scope: .deck(deckID, includeDescendants: true))
        // A quarter of history steadies attempt durations and grade mix.
        query.period = .quarter
        let now = clock()
        let snapshot = await Task.detached(priority: .userInitiated) {
            StatisticsEngine.snapshot(source: source, query: query, now: now)
        }.value
        let loaded = Evidence(snapshot: snapshot, decks: source.decks, rollover: source.rollover)
        evidence = loaded
        return loaded
    }
}

enum DeckWorkloadPreviewError: LocalizedError {
    case unavailable
    var errorDescription: String? { "Statistics are unavailable for this library." }
}
