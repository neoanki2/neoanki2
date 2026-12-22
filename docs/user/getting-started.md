---
title: Getting started
description: Install, update, and safely remove the official NeoAnki2 Mac release.
audience: user
nav_order: 1
parent: User Guide
---

# Getting started

Home opens with deck totals and authoring choices; the item browser loads when
you open Browse. Large libraries can therefore show the home screen without
first loading every saved item. If progress evidence cannot be read, a recovery
message identifies unavailable maturity while keeping the library accessible.

Choose **Statistics** in the Mac/iPad sidebar or iPhone tab bar for activity,
learning time, progress, streaks, and workload charts. Select a deck using the
scope filter in that screen. Reports use one shared screen across all Apple platforms;
Mac home pairs due counts and Study with today's distinct reviewed-card count,
recorded study time, and scheduled cards for today and the next six study days.
If you stopped partway through that study day, choosing **Study** again picks up
where you left off. Detailed
reports remain in Statistics. On Mac, returning to either screen restores its
loaded report and filters while changed data refreshes. On iPhone and iPad,
returning to the app checks local due counts before reporting that nothing is due.
See [Statistics](../statistics/).

NeoAnki2 is a native, local-first spaced-repetition app for Mac, iPhone, and
iPad. Homebrew is the recommended Mac installation because it verifies the
release and simplifies updates. The same official Mac build is also available as a direct DMG from the
[download page]({{ site.baseurl }}/download/). Maintainers and contributors can
build the current source checkout for macOS or iOS. There is not yet a public
App Store or TestFlight download; see the [iPhone and iPad guide](../iphone-ipad/).

The current package supports macOS 14 or newer and iOS 17 or newer, using Swift
tools 6.0. These deployment targets are shared by release and source builds;
platform installation and distribution still follow the separate paths below.
Shared native text-editing modules (the Mac and iPhone editors share one set
of formatting rules) and vocabulary modules, the Reading Mode language
module the local API uses, and the timed-media module that reads video
captions and converts captured frames and audio for sentence mining from videos
(Apple system frameworks only) do not raise those minimums. Neither does the
small Foundation-only module the iOS widget shares with the app for its due
counts and links.
The Poem Deck and Prose Deck builders are included in the same app targets on
Mac, iPhone, and iPad; they add no platform requirement. The feature test target also links the offline-first sync module to
exercise cross-device convergence directly; this does not change app targets. Test targets also link a shared test-support module that gives each test run its own temporary directory; it is never part of the app.
Unit tests, not UI automation, verify both apps; the apps ship no test hooks.
See the [testing guide](../developer/testing/).

Choose **Create → Add Word** on iPhone or iPad, or **File → Add Word…** on
Mac. Enter a word and choose **Find Examples** to make a meaning-recall and
Cloze pair. See [Learn a word or phrase in context](../authoring-items/#learn-a-word-or-phrase-in-context).


After the library opens, the Mac Dock icon shows the library-wide number of
cards due for study. It clears when no cards are due; choosing a deck does not
narrow the badge. See [App icon due count](../sync-reminders-widgets/#app-icon-due-count)
for the matching iPhone and iPad behavior.

## Install the official Mac release

On macOS 14 or newer with Homebrew installed, run:

```bash
brew install --cask neoanki2/tap/neoanki2
```

Homebrew downloads the universal DMG from the matching GitHub release, verifies
its cask checksum, and installs `NeoAnki2.app` in `/Applications`. Every tested
update merged to `main` publishes a new release and updates the cask.

If you do not use Homebrew, open the [download page]({{ site.baseurl }}/download/)
and choose **Download DMG**. Open the disk image, then move `NeoAnki2.app` to
Applications. The Homebrew and direct-download options contain the same app.

New Mac releases require Developer ID signing, Apple notarization, and production
CloudKit provisioning. Older published releases retain their original signing
status; check the selected release notes. Homebrew and direct downloads use the
same app, and newly generated casks preserve normal Gatekeeper checks.

A provisioned Mac build can enable private iCloud sync in Settings. An older
public release or an explicitly unprovisioned development bundle can still show
**Unavailable in this build**. This means its signature lacks the container
entitlement; installing a newly provisioned release resolves that capability.
This does not affect manual backups, deck export, studying, or authoring.

To update later, run:

```bash
brew update
brew upgrade --cask neoanki2
```

Your library is not replaced by installation or upgrade; it remains in
`~/Library/Application Support/neoanki2/`.

The first launch of a version with [courses](../courses/) converts imported
Japanese Academy decks into courses without changing cards, schedules, or study
order. Update every device that syncs the library: older versions can't read
courses or their reading progress.

The study-composition upgrade is the exception that requires a one-time,
headless template-definition migration before first launch. Follow the
[`neoanki-template-migrator`](cli.md#migrate-a-version-1-template-library) backup, plan,
apply, and verify sequence; the app refuses legacy definitions without moving
them into quarantine.

## Build from source

Source builds, toolchain checks, headless commands, shared-library cautions, and
platform builds are maintained in the
[Developer Guide](../developer/setup/). They are not required to install or use
the official Mac release.
The source checkout also provides maintenance tools such as
`neoanki-template-migrator`; see the [command-line tools guide](../cli/).

## Update

For an official Homebrew installation, use:

```bash
brew update
brew upgrade --cask neoanki2
```

For development checkouts and unreleased builds, follow the
[development setup and update guidance](../developer/setup/). Never discard local
source changes blindly or run two builds against one library.

## Uninstall or remove the checkout

1. Quit NeoAnki2.
2. For a Homebrew installation, run `brew uninstall --cask neoanki2`.
3. To keep your study data for a future installation, stop here.
4. To remove all NeoAnki2 data too, first make any backup you intend to keep,
   then delete `~/Library/Application Support/neoanki2/`.

Deleting the data folder permanently removes the library and managed media.
There is no in-app uninstall or recovery after deleting it without a backup.

## First launch

NeoAnki2 creates a local library and seeds two starter item types:

- **Basic**, with required Front and Back text fields
- **Cloze**, with a required cloze Text field and optional rich-text Context

Basic and Cloze are available everywhere. **Item Types** lists definitions
alphabetically, including those scoped to decks. Use **Deck Settings → Manage
Item Types** to see what a deck offers, or choose **Use another type…** while
adding an item to reuse a definition.

On later launches, Home appears with due counts as soon as the library opens;
the new, learning, and mature breakdown follows a moment later.

The starter types define how items generate cards. They do not add sample
items or decks, so a new library opens to **All Decks** with an empty state.
Beside **Add Item**, the empty state offers **Try a Sample Deck**, which creates
a five-card practice deck only when you choose it and opens its first session.
See [First study session](../first-study-session/#or-try-a-sample-deck-first).

[![An empty library with the Add Item action]({{ site.baseurl }}/assets/screenshots/library-empty.png)]({{ site.baseurl }}/assets/screenshots/library-empty.png)

Documentation screenshots use dark appearance for consistency. NeoAnki2
normally follows your current macOS appearance setting.

App-level preferences are under **NeoAnki2 → Settings**. The **Study** tab
includes the device-local Fail / Pass grading option; Local API and iCloud tabs
appear after the library finishes opening. The iCloud tab also lists attachments
still transferring, opens **Sync Issues** with **Review…**, and checks the library
for missing attachments with **Check Library…**. **Copy Sync Details** copies a
summary of queued transfers and iCloud rate limits for a support request. An unprovisioned build clears a
previously saved iCloud opt-in instead of attempting to initialize a container
that its signature cannot access.

With iCloud enabled, the local library opens while sync catches up. Opening or
returning to the app starts an immediate check, and incoming changes update
counts as they arrive. On Mac, the library also checks periodically while
another app has focus so the Dock badge can reflect reviews from other devices.
iPhone and iPad can receive a silent sync notification before their first
screen appears. A background sync can open the library and apply changes
without showing a window.

On Mac, double-click a `.neodeck` file in Finder and confirm that you want to
add it to your library.

Do not stop at the empty screen: the [five-minute first study
session](../first-study-session/) creates one Basic item, reviews its generated
card, and confirms the scheduler recorded the result.

## Know where your data lives

The normal library is stored in:

```text
~/Library/Application Support/neoanki2/
```

That directory contains:

- `neoanki2.sqlite`, the library database
- `media/`, the app-managed copies of attached images, GIFs, audio, and video

NeoAnki2 creates these files automatically and keeps data on this Mac. To back
up, choose **File → Back Up Library…**. It saves one verified `.neobackup` file
with the database and media together while the app keeps running; see
[Back up and restore your library](../troubleshooting/#back-up-and-restore-your-library).
Editing the database or hash-named media files by hand can break references.

Removing the source checkout or rebuilding `.build/NeoAnki2.app` does not
remove the library. Deleting the Application Support directory does.

Choose **Add Word → Use Custom Item Type…** to fill fields from an installed
dictionary. The app remembers field mappings by dictionary–deck pair. Standard **Add Item** keeps the selected type's fields
ready for direct entry. See [Quick vocabulary capture](../authoring-items/#add-a-word-quickly).

With private iCloud sync enabled, imported dictionary packs upload
automatically. On another device, open **Vocabulary Packs** and choose when to
download a pack; installed packs remain usable offline. Library sync and pack
transfer are separate actions, and a device can use local study without either.

## Navigate the library

The main window is a split view:

- The sidebar contains **All Decks**, the deck tree, and **Unassigned**.
- The detail area shows the selected scope's home, browse mode, item detail, or
  the active task.

Open **Known Words** in the sidebar to see vocabulary for a specific learning
language. Choose **Add Word** to record a word you already know or create a
set of practice cards from an example sentence.

Selecting a scope opens its home: what is due, what to study, and a link into
browse mode. Switching scopes keeps the requested destination while counts
refresh. Browse mode is where you search items and open one for editing;
open it with **Command-Option-B** and leave it with **Escape**. Search looks in
every field, and its **Filter** menu narrows results by tag, item type, deck,
or state; see [Search syntax](../library-and-decks/#search-syntax). The sidebar can
also be shown or hidden with the standard macOS split-view controls.

After you've studied, choose **All Decks** on Mac to see today's study time
and reviewed cards grouped by top-level deck.

On Mac, choose **View → Enter Full Screen** to use the entire display, including
space normally reserved below an ordinary window. Choose **View → Exit Full
Screen** to return to the windowed layout. Ordinary windows stay inside the
screen's visible area with a small clearance below the study footer; that
clearance does not shrink Full Screen or interrupt its transition.

When the scope home reports cards that have been forgotten repeatedly, choose
**Review Affected Items** to open Browse with only their source items showing.
Open a row to inspect or edit it. If the content is already clear, select its
row and choose **Mark Selected OK**; the item leaves this attention list until
one of its cards lapses again. Choose **Done** to return to the scope home, or
**Show All Items** to clear the filter.

The Home summary is prepared while the app window opens, so its counts and
primary study action are ready with the rest of the library view. When a
selected deck is caught up, **Study Extra Cards** can open a batch of new
cards held back by its daily limit. You can also open the picker from that
deck’s regular session completion screen. Choose the **∞** button beside
**Study** for a session with no end: due cards come first, then reviews that
are nearly due, and every three of those you clear unlock one more new card.
You can change that number in Settings.
See [Infinite Study](../studying/#infinite-study).

To build a passage deck on Mac, choose **File → Build Deck… → Prose Deck**.
The builder opens beside Poem Deck and imports the result beneath a selected
root deck. See [Build a prose deck](../import-export/#build-a-prose-deck).
**Vocabulary from Text** in the same catalog turns a pasted passage or
subtitles into vocabulary cards for the words you don’t know yet.

NeoAnki2 uses focused, full-window modes while adding an item, editing an item
type, or studying. Item Type Studio replaces its navigator with a preview-first
workspace where fields and Card setups are saved together; Save or Cancel
restores the navigator and its prior selection. Study replaces the library
split view with a full-window review surface, so sidebar controls are
unavailable until the session ends. Use the visible **End Session** control or
press Escape to return immediately; saved grades remain saved and the current
ungraded card stays due. Leaving either task restores the library and its
previous sidebar visibility. Reduced Motion is respected when columns change.

Choose **End Session** in the study header or Study menu whenever you want to
return to the selected scope without grading the current card.

Leaving a study session returns you to the scope home with its counts already
revised. NeoAnki2 may also retune its global scheduler and the stable
item-type-and-Card-setup cohort for the cards you reviewed. This maintenance is
silent, does not wait on navigation, and adds no scheduler choices or status to
the interface. See
[Scheduling](../scheduling/#optimization-happens-on-its-own).

Generated poem decks may include a separate opening-line card when the title
differs from that line. The builder shows the exact card count and previews
before creation. The repair CLI can upgrade existing generated poems through
the authorized local API; it starts with a dry run. This additional tool does
not change the app's macOS 14 or iOS 17 minimum requirements.

## Current compatibility limits

NeoAnki2 is a rewrite, not an Anki-compatible client. It does not support:

- Anki `.apkg` packages or shared-deck import
- HTML/CSS card templates
- Changing an existing item's item type after creation

Its JSON, CSV, and `.neodeck` workflows are separate from
Anki's formats.

---

**Next:** [Complete your first study session](../first-study-session/)

**Related:** [Troubleshooting](../troubleshooting/) · [Concepts and glossary](../concepts/) · [Developer guide](../developer/)
