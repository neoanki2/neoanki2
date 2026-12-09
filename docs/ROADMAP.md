---
title: NeoAnki2 Feature Roadmap
description: Proposed milestones for study, capture, media, courses, and platform growth across subjects and languages.
audience: developer
parent: Developer Guide
permalink: /roadmap/
---

# NeoAnki2 Feature Roadmap

*Product proposal, December 9, 2026*

Make it easy to capture something worth learning, turn it into deliberate practice, and remember it over time. One workflow should serve a lecture, a field photo, a music lesson, a book, or a foreign-language video.

NeoAnki2 already has native authoring, spaced repetition, and cross-device study. The largest product opportunity is to bring source material into that system with less manual work and give learners a clear path from their first item to sustained practice.

## Delivery sequence

| Milestone | Learner outcome |
| --- | --- |
| 0. Study and library reliability | Keep reviews syncing during large imports (ASAP), and make daily study easy to resume and recover across Apple devices. |
| 1. Capture and authoring | Save an excerpt, organize it, and create useful cards without re-entering context. |
| 2. Timed media | Mine a precise moment from a video or recording and review it with its source attached. |
| 3. Mobile capture and reading | Turn a photo, shared link, or passage into a study item on the device where you encounter it. |
| 4. Courses and discovery | Follow a guided path or find the next piece of material at the right level. |
| 5. Distribution and ecosystem | Install useful content and integrations with a predictable, supportable setup. |

## First release target

A learner saves a cited passage from the Mac, creates cards from a reusable setup, reviews them offline, and sees the results sync to an iPhone or iPad. Demonstrate the same journey with a general subject and with language study.

The order is a recommendation. Each milestone has a release condition, with scope and calendar estimates to be set after implementation sizing.

## Current product and design boundaries

The December 2026 checkout already contains the core capabilities needed to build this roadmap incrementally.

### Capabilities already implemented

- **Study and scheduling.** Native review on Mac, iPhone, and iPad with FSRS, daily limits, undo, reminders, and workload and retention statistics. Practice includes reveal, typed answers, Cloze, choices, ordering, image occlusion, and audio interactions. [Feature index](https://neoanki2.github.io/features/), [Statistics guide](https://neoanki2.github.io/user/statistics/).

- **Authoring and portability.** Typed item fields and configurable Card setups support text, images, audio, and video. Decks, tags, native imports, portable deck files, and authored deck tooling provide the foundation for reusable content and templates. [Authoring guide](https://neoanki2.github.io/user/authoring-items/), [Import and export](https://neoanki2.github.io/user/import-export/).

- **Local library and sync.** The library works offline. Optional private iCloud sync carries items, reviews, and shared media across Apple devices. Personal submission recordings remain local. The Mac automation API is scoped and opt-in. [iPhone and iPad guide](https://neoanki2.github.io/user/iphone-ipad/), [Local API guide](https://neoanki2.github.io/user/local-api/).

- **Language and course foundations.** Known Words, offline dictionaries, cited examples, contextual cards, and Chrome Reading Mode already exist. Reading Mode can score the open page and mine its text. The imported Japanese Academy path demonstrates ordered lessons followed by native review. [Chrome companion guide](https://neoanki2.github.io/user/chrome-companion/), [Course study path](https://neoanki2.github.io/user/studying/#japanese-academy-study-path).

### Design boundaries

Keep items, card generation, and scheduling domain-neutral. A subject or language should enter through data, a reusable setup, or a provider. Course progress, reading recognition, listening recognition, and card memory each describe a different learner action.

Use native fields and the existing portable deck format for authored content. The architecture currently excludes legacy Anki file and template compatibility. Any reconsideration belongs in a separate product decision.

The evidence baseline is repository checkout cffd56e with local changes. This is a source-based inventory and a proposed roadmap. The competitive audit informed the capture and immersion work. [Migaku sponsor segment](https://www.youtube.com/watch?v=QUc1vDQKS3M&t=149s), [Migaku feature overview](https://migaku.com/faq/features).

## Milestones 0–1 — Study reliability and capture

Protect daily review while making it easier to decide what to study and create the right cards.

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

### 1. Capture inbox and card creation

- **Capture and provenance.** Save selected web text, pasted text, snippets from supported files, or image references into an inbox. Store the original text, source title and link, and an optional page, selection, or timestamp. Give imported sources stable references where possible.

- **Triage and author.** Let learners edit an excerpt, attach evidence, tag or merge duplicates, save to a deck, and pick a card setup. Preview cues and answers. Support manual fields and optional dictionary fill. Keep saved excerpts available for later without adding them to the due queue.

- **Browser companion.** Extend the existing Chrome companion with inbox capture and reusable deck/setup defaults. Simplify pairing, connection recovery, and saving while the Mac app is unavailable. Use the existing local API and preserve safe retry behavior.

**Release condition.** Capture a cited passage, finish the draft later, and create and review cards from it. Retrying after a lost response creates one saved item. The same flow works for a science passage and a foreign-language excerpt.

## Milestone 2 — Timed media and source-rich cards

Make the current moment in a video or recording available for study while keeping playback and review tied to the original source.

### Foundation for video and audio

- **Timed sources.** Represent a local recording or supported video link, its duration, and optional timed cue tracks. Import SRT and WebVTT for a local file and allow manual time ranges when captions are unavailable. Handle overlapping cues, missing tracks, and broken links.

- **Player and transcript.** Start with local audio/video plus a supported browser video integration such as YouTube. Keep a searchable transcript in sync with playback. Offer line stepping, replay, speed control, adjustable boundaries, and a second caption track when available. Allow capture from a selected cue or adjacent cues.

- **One-save media capture.** Offer a preview with cue text, the chosen source time, a frame or crop, and a short audio clip when the source permits capture. Save through the ordinary media and item model. Retain the excerpt and jump link when media capture is unavailable. Expose cue text, screenshots, and audio as fields so they can be used on either side of a card.

- **Language and general-study modes.** Use the same cue for a language lookup, a concept explanation, an audio-first recall cue, or a screenshot-based question. Add known-word highlighting and an option to filter to cues with one unfamiliar word when a language pack provides reliable parsing.

### Integration order

Establish the workflow with local files and one browser provider. Expand to additional streaming providers and podcast feeds after verifying playback, caption access, and capture support per provider. Offer optional transcription or translation after direct cue access and import work reliably.

**Release condition.** Save a concept from a lecture and a phrase from a language video. Review both with the expected media offline when a local copy is allowed, reopen each source at the right position, and recover cleanly when the original becomes unavailable.

The competitor workflow supports interactive subtitles, media-rich cards, and several playback modes. These are useful benchmarks for the proposed player and capture features. [Migaku media workflows](https://migaku.com/faq/goals).

## Milestone 3 — Mobile capture, OCR, and reading

Give iPhone and iPad users a complete capture-to-review workflow without needing a Mac to prepare the source.

### Mobile intake and reading

- **Share sheet and clipboard.** Accept selected text, supported URLs, images, and document excerpts. Open a clear capture preview and store a draft if the app is interrupted. Route supported video links into the timed transcript flow. For other links, retain the link and let the learner add an excerpt.

- **Photo and screenshot OCR.** Add camera, image, and selected-page input. Keep recognized spans tied to their image regions, allow correction before saving, and support selecting a crop. Make horizontal, right-to-left, and vertical reading order testable. Handle low-confidence or mixed-script text with a visible correction path.

- **Interactive reader.** Start with pasted text and local plain-text files. Add supported web pages and EPUB with chapter navigation, bookmarks, reading progress, and clipping. Offer word lookup where a dictionary is available. For general study, let learners highlight passages and turn them into questions or cloze prompts. Consider read-aloud with available voices after reader navigation is stable.

- **Offline and cross-device handoff.** Make drafts and downloaded excerpts usable offline. Sync opted-in drafts, source markers, and permitted attachments using the existing library sync model. Let learners choose whether to retain a full image or just a crop. Show when assets are pending, available locally, or missing.

### Representative journeys

A field learner photographs a diagram, crops a label, and creates a recognition card. A reader shares a quotation, saves its chapter reference, and writes a recall prompt later. A language learner taps a word in a scanned passage and saves its reading, meaning, and original context.

**Release condition.** Each journey starts from the appropriate iPhone or iPad entry point, works after the network is disconnected when the source is already local, and produces equivalent review content on the Mac after optional sync.

The earlier audit identified camera OCR and the mobile reader as gaps. Migaku’s release history documents OCR, file reading, and share entry points. [Migaku release history](https://migaku.com/blog/changelog).

## A language-independent design

Optional language packs extend the shared capture, authoring, and study flow. The same feature should be usable when the learner has no dictionary installed.

### Language capabilities

- **Text and identity.** Store source and answer languages independently. Respect script, region, text direction, and mixed-language spans. Preserve the source’s exact text while mapping spellings and inflections to dictionary forms. Keep ambiguous forms selectable and allow lookup of multiword expressions.

- **Replaceable language tools.** Use language-specific segmentation, inflection handling, dictionaries, and frequency data when present. Express readings, stress, tone, pitch, and transliteration as optional data. Keep multiple dictionaries selectable by learning and meaning language, and show unavailable features clearly.

- **Meaning and audio.** Distinguish a dictionary gloss from a contextual translation, and original or native-speaker audio from generated speech. Make sentence explanations and translation optional, editable, and attributed to their provider. Keep lookup and manual capture usable offline with installed packs.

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

### Reusable courses

- **Course structure.** Generalize ordered lesson support into portable course metadata with units, optional prerequisites, lesson content, media, and linked practice. Keep reading progress separate from card grades. Support resuming, skipping, previewing, and continuing study with existing review schedules.

- **Content and authoring.** Provide a starter course template and a predictable authored-deck workflow. Support one new skill, concept, or term at a time where it suits the material. Use example tracks for topics such as anatomy, music, and a language fundamentals course. Include attribution, scope, prerequisites, and revision history.

- **Course updates.** Preview revisions and preserve lesson progress and card history when identities stay stable. Show learners when a revised item changes what they are being asked to recall. Package course media for offline use and allow individual units to be installed.

### Content recommendations

- **Start with a small catalog.** Index supported materials by subject, length, format, level, language when applicable, and source. Start with material the app can open or link to reliably. Let learners filter by goal, available time, and difficulty.

- **Explain recommendations.** Rank language content using vocabulary coverage and identify suitable practice cues. For general subjects, use explicit skills, prerequisites, and learner-selected topics. Show why a result was recommended and give the learner a way to adjust the estimate.

- **Progress and next steps.** Offer resume links and distinguish lesson completion, review workload, and recall evidence. Surface the next suitable lesson or source without silently changing the learner’s scheduled queue.

**Release condition.** An author builds and updates courses in two different subjects using the same structure. A learner can explain why a source was suggested, open it, and continue the relevant lesson or study flow.

## Milestone 5 — Distribution and release criteria

Make the workflow easy to install and maintain. Use observed demand and reliable source support to decide how far to expand platform coverage.

### Distribution and ecosystem

- **Get started in minutes.** Publish a simple route from installation to first capture. Improve extension packaging and pairing, provide sample items and reusable setups, and make supported packs and courses discoverable by subject or language. Show download size, offline availability, and attribution.

- **Author and integrate.** Extend the authored-deck format, CLI, and local API alongside changes to courses, capture, and media. Publish versioned examples and migration guidance for educators and integration authors. Validate imports before writing and preview updates with effects on cards and progress.

- **Expand where demand is proven.** Evaluate Safari or other browsers, new streaming integrations, and Android or web access against demand, provider capabilities, sync complexity, and maintenance capacity. Establish ownership for each integration before widening support.

### Measures and release criteria

- **Learner outcomes.** Track time from first capture to first usable card, capture completion and duplicate rates, return to review, offline review completion, and time to resume after sync. For discovery, measure whether learners open recommended material and find its difficulty appropriate. Use opt-in or local measurement and establish baselines before setting targets.

- **Quality across milestones.** Verify accessibility with VoiceOver, keyboard navigation, Dynamic Type, and bidirectional text. Exercise sync conflicts, interruption recovery, schema migrations, restore, and large libraries. Test media and dictionary availability explicitly. Keep personal recordings and optional processing under the learner’s control.

- **Decisions before expansion.** Confirm which browser and media provider to support after the pilot, where to source licensed course and dictionary content, and which optional online services are worth operating. Budget for ongoing integration maintenance and clearly document platform-specific availability.

**Release condition.** A new learner can install the companion or mobile app, complete a supported capture-to-review journey, and recover from a typical interruption using the in-product guidance.
