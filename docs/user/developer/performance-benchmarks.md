---
title: Interaction performance benchmarks
description: Measure the latency of every Mac and iPhone interaction against a copy of a real library, and read the current results and remaining hotspots.
audience: developer
parent: Developer Guide
permalink: /user/developer/performance-benchmarks/
---

# Interaction performance benchmarks

`Tests/NeoAnki2Tests/RealLibraryInteractionBenchmarkTests.swift` drives each
user interaction through the code path its view uses: the Mac `ItemsModel`,
`DecksModel`, and `StudyModel`, the iOS `LibraryFeatureModel`, and the shared
feature, repository, and store layers. It is headless. No window, Simulator,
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
access and `-Xswiftc -DDEBUG` for the Mac test target's UI-test seams. None of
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

Cells marked "not comparable" come from the first harness version, which
exhausted the study queue, measured freshly constructed models, or used the
wrong export extension. Those rows measured almost nothing. Their after values
are the first valid measurements.

| Interaction | Platform | Code path | Before median / p95 (ms) | After median / p95 (ms) | Target (ms) | Status |
| --- | --- | --- | ---: | ---: | ---: | --- |
| Cold open to Home ready (Mac) | mac | `SQLiteLibraryRepository.bootstrap + initialHomeSnapshot + DecksModel/ItemsModel.applyColdHomeSnapshot` | 1166 / 1692 | 645 / 695 | 1000 | at-risk-iphone |
| Cold open, maturity filled in (Mac) | mac | `initial Home apply + DecksModel/ItemsModel.refreshCounts` | new row | 1781 / 2771 | 1000 | over (off the first paint) |
| Cold open to Home ready (iOS) | ios | `LibraryFeatureModel.bootstrap + awaitReadModels` | 1526 / 2284 | 2190 / 3266 (load 12; see round 2) | 1000 | over (off the first paint) |
| Cold open to Home counts (iOS) | ios | `LibraryFeatureModel.bootstrap (initial Home projection)` | new row | 1041 / 1185 | 1000 | over |
| Due counts refresh | mac+ios | `LibraryDueCountsModel.refresh(asOf:)` | 0.04 / 0.05 | 0.04 / 0.05 | 200 | ok |
| Home refresh (iOS) | ios | `LibraryFeatureModel.refresh(asOf:)` | 5.5 / 6.0 | 4.9 / 5.2 | 200 | ok |
| Home scope switch (Mac) | mac | `ItemsModel.loadHome(scope:) + courseProgress(in:)` | 17.9 / 174 | 15.5 / 56.1 | 200 | ok |
| Sidebar due counts (Mac) | mac | `DecksModel.refreshCounts(asOf:)` | 2.4 / 2.6 | 2.2 / 2.5 | 200 | ok |
| Home scope switch (iOS) | ios | `LibraryFeatureModel.scopeSummary(for:) + courseProgress(in:)` | 2.6 / 19.7 | 2.4 / 17.4 | 200 | ok |
| Home statistics panel (warm) | mac+ios | `StatisticsWorkspace.home(scope:).refresh(force: false)` | 0.03 / 311 | 0.03 / 301 | 200 | over |
| Home upcoming chart | mac+ios | `ScopeHomeUpcoming.days(points:asOf:rollover:)` | 0.08 / 0.08 | 0.07 / 0.08 | 50 | ok |
| First Browse open after launch (Mac) | mac | `ItemsModel.load(scope: .allDecks) on a newly opened library` | new row | 105 / 250 | 200 | over |
| First Library open after launch (iOS) | ios | `LibraryFeatureModel.loadBrowse(scope:) on a newly opened library` | new row | 99.2 / 108 | 200 | at-risk-iphone |
| Open Browse, all decks (Mac) | mac | `ItemsModel.load(scope: .allDecks)` | 0.03 / 0.04 | 0.03 / 0.03 | 200 | ok |
| Browse deck switch (Mac) | mac | `ItemsModel.load(scope: .deck)` | 0.03 / 13.6 | 0.03 / 43.7 | 200 | ok |
| Browse search text (Mac) | mac | `ItemsModel.searchText → LibrarySearchExecution.filter` | 23.5 / 24.3 | 23.2 / 24.3 | 200 | ok |
| Browse search tag (Mac) | mac | `ItemsModel.searchText → LibrarySearchExecution.filter` | 24.5 / 25.2 | 24.2 / 25.1 | 200 | ok |
| Browse search is:due (Mac) | mac | `ItemsModel.searchText → LibrarySearchExecution.filter` | 2.1 / 2.2 | 2.1 / 2.2 | 200 | ok |
| Browse search deck:<largest> (Mac) | mac | `ItemsModel.searchText → LibrarySearchExecution.filter` | 2.4 / 2.5 | 2.3 / 2.4 | 200 | ok |
| Browse search added:7 (Mac) | mac | `ItemsModel.searchText → LibrarySearchExecution.filter` | 20.1 / 20.8 | 19.5 / 20.0 | 200 | ok |
| Browse search is:new (Mac) | mac | `ItemsModel.searchText → LibrarySearchExecution.filter` | 27.9 / 28.9 | 26.9 / 27.8 | 200 | ok |
| Browse sort by title (Mac) | mac | `ItemsModel.tableSort (detached sort)` | 331 / 345 | 332 / 344 | 200 | over |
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
| Save item edit, row updated (Mac) | mac | `ItemsModel.updateItem(id:fieldSpans:…)` | new row | 2.4 / 2.8 | 200 | ok |
| Save item edit, counts settled (Mac) | mac | `ItemsModel.updateItem(id:fieldSpans:…) + committed refresh` | 2048 / 2891 | 440 / 569 | 200 | over |
| Save item edit (iOS) | ios | `LibraryFeatureModel.commitItemEdit(_:)` | 2117 / 4141 | 326 / 479 | 200 | over |
| Create item (Mac) | mac | `ItemsModel.addItem(fieldSpans:deckID:)` | 2176 / 3033 | 291 / 337 | 200 | over |
| Create item (iOS) | ios | `LibraryFeatureModel.createItem(itemType:deckID:values:)` | 1872 / 3428 | 131 / 230 | 200 | over |
| Duplicate check while typing | mac+ios | `LibrarySearchExecution.possibleDuplicates` | 3.3 / 155 | 1.6 / 90.8 | 50 | over |
| Bulk add tag, 100 items (Mac) | mac | `ItemsModel.changeTag(adding:itemIDs:)` | 2058 / 2486 | 420 / 454 | 200 | over |
| Bulk add tag, 1,000 items (Mac) | mac | `ItemsModel.changeTag(adding:itemIDs:)` | 2416 / 2676 | 965 / 988 | 1000 | at-risk-iphone |
| Bulk move 100 items to deck (Mac) | mac | `ItemsModel.moveItems(ids:to:)` | 2384 / 3017 | 418 / 449 | 200 | over |
| Undo organization batch (Mac) | mac | `ItemsModel.undoLastOrganizationBatch` | 3634 / 3634 | 345 / 345 | 200 | over |
| Start study, all decks (Mac) | mac | `StudyModel.startSession → continueOrStart` | 174 / 201 | 158 / 162 | 200 | at-risk-iphone |
| Start study, all decks (iOS) | ios | `LibraryFeatureModel.beginStudy → continueOrStart` | 174 / 216 | 163 / 171 | 200 | at-risk-iphone |
| Start study, largest deck (Mac) | mac | `StudyModel.startSession(scope: .deck)` | 232 / 266 | 226 / 241 | 200 | over |
| Reveal answer | mac+ios | `StudyFeatureModel.revealAnswer() + draft persistence` | not comparable (0.00 / 0.00) | 0.53 / 1.3 | 50 | ok |
| Grade 1 and advance | mac+ios | `StudyFeatureModel.grade(_:) → submitReview + advance + session snapshot` | not comparable (10.6 / 50.5) | 47.8 / 54.0 | 50 | over |
| Grade 2 and advance | mac+ios | `StudyFeatureModel.grade(_:) → submitReview + advance + session snapshot` | not comparable (48.2 / 49.8) | 47.6 / 57.2 | 50 | over |
| Grade 3 and advance | mac+ios | `StudyFeatureModel.grade(_:) → submitReview + advance + session snapshot` | not comparable (36.3 / 51.7) | 4.9 / 47.9 | 50 | at-risk-iphone |
| Grade 4 and advance | mac+ios | `StudyFeatureModel.grade(_:) → submitReview + advance + session snapshot` | not comparable (2.7 / 3.9) | 26.5 / 49.0 | 50 | at-risk-iphone |
| Undo last grade | mac+ios | `StudyFeatureModel.undoLastGrade() → revertReview` | not comparable (0.00 / 0.00) | 2.6 / 3.0 | 50 | ok |
| Change grade | mac+ios | `StudyFeatureModel.changeLastGrade(to:) → revertReview + submitReview` | not comparable (0.00 / 0.00) | 6.3 / 67.4 | 50 | over |
| Skip card | mac+ios | `StudyFeatureModel.skipCurrentCard()` | not comparable (0.00 / 0.00) | 0.01 / 44.7 | 50 | at-risk-iphone |
| Typed answer check | mac+ios | `StudyFeatureModel.updateTypedAnswer + submitTypedAnswer` | not comparable (0.00 / 0.00) | 1.4 / 1.7 | 50 | ok |
| Refresh after study (Mac) | mac | `DecksModel.refreshCounts + ItemsModel.refreshSchedules + SchedulingModel.requestAutomaticMaintenance` | not comparable (1355 / 3341) | 423 / 2017 | 200 | over |
| Grade and settle Home (iOS) | ios | `StudyFeatureModel.grade → onMutation → LibraryFeatureModel read models` | 199 / 251 | 115 / 129 | 200 | at-risk-iphone |
| End study session (iOS) | ios | `LibraryFeatureModel.endStudy()` | 203 / 203 | 47.1 / 47.1 | 200 | ok |
| Open Statistics (cold evidence) | mac+ios | `StatisticsFeatureModel.refresh with an empty source cache (iOS before this change)` | 1854 / 2822 | 1664 / 2397 | 200 | over |
| Open Statistics from Home (iOS) | ios | `StatisticsWorkspace.makeReport(…).refresh (evidence shared with Home)` | 757 / 6630 | 759 / 6546 | 200 | over |
| Open Statistics (retained) | mac+ios | `StatisticsWorkspace.report().refresh(force: false)` | 0.02 / 0.04 | 0.02 / 0.04 | 200 | ok |
| Statistics period Today | mac+ios | `StatisticsFeatureModel.query.period → refresh` | 0.03 / 0.04 | 0.03 / 0.04 | 200 | ok |
| Statistics period 7 Days | mac+ios | `StatisticsFeatureModel.query.period → refresh` | 0.02 / 0.03 | 0.03 / 0.03 | 200 | ok |
| Statistics period 30 Days | mac+ios | `StatisticsFeatureModel.query.period → refresh` | 0.03 / 0.04 | 0.03 / 0.06 | 200 | ok |
| Statistics period 90 Days | mac+ios | `StatisticsFeatureModel.query.period → refresh` | 0.03 / 0.03 | 0.03 / 0.03 | 200 | ok |
| Statistics period Year | mac+ios | `StatisticsFeatureModel.query.period → refresh` | 0.03 / 0.04 | 0.03 / 0.06 | 200 | ok |
| Statistics period All Time | mac+ios | `StatisticsFeatureModel.query.period → refresh` | 0.03 / 0.03 | 0.03 / 0.04 | 200 | ok |
| Statistics period Custom | mac+ios | `StatisticsFeatureModel.query.period → refresh` | 0.03 / 0.04 | 0.03 / 0.05 | 200 | ok |
| Statistics deck filter | mac+ios | `StatisticsFeatureModel.query.scope → refresh` | 335 / 760 | 340 / 765 | 200 | over |
| Statistics after a grade | mac+ios | `StatisticsFeatureModel.refresh after one review commit` | not comparable (0.08 / 0.11) | 3468 / 3882 | 200 | over |
| Statistics section derivations (All Time) | mac+ios | `StatisticsView section bodies: series filters, review splits, years` | 0.38 / 0.56 | 0.36 / 0.38 | 50 | ok |
| Statistics body export document (All Time) | mac+ios | `StatisticsView.body → StatisticsCSV(snapshot.csv)` | 3.6 / 4.0 | 3.6 / 3.7 | 50 | ok |
| Forecast simulation | mac+ios | `StatisticsFeatureModel.simulate()` | 1973 / 1998 | 2166 / 2185 | 1000 | over |
| Workload preview (deck limit edit) | mac+ios | `DeckWorkloadPreviewModel.update(limit:) + settle` | 1725 / 2656 | 1737 / 1771 | 200 | over |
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
  `DecksModel.refreshCounts` and `ItemsModel.refreshCounts` fill in the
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

## Remaining over target

- **Statistics after a grade, about 3.5 s, and cold evidence, about 1.7 s.**
  Any review changes the statistics revision, so `StatisticsSourceCache`
  reloads the whole source. That means decoding every card and review log as
  JSON, evaluating maturity for every card, and then a full `StatisticsEngine`
  projection of about 300 ms. The previous snapshot stays visible while this
  runs off the main actor. The fix is to patch the cached source incrementally
  from the review-log and card changes since its revision.
- **Statistics deck filter, about 340 ms.** This is a full engine projection
  per scope. A per-scope projection cache or an incremental engine would fix it.
- **Forecast simulation, about 2.2 s, and workload preview, about 1.7 s.** Both
  are Monte Carlo or day-by-day simulations over every card. They run detached
  with progress. Reducing them needs fewer simulated days or cards rather than
  query work.
- **Home counts settling after a write, about 160 ms of the 420 ms, plus the
  browse reload of about 100 ms.** The edited row appears within 3 ms
  (`Save item edit, row updated`). The remaining time is the background scope
  summary, where tomorrow's new-card admission ranks the eligible pool against
  sibling-family rules, and the browse-row reload. Both run off the main actor.
  The rest is the durable write: card regeneration, change tracking, and the
  sync outbox.
- **Grades, about 48–57 ms p95.** This is one durable review write
  (`submitReview`) plus the queue advance. It is within reach of 50 ms on the
  Mac and at risk on the iPhone.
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
