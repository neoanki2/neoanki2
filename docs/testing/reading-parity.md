---
title: Reading Mode analysis parity
description: How the app's Reading Mode analysis is checked against the Chrome companion's JavaScript, how word segmentation matches Chrome's, and every known difference.
audience: developer
parent: Developer Guide
permalink: /testing/reading-parity/
---

# Reading Mode analysis parity

Reading Mode's language analysis moved from the Chrome companion into the app
(`Sources/NeoAnkiReading`), which serves it through `/v1/reading/analysis`. The move must not
change what a reader sees: which spans become
one word, their dictionary forms, their known-word state, coverage, and the words "Mark the
rest as known" offers. This page records how that is checked and every difference found.

## Golden recording

The goldens are frozen. The companion no longer has the JavaScript they were recorded from,
and the recorders (`Extensions/Chrome/tests/reading-golden.mjs` and
`Scripts/record-reading-lookup-goldens.mjs`) were removed with it. They stay as the record of
what the JavaScript did; change them only by hand, with the reason in the commit, when an
intended change to the app's analysis or lookup makes a case differ.

The analysis recorder ran the companion's own code:

- `reading-model.js`;
- the segmentation `reading-page.js` applies to a block (`readingUnits`, `phraseSet`, and
  `sentenceContext`, which were moved into `reading-model.js` unchanged so Node can run them
  without a page).

It runs them over the reading corpus (`Extensions/Chrome/tests/corpus`) with the dictionary
forms recorded from the fixture packs (`packs/dictionary-forms.json`). Each language has two
Known Words snapshots:

- `plain`: nothing judged;
- `learner`: knows the corpus's 300 most frequent dictionary forms; marks the next ten each as
  not known, learning, and ignored; tracks multi-word phrases taken from the pages.

For every block it records:

- the word-like segments of `Intl.Segmenter`;
- the units with their kind, state, countability, forms, and judgment lemma.

For every text it also records:

- coverage;
- "Mark the rest as known" with every 50th word opened;
- the sentence context of sample selections.

The goldens are `Tests/NeoAnkiReadingTests/Fixtures/js-golden-{en,ja,uk}.json`, recorded with
Node's ICU 78.3, the vendored version. The lookup goldens,
`Tests/NeoAnkiReadingTests/Lookup/Fixtures/js-lookup-*.json`, are frozen the same way.

The corpus keys the fixture packs are restricted to (`packs/corpus-words.json`,
`packs/japanese-spans.json`, `packs/compound-spellings.json`) now come from the app's
analysis: `ReadingCorpusKeysTests.swift` checks the committed files and writes them again on
request. The packs themselves are committed test inputs, built outside this repository.

`Tests/NeoAnkiReadingTests/Analysis/ReadingParityTests.swift` analyzes the same blocks with
`ReadingAnalyzer` and compares everything. It also checks that analyzing a page five blocks
at a time gives the same units as all at once. To write a per-language summary with every
difference, set `NEOANKI_READING_PARITY_REPORT=/path/to/report.txt`.

## Results

| Language | Segments | Blocks segmented alike | Units identical |
|---|---|---|---|
| English | 7,782 of 7,782 | 142 of 142 | 15,432 of 15,432 |
| Ukrainian | 4,300 of 4,300 | 231 of 231 | 8,583 of 8,583 |
| Japanese | 8,759 of 8,759 | 138 of 138 | 13,646 of 13,646 |

Coverage, "Mark the rest as known", and every recorded selection context are identical in
all three languages when contexts use ICU's plain sentence breaks. **Known differences: none.**

Lookups deliberately go further. Their mining sentence uses ICU's per-language sentence-break
suppressions and, in English, keeps a sentence whole across titles and initialisms such as
*Mr.*, *Dr.*, and *U.S.*. Transcript sentences use the same rule. In the English corpus this
lengthens 55 selection contexts, each to a sentence that contains the plain one, with the same
prefix and suffix. Ukrainian and Japanese contexts are unchanged. `ReadingParityTests.swift`
checks both: the plain contexts still match the goldens, and every mining context that differs
contains its plain counterpart.

## Lookup differences

The lookup goldens (`Lookup/Fixtures/js-lookup-*.json`) cover every reader-scenario sample
word and every distinct corpus word. `LookupParityTests.swift` compares them twice:

- asking for 20 exact entries, as the JavaScript did: every case is identical;
- asking for up to 500, as the app does: seven cases differ.

The JavaScript's 20 entries were cut after the pack sorted them alphabetically, so single-kana
Japanese words with more than 20 JMdict entries lost some. The app keeps them. The best
entry, note, `automatic`, and lemma are the same in all seven:

| Case (JMdict pack `fixture.jmdict.ja-en`) | Difference |
|---|---|
| き | gains the entries the 20-entry cut dropped |
| こう | gains the entries the 20-entry cut dropped |
| し | gains the entries the 20-entry cut dropped |
| そう | gains the entries the 20-entry cut dropped |
| そう, starting a sentence | gains the entries the 20-entry cut dropped |
| ひ | gains the entries the 20-entry cut dropped |
| ふ | gains the entries the 20-entry cut dropped |

Future work on what remains in the companion's JavaScript is listed in the
[Reading analysis ADR]({{ '/adr/0012-reading-analysis-in-the-app/' | relative_url }}).

## Word segmentation

Chrome's `Intl.Segmenter` is ICU's word break iterator. Japanese and Chinese words come from
ICU's dictionary (cjdict); the Japanese joining rules were tuned to the pieces it cuts.
Measured against Node's ICU 78.3 over the corpus, as word-like segments with the same offset
and length:

| Segmenter | English | Ukrainian | Japanese |
|---|---|---|---|
| ICU 78.3, vendored (`Sources/CNeoAnkiICU`) | 100% | 100% | 100% (138 of 138 blocks) |
| apple/swift-foundation-icu (ICU 76.1) | 100% | 100% | 100% |
| System libicucore (ICU 78.1, no public headers) | 100% | 100% | 100% |
| `CFStringTokenizer`, word unit, with locale | 100% | 99.67% | 71.9% (10 of 138 blocks) |
| `NLTokenizer`, word unit, with language | 100% | 99.67% | 71.9% |

NeoAnki2 builds ICU 78.3's common library and only the break data into the app, with
renamed symbols (`Sources/CNeoAnkiICU/README.md`). swift-foundation-icu was not used:

- it ships the full ICU data, 33 MB; a release probe that only segments text is 35 MB;
- on Apple platforms it disables symbol renaming, so its C and C++ symbols carry the
  system ICU's names.

Measured on a stripped release arm64 binary, against one that links only NeoAnkiCore and
NeoAnkiVocabularyKit, NeoAnkiReading adds 4.4 MB (2.9 MB gzip):

| Part | Size |
|---|---|
| Break data and dictionaries | 3.2 MB |
| ICU code | 0.7 MB |
| NeoAnkiReading | 0.4 MB |

That is the cost to the iOS app, which ships arm64 only, once it links the reader. The
universal Mac app carries it in both slices, so it grows by about 8.8 MB (about 5.7 MB
compressed). A clean build compiles ICU in about 14 s on an M-series Mac (61 s of CPU time).

When ICU is updated, the app's segmentation can drift from the frozen goldens. The parity test
pins the vendored version, and the goldens record the ICU version they were made with (`icu`).
An ICU update that changes segments must update the goldens by hand and list each difference
here.

## Rules the port keeps exactly

The analyzer follows the JavaScript in the places where Swift and JavaScript disagree by
default:

- Offsets and lengths are UTF-16 code units, as in the DOM.
- The Japanese limits (twelve pieces, twelve characters) count UTF-16 units.
- String comparisons are by code unit, not canonical equivalence.
- `\s` and `trim` use JavaScript's set: with U+FEFF, without U+0085.
- `\p{Script=Han}`, `\p{scx=Han}`, and `\p{scx=Hiragana}` use tables listed from V8
  (`Shared/ReadingText.swift`), because Swift has no script property.
- The Japanese joining costs are summed in the JavaScript's order, so ties break the same way.

## Dictionary forms the analyzer asks for

The page used to ask the packs about dictionary forms progressively, as blocks scrolled into
view. The goldens use its steady state, with every answer known. The analyzer asks for a block's
forms all at once, so a block's units never depend on which other blocks share a batch:

- In Japanese, it asks about every piece with letters except a one-character particle or
  prefix (は, の, お, ん), and every run of up to twelve adjacent pieces and twelve
  characters. That includes runs starting with a small kana, which the joining rules consult.
- Elsewhere, it asks about every countable word and every spelling of each hyphenated
  compound (`EnglishMorphology.compoundSpellings`).
- It then asks about the units' own spellings, such as tracked phrases.

The page never asks about a one-character particle, and the recorded forms do not list one.
A longer particle that the segmenter keeps whole (では, より) is asked about, because the
page asks the same text as a span elsewhere.
