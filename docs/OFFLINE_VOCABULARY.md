---
title: Offline vocabulary packs
description: Normalize local lexical datasets, compile .neovocab packs, validate them, and search without network access.
audience: developer
parent: Developer Guide
---

# Offline vocabulary packs

NeoAnki vocabulary lookup is local-only. The user imports a `.neovocab`
directory once; the application validates and copies it into library-managed
storage, then queries its read-only SQLite index. It has no vocabulary download
client. Source acquisition is an explicit deck-author or developer operation
performed before import.

Authorized local automation clients use the same managed library through the
[Vocabulary API]({{ '/VOCABULARY_API/' | relative_url }}). The HTTP surface preserves the offline
boundary: clients upload declared bytes into private staging and cannot submit
a filesystem path or remote URL.

## Pipeline

```text
downloaded source file -> source-specific normalizer -> LexicalEntry JSONL
                       -> neoanki-vocab compile      -> .neovocab directory
                       -> NeoAnki pack import        -> managed offline pack
                       -> deck-scoped local lookup  -> items in an existing deck
```

The normalized model remains language-neutral: lexical entries contain a BCP-47
language, canonical and inflected forms, open grammatical traits, pronunciation
representations and schemes, senses, definitions, examples, scalar target ranges,
and structured provenance. Pronunciations may declare the form and sense IDs to
which they apply, preventing conflicting heteronym cards.

An example may carry `translations`: the sentence in other languages, each a
localized text such as `{"value": "Wild beasts live in the forest.", "language": "en"}`.
Translations are display text only. They are never indexed for lookup, each must
be non-empty, and an example may have at most 32. The key is omitted when an
example has none, so packs compiled before it existed read unchanged.

```json
{"text": {"value": "野獣は森に住んでいる。", "language": "ja"},
 "target": {"exactText": "森"},
 "translations": [{"value": "Wild beasts live in the forest.", "language": "en"}]}
```

## Target and host languages

A pack has two languages: the **target language** it teaches and the **host
language** its meanings are written in. They may be the same, as in a Ukrainian
dictionary with Ukrainian definitions (`uk → uk`), or differ, as in JMdict
(`ja → en`). The manifest records them as `targetLanguage`, which must be one of
`languages`, and `hostLanguage`.

Packs compiled before these keys existed still open.
Their target language is the first of `languages`, and their host language is
unknown; NeoAnki2 does not infer one from their definitions. The app lists packs
as "Target → Host" ("Japanese → English", "Ukrainian → Ukrainian"), or the target
language alone for older packs. Where it chooses a pack for a learner, it prefers
one whose target and host languages match a Known Words language pair (learning
language and meaning language), then one that teaches the learning language.

## `neoanki-vocab` CLI

Build the executable with SwiftPM or invoke it through `swift run`:

```sh
swift run neoanki-vocab --help
```

Compile normalized JSONL:

```sh
swift run neoanki-vocab compile \
  --input .local/vocab-packs/entries.jsonl \
  --output .local/vocab-packs/Example.neovocab \
  --id example.lexicon \
  --title "Example Lexicon" \
  --language en \
  --host-language en \
  --capability lexicon \
  --capability pronunciation \
  --source-id example-source \
  --source-name "Example Source" \
  --license "Review source terms"
```

Validate and search:

```sh
swift run neoanki-vocab validate \
  --pack .local/vocab-packs/Example.neovocab

swift run neoanki-vocab search \
  --pack .local/vocab-packs/Example.neovocab \
  --query example \
  --language en \
  --exact
```

`--host-language` is required. `--target-language` defaults to the only
`--language`; a pack with several languages must name it, and it must be one of
them. `validate` prints both languages and the pack format.

`compile` writes [format 2](#format-2). `--format-version 1` writes the larger
format 1 instead, which versions of NeoAnki2 before format 2 can open and whose
entry JSON plain SQLite can read (the Ukrainian inflection enrichment reads its
base pack that way). `validate` decodes every entry of a format 2 pack.

`compile`, `validate`, and `search` reject URL-shaped input paths. None performs
network access. Compilation refuses to overwrite an existing pack.

## Install a local pack from the terminal

```sh
swift run neoanki-vocab install --pack /path/to/Pack.neovocab \
  --root "$HOME/Library/Application Support/neoanki2/Vocabulary Packs"
```

The command validates and copies the pack into the local Mac library. A pack
with the same identifier must be managed through the existing Vocabulary Packs
tools before importing a replacement.

## Kaikki/Wiktextract adapter

`Tools/VocabularySources/normalize_kaikki.py` reads a local Kaikki JSONL or
JSONL.GZ file and writes normalized `LexicalEntry` JSONL. The adapter understands
Kaikki's schema but contains no branches for a particular natural language.

```sh
python3 Tools/VocabularySources/normalize_kaikki.py \
  --input /path/to/kaikki-language.jsonl.gz \
  --output .local/vocab-packs/kaikki-language.jsonl \
  --language uk \
  --definition-language en \
  --tatoeba /path/to/local-language-sentences.tsv.bz2 \
  --tatoeba-language ukr \
  --tatoeba-max-examples 3 \
  --strip-combining-codepoint U+0301
```

It preserves:

- canonical, inflected, and romanized forms plus grammatical tags;
- IPA as the generic `ipa` pronunciation scheme;
- an annotated canonical spelling distinct from the lookup lemma as the generic
  `orthographic-respelling` scheme;
- senses and individual gloss definitions;
- examples, with an explicit Unicode-scalar target only when exactly one valid
  `bold_text_offsets` range exists; and
- Kaikki/Wiktextract/Wiktionary source identity, attribution, license text, record
  identity, and source page URL.

The optional Tatoeba input is also strictly local. The adapter builds a bounded
in-memory index by generic Unicode letter/number word tokens, deduplicates exact
sentence content, and adds at most `--tatoeba-max-examples` corpus examples to an
entry. Each example retains the sentence's exact surface token, Unicode-scalar
range, Tatoeba sentence ID, attribution, license, and metadata URL. Repeat
`--strip-combining-codepoint` to remove specified marks from lookup keys only;
the original sentence and cloze target are never rewritten. Language selection
is explicit through `--tatoeba-language`; there is no language-specific adapter
branch. Romanizations intentionally have no BCP-47 language tag, and placeholder
forms such as `-` are discarded.

Remote audio URLs are intentionally not copied into normalized entries. Audio must
already be a local pack asset in a NeoAnki-supported format.

## Package layout

```text
Example.neovocab/
  manifest.json
  lexicon.sqlite
  media/                 # optional, referenced local audio only
```

The manifest records format version, languages, target and host languages,
capabilities, provenance, entry count, database filename, and SHA-256. Pack opening checks the manifest, digest,
SQLite application/schema identifiers, integrity, entry count, local containment,
and configured limits before lookup.

The manifest's `formatVersion` names the database layout, which the database
records again as `PRAGMA user_version`; the two must agree, and the SQLite schema
must be exactly that layout's. NeoAnki2 reads formats 1 and 2 and compiles format 2.
A later format opens with "This dictionary needs a newer version of NeoAnki2";
versions before format 2 reject a format 2 pack as an unsupported version.

### Format 1

```sql
CREATE TABLE entries(id TEXT PRIMARY KEY NOT NULL, language TEXT NOT NULL,
  canonical TEXT NOT NULL, search_key TEXT NOT NULL, frequency REAL,
  payload BLOB NOT NULL) WITHOUT ROWID;
CREATE TABLE entry_forms(entry_id TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
  ordinal INTEGER NOT NULL, language TEXT, value TEXT NOT NULL,
  search_key TEXT NOT NULL, PRIMARY KEY(entry_id, ordinal)) WITHOUT ROWID;
CREATE INDEX entries_search_key_idx ON entries(search_key, language, canonical);
CREATE INDEX entry_forms_search_key_idx ON entry_forms(search_key, language, entry_id);
```

`payload` is the entry's JSON. `entry_forms` lists the canonical form (ordinal 0)
and every form with its text and language.

### Format 2

Format 2 holds the same entries and answers every lookup as format 1 does, in
about a sixteenth of the space: the Japanese–English dictionary's 1,121 MB database
is 68 MB.

```sql
CREATE TABLE entries(entry INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE,
  language TEXT NOT NULL, canonical TEXT NOT NULL, frequency REAL,
  payload BLOB NOT NULL);
CREATE TABLE lookup(search_key TEXT NOT NULL, entry INTEGER NOT NULL,
  language TEXT NOT NULL, headword INTEGER NOT NULL,
  PRIMARY KEY(search_key, entry, language)) WITHOUT ROWID;
CREATE TABLE strings(id INTEGER PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE sources(id INTEGER PRIMARY KEY, fields TEXT NOT NULL, url_prefix TEXT);
CREATE TABLE codec(dictionary BLOB NOT NULL);
```

- `entries.entry` numbers entries from 1 in JSONL order. Lookups order matches by
  `canonical` (SQLite `NOCASE`) and then `id`, as in format 1.
- `lookup` has one row for each distinct search key of an entry's canonical form
  and forms. `language` is empty when the form has no language or the entry's own,
  and otherwise the form's. `headword` is 1 when the key is the canonical form's.
  A form's text stays in the payload.
- `strings` holds the interned strings, numbered from 0 with no gaps: at most
  65,536 of them, each at most 96 bytes. The compiler interns object keys of at most
  96 bytes and then each string of at most 96 bytes that at least 8 entries use,
  most used first. Anything it leaves out is written inline.
- `sources` holds provenance shared by at least 8 entries, at most 4,096 rows
  numbered from 0. `fields` is a JSON object of strings with a `sourceID`: every
  member except `recordID` and `sourceURL`, at most 2,048 bytes. `url_prefix` is
  the URL prefix that all of the source's objects share, at most 1,024 bytes, or
  null when they have no `sourceURL`.
- Together, the JSON-escaped strings, source members, and URL prefixes take at
  most 8,000,000 bytes, which bounds the tables an opened pack holds even when its
  text escapes to six bytes a character. The compiler stays within every one of
  these limits, and a pack that exceeds any of them is rejected.
- `codec` has exactly one row: the preset DEFLATE dictionary, at most 32 KB, made
  from the most repeated 16-byte runs of about 2,000 sample payloads.

#### Format 2 entry payloads

`payload` is a varint (unsigned LEB128) byte count of the entry's binary tree,
followed by the tree compressed as raw DEFLATE (RFC 1951) with the `codec`
dictionary preset. The tree is the entry's JSON transcoded without loss; each value
starts with a tag byte:

| Tag | Value | Followed by |
| --- | --- | --- |
| 0 | `null` | — |
| 1, 2 | `false`, `true` | — |
| 3 | integer of at most 18 digits | zigzag varint |
| 4 | other number | varint length, the number's JSON text |
| 5 | string | varint length, UTF-8 |
| 6 | interned string | varint `strings.id` |
| 7 | array | varint count, then each value |
| 8 | object | varint count, then each member: varint key (`strings.id + 1`, or 0 followed by varint length and UTF-8), then the value |
| 9 | provenance object | varint `sources.id`; the `recordID` as tag 5 or 6, or tag 0 when absent; when the source has a `url_prefix`, varint length and the UTF-8 rest of the `sourceURL` |

Reading inflates the tree to its recorded size and rebuilds the JSON the format 1
payload held, with keys possibly reordered, then decodes it as format 1 does. Keys
a later version adds therefore survive in payloads and are ignored by models that
do not know them. A payload is rejected when it inflates to anything other than
its recorded size, when its recorded size or rebuilt JSON exceeds the entry byte
limit (8 MB by default), or when it refers to a string or source that does not
exist, nests deeper than 64 levels, or holds invalid UTF-8 or trailing bytes.
Lookups check the payloads they read. Installation, iCloud downloads, and
`validate` decode every payload and check that every `lookup` row has its entry.

## Application workflow

On Mac, open **Library → Vocabulary Packs…** and choose **Import Pack…**.
On iPhone and iPad, open **Settings → Vocabulary Packs** and choose
**Install Pack…**. NeoAnki copies the validated `.neovocab` package into
its managed library directory.

Use **Add Word → Create Cards → Find Examples** to look up a meaning and
example sentence. The meaning-recall and Cloze cards use the selected
example and retain its source. From **Add Word → Use Custom Item Type…**,
choose a dictionary, deck, and field mappings. A unique exact match fills
editable fields, including definitions, word forms, and textual pronunciation.
The custom capture stays open after each save for repeated lookup.

## Device sync

Enabling the existing iCloud opt-in automatically uploads installed dictionaries
and synchronizes their catalog on Mac and iOS. Pack bytes download on demand
from Vocabulary Packs. Local removal keeps the cloud copy and authored cards;
different versions of the same pack require an explicit replacement download.

The shared sync model caches an account-scoped catalog and coordinates bounded,
resumable transfers. Canonical manifest hashes identify immutable versions. The
canonical manifest is the uploaded `manifest.json` with sorted keys, capabilities,
and media, and without null values. It keeps keys the uploading version does not
know. When it has such keys, the catalog entry carries those exact bytes, and an
app verifies the entry's identity against them, so a manifest key added by a later
version does not stop it from listing or downloading the pack. An entry whose
manifest has only known keys omits the bytes, which are then the re-encoding of the
manifest, so its size stays within the 900,000-byte catalog entry limit for long
media lists. Entries published before the bytes were included are read the same
way. A local pack too large to publish still finds its catalog entry, so a version
downloaded or uploaded elsewhere shows as downloaded. A catalog entry an
app cannot read or verify is left out of its list, which notes that the
dictionary needs a newer NeoAnki2. The rest of the catalog stays usable, and the
app does not upload its own copy of that version again.

Versions before this hardening rebuild the identity from the manifest keys they
know. They cannot read a catalog entry whose manifest has keys they do not know,
such as `targetLanguage` and `hostLanguage`, and their whole catalog fails to load
until they are updated.
Transfers use 8 MiB chunks, verify file hashes, and publish catalog metadata only
after a complete upload. Downloads install through the ordinary validated pack
store; the previous version is preserved until replacement validation succeeds.

### Deleting a version from iCloud

Deleting an uploaded version removes it for every device. When this device holds
that same version, its offline copy is removed first. The transport then deletes
the version's chunks, saves a deletion tombstone (a `LibraryResource` record named
`deleted-` followed by the version's identity, kind `vocabularyPackDeletion`), and
finally deletes the catalog entry. A deletion that fails leaves the entry listed so
it can be retried. A version cannot be deleted while it is transferring, and
cannot be downloaded while it is being deleted.

Other devices keep their offline copies but list them as deleted from iCloud, and
never upload a tombstoned version automatically. An automatic upload checks for the
tombstone before it publishes and again after, and withdraws its entry when a
deletion arrived meanwhile. Only importing the pack again on a device shares it
again. The import marks the version in `.explicit-uploads.json` in the library
folder, so the mark survives relaunch and imports from word capture. The upload
then confirms that every chunk exists, sends any that a concurrent deletion
removed, clears the tombstone, and publishes the entry. A finished upload clears
the mark. A catalog fetch that began before a deletion on this device finished
does not list the deleted version again.

App versions that predate tombstones, including pre-release builds, ignore them. One
that still holds an offline copy of a deleted version may upload it again until it
is updated.

### CloudKit storage

CloudKit uses a separate NeoAnkiVocabulary private zone and the existing
LibraryResource record type and fields. Catalog fetches request metadata fields
without assets; chunk assets are fetched only for an explicit download. Sync
requires no database, HTTP API, or CloudKit field migration. A format 2 pack
syncs like any other. Released versions before format 2 also predate the hardening
above, so a catalog that contains a format 2 pack fails to load in them until they
are updated. Real account availability, quota, and network failures are reported
in the pack list without preventing offline lookup or study.

## Verification

```sh
swift test --filter NeoAnkiVocabularyCLITests
python3 -m unittest discover -s Tools/VocabularySources/tests -v
```

Large generated packs and normalized JSONL belong under `.local/`, which is ignored
by Git. They are acceptance artifacts, not repository fixtures.
