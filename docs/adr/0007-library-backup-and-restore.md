---
title: "ADR 0007: Whole-library backup, restore, and iCloud sync"
description: One verified archive format for the whole library, an in-place restore through the single SQLite writer, and a fresh first merge when a restored library rejoins iCloud.
audience: developer
---

# ADR 0007: Whole-library backup, restore, and iCloud sync

- Status: Accepted
- Date: 2026-12-09

## Context

Milestone 0 of the roadmap requires that a learner can recover the whole
library on Mac and iPhone/iPad without Finder, Terminal, or iCloud. Copying the
database by hand is unsafe while the app runs, misses media, and cannot be
verified. A restore must also never corrupt a running library: the library has
one SQLite writer per process (`SQLiteDatabase` behind `ItemStore`), and iCloud
sync (ADR 0002) keeps local journal cursors and server baselines that describe
the library they were built against.

## Decision

### Archive

A backup is a single `.neobackup` file (UTI `com.neoanki2.library-backup`). It is
itself a SQLite file with application ID `NABK` and format version 1, holding:

- a JSON manifest: creation time, library ID, schema version, SHA-256 and size of
  the database snapshot, deck/item-type/item/card/review/media counts, the
  archived media entries, and media cataloged but not on this device;
- the manifest's own SHA-256;
- entries for `library.sqlite` and `media/<hash>.<ext>`, each stored in 4 MiB
  chunks with a per-entry size, SHA-256, and chunk count.

The database entry is a consistent snapshot taken with the SQLite online backup
API on the live connection, so backing up never pauses study or editing.
Media files are content-addressed; a file whose bytes no longer match its hash is
recorded as missing instead of archived. A new archive is verified end to end
before it replaces the chosen destination.

Verification rejects an archive unless the header, manifest checksum, format and
schema versions, entry set, every chunk sequence/size/checksum, the extracted
database's `PRAGMA integrity_check`, and the manifest's library ID and counts all
agree. Damaged, partial, foreign, tampered, and newer-schema archives are rejected
before anything in the library changes. Vocabulary packs are not included; they
are reinstallable downloads.

### Restore

`ItemStore.restoreLibraryBackup` runs in this order:

1. Verify and extract the archive into a staging folder in the library folder;
   migrate the staged copy to the current schema. Nothing live has changed yet.
2. Suspend automatic maintenance and take the external mutation slot, so no
   other write runs through this process's single writer.
3. Write a full, verified safety backup of the current library to
   `Restore Safety Copies/Before restore <date>.neobackup` beside the library.
4. Install archived media files (additive; an existing file with matching bytes
   is kept).
5. Refuse with "library changed" if the change cursor moved after the safety copy.
6. Replace the database contents in place with the SQLite backup API from the
   staged copy into the open connection. No file is swapped under an open handle,
   and another process holding the database (the local API helper) sees SQLite
   locking, not a vanished file. Caches are reset, the library is bootstrapped,
   and change observers are notified so both shells reload.
7. Move device sync state into the safety folder (below).

A failure before step 6 leaves the library untouched. Step 6 is a single SQLite
backup transaction.

### iCloud sync interaction

- Restore is refused while iCloud sync is on, and while a study session is
  active. The confirmation states the backup date, both libraries' totals, and
  that later changes on this device will be removed.
- After restore, the platform's sync metadata (Mac: `Cloud Sync`,
  `Learning Time Sync`, `Statistics Sync`, `Known Words Sync`, and
  `pre-cloud-merge.sqlite`; iOS: `sync` and `pre-cloud-merge.sqlite`) is moved to
  `Restore Safety Copies/Sync state before restore <date>`. The restored library
  is an ordinary local library.
- When the learner turns sync back on, the device performs the normal first
  merge as if it were a new device: it backs up the local library, unions local
  and iCloud records, and uploads the result. Nothing in iCloud is deleted by a
  restore. Where both sides changed the same record, the existing conflict rules
  of ADR 0002 apply and the local version is preserved as a conflict copy.
- Consequently a restore cannot roll back other devices or iCloud. To return
  every device to a backup, a learner restores on one device, and other devices
  receive the union through sync. This is stated in the user guide.

Resuming the previous sync cursors instead was rejected: they describe a library
that no longer exists, so incremental upload would miss restored records and
download would replay changes over them. Deleting the iCloud zone automatically
was rejected because it would destroy other devices' unsynchronized work.

## Consequences

- Both apps share the archive, verification, and restore code in `NeoAnkiCore`,
  the `LibraryBackupManaging` capability in `NeoAnkiApplication`, the workflow in
  `LibraryBackupFeatureModel`, and controls in `NeoAnkiSharedUI`. Platform code
  supplies only file choosers and the sync-state locations.
- The archive and safety copies are device-local files and are not synchronized.
- No API endpoint is added; backup and restore remain in-app actions.
- Restore drills in `NeoAnkiCoreTests/LibraryBackupTests` round-trip items,
  reviews, due counts, media checksums, and item types, and prove damaged
  archives are rejected without touching the library.
