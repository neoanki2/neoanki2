---
title: "ADR 0011: Item source provenance"
description: Items carry an optional, domain-neutral source record (title, link, excerpt, and a text-quote, page, or timestamp locator) that survives ordinary edits, syncs with the item, and never affects cards or scheduling.
audience: developer
---

# ADR 0011: Item source provenance

- Status: Accepted
- Date: 2026-12-10
- Context: [Roadmap Milestone 1]({{ '/roadmap/' | relative_url }})

## Context

The roadmap now creates cards in context: a Card Creator appears where the
learner meets the material and creates a real item, with One-Click or after
editing. Nothing is parked in an inbox or draft queue. The item itself must
therefore remember where it came from. Until now the Chrome companion wrote
`Source: title\nurl` into the Back field. That mixed provenance into card
content, broke for card setups without a suitable field, and gave later
milestones (timed media, mobile reading) nothing structured to reopen.

## Decision

1. `Item` gains an optional `source: ItemSource`. It holds an optional title,
   an http or https link, the original excerpt, a capture date, and an
   optional locator:
   - `textQuote(prefix, exact, suffix)`, following the W3C Web Annotation
     TextQuoteSelector, so a passage can be found again after page edits;
   - `page(Int)` for books and documents;
   - `timestamp(seconds)` for recordings, reserved for Milestone 2.

   The source is metadata. Card generation, card identity, and scheduling
   never read it.
2. Storage is one nullable JSON `items.source` column (schema 42). The item
   change trigger already covers it, so source changes sync as item
   revisions with no new resource kind. Backups copy the database file and
   include it automatically.
3. **Ordinary edits keep the stored source.** `ItemStore.updateItem` writes
   `source = COALESCE(new, stored)`, so editors that rebuild an `Item` from
   its fields cannot erase provenance by accident. Replacing or removing a
   source is the explicit `setItemSource(_:itemID:)` command. Synchronized
   item records are authoritative and overwrite the column, so a removal on
   one device converges on the others.
4. Validation rejects a source before any write: links must be http or https
   with a host and at most 2,048 bytes, titles at most 1,000 characters,
   excerpts and quotes at most 10,000 characters, quote context at most 256
   characters on each side, pages 1 or greater, and timestamps finite and
   non-negative. An empty source is rejected.
5. `Item` encodes `source` only when present and decodes it with
   `decodeIfPresent`, so payloads written before schema 42 still decode.

## Consequences

- Capture surfaces (Chrome now, media and mobile reading later) attach
  provenance without needing a field for it in every card setup.
- An older client that edits a synchronized item drops the unknown `source`
  key when it re-uploads, and the newer devices then clear the source. Source
  is a shared input, so every platform publishes in the same release, which
  keeps that window short. The risk is accepted rather than adding a new sync
  resource kind.
- Portable deck exports do not yet include sources. Adding them is a separate
  format change.
- `LibraryItemMutating.setItemSource` has a default implementation that
  reports the operation as unsupported, so existing conformers keep
  compiling.
