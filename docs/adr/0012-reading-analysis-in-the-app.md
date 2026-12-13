---
title: "ADR 0012: Reading analysis in the app"
description: Reading Mode's segmentation, dictionary forms, Known Words states, lookups, and level placement run in the app's NeoAnkiReading library behind three local API endpoints; the Chrome companion keeps only the page.
audience: developer
---

# ADR 0012: Reading analysis in the app

- Status: Accepted
- Date: 2026-12-12
- Context: [Chrome companion]({{ '/user/chrome-companion/' | relative_url }}),
  [Reading Mode analysis parity]({{ '/testing/reading-parity/' | relative_url }})

## Context

Reading Mode began in the Chrome companion. Its JavaScript segmented page text
with `Intl.Segmenter`, joined Japanese pieces into dictionary words, asked the
app for dictionary forms, matched them against a copy of the Known Words
snapshot kept in Chrome, ranked dictionary entries for the word panel and
One-Click, and computed the level estimate. Every rule existed only in a
browser extension, so the apps could not offer the same reading on iOS or the
Mac, and every fix had to be made, tested, and shipped in JavaScript.

## Decision

1. **The analysis is a Swift library.** `Sources/NeoAnkiReading` holds the
   segmentation, Japanese joining, hyphenated compounds, tracked phrases,
   dictionary forms, Known Words states, coverage, "Mark the rest as known",
   sentence context, entry ranking, meanings, One-Click meanings, and
   placement. It was ported rule for rule and checked against goldens recorded
   from the JavaScript, which are now frozen.
2. **ICU 78.3 is vendored.** The app must cut words exactly where Chrome's
   `Intl.Segmenter` does, or underlines, judgments, and saved lemmas would
   differ between surfaces. Apple's tokenizers agree for English and
   Ukrainian but join only 10 of 138 Japanese corpus blocks alike. The system
   ICU has no public headers, and swift-foundation-icu ships 33 MB of data and
   keeps the system's symbol names. `Sources/CNeoAnkiICU` builds ICU's common
   library with only the break data (4.4 MB on arm64) and renames its symbols
   with the `_neoanki` suffix so they never meet the system's ICU.
3. **The API is the boundary.** The companion calls three endpoints, listed in
   the typed endpoint registry and `docs/api/`, behind the `reading.analysis`
   capability:
   - `POST /v1/reading/analysis` (`known-words.read`): units with UTF-16
     offsets, kind, dictionary forms, judgment lemma, and state for each block,
     coverage, and optionally the "Mark the rest" list;
   - `POST /v1/reading/lookups` (`vocabulary.read`): meanings, note, lemma,
     One-Click meaning, state, and the word's sentence in its block;
   - `POST /v1/reading/placements` (`known-words.read`): the words to mark from
     the level-estimate answers.

   The app caches dictionary forms per pack revision and analyzers per Known
   Words version, so the page can ask again after every judgment. An app
   without the capability gets "Update NeoAnki2 to use Reading Mode."; there
   is no JavaScript fallback.
4. **The page batches.** The companion sends the visible paragraphs first in
   small batches, several at once, and draws each answer as it arrives, then
   the rest of the page nearest first. On a 150,000-character Japanese page
   the first underlines appear after about 0.26 s and the screen is complete
   after about 1.2 s (`Extensions/Chrome/tests/reading-speed.mjs`).

## Consequences

- iOS and the Mac can offer Reading Mode with the same rules by calling
  `NeoAnkiReading` directly.
- **No offline copy.** The companion no longer keeps Known Words in Chrome.
  When NeoAnki2 is closed, underlines already drawn stay and the rest of the
  page waits; earlier saved copies are deleted when the extension updates.
- Page text goes to the app on this Mac over loopback, block by block. Text is
  made well formed first (`String.prototype.toWellFormed`), because the app's
  JSON parser rejects lone surrogates; lengths and offsets do not change.
- The goldens can no longer be recorded. An intended change to the analysis
  updates them by hand and is listed in the parity page.
- **What stays in JavaScript:** the DOM (text blocks, highlights, the panel,
  the Card Creator's roles and source), batching and the request client,
  storage, drafts, pending saves and retries. Some small rules remain too:
  - the panel's status labels (`describe`);
  - the page's coverage tally across batches;
  - `sameSentence` for duplicate cards;
  - the Card Creator's primary language and four-word One-Click guard;
  - the popup's rendered suggestions.

## Future improvements

- **Popup suggestions through lookups.** The popup still ranks and renders
  `GET /v1/vocabulary-packs/{id}/entries` results itself (`renderEntry`,
  `applyAutofill`, `DictionaryLookup`). `POST /v1/reading/lookups` could
  supply them, so the popup and the panel would show the same meanings.
- **The four-word guard.** One-Click asks for a meaning only for selections of
  at most four words, split on whitespace, which is meaningless for Japanese.
  The app could decide when a selection is a word or phrase.
- **`sameSentence` and Cloze `indexOf`.** Duplicate detection compares
  normalized lowercase sentences. The panel's Cloze preview and the Card
  Creator's sentence fallback find the word with `indexOf`, which can pick an
  earlier occurrence. The lookup's `context`
  (sentence and occurrence) could carry both.
- **Coverage summing.** Per-request coverage cannot be added across batches,
  so the page counts distinct keys itself. The analysis could return page
  coverage for a list of keys, or the page could send them.
- **The placements scope.** `POST /v1/reading/placements` needs only
  `known-words.read`, although it reads the pack's frequency list. Requiring
  `vocabulary.read` as well would match the lookup endpoint.
- **ICU renaming.** A few ICU internal helper classes outside the versioned
  namespace keep their names, and `U_HAVE_DLOPEN` is left at its default.
  Renaming the helpers and disabling `dlopen` would close the remaining
  chances of meeting another copy of ICU.

## Addendum (2026-12-13)

The Chrome companion retired its in-page Card Creator, One-Click, popup card
form, and Settings' "Estimate my level" on 2026-12-12 (PR #202). No other
client had adopted the app-side surface that served only them, so it was
removed: `POST /v1/reading/placements`, the lookup's `oneClick` and
`oneClickMeaning` members, and the library's One-Click, placement, and
ported `renderEntry` and `applyAutofill` rules. Each lookup now searches the
dictionaries once, for the word panel. The future improvements above about the
popup's suggestions, the four-word guard, and the placements scope no longer
apply. The frozen lookup goldens still record the One-Click answers; the
parity checks compare the rest.

## Addendum (2026-12-14)

The word panel's status and Mine sentence's example choices moved to the app,
so the companion only draws them. The two copies of the status rules had
drifted: the JavaScript `describe` let the word's state in text decide (spoke,
mined as the noun and not yet reviewed, shows as known through known speak),
while the Swift `ReadingRules.describe`, used only by a test, still let the
spelling's Known Words rows decide. `ReadingRules.describe` now follows the
JavaScript, with its unit cases ported to `ReadingModelTests`, and `POST
/v1/reading/lookups` returns its answer as `status` (`state`, `label`,
`detail`, `clozeMature`, `explicit`, `hasCards`, `hasReviewedCards`,
`judgmentLemma`). The companion no longer reads `GET
/v1/known-words?expression=` for the panel. It keeps only a state's name for
the moment between a judgment and the app's next status, and its optimistic
underlines (`anticipate`), which use `hasCards` and `hasReviewedCards`.

`ReadingMeanings.offers` and `leavesLetter` replace the composer's example
filter and `sameSentence`: each example carries `minable`, and the lookup's
`context` carries `minable` for the page's sentence. Both are additive; every
example is still listed. "What stays in JavaScript" above no longer includes
the panel's status labels, and the `sameSentence` item under future
improvements now applies only to the Cloze preview's `indexOf`.
