import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiTestSupport
import Testing

/// Regression gate for the three hotspots in the December 2026 performance
/// audit: mobile Home readiness (2.97 s median on the audited library), the
/// read-model settle after a grade (3.28 s), and a large JSON import (9.7 s).
///
/// Wall-clock timings vary with hardware and runner load, so this suite runs
/// only in the opt-in performance lanes (`NEOANKI_RUN_PERFORMANCE_TESTS=1`):
/// `./Scripts/run-performance-tests.sh` records small-scale baselines, and
/// `./Scripts/run-performance-tests-slow.sh` enforces the large-scale budgets
/// below. The lanes use debug `swift test` builds; the synthetic large library
/// (25,000 items, 100 decks) measured 7.6 s, 1.0 s, and 8.0 s for the three
/// flows on an M3 Pro. Budgets sit at roughly twice those values so ordinary
/// noise passes while a doubling regression fails. Tighten them as fixes land.
enum HotspotBudget {
    static let mobileHomeReadySeconds = 15.0
    static let postGradeSettleSeconds = 2.5
    static let largeJSONImportSeconds = 16.0
}

@MainActor
@Test func perfHotspotMobileHomePostGradeSettleAndLargeImportUserFlowPerformance() async throws {
    guard let scale = PerformanceScale.require(flow: "hotspot") else { return }
    let (store, root) = try await PerformanceFixtures.makeStore(label: "hotspots-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let now = Date.now
    let decks = try await PerformanceFixtures.seedDecksAtScale(scale, in: store)
    _ = try await PerformanceFixtures.seedBasicItems(count: scale.itemCount, in: store,
        now: now.addingTimeInterval(-86_400))
    try await PerformanceFixtures.assignItemsRoundRobin(to: decks, in: store)
    var clock = TestClock(start: now.addingTimeInterval(-30 * 86_400))
    _ = try await PerformanceFixtures.seedReviewHistory(in: store, targetObservations: min(500, scale.itemCount / 4),
                                                        clock: &clock)
    let meta = ["item_count": "\(scale.itemCount)", "deck_count": "\(scale.deckCount)"]

    // 1. Mobile Home: a fresh repository and model on the seeded library,
    // from bootstrap to settled Home read models.
    let repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
    let model = LibraryFeatureModel(library: repository)
    let home = try await PerformanceHarness.measure(flow: "hotspot-mobile-home-ready", layer: "app", metadata: meta) {
        await model.bootstrap(startSync: false)
        await model.awaitReadModels()
        #expect(model.loadState == .ready)
        return [:]
    }

    // 2. Post-grade settle: commit one grade, then wait for every read model
    // the grade invalidates to publish again.
    let card = try #require(try await repository.dueCards(scope: .allDecks, asOf: now).first)
    let settle = try await PerformanceHarness.measure(flow: "hotspot-post-grade-read-model-settle", layer: "app",
                                                      metadata: meta) {
        _ = try await repository.submitReview(cardID: card.id, rating: .good, asOf: now, durationMilliseconds: 1_000)
        model.requestRefreshAfterCommit()
        await model.awaitReadModels()
        return [:]
    }

    // 3. Large JSON import through the native command path used by both apps,
    // including the row-level validation pass.
    let rows = min(scale.itemCount, ImportLimits.maxRows)
    let payload = PerformanceFixtures.makeJSONImportPayload(rowCount: rows, startIndex: scale.itemCount)
    let importing = try await PerformanceHarness.measure(flow: "hotspot-large-json-import", layer: "app",
                                                         metadata: meta.merging(["import_rows": "\(rows)"]) { $1 }) {
        let imported = try await NativeLibraryCommands.importItems(on: repository, data: payload, format: .json,
            itemTypeID: nil, deckID: nil, context: ImportContext(), asOf: now)
        #expect(imported.count == rows)
        return [:]
    }

    if scale == .large || scale == .stress {
        #expect(home.durationSeconds < HotspotBudget.mobileHomeReadySeconds, "Mobile Home readiness regressed")
        #expect(settle.durationSeconds < HotspotBudget.postGradeSettleSeconds, "Post-grade read-model settle regressed")
        #expect(importing.durationSeconds < HotspotBudget.largeJSONImportSeconds, "Large JSON import regressed")
    }
}
