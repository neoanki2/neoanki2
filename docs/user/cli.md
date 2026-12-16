---
title: Command-line tools
description: Migrate template libraries, preview course imports, and generate test fixtures from the command line.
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
