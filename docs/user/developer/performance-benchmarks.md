---
title: Interaction performance benchmarks
description: Measure the latency of every Mac and iPhone interaction against a copy of a real library, and read the current results and remaining hotspots.
audience: developer
parent: Developer Guide
permalink: /user/developer/performance-benchmarks/
---

# Interaction performance benchmarks

`Tests/NeoAnki2Tests/RealLibraryInteractionBenchmarkTests.swift` drives each
user interaction through the code path its view uses: the shared
`ItemBrowserFeatureModel` and `DeckListFeatureModel` the Mac browser and
sidebar render, the Mac `StudyModel`, the iOS
`LibraryFeatureModel`, and the shared feature, repository, and store layers. It is headless. No window, Simulator,
or UI automation is involved. Every interaction runs warm-up iterations and
then timed iterations, and reports the median and the nearest-rank 95th
percentile.

## Run the harness

The benchmark needs a library file and is skipped unless
`NEOANKI_BENCH_LIBRARY` is set, so CI and ordinary test runs are unaffected.
The harness clones the file, including its `-wal` and `-shm` companions, into a
private temporary folder for each run and deletes the clone afterwards. It
never opens the source file. Never commit a library or results that contain
its content.

```sh
NEOANKI_BENCH_LIBRARY=/path/to/copy/neoanki2.sqlite ./Scripts/run-interaction-benchmarks.sh
```

| Variable | Default | Meaning |
| --- | --- | --- |
| `NEOANKI_BENCH_LIBRARY` | (required) | Library `.sqlite` file to clone. |
| `NEOANKI_BENCH_MEDIA` | none | Media folder to clone beside the copy. APFS clones cost no space. |
| `NEOANKI_BENCH_VOCABULARY` | none | `Vocabulary Packs` folder for the known-words and word-capture rows. |
| `NEOANKI_BENCH_ITERATIONS` | 20 | Timed iterations. Heavy rows use fewer. |
| `NEOANKI_BENCH_WARMUPS` | 2 | Discarded warm-up iterations. |
| `NEOANKI_BENCH_ONLY` | all | Comma-separated name substrings to run. |
| `NEOANKI_BENCH_OUTPUT` | `.build/performance/interaction-bench.json` | JSON results with every sample. |
| `NEOANKI_BENCH_PROGRESS` | none | File that receives a `begin=NAME` line before each row, for attaching `sample PID` to one interaction. |
| `NEOANKI_BENCH_CONFIGURATION` | release | Build configuration. |

The script builds in release with `-Xswiftc -enable-testing` for `@testable`
access and `-Xswiftc -DDEBUG` for the Mac test target's debug-only seams. None of
the benchmarked model, repository, or store paths has `DEBUG`-only code, and
the optimization level is unchanged. To rerun without rebuilding, run the same
`swift test` command with `--skip-build`.

Mutating rows undo or revert their changes in a cleanup step. Graded cards are
undone, tags are toggled, and moved items are moved back, so later rows see the
same library. For comparable results, give every run a fresh copy.

## Targets

| Kind | Target |
| --- | --- |
| Direct response (reveal, grade, typing, page change) | ≤ 50 ms p95 |
| Navigation and screen loads | ≤ 200 ms p95 |
| Cold first load | ≤ 1 s p95 |
| Heavy operations (imports, exports, backups, checks) | Off the main actor, with progress and a stated bound |

A row is `at-risk-iphone` when its Mac p95 is within target but above the
target divided by 2.5. That is the approximate iPhone 13 slowdown against the
measuring Mac.

## Results

These are release builds on an Apple silicon Mac, measured against a library
with 27,022 cards, 17,131 items, 37 decks, and 20,735 reviews. "Before" is the
`origin/main` base of `perf/interaction-benchmarks`.

The Statistics, forecast, and workload rows were measured again for
`perf/round2-statistics`. Their "Before" is the end of
`perf/interaction-benchmarks`, and their "After" is that branch. Other agents
were benchmarking on the same Mac at the time, so the parallel forecast in
particular varied between about 410 and 680 ms.

Cells marked "not comparable" come from the first harness version, which
exhausted the study queue, measured freshly constructed models, or used the
wrong export extension. Those rows measured almost nothing. Their after values
are the first valid measurements.

The item save, create, bulk, grade, undo, skip, and refresh-after-study rows
come from a later write-path round. Their "Before" is the
`perf/interaction-benchmarks` head, measured back to back with "After" in the
same machine load. "Refresh after study" is from separate full runs.

| Interaction | Platform | Code path | Before median / p95 (ms) | After median / p95 (ms) | Target (ms) | Status |
| --- | --- | --- | ---: | ---: | ---: | --- |
| Cold open to Home ready (Mac) | mac | `SQLiteLibraryRepository.bootstrap + initialHomeSnapshot + DeckListFeatureModel/ItemBrowserFeatureModel.applyColdHomeSnapshot` | 1166 / 1692 | 645 / 695 | 1000 | at-risk-iphone |
| Cold open, maturity filled in (Mac) | mac | `initial Home apply + DeckListFeatureModel/ItemBrowserFeatureModel.refreshCounts` | new row | 1781 / 2771 | 1000 | over (off the first paint) |
| Cold open to Home ready (iOS) | ios | `LibraryFeatureModel.bootstrap + awaitReadModels` | 1526 / 2284 | 2190 / 3266 (load 12; see round 2) | 1000 | over (off the first paint) |
| Cold open to Home counts (iOS) | ios | `LibraryFeatureModel.bootstrap (initial Home projection)` | new row | 1041 / 1185 | 1000 | over |
| Due counts refresh | mac+ios | `LibraryDueCountsModel.refresh(asOf:)` | 0.04 / 0.05 | 0.04 / 0.05 | 200 | ok |
| Home refresh (iOS) | ios | `LibraryFeatureModel.refresh(asOf:)` | 5.5 / 6.0 | 4.9 / 5.2 | 200 | ok |
| Home scope switch (Mac) | mac | `ItemBrowserFeatureModel.loadHome(scope:) + courseProgress(in:)` | 17.9 / 174 | 15.5 / 56.1 | 200 | ok |
| Sidebar due counts (Mac) | mac | `DeckListFeatureModel.refreshCounts(asOf:)` | 2.4 / 2.6 | 2.2 / 2.5 | 200 | ok |
| Home scope switch (iOS) | ios | `LibraryFeatureModel.scopeSummary(for:) + courseProgress(in:)` | 2.6 / 19.7 | 2.4 / 17.4 | 200 | ok |
| Home statistics panel (warm) | mac+ios | `StatisticsWorkspace.home(scope:).refresh(force: false)` | 0.03 / 311 | 0.03 / 301 | 200 | over |
| Home upcoming chart | mac+ios | `ScopeHomeUpcoming.days(points:asOf:rollover:)` | 0.08 / 0.08 | 0.07 / 0.08 | 50 | ok |
| First Browse open after launch (Mac) | mac | `ItemBrowserFeatureModel.load(scope: .allDecks) on a newly opened library` | new row | 105 / 250 | 200 | over |
| First Library open after launch (iOS) | ios | `LibraryFeatureModel.loadBrowse(scope:) on a newly opened library` | new row | 99.2 / 108 | 200 | at-risk-iphone |
| Open Browse, all decks (Mac) | mac | `ItemBrowserFeatureModel.load(scope: .allDecks)` | 0.03 / 0.04 | 0.03 / 0.03 | 200 | ok |
| Browse deck switch (Mac) | mac | `ItemBrowserFeatureModel.load(scope: .deck)` | 0.03 / 13.6 | 0.03 / 43.7 | 200 | ok |
| Browse search text (Mac) | mac | `ItemBrowserFeatureModel.searchText → LibrarySearchExecution.filter` | 23.5 / 24.3 | 23.2 / 24.3 | 200 | ok |
| Browse search tag (Mac) | mac | `ItemBrowserFeatureModel.searchText → LibrarySearchExecution.filter` | 24.5 / 25.2 | 24.2 / 25.1 | 200 | ok |
| Browse search is:due (Mac) | mac | `ItemBrowserFeatureModel.searchText → LibrarySearchExecution.filter` | 2.1 / 2.2 | 2.1 / 2.2 | 200 | ok |
| Browse search deck:<largest> (Mac) | mac | `ItemBrowserFeatureModel.searchText → LibrarySearchExecution.filter` | 2.4 / 2.5 | 2.3 / 2.4 | 200 | ok |
| Browse search added:7 (Mac) | mac | `ItemBrowserFeatureModel.searchText → LibrarySearchExecution.filter` | 20.1 / 20.8 | 19.5 / 20.0 | 200 | ok |
| Browse search is:new (Mac) | mac | `ItemBrowserFeatureModel.searchText → LibrarySearchExecution.filter` | 27.9 / 28.9 | 26.9 / 27.8 | 200 | ok |
| Browse sort by title (Mac) | mac | `ItemBrowserFeatureModel.tableSort (detached sort)` | 331 / 345 | 332 / 344 | 200 | over |
| Browse page change (Mac) | mac | `ItemBrowserPagination + visibleItems slice` | 0.03 / 0.03 | 0.03 / 0.03 | 50 | ok |
| Browse body pass, all (Mac) | mac | `ItemBrowserView body: browserItems, selectedAffectedItemIDs, pagination, subtitle` | 0.32 / 0.35 | 0.31 / 0.34 | 50 | ok |
| Browse body pass, needs attention (Mac) | mac | `ItemBrowserView body: browserItems, selectedAffectedItemIDs, pagination, subtitle` | 0.34 / 0.35 | 0.35 / 0.35 | 50 | ok |
| Open Library, all decks (iOS) | ios | `LibraryFeatureModel.loadBrowse(scope:) + LibraryView row diff` | 0.03 / 0.06 | 0.02 / 0.06 | 200 | ok |
| Library filter menu options (iOS body) | ios | `LibraryView.filterOptions per body evaluation (facets cached per load)` | 23.4 / 24.2 | 0.20 / 0.22 | 50 | ok |
| Library filter facets per load (iOS, detached) | ios | `LibraryFilterRowFacets(rows:) in LibraryView.load` | new row | 24.5 / 25.3 | 200 | ok |
| Library search the (iOS) | ios | `LibraryFeatureModel.search + ItemBrowsing.arrange (detached)` | 25.9 / 37.8 | 26.6 / 28.9 | 200 | ok |
| Library search tag:verb (iOS) | ios | `LibraryFeatureModel.search + ItemBrowsing.arrange (detached)` | 24.0 / 24.7 | 24.8 / 25.5 | 200 | ok |
| Library search is:due (iOS) | ios | `LibraryFeatureModel.search + ItemBrowsing.arrange (detached)` | 2.1 / 2.2 | 2.1 / 2.2 | 200 | ok |
| Library sort change (iOS) | ios | `ItemBrowsing.arrange (detached)` | 13.4 / 126 | 14.3 / 132 | 200 | at-risk-iphone |
| Tag usage list | mac+ios | `LibraryFeatureModel.tagUsage()` | 51.7 / 54.1 | 53.7 / 57.4 | 200 | ok |
| Open item editor | mac+ios | `library.item(id:) + cardMaturityDetails + ItemEditorDraft` | 0.10 / 0.12 | 0.10 / 0.13 | 200 | ok |
| Save item edit, row updated (Mac) | mac | `ItemBrowserFeatureModel.updateItem(id:fieldSpans:…)` | 2.3 / 2.9 | 2.1 / 2.6 | 200 | ok |
| Save item edit, counts settled (Mac) | mac | `ItemBrowserFeatureModel.updateItem(id:fieldSpans:…) + committed refresh` | 702 / 720 | 235 / 250 | 200 | over |
| Save item edit (iOS) | ios | `LibraryFeatureModel.commitItemEdit(_:)` | 426 / 448 | 246 / 295 | 200 | over |
| Create item (Mac) | mac | `ItemBrowserFeatureModel.addItem(fieldSpans:deckID:)` | 989 / 1375 | 321 / 351 | 200 | over |
| Create item (iOS) | ios | `LibraryFeatureModel.createItem(itemType:deckID:values:)` | 407 / 1510 | 144 / 247 | 200 | over |
| Duplicate check while typing | mac+ios | `LibrarySearchExecution.possibleDuplicates` | 3.3 / 155 | 1.6 / 90.8 | 50 | over |
| Bulk add tag, 100 items (Mac) | mac | `ItemBrowserFeatureModel.changeTag(adding:itemIDs:)` | 1353 / 1466 | 457 / 482 | 200 | over |
| Bulk add tag, 1,000 items (Mac) | mac | `ItemBrowserFeatureModel.changeTag(adding:itemIDs:)` | 1918 / 1932 | 1039 / 1085 | 1000 | over |
| Bulk move 100 items to deck (Mac) | mac | `ItemBrowserFeatureModel.moveItems(ids:to:)` | 1394 / 1624 | 448 / 597 | 200 | over |
| Undo organization batch (Mac) | mac | `ItemBrowserFeatureModel.undoLastOrganizationBatch` | 1081 / 1081 | 363 / 363 | 200 | over |
| Start study, all decks (Mac) | mac | `StudyModel.startSession → continueOrStart` | 174 / 201 | 158 / 162 | 200 | at-risk-iphone |
| Start study, all decks (iOS) | ios | `LibraryFeatureModel.beginStudy → continueOrStart` | 174 / 216 | 163 / 171 | 200 | at-risk-iphone |
| Start study, largest deck (Mac) | mac | `StudyModel.startSession(scope: .deck)` | 232 / 266 | 226 / 241 | 200 | over |
| Reveal answer | mac+ios | `StudyFeatureModel.revealAnswer() + draft persistence` | not comparable (0.00 / 0.00) | 0.53 / 1.3 | 50 | ok |
| Grade 1 and advance | mac+ios | `StudyFeatureModel.grade(_:) → submitReview + advance + session snapshot` | 4.6 / 7.1 | 5.3 / 75.5 | 50 | over |
| Grade 2 and advance | mac+ios | `StudyFeatureModel.grade(_:) → submitReview + advance + session snapshot` | 4.4 / 6.1 | 6.0 / 83.7 | 50 | over |
| Grade 3 and advance | mac+ios | `StudyFeatureModel.grade(_:) → submitReview + advance + session snapshot` | 4.3 / 314 | 4.5 / 11.9 | 50 | ok |
| Grade 4 and advance | mac+ios | `StudyFeatureModel.grade(_:) → submitReview + advance + session snapshot` | 296 / 322 | 6.5 / 8.1 | 50 | ok |
| Undo last grade | mac+ios | `StudyFeatureModel.undoLastGrade() → revertReview` | 6.0 / 11.7 | 50.4 / 225 | 50 | over |
| Change grade | mac+ios | `StudyFeatureModel.changeLastGrade(to:) → revertReview + submitReview` | 861 / 1009 | 7.8 / 73.9 | 50 | over |
| Skip card | mac+ios | `StudyFeatureModel.skipCurrentCard()` | 358 / 752 | 0.01 / 1.7 | 50 | ok |
| Typed answer check | mac+ios | `StudyFeatureModel.updateTypedAnswer + submitTypedAnswer` | not comparable (0.00 / 0.00) | 1.4 / 1.7 | 50 | ok |
| Refresh after study (Mac) | mac | `DeckListFeatureModel.refreshCounts + ItemBrowserFeatureModel.refreshSchedules + SchedulingModel.requestAutomaticMaintenance` | 590 / 1609 | 557 / 969 | 200 | over |
| Grade and settle Home (iOS) | ios | `StudyFeatureModel.grade → onMutation → LibraryFeatureModel read models` | 199 / 251 | 115 / 129 | 200 | at-risk-iphone |
| End study session (iOS) | ios | `LibraryFeatureModel.endStudy()` | 203 / 203 | 47.1 / 47.1 | 200 | ok |
| Open Statistics (first after launch) | mac+ios | `StatisticsWorkspace.report().refresh on a newly opened library` | new row | 1938 / 2342 | 200 | over |
| Open Statistics (cold evidence) | mac+ios | `StatisticsFeatureModel.refresh with an empty source cache (iOS before this change)` | 1808 / 2035 | 234 / 236 | 200 | over |
| Open Statistics from Home (iOS) | ios | `StatisticsWorkspace.makeReport(…).refresh (evidence shared with Home)` | 791 / 821 | 218 / 225 | 200 | over |
| Open Statistics (retained) | mac+ios | `StatisticsWorkspace.report().refresh(force: false)` | 0.02 / 0.04 | 0.02 / 0.04 | 200 | ok |
| Statistics period Today | mac+ios | `StatisticsFeatureModel.query.period → refresh` | 0.03 / 0.04 | 0.03 / 0.04 | 200 | ok |
| Statistics period 7 Days | mac+ios | `StatisticsFeatureModel.query.period → refresh` | 0.02 / 0.03 | 0.03 / 0.03 | 200 | ok |
| Statistics period 30 Days | mac+ios | `StatisticsFeatureModel.query.period → refresh` | 0.03 / 0.04 | 0.03 / 0.06 | 200 | ok |
| Statistics period 90 Days | mac+ios | `StatisticsFeatureModel.query.period → refresh` | 0.03 / 0.03 | 0.03 / 0.03 | 200 | ok |
| Statistics period Year | mac+ios | `StatisticsFeatureModel.query.period → refresh` | 0.03 / 0.04 | 0.03 / 0.06 | 200 | ok |
| Statistics period All Time | mac+ios | `StatisticsFeatureModel.query.period → refresh` | 0.03 / 0.03 | 0.03 / 0.04 | 200 | ok |
| Statistics period Custom | mac+ios | `StatisticsFeatureModel.query.period → refresh` | 0.03 / 0.04 | 0.03 / 0.05 | 200 | ok |
| Statistics deck filter | mac+ios | `StatisticsFeatureModel.query.scope → refresh` | 557 / 1765 | 139 / 219 | 200 | over |
| Statistics after a grade | mac+ios | `StatisticsFeatureModel.refresh after one review commit` | 3776 / 3978 | 265 / 276 | 200 | over |
| Statistics section derivations (All Time) | mac+ios | `StatisticsView section bodies: series filters, review splits, years` | 0.38 / 0.56 | 0.36 / 0.38 | 50 | ok |
| Statistics body export document (All Time) | mac+ios | `StatisticsView.body → StatisticsCSV(snapshot.csv)` | 3.6 / 4.0 | 3.6 / 3.7 | 50 | ok |
| Forecast simulation | mac+ios | `StatisticsFeatureModel.simulate()` | 2249 / 2250 | 679 / 689 | 1000 | at-risk-iphone |
| Workload preview (deck limit edit) | mac+ios | `DeckWorkloadPreviewModel.update(limit:) + settle` | 1684 / 1738 | 168 / 176 | 200 | at-risk-iphone |
| Open item type studio | mac+ios | `ItemTypesFeatureModel.load + select + beginEditing` | 2.9 / 3.1 | 2.8 / 2.9 | 200 | ok |
| Save item type (unchanged) | mac+ios | `ItemTypesFeatureModel.prepareSave + commitSave` | 52.8 / 1954 | 47.0 / 862 | 200 | over |
| Type chooser for deck | mac+ios | `LibraryFeatureFactory.authoring.choices(for:)` | 3.7 / 18.0 | 2.6 / 46.6 | 200 | ok |
| Known words list | mac+ios | `PersonalVocabulary.vocabularyStatuses(language:)` | 0.01 / 0.02 | 0.02 / 0.03 | 200 | ok |
| Known words first rows (largest language) | mac+ios | `KnownWordsIndex.cachedGroups(for:language:packRoot:)` | new row | 141 / 146 | 200 | at-risk-iphone |
| Known words grouping (largest language) | mac+ios | `KnownWordsIndex.groups(for:language:packRoot:)` | 875 / 1460 | 186 / 194 | 200 | at-risk-iphone |
| Reading highlight snapshot | mac+ios | `PersonalVocabulary.vocabularySnapshot(language:)` | 535 / 687 | 0.02 / 0.04 | 200 | ok |
| Open word capture | mac+ios | `WordCaptureModel.start(deckID:)` | 11.0 / 13.4 | 8.8 / 9.3 | 200 | ok |
| Dictionary lookup (debounce excluded) | mac+ios | `DictionaryLookupModel.lookup(query:packURL:)` | 0.12 / 0.37 | 0.09 / 0.17 | 200 | ok |
| Import preview, CSV (select file) | mac | `ImportModel.selectFile(_:)` | 0.03 / 0.07 | 0.02 / 0.03 | 50 | ok |
| Import commit, CSV 500 rows | mac | `ImportModel.importSelected(scope:)` | 2776 / 3812 | 942 / 1021 | 2000 | at-risk-iphone |
| Import commit, JSON 500 rows | mac | `ImportModel.importSelected(scope:)` | 2837 / 3710 | 872 / 938 | 2000 | at-risk-iphone |
| Import preview, JSON 500 rows (iOS) | ios | `ImportView.preparePreview: copy + JSONImportAdapter.parseCollectingRowIssues (main actor)` | 6.3 / 11.1 | 5.8 / 7.5 | 50 | ok |
| Import preview, CSV 500 rows (iOS) | ios | `ImportView.preparePreview: copy + CSVImportAdapter.parseCollectingRowIssues (main actor)` | 0.72 / 0.73 | 0.79 / 0.80 | 50 | ok |
| Export portable deck (largest) | mac+ios | `PortableDeckTransferModel.exportDeck(id:to:)` | not comparable (0.08 / 1.3) | 6218 / 6650 | 10000 | at-risk-iphone |
| Import portable deck (largest, fresh library) | mac+ios | `NativeLibraryCommands.importDeck → importPortableDeck` | not reached (export failed) | 33935 / 33935 | 15000 | over |
| Backup create + verify | mac+ios | `LibraryBackupFeatureModel.prepareBackup()` | not comparable (failed, 1824) | 60442 / 60442 | 30000 | over |
| Backup verify (Restore review) | mac+ios | `LibraryBackupFeatureModel.reviewRestore(from:)` | not reached (backup failed) | 5325 / 5325 | 30000 | ok |
| Restore backup | mac+ios | `LibraryBackupFeatureModel.confirmRestore()` | not reached (backup failed) | 58902 / 58902 | 60000 | at-risk-iphone |
| Missing media check | mac+ios | `MissingMediaCheckModel.check()` | 9960 / 12311 | 686 / 697 | 2000 | ok |
| Sync status refresh | mac+ios | `LibraryFeatureModel.refreshSyncStatus()` | 0.01 / 0.01 | 0.01 / 0.01 | 50 | ok |


### Round 2: cold open, media, vocabulary, backup, and portable decks

Measured with media and vocabulary packs on a shared machine. Other benchmark
and build jobs held the load average between 11 and 22, so every row runs
slower than on an idle Mac. "Before" is `perf/interaction-benchmarks` at
`ec9c0b0`, measured in the same session. Where load made wall-clock comparison
unreliable, the cold maturity read was also compared in one process. The new
read took 720 ms against 910 ms for the previous one.

| Interaction | Before median / p95 (ms) | After median / p95 (ms) |
| --- | ---: | ---: |
| Cold open to Home ready (Mac) | 1083 / 1692 | 645 / 695 |
| Cold open to Home ready (iOS, maturity settled) | 1553 / 2040 | 2190 / 3266 |
| Cold open to Home counts (iOS) | new row | 1041 / 1185 |
| Known words first rows (largest language) | 535 / 546 | 141 / 146 |
| Known words grouping (largest language) | 1041 / 1231 | 186 / 194 |
| Reading highlight snapshot | 457 / 467 | 0.02 / 0.04 |
| Missing media check | 2397 / 3407 | 686 / 697 |
| Export portable deck (largest) | failed: unsupported media format | 6218 / 6650 |
| Backup create + verify | failed: embedded library unreadable | 60442 / 60442 |
| Restore backup | not reached | 58902 / 58902 |

The iOS "maturity settled" row shows no gain because it waits for the full
Home refresh. That refresh runs the same due-count queries as the initial
projection, and load inflated it the most. The rows that set first paint are
"Home ready (Mac)" and "Home counts (iOS)".

## What changed

- **Cold open.** The Mac now opens like iOS. Home shows the counts from a
  projection that reads no maturity evidence (`initialHomeSnapshot`). Then
  `DeckListFeatureModel.refreshCounts` and `ItemBrowserFeatureModel.refreshCounts` fill in the
  new/learning/mature breakdown in place. Until then, `ScopeCardCountsView`
  shows new, learning, and review counts. The cold maturity read now decodes
  only the review fields maturity uses and skips the scheduling audit. It
  orders each card's reviews in memory instead of having SQLite sort every log
  blob. Guards: `coldMaturityTotalsMatchPerCardEvaluationFromFullReviewLogs`
  and `launchHomeProjectionSkipsMaturityAndAgreesWithTheFullRead` (no review
  decoded before Home).
- **Missing media check.** The check pages through only the items whose fields
  contain an attachment. It uses keyset paging on `(created_at, id)` with a
  byte prefilter on the stored fields. Files are confirmed against one
  directory listing. Unconfirmed references still go through
  `MediaStore.resolve`, so symlinks, invalid names, and unreadable files are
  reported as before. Guards: `MediaReferencePagingTests` and
  `attachmentScanMatchesResolvingEveryItemRecord`.
- **Known words and reading highlight.** Match keys normalize Unicode and
  dominated both passes. Grouping computes each status's key once and reuses
  it for the dictionary lookups. A bounded, process-wide memo
  (`MatchKeyTable`) keeps the keys between passes. The decoded headword
  projection stays in memory while its file is unchanged. Reading snapshots
  are cached per language under the vocabulary cache token. Guards:
  `memoizedMatchKeysAreExactAndReusedAcrossGroupingPasses` (no key computed
  twice), `knownWordGroupingMatchesRecomputingKeysForEveryLookup`,
  `memoizedHeadwordProjectionFollowsTheFileOnDisk`, and
  `VocabularySnapshotEquivalenceTests`.
- **Backup verification failed on real libraries.** A library is in WAL mode
  once statistics open a concurrent reader. The SQLite backup API copies the
  WAL flag in the header, so the snapshot was WAL-marked too. The read-only
  inspection could not create its `-shm` file and reported that the embedded
  library could not be read. Test libraries never entered WAL, which is why
  the unit tests passed. The snapshot is now switched to
  `journal_mode = DELETE` before archiving. Guard:
  `backupOfAWALModeLibraryVerifiesAndRestores`.
- **Portable export rejected TIFF images.** Portable format version 11 adds
  TIFF, HEIC, AAC, CAF, and M4V media. A deck is written in version 11 only
  when it contains one of these formats, so older readers still open other
  decks. Any other unsupported format now gives an error that names the
  extension and suggests a conversion. Guards: `PortableDeckMediaFormatTests`.
- **Saving, creating, moving, tagging, and importing items.** After any item
  change, the study-relation projection (sibling families and ordered works)
  decoded and recomputed every item in the library. That took about 2 s per
  save on the benchmark library. Item triggers now record the changed items in
  `study_relation_dirty_items` (schema 41). The refresh recomputes only those
  items and the ordered works (`Poem Line`, `Prose Unit`) whose deck and type
  they touch. Item-type changes and batches of more than 2,000 changed items
  still rebuild everything. Guards:
  `NeoAnkiCore/Tests/NeoAnkiCoreTests/StudyRelationRefreshTests.swift`. They
  check equivalence with a full rebuild across reorders, duplicate ordinals,
  deck moves, edits, deletes, and adds; a one-item refresh count with no full
  rebuild; and the v40 → v41 migration.
- **Missing media check.** Paging item records sorted every item, fields
  included, for each page of 200, and fetched each item's cards with a
  separate query. Pages now walk a new `idx_items_created_at_id` index (schema
  41), and card identifiers come from one query per page. The full paging pass
  went from 6.1 s to 1.3 s; what remains is item decoding. Guard:
  `NeoAnkiCore/Tests/NeoAnkiCoreTests/ItemRecordPagingTests.swift`.
- **iOS Library filter menu.** Each body evaluation sorted every row's tags and
  item types. The facets are now computed off the main actor once per load
  (`LibraryFilterRowFacets`). Guard: `cachedRowFacetsProduceTheSameFilterOptions`.
- **iOS Statistics tab.** The tab now builds its report from
  `StatisticsWorkspace.makeReport`. It shares the evidence Home already loaded
  instead of starting a second full read. Guard:
  `freshReportsShareEvidenceWithHomeButStartAtDefaults`.
- **Statistics export.** The CSV was built on every Statistics body evaluation.
  It is now built when Export is chosen.
- **Statistics after a grade, cold evidence, and the deck filter.** Every
  review changed the statistics revision, and the reader then decoded every
  card and review log and re-evaluated maturity for every card. The reader now
  keeps a `StatisticsLibraryProjection` and patches it from the `api_changes`
  journal. A grade re-reads one card, its active review history, and its
  introductions. A missing or rewritten anchor row, gaps, item-type or library
  changes, unresolvable reviews, and batches of more than 2,000 cards rebuild
  it from scratch. Tables outside the journal are checked by fingerprint:
  scheduler assignments, parameter sets, and new-card introductions. Guards:
  `NeoAnkiCore/Tests/NeoAnkiCoreTests/StatisticsIncrementalSourceTests.swift`.
  They compare a patched source with a fresh read across grades, reverts,
  suspends, edits, moves, deletes, creates, and deck limits, check that one
  grade decodes one card and two logs, and check that a replaced journal
  rebuilds.
- **Statistics engine.** `StatisticsEngine.snapshot` went from about 500 ms to
  about 100–220 ms per query on the benchmark library. Study-day boundaries,
  including the next rollover, come from one cached interval table. The
  maturity history is replayed card by card instead of sorting all 176,000
  evidence events. Evidence is classified in single passes, a shared
  retrievability engine is built once per parameter set, and skill names are
  formatted only for a skill filter. A temporary oracle compared all 53
  benchmark queries with the previous engine on the real library. Only weekly
  "Active minutes" differed, in the last floating-point bit, because both
  engines sum a dictionary in its iteration order. Guard:
  `perCardMaturityReplayEqualsTheLibraryWideReplay`.
- **First Statistics visit after launch.** The first read decodes all evidence
  events and review logs as JSON. Both are now decoded across cores in
  20,000-row batches, in their original order, and the event read can be
  cancelled between batches. Guard:
  `parallelPayloadDecodingMatchesASequentialDecodeInOrder`.
- **Forecast and workload simulation.** The 32 seeded runs are independent,
  so they now run in parallel. Each run checks for cancellation. Schedulers,
  day boundaries, deck-limit chains, interval-variation keys, and each card's
  starting retrievability are prepared once per forecast instead of once per
  run and day. The results are bit-identical. Deck Settings now starts its
  first workload projection at once and debounces later edits by 100 ms
  instead of 350 ms. Guards:
  `NeoAnkiCore/Tests/NeoAnkiCoreTests/StatisticsForecastEquivalenceTests.swift`
  checks the forecast and the deck projection against a copy of the
  sequential simulator, and checks that cancellation stops the runs. Also
  `workloadPreviewStartsAtOnceAndDebouncesOnlyLaterEdits`.
- **Grade, skip, and change grade onto a new card.** Before showing a new card,
  Study asks whether it is still admitted today. That ran the whole eligibility
  query, ranking about 12,000 new cards against limits and sibling rules, in
  40–55 ms and up to 300 ms under load. `isNewStudyCardEligible` now reads only
  the cards that can decide this card's rank: the card itself when no limited
  deck holds it, or else the earlier cards in the subtree of its topmost limited
  deck. It takes 1–2 ms. Guards:
  `NeoAnkiCore/Tests/NeoAnkiCoreTests/NewCardEligibilityCheckTests.swift`
  compares every new card, scope, and day with the full query. A plan check
  ensures the restricted query never scans the new-card pool.
- **Counts settling after a write.** Home, deck, and sidebar counts, the
  tomorrow figure, and the device due snapshot applied the sibling-family rules
  to every waiting new card. They now cut each limited deck's new cards to their
  admissible prefix first (`countedEligibleDueCardsCTE`), as Study already did.
  Exhausted decks are excluded before the family check. Scope summaries after a
  write went from about 320 ms to 60 ms. Guard:
  `countedEligibilityAdmitsTheSameCardsAsTheFullQuery`.
- **Maturity after study.** Writes outside the change journal, such as
  scheduler bookkeeping, learning time, and session state, changed the
  connection token. That rebuilt the maturity projection from every review log,
  about 1 s. The projection is now kept when the journal cursor has not moved.
  Guards: `NeoAnkiCore/Tests/NeoAnkiCoreTests/MaturityProjectionRefreshTests.swift`.

## Remaining over target

- **Statistics after a grade, about 270 ms, cold evidence, about 235 ms, and
  the deck filter, about 220 ms p95.** About 80 % of this is one
  `StatisticsEngine.snapshot` for the default All Time report. It is a full
  projection over 20,000 reviews and 27,000 cards; the source read is now
  incremental. The previous report stays visible while it runs off the main
  actor. Getting under 200 ms needs an engine that patches its own
  aggregates, or a per-scope snapshot cache.
- **First Statistics visit after launch, about 1.9 s.** Most of this is SQLite
  reading about 107 MB of evidence-event JSON. A profile shows `pread` waiting
  for the disk, then the parallel JSON decode. It runs off the main actor, and
  the event read can be cancelled between batches. A compact evidence format,
  or a persisted decoded cache, would be needed to go further.
- **Forecast simulation, about 680 ms.** This is within the 1 s heavy-operation
  bound on the Mac and at risk on the iPhone. It runs detached with progress
  and can be cancelled.
- **Counts settling after an edit, create, or bulk change, about 250–600 ms.**
  The edited row appears within 3 ms (`Save item edit, row updated`), and the
  write itself is a small part of the total. The rest is reading, off the main
  actor. On the Mac, `ItemBrowserFeatureModel` reloads every browse row (about 100 ms) after its
  own writes. The scope summary and deck counts scan the card table (about
  60 ms each). Patching only the changed browse rows would remove the largest
  part. A larger SQLite page cache made no measurable difference.
- **Grade, undo, and change grade p95, about 75–225 ms.** The medians are
  5–8 ms. The tail is harness contention: Home models built by earlier sections
  reload Home on the primary connection after every write, and a timed grade or
  undo waits behind them. In the app, Home skips those reloads during Study.
  Run alone, undo is 8 ms median.
- **Cold open on iOS, about 1.0–1.2 s to Home counts.** Bootstrap and
  migrations take about 25 ms. The time goes to the due-count reads that open
  before the initial projection: `dueSnapshot`, `countDueCardsGroupedByDeck`,
  and `cardScheduleTotals`. The counts work owns these. On the Mac, the
  maturity breakdown now fills in after first paint, about 1.1 s later. That
  pass repeats the count queries.
- **Browse sort by title, about 330 ms.** A locale-aware
  `localizedStandard` comparison over 17,000 rows. It runs detached, and the
  table keeps its previous order until the sort finishes.
- **Known words, first open after launch.** The match-key memo starts
  empty, so the first grouping in a session costs about 400 ms. Later opens
  take about 150–190 ms. Building a headword projection for a newly
  installed pack still reads every pack once. That took about 7 s on the
  benchmark packs, with progress shown.
- **First Browse open after launch, about 250 ms p95 on the Mac.** This
  decodes every browse row from SQLite.
- **Backup create + verify, about 60 s, and restore, about 59 s.** The
  benchmark library is a 557 MB database plus 442 MB of media. Creating the
  backup hashes every byte while writing it, and verification hashes it again.
  Both run off the main actor with progress. These numbers were measured
  under heavy machine load.
- **Import portable deck (largest), about 34 s.** This row became measurable
  only once export succeeded. Item and media ingest dominate it.

## Profiling one interaction

Set `NEOANKI_BENCH_ONLY` and `NEOANKI_BENCH_PROGRESS`, wait for the row's
`begin=` line, and run `sample` on the `swiftpm-testing-helper` process.
`xctrace record --template 'Time Profiler' --attach PID` also works from the
command line. Do not open Instruments or any other GUI.
