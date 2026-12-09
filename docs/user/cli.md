---
title: Deck authoring CLI
description: Build and run neoanki-deck to build a portable deck from editable source files.
audience: user
nav_order: 11
parent: User Guide
---

# Deck authoring CLI

`neoanki-deck` is a command-line tool in the `NeoAnkiCore` Swift package. Its
build command turns a directory of editable deck source files into a `.neodeck`
file for import. It uses a temporary library and leaves your study library alone.

## Build a deck file

From the repository root, run:

```bash
swift run --package-path NeoAnkiCore neoanki-deck build docs/examples/Biology.neoanki Biology.neodeck
```

Open the resulting file in NeoAnki2. On Mac, double-click it in Finder or
choose **File → Import Deck…**.

## Validate a bundle

From the repository root, run:

```bash
swift run --package-path NeoAnkiCore neoanki-deck validate path/to/Biology.neoanki
```

The source directory must contain `deck.jsonl`. You can keep an existing
`.neoanki` directory name or use a plain directory such as `Biology`.
Pass the directory itself. A symbolic link to the source directory is rejected.
Validation checks the complete bundle without importing it, including:

- `deck.jsonl`, listed item parts, UTF-8 JSONL syntax, and exact allowed keys;
- identifiers, references, deck hierarchy, item types, fields, templates, and
  generation conditions;
- version-3 root and descendant item-type policies, including ordered
  references and valid defaults;
- item values, tags, required fields, rich text, cloze markers, and study exercises;
- media paths, confinement, signatures, kinds, sizes, and aggregate limits; and
- source-file, record, part, deck, type, field, template, item, and media
  limits.

Rich-text values may use the version 2 span format to preserve supported
styles, semantic text colors, relative text sizes, and safe HTTP, HTTPS, or
mailto links. The validator also accepts legacy version 1 rich text; conflicting
legacy style pairs are normalized during import.

For a Study Exercise field, provide a `studyExercise` object. The validator
checks that the exercise has valid prompts, answers, and options for its kind.

For new bundles, use manifest version 7. The root deck must provide a
non-empty `itemTypes` array; add `defaultType` when one choice should be
recommended. Descendants inherit the nearest declaration unless they provide
their own non-empty array.

Template records may include the optional `fitStudyArea` boolean to preserve
the Card setup's **Fit study area** display preference. When omitted, it
defaults to `false` for compatibility with existing bundles.

A valid bundle prints:

```text
Valid authored deck: /absolute/path/to/Biology.neoanki
```

and exits with status `0`. An invalid bundle writes one or more stable,
compiler-style diagnostics to standard error and exits nonzero:

```text
/path/Biology.neoanki/items/cells.jsonl:18: AD222: Item contains unknown field "backs".
```

Each diagnostic includes the source file, line, stable `AD…` code, and
description. Fix the diagnostics before building the `.neodeck` file. Validation does not modify the bundle or your NeoAnki2
library.

Poem and prose builders share these semantic checks while creating content
directly in the app. The CLI continues to validate existing authored bundles
independently of the app's native builder workflow; its command and diagnostics
are unchanged.

## Repair local poem decks

With NeoAnki2's local API enabled, set `NEOANKI_API_TOKEN` to an approved token
with `library.read` and `items.write` scopes. All live repairs use the API:

```bash
swift run neoanki-poem-repair --dry-run
swift run neoanki-poem-repair --opening-cards --dry-run
swift run neoanki-poem-repair --opening-cards --apply
```

`--opening-cards` also adds an opening-line card when the deck title differs
from its first line, ignoring case, punctuation, whitespace, and Unicode
representation differences. An existing opening card is retired if its title
now gives the first line; the dry run reports additions, updates, and retirements.
Without that option, the command repairs continuation prompts and stanza spacing
while preserving the current opening-card policy.

Back up the SQLite library before applying. The installed app must support
ordered bulk requests; the command checks the advertised API contract and
refuses to apply against older builds. `NEOANKI_API_PORT` overrides port `8766`.
Each deck is repaired in one atomic transaction with a complete expected-content
snapshot. Stale plans are rejected. Existing card identities and learned
schedules are preserved, and the command verifies the result and a no-change
second plan. Decks whose source order is uncertain need manual review. A repair
requiring more than 500 operations is rejected instead of partially applied.

For a headless audit without a token, use a **consistent SQLite backup**, not a
copy of an active database file:

```bash
swift run neoanki-poem-repair --opening-cards --snapshot /path/to/backup.sqlite
```

Snapshot mode reads a disposable copy, leaves the supplied backup unchanged,
and never applies changes. Create a current backup again before live repair,
and keep its card-memory and review-history baseline for post-repair verification.

## Migrate a version-1 template library

The one-shot `neoanki-template-migrator` upgrades a local library from stored
prompt/answer sides to template definition format 2. Keep NeoAnki2 closed and
back up both the database and media directory first:

```bash
swift run neoanki-template-migrator plan --database /path/to/neoanki2.sqlite
swift run neoanki-template-migrator apply --database /path/to/neoanki2.sqlite
swift run neoanki-template-migrator verify --database /path/to/neoanki2.sqlite
```

`plan` reads item-type definitions only and reports structural mappings.
`apply` rejects broken field references, validates every transformed item type,
preserves item/template/card/review/response/media identities, refreshes
digests and change records, and performs one atomic commit. `verify` checks the
format marker, references, counts, and SQLite integrity. The app deliberately
contains no runtime decoder for the earlier definition format.

If the invocation itself is wrong, the tool prints:

```text
Usage: neoanki-deck build <source-directory> <output.neodeck>
       neoanki-deck validate <source-directory>
```

## What validation does not do

The `validate` command checks editable source directories. The deck-building
commands do not:
- import JSON or CSV row files used by **File → Import…**;
- open or repair the local NeoAnki2 library;
- preserve or transfer review history; or
- support Anki `.apkg` or `.colpkg` packages.

Use the app's **File → Import Deck…** on the output of `build`. Import remains
all-or-nothing and allocates fresh deck, item, and card identifiers.

## Internal fixture command

The executable also contains:

```text
neoanki-deck generate-ui-fixtures <output-directory>
```

This is an **internal development command** for generating UI-test fixture
files such as sample portable decks. It creates and writes files in the output
directory and is not part of the authored-deck validation or normal deck-building workflow.

For the authored source layout and all supported records, see the
[Authored Deck Format]({{ site.baseurl }}/AUTHORED_DECK_FORMAT/).
