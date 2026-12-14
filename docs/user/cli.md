---
title: Command-line tools
description: Repair poem decks, migrate template libraries, preview course imports, and generate test fixtures from the command line.
audience: user
nav_order: 11
parent: User Guide
---

# Command-line tools

The source checkout includes command-line tools for maintaining a local
NeoAnki2 library. Build them from the repository root with `swift run`.

To move a complete deck between libraries, use **File → Export Deck…** and
**File → Import Deck…** with a portable `.neodeck` file; see
[Import and export](../import-export/#export-a-portable-deck).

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

## Internal fixture command

The `neoanki-deck` executable in the `NeoAnkiCore` package contains one
**internal development command**:

```text
neoanki-deck generate-ui-fixtures <output-directory>
```

It generates the portable deck and import fixtures the Mac journey tests read
from `Tests/NeoAnki2Tests/Fixtures`, such as sample `.neodeck` portable decks,
in the output directory, using a temporary library. When the output directory
contains `media/cover.png`, it also builds the Store review deck around that
image. Run it against that directory to regenerate the committed fixtures. The
command keeps its historical name from the retired UI tests. It is not part of
any user workflow.
