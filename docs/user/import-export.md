---
title: Import and export
description: Choose JSON, CSV, or portable decks and recover safely from validation and conflict errors.
audience: user
nav_order: 7
parent: User Guide
---

# Import and export

Imported and synced items can share an image asset. Cleanup retains that asset
while any saved item references it. Include both the database and media folder
in a [complete library backup](../troubleshooting/#back-up-and-restore-your-library),
which **Back Up Library…** creates as one verified file.

When importing JSON or CSV into a deck, placement, generated cards, media
references, and item-type attachment are saved together. An attachment or
destination error leaves no partial imported batch. Nested portable decks preserve their hierarchy regardless of internal identifier ordering. A
saved import followed by a refresh warning should be refreshed rather than
imported again.

NeoAnki2 has three native ways to bring in content:

- A bundled deck builder creates a deck from guided input.
- JSON and CSV add rows to an item type already in your library.
- `.neodeck` is a portable, content-only deck file that NeoAnki2 can import and export.

Anki `.apkg` and `.colpkg` packages, shared-deck imports, HTML/CSS cards, and
Anki template markup are not supported.

Automatic repair of synced schedules uses reviews already saved in your library.
It does not import review history from portable deck files.
Imported independent cards use the normal introduction rules: generated siblings
share one new introduction per study day, so the saved card count can exceed
today's eligible-new count. A completed import refreshes local due availability
without waiting for badge, reminder, widget, or iCloud publication. Imported
context metadata preserves grouping by
language and expression across creation batches.

<nav class="local-toc" aria-label="On this page" markdown="1">
**On this page**

- [Build a poem deck](#build-a-poem-deck)
- [Build a prose deck](#build-a-prose-deck)
- [Import and use a vocabulary pack](#import-and-use-a-vocabulary-pack)
- [Import JSON or CSV](#import-json-or-csv)
- [Export a portable deck](#export-a-portable-deck)
- [Import a `.neodeck` file](#import-a-neodeck-file)
- [Choose the right format](#choosing-the-right-format)
</nav>

## Build a poem deck

The deck-builder catalog offers **Poem Deck**, **Prose Deck**, and
[**Vocabulary from Text**](../authoring-items/#build-vocabulary-from-a-passage).
Choose **File → Build Deck…** to open the catalog, then select
**Poem Deck**. Enter the author, title, and poem text, then choose **Add to
Library** after reviewing the generated cards.

Choose an existing root deck for the poem. NeoAnki2 creates the poem as its
child and stores the entered author as an `author:<name>` tag on each generated
item. Each card shows `Title · Author` as a small, always-visible caption above
the poem text. Every nonblank line after the first becomes one Basic card
answer. Its prompt starts with the preceding one or two lines. When that context
repeats, the prompt includes earlier lines until it identifies one place in the
poem. Blank lines within that context preserve stanza spacing.

When the title differs from the opening line, the builder also creates an
opening card: **Recall the first line.** → the opening line, with the same
always-visible title and author caption. Case, punctuation, whitespace, and
Unicode representation differences do not count; accents and actual words do.
For example, a 12-line poem creates 12 cards with a distinct title, or 11 cards
when its title already gives the opening line. Review shows the actual cues,
answers, and whether an opening card is included. Generated cards
retain the poem's line order in Browse and among eligible cards in every Study
session. Due times, suspension, and daily new-card limits still decide which
parts enter the session; reviewing a poem never pulls in future-due lines.
Poem and prose builder cards keep their existing scheduling and are exempt from
the interval variation and related-card spacing used for independent cards.

Editing a generated poem previews opening cards to add, change, or retire.
Adding an opening card preserves existing learned cards and their study history.
If an edit makes the title match the first line, the preview explicitly shows
that the opening card and its progress will be retired. The editor continues to
require the same number of source lines.

The builder validates the complete deck, including its size limits, before
saving anything, then saves it in one step. It writes no temporary files.

Creation saves the new deck and its selected parent together. If the parent was
removed before the save, creation stops without leaving a top-level deck. The
entered text remains available to try again. A refresh warning after a completed
save means the deck exists; refresh the library rather than creating it again.

## Build a prose deck

Choose **File → Build Deck… → Prose Deck** on Mac, or **Create → Prose
Deck** on iPhone or iPad. Choose a root deck, enter a title and optional author,
and paste the passage. Blank lines mark paragraphs. Choose **Review Cards** to
see the cues, answers, paragraph count, and card count before importing. Use
**Adjust boundary** on a card to split an awkward unit or join it with the next
unit in the same paragraph.

The builder makes one card for every prose unit, including the opening words.
Preview labels the first card **Opening unit**. Its cue asks you to begin the
passage; later cues show preceding prose. The opening card is kept even when
the title matches the first unit.
Repeated context is extended or given a position cue so each prompt identifies
one continuation. The generated deck is a child of the selected root deck and
inherits its daily new-card limit. Very large passages must fit the generated
deck size limits; divide a passage into separate decks if validation reports
a size limit.

During study, say or write the next unit before choosing **Show Answer**, then
compare the exact words and order and grade yourself. These short continuation
cards support verbatim practice but do not test an uninterrupted recitation of
the whole passage. For that goal, occasionally recite the passage independently.

## Import and use a vocabulary pack

On Mac, open **Library → Vocabulary Packs…**, choose **Import Pack…**,
and select a local `.neovocab` directory. NeoAnki validates the pack and
copies it into the library's managed Vocabulary Packs directory. You can
move or delete the source after import.

With iCloud sync enabled, imported packs upload automatically. Other devices
receive the catalog and can choose **Download** to install a pack for offline
use. On iOS and iPadOS 26 or later, a pack can keep downloading after you lock
the device. **Remove from Device** keeps uploaded copies and saved cards.
**Delete from iCloud** removes an uploaded version for all your devices. See
[Dictionary packs]({{ '/user/sync-reminders-widgets/' | relative_url }}#dictionary-packs).

### Download a ready-made pack

Choose **Download Packs…** in Vocabulary Packs (**Download Packs** in the
iPhone and iPad toolbar) to list the free packs published in the
[NeoAnki2 vocabulary-packs](https://github.com/neoanki2/vocabulary-packs)
project on GitHub. Each pack shows its languages, number of entries, download
and installed size, version, a **Source** link when the pack names its main
source, and whether it is **Installed**, has an **Update available**, or can be
downloaded. Licenses differ per pack, and some data is non-commercial or for
personal use only: each pack's sources and license terms are listed in the
project's [NOTICE.md](https://github.com/neoanki2/vocabulary-packs/blob/main/NOTICE.md).
Choose **Download** or **Update**; the progress bar can be cancelled. NeoAnki2 checks
the free space first, verifies every downloaded file against the pack list's
checksums, and then validates and installs the pack as it does an imported
one. An update replaces the installed version only after the new one is
complete and validated, and saved cards are kept. A failed or cancelled
download leaves nothing behind; the message says whether you are offline, a
file failed its checksum, or there is not enough free space.

A downloaded pack works offline like any other, and with iCloud sync on it
uploads to your private iCloud like an import. The list is fetched only when
you open Download Packs. On iPhone and iPad, a download continues briefly in
the background, or until it finishes on iOS and iPadOS 26 or later; if the
system stops it, choose **Download** again to start over.

Open **Add Word** and choose **Find Examples** to create a contextual pair.
Choose **Use Custom Item Type…** to select an installed dictionary and a deck,
then set up that pair once using an existing item type and field mappings.
Look up a word, choose any relevant ambiguous content, and add the prepared
item. The sheet stays open for another word. Each dictionary–deck pair keeps
its own setup on this device. See [Quick vocabulary capture](../authoring-items/#add-a-word-quickly).

Import and lookup work offline. Import reads and copies the selected local
package; lookup reads only the installed SQLite index and local media. Only
Download Packs uses the network.

Custom item type capture remembers mappings for each dictionary–deck pair. The ordinary New Item form contains the selected
item type's fields. On iPhone and iPad, open **Settings → Vocabulary Packs**
and choose **Install Pack…** when the list is empty or **Install Pack** in
the toolbar when it has entries. See
[Dictionary lookup](../authoring-items/#fill-fields-from-a-dictionary).

## Import JSON or CSV

Choose a destination deck before choosing the CSV item type. Its picker uses
that deck's types, with common types as the fallback when no types are attached.
An explicit import into a deck attaches the types it uses without changing the
deck's default. An ordinary item move does not add an authoring attachment.

Choose **File → Import…**, select one `.json` or `.csv` file, review the import
sheet, and choose **Import**. Import is unavailable while studying, adding an
item, managing item types, showing another import sheet, or while a deck
transfer is active. It is also disabled while the library is loading or no item
types exist. An item edit sheet does not disable the menu. Deck import/export
waits for item and deck loading but can supply its own item types.
Newly imported JSON and CSV cards show **Not started** maturity until they have
review history; the import itself does not count as a recall. If the destination
deck is caught up and its daily limit is holding new cards back, use
[Study Extra Cards](../studying/#study-extra-new-cards) to introduce a batch,
or [Infinite Study](../studying/#infinite-study) to add them one at a time as
you clear nearly due reviews.
A large import does not change how many new cards the scope home expects
tomorrow beyond the deck's daily allowance.
If import reports
success while a badge or summary is still updating, refresh the library to
inspect the imported items instead of importing the file again.

[![JSON import sheet showing the selected file and duplicate warning]({{ site.baseurl }}/assets/screenshots/import-sheet.png)]({{ site.baseurl }}/assets/screenshots/import-sheet.png)

### JSON

JSON names its item type in the file, so that item type must already exist.
Field keys must exactly match fields in that type. A minimal file is:

```json
{
  "itemType": "Basic",
  "rows": [
    {
      "Front": "What is active recall?",
      "Back": "Trying to retrieve an answer before seeing it.",
      "tags": ["learning", "memory"]
    }
  ]
}
```

JSON supports plain strings and structured values, including cloze data and
media. A relative media value uses a `path`:

```json
{
  "itemType": "Image Notes",
  "rows": [
    {
      "Image": { "path": "cover.png" },
      "Caption": "Cell structure"
    }
  ]
}
```

When NeoAnki2 detects a relative media path, the sheet requires **Choose Media
Folder…**. Choose the folder relative to which every path in the JSON resolves.
For the example above, choose the folder containing `cover.png`. The **Import**
button stays disabled until a valid folder is selected. NeoAnki2 copies
validated media into its managed media store; it does not keep a live link to
the source file.

JSON may also contain base64 media with optional `fileExtension` and `altText`,
but a media folder is simpler for authored files. Media kind, signature, size,
and path confinement are validated before any row is saved.

Supply a `hint` for each new or edited Cloze blank when importing items. The
hint gives the learner a cue, as in the example below. Structured values use
these complete shapes:

```json
{
  "Cloze": {
    "text": "Paris is in France.",
    "blanks": [{ "group": 1, "start": 12, "length": 6, "hint": "country" }]
  },
  "Image": {
    "base64": "<base64 bytes>",
    "fileExtension": "png",
    "altText": "Map highlighting France"
  }
}
```

The importer currently accepts Image/GIF media without `altText`, unlike the
item editor. Treat that as an accessibility limitation: include a meaningful
description in authored/imported content whenever the image carries
information.

### CSV

CSV requires a header row and at least one data row. Choose the destination
**Item Type** in the import sheet. Header names must be unique and must match
fields in that item type:

```csv
Front,Back,tags
What is retrieval practice?,Practice recalling information,"learning,memory"
```

The special lowercase `tags` column is split on commas. Quote a field to include
commas or line breaks, and represent a quote inside a quoted field as `""`.
Every row must have the same number of columns as the header.

CSV imports text values only. It does not represent structured cloze spans or
media objects. Use JSON for structured rows or build a `.neodeck` for a complete deck.

### Limits, validation, and duplicates

JSON and CSV files are limited to 5 MB, 10,000 rows, 256 fields per row, and
32,768 UTF-8 bytes per field value, on Mac, iPhone, and iPad alike. A larger
file is refused when you choose it. For a CSV file, choose its item type before
**Import** becomes available. Files must be regular files; CSV must be
UTF-8. Unknown fields, missing required values, missing item types, malformed
rows, invalid media, and empty payloads stop the import.

The operation is all-or-nothing: a failed import leaves the existing library
unchanged. When rows are invalid, NeoAnki2 checks the whole file in one pass and
lists every problem row with its row number, field, and reason, for example
"Row 3 · Notes: “Notes” is not a field of Basic." Fix the listed rows and import
the same file again. JSON rows are numbered from 1 in the order of `rows`; CSV
counts the header as row 1. The problems appear in the import sheet on Mac and
in the import review on iPhone and iPad, which stays open; on iPhone and iPad
**Import** stays unavailable until you choose a corrected file.
Up to 200 problems are listed with a count of the rest.

By default every successful row is added as a new item, so importing the same
file twice creates duplicates and new due cards. Turn on **Skip items that
already exist** in the import sheet on Mac, or in the import review on iPhone
and iPad, to leave out rows whose content matches an existing item of the same
item type. Matching compares every field after ignoring case, accents, and
spacing; media compares by file content. The import still commits all
remaining rows in one transaction, and the sheet stays open to list each
skipped row by number with the reason **Already in your library**. Rows that
repeat each other within one file are all imported.
JSON and CSV rows are placed in **Unassigned** unless you choose a deck.
They do not create decks or change the saved order and hierarchy of existing
decks.
Import itself is not a scheduling answer and does not become optimizer training
data. Imported cards begin contributing only after you review them. A later
answer with positive elapsed time is an independent supervised target, even on
the same day; an exact-repeat answer remains context only. Once its content
cohort is eligible, 100 new usable targets or the 30-day maintenance interval
can continue the bounded automatic tuning process. Because JSON and CSV imports
create new cards, those cards begin with no repeated-lapse warning or
acknowledgement.
To organize an import afterward, search for its items in browse mode (for
example with `tag:` or `type:` filters), select them, and move, tag, suspend, or
delete them together; see
[Organize items in bulk](../library-and-decks/#organize-items-in-bulk) and
[Search syntax](../library-and-decks/#search-syntax). Skipping only prevents new
duplicates; there is no action that merges duplicates already in the library.

## Export a portable deck

> **Format terminology:** the app displays a persisted Template as a **Card
> setup**. Portable decks continue to use `template` because their schema is
> unchanged.

Select a real deck in the sidebar, then choose **File → Export Deck…**. Choose
a destination; NeoAnki2 adds the `.neodeck` extension when needed. Export is
disabled for **All Decks** and **Unassigned**, and while another modal workflow
or transfer is active.

On Mac, you can save a new file or replace an existing `.neodeck` file. Canceling
the Save panel leaves your files unchanged. NeoAnki2 prepares the complete deck
before replacing an existing export.

The file contains the selected deck and its subdecks, items, tags, required item
types and templates, and referenced media. The selected deck becomes the root
of the exported tree. Unrelated library items are not loaded into the export snapshot.

`.neodeck` files are **content-only**. They exclude:

- review history, due dates, or scheduler parameters;
- card or memory state, suspension state, or study statistics; or
- deletion history.

Portable decks do not include item sources yet. JSON and CSV imports create
items without a source.

On import, NeoAnki2 generates fresh cards in never-reviewed state. A
`.neodeck` is therefore suitable for sharing or moving content, but not for
backing up learner progress. Back up the complete library folder for that.

Because imported cards carry no history, importing a deck contributes nothing to
scheduler fitting until you have actually reviewed those cards. See
[Scheduling](../scheduling/#when-a-fit-is-attempted).

## Import a `.neodeck` file

Choose **File → Import Deck…** and select the file. On Mac, you can also
double-click the file in Finder and confirm the import in NeoAnki2.

Portable format 8 preserves deck-scoped type attachments, defaults, and explicit
empty inheritance overrides. Exporting a subtree materializes the root's inherited
choices. Supported older formats remain readable; imported definitions stay
scoped to their decks rather than expanding Available Everywhere.

Portable decks preserve Study Exercise fields and their answers. Importing a
deck with these fields requires a NeoAnki2 version that supports Study Exercises.

Version 10 preserves furigana and language tags on rich text, including in
shared rows and item rows. Decks without these features continue to export
as version 9. Importing version 10 requires a NeoAnki2 build with furigana support.

Version 11 carries HEIC and TIFF images, AAC and CAF audio, and M4V video.
A deck with attachments in any of these formats exports as version 11 and
needs a NeoAnki2 build that reads version 11 to import. Other decks keep their
older version.

Version 12 carries lesson documents, readings shown on request, links between
items, and field captions on cards. A deck that uses any of them exports as
version 12 and needs a NeoAnki2 build that reads version 12. When you import
it, a link to another item in the same file points to that item's new copy. A
link to an item outside the file keeps its text but stops being a link.

Version 13 carries a Card setup's [practice progression](../item-types-and-templates/#unlock-stages-with-progression)
and its **New cards from one item** allowance. A deck that uses either exports
as version 13 and needs a NeoAnki2 build that reads version 13. Importing it
regenerates fresh cards, so every track starts again at its first stage.
A portable deck carries a course's lesson items but not the
[course](../courses/) itself or your reading progress; a
[library backup](../troubleshooting/#back-up-and-restore-your-library)
includes both.

Imported cards start as new, so the destination deck's home counts them as new
cards rather than due reviews. Daily new-card limits are local and are not
part of the file; set one in Deck Settings.

Template display preferences, including the opt-in **Fit study area** setting,
are preserved with each item type. Older portable files that omit this setting retain the default.

NeoAnki2 validates the entire portable database—including its format version,
schema, limits, item-type digests, and media—before changing the library.
Each item-type digest is checked the way the version that wrote the file
computed it, so files exported by earlier versions import, while a file whose
item types were edited after export is rejected. Imported decks, items, and cards receive fresh local identifiers. Media and
exactly matching item-type schemas are reused when safe. A portable deck can
add compatible Vocabulary Set fields and setups for Japanese Academy or
Context Examples while preserving existing local cards. Re-importing a
portable deck creates another copy of its content.

Version-3 packages preserve the ordered item types offered by each deck.
Newly introduced schemas stay under **From Decks** beneath their owning deck;
use **Unlock for Editing…** to adopt one without changing its identity, or
duplicate it for an independent editable copy. An exact match that is already
a normal Item Type remains normal. Older version-1 and
version-2 packages keep their previous behavior and add their types to the
normal Item Types list.

If an incoming item type has the same origin as a local type but a different
schema, no content is imported until you choose:

- **Use Matching Local Type** — reuse a local type only if its complete
  canonical schema exactly matches the incoming schema.
- **Import as New Type** — keep both revisions by creating a distinct local
  item type.
- **Cancel** — make no changes.

[![Item type conflict choices during portable deck import]({{ site.baseurl }}/assets/screenshots/portable-conflict.png)]({{ site.baseurl }}/assets/screenshots/portable-conflict.png)

Portable imports are atomic. An unsupported version, malformed package,
conflict left unresolved, media error, size limit, disk error, or cancellation
does not leave a partial deck behind.

## Choosing the right format

- Use **CSV** for simple text rows targeting one existing item type.
- Use **JSON** for rows targeting one existing item type, especially structured
  cloze or media fields.
- Use **`.neodeck`** to exchange a complete native deck with its schemas and
  media, understanding that learner progress is excluded.

## Image occlusion transfers

Portable format 6 introduced support for occlusion images, rectangular masks,
groups, masking mode, and the next-group allocator.

Structured JSON import represents an occlusion cell as:

```json
{
  "imageOcclusion": {
    "path": "diagram.png",
    "altText": "Diagram with labels to recall",
    "mode": "hideAllRevealOne",
    "masks": [{
      "id": "00000000-0000-4000-8000-000000000001",
      "group": 1,
      "rect": {"x": 0.1, "y": 0.2, "width": 0.3, "height": 0.1},
      "answerText": "Optional revealed answer"
    }],
    "nextGroup": 2
  }
}
```

The path follows the existing JSON media path rules. Coordinates are fractions
of the oriented image. `nextGroup` must exceed every mask group. CSV cannot
represent image occlusion.
