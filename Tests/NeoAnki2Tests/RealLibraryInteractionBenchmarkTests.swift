import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiSharedUI
import NeoAnkiVocabularyKit
import Testing

@testable import NeoAnki2

// Interaction latency benchmark against a copy of a real library.
//
// Opt-in only: set NEOANKI_BENCH_LIBRARY to a library `.sqlite` file. The file
// (and its -wal/-shm siblings) is cloned into a private temporary folder, so the
// source is never opened or modified. NEOANKI_BENCH_MEDIA optionally names a
// media folder to clone beside the copy (APFS clones cost no extra space).
// Each interaction drives the same model/repository path the Mac or iOS view
// uses, with warm-up runs discarded, and reports the median and p95.
//
//   NEOANKI_BENCH_LIBRARY=/path/neoanki2.sqlite ./Scripts/run-interaction-benchmarks.sh
//
// See docs/user/developer/performance-benchmarks.md.

enum InteractionBenchKind: String, Codable {
    case direct, navigation, cold, heavy

    /// Mac targets. Heavy operations carry their own justified bound.
    var targetMilliseconds: Double {
        switch self {
        case .direct: 50
        case .navigation: 200
        case .cold: 1_000
        case .heavy: 0
        }
    }
}

struct InteractionBenchRow: Codable {
    let name: String
    let platform: String
    let path: String
    let kind: InteractionBenchKind
    let targetMilliseconds: Double
    let samplesMilliseconds: [Double]

    var median: Double { Self.percentile(samplesMilliseconds, 0.5) }
    var p95: Double { Self.percentile(samplesMilliseconds, 0.95) }
    /// The iPhone 13 is roughly 2–3x slower than the reference Mac.
    var status: String {
        guard targetMilliseconds > 0, !samplesMilliseconds.isEmpty else { return "n/a" }
        if p95 > targetMilliseconds { return "over" }
        if p95 > targetMilliseconds / 2.5 { return "at-risk-iphone" }
        return "ok"
    }

    static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        guard !values.isEmpty else { return .nan }
        let sorted = values.sorted()
        // Nearest-rank: with 20 samples p95 is the 19th value.
        let rank = Int((fraction * Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }
}

@MainActor
final class InteractionBenchRecorder {
    private(set) var rows: [InteractionBenchRow] = []
    let iterations: Int
    let warmups: Int
    private let only: String?

    init(environment: [String: String]) {
        iterations = max(1, Int(environment["NEOANKI_BENCH_ITERATIONS"] ?? "") ?? 20)
        warmups = max(0, Int(environment["NEOANKI_BENCH_WARMUPS"] ?? "") ?? 2)
        only = environment["NEOANKI_BENCH_ONLY"].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// NEOANKI_BENCH_PROGRESS names a file that receives one line as each
    /// interaction starts, so an external profiler (`sample`) can attach.
    private let progressURL = ProcessInfo.processInfo.environment["NEOANKI_BENCH_PROGRESS"].map(URL.init(fileURLWithPath:))

    private func progress(_ line: String) {
        guard let progressURL else { return }
        let data = Data((line + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: progressURL) {
            handle.seekToEndOfFile(); handle.write(data); try? handle.close()
        } else {
            try? data.write(to: progressURL)
        }
    }

    func includes(_ name: String) -> Bool {
        guard let only else { return true }
        return only.split(separator: ",").contains { name.contains($0) }
    }

    /// Runs `prepare` (untimed) then `body` (timed) for warm-ups plus iterations.
    func measure(
        _ name: String, platform: String = "mac+ios", path: String, kind: InteractionBenchKind,
        target: Double? = nil, iterations: Int? = nil, warmups: Int? = nil,
        prepare: (Int) async throws -> Void = { _ in },
        cleanup: (Int) async throws -> Void = { _ in },
        _ body: (Int) async throws -> Void
    ) async {
        guard includes(name) else { return }
        let count = iterations ?? self.iterations
        let warm = warmups ?? self.warmups
        var samples: [Double] = []
        progress("begin=\(name)")
        do {
            for index in 0..<(warm + count) {
                try await prepare(index)
                let start = ContinuousClock.now
                try await body(index)
                let elapsed = start.duration(to: .now)
                try await cleanup(index)
                if index >= warm {
                    samples.append(Double(elapsed.components.seconds) * 1_000
                        + Double(elapsed.components.attoseconds) / 1e15)
                }
            }
        } catch {
            print("neoanki-bench name=\(name) error=\(String(describing: error).replacingOccurrences(of: "\n", with: " "))")
        }
        let row = InteractionBenchRow(name: name, platform: platform, path: path, kind: kind,
            targetMilliseconds: target ?? kind.targetMilliseconds, samplesMilliseconds: samples)
        rows.append(row)
        print(String(format: "neoanki-bench name=%@ median_ms=%.2f p95_ms=%.2f n=%d target_ms=%.0f status=%@",
                     name, row.median, row.p95, samples.count, row.targetMilliseconds, row.status))
    }

    func report(to url: URL?) {
        var lines = ["| Interaction | Platform | Code path | Median ms | p95 ms | Target ms | Status |",
                     "| --- | --- | --- | ---: | ---: | ---: | --- |"]
        for row in rows {
            lines.append(String(format: "| %@ | %@ | `%@` | %.1f | %.1f | %@ | %@ |", row.name, row.platform,
                row.path, row.median, row.p95, row.targetMilliseconds > 0 ? String(format: "%.0f", row.targetMilliseconds) : "—",
                row.status))
        }
        print(lines.joined(separator: "\n"))
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(rows) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url)
            print("neoanki-bench results=\(url.path)")
        }
    }
}

/// A private clone of the benchmark library. Never points at the source file.
struct BenchLibraryCopy {
    let root: URL
    let databaseURL: URL

    var vocabularyRoot: URL { root.appendingPathComponent("Vocabulary Packs", isDirectory: true) }

    static func clone(source: URL, media: URL?, vocabulary: URL? = nil) throws -> BenchLibraryCopy {
        let root = TestTemporaryDirectory.url
            .appendingPathComponent("neoanki-interaction-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let database = root.appendingPathComponent("neoanki2.sqlite")
        // APFS `copyItem` clones; the copy shares blocks until written.
        try FileManager.default.copyItem(at: source, to: database)
        for suffix in ["-wal", "-shm"] {
            let sibling = URL(fileURLWithPath: source.path + suffix)
            if FileManager.default.fileExists(atPath: sibling.path) {
                try FileManager.default.copyItem(at: sibling, to: URL(fileURLWithPath: database.path + suffix))
            }
        }
        if let media, FileManager.default.fileExists(atPath: media.path) {
            try FileManager.default.copyItem(at: media, to: root.appendingPathComponent("media", isDirectory: true))
        }
        if let vocabulary, FileManager.default.fileExists(atPath: vocabulary.path) {
            try FileManager.default.copyItem(at: vocabulary,
                to: root.appendingPathComponent("Vocabulary Packs", isDirectory: true))
        }
        return BenchLibraryCopy(root: root, databaseURL: database)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Test(.serialized) @MainActor func benchRealLibraryInteractions() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard let sourcePath = environment["NEOANKI_BENCH_LIBRARY"], !sourcePath.isEmpty else { return }
    let copy = try BenchLibraryCopy.clone(source: URL(fileURLWithPath: sourcePath),
        media: environment["NEOANKI_BENCH_MEDIA"].map { URL(fileURLWithPath: $0, isDirectory: true) },
        vocabulary: environment["NEOANKI_BENCH_VOCABULARY"].map { URL(fileURLWithPath: $0, isDirectory: true) })
    defer { copy.remove() }
    let bench = InteractionBenchRecorder(environment: environment)
    try await RealLibraryInteractionBenchmark(copy: copy, bench: bench).run()
    let output = environment["NEOANKI_BENCH_OUTPUT"].map { URL(fileURLWithPath: $0) }
    bench.report(to: output)
}

@MainActor
private struct RealLibraryInteractionBenchmark {
    let copy: BenchLibraryCopy
    let bench: InteractionBenchRecorder

    func run() async throws {
        // Bootstrap once so any pending one-time migration or backfill on the
        // copy is not attributed to an interaction. Launches after an upgrade
        // pay that separately; ordinary launches do not.
        let warm = try SQLiteLibraryRepository(databaseURL: copy.databaseURL)
        try await warm.bootstrap()
        _ = try await warm.coldHomeSnapshot(scope: .allDecks, asOf: .now)

        try await coldOpen()
        let library = try SQLiteLibraryRepository(databaseURL: copy.databaseURL)
        try await library.bootstrap()
        let reads = NativeLibraryReadCoordinator(library: library)
        let decks = try await library.deckSummaries(asOf: .now)
        let busiest = decks.max { $0.itemCount < $1.itemCount }
        let deckScopes = decks.sorted { $0.itemCount > $1.itemCount }.prefix(6)
            .map { DeckScope.deck($0.id, includeDescendants: true) }

        try await home(library: library, reads: reads, deckScopes: deckScopes)
        try await browse(library: library, reads: reads, deckScopes: deckScopes,
                         largestDeckName: decks.max { $0.itemCount < $1.itemCount }?.name ?? "")
        try await editing(library: library, reads: reads, busiest: busiest)
        try await study(library: library, deckScopes: deckScopes)
        try await statistics(library: library, deckScopes: deckScopes)
        try await authoring(library: library, busiest: busiest)
        try await vocabulary(library: library)
        try await transfers(library: library, busiest: busiest)
        try await maintenance(library: library)
    }

    // MARK: Cold open

    private func coldOpen() async throws {
        // Mac: `NeoAnki2App.prepareLibrary` then the models' cold Home apply.
        // Maturity follows through `refreshCounts`, timed separately below.
        var settling: (DeckListFeatureModel, ItemBrowserFeatureModel)?
        await bench.measure("Cold open to Home ready (Mac)", platform: "mac",
            path: "SQLiteLibraryRepository.bootstrap + initialHomeSnapshot + DeckListFeatureModel/ItemBrowserFeatureModel.applyColdHomeSnapshot",
            kind: .cold, iterations: max(5, bench.iterations / 2), warmups: 1,
            cleanup: { _ in
                if let (decks, items) = settling {
                    await decks.refreshCounts()
                    await items.refreshCounts()
                }
                settling = nil
            }) { _ in
            let library = try SQLiteLibraryRepository(databaseURL: copy.databaseURL)
            try await library.bootstrap()
            let snapshot = try await library.initialHomeSnapshot(scope: .allDecks, asOf: .now)
            let reads = NativeLibraryReadCoordinator(library: library)
            let items = ItemBrowserFeatureModel(library: library, mediaStore: await library.mediaStore(), reads: reads)
            let decks = DeckListFeatureModel(library: library, reads: reads)
            decks.applyColdHomeSnapshot(snapshot)
            items.setCachedScope(.allDecks)
            items.applyColdHomeSnapshot(snapshot, scope: .allDecks)
            #expect(decks.libraryItemCount > 0)
            settling = (decks, items)
        }
        await bench.measure("Cold open, maturity filled in (Mac)", platform: "mac",
            path: "initial Home apply + DeckListFeatureModel/ItemBrowserFeatureModel.refreshCounts",
            kind: .cold, iterations: max(5, bench.iterations / 2), warmups: 1) { _ in
            let library = try SQLiteLibraryRepository(databaseURL: copy.databaseURL)
            try await library.bootstrap()
            let snapshot = try await library.initialHomeSnapshot(scope: .allDecks, asOf: .now)
            let reads = NativeLibraryReadCoordinator(library: library)
            let items = ItemBrowserFeatureModel(library: library, mediaStore: await library.mediaStore(), reads: reads)
            let decks = DeckListFeatureModel(library: library, reads: reads)
            decks.applyColdHomeSnapshot(snapshot)
            items.setCachedScope(.allDecks)
            items.applyColdHomeSnapshot(snapshot, scope: .allDecks)
            #expect(snapshot.lacksMaturity)
            await decks.refreshCounts()
            await items.refreshCounts()
            #expect(items.scopeSummary(for: .allDecks).map { !ColdLibraryHomeSnapshot(itemTypes: snapshot.itemTypes,
                deckSummaries: [], allDecksSummary: $0, unassignedSummary: $0, selectedScopeSummary: $0).lacksMaturity } == true)
        }
        // iOS: `LibraryFeatureModel.bootstrap` through settled read models.
        await bench.measure("Cold open to Home ready (iOS)", platform: "ios",
            path: "LibraryFeatureModel.bootstrap + awaitReadModels",
            kind: .cold, iterations: max(5, bench.iterations / 2), warmups: 1) { _ in
            let library = try SQLiteLibraryRepository(databaseURL: copy.databaseURL)
            let model = LibraryFeatureModel(library: library, sampleDeckMarkers: BenchSampleDeckMarkers())
            await model.bootstrap(startSync: false)
            await model.awaitReadModels()
            #expect(model.loadState == .ready)
        }
        // iOS: Home shows its counts when bootstrap publishes the initial
        // projection; maturity and the full Home refresh follow (untimed here).
        var pending: LibraryFeatureModel?
        await bench.measure("Cold open to Home counts (iOS)", platform: "ios",
            path: "LibraryFeatureModel.bootstrap (initial Home projection)",
            kind: .cold, iterations: max(5, bench.iterations / 2), warmups: 1,
            cleanup: { _ in
                await pending?.awaitReadModels()
                pending = nil
            }) { _ in
            let library = try SQLiteLibraryRepository(databaseURL: copy.databaseURL)
            let model = LibraryFeatureModel(library: library, sampleDeckMarkers: BenchSampleDeckMarkers())
            pending = model
            await model.bootstrap(startSync: false)
            #expect(model.loadState == .ready)
            #expect(model.allDecksSummary.cardCount > 0)
        }
    }

    // MARK: Home

    private func home(library: SQLiteLibraryRepository, reads: NativeLibraryReadCoordinator,
                      deckScopes: [DeckScope]) async throws {
        let model = LibraryFeatureModel(library: library, sampleDeckMarkers: BenchSampleDeckMarkers())
        await model.bootstrap(startSync: false)
        await model.awaitReadModels()
        await bench.measure("Due counts refresh", path: "LibraryDueCountsModel.refresh(asOf:)", kind: .navigation) { index in
            await model.dueCounts.refresh(asOf: Date.now.addingTimeInterval(Double(index) * 0.001))
        }
        await bench.measure("Home refresh (iOS)", platform: "ios", path: "LibraryFeatureModel.refresh(asOf:)",
                            kind: .navigation) { _ in
            await model.refresh(asOf: .now, refreshBrowse: false)
        }
        let decks = DeckListFeatureModel(library: library, reads: reads)
        await decks.load()
        let items = ItemBrowserFeatureModel(library: library, mediaStore: await library.mediaStore(), reads: reads)
        await items.loadHome(scope: .allDecks)
        let scopes: [DeckScope] = [.allDecks] + deckScopes
        await bench.measure("Home scope switch (Mac)", platform: "mac",
            path: "ItemBrowserFeatureModel.loadHome(scope:) + courseProgress(in:)", kind: .navigation) { index in
            let scope = scopes[index % scopes.count]
            await items.loadHome(scope: StudyScope(filter: scope, label: "Scope"))
            _ = await items.courseProgress(in: scope)
        }
        await bench.measure("Sidebar due counts (Mac)", platform: "mac", path: "DeckListFeatureModel.refreshCounts(asOf:)",
                            kind: .navigation) { _ in
            await decks.refreshCounts(asOf: .now)
        }
        await bench.measure("Home scope switch (iOS)", platform: "ios",
            path: "LibraryFeatureModel.scopeSummary(for:) + courseProgress(in:)", kind: .navigation) { index in
            let scope = scopes[index % scopes.count]
            model.selectedScope = scope
            _ = try await model.scopeSummary(for: scope)
            _ = await model.courseProgress(in: scope)
        }
        let workspace = model.statisticsWorkspace
        await bench.measure("Home statistics panel (warm)", path: "StatisticsWorkspace.home(scope:).refresh(force: false)",
                            kind: .navigation) { index in
            let scope = scopes[index % scopes.count]
            await workspace.home(scope: scope).refresh(now: .now, force: false)
        }
        await bench.measure("Home upcoming chart", path: "ScopeHomeUpcoming.days(points:asOf:rollover:)",
                            kind: .direct) { _ in
            let home = workspace.home(scope: .allDecks)
            guard let snapshot = home.snapshot else { return }
            _ = ScopeHomeUpcoming.days(points: snapshot.due, asOf: snapshot.asOf, rollover: home.rollover)
            _ = ScopeDueBreakdown(summary: model.allDecksSummary, asOf: .now)
        }
    }

    // MARK: Browse

    private func browse(library: SQLiteLibraryRepository, reads: NativeLibraryReadCoordinator,
                        deckScopes: [DeckScope], largestDeckName: String) async throws {
        var fresh: SQLiteLibraryRepository?
        await bench.measure("First Browse open after launch (Mac)", platform: "mac",
            path: "ItemBrowserFeatureModel.load(scope: .allDecks) on a newly opened library", kind: .navigation,
            iterations: max(5, bench.iterations / 2), prepare: { _ in
                fresh = try SQLiteLibraryRepository(databaseURL: copy.databaseURL)
                try await fresh?.bootstrap()
                _ = try await fresh?.coldHomeSnapshot(scope: .allDecks, asOf: .now)
            }) { _ in
            guard let fresh else { return }
            let items = ItemBrowserFeatureModel(library: fresh, mediaStore: nil, reads: NativeLibraryReadCoordinator(library: fresh))
            await items.load(scope: .allDecks)
        }
        await bench.measure("First Library open after launch (iOS)", platform: "ios",
            path: "LibraryFeatureModel.loadBrowse(scope:) on a newly opened library", kind: .navigation,
            iterations: max(5, bench.iterations / 2), prepare: { _ in
                fresh = try SQLiteLibraryRepository(databaseURL: copy.databaseURL)
                try await fresh?.bootstrap()
                _ = try await fresh?.coldHomeSnapshot(scope: .allDecks, asOf: .now)
            }) { _ in
            guard let fresh else { return }
            _ = try await NativeLibraryReadCoordinator(library: fresh).load(scope: .allDecks, demand: [.browse], asOf: .now)
        }
        fresh = nil
        let items = ItemBrowserFeatureModel(library: library, mediaStore: await library.mediaStore(), reads: reads)
        await bench.measure("Open Browse, all decks (Mac)", platform: "mac", path: "ItemBrowserFeatureModel.load(scope: .allDecks)",
                            kind: .navigation) { _ in
            await items.load(scope: .allDecks)
            #expect(!items.items.isEmpty)
        }
        let scopes = deckScopes.isEmpty ? [DeckScope.allDecks] : deckScopes
        await bench.measure("Browse deck switch (Mac)", platform: "mac", path: "ItemBrowserFeatureModel.load(scope: .deck)",
                            kind: .navigation) { index in
            await items.load(scope: StudyScope(filter: scopes[index % scopes.count], label: "Deck"))
        }
        await items.load(scope: .allDecks)
        // Labels never include library content such as deck names.
        let queries = [("the", "text"), ("tag:verb", "tag"), ("is:due", "is:due"),
                       ("deck:\"\(largestDeckName)\"", "deck:<largest>"), ("added:7", "added:7"), ("is:new", "is:new")]
        for (query, label) in queries {
            await bench.measure("Browse search \(label) (Mac)", platform: "mac",
                path: "ItemBrowserFeatureModel.searchText → LibrarySearchExecution.filter", kind: .navigation) { _ in
                items.searchText = query
                await items.waitForPendingSearch()
                items.searchText = ""
                await items.waitForPendingSearch()
            }
        }
        await bench.measure("Browse sort by title (Mac)", platform: "mac", path: "ItemBrowserFeatureModel.tableSort (detached sort)",
                            kind: .navigation) { index in
            items.tableSort = [KeyPathComparator(\SavedItemSummary.title,
                                                 order: index.isMultiple(of: 2) ? .forward : .reverse)]
            await items.waitForPendingSearch()
        }
        items.tableSort = [KeyPathComparator(\SavedItemSummary.createdAt, order: .forward)]
        await items.waitForPendingSearch()
        await bench.measure("Browse page change (Mac)", platform: "mac", path: "ItemBrowserPagination + visibleItems slice",
                            kind: .direct) { index in
            let pages = ItemBrowserPagination(itemCount: items.visibleItems.count, requestedPageIndex: 0)
            let page = ItemBrowserPagination(itemCount: items.visibleItems.count,
                                             requestedPageIndex: index % max(1, pages.pageCount))
            _ = Array(items.visibleItems[page.itemRange])
        }

        for filter in [ItemBrowserFilter.all, .needsAttention] {
            await bench.measure("Browse body pass, \(filter == .all ? "all" : "needs attention") (Mac)", platform: "mac",
                path: "ItemBrowserView body: browserItems, selectedAffectedItemIDs, pagination, subtitle", kind: .direct) { _ in
                // One body evaluation reads `browserItems` four times.
                let shown = (0..<4).map { _ in filter.apply(to: items.visibleItems) }
                let selection = Set(shown[0].prefix(20).map(\.id))
                _ = Set(shown[1].lazy.filter { $0.schedule?.isLeech == true }.map(\.id)).intersection(selection)
                let page = ItemBrowserPagination(itemCount: shown[2].count, requestedPageIndex: 0)
                _ = Array(shown[3][page.itemRange])
            }
        }

        // iOS Library: `loadBrowse`, then the view's derived state.
        let model = LibraryFeatureModel(library: library, sampleDeckMarkers: BenchSampleDeckMarkers())
        await model.bootstrap(startSync: false)
        await model.awaitReadModels()
        var rows: [SavedItemSummary] = []
        await bench.measure("Open Library, all decks (iOS)", platform: "ios",
            path: "LibraryFeatureModel.loadBrowse(scope:) + LibraryView row diff", kind: .navigation) { _ in
            let loaded = try await model.loadBrowse(scope: .allDecks)
            if rows != loaded { rows = loaded }
        }
        let facets = LibraryFilterRowFacets(rows: rows)
        await bench.measure("Library filter menu options (iOS body)", platform: "ios",
            path: "LibraryView.filterOptions per body evaluation (facets cached per load)", kind: .direct) { _ in
            _ = LibraryFilterOptions(facets: facets, itemTypes: model.itemTypes, decks: model.decks)
        }
        await bench.measure("Library filter facets per load (iOS, detached)", platform: "ios",
            path: "LibraryFilterRowFacets(rows:) in LibraryView.load", kind: .navigation) { _ in
            let snapshot = rows
            _ = await Task.detached { LibraryFilterRowFacets(rows: snapshot) }.value
        }
        for query in ["the", "tag:verb", "is:due"] {
            await bench.measure("Library search \(query) (iOS)", platform: "ios",
                path: "LibraryFeatureModel.search + ItemBrowsing.arrange (detached)", kind: .navigation) { _ in
                let matched = await model.search(rows, query: LibrarySearchQuery(parsing: query)) ?? []
                _ = await Task.detached { ItemBrowsing.arrange(matched, sort: .createdAscending) }.value
            }
        }
        await bench.measure("Library sort change (iOS)", platform: "ios", path: "ItemBrowsing.arrange (detached)",
                            kind: .navigation) { index in
            let sort: ItemSortOrder = index.isMultiple(of: 2) ? .titleAscending : .createdDescending
            let snapshot = rows
            _ = await Task.detached { ItemBrowsing.arrange(snapshot, sort: sort) }.value
        }
        await bench.measure("Tag usage list", path: "LibraryFeatureModel.tagUsage()", kind: .navigation) { _ in
            _ = try await model.tagUsage()
        }
    }

    // MARK: Editing and organization

    private func editing(library: SQLiteLibraryRepository, reads: NativeLibraryReadCoordinator,
                         busiest: DeckSummary?) async throws {
        let items = ItemBrowserFeatureModel(library: library, mediaStore: await library.mediaStore(), reads: reads)
        await items.load(scope: .allDecks)
        let sample = Array(items.items.filter { $0.itemTypeID == BuiltInItemTypes.basicID }.prefix(64))
        let candidates = sample.isEmpty ? Array(items.items.prefix(64)) : sample
        guard !candidates.isEmpty else { return }
        await bench.measure("Open item editor", path: "library.item(id:) + cardMaturityDetails + ItemEditorDraft",
                            kind: .navigation) { index in
            let row = candidates[index % candidates.count]
            guard let stored = try await library.item(id: row.id) else { return }
            _ = try await library.cardMaturityDetails(itemID: row.id)
            _ = ItemEditorDraft(item: stored.item, itemType: stored.itemType)
        }
        // The row is updated when updateItem returns; Home counts settle in the background.
        await bench.measure("Save item edit, row updated (Mac)", platform: "mac",
            path: "ItemBrowserFeatureModel.updateItem(id:fieldSpans:…)", kind: .navigation,
            cleanup: { _ in await items.awaitReadModels() }) { index in
            let row = candidates[(index + 3) % candidates.count]
            guard let stored = try await library.item(id: row.id) else { return }
            let draft = ItemEditorDraft(item: stored.item, itemType: stored.itemType)
            var tags = draft.snapshot.tags
            if tags.contains("bench-edit") { tags.removeAll { $0 == "bench-edit" } } else { tags.append("bench-edit") }
            #expect(await items.updateItem(id: row.id, fieldSpans: draft.snapshot.fieldSpans,
                fieldText: draft.snapshot.fieldText, fieldMedia: draft.snapshot.fieldMedia,
                fieldMediaAltText: draft.snapshot.fieldMediaAltText, fieldClozeBlanks: draft.snapshot.fieldClozeBlanks,
                fieldOcclusions: draft.snapshot.fieldOcclusions, tags: tags))
        }
        await bench.measure("Save item edit, counts settled (Mac)", platform: "mac",
            path: "ItemBrowserFeatureModel.updateItem(id:fieldSpans:…) + committed refresh", kind: .navigation) { index in
            let row = candidates[index % candidates.count]
            guard let stored = try await library.item(id: row.id) else { return }
            let draft = ItemEditorDraft(item: stored.item, itemType: stored.itemType)
            var tags = draft.snapshot.tags
            if tags.contains("bench-edit") { tags.removeAll { $0 == "bench-edit" } } else { tags.append("bench-edit") }
            #expect(await items.updateItem(id: row.id, fieldSpans: draft.snapshot.fieldSpans,
                fieldText: draft.snapshot.fieldText, fieldMedia: draft.snapshot.fieldMedia,
                fieldMediaAltText: draft.snapshot.fieldMediaAltText, fieldClozeBlanks: draft.snapshot.fieldClozeBlanks,
                fieldOcclusions: draft.snapshot.fieldOcclusions, tags: tags))
            await items.awaitReadModels()
        }
        let model = LibraryFeatureModel(library: library, sampleDeckMarkers: BenchSampleDeckMarkers())
        await model.bootstrap(startSync: false)
        await model.awaitReadModels()
        await bench.measure("Save item edit (iOS)", platform: "ios", path: "LibraryFeatureModel.commitItemEdit(_:)",
                            kind: .navigation) { index in
            let row = candidates[(index + 7) % candidates.count]
            guard var stored = try await library.item(id: row.id)?.item else { return }
            if stored.tags.contains("bench-edit") { stored.tags.removeAll { $0 == "bench-edit" } }
            else { stored.tags.append("bench-edit") }
            _ = try await model.commitItemEdit(stored)
        }
        let basic = try await library.loadItemTypes().itemTypes.first { $0.id == BuiltInItemTypes.basicID }
        if let basic {
            let front = BuiltInItemTypes.frontFieldID, back = BuiltInItemTypes.backFieldID
            items.addItemDeckID = busiest?.id
            await items.configureAddItem(for: busiest?.id)
            items.addItemTypeID = basic.id
            await bench.measure("Create item (Mac)", platform: "mac", path: "ItemBrowserFeatureModel.addItem(fieldSpans:deckID:)",
                                kind: .navigation) { index in
                #expect(await items.addItem(fieldSpans: [front: [Span("Bench prompt \(index) \(UUID())")],
                                                         back: [Span("Bench answer \(index)")]],
                                            deckID: busiest?.id, tags: ["bench-created"]))
                await items.awaitReadModels()
            }
            await bench.measure("Create item (iOS)", platform: "ios",
                path: "LibraryFeatureModel.createItem(itemType:deckID:values:)", kind: .navigation) { index in
                try await model.createItem(itemType: basic, deckID: busiest?.id,
                    values: [front: .text("Bench iOS prompt \(index) \(UUID())"), back: .text("Answer \(index)")],
                    tags: ["bench-created"])
            }
            await bench.measure("Duplicate check while typing", path: "LibrarySearchExecution.possibleDuplicates",
                                kind: .direct) { index in
                let draft = Item(itemTypeID: basic.id, fields: [.init(fieldID: front, value: .text(candidates[index % candidates.count].title)),
                                                                .init(fieldID: back, value: .text(""))])
                _ = await items.possibleDuplicates(of: draft)
            }
        }
        await items.load(scope: .allDecks)
        let all = items.items
        let hundred = Set(all.prefix(100).map(\.id))
        let thousand = Set(all.prefix(1_000).map(\.id))
        await bench.measure("Bulk add tag, 100 items (Mac)", platform: "mac", path: "ItemBrowserFeatureModel.changeTag(adding:itemIDs:)",
                            kind: .navigation) { index in
            #expect(await items.changeTag("bench-bulk", adding: index.isMultiple(of: 2), itemIDs: hundred))
            await items.awaitReadModels()
        }
        await bench.measure("Bulk add tag, 1,000 items (Mac)", platform: "mac", path: "ItemBrowserFeatureModel.changeTag(adding:itemIDs:)",
                            kind: .heavy, target: 1_000, iterations: max(4, bench.iterations / 4)) { index in
            #expect(await items.changeTag("bench-bulk", adding: index.isMultiple(of: 2), itemIDs: thousand))
            await items.awaitReadModels()
        }
        if let busiest {
            let originals = Dictionary(uniqueKeysWithValues: all.prefix(100).map { ($0.id, $0.deckID) })
            await bench.measure("Bulk move 100 items to deck (Mac)", platform: "mac", path: "ItemBrowserFeatureModel.moveItems(ids:to:)",
                                kind: .navigation) { index in
                let destination: UUID? = index.isMultiple(of: 2) ? busiest.id : nil
                _ = await items.moveItems(ids: hundred, to: destination)
                await items.awaitReadModels()
            }
            // Put the sample back where it started.
            for (deckID, group) in Dictionary(grouping: originals.keys, by: { originals[$0] ?? nil }) {
                await items.load(scope: .allDecks)
                _ = await items.moveItems(ids: Set(group), to: deckID)
            }
        }
        await bench.measure("Undo organization batch (Mac)", platform: "mac", path: "ItemBrowserFeatureModel.undoLastOrganizationBatch",
                            kind: .navigation, iterations: 1, warmups: 0) { _ in
            await items.undoLastOrganizationBatch()
            await items.awaitReadModels()
        }
    }

    // MARK: Study

    private func study(library: SQLiteLibraryRepository, deckScopes: [DeckScope]) async throws {
        let scope = DeckScope.allDecks
        let study = StudyModel(library: library)
        await bench.measure("Start study, all decks (Mac)", platform: "mac", path: "StudyModel.startSession → continueOrStart",
                            kind: .navigation, iterations: max(5, bench.iterations / 2)) { _ in
            await StudyModel(library: library).startSession(scope: .allDecks)
        }
        let model = LibraryFeatureModel(library: library, sampleDeckMarkers: BenchSampleDeckMarkers())
        await model.bootstrap(startSync: false)
        await model.awaitReadModels()
        await bench.measure("Start study, all decks (iOS)", platform: "ios",
            path: "LibraryFeatureModel.beginStudy → continueOrStart", kind: .navigation,
            iterations: max(5, bench.iterations / 2)) { _ in
            await model.beginStudy(scope: scope, title: "All Decks")
        }
        if let deck = deckScopes.first {
            await bench.measure("Start study, largest deck (Mac)", platform: "mac",
                path: "StudyModel.startSession(scope: .deck)", kind: .navigation,
                iterations: max(5, bench.iterations / 2)) { _ in
                await StudyModel(library: library).startSession(scope: StudyScope(filter: deck, label: "Deck"))
            }
        }
        let session = study.session
        await session.start(scope: scope, title: "All Decks")
        guard session.currentCard != nil else {
            print("neoanki-bench note=no-due-cards study interactions skipped")
            return
        }
        // Each timed grade is undone afterwards (untimed) so the due queue,
        // and therefore every iteration, stays comparable.
        func ensureCard() async {
            if session.currentCard == nil || session.isFinished { await session.start(scope: scope, title: "All Decks") }
        }
        await bench.measure("Reveal answer", path: "StudyFeatureModel.revealAnswer() + draft persistence", kind: .direct,
                            prepare: { _ in
            await ensureCard()
            if session.isAnswerRevealed { await session.skipCurrentCard(); await ensureCard() }
        }) { _ in
            session.revealAnswer()
            #expect(session.isAnswerRevealed)
        }
        for grade in [ReviewRating.again, .hard, .good, .easy] {
            await bench.measure("Grade \(grade.rawValue) and advance",
                path: "StudyFeatureModel.grade(_:) → submitReview + advance + session snapshot", kind: .direct,
                prepare: { _ in
                    await ensureCard()
                    session.revealAnswer()
                }, cleanup: { _ in
                    await session.undoLastGrade()
                    if session.isAnswerRevealed { await session.skipCurrentCard() }
                }) { _ in
                let before = session.reviewedCount
                await session.grade(grade)
                #expect(session.reviewedCount == before + 1)
            }
        }
        await bench.measure("Undo last grade", path: "StudyFeatureModel.undoLastGrade() → revertReview", kind: .direct,
            prepare: { _ in
                await ensureCard()
                session.revealAnswer()
                await session.grade(.good)
            }, cleanup: { _ in
                if session.isAnswerRevealed { await session.skipCurrentCard() }
            }) { _ in
            let before = session.reviewedCount
            await session.undoLastGrade()
            #expect(session.reviewedCount == before - 1)
        }
        await bench.measure("Change grade", path: "StudyFeatureModel.changeLastGrade(to:) → revertReview + submitReview",
            kind: .direct, prepare: { _ in
                await ensureCard()
                session.revealAnswer()
                await session.grade(.good)
            }, cleanup: { _ in
                await session.undoLastGrade()
                if session.isAnswerRevealed { await session.skipCurrentCard() }
            }) { index in
            await session.changeLastGrade(to: index.isMultiple(of: 2) ? .hard : .easy)
            #expect(session.pendingGradeUndo?.rating != .good)
        }
        await bench.measure("Skip card", path: "StudyFeatureModel.skipCurrentCard()", kind: .direct, prepare: { _ in
            await ensureCard()
        }) { _ in
            await session.skipCurrentCard()
        }
        await bench.measure("Typed answer check", path: "StudyFeatureModel.updateTypedAnswer + submitTypedAnswer",
                            kind: .direct, prepare: { _ in
            await ensureCard()
            if session.isAnswerRevealed { await session.skipCurrentCard(); await ensureCard() }
        }) { _ in
            session.updateTypedAnswer("bench answer")
            if session.currentCard?.response == .type || session.currentCard?.studyExercise != nil {
                session.submitTypedAnswer()
            } else if let card = session.currentCard {
                _ = StudyResponseEvaluator.evaluate("bench answer", for: card)
                session.revealAnswer()
            }
        }
        // The window's deck and item models already exist when study ends.
        let refreshReads = NativeLibraryReadCoordinator(library: library)
        let refreshDecks = DeckListFeatureModel(library: library, reads: refreshReads)
        await refreshDecks.load()
        let refreshItems = ItemBrowserFeatureModel(library: library, mediaStore: nil, reads: refreshReads)
        await refreshItems.loadHome(scope: .allDecks)
        await bench.measure("Refresh after study (Mac)", platform: "mac",
            path: "DeckListFeatureModel.refreshCounts + ItemBrowserFeatureModel.refreshSchedules + SchedulingModel.requestAutomaticMaintenance",
            kind: .navigation, iterations: max(5, bench.iterations / 2)) { _ in
            let decks = refreshDecks, items = refreshItems
            let now = Date.now
            await decks.refreshCounts(asOf: now)
            await items.refreshSchedules(for: session.reviewedItemIDs, asOf: now)
            await SchedulingModel(library: library).requestAutomaticMaintenance()
        }
        if let active = model.activeStudy {
            await bench.measure("Grade and settle Home (iOS)", platform: "ios",
                path: "StudyFeatureModel.grade → onMutation → LibraryFeatureModel read models", kind: .navigation,
                prepare: { _ in
                    if active.currentCard == nil || active.isFinished { await active.start(scope: scope, title: "All Decks") }
                    active.revealAnswer()
                }, cleanup: { _ in
                    await active.undoLastGrade()
                    if active.isAnswerRevealed { await active.skipCurrentCard() }
                    await model.awaitReadModels()
                }) { _ in
                await active.grade(.good)
                await model.awaitReadModels()
            }
            await bench.measure("End study session (iOS)", platform: "ios", path: "LibraryFeatureModel.endStudy()",
                                kind: .navigation, iterations: 1, warmups: 0) { _ in
                await model.endStudy()
            }
        }
    }

    // MARK: Statistics

    private func statistics(library: SQLiteLibraryRepository, deckScopes: [DeckScope]) async throws {
        let factory = LibraryFeatureFactory(library: library)
        // A newly opened library has no decoded statistics evidence at all:
        // the first Statistics visit after launch pays the full read.
        var launched: SQLiteLibraryRepository?
        await bench.measure("Open Statistics (first after launch)", path: "StatisticsWorkspace.report().refresh on a newly opened library",
                            kind: .navigation, iterations: max(3, bench.iterations / 4), prepare: { _ in
            let fresh = try SQLiteLibraryRepository(databaseURL: copy.databaseURL)
            try await fresh.bootstrap()
            launched = fresh
        }, cleanup: { _ in launched = nil }) { _ in
            guard let launched else { return }
            await LibraryFeatureFactory(library: launched).makeStatisticsWorkspace().report().refresh(now: .now, force: true)
        }
        await bench.measure("Open Statistics (cold evidence)", path: "StatisticsFeatureModel.refresh with an empty source cache (iOS before this change)",
                            kind: .navigation, iterations: max(5, bench.iterations / 2)) { _ in
            let workspace = factory.makeStatisticsWorkspace()
            await workspace.report().refresh(now: .now, force: true)
        }
        let workspace = factory.makeStatisticsWorkspace()
        await workspace.home(scope: .allDecks).refresh(now: .now, force: false)
        await bench.measure("Open Statistics from Home (iOS)", platform: "ios",
            path: "StatisticsWorkspace.makeReport(…).refresh (evidence shared with Home)", kind: .navigation) { _ in
            await workspace.makeReport().refresh(now: .now, force: false)
        }
        let report = workspace.report()
        await report.refresh(now: .now, force: true)
        await bench.measure("Open Statistics (retained)", path: "StatisticsWorkspace.report().refresh(force: false)",
                            kind: .navigation) { index in
            await workspace.report().refresh(now: Date.now.addingTimeInterval(Double(index) * 0.001), force: false)
        }
        for period in StatisticsPeriod.allCases {
            await bench.measure("Statistics period \(period.rawValue)", path: "StatisticsFeatureModel.query.period → refresh",
                                kind: .navigation) { _ in
                report.query.period = period
                await report.refresh(now: .now, force: false)
            }
        }
        report.query.period = StatisticsQuery(scope: .allDecks).period
        if let deck = deckScopes.first {
            await bench.measure("Statistics deck filter", path: "StatisticsFeatureModel.query.scope → refresh",
                                kind: .navigation) { index in
                report.query.scope = index.isMultiple(of: 2) ? deck : .allDecks
                await report.refresh(now: .now, force: false)
            }
            report.query.scope = .allDecks
            await report.refresh(now: .now, force: false)
        }
        await bench.measure("Statistics after a grade", path: "StatisticsFeatureModel.refresh after one review commit",
                            kind: .navigation, iterations: max(5, bench.iterations / 2), prepare: { _ in
            if let card = try await library.dueCards(scope: .allDecks, asOf: .now, limit: 1).first {
                _ = try await library.submitReview(cardID: card.id, rating: .good, asOf: .now, durationMilliseconds: 1_000)
            }
        }) { _ in
            await report.refresh(now: .now, force: false)
        }
        report.query.period = .all
        await report.refresh(now: .now, force: false)
        if let snapshot = report.snapshot {
            await bench.measure("Statistics section derivations (All Time)", path: "StatisticsView section bodies: series filters, review splits, years",
                                kind: .direct) { _ in
                _ = StatisticsViewDerivations.sectionWork(snapshot)
            }
            await bench.measure("Statistics body export document (All Time)", path: "StatisticsView.body → StatisticsCSV(snapshot.csv)",
                                kind: .direct) { _ in
                _ = StatisticsViewDerivations.exportDocumentWork(snapshot)
            }
        }
        await bench.measure("Forecast simulation", path: "StatisticsFeatureModel.simulate()", kind: .heavy, target: 1_000,
                            iterations: max(3, bench.iterations / 4)) { _ in
            await report.simulate()
        }
        if let deck = deckScopes.first, case let .deck(id, _) = deck {
            let preview = factory.makeDeckWorkloadPreview(deckID: id)
            await bench.measure("Workload preview (deck limit edit)", path: "DeckWorkloadPreviewModel.update(limit:) + settle",
                                kind: .navigation) { index in
                preview.update(limit: 5 + index % 20)
                await preview.settle()
            }
        }
    }

    // MARK: Item types

    private func authoring(library: SQLiteLibraryRepository, busiest: DeckSummary?) async throws {
        let factory = LibraryFeatureFactory(library: library)
        guard let types = factory.makeItemTypesModel() else { return }
        await bench.measure("Open item type studio", path: "ItemTypesFeatureModel.load + select + beginEditing",
                            kind: .navigation) { _ in
            await types.load()
            types.selectItemType(id: types.itemTypes.first?.id)
            _ = types.beginEditingSelectedItemType()
        }
        await bench.measure("Save item type (unchanged)", path: "ItemTypesFeatureModel.prepareSave + commitSave",
                            kind: .navigation, iterations: max(3, bench.iterations / 4)) { _ in
            types.selectItemType(id: types.itemTypes.first?.id)
            guard types.beginEditingSelectedItemType() else { return }
            let preparation = try await types.prepareSave()
            _ = try await types.commitSave(preparation)
        }
        if let busiest {
            await bench.measure("Type chooser for deck", path: "LibraryFeatureFactory.authoring.choices(for:)",
                                kind: .navigation) { _ in
                _ = try await factory.authoring.choices(for: busiest.id)
            }
        }
    }

    // MARK: Vocabulary

    private func vocabulary(library: SQLiteLibraryRepository) async throws {
        var statuses: [VocabularyStatus] = []
        await bench.measure("Known words list", path: "PersonalVocabulary.vocabularyStatuses(language:)",
                            kind: .navigation) { _ in
            statuses = try await library.vocabularyStatuses(language: nil)
        }
        let packRoot = FileManager.default.fileExists(atPath: copy.vocabularyRoot.path) ? copy.vocabularyRoot : nil
        if let language = Dictionary(grouping: statuses, by: \.term.language).max(by: { $0.value.count < $1.value.count }) {
            await bench.measure("Known words first rows (largest language)", path: "KnownWordsIndex.cachedGroups(for:language:packRoot:)",
                                kind: .navigation) { _ in
                _ = await KnownWordsIndex().cachedGroups(for: language.value, language: language.key, packRoot: packRoot)
            }
            await bench.measure("Known words grouping (largest language)", path: "KnownWordsIndex.groups(for:language:packRoot:)",
                                kind: .navigation) { _ in
                _ = await KnownWordsIndex().groups(for: language.value, language: language.key, packRoot: packRoot)
            }
            await bench.measure("Reading highlight snapshot", path: "PersonalVocabulary.vocabularySnapshot(language:)",
                                kind: .navigation) { _ in
                _ = try await library.vocabularySnapshot(language: language.key)
            }
        }
        guard let packRoot else { return }
        let capture = LibraryFeatureFactory(library: library).makeWordCapture(rootURL: packRoot)
        await bench.measure("Open word capture", path: "WordCaptureModel.start(deckID:)", kind: .navigation) { _ in
            await capture.start()
        }
        let words = statuses.prefix(40).map(\.term.expression)
        guard let pack = capture.selectedPack, !words.isEmpty else { return }
        let lookup = DictionaryLookupModel(delay: .zero)
        await bench.measure("Dictionary lookup (debounce excluded)", path: "DictionaryLookupModel.lookup(query:packURL:)",
                            kind: .navigation) { index in
            await lookup.lookup(query: words[index % words.count], packURL: pack.packageURL)
        }
    }

    // MARK: Import, export, backup

    private func transfers(library: SQLiteLibraryRepository, busiest: DeckSummary?) async throws {
        let scratch = copy.root.appendingPathComponent("transfers", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let reads = NativeLibraryReadCoordinator(library: library)
        let items = ItemBrowserFeatureModel(library: library, mediaStore: await library.mediaStore(), reads: reads)
        await items.load(scope: .allDecks)
        let csv = scratch.appendingPathComponent("bench.csv")
        let json = scratch.appendingPathComponent("bench.json")
        try BenchImportFiles.csv(rows: 500).write(to: csv)
        try BenchImportFiles.json(rows: 500).write(to: json)
        let importer = ImportModel(itemsModel: items, library: library)
        await importer.configureTypes()
        await bench.measure("Import preview, CSV (select file)", platform: "mac", path: "ImportModel.selectFile(_:)",
                            kind: .direct) { _ in
            #expect(await importer.selectFile(csv))
        }
        await bench.measure("Import commit, CSV 500 rows", platform: "mac", path: "ImportModel.importSelected(scope:)",
                            kind: .heavy, target: 2_000, iterations: 3, warmups: 0) { _ in
            #expect(await importer.selectFile(csv))
            importer.selectedItemTypeID = BuiltInItemTypes.basicID
            #expect(await importer.importSelected(scope: .allDecks))
        }
        await bench.measure("Import commit, JSON 500 rows", platform: "mac", path: "ImportModel.importSelected(scope:)",
                            kind: .heavy, target: 2_000, iterations: 3, warmups: 0) { _ in
            #expect(await importer.selectFile(json))
            #expect(await importer.importSelected(scope: .allDecks))
        }
        await bench.measure("Import preview, JSON 500 rows (iOS)", platform: "ios",
            path: "ImportView.preparePreview: copy + JSONImportAdapter.parseCollectingRowIssues (main actor)",
            kind: .direct) { _ in
            let staged = scratch.appendingPathComponent("staged-\(UUID().uuidString).json")
            try FileManager.default.copyItem(at: json, to: staged)
            _ = try JSONImportAdapter().parseCollectingRowIssues(Data(contentsOf: staged))
            try? FileManager.default.removeItem(at: staged)
        }
        await bench.measure("Import preview, CSV 500 rows (iOS)", platform: "ios",
            path: "ImportView.preparePreview: copy + CSVImportAdapter.parseCollectingRowIssues (main actor)",
            kind: .direct) { _ in
            _ = try CSVImportAdapter(itemTypeName: "Imported").parseCollectingRowIssues(Data(contentsOf: csv))
        }
        if let busiest {
            let transfer = PortableDeckTransferModel(library: library)
            let deckFile = scratch.appendingPathComponent("bench.\(PortableDeck.fileExtension)")
            await bench.measure("Export portable deck (largest)", path: "PortableDeckTransferModel.exportDeck(id:to:)",
                                kind: .heavy, target: 10_000, iterations: 2, warmups: 0) { _ in
                try? FileManager.default.removeItem(at: deckFile)
                let exported = await transfer.exportDeck(id: busiest.id, to: deckFile)
                if !exported { print("neoanki-bench note=export-failed \(String(describing: transfer.notice))") }
            }
            if FileManager.default.fileExists(atPath: deckFile.path) {
                let target = try SQLiteLibraryRepository(databaseURL: scratch.appendingPathComponent("import-target.sqlite"))
                try await target.bootstrap()
                await bench.measure("Import portable deck (largest, fresh library)",
                    path: "NativeLibraryCommands.importDeck → importPortableDeck", kind: .heavy, target: 15_000,
                    iterations: 1, warmups: 0) { _ in
                    _ = try await NativeLibraryCommands.importDeck(on: target, source: deckFile, conflict: .useMatchingSchema)
                }
            }
        }
        let plan = LibraryRestorePlan.beside(libraryDirectory: copy.root, syncStateNames: [])
        let backup = LibraryBackupFeatureModel(library: library, plan: plan, isSyncEnabled: { false },
                                               workDirectory: scratch)
        var archive: URL?
        await bench.measure("Backup create + verify", path: "LibraryBackupFeatureModel.prepareBackup()", kind: .heavy,
                            target: 30_000, iterations: 1, warmups: 0) { _ in
            archive = await backup.prepareBackup()
            if archive == nil { print("neoanki-bench note=backup-failed \(String(describing: backup.notice))") }
        }
        if let archive {
            await bench.measure("Backup verify (Restore review)", path: "LibraryBackupFeatureModel.reviewRestore(from:)",
                                kind: .heavy, target: 30_000, iterations: 1, warmups: 0) { _ in
                await backup.reviewRestore(from: archive)
            }
            await bench.measure("Restore backup", path: "LibraryBackupFeatureModel.confirmRestore()", kind: .heavy,
                                target: 60_000, iterations: 1, warmups: 0) { _ in
                _ = await backup.confirmRestore()
            }
            backup.discardPreparedBackup()
        }
        try? FileManager.default.removeItem(at: scratch)
        try? FileManager.default.removeItem(at: plan.safetyDirectory)
    }

    // MARK: Media and diagnostics

    private func maintenance(library: SQLiteLibraryRepository) async throws {
        let model = LibraryFeatureModel(library: library, sampleDeckMarkers: BenchSampleDeckMarkers())
        await model.bootstrap(startSync: false)
        await model.awaitReadModels()
        await bench.measure("Missing media check", path: "MissingMediaCheckModel.check()", kind: .heavy, target: 2_000,
                            iterations: max(3, bench.iterations / 4)) { _ in
            await model.makeMissingMediaCheck().check()
        }
        await bench.measure("Sync status refresh", path: "LibraryFeatureModel.refreshSyncStatus()", kind: .direct) { _ in
            await model.refreshSyncStatus()
            _ = await model.syncDiagnosticsReport()
        }
    }
}

private final class BenchSampleDeckMarkers: SampleDeckMarkerStoring, @unchecked Sendable {
    var sampleDeckID: UUID?
}

/// Mirrors the work `StatisticsView` performs while evaluating its body.
enum StatisticsViewDerivations {
    static func sectionWork(_ s: StatisticsSnapshot) -> Int {
        var total = 0
        for series in [["New", "Learning", "Review", "Relearning"], ["Active minutes"], ["Cumulative reviews"],
                       ["Cumulative minutes"], ["New introductions"]] {
            total += s.daily.filter { series.contains($0.series) }.count
        }
        let split = s.reviews.filter { $0.promptMilliseconds != nil }
        total += Int(split.compactMap(\.promptMilliseconds).reduce(0, +) % 7)
        total += s.due.filter { Calendar.current.isDate($0.date, inSameDayAs: s.asOf) }.count
        total += s.heatmap.count + s.timeHeatmap.count
        return total
    }

    static func exportDocumentWork(_ s: StatisticsSnapshot) -> Int {
        s.csv.utf8.count
    }
}

enum BenchImportFiles {
    static func csv(rows: Int) -> Data {
        var text = "Front,Back\n"
        let run = UUID().uuidString.prefix(8)
        for index in 0..<rows { text += "\"Bench CSV \(run) \(index)\",\"Answer \(index)\"\n" }
        return Data(text.utf8)
    }

    static func json(rows: Int) -> Data {
        let run = UUID().uuidString.prefix(8)
        let objects = (0..<rows).map { ["Front": "Bench JSON \(run) \($0)", "Back": "Answer \($0)"] }
        let payload: [String: Any] = ["itemType": "Basic", "rows": objects]
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
    }
}
