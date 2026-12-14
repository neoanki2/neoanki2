---
title: NeoAnki2 Feature Roadmap
description: Proposed milestones for study, capture, media, courses, and platform growth across subjects and languages.
audience: developer
parent: Developer Guide
permalink: /roadmap/
---

# NeoAnki2 Feature Roadmap

*Product proposal, December 9, 2026*

Make it easy to turn something worth learning into deliberate practice at the moment you meet it, and remember it over time. One workflow should serve a lecture, a field photo, a music lesson, a book, or a foreign-language video.

NeoAnki2 already has native authoring, spaced repetition, and cross-device study. The largest product opportunity is to create cards where the source material is, with less manual work, and give learners a clear path from their first item to sustained practice.

## Delivery sequence

| Milestone | Learner outcome |
| --- | --- |
| 0. Study and library reliability | Keep reviews syncing during large imports (ASAP), and make daily study easy to resume and recover across Apple devices. |
| 1. In-context card creation | Read a page in Chrome and mine a sentence into cards with its source attached in one step. |
| 2. Timed media | Create a card from a subtitle line or a precise moment in a recording, with the clip and its source attached. |
| 3. Mobile capture and reading | Tap a word or select a passage, photo, or shared link on iPhone or iPad and create the card on the spot. |
| 4. Courses and discovery | Follow a guided path or find the next piece of material at the right level, then create cards from it as you read or watch. |
| 5. Distribution and ecosystem | Install useful content and integrations with a predictable, supportable setup. |

## First release target

A learner reads a page in Chrome with Reading Mode and mines a sentence from the word panel into a meaning card and a Cloze card that keep the page as their source. The learner then reviews them offline and sees the result sync to an iPhone or iPad.

The order is a recommendation. Each milestone has a release condition, verified by headless automated tests. Scope and calendar estimates will be set after implementation sizing.

## Current product and design boundaries

The December 2026 checkout already contains the core capabilities needed to build this roadmap incrementally.

### Capabilities already implemented

- **Study and scheduling.** Native review on Mac, iPhone, and iPad with FSRS, daily limits, undo, reminders, and workload and retention statistics. Practice includes reveal, typed answers, Cloze, choices, ordering, image occlusion, and audio interactions. [Feature index](https://neoanki2.github.io/features/), [Statistics guide](https://neoanki2.github.io/user/statistics/).

- **Authoring and portability.** Typed item fields and configurable Card setups support text, images, audio, and video. Decks, tags, native imports, portable deck files, and deck builders provide the foundation for reusable content and templates. [Authoring guide](https://neoanki2.github.io/user/authoring-items/), [Import and export](https://neoanki2.github.io/user/import-export/).

- **Local library and sync.** The library works offline. Optional private iCloud sync carries items, reviews, and shared media across Apple devices. Personal submission recordings remain local. The Mac automation API is scoped and opt-in. [iPhone and iPad guide](https://neoanki2.github.io/user/iphone-ipad/), [Local API guide](https://neoanki2.github.io/user/local-api/).

- **Language and course foundations.** Known Words, offline dictionaries, cited examples, contextual cards, and Chrome Reading Mode already exist. Reading Mode can score the open page and mine its text. Courses on decks order lessons followed by native review, and converted Japanese Academy decks use them. [Chrome companion guide](https://neoanki2.github.io/user/chrome-companion/), [Courses guide](https://neoanki2.github.io/user/courses/).

### Design boundaries

Keep items, card generation, and scheduling domain-neutral. A subject or language should enter through data, a reusable setup, or a provider. Course progress, reading recognition, listening recognition, and card memory each describe a different learner action.

- **Create cards in context.** One Card Creator appears wherever the learner meets the material: a web page, a subtitle line, a reader selection, an OCR result, or a shared item. It is prefilled with the selection, its sentence or cue, a dictionary meaning when available, media, and the source. **One-Click** creates the card with the remembered deck, card setup, and field roles. **Edit** opens the same prefilled card for changes first. There is no inbox, draft queue, or "finish later" state. Later corrections use the ordinary item editor.
- **Keep the source with the item.** Any item can carry domain-neutral source provenance: title, link, original excerpt, and a text-quote, page, or timestamp locator. Later milestones reuse the same record to reopen a page, a book position, or a media moment.
- **Automate every release condition.** Each milestone's release condition is proven by headless automated tests: deterministic fixtures, unit tests of the companion's rules, a headless Chromium smoke test against a fixture API, deterministic multi-device sync simulations, and headless journey tests over the apps' feature models. No manual GUI steps are release gates; rendering and assistive-technology checks are done by hand when a change needs them.

Use native fields and the existing portable deck format for authored content. The architecture currently excludes legacy Anki file and template compatibility. Any reconsideration belongs in a separate product decision.

The evidence baseline is repository checkout cffd56e with local changes. This is a source-based inventory and a proposed roadmap. A competitive audit informed the capture and immersion work.

## Milestones 0–1 — Study reliability and in-context card creation

Protect daily review while making it easier to decide what to study and create the right cards where the material is.

### 0. Study and library reliability

#### Bulk CloudKit sync reliability (ASAP)

The December 9 investigation found that a scheduler migration replayed 20,100 card schedules and generated 40,200 journal entries. Hours later, 12,462 card snapshots from that migration remained in the Mac upload queue. Both devices had all of those cards and matching review IDs when compared. The saved due times differed for 11,846 of the cards. CloudKit returned HTTP 429 repeatedly for more than six hours. The exact quota trigger remains unknown. Large deck imports pose a similar risk because card batches can run back-to-back and each attachment requires a separate server lookup before upload. [Apple’s CloudKit throttling guidance](https://developer.apple.com/documentation/technotes/tn3162-understanding-cloudkit-throttles).

The local retry fix let queued downloads proceed after a throttled upload and preserved confirmation progress across retries. The remaining work is to reduce and pace bulk traffic so routine study stays current during imports and scheduler migrations.

- **Pace bulk transfers.** Give the CloudKit workers a shared request budget. Reserve capacity for reviews and undos. Coalesce superseded card snapshots and batch attachment lookups where safe. Honor CloudKit’s retry deadline and increase the delay between bulk attempts when throttling repeats.
- **Keep progress durable and measurable.** Resume from saved checkpoints after interruption. Record aggregate request counts and throttles by operation, queue depth, review delivery latency, and time for bulk transfers to finish.
- **Verify on live CloudKit.** Use a Mac and an iPhone signed into the same test account. Import a 20,000-card deck with media on one device while studying on both. Reviews and undos must continue to reach both devices. Interrupt and resume the import, then verify both libraries contain the expected items, media, review history, and card schedules. Exercise a bulk scheduler migration separately.

Pacing, coalescing, batched attachment lookups, durable pacing checkpoints, and local metrics (**Copy Sync Details**) are implemented; see [ADR 0008]({{ '/adr/0008-cloudkit-bulk-transfer-pacing/' | relative_url }}). After 1.0.371, graded card schedules upload with their reviews ahead of the backlog, throttled statistics and learning-time zones no longer hold library sync, and remote card schedules no longer wait for the local backlog; see [ADR 0009]({{ '/adr/0009-review-schedules-ahead-of-bulk-sync/' | relative_url }}). After 1.0.372, changes already staged on a device apply without waiting for a CloudKit read; see [ADR 0010]({{ '/adr/0010-apply-staged-sync-changes-locally/' | relative_url }}). Deterministic two-device simulations cover the import, migration, and upgrade scenarios. Live CloudKit verification on a Mac and an iPhone remains.

Keep CloudKit while validating these changes. Revisit the backend if realistic imports still repeatedly delay reviews or fail to finish after batching and pacing changes.

#### Study, authoring, and recovery

- **Study and workload.** Polish the path from first launch to first review. Make due reviews, new material, backlog, and course progress easy to understand. Improve recovery after interruptions, undo, and answer corrections. Use current workload forecasts to guide scope and daily limits.

- **Library and authoring.** Improve search and filters across decks, tags, item types, and sources. Add safe bulk organization and clearer duplicate handling. Offer editable starter setups for definitions, worked examples, diagrams, procedures, quotations, and listening.

- **Recoverability.** Make sync progress, missing attachments, import failures, and interrupted transfers actionable. Verify large-library performance and backup/export recovery with restore drills. Preserve schedules through ordinary edits and clearly explain any edit that creates a new retrieval task.

**Release condition.** Core study, editing, import, and recovery journeys pass on Mac, iPhone, and iPad, including offline review followed by reconnection.

### 1. In-context card creation

- **Card Creator in the page.** Select text in Chrome and press a shortcut, or use Reading Mode's word lookup, to open one in-page Card Creator. It is prefilled with the selection, its sentence, and a dictionary meaning from an installed pack. **One-Click** creates the card immediately and shows a confirmation with **Edit** and **Undo**. **Edit** first lets the learner change fields, deck, card setup, and tags. Warn about a likely duplicate before or right after creation.

- **Field roles and defaults.** Map Selection, Sentence, Meaning, and Notes onto the fields of any card setup, suggested from field names and remembered per setup. Remember the last deck and card setup per page language, and let learners pin defaults and default tags. Language and general subjects use the same roles.

- **Source provenance and safe retry.** Store the page title, link, original excerpt, and a text-quote locator with the item, instead of writing them into a card field. Show the source in item details on Mac, iPhone, and iPad, where it can be removed. Use the existing local API and pairing. A retry after a lost response or an unreachable app reuses the same request and creates one item.

**Release condition.** Create a science card from a passage with One-Click and a Spanish card from a sentence with Edit and dictionary fill. Each item keeps its source, through review and sync to a second device. A retry after a lost response, or after the app was unavailable, creates exactly one item. The companion's unit tests and headless Chromium smoke test against the companion fixture, plus deterministic sync simulations, prove each step.

**Status.** Narrowed on 2026-12-12. The Chrome companion now does one thing: Reading Mode, with sentence mining from the word panel (**Mine sentence**), where each mined set keeps the page as its source. The in-page Card Creator, One-Click, its shortcuts, field roles, and pinned defaults were retired from the companion, together with the popup's manual Basic-card form and Settings' **Estimate my level**. Item sources on Mac, iPhone, and iPad and their sync remain. Evidence: the Reading Mode and sentence-mining unit tests in `Extensions/Chrome/tests/` (`worker.test.js`, `page.test.js`, `unit.test.js`, `reader.test.js`), the web-page scenario of the headless smoke test `Extensions/Chrome/tests/integration.mjs`, `Tests/NeoAnkiAPITests/APIItemSourceTests.swift` (the source survives review), and `Tests/NeoAnkiFeaturesTests/ItemSourceReviewSyncTests.swift` (a reviewed item keeps its source through sync to a second device and back). The companion's next capability is sentence mining from videos (Milestone 2).

Competing card creators remember the last deck and card type and keep both one-click and manual creation available; NeoAnki2 adopts that interaction.

## Milestone 2 — Timed media and source-rich cards

Make the current moment in a video or recording available for study while keeping playback and review tied to the original source.

In Chrome, this is the companion's next capability: sentence mining from videos, alongside Reading Mode, with the same word panel and **Mine sentence** flow applied to subtitle lines.

**Status.** The Chrome provider for YouTube shipped on 2026-12-12 ([ADR 0013](../adr/0013-video-sentence-mining/)).
- NeoAnki2 parses YouTube json3 and XML, WebVTT, and SRT captions, picks the track for the learning language, and plans phrases (`POST /v1/reading/transcripts`).
- Reading Mode reads them as a subtitle line over the player, with previous, replay, and next.
- **Mine sentence** on a phrase saves the video's frame and the phrase's audio. The app converts them from browser captures.
- Each mined set keeps a timestamp source that item detail opens at the moment.

Evidence:
- the caption, subtitle-line, and media-upload unit tests in `Extensions/Chrome/tests/worker.test.js` and `page.test.js`, and the YouTube scenario of the headless smoke test `Extensions/Chrome/tests/integration.mjs`;
- `Tests/NeoAnkiTimedMediaTests`;
- `Tests/NeoAnkiAPITests/APIVideoMiningTests.swift` and `APIBrowserCaptureTests.swift`;
- `Tests/NeoAnkiFeaturesTests/VideoMinedSetSyncTests.swift`.

Remaining:
- the local-file player with SRT/WebVTT import and a searchable transcript;
- other providers and generic HTML5 video;
- aligning human captions with recognized word times;
- adjustable clip boundaries and crops;
- a second caption track;
- mining in full-screen video;
- filtering to phrases with one unfamiliar word.

### Foundation for video and audio

- **Timed sources.** Represent a local recording or supported video link, its duration, and optional timed cue tracks. Import SRT and WebVTT for a local file and allow manual time ranges when captions are unavailable. Handle overlapping cues, missing tracks, and broken links.

- **Player and transcript.** Start with local audio/video plus a supported browser video integration such as YouTube. Keep a searchable transcript in sync with playback. Offer line stepping, replay, speed control, adjustable boundaries, and a second caption track when available. Open the Card Creator from a selected cue or adjacent cues.

- **Card Creator on the cue.** Selecting a subtitle line or cue opens the same Card Creator used on web pages. **One-Click** fills the cue text, a screenshot, a short audio clip when the source permits capture, and an item source with a timestamp locator, then creates the card with the remembered deck, card setup, and field roles. **Edit** shows the same prefilled card with adjustable clip boundaries and frame or crop. Save through the ordinary media and item model. Keep the cue text and jump link when media capture is unavailable. Expose cue text, screenshots, and audio as field roles so they can be used on either side of a card.

- **Language and general-study modes.** Use the same cue for a language lookup, a concept explanation, an audio-first recall cue, or a screenshot-based question. Add known-word highlighting and an option to filter to cues with one unfamiliar word when a language pack provides reliable parsing.

### Integration order

Establish the workflow with local files and one browser provider. Expand to additional streaming providers and podcast feeds after verifying playback, caption access, and capture support per provider. Offer optional transcription or translation after direct cue access and import work reliably.

**Release condition.** Create a card for a concept from a lecture and for a phrase from a language video. Review both with the expected media offline when a local copy is allowed, reopen each source at the right position, and recover cleanly when the original becomes unavailable. Automated tests prove each step: fixture media with SRT and WebVTT tracks, headless playback and cue-capture tests, and a simulated unavailable source.

Competing workflows support interactive subtitles, media-rich cards, and several playback modes. These are useful benchmarks for the proposed player and capture features.

## Milestone 3 — Mobile capture, OCR, and reading

Give iPhone and iPad users the same in-context Card Creator, from selection to review, without needing a Mac to prepare the source.

### Mobile intake and reading

- **Share sheet and clipboard.** Accept selected text, supported URLs, images, and document excerpts, and open the Card Creator prefilled from them with One-Click or Edit. Route supported video links into the timed transcript flow. For other links, keep the link as the item source and let the learner select an excerpt.

- **Photo and screenshot OCR.** Add camera, image, and selected-page input. Keep recognized spans tied to their image regions, allow correction in the Card Creator before creating, and support selecting a crop. Make horizontal, right-to-left, and vertical reading order testable. Handle low-confidence or mixed-script text with a visible correction path.

- **Interactive reader.** Start with pasted text and local plain-text files. Add supported web pages and EPUB with chapter navigation, bookmarks, reading progress, and source locators. Tapping a word opens the dictionary lookup with the Card Creator one step away. For general study, selecting a passage opens the Card Creator to turn it into a question or cloze prompt. Consider read-aloud with available voices after reader navigation is stable.

- **Offline and cross-device handoff.** Card creation works offline with local sources. An interrupted Card Creator keeps its in-progress card on the device only so it can be retried without duplicates. Created items, their sources, and permitted attachments sync through the existing library sync model. Let learners choose whether to retain a full image or just a crop. Show when assets are pending, available locally, or missing.

### Representative journeys

A field learner photographs a diagram, crops a label, and creates a recognition card with One-Click. A reader shares a quotation and edits a recall prompt in the Card Creator, keeping its chapter reference as the source. A language learner taps a word in a scanned passage and creates a card with its reading, meaning, and original context.

**Release condition.** Each journey starts from the appropriate iPhone or iPad entry point, works after the network is disconnected when the source is already local, and produces equivalent review content on the Mac after optional sync. Headless journey tests over the shared feature models with fixture images and text, plus deterministic sync simulations, prove each journey without manual device steps.

The earlier audit identified camera OCR and the mobile reader as gaps. Competing tools offer OCR, file reading, and share entry points.

## A language-independent design

Optional language packs extend the shared capture, authoring, and study flow. The same feature should be usable when the learner has no dictionary installed.

### Language capabilities

- **Text and identity.** Store source and answer languages independently. Respect script, region, text direction, and mixed-language spans. Preserve the source’s exact text while mapping spellings and inflections to dictionary forms. Keep ambiguous forms selectable and allow lookup of multiword expressions.

- **Replaceable language tools.** Use language-specific segmentation, inflection handling, dictionaries, and frequency data when present. Express readings, stress, tone, pitch, and transliteration as optional data. Keep multiple dictionaries selectable by learning and meaning language, and show unavailable features clearly.

- **Meaning and audio.** Distinguish a dictionary gloss from a contextual translation, and original or native-speaker audio from generated speech. Make sentence explanations and translation optional, editable, and attributed to their provider. Keep lookup and the Card Creator usable offline with installed packs.

- **Recognition and production.** Reuse Known Words where it applies. Make reading, listening, and production evidence explicit as those signals become available. Compute vocabulary coverage from supported analysis and show how much material was unassessed. Use one-unfamiliar-word cues only when segmentation and known status are trustworthy.

### Cross-language acceptance

| Representative test | Behavior to verify |
| --- | --- |
| English and Spanish | Word and phrase boundaries, inflection, diacritics, and distinct source and answer languages. |
| Arabic and mixed-script text | Right-to-left layout, bidirectional selection, and stable source offsets. |
| Mandarin and Japanese | Unspaced text, readings, ambiguity, and vertical layout where supported. |
| No language pack | Manual clipping, item creation, source links, and review across general subjects. |

The examples define test coverage. Actual dictionary, OCR, and audio availability should be published per language and platform.

## Milestone 4 — Courses and content discovery

Help learners choose what to study next and turn a collection of items into a coherent course.

**Status.** Course foundations landed on 2026-12-14 ([ADR 0014](../adr/0014-shared-content-rendering-and-editing/), [ADR 0015](../adr/0015-courses-on-decks/)).
- A deck can carry one course with units, lessons, and the practice items each lesson introduces, with strict or suggested gating. Reading progress is stored per lesson, separate from card grades, and syncs through iCloud.
- Lessons use the built-in Lesson type and the new Document field: headings, lists, tables, callouts, examples, media, collapsible sections, and readings shown on request. Mac and iOS share one renderer and editor.
- Schema 43 converts the recognized Japanese Academy decks into courses without changing cards, schedules, or study order.
- Not done yet: course authoring, course import, courses in portable decks, prerequisites, previews, and revisions.

### Reusable courses

- **Course structure.** Generalize ordered lesson support into portable course metadata with units, optional prerequisites, lesson content, media, and linked practice. Keep reading progress separate from card grades. Support resuming, skipping, previewing, and continuing study with existing review schedules.

- **Content and authoring.** Provide a starter course template and a predictable deck authoring workflow. Support one new skill, concept, or term at a time where it suits the material. Use example tracks for topics such as anatomy, music, and a language fundamentals course. Include attribution, scope, prerequisites, and revision history.

- **Course updates.** Preview revisions and preserve lesson progress and card history when identities stay stable. Show learners when a revised item changes what they are being asked to recall. Package course media for offline use and allow individual units to be installed.

### Content recommendations

- **Start with a small catalog.** Index supported materials by subject, length, format, level, language when applicable, and source. Start with material the app can open or link to reliably. Let learners filter by goal, available time, and difficulty.

- **Explain recommendations.** Rank language content using vocabulary coverage and identify suitable practice cues. For general subjects, use explicit skills, prerequisites, and learner-selected topics. Show why a result was recommended and give the learner a way to adjust the estimate.

- **Create cards from what you read.** Recommended material opens in the reader or player, where the same Card Creator is available. Creating cards from the material is the bridge from discovery to practice.

- **Progress and next steps.** Offer resume links and distinguish lesson completion, review workload, and recall evidence. Surface the next suitable lesson or source without silently changing the learner’s scheduled queue.

**Release condition.** An author builds and updates courses in two different subjects using the same structure. A learner can explain why a source was suggested, open it, create a card from it, and continue the relevant lesson or study flow. Automated tests with fixture courses and catalogs prove each step.

## Milestone 5 — Distribution and release criteria

Make the workflow easy to install and maintain. Use observed demand and reliable source support to decide how far to expand platform coverage.

### Distribution and ecosystem

- **Get started in minutes.** Publish a simple route from installation to the first created card. Improve extension packaging and pairing, provide sample items and reusable setups, and make supported packs and courses discoverable by subject or language. Show download size, offline availability, and attribution.

- **Author and integrate.** Extend the portable deck format and local API alongside changes to courses, capture, and media. Publish versioned examples and migration guidance for educators and integration authors. Validate imports before writing and preview updates with effects on cards and progress.

- **Expand where demand is proven.** Evaluate Safari or other browsers, new streaming integrations, and Android or web access against demand, provider capabilities, sync complexity, and maintenance capacity. Establish ownership for each integration before widening support.

### Measures and release criteria

- **Learner outcomes.** Track time from selection to created card, the One-Click versus Edit rate, undo and edit-after-create rates, duplicate warnings, return to review, offline review completion, and time to resume after sync. For discovery, measure whether learners open recommended material and find its difficulty appropriate. Use opt-in or local measurement and establish baselines before setting targets.

- **Quality across milestones.** Verify accessibility with VoiceOver, keyboard navigation, Dynamic Type, and bidirectional text. Exercise sync conflicts, interruption recovery, schema migrations, restore, and large libraries. Test media and dictionary availability explicitly. Keep personal recordings and optional processing under the learner’s control.

- **Decisions before expansion.** Confirm which browser and media provider to support after the pilot, where to source licensed course and dictionary content, and which optional online services are worth operating. Budget for ongoing integration maintenance and clearly document platform-specific availability.

**Release condition.** A new learner can install the companion or mobile app, complete a supported selection-to-review journey, and recover from a typical interruption using the in-product guidance. Automated install-and-pair fixtures prove the journey.
