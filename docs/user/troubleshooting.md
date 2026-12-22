---
title: Troubleshooting
description: Match NeoAnki2 app symptoms to safe recovery steps without risking the local library.
audience: user
nav_order: 10
parent: User Guide
---

# Troubleshooting

## A save or import is present but a warning remains

A message beginning **Saved** means the library write completed. Refresh to
retry the failed display or device update; repeating the import can create
another deliberate batch. If the save status could not be confirmed, refresh and
inspect the library before repeating the operation.

If a deck is visible on the Mac and still missing on your iPhone, check
**iCloud Sync** status on both devices before importing it again.

A maturity-unavailable message means review evidence could not be read. Your
stored content is preserved, and browsing and study remain available. Keep a
backup before attempting any repair. A rejected selection move means at least
one selected item disappeared or changed its deck; refresh and select the items
again.

## A generated deck's selected parent disappeared

Choose an existing root deck and try again. Failed poem/prose placement does not
leave an unexpected top-level deck, and the entered text remains in the builder.
If the message instead says the save status could not be confirmed, keep the
form open and refresh or inspect the library before starting another creation.

## Statistics show missing or older data

Check the scope, period, session, and advanced filters. Statistics retains the
last successful report when a refresh fails; choose **Retry** after resolving the
reported issue. Coverage notes identify unavailable legacy classifications,
ambiguous old reverts, and measurements that started with updated apps. An
estimated probability is different from an observed review count.

## Learning time is missing or still saving

Learning time starts with new study sessions and excludes browsing, editing,
background time, and idle time beyond two minutes. Check the selected reporting
period and study-day rollover first. A library report labels remote time as
waiting for synced content until its item or deletion record arrives.

**Saving learning time…** means a checkpoint is still being written. If a save
fails, its message remains on completion and totals screens. Keep the app open
for automatic retry, or choose **Retry Saving**. See
[Learning time](../learning-time/) for counting and cross-device rules.

NeoAnki2 reports recoverable problems in an error banner or alert. With
VoiceOver, the message is announced and focused. Read the complete message
before retrying; it normally identifies the missing file, invalid field, data
requirement, or unavailable action.

## Find your symptom

- **Add Word asks to repair its setup or cannot find its dictionary:** select
  **Card Setup** to repair changed fields, or choose/import an installed
  dictionary. The word you typed stays in the capture sheet. A failed save
  retains your draft so you can correct the issue and retry.
- **The app icon has no due-count badge:** confirm **All Decks** has cards due
  now, then let the library refresh. In system notification settings, allow
  **Badge application icon** on Mac or **Badges** on iPhone/iPad, then return
  to NeoAnki2. A caught-up library clears the badge, and a
  library that cannot open cannot provide a current count. See
  [App icon due count](../sync-reminders-widgets/#app-icon-due-count).
- **A Terminal command, build, signing step, or launch failed:** use [Build,
  launch, and support](../support/).
- **The app says Could Not Start:** see [Startup problems](#startup-problems).
- **iCloud, a reminder, or the widget is not current:** use [iCloud, reminders,
  and widgets](../sync-reminders-widgets/#troubleshoot-icloud).
- **Sync Issues lists a problem:** each issue says what happened and what to do
  next; see [Sync status and issues](../sync-reminders-widgets/#sync-status-and-issues).
  Copy its **Technical Details** when you contact support.
- **A large import or schedule update is still syncing hours later, or reviews
  are slow to reach another device:** update both devices, open NeoAnki2 on
  each, and leave it open for a few minutes. Cards you have studied are sent
  first; the rest of the queue continues afterward. If due counts still differ
  after that, choose **Copy Sync Details** on each device and include both in a
  support request. The details contain counts and
  times only; see [Troubleshoot iCloud](../sync-reminders-widgets/#troubleshoot-icloud).
- **A card says its image, audio, or video is downloading or missing:** see
  [Missing attachments](../sync-reminders-widgets/#missing-attachments).
- **The app looks empty, loading, or caught up:** see [Empty and loading
  states](#empty-and-loading-states).
- **Import or export failed:** see [Import and export errors](#import-and-export-errors).
- **A Prose Deck cannot be imported or an edit cannot be saved:** check the
  passage size and reload the editor if another change was saved meanwhile;
  see [Build a prose deck](../import-export/#build-a-prose-deck).
- **An item, cloze, or media file cannot be saved:** see [Item and media
  errors](#item-and-media-errors).
- **Recording is unavailable:** see [Microphone and recording](#microphone-and-recording).
- **Study shows a message, or you are looking for an optimization command:** see
  [Study and scheduling messages](#study-and-scheduling-messages).
- **You need to report a reproducible bug:** follow [safe issue-report and
  redaction guidance](../support/#report-an-issue-safely).

## Where the library is stored

The normal library is local to your macOS user account:

```text
~/Library/Application Support/neoanki2/
  neoanki2.sqlite
  media/
  Vocabulary Packs/
```

The SQLite file contains decks, item types, items, generated cards, review
history, and scheduling state. Imported media is copied into the adjacent
managed `media` directory with content-addressed filenames.
Validated offline dictionaries are immutable `.neovocab` directories under
`Vocabulary Packs`; both the app and the local API read that same managed
location. Do not rename, edit, or partially copy an installed pack while
NeoAnki2 is running.

Back up this library from inside the app instead of copying these files; see
[Back up and restore your library](#back-up-and-restore-your-library).

Do not edit the database, rename managed media, replace individual files while
the app is running, or open a `.neodeck` as the library database. A `.neodeck`
omits learner progress and is not a complete backup.

## Back up and restore your library

A library backup is one `.neobackup` file containing every deck, item type,
item, card, review, schedule, and media file. NeoAnki2 checks every part of the
file before saying it was saved. Study and editing keep working while a backup
is written. The database inside a backup is always a single self-contained
file. Earlier versions could fail with "The embedded library could not be
read" when backing up a library that had opened Statistics; back up again with
this version.

- **Mac:** choose **File → Back Up Library…**, **File → Verify Backup…**, or
  **File → Restore from Backup…**.
- **iPhone and iPad:** open **Settings → Import or Export** and use the
  **Library Backup** section.

**Back Up Library…** asks where to save the file. Keep backups somewhere other
than this device, such as an external drive or a cloud folder. Offline
dictionaries are not included; reinstall them from **Vocabulary Packs**.

If a media file is missing on this device (for example, an image that has not
downloaded from iCloud yet), the backup still succeeds and
**Verify Backup…** lists how many files are not included. Open those items once
with sync on, or back up from the device that has them.

**Verify Backup…** checks a saved file without changing your library. It
reports when the backup was made and what it contains, or that it is damaged,
incomplete, from a newer NeoAnki2 version, or not a NeoAnki2 backup.

**Restore from Backup…** replaces this device's whole library:

1. Turn off iCloud sync on this device (Mac: **NeoAnki2 → Settings → iCloud**,
   **Sync this Mac**; iPhone and iPad: **Settings**, **Sync this device**), and
   end any study session.
2. Choose the backup. NeoAnki2 verifies it, then shows its date and totals
   next to your current library's totals.
3. Choose **Replace Library**. Items, reviews, and media added or changed after
   the backup was made are removed from this device.

Before anything changes, NeoAnki2 saves a verified safety copy of the current
library as `Before restore <date and time>.neobackup` in the
`Restore Safety Copies` folder next to the library. To undo a restore, restore
that file. A damaged or unreadable backup is rejected before your library is
touched.

**Turning iCloud sync back on after a restore** merges the restored library with
iCloud as if this were a new device. Nothing in iCloud is deleted, so records
that exist only in iCloud or on your other devices come back. Where both sides
changed the same item, the iCloud version is kept and this device's version is
preserved in **Sync Issues**. To return every device to the backup, restore on
one device before re-enabling sync, and expect the union of both libraries.
The previous sync bookkeeping is kept in
`Restore Safety Copies/Sync state before restore <date and time>`.

If **Restore Failed** appears, your library was not replaced. "The library
changed while the restore was being prepared" means something saved during the
restore; try again. Do not use a NeoAnki2 build older than the one that made the
backup.

## Startup problems

### This library needs its study templates migrated

NeoAnki2 found a library created with the prompt/answer definition format. The
app refuses to quarantine those valid definitions. Close NeoAnki2, make a full
backup, then run `neoanki-template-migrator plan`, `apply`, and `verify` against
the library database before reopening it. `apply` validates every transformed
item type and commits all definitions atomically.

During launch, **Starting…** is normal briefly. **Could Not Start** means the
library could not be opened or bootstrapped.

[![Could Not Start state with a local-library error]({{ site.baseurl }}/assets/screenshots/error-startup.png)]({{ site.baseurl }}/assets/screenshots/error-startup.png)

The documentation shows this state in dark appearance; the same recovery text
and icon appear when macOS uses light appearance.

- **Couldn't open your library:** confirm the Application Support folder is
  available and writable. If it is on redirected or managed storage, restore
  normal access, then relaunch.
- **Created by a newer version:** do not force it open with an older build.
  Return to the newer compatible build or restore a backup made by this build.
- **Created by a pre-release build from before August 2026:** this version
  can't upgrade libraries from development builds that predate the first public
  release, and it leaves the library unchanged. Export its decks with the build
  that created it, or contact support.
- **Couldn't read this library / database may be damaged:** quit the app,
  preserve the current folder as evidence, and restore a known-good complete
  backup. Do not run ad hoc SQLite repair commands on your only copy.
- **Some library data couldn't be read:** preserve the library and restore a
  backup or seek support. Item Types may separately offer a controlled
  **Archive Original and Repair** action for an unreadable type; it preserves
  the damaged definition and does not delete existing items.

An iCloud opt-in saved by another build does not make local-library startup
depend on CloudKit. If the current executable lacks the required signed
container entitlement, NeoAnki2 clears that opt-in, keeps the library local,
and reports **Unavailable in this build** in iCloud settings.

Once the local library opens, iCloud startup continues while the library view
is visible. An **Offline** status does not prevent local study or editing.
NeoAnki2 retries synchronization automatically, and the Mac iCloud settings
update as the status changes; reopening Settings or toggling sync is not
required. See [iCloud recovery](../sync-reminders-widgets/#troubleshoot-icloud)
if an account or transfer problem remains visible.

Incoming reviews refresh Home counts, loaded Browse schedules, and the Dock
badge when they arrive. An open Mac app checks periodically even when another
app has focus. To check immediately, choose **NeoAnki2 → Settings → iCloud →
Sync Now**. If the devices still disagree, compare the same deck scope and
check the sending device’s sync status.

Open **Library → Vocabulary Packs…** on Mac or **Settings → Vocabulary Packs**
on iPhone and iPad. If the catalog reports a refresh problem, retry after iCloud
sync becomes available. Packs already installed on the device
remain available offline; another device's catalog entry does not download the
pack until you choose it.

If **Download Packs** cannot load its list or a download fails, the message
names the cause. Connect to the internet when it says you are offline, free
the space it reports as needed, and choose **Download** again after a
checksum failure; the damaged file was discarded and nothing was installed.

## Empty and loading states

These states are informational:

- **Known Words is empty:** use **Add Word** to pick a language and mark a word
  you already know. Languages appear in the menu when they have a **Known** or
  **Learning** word.
- **No decks yet:** create a top-level deck with **New Deck**. Items may still
  exist under **All Decks** or **Unassigned**.
- **No Items Yet:** add an item; Card setups generate its cards.
- **No Items in Deck:** add an item while that deck is selected.
- **No Unassigned Items:** every item currently belongs to a deck.
- **No Item Types:** create an item type to define fields and Card setups.
- **Select an Item Type:** choose a type in the left pane.
- **No Card Setups:** add a Card setup; an item without Card setups generates no
  study cards.
- **You're caught up / Nothing Due Right Now:** there is nothing due in the
  current scope. The scope home names the time the next card returns; this is
  not a scheduling error.
- **Waiting for the Next Card:** [Infinite Study](../studying/#infinite-study) has shown everything
  ready in its scope. It names the time the next card is ready and continues
  on its own; choose **Leave** to end the session.
- **Session Complete:** the app checked the session's scope again and found
  no more eligible due cards.

While Item Type Studio is open, the outer Item Types list and its **Done**
button are intentionally hidden so the card canvas can use the full window.
Choose **Save** or **Cancel** to return to the same list selection. At narrow
window widths, choose **Inspector** beside the canvas to edit Card setup,
selected-content, or Advanced properties in a sheet.

**Loading decks…**, **Loading items…**, **Loading item types…**, **Loading due
cards…**, **Importing…**, and **Transferring deck…** indicate active work. Avoid
starting another transfer. If a state never completes, quit normally, relaunch,
and retry once.

If **Settings** temporarily shows only the Study tab during startup, wait for
the library to finish opening. Local API and iCloud settings appear once their
library-backed services are ready.

## Import and export errors

- **Choose a JSON or CSV file:** use **File → Import…** on Mac or
  **Settings → Import or Export** on iPhone and iPad. On Mac, use
  **File → Import Deck…** for `.neodeck` files.
- **File larger than 5 MB / row or field limit:** split a JSON or CSV import
  into smaller valid files.
- **No item type named…:** create that item type first or correct JSON's
  `itemType`. CSV lets you choose an existing type in the sheet.
- **Unknown field / required value missing:** make headers and JSON keys match
  the selected type exactly, and supply every required field.
- **Relative media paths:** choose the folder against which those paths
  resolve. Keep every referenced file inside it, with the expected kind and
  supported signature.
- **Could not read/open selected file:** verify it still exists, is a regular
  accessible file, and is not being replaced by another process; choose it
  again.
- **Item Type Conflict:** choose **Use Matching Local Type** only for an exact
  schema match, **Import as New Type** to keep the revision, or **Cancel**.
- **Unsupported portable version / invalid package:** obtain a valid file from
  a compatible NeoAnki2 build. Renaming another file to `.neodeck` does not
  convert it.
- **Add Item asks me to choose a type:** the deck offers several included
  types and its author did not declare a default. Choose the matching type
  under **For This Deck**; Basic and other reusable types remain under
  **Item Types**.
- **An imported type is missing from the main list:** expand **Included with
  Decks** in Item Types. Included-only schemas start read-only and are grouped
  by their owning deck. Use **Unlock for Editing…** to adopt the existing
  definition and update its existing items, or **Duplicate as Item Type…** for
  an independent copy.
- **Rows can't be imported:** the import sheet lists every problem row with its
  row number, field, and reason, such as a missing required value or a column
  that is not a field of the item type. Nothing was imported. Fix those rows in
  the file and choose **Import** again. JSON rows are numbered from 1; CSV row 1
  is the header, so the first data row is row 2. Up to 200 problems are shown.
- **Backup or restore problems:** see
  [Back up and restore your library](#back-up-and-restore-your-library).
- **Disk is full / could not export:** free space and choose a writable
  destination. Failed portable transfers are atomic and should not leave
  imported partial content.

Successful JSON, CSV, and portable imports do not deduplicate item
content. If duplicates were imported, delete the unwanted items manually;
reimporting again will add more copies.

## Item and media errors

Mac, iPhone, and iPad show the same plain message for the same problem, such
as a missing deck, an item type that's in use, or a file that can't be read.
None of them shows internal error codes.

Synced images remain owned by every item that references them, including image
occlusion fields. Media cleanup verifies stored item and recording references
before removing unused files and repairs stale counts left by older clients.


- **Required field:** enter a nonblank value. Images and GIFs also require an
  image description for VoiceOver.
- **Invalid item type:** check that field names are unique and Card setups have
  complete Question, Answer method, Answer, and Availability settings.
- **Cloze error:** enter text, select at least one character, avoid overlapping
  blanks, and mark again if edits made a saved range stale.
- **Unsupported or ambiguous media:** choose a standard file of the requested
  kind. A filename extension alone is not enough; NeoAnki2 checks file bytes.
- **File too large:** choose a smaller file. Current per-file limits depend on
  media kind.
- **Media file couldn't be read / invalid location:** confirm the source still
  exists and choose it again. Import only from locations macOS allows the app
  to access.
- **Downloading from iCloud / not downloaded yet / isn't in iCloud yet:** the
  attachment file isn't on this device yet. The card shows which case applies
  and offers **Download from iCloud** or **Retry Download** when sync can fetch
  it. To find every affected item, use **Check Missing Media**; see
  [Missing attachments](../sync-reminders-widgets/#missing-attachments).
- **Image can't be shown / preview unavailable:** the file is present but
  couldn't be decoded. Choose the file again in **Edit Item**. When restoring
  missing local media from a backup, restore the complete database and media
  together.

Supported portable deck media is documented in the
[portable deck format]({{ site.baseurl }}/PORTABLE_DECK_FORMAT/). Active content such as
HTML, SVG, scripts, and playlists is intentionally unsupported.

## Microphone and recording

Record cards ask for microphone permission the first time recording starts. If
access is off, open **System Settings → Privacy & Security → Microphone**,
enable NeoAnki2, then retry. A managed Mac may show **restricted** access that
only an administrator can change.

If recording cannot start, check the selected/input microphone in macOS and
retry. Use **Command-R** to start or stop, and **Command-P** to play back. Study
recordings are temporary comparison aids: they are created in the system
temporary directory and removed when replaced, when the card changes, or when
the study view closes. They are not attached to the item or retained as review
history.

Audio Submission cards are different: the draft stays temporary until you
choose **Save & Complete**, then it appears under **Library → Saved Responses**.
The footer uses the same location for **Start Recording**, **Stop Recording**,
and **Save & Complete**; playback, replacement, and deletion are in the adjacent
**Recording** menu. If saving fails, retry while the draft is retained. Submitted
responses are persistent on this device but are not uploaded through Cloud sync.

## Study and scheduling messages

- If you get stuck on a typed card, leave the answer field blank and choose
  **Check Answer** to see the answer and grade your recall. A single-gap
  grammar exercise that allows omission grades an empty submission as
  **No word**.
- **No usable answer options / nothing to arrange / no checkable answer:** the
  card's content cannot support automatic checking. Review the revealed answer
  and self-grade; then fix the item or Card setup.
- **There is no recent review to undo:** undo is no longer available for this
  state.
- **Couldn't Load Lesson:** a course lesson couldn't be read, for example
  because its item was deleted or has no title. Choose **Try Again**. If it keeps
  failing, open the lesson item from the Library and check that its first field
  has text; see [Courses](../courses/#read-a-lesson).
Scheduling optimization reports nothing, successfully or otherwise: it runs
automatically at the end of a session and only when review history warrants it.
If you are looking for an **Optimize Scheduling** command, there isn't one, and
its absence is not a fault. A library with under 400 usable elapsed-review
outcomes across at least 75 cards has simply not been fitted yet; keep studying
normally. Optimization counts usable later reviews in card histories, not
simply every button press. When a fit
cannot be made or saved, the parameters already in use continue to schedule
normally and a later session with new evidence tries again. Eligible profiles
tune continuously in bounded steps; no manual approval is required when a full
fit would imply a large workload change.

All current interaction types—reveal, type, choose, record, audio submission, cloze, and
arrange—are supported. Automatic correctness checking can still be unavailable
when a card lacks suitable answer content; grading remains self-assessed.

For iPhone/iPad iCloud status, retained conflicts, notification permission, or
stale widget data, use the dedicated [iCloud, reminders, and widgets
guide](../sync-reminders-widgets/). These services are intentionally
non-blocking: an Offline sync state or denied reminder permission does not make
the local library unavailable.

## Intentional limitations

NeoAnki2 currently has no Anki `.apkg`/`.colpkg` import or export, shared-deck
catalog, HTML/CSS rendering, `{{Field}}` templates, progress-bearing portable
export, or legacy SM-2 scheduler. Do not work around these limits by renaming
files or injecting HTML into text fields.

---

**Next:** [Build, launch, and issue-report support](../support/)

**Related:** [Task index](../tasks/) · [Shortcuts and accessibility](../shortcuts-accessibility/)

## A poem edit changed before it could be saved

If another edit or sync changed a generated deck after you opened its preview,
NeoAnki2 refuses the stale save. Reopen the whole-source editor and review a
fresh preview, including any opening card that will be added or retired.
The rejected save leaves the deck and its learned schedules unchanged.
