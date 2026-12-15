---
title: Architecture
description: Trace NeoAnki2 data, storage, scheduling, media, import, and application boundaries.
audience: developer
parent: Developer Guide
---

# NeoAnki2 — Architecture

A native macOS, iPhone, and iPad spaced-repetition app (Swift 6 / SwiftUI) with
domain logic in the standalone `NeoAnkiCore` package and platform-neutral
workflows in `NeoAnkiFeatures`.

## System overview and migration status

NeoAnki is a universal Apple-platform product. The domain remains one package;
platform-neutral observable workflows sit behind explicit repository and service
boundaries, and each application target is a thin composition root.

```mermaid
flowchart LR
    Mac["NeoAnki2<br/>macOS shell"] --> SharedUI[NeoAnkiSharedUI]
    Mac --> CloudSync[NeoAnkiCloudSync]
    Mac --> API[NeoAnkiAPI]
    iOSApp["NeoAnkiiOS app<br/>Platforms/iOS"] --> Mobile["NeoAnkiMobile<br/>iPhone/iPad screens"]
    iOSApp --> CloudSync
    Mobile --> SharedUI
    SharedUI --> Builders["PoemDeckBuilder<br/>ProseDeckBuilder"]
    SharedUI --> Features[NeoAnkiFeatures]
    SharedUI --> TextEditing[NeoAnkiTextEditing]
    SharedUI --> PlatformViews[NeoAnkiPlatformViews]
    PlatformViews --> TextEditing
    Builders --> TextEditing
    TextEditing --> Core
    Builders --> Application[NeoAnkiApplication]
    Features --> Application
    CloudSync --> Application
    API --> Application
    API --> Reading[NeoAnkiReading]
    API --> TimedMedia[NeoAnkiTimedMedia]
    Features --> VocabularyKit[NeoAnkiVocabularyKit]
    Reading --> VocabularyKit
    Application --> Core["NeoAnkiCore<br/>domain, SQLite, scheduling"]
    Reading --> Core
    VocabularyKit --> Core
    CloudSync --> CloudKit["CKSyncEngine<br/>private custom zone"]
```

Arrows point at dependencies; shells may also import any lower layer directly.
Only the Xcode `NeoAnkiiOS` app and the Mac executable link `NeoAnkiCloudSync`;
`NeoAnkiMobile` never sees CloudKit. `Scripts/validate-architecture.sh` enforces
the boundaries below in the PR unit gate (`Scripts/test-unit.sh tooling`):

- `NeoAnkiApplication` and `NeoAnkiFeatures` cannot import SwiftUI, AppKit,
  UIKit, or CloudKit. `NeoAnkiCore`, `NeoAnkiReading`, `NeoAnkiAPI`,
  `NeoAnkiTimedMedia`, and `NeoAnkiVocabularyKit` are UI-free too, and
  `NeoAnkiCloudSync` owns no presentation code.
- `NeoAnkiVocabularyKit` holds no observable models; pack sync and dictionary
  lookup state live in `NeoAnkiFeatures`, as does the HTTPS client for the
  ready-made pack catalog, whose downloads the kit verifies. It keys packs with Core's
  `VocabularyTerm.matchKey`.
- `NeoAnkiWidgetContract` imports only Foundation.
- `NeoAnkiSharedUI` cannot import AppKit, UIKit, or CloudKit, or name platform
  views and services (`NSViewRepresentable`, pasteboards, `NSApplication`, …).
  Shells inject such actions, for example the pasteboard copy for Sync Issues.
  `RubyText` is its one exception: Core Text ruby drawing resolves the
  native colors in the attributed strings each shell builds. Everything else
  in SharedUI is SwiftUI. The native views and metrics that one content
  renderer needs on both platforms (ADR 0014) live in `NeoAnkiPlatformViews`:
  `PlatformImage`, `MediaImageLoader`, and the animated image view;
  `PlatformVideoSurface` and the Mac's AppKit player view; and
  `ContentTextStyle`'s native font metrics and attributed strings. Native
  rich-text and cloze editors stay in `NeoAnkiTextEditing`. Shells compose
  `ContentValueView`, `RichDocumentView`, and `FieldValueEditor` rather than
  rendering or editing content themselves.
- Shell UI and bundled deck builders never mention `ItemStore` or
  `SQLiteLibraryRepository`; they receive Application capabilities (for
  example, `LibraryBackupManaging.libraryDirectory`). Only the Mac composition
  root, `NeoAnki2App.swift`, constructs the repository.

| Module | Responsibility | Must not own |
| --- | --- | --- |
| `NeoAnkiCore` | Domain values, schema validation, SQLite persistence, scheduling, generated-deck preparation | UI copy, navigation, CloudKit |
| `NeoAnkiVocabularyKit` | Offline `.neovocab` dictionary packs: compile, install, lookup, known-word forms, pack transfer, and checking (not fetching) ready-made catalog packs | UI, observable models, library persistence, networking |
| `NeoAnkiReading` | Reading Mode language analysis (vendored ICU segmentation) and dictionary lookup | UI, Application or API types |
| `NeoAnkiTimedMedia` | Caption parsing, phrase planning, and browser audio/image decoding for mining videos | UI, persistence |
| `NeoAnkiTextEditing` | Native plain-text, rich-text (Mac) and cloze (Mac) editors, the span attribute rules both platforms' rich-text editors share, editing commands and policy, draft-dismissal protection | Library access or persistence |
| `NeoAnkiPlatformViews` | AppKit and UIKit adapters that SharedUI's content views compose: the native image type, off-render-path image loading and animated images, the video playback surface, and `ContentTextStyle`'s native text metrics | Screens, workflows, library access |
| `NeoAnkiApplication` | Repository capabilities, `AppSession` and routes, editor drafts, sync-facing types, deck-builder contracts and `GeneratedDeckCreationController`, and each platform's persisted `LibraryStorageLayout` | SwiftUI/AppKit/UIKit/CloudKit |
| `NeoAnkiWidgetContract` | Foundation-only due-widget snapshot, App Group identifiers, and `neoanki2://` link builder shared by the iOS app and widget | Any other module |
| `NeoAnkiFeatures` | Observable library, authoring, study, transfer, reminder, sync, dictionary lookup, and vocabulary pack sync workflows plus shared wording such as `SyncStatusPresentation` | UI frameworks and direct SQLite access |
| `PoemDeckBuilder`, `ProseDeckBuilder` | Bundled builders: SwiftUI forms that prepare a `GeneratedDeckCreation` | Persistence; registration |
| `NeoAnkiSharedUI` | Adaptive SwiftUI screens and components for both shells, including the bundled `DeckBuilderRegistry` and `DeckBuilderImportHost` | File panels, Mac tables, menu commands, platform views, database access |
| `NeoAnkiCloudSync` | CKSyncEngine transport, separate engine metadata, merge/conflict policy, the per-layout service factory and lazily prepared `LazySyncCoordinator` | Domain-table ownership, blocking startup, UI |
| `NeoAnkiAPI` | Local HTTP API for companions over `LocalAPILibrary` | SQLite persistence, UI |
| `NeoAnkiMobile` | iPhone/iPad navigation, screens, and iOS media/playback/pasteboard adapters | App identity, entitlements, CloudKit |
| `NeoAnkiiOS` (Xcode, `Platforms/iOS`) | iOS lifecycle composition, capabilities, CloudKit and device services | Screens and reusable business rules |
| `NeoAnki2` | macOS composition root, AppKit adapters, commands, media player, and local API hosting | Mobile-only services and new reusable business rules |
| `NeoAnkiTemplateMigration`, `NeoAnkiVocabularyCLI` | Offline maintenance tools' libraries behind the `neoanki-*` executables | App UI |

Each module's tests live in the test target named after it (for example
`NeoAnkiCloudSyncTests` and `NeoAnkiSharedUITests`). `NeoAnkiMobileTests` holds
the headless iPhone and iPad journeys over `NeoAnkiMobile`, and `NeoAnki2Tests`
holds only tests that need the Mac executable (`@testable import NeoAnki2`).

### Extraction matrix

| Area | Shared | Platform adapted | macOS only |
| --- | --- | --- | --- |
| Home, study, item detail, common forms | Feature content and state | Compact/regular containers and safe-area footers | Window composition |
| Browse | Query, filtering, selection | iPhone `List`; iPad adaptive table/list | Mac `Table` pagination |
| Library navigation | Deck tree and rows | stack vs split navigation | menu/keyboard routing |
| Editors and media | Drafts, validation, semantic rendering | rich text, cloze, image/GIF, audio adapters | AppKit text editors and panels |
| Import/export | transfer state and validated workflows | document-picker/security-scope adapter | `NSOpenPanel`/`NSSavePanel`, local API |

The Xcode-managed `NeoAnkiiOS` target contains only lifecycle composition,
capabilities, and device services. The `NeoAnki2Widget` extension reads a
privacy-limited App Group snapshot; it links only `NeoAnkiWidgetContract`, never
opens the domain database, and never receives prompts or answers.

### Typed native deck creation

Poem/prose builders produce a `GeneratedDeckDraft`, then Core compiles it into
an opaque `PreparedGeneratedDeck`. A canonical record writer counts encoded size
limits and hashes the content without temporary files; no deck file is written
or parsed. Native creation commits parent placement, imported identities,
type ownership, cards and a durable result receipt together. Repeated operations
recover the receipt; a new intentional creation allocates new identities.

Ordinary unlimited study heads walk the active-new ordered index for All Decks;
scoped reads retain SQLite's scoped index choice. An indexed global-negative
work check avoids joining all cards when no work relations exist. A positive
check retains the original scoped/due work path. Gate and selection share a read
snapshot; daily limits, families and full-work ordering remain authoritative.

### Offline-first synchronization

SQLite remains authoritative and fully usable offline or when the iCloud account
is unavailable. `NeoAnkiCloudSync` uses the private database, container
`iCloud.com.neoanki2.app`, and fixed zone `NeoAnkiLibrary`. Engine state, device
identity, outbound cursor, inbound staging, and issues are stored in a separate
metadata file, not in domain tables.

Review events and reverts are immutable union members. Mutable conflicts accept
the server record while preserving the local version as a `SyncConflictCopy`;
delete-versus-edit follows the same preservation rule. A non-blocking Sync Issues
screen surfaces those copies. Remote domain application must run through validated
repository transactions with echo suppression; transport code never mutates
SQLite directly.

The first merge backs up SQLite, unions local and cloud records, keeps the device's
existing identity canonical while recording cloud identities as aliases, deduplicates
item types by canonical schema digest, deterministically remaps cross-library identifier
collisions, and uploads the preserved result. Validated remote domain batches commit in
one SQLite transaction; staged assets and the verified pre-merge backup remain available
for recovery if a transfer fails. Queued media files are stored relative to the
sync metadata directory, because iOS may relocate the data container during an
app update. Loading metadata also resolves legacy absolute queue paths against
the current container; recovery never advances the cursor or discards records
to work around a missing file.

Whole-library backup writes one verified `.neobackup` archive (a SQLite snapshot
taken through the backup API plus checksummed media). Restore verifies and stages
the archive, saves a safety backup, and replaces the database contents in place
through the single writer. It requires sync to be off and retires the device's
sync state, so re-enabling sync performs a fresh first merge.

See [ADR 0001]({{ '/adr/0001-shared-application-and-ui-layers/' | relative_url }}),
[ADR 0002]({{ '/adr/0002-cloudkit-offline-first-sync/' | relative_url }}),
[ADR 0003]({{ '/adr/0003-application-library-boundary/' | relative_url }}),
[ADR 0007]({{ '/adr/0007-library-backup-and-restore/' | relative_url }}),
[ADR 0014]({{ '/adr/0014-shared-content-rendering-and-editing/' | relative_url }}), and
[ADR 0015]({{ '/adr/0015-courses-on-decks/' | relative_url }}).

### iOS release gates

- Automated gates: package tests (including the headless iOS journey,
  composition, and shared design-system accessibility tests), architecture
  validation, generic iOS app and widget builds, and an unsigned Release
  archive validation. Rendering and running-app accessibility are checked by
  hand.
- External Apple gates: signed two-device CloudKit testing and TestFlight upload.
  These require the Apple team, production CloudKit schema, push environment,
  App Group, and provisioning profiles described in `IOS_RELEASE.md`.

---

## 1. Domain principles

- **Native-only.** Card content is data, not documents: every renderable value is
  a `ContentValue` case drawn by SwiftUI. No HTML, no CSS, no template language,
  nothing to sanitize. Styling is semantic (`Span.Style`: `.bold`, `.highlight`,
  `.code`, …), not visual markup.
- **No Anki interop.** No `.apkg`/`.colpkg`, no shared-deck import, no `{{Field}}`
  templates. A clean schema is chosen over a migration path.
- **Generic and domain-neutral.** The core knows no subject. Fields, item types,
  and templates are user-declared data. The app offers a neutral `Basic` schema
  as a first-run convenience, not as protected domain logic: starter seeding is
  recorded once per library, `Basic` is user-deletable, and it is never
  recreated after deletion. Core clients may configure an empty starter set.

  | Domain    | Example item type                | Example generated cards                            |
  | --------- | -------------------------------- | -------------------------------------------------- |
  | Anatomy   | Bone (name, region, image)       | image → recall name; name → locate                 |
  | Music     | Interval (name, audio, notation) | audio → name interval; notation → reproduce        |
  | Chemistry | Element (symbol, name, number)   | symbol → name; name → atomic number                |
  | Geography | Country (name, map, capital)     | map → name; name → capital                         |

  **Acceptance test:** deleting a subject (its items and item type) must require
  no change to any Swift type, enum case, or scheduler. If it does, the design has
  leaked domain knowledge and is wrong. The flow suite exercises this with a
  novel spatial/sequence arrange-and-reproduce schema through creation, card
  generation, study, and deletion.
- **Grounded in learning science.** Every structural decision maps to a finding
  in §2.

---

## 2. Learning-Science Foundations

| Principle | Structural decision |
| --- | --- |
| **Testing effect** | Knowledge (`Item`) is separated from its tests (`Card`s); one item spawns many independent retrieval events. |
| **Encoding specificity** | `Skill = input Modality × output Modality × Operation`; each card trains one explicit route. |
| **Desirable difficulties (Bjork)** | `Interaction` (`.reveal`, `.type`, `.choose`, `.record`, `.cloze`, `.arrange`) dials the effort a card demands. |
| **Dual coding** | Media is a first-class `ContentValue` (`.media(MediaRef)`), not an attachment on text. |
| **Atomicity / minimum information** | Cards are per-template probes; an item fans out into many atomic cards. |
| **Interleaving** | Scheduling operates on the flat pool of due cards; `Deck`s are organizational only. |
| **Modern scheduling (FSRS / DSR)** | `MemoryState` exposes `stability`/`difficulty`; the `Scheduler` protocol is implemented by FSRS. |

---

## 3. Architecture: Three Layers

*What you know*, *how it is shown and tested*, and *how it is remembered* never
bleed into each other.

```
Layer 1 — CONTENT (domain-neutral, native)
  ContentValue, Span, ClozeSpan, MediaRef

Layer 2 — SCHEMA / PRESENTATION (user-declared)
  ItemType → [FieldDef], [Template]
  Template → CardLayoutID + [TemplateComponent]
  TemplateComponent → region + purpose + SlotSource + Presentation
  Interaction, SlotCondition, Skill

Layer 3 — MEMORY / SCHEDULING (algorithm-agnostic)
  MemoryState behind Scheduler protocol; ReviewRating 1–4; ReviewLog; FSRS
```

### Layer 1 — Content

```swift
public enum ContentValue: Codable, Equatable, Sendable {
    case text(String, lang: String? = nil)
    case rich([Span])          // semantic spans, not markup
    case media(MediaRef)       // audio, image, gif, video
    case cloze(String, blanks: [ClozeSpan])
    case number(Double)
    case empty
}
```

`MediaRef` is a serializable handle into a content-addressed store (`MediaStore`:
SHA-256 hash, files under `{AppSupport}/neoanki2/media/`). Legacy URL-based refs
are rejected during decoding; only validated hash references resolve. Content
carries no presentation, so the same value can appear differently in each
semantic component through its `Presentation`.

### Layer 2 — Schema / Presentation

```swift
public struct ItemType { var name: String; var fields: [FieldDef]; var templates: [Template] }

public struct Template {
    var layout: CardLayoutID         // Focus, Split, Media Aside/Hero, Action Stage
    var components: [TemplateComponent]
    var interaction: Interaction     // how the learner responds
    var skill: Skill                 // the cognitive route trained
    var generateWhen: SlotCondition? // optional gate on generation
}

public struct Skill { var input: Modality; var output: Modality; var operation: Operation }
// Modality:  text, audio, image, video, diagram, none, freeResponse, selection, spatial, sequence
// Operation: recognize, recall, discriminate, classify, locate, order, apply, explain, reproduce
```

A `TemplateComponent` assigns a field or literal source to a named region and
semantic purpose (`question`, `expectedAnswer`, or `supporting`). The preset
geometry is code-owned. API v1 retains computed prompt/answer projections for
existing clients, but local definitions persist only layouts and components.

The shared `AdaptiveStudyStage` keeps the predefined card stage and action
footer fixed on macOS and iOS. Within it, `StudyStageContent` makes the card
composition the only flexible region; intrinsic response, status, and
evaluation controls reserve their height before the footer reserves its own.
The study surface does not scroll or scale. Accessibility order is derived from
the preset and never includes expected-answer content before reveal.

Item-type visibility is separate from schema identity. `library_item_types`
marks ordinary reusable Item Types. `deck_included_item_types` associates
imported definitions with an imported root, while ordered
`deck_item_type_policy_entries` select the types offered when authoring in a
deck. Policy lookup walks to the nearest ancestor with entries. Thus digest
deduplication can reuse one schema without accidentally changing whether it is
an ordinary type, an included type, or both.

Unlocking a deck-provided type adds its existing identifier to
`library_item_types`; it does not clone or migrate the definition, items, or
deck policies. The included association remains as provenance and prevents
incorrect cleanup. Schema edits separately inspect populated removed or
type-changed fields so the UI can require explicit confirmation.

### Layer 3 — Memory / Scheduling

```swift
public protocol Scheduler: Sendable {
    func schedule(_ state: MemoryState, rating: ReviewRating, now: Date) -> MemoryState
}
```

Cards hold only a `MemoryState`, so the scheduler is swappable without migrating
cards. `ReviewRating` is a 1–4 grade; every review appends a `ReviewLog`.

---

## 4. Data Model Reference

| Entity | Purpose |
| --- | --- |
| `ItemType` | User-declared schema: fields items hold and templates that make cards. |
| `FieldDef` | One named, typed slot (`text`, `richText`, `audio`, `image`, `gif`, `video`, `number`, `cloze`). |
| `Template` | Pure-data recipe turning one item into one card. |
| `Item` | Field values for an item type, plus tags and optional deck. |
| `FieldValue` | One field's `ContentValue`, keyed by `FieldDef` UUID. |
| `Card` | A reviewable probe: one item × one template, plus `MemoryState`. |
| `Deck` | Hierarchical study grouping with an optional daily new-card throttle. |
| `MemoryState` | Per-card memory: `stability`, `difficulty`, `due`, `reps`, `lapses`, `phase`. |
| `ReviewLog` | Append-only record of one review; drives stats and scheduler optimization. |

```mermaid
graph TD
    NT[ItemType] -->|fields| FD[FieldDef]
    NT -->|templates| CT[Template]
    N[Item] -->|itemTypeID| NT
    N -->|fields| FV[FieldValue]
    N -->|CardGenerator.cards| C[Card]
    CT -.->|one card per template| C
    C -->|memory| MS[MemoryState]
    C -->|reviews| RL[ReviewLog]
    RL -.->|optimizes| SCH[Scheduler / FSRS]
    SCH -.->|updates| MS
```

A `Card` stores only `itemID`, `templateID`, cached `skill`, and memory; content
is resolved from item and template at study time, so cards stay small and in sync
with edits.

### MediaStore

- **Ingest:** copy bytes into `{AppSupport}/neoanki2/media/{sha256}.{ext}`; dedupe by hash.
- **Validation:** MIME/extension allow-list, magic-byte check, per-kind size caps (e.g. audio 20 MB, video 100 MB).
- **Security:** never persist user-supplied absolute `file://` URLs; resolve only inside the sandbox.
- **Schema v7:** `media_assets` tracks hash, kind, byte size, extension, creation time,
  and the number of persisted field references. Item create/edit/delete applies
  reference deltas in the same SQLite transaction as the item write; zero-reference
  assets are removed by sandbox-checked orphan collection.

### Search index and duplicate fingerprints

Schema v40 adds `item_search_index`, a derived, device-local projection kept
beside `item_browse_rows` in the same transactions and rebuilt from `items` on
upgrade. It is never synchronized. Each row stores the item type name and every
field's readable content as one pre-folded (case, diacritic, and width
insensitive, locale-independent) text column; a SHA-256 content fingerprint of
the item type and each non-empty field's normalized content ordered by field
identifier (media by asset hash); and the normalized first field. Library
search parses its query in `LibrarySearchQuery`, answers free text with one
scan of the folded column (no field payloads are decoded), resolves decks with
subdecks and card states in SQL, and filters tags and item types on the loaded
browse rows off the main actor. Duplicate checks, the editor notice, and import
skipping use indexed `(item_type_id, content_fingerprint)` and
`(item_type_id, first_field_key)` lookups. Saved filters are device-local
preferences in `UserDefaults`.

### Import (JSON / CSV)

Bulk import stats the file and enforces the **5 MB payload-byte limit before any
full read or parse**; its bounded read repeats the cap check. After decoding,
the **10 000-row**, **256-fields-per-row**, and **32 KB UTF-8 per field string**
limits are enforced immediately, before any imported item is persisted.

| Field type | JSON cell shape |
| --- | --- |
| Text-like | string |
| Media | relative path (under import bundle) or base64 object `{ "base64": "…", "altText": "…" }`; kind comes from the field and extension is inferred from validated bytes |
| Cloze | `{ "text": "…", "blanks": [{ "group": 1, "start": 0, "length": 3, "hint": "…" }] }` |

CSV supports text fields only; cloze and media require JSON.

### Deck import

`.neodeck` is the SQLite portable interchange format for full decks. It
preserves item-type provenance and embeds verified media. Import validates
before mutation, resolves or creates item types by canonical schema digest,
allocates fresh deck/item/card IDs, stages media through reservations, and
commits item types, decks, items, cards, and references in one database
transaction. Generated builder decks use the same persistence plan without
media or provenance.

On macOS, a Save panel grants access to the selected file rather than arbitrary
siblings in its parent directory. The Mac export adapter asks Foundation for an
`itemReplacementDirectory` on the destination volume, runs the unchanged Core
exporter inside that staging directory, and commits the completed file to the
selected URL. Existing exports use atomic replacement; new files use a move.
The security scope stays open through staging and commit. Failed exports clean
their staging files, while any original-file recovery location reported by
Foundation is retained. No broader folder entitlement is required.

See [`PORTABLE_DECK_FORMAT.md`]({{ '/PORTABLE_DECK_FORMAT/' | relative_url }}).

### Study resolution

`StudySessionState` in `NeoAnkiApplication` owns the native queue, deferred
repair rounds, review/submission counters and undo transitions. It is a plain
Sendable value with no UI, observation, clock or persistence dependency. The
observable `StudyFeatureModel` owns that value once and publishes projections;
Mac `StudyModel` only adapts presentation names. Both shells use the same action
availability. Persistence completes before a successful grade/undo changes the
session state, and deferred repairs reuse edited content with persisted memory.

`LibraryFeatureModel`, `WordCaptureModel` and `LearnInContextModel` keep their
repositories private. `LibraryFeatureFactory` creates child features and exposes
named application operations instead of returning repository capabilities.
`ItemTypeAuthoring` resolves current deck policy for inheritance, default and
removal operations; shared chooser/deck-settings feature models own loading,
mutation and refresh behavior. Views bind their state and invoke actions.
`GeneratedDeckEditing` shares source-editor loading and atomic reconciliation;
`NativeDeckCreation` shares typed creation and legacy bundle placement. Test
scenarios receive an explicit fixture service from the iOS composition root.

Both shells share one deck list and one item browser. `DeckListFeatureModel` is
the Mac navigator and, inside `LibraryFeatureModel`, the iOS deck list:
configuration chooses the deck removal (the Mac deletes a deck's items, iOS
unassigns them) and lets iOS feed it home snapshots and refresh after commands
through its own read lane. Each iOS library list owns an
`ItemBrowserFeatureModel` (`makeItemBrowser()`) for its rows and the library
query search the Mac browser uses; it skips committed-change refreshes while
Study is open. Sort order and the attention filter stay in the iOS view. Both
New Item forms save an `ItemEditorDraft` through `LibraryItemCommands`.

Native command completion stops at the durable write and receipt confirmation.
`LatestAsyncWork` keeps read refresh and device publication in separate bounded
workers, each with one active operation and one replaceable pending request.
`LibraryFeatureModel.reload()` applies read models without waiting for OS
publication. Commands enqueue optional refresh synchronously; explicit
`awaitReadModels()` and `awaitDevicePublication()` barriers serve callers that
actually need those different readiness conditions. Overlapping reloads retain
their requested data and scope in a separate read lane; automatic home refresh
cannot discard an explicit browse request. A commit during a read invalidates
that snapshot before publication. OS writes remain serial;
cancelling an operation is never treated as proof that its write stopped.

Ordinary Mac and iOS card editors share `ItemEditorDraft`, the
`ItemEditorSnapshot` codec, and `EditorSaveOperation`. Identity, untouched field
representations, language metadata, cloze rebasing, validation, duplicate-save
exclusion, and failed-draft retention therefore have one implementation. The
same draft starts a new item (`ItemEditorDraft(newItemOf:)`), and
`AddItemDraftPolicy` decides type and deck changes and the duplicate lookup for
both New Item forms. Numbers are read and shown in the editor's locale. On iOS,
New Item and Edit Item use one field editor and one media importer
(`MobileItemFieldEditor.swift`). Native views own focus, media pickers, and
presentation. Save failures remain separate
from warnings about refreshing an already committed change. Owner notification
callbacks are optional effects; destination setup callbacks remain essential
work and are not detached indiscriminately.

All Mac authoring text views use `NativeTextEditorPolicy` in
`NeoAnkiTextEditing`. Each document owns its text system, grows vertically,
wraps to the viewport, and rebinds to the current draft. Render contracts check
actual foreground glyphs inside equal-size viewports, rather than relying on
accessible values or bitmap inequality caused by changing document dimensions.

After an edit, study reads `ItemCardSnapshot` atomically through
`LibraryStudyItemSnapshotReading`. The snapshot includes future-due cards.
`StudySessionState` removes retired cards from the unreviewed suffix and deferred
repairs, preserves the historical prefix and counters, and invalidates undo for
a retired card. Surviving cards receive current content; new siblings wait for
the next session's eligibility policy. Read generations prevent an old editor
request or delayed error from changing a restarted session or a later attempt.
Compatibility repositories without the snapshot capability can prune invalid
generation coordinates from the current item/type, but cannot detect an
external replacement of an ID with the same coordinates.

`StudyFeatureModel` is the single native study-session coordinator. Both app
shells use its progressive loading, interaction validation, grading, deferred
repair rounds, skip/undo, and completion state. The Mac `StudyModel` only adapts
presentation names and error copy; it does not mirror or mutate session state.
Startup reads use one captured instant. A load failure remains distinct from an
empty or completed session, and restarting clears counters, interaction state,
and pending undo. Review persistence stays behind the application capabilities;
HTTP sessions retain their separate transactional reservation lifecycle.

Related-card spacing inspects the recent five cards and stops as soon as it
finds an optimal family. An already-independent current card needs no scan of
the remaining queue. Stable movement preserves repair phases and ordered-work
slots, and family identity is read from current content rather than a stale
cross-call cache.

`SideContent.resolvedSlots` yields `ResolvedSlot(value:presentation:)` so renderers honor
`RevealMode` and meaningful `MediaBehavior` values (default controls, autoplay,
play-on-tap, and looping). Reduce Motion suppresses automatic audio, video, and
GIF playback; static images cannot be authored with playback-only behavior.

The macOS shell exposes item-type/template authoring and study as first-class
detail-pane modes. File import is selected from the File menu and configured in
a native import sheet.

---

## 5. Worked Example

A **Capitals** item type — three fields, three templates:

| Field     | Type    | Required |
| --------- | ------- | -------- |
| `Country` | `text`  | yes      |
| `Capital` | `text`  | yes      |
| `Map`     | `image` | no       |

1. **Recognize** — prompt `Country`, reveal `Capital`. `.reveal`, `text → text, recognize`.
2. **Produce** — prompt `Capital`, type `Country`. `.type`, `text → freeResponse, recall`.
3. **Locate** — prompt `Map`, reveal `Country`. `.reveal`, `image → spatial, locate`, `generateWhen = .fieldNotEmpty(mapFieldID)`.

```swift
let cards = CardGenerator.cards(for: item, type: capitalsType)
// with a map  → 3 cards; without a map → 2 (template 3 skipped)
```

One item, up to three atomic cards, each training a distinct `Skill`, scheduled
independently. Adding an `audio` field plus a template yields a listening card
with no change to any core type.

---

## 6. Scheduling

FSRS is the scheduler, behind the `Scheduler` protocol. It models memory with the
**DSR** trio — Difficulty, Stability, Retrievability — and schedules each review
to a target retention. `MemoryState` carries `stability` and `difficulty` as
algorithm-agnostic parameters; `ReviewLog` history feeds FSRS parameter fitting so
the schedule adapts to the individual learner.

Fitting is a policy decision, not a user action. `ItemStore` resolves every card
through a stable item-type-plus-template cohort. A sparse cohort inherits the
global model; eligible cohorts fit independently from their parent weights.
The persisted dirty queue is serviced off the grading path after session end,
sync, startup, and idle time, one full fit per pass. Chronological held-out
validation establishes a safe learning direction; `FSRSGradualTuningPolicy`
then activates at most one eighth of that change and halves the step until its
interval distribution and estimated workload stay inside the automatic budget.
Every step is immutable and cards replay it lazily, so the hierarchy learns
without a library-wide cadence jump, a settings surface, or an approval flow.

---

## 7. Non-Goals

NeoAnki2 will not render HTML/CSS, import or export `.apkg`/`.colpkg`, support
`{{Field}}` interpolation, bake any domain into the schema, or store presentation
inside content. These boundaries keep the model native, generic, and grounded.
