---
title: Example authored deck
description: Explore Biology deck source with a manifest and JSON Lines records.
audience: reference
parent: Reference
---

# Biology authored deck example

This source directory demonstrates a deck manifest and JSONL item
part. The fast test suite validates it with the same Swift validator used by the
CLI.

- [`deck.jsonl`](Biology.neoanki/deck.jsonl)
- [`items/cells.jsonl`](Biology.neoanki/items/cells.jsonl)

Download the files while preserving the `Biology.neoanki/items/` directory
structure, then run:

```bash
swift run --package-path NeoAnkiCore neoanki-deck build docs/examples/Biology.neoanki Biology.neodeck
```
