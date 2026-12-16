---
title: Tests and validation
description: Run NeoAnki2's fast checks, focused suites, documentation gates, and platform builds.
audience: developer
parent: Developer Guide
permalink: /user/developer/testing/
---

# Tests and validation

## Fast contributor loop

Run the same tests as the pre-push merge gate from the repository root:

```bash
./Scripts/test-unit.sh
```

App, Core, tooling, and Chrome companion tests run in parallel. The Chrome
suite uses Node's built-in test runner and needs no npm install. After its
tests pass, the app lane runs the Chrome companion's headless Chromium smoke
test against the fixture API it just compiled. Pass a lane name such as
`./Scripts/test-unit.sh app` to run it on its own. A full local run prints the
log directory and shows diagnostics from any failed lane.

Swift lanes run under `Scripts/run-with-stall-watchdog.py`. If a lane prints
nothing for 15 minutes, which in practice means a deadlocked async test, the
watchdog lists the tests that started without a result, stops the lane, and
exits with status 124. Set `NEOANKI_UNIT_STALL_SECONDS` to change the limit.

Local Swift builds are incremental. Every run executes tests.

The Core lane runs `NeoAnkiCoreTests` and `NeoAnkiFSRSTests`. The app lane runs
root-package unit and model suites, including the four focused visible-sync
regressions. The tooling lane includes the architecture scans.
Use `./Scripts/test-fast.sh` for the broader local headless run, including
the generated fault and three-device sync campaigns, `NeoAnkiFlowTests`, Core
flows, generated API freshness, and documentation validation. Mutation
qualification, shared-platform builds, and unsigned iOS archives are available
through the existing local scripts and manual **Extended validation**
(`.github/workflows/validation.yml`). Performance benchmarks are opt-in. The repository has no UI test
targets: unit tests are the verification layer for the apps' screens too.
[What the tests cover](#what-the-tests-cover) describes how, and what still
needs a person.

## Pre-push validation

Enable the tracked Git hook in this checkout:

```bash
./Scripts/install-git-hooks.sh
```

The hook is the only run of the merge checks; GitHub runs no tests for pull
requests. Commit your changes, integrate current GitHub main, and push from a
clean checkout of the commit you want to send. The hook verifies the current
base, runs all four unit lanes and the Chrome smoke test, and checks the diff
and strict documentation.
Changes to the local API, its generator, or generated reference also run the
API freshness check. When documentation build inputs change, the hook builds
the site with the GitHub Pages Jekyll image and runs the same rendered-site,
headless Chromium, and legacy redirect checks as the publish workflow.
A failure stops the push.

When every check passes, the hook records the commit's tree under
`.build/local-validation/` and starts `Scripts/post-local-validation.sh` in the
background. Once the pushed commit reaches GitHub, it posts the
**Local validation** commit status that branch protection requires before a
merge into `main`; its log is next to the receipt. The release controller
accepts the same status as unit-test evidence for the merged tree. To validate
a commit that is already on GitHub, such as a Dependabot pull request, check it
out cleanly and run `Scripts/githooks/pre-push --head`.

The rendered build needs a running Podman or Docker engine that supports Linux
amd64 containers. Node and npm install the pinned browser tooling on first use.
Run `python3 Scripts/test-docs-build.py` to check the rendered site on its own.

The hook uses Apple Silicon and the exact Xcode build pinned in
`Config/app-unit-xcode-build.txt`. Set `DEVELOPER_DIR` to that Xcode
installation's `Contents/Developer` directory if another Xcode is selected.
Documentation publishing runs after integration and only renders, deploys,
and verifies the published pages.

## Focused suites

Each library's tests live in the test target named after it, so a change to a
library runs its own target first:

| Test target | Tests |
| --- | --- |
| `NeoAnkiApplicationTests` | `NeoAnkiApplication` and `NeoAnkiWidgetContract`, with no CloudKit |
| `NeoAnkiCloudSyncTests` | `NeoAnkiCloudSync`: the sync service, metadata store, SQLite adapter, transports, and bulk-sync simulations |
| `NeoAnkiFeaturesTests` | `NeoAnkiFeatures` models, including the sync convergence contracts that drive them |
| `NeoAnkiSharedUITests` | `NeoAnkiSharedUI` presentation, editor projection, and design-system rules |
| `NeoAnkiMobileTests` | The iOS shell library (`NeoAnkiMobile`): the `IOS*JourneyTests` and app composition |
| `NeoAnki2Tests` | The Mac executable (`@testable import NeoAnki2`) and its journeys |
| `NeoAnkiAPITests`, `NeoAnkiReadingTests`, `NeoAnkiTimedMediaTests`, `NeoAnkiTextEditingTests`, `NeoAnkiVocabularyKitTests`, `NeoAnkiVocabularyCLITests`, `NeoAnkiTemplateMigrationTests`, `PoemDeckBuilderTests`, `ProseDeckBuilderTests` | The module of the same name |

```bash
swift test --filter NeoAnkiAPITests --parallel
swift test --filter NeoAnkiFeaturesTests --parallel
swift test --filter NeoAnkiApplicationTests --parallel
swift test --filter NeoAnkiCloudSyncTests --parallel
swift test --filter NeoAnkiSharedUITests --parallel
swift test --filter NeoAnkiMobileTests --parallel
swift test --filter NeoAnki2Tests --parallel
(cd NeoAnkiCore && swift test --parallel)
```

Use the narrowest relevant suite while iterating, then run `test-unit.sh`
before proposing a change. Performance workflows are slower and have
dedicated scripts under `Scripts/`. The [unified release process](../../RELEASING.md)
selects relevant headless checks.

### Card-editing contracts

Run the editing contracts independently of a device or production library:

```bash
swift test --filter 'ItemEditing|NativeItemEditorHydration|GeneratedDeckEditing|CardEditingRegression'
(cd NeoAnkiCore && swift test --filter ClozeEditingInvariantTests)
```

The suites cover every field kind's hydration, required-value validation,
discard detection, Unicode cloze edits, save/reopen round trips, preservation of
unmodified fields and scheduling history, invalid saves and SQLite write
failures, generated-deck snapshot conflicts and atomicity, and mid-study reloads.
Native Mac tests exercise the actual text adapter and the full bridge-card
editor in an offscreen `NSHostingView`; they never create a window or open the
user's library. The offscreen opening test verifies that the real appearance
callback ran before checking native text values.

These tests do not establish that an installed app's sheet presentation,
focus behavior, iOS bindings, or media pickers work. Do not equate a passing
hydration test with reproduction or resolution of an empty-editor report.
Regression assertions remain enabled when they expose defects; do not replace
them with assertions of the broken behavior or disable them to make CI green.

`NativeCommandCompletionTests` suspends badges, reminders, and widgets across
create, edit, move, delete, deck, and import commands. `LatestAsyncWorkTests`
checks serial execution and bounded pending work. Editor tests check shared
draft conversion, validation parity, save transitions, and actual glyph ink;
study tests check retired cards, deferred repairs, deletion, and stale reads.
Gated reload tests verify that automatic refresh retains explicit browse demand
and that a commit invalidates an older snapshot before it reaches the screen.
Tests that need derived summaries await `awaitReadModels()`. Tests of OS
publication explicitly await `awaitDevicePublication()`; that barrier does not
belong on a Save completion path.

Qualify that the editor contracts actually reject known defects:

```bash
python3 Scripts/check-editor-test-sensitivity.py --list
python3 Scripts/check-editor-test-sensitivity.py --output .build/editor-sensitivity
```

The sensitivity campaign builds an isolated snapshot including dirty and
untracked source. It never mutates the working checkout. A passing executed
baseline is required; only the expected behavioral assertion detects a mutant.
Compilation errors, timeouts, skipped/missing tests, and infrastructure failures
are inconclusive failures. Qualification is headless only. Its mutants cover
document sizing, binding replacement, and putting OS publication back on
command completion.
Run relevant qualification locally before a release push or through manual
Extended validation. Its campaigns have independent cold-build budgets; they do
not run in the pre-push gate. Compilation failures and timeouts still fail
qualification; no assertion failures are retried or ignored.

### Study sessions and performance

Session behavior is tested in `NeoAnkiFeaturesTests/StudySessionContractTests`;
Mac tests cover presentation and observation through its forwarding adapter.
Ordered undo, grade changes, answer corrections, and device-local resume are
tested in `NeoAnkiApplicationTests/StudySessionRecoveryStateTests` (pure queue
transitions and snapshot validation) and
`NeoAnkiFeaturesTests/StudySessionRecoveryFeatureTests` (real SQLite libraries,
simulated relaunch, and undo across two synchronized libraries).
Core ordering tests compare stable selection against the previous policy and
count family inspections, so ordinary-queue scaling is checked without timing
thresholds in the merge gate.

`Scripts/run-performance-tests.sh` runs both packages serially at small scale,
propagates failures through its optional timeout, and requires measurements from
both layers. Use the slow runner for large/stress suites.
`NeoAnkiFeaturesTests/HotspotUserFlowPerformanceTests` gates the three audited
hotspots (mobile Home readiness, post-grade read-model settle, and a 10,000-row
JSON import). Its wall-clock budgets apply only at large/stress scale in the slow
runner, because timings under parallel lanes are not deterministic enough for
the merge gate; the small-scale run records the same flows without budgets. For an isolated,
optimized queue benchmark, run from `NeoAnkiCore`:

```bash
NEOANKI_RUN_PERFORMANCE_TESTS=1 NEOANKI_PERF_SCALE=large \
NEOANKI_PERF_ALLOW_SLOW=1 NEOANKI_PERF_JSON=/tmp/neoanki-queue.ndjson \
swift test -c release -Xswiftc -enable-testing --no-parallel --filter perfIndependentQueueOrdering
```

The benchmark excludes fixture construction, measures the first 100 positions,
and emits one warm-up followed by five repetitions. Use `small`, `medium`, and
`large` for 100, 1,000, and 25,000 cards. Compare medians and ranges with the same
hardware/configuration and no competing builds. `peakRSSBytes` is the process's
lifetime high-water mark, not memory attributable to an individual flow.

### Chrome companion

The extension needs no build step. Its unit tests run in Node, with no
browser, in the Chrome lane of `./Scripts/test-unit.sh` (`node --test
tests/*.test.js`). Its headless browser smoke test runs in
the app lane of `./Scripts/test-unit.sh` and in `./Scripts/test-fast.sh` through
`./Scripts/test-chrome-integration.sh`,
or by hand:

```bash
cd Extensions/Chrome
npm ci
npm test
npx playwright install chromium --no-shell
npm run test:integration
```

The rules live in the unit tests:

- `unit.test.js`: `core.js` and the popup, including loopback-only ports,
  pagination, offline and revoked access, capability checks, underline states,
  and judgment batches;
- `worker.test.js`: the worker against a fake `chrome` and a fake app, covering
  message routing, per-tab Reading Mode state, page script order, deck memory,
  judgment batch keys, the update message for an older app, YouTube captions,
  and captured media uploads;
- `page.test.js`: the page scripts' rules (badge, word panel, Mine sentence and
  its Cloze preview, Mark the rest, the subtitle line) and text offsets;
- `reader.test.js`: sentence mining over the public-domain corpus.

`tests/integration.mjs` is a two-scenario smoke test of what only a browser
shows. It loads the production extension into headless Chrome for Testing with
a disposable profile and a real, isolated NeoAnki2 API server, pairs from the
extension's origin, and opens the toolbar popup. On a web page it starts Reading
Mode, checks an underline, marks a word known, mines a sentence with the page as
its source, and stops. On the YouTube fixture it checks the subtitle line and
mines a phrase with its timestamp source, frame, and audio. Any uncaught
extension error fails it. Popup, word-panel, and video screenshots stay in
`test-results/`. The fixture accepts a test-only `review <card UUID>` line on
standard input to record a review deterministically. See the extension README
for fixture cleanup and the
[user guide]({{ '/user/chrome-companion/' | relative_url }}) for local
installation. The live YouTube site, Chrome's own extension loading and
pinning, and approval in the installed app are checked by hand when a change
touches them.

### Reader scenarios over real books and dictionaries

The reader scenarios model a learner reading whole books in English, Japanese, and
Ukrainian. They run without a browser or network, in the Chrome lane of `npm test` and in
the API suite, and cover Milestone 1:

- which words a page shows as known or unassessed;
- meanings in the word panel;
- known, not known, ignore, Mark the rest, and undo;
- sentences mined into card sets with their sources.

Each test defines its own known words.

```bash
swift test --filter NeoAnkiReadingTests                 # analysis, lookup, and quirk scenarios
swift test --filter readerScenario                      # Tests/NeoAnkiAPITests/ReaderScenarioTests.swift
cd Extensions/Chrome && npm test                        # tests/reader.test.js: sentence mining
```

The committed inputs are in `Extensions/Chrome/tests/corpus/`:

- **Texts:** public-domain texts from Project Gutenberg, Aozora Bunko, and Ukrainian
  Wikisource, about 45 KB per language. They cover prose with dialogue, science, poetry, and
  archaic spelling. `manifest.json` records each text's source URL, author, year, license
  note, and checksum.
- **Packs:** `packs/` holds real extracts of three dictionaries, limited to the corpus words.
  The extracts total about 4.6 MB, and their sources and licenses are in
  `packs/manifest.json`:
  - Open English WordNet 2025 (CC BY 4.0);
  - JMdict with Tatoeba examples (CC BY-SA 4.0; sentences CC BY 2.0 FR or CC0);
  - Kaikki's extraction of English Wiktionary for Ukrainian (CC BY-SA 4.0 and GFDL).
- **Recorded answers:** the Swift tests compile the packs and serve them through
  `NeoAnkiAPIService`. They check two recorded files that the parity tests replay:
  - `packs/dictionary-forms.json`, every corpus word's dictionary forms;
  - `packs/lookups.json`, exact lookups of sample words.

Regenerate the inputs only when you change them. These are the only steps that use the
network:

```bash
python3 Scripts/fetch-reading-corpus.py                 # texts and manifest
NEOANKI_RECORD_READING_FORMS=1 swift test --filter readerScenarioRecorded
```

The fixture packs are committed test inputs, built outside this repository with the adapters
behind the [vocabulary-packs](https://github.com/neoanki2/vocabulary-packs) packs.

The Swift Reading Mode lookup (`Sources/NeoAnkiReading/Lookup`) is checked against what the
companion's JavaScript lookup answered over the same packs. The goldens are
`Tests/NeoAnkiReadingTests/Lookup/Fixtures/js-lookup-*.json`. They cover every `lookupSamples`
word and every distinct corpus word. Each case records the ranked entries and the panel's
meanings, notes, and lemma; the retired One-Click's meaning is also recorded but no longer
compared. They are frozen: the JavaScript and its recorder were removed when the companion
moved onto the app's endpoints.

The Swift Reading Mode analysis (`Sources/NeoAnkiReading/Analysis`) is checked against the
companion's JavaScript segmentation, joining, states, coverage, and "Mark the rest as known"
over the corpus. The goldens are `Tests/NeoAnkiReadingTests/Fixtures/js-golden-*.json`, frozen
like the lookup goldens; see
[Reading Mode analysis parity]({{ '/testing/reading-parity/' | relative_url }}).

The [dictionary quirk catalogue]({{ '/testing/dictionary-quirks/' | relative_url }})
lists what real dictionary data does to Reading Mode, with counts and the test that pins
each quirk. To audit every corpus word again, run:

```bash
NEOANKI_READING_AUDIT=.build/reading-corpus/audit.json swift test --filter readerScenarioDictionaryAudit
```

Add `NEOANKI_READING_AUDIT_PACKS=<dir>` to audit a disposable copy of another pack
directory instead. Never point it at the live `Vocabulary Packs` folder, because the
service may write caches beside the packs.

### Headless sync regression and stress tests

```bash
./Scripts/test-sync.sh
./Scripts/test-sync.sh --stress
NEOANKI_SYNC_FUZZ_SEED=99 NEOANKI_SYNC_FUZZ_STEPS=200 ./Scripts/test-sync.sh
```

The default run includes eight fixed state-machine seeds and focused regression
tests. Stress mode uses 32 seeds with 200 actions per seed; set
`NEOANKI_SYNC_FUZZ_SEEDS` and `NEOANKI_SYNC_FUZZ_STEPS` to adjust it, up to 128
seeds and 1,000 actions. A failure reports its seed, operation trace, and differing
resources. Replay the seed with the same step count. Mutation choices, input IDs,
timestamps, injected failures, and delivery shuffles are seeded; persistence
still generates its own library, card, and review IDs.

Three real temporary SQLite libraries synchronize through an in-process server
with independent change tags. The model checks convergence, exact item/review
counts, expected edits, preserved scheduling data, and a quiet journal after
settling. It injects offline starts/fetches, failed sends, partial commits with
lost acknowledgments, duplicate deliveries, reordered dependencies, and process
restarts. Separate tests cover initial library collisions, persistent type
aliases, edit/delete conflict recovery, corrupt payloads/assets, durable inboxes
and upload queues, legacy metadata, stopping in-flight sync, acknowledgment races,
and merge permutation/idempotence properties.

The full state-machine campaign runs in `test-fast.sh` and `test-sync.sh`.
The PR gate includes the focused regressions. These checks do
not touch the installed apps, user library, iPhone, Apple account, or live iCloud
container. They verify the repository and transport decisions headlessly;
Apple provisioning, push delivery, and SDK/server integration remain platform
acceptance checks rather than claims made by the simulated server.

### Autonomous visible-convergence contracts

The earlier state-machine fuzz tests remain useful for eventual consistency.
They manually settle all replicas after each generated action, however, so they
cannot establish that an idle receiving app updates promptly on its own.

Three independent test-design proposals were compared:

| Proposal | Main emphasis | Decision |
| --- | --- | --- |
| Replayable lifecycle state machine | Independent user-operation ledger, long offline histories, shrinking failing scenarios | Use its independent expectations and replayable operations in the selected contracts |
| Disk-owned lifecycle chaos | Server-owned image bytes, expiring download leases, process replacement and whole-container moves | Use its storage and lifecycle model in the selected contracts |
| Autonomous visible convergence | Automatic local-change sending, push/poll recovery, and displayed due counts under controlled time | Selected as the organizing approach because eventual convergence alone did not prevent the observed failures |

`SyncConvergenceContractTests` uses real temporary SQLite repositories, the
production sync adapter and metadata store, the sync service, and
`LibraryFeatureModel`. The synthetic cloud owns its own image bytes; a client
cannot read another client's file as a substitute for uploading or downloading
it. Relocation moves the synthetic app container and removes its old location,
without repairing saved URLs in the fixture.

The measured path starts the services once, then relies on ordinary user
commits, push delivery, and scheduled recovery. Calling manual sync or refreshing
the feature model to make a measured scenario pass is prohibited. Tests wait for
observable timer registration and transport events. An injected clock advances
the production 600-millisecond local-change debounce and 10-second recovery
poll; a wall-clock watchdog only detects a stuck test. These are application
scheduling contracts with an immediate simulated network, not a promise that
Apple delivers a real notification within 600 milliseconds.

Expected review records and card schedules are captured from successful local
user operations before transport runs. Checking only that two replicas agree
would also accept both replicas losing the same review. Scheduling comparisons
exclude device-local repeated-lapse warning acknowledgements.

Run the focused contracts, expand the campaign, or replay an emitted scenario:

```bash
./Scripts/test-sync.sh --contracts
./Scripts/test-sync.sh --contracts --stress
NEOANKI_SYNC_CONTRACT_SEED=99 ./Scripts/test-sync.sh --contracts
./Scripts/test-sync.sh --replay /absolute/path/to/scenario.json
```

Use `NEOANKI_SYNC_CONTRACT_SEEDS` and `NEOANKI_SYNC_CONTRACT_STEPS` to size a
campaign. `NEOANKI_SYNC_CONTRACT_SEED_BASE` selects the first seed in a rotating
campaign; a single explicit `NEOANKI_SYNC_CONTRACT_SEED` takes precedence.
`NEOANKI_SYNC_CONTRACT_ARTIFACTS` selects the directory for replay and failure
evidence; the shell runner defaults it to `.build/sync-contract-artifacts`.
The default campaign uses four fixed seeds and twelve steps, with one to three
reviews committed per step before convergence. Supported bounds are 1–64 seeds
and 1–200 steps. Keep the JSON scenario and code revision together when reporting
a failure. Replay reproduces the planned actions and fault choices; it uses
fresh persistence IDs and anchors relative card schedules to the current date.
It does not freeze arbitrary Swift executor interleavings or automatically
shrink a failing scenario.

Run these integration contracts locally through `./Scripts/test-fast.sh`.
The **Sync stress** workflow is also manual: it runs 64 generated scenarios with
40 operations each, split across four shards. Each shard derives its initial
seed from the workflow run ID unless one is supplied. Its artifact contains the
campaign log and replayable scenario evidence. This campaign uses no Apple account, installed
app, physical phone, or production library.

#### Backlogs and forward progress

An iPhone once showed 61 due cards while the Mac showed one. The iPhone had
received the Mac's reviews, but sync was still processing an outbox of 213
conflicting card records. Processing each conflict rewrote the roughly 48 MB
sync metadata file. The existing generated contracts varied delivery and
restart behavior, with one to three reviews per step. Those tests could verify
the final state while missing work that grew with every record in the queue.

The PR suite now covers this at the production outbound-preparation and sync
service boundary. Two temporary SQLite libraries start with 61 due cards.
The receiver starts with a saved outbox of 213 card conflicts and a durable
inbox containing the sender's reviews. One sync cycle must leave exactly the
same due card eligible on both replicas, preserve every review and conflict
copy, clear both queues, and complete within eight atomic metadata writes.
The write budget counts actual persistence calls, so a faster runner cannot
hide per-record writes. The test supplies server records in memory and runs
without CloudKit access.

Use the following coverage targets when extending the sync suite.

| Layer | Cases and assertions | When to run |
| --- | --- | --- |
| Deterministic work and recovery contracts | Combine staged reviews with pending conflicts, media transfers, and other queued work. Test just below, at, and just above the 200-ID CloudKit lookup and 1,000-entry journal-page boundaries, and test large baselines independently of backlog size. Count metadata writes, bytes serialized, requests, and apply transactions. Interrupt after staging an inbox page, after committing SQLite, and before acknowledging the outbox. A restart must preserve pending work and finish with exact IDs, correct due projections, and a quiet journal. | Keep the incident replay and inexpensive boundary cases in the PR gate. Run large synthetic baselines in extended validation. |
| Stateful fuzzing | Extend the existing replayable contracts with burst sizes, conflicting edits on multiple replicas, overlapping reviews and undos, and changes to deck limits and study-day rollover. Generate overlapping offline actions before attempting recovery. Vary queue age and size independently of sequence length. Compose lost pushes, duplicate pages, partial acknowledgments, expired tokens, rate limits, failed writes, and restarts. After the last fault is removed, drive the normal push or poll path and require progress within a defined number of recovery cycles. | Use fixed seeds for regressions and rotating seeds in the existing Sync stress workflow. Add a scheduled run if regular background coverage is needed. |
| Platform acceptance | Exercise signed builds with a disposable library and test iCloud account when changing CloudKit callbacks, subscriptions, or background processing. Check that a review reaches the receiver's SQLite library and changes the visible due count automatically after foregrounding or a supported background wake. Record the delivered, applied, and visible milestones separately. | Run focused acceptance for affected platform integrations. Keep the PR gate headless. |

For generated tests, keep an independent ledger of committed review and undo
identities, expected schedules from successful local operations, and due-card
IDs at a shared observation time. Assert those on every replica. An empty
inbox or matching counts alone can miss lost reviews, duplicate reviews, or
different cards reaching the same count. Assert durability at each injected
failure and progress once delivery resumes. Use wall-clock limits only as
watchdogs in correctness tests. Measure latency, CPU, and disk use separately
on a reference device.

Keep a reproducible trace for each failure with its seed, operations, injected
faults, queue sizes, and expected and observed progress. Reduce the trace to a
small synthetic regression and qualify it by demonstrating that it rejects the
old behavior. For a backlog, useful mutations include writing each conflict
individually, dropping a staged review, and suppressing the post-commit
availability refresh. Each tests a different failure mode with a distinct
assertion.

#### Verify that the tests reject broken implementations

When the contract harness changes, qualify it locally or with manual Extended
validation against deliberate mutations in an isolated checkout:

```bash
python3 Scripts/check-sync-test-sensitivity.py --list
python3 Scripts/check-sync-test-sensitivity.py --output .build/sync-sensitivity
python3 Scripts/check-sync-test-sensitivity.py \
  --mutant persist-upload-conflicts-one-at-a-time --mutant archive-card-conflicts-one-at-a-time
```

The original implementation must pass first. Each mutation must then produce
its intended test failure; a compilation failure or infrastructure error does
not count as detecting a bug. The campaign preserves its report, source diffs,
and original logs. It never changes the working checkout or retries an unchanged
failure to get a green result. Qualifying the harness costs more than the normal
contract run, so it runs when the harness changes rather than on every unrelated
pull request.

These checks establish correctness and bounded scheduling in the modeled
conditions. They do not prove arbitrary operating-system crash safety, CloudKit
server behavior, signing, connectivity, or iOS background execution guarantees.
The visible-summary path exercises the shared receiving feature model; native
shell wiring retains its separate tests. Dictionary-pack transfers and the
learning-time zone also retain their separate suites. Those limits remain
separate from the card-library contracts.

For foreground latency acceptance, use already-synced signed Mac and iPhone
builds with a disposable library and test iCloud account. Record timestamped
`com.neoanki2.sync` logs at Info level. Match the sender's SQLite journal commit
and CloudKit acknowledgment with the receiver's zone response, SQLite apply, and
published projection. Use sequential operations and aligned device clocks to
pair the samples. Record at least 50 edits, grades, and undos in each direction,
including while media transfers are running. Check 5 seconds at p95 for ordinary
foreground changes and 8 seconds at p95 with receiving push delivery suppressed.
Capture empty foreground checks, CloudKit retry-after responses, and idle iPhone
energy on the same reference device.

## What the tests cover

On December 14, 2026 the native XCTest UI targets (`UITests/` for the Mac and
`Platforms/iOSUITests/` for iPhone and iPad), the documentation and App Store
screenshot capture, their runner scripts, and the manual **Store diagnostics**
workflow were removed. Hosted UI runs had failed across unrelated tests, and no
CI job ran them. Unit tests are now the verification layer: what the former
journeys checked that a model, presentation type, or repository decides is
asserted headlessly in the PR gate, against real SQLite libraries.

### Journey tests

The `*JourneyTests.swift` suites walk each user journey's steps through the
same feature models, app sessions, and presentation types the SwiftUI views
render, and assert what the screen would show:

- Mac: `LibraryBrowseJourneyTests`, `MacDecksAuthoringJourneyTests`,
  `MacImportJourneyTests`, `MacLaunchGatingJourneyTests`,
  `MacPortableDeckJourneyTests`, `MacStoreReviewJourneyTests`,
  `MacStudySchedulingJourneyTests`, `MacVocabularyJourneyTests`, and
  `TemplatesItemTypesJourneyTests` in `Tests/NeoAnki2Tests`;
- iPhone and iPad: the `IOS*JourneyTests` suites in `Tests/NeoAnkiMobileTests` and
  `IOSSyncRecoveryJourneyTests` in `Tests/NeoAnkiFeaturesTests`.

The library states they start from are built by the seeders and fixtures in
`Tests/NeoAnki2Tests/Support` (for example `MacJourneyScenarioSeeder`) and
`Tests/NeoAnkiMobileTests/Support`, and the committed files in
`Tests/NeoAnki2Tests/Fixtures`, which
`neoanki-deck generate-ui-fixtures` regenerates. The UI-test seeders and
fixtures that used to be compiled into the app targets were moved there or
removed.

### App shell and design system

- `MacAppBootstrapTests` drives the Mac startup sequence the way `NeoAnki2App`
  does: a fresh install opens an empty library on Home with the Local API off;
  reopening keeps items, reviews, and the Local API choice; a failed start
  shows **Could Not Start** with a safe message, and starting again opens the
  library; a damaged database fails without exposing storage internals.
- `MacCommandShortcutTests` lists every keyboard shortcut the Mac shell binds.
  Each must be a named policy constant, match its documented key, and collide
  with neither another command nor a standard macOS equivalent. A scan of
  `Sources/NeoAnki2` rejects shortcuts bound any other way.
- `MobileAppCompositionTests` covers `MobileAppComposition`, which the iOS app
  entry point (`Platforms/iOS/NeoAnkiIOSApp.swift`, in no SwiftPM target) hands
  its adapters to. It checks the layout and adapter wiring, device-local
  settings, a library that cannot open, and, by reading the shell's source,
  that production uses CloudKit sync and the system publishers with no test
  hooks.
- `SharedDesignSystemAccessibilityTests` replaces the contrast and hit-region
  audits the UI tests ran. It resolves each foreground and fill pair the shared
  views draw for every appearance and contrast setting, composites it onto its
  system background, and requires WCAG AA (4.5:1) for text. It also checks the
  minimum touch-target tokens and modifier.

### What is not automated

These tests cannot show that AppKit or UIKit renders what the models describe.
Nothing automated now checks:

- real rendering: layout, clipping, overflow, rotation, keyboards, and long
  content on Mac, iPhone, and iPad;
- focus, sheet presentation, native pickers, and menus in a running app;
- accessibility in a running app: VoiceOver output and focus order, the
  platform accessibility audits, largest Dynamic Type, Increased Contrast, and
  Reduce Motion;
- a smoke test of the signed, sandboxed Store builds on first launch;
- documentation and App Store screenshots.

When a change touches one of these, check it by hand on a local debug build or
the installed release, with a disposable library rather than your own. On the
Mac, `Scripts/build-test-app.sh` builds a separately identified debug app that
coexists with an installed release. For iPhone and iPad, use a debug run from
Xcode or the [deployment workflow](../setup/). Cover the sizes, appearances,
and accessibility settings the change affects, and compare what you see; a
passing model test is not evidence of what a screen draws. Physical-device
media capture and signed CloudKit checks remain separate acceptance work.
Replace documentation screenshots as described in
[maintaining documentation]({{ '/user/maintaining-documentation/' | relative_url }}#refresh-screenshots).
When a manual check finds a defect, move the deciding logic into a model or
presentation type and add the unit test that would have caught it.

## Test reliability

The merge gate runs once, locally, on Apple Silicon with the pinned Xcode.
Pull requests run no hosted tests, so Core is no longer also checked with
Xcode 26.6 on Intel, and GitHub does not rebuild the tests independently of the
validating Mac. Manual platform validation and release archives retain iOS
ARM64 and universal Mac build checks.

Resource contracts check each checksum read's autorelease lifetime and pairing
approval cancellation/completion directly. The former process-wide RSS growth
budget and one-second pairing-response deadline were removed: parallel tests
and runner load could violate those thresholds without either behavior failing.
The loopback lifecycle contract observes TCP readiness, complete HTTP framing,
and EOF directly. It no longer measures the shared URLSession's scheduling or
default request deadline alongside unrelated parallel tests.
Sync, vocabulary catalog, dictionary/debounce, progressive study, export, and reload tests use
observable state, buffered stream events, or explicit operation-entry/release
gates. Assertions run after the exact relevant work completes, including stale
work being rejected. Review-duration arithmetic uses explicit monotonic
instants. These contracts replace readiness sleeps, yield counts, and short
wall-clock deadlines; domain timers and opt-in performance checks remain
separate.

The signed FSRS fixture manifest preserves the original August 16, 2026
verification and its tolerances. Current analytic-gradient tests permit the
larger of `1e-10` and two Float ULPs at each nonzero oracle derivative's magnitude,
because forward caches use Float and platform math libraries can differ.
Inactive derivatives and signs remain exact; loss parity, independent finite
differences, and optimizer parity retain their separate checks. This fixture
tolerance is not an error bound for arbitrary review histories.

The pre-push gate runs the unit/model suites, isolated tooling tests and
architecture scans, Chrome unit tests, and the headless Chrome companion
integration suite. Broader integration/flow tests, platform builds, archives,
mutation campaigns, and external-link checks are local or manually dispatched,
and no scheduled run repeats any of them. They remain part of targeted
verification or release preparation.
There are no native UI tests or screenshot capture to run. The launch smoke
test was deleted earlier: it slept for two seconds and accepted both normal
exit and a crash, providing no readiness check.
The obsolete test of the retired release orchestrator was also deleted; the
current controller is covered by `Scripts/test-release.py`.

Hosted UI runs failed across unrelated tests in screenshot requests, orientation
confirmation, application launch, accessibility audits, keyboard focus, and
native menu actions. Examples include Actions runs `42831394331`, `42821536861`,
`42730552467`, `42716879402`, and `42995563218`. These failures persisted after
simulator isolation and removal of private-service prewarming, which is why the
UI targets were removed rather than kept for occasional investigations.

The pre-push documentation check still verifies committed screenshot files, checksums,
dimensions, provenance metadata, and display density. Screenshots are taken by
hand. `--check-screenshot-freshness` lists screenshots whose feature sources
changed after capture as warnings; it never fails. Nothing checks visual
freshness automatically.

## Documentation checks

```bash
swift run neoanki-api-reference check
swift Scripts/validate-docs.swift --require-screenshots
```

Run the strict documentation check before release pushes. Run the API freshness
check locally when changing reference tooling or generated docs. The controller
runs it for released API source changes. The **Local validation** status from
the pre-push hook remains the required merge gate. See [maintaining documentation](../documentation/) for generation
and screenshot ownership.

For changes to site inputs, the pre-push hook builds and crawls the Jekyll
output and runs `Scripts/check-docs-responsive.mjs` in headless Chromium at
375, 768, and 1024 pixels. It checks keyboard navigation, contained code
blocks, and the absence of page-level horizontal overflow. The documentation
publication workflow does not repeat these checks after a merge into `main`;
it renders the same source, deploys it, and verifies the published pages.
