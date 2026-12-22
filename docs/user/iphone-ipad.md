---
title: iPhone and iPad
description: Navigate, study, author, and transfer content with NeoAnki2 on iOS and iPadOS.
audience: user
nav_order: 2
parent: User Guide
permalink: /user/iphone-ipad/
---

# iPhone and iPad

The optional **Fit study area** Card setup setting keeps large text prompts
centered and scaled to the available study space. It adapts as the phone rotates
and leaves **Show Answer** visible; the revealed answer remains at its normal
reading size. The setting syncs with the item type.

Home loads deck totals and authoring choices before you open a scoped item
browser. A multi-item move succeeds for the entire selection or asks you to
refresh a changed selection. In **Library**, choose **Browse Options ▸ Select
Items**, select rows, and open **Organize** to add or remove a tag, suspend,
unsuspend, or forget them; the result appears above the list with **Undo**.
An item list shows items added, edited, or synced after it opens. During Study
it waits and catches up when you return to it.
**Browse Options ▸ Tag** shows only items with one tag, and **Library ▸ Tags**
renames, merges, or removes tags. Item editors include a **Tags** section with
suggestions from existing tags. Typed answers keep your submitted text beside the
expected answer after checking; explanations remain under **Explanation**.

The **Statistics** tab on iPhone and sidebar destination on iPad open the same
reports as Mac: Overview, Activity, Memory, and Workload. Its scope filter selects
a deck; **View Session Statistics** opens a completed session's details. Tap a
deck in Home to see its total, new, learning, and mature card counts below the
study controls.
Home and deck screens omit duplicate Statistics and Browse links; use the
Statistics and Library destinations instead. Tracking remains automatic. See [Statistics](../statistics/) and
[Learning time](../learning-time/) for definitions and recording rules.

NeoAnki2 has a native app for iOS and iPadOS 17 or newer. It shares the same
library model, FSRS scheduler, item types, Card setups, and portable formats as
the Mac app. The interface adapts to the device instead of reproducing the Mac
window at a smaller size.

There is currently no public App Store listing or TestFlight invitation. The
official public download is the Mac release. Maintainers can build and archive
the mobile targets from source; see the
[iOS release checklist]({{ '/IOS_RELEASE/' | relative_url }}).

<nav class="local-toc" aria-label="On this page" markdown="1">
**On this page**

- [Navigate on iPhone and iPad](#navigate-on-iphone-and-ipad)
- [Study](#study)
- [Author and organize](#author-and-organize)
- [Import, export, and build decks](#import-export-and-build-decks)
- [Mobile data and feature boundaries](#mobile-data-and-feature-boundaries)
</nav>

Maintainers can follow the [development setup](../developer/setup/) and
[iOS release checklist]({{ '/IOS_RELEASE/' | relative_url }}) for unsigned builds, devices, CloudKit,
widgets, and TestFlight.

On iPhone and iPad, open **Create → Item Types & Card Setups** to define lists
and set up generated cards. Edit item-owned rows in **Add Item** or **Edit
Item**. To practice a deck separately, turn off **Include in All Decks study**
in its deck settings and use **Study** from the deck itself.

## Navigate on iPhone and iPad

On iPhone, five labeled tabs stay available at the bottom:

- **Home** shows All Decks, Unassigned, individual deck scopes, current due
  counts and the primary Study action. When nothing is due, it says when the
  next card is due. Home has no title bar; the selected tab or sidebar item
  names it.
- **Library** browses, searches every field, filters by tag, item type, deck, or state with chips and saved filters, and selects, moves, tags, suspends, forgets, edits, and deletes items.
  Item details show populated fields followed by the maturity of each generated
  card. An item saved with a source also shows a **Source** section with its
  title or website, a link, the saved excerpt, and **Remove Source**. Open a course's lesson item here to read it and play its audio; reading it here doesn't mark it read.
- **Create** adds items and decks, manages item types and Card setups, transfers
  files, opens deck builders, and manages offline vocabulary packs.
- **Statistics** explores activity, memory, sessions, and workload: due dates and today's time estimate.
- **Settings** contains iCloud sync, reminders, browsing privacy, grading,
  reading, and scheduling controls. It also lists attachments still transferring, opens
  **Sync Issues** with Retry, Dismiss, and Restore as New Copy, and offers
  **Check Missing Media** under **Library**. **Copy Sync Details** copies a
  summary of queued transfers and iCloud rate limits for a support request.

On iPad and other regular-width layouts, the same five destinations appear in
a persistent sidebar with the selected destination in the detail area. Rotate
the device freely: compact layouts use tabs and regular layouts use the split
view. System Back controls return through nested screens.

Open **Library → Known Words** and tap **Add Word**. Choose a learning
language, then use **Mark Known** to save the word to that list.
**Create Cards** uses an example sentence to make two study cards for the
selected deck or Unassigned, including a Cloze card you answer by typing.

When you return to the app, Home and deck screens check your local library
for due cards. **Checking due cards…** appears while the first count is loading.
The displayed count stays visible during later refreshes, including while
iCloud downloads media. Counts also update when the next cards become due
while the app is open. If a check fails, choose **Try Again**.
After you add, edit, or organize items, the counts settle within a fraction of a
second, using the same daily new-card limits and sibling spacing as Study.

The Home Screen app icon shows the due-card count across All Decks, even when
you are browsing a single deck. NeoAnki2 asks for badge permission when cards
are first due. The badge updates after study, undo, authoring, and refreshes;
it works with reminders and iCloud disabled. See
[App icon due count](../sync-reminders-widgets/#app-icon-due-count) for permission
and background-refresh details.

## Study

Open a deck that has a [course](../courses/), such as a converted Japanese
Academy deck, and tap **Study** to read lessons and practice the cards that
follow each one. Lesson text, tables, images, and audio scroll in the study
area while **Continue** stays visible. An unread lesson can be studied even
when its deck has zero due cards.
In a course that plays practice audio in sequence, the prompt's recordings
play when a card appears and the answer's after you reveal it. Tap **Play
Audio** on a recording to replay it. Tap a word with a dotted underline to
show its reading, or turn on **Show all readings** in **Settings → Study**.
Standalone audio clips use **Play Audio** and **Pause Audio**. Where a
playback position slider appears, drag it to move within the clip.

Before you start, a deck's home explains its due count: due reviews as one
pile, learning steps, and admitted new cards. Once the deck's
daily limits have used up today's new cards, it adds **Up to N new cards
tomorrow.**, the next study day's allowance rather than every card still waiting. **Coming Up** shows the same seven-day chart as
the Mac; its **Today** bar includes every card already due. Course decks also show **Course progress**.

Choose **Study** from All Decks, Unassigned, or a deck. The session opens full
screen and uses the same due-card queue and seven interactions as the Mac app:
Reveal, Type Answer, Choose, Arrange, Record, Audio Submission, and Cloze.

On a Type Answer card or typed exercise, the answer field is focused and the
keyboard comes up as the card appears, so you can start typing. This happens
again when the card comes back for another try and when a sheet over it, such
as the editor or **Read Full Card**, closes. While the keyboard is up, the
question stays on screen above the field, and **Check Answer** sits just above
the keyboard in the same compact bar that holds **Show Answer** and the grade
buttons. Leave the field blank and tap **Check Answer** to see the answer and
grade your recall.

On a Choose card or choice exercise, tap an option to check it. The options sit
at the bottom of the screen, where the grade buttons appear next. Short options,
such as note names, fit in one row of tiles and split into two rows on narrow
screens; sentences appear as a list. Tap **I don’t know** under the options to
see the answer without choosing; the check counts as missed. See
[Choose](../studying/#choose).

Once a deck is caught up, tap **Study Extra Cards** on the deck or on its
regular session completion screen. Choose the batch size, then tap
**Start Extra Session**. The batch uses the same full-screen study controls.
See [Study extra new cards](../studying/#study-extra-new-cards).

Tap the **∞** button beside **Study** on Home or on a deck for a session that
keeps going after the due cards. It pulls nearly due reviews forward and
unlocks one new card for every three you clear, or the number set under
**Settings → Study**. The stars below the navigation
bar show your progress. **New card** takes their place when a card is
introduced. When nothing is ready, **Waiting for the Next Card** shows the
time. Tap **Leave** to close the session.
See [Infinite Study](../studying/#infinite-study).

On a Record card, tap **Record Answer**, then **Stop Recording**. **Compare
Recording** appears when your recording is ready, and you can replay it while
grading your recall. To study without recording, tap **Reveal & Self-Grade**.

The first card becomes readable while the rest of the queue is validated. You
can reveal its answer during preparation; grading and skipping become available
after validation finishes. A failed load shows **Could Not Start Session** with
**Try Again**, rather than reporting an empty or completed session.

Reveal or check the response, then grade it when the interaction uses FSRS. The
default choices are Again, Hard, Good, and Easy. In **Settings → Study**, enable
**Use Fail / Pass grades** to show only Fail and Pass; they schedule as Again
and Good, respectively. Every Again keeps the card in the current session and
returns it after the cards already waiting, including after consecutive
failures. The card remains in the remaining count until it is remembered or
you end the session. **Skip** moves the current card to the end of the session
without grading it or changing its schedule. Edit updates the current item and
the remaining queued cards generated from it. For a generated poem line, Edit
opens the whole poem so line order and its generated cards stay in sync.
For an ordinary item, **Save** shows progress and returns to study after the
change is stored. Removing a cloze group removes its retired card from the
remaining session. Newly generated cards can join the session when it checks
for more due cards at the end of the queue. A failed save keeps the editor
and your correction available to retry.
**End** leaves immediately;
completion reports reviews and saved submissions separately.

Undo updates the review total and the unique card/item counts together, while
preserving earlier reviews of the same card. The **Undo** arrow in the
toolbar returns to the last graded card so you can grade it again; it can be
repeated to revert earlier grades in order. If the automatic check marked your answer wrong but it was right, choose
**I Was Right** before grading. See [Undo and ending a session]({{ '/user/studying/' | relative_url }}#undo-and-ending-a-session).

If you leave in the middle of studying or the app is closed, choose **Study**
again for the same scope later that study day to pick up where you left off,
with the same remaining cards, pending repeats, undo history, and the answer
you were typing. See
[Pick up where you left off]({{ '/user/studying/' | relative_url }}#pick-up-where-you-left-off).
Studying a different scope and grading a card replaces the place kept.

After a grade is saved locally, the next card is ready while badges, reminders,
and widgets refresh in the background. These updates also follow review undo
without delaying the study controls. Leaving study refreshes the full Home
summary, including maturity progress.

The mobile study view supports native images, image occlusion, audio, video,
rich text, documents, cloze selection, microphone permission and recording, Dynamic Type,
dark appearance, increased contrast, Reduce Motion, and portrait or landscape
layouts.
Image Occlusion cards reveal the current mask group while keeping the other
groups concealed.
On Focus cards, the question remains first after reveal and the expected answer
appears immediately below it, followed by supplemental answer details. This
preserves the reading order of continuations such as poetry. VoiceOver focus
moves to the newly revealed answer without changing that semantic order.

Independent cards use the same ±15% interval variation and related-card spacing
as Mac. Only one new relative is introduced per study day, including examples
saved for the same expression as separate Context Example items, unless a Card
setup uses a practice allowance under
[**New cards from one item**](../item-types-and-templates/#new-cards-from-one-item).
Practice progression feedback, deck **Waiting** and **Locked** counts, and the
item's **Progression** section match Mac. Poetry and
prose keep their schedules: only eligible parts enter a session, in source order.
Skip and failed recalls return on later passes. See
[Study queue order](../studying/#study-queue-order).

## Author and organize

Open **Create → Add Word** to find a sentence from an installed dictionary and
save a meaning-recall and Cloze pair. The same composer is available from
**Known Words → Add Word → Create Cards**.

Use **Create → New Item** or the add action in a scope. Choose the deck and item
type, then fill its typed fields. The primary picker shows this deck's types;
**Use another type…** opens common types and explicit linked reuse. Changing
decks with entered content asks before attaching the type or clearing the draft.
Visual descriptions are optional. When the first field matches an existing
item of the same type, a non-blocking **Possible duplicate** notice links to it.
In Library, **Filter** adds tag, item type, deck, or state filters as chips and
saves named searches on this device; the search field accepts the same
[search syntax](../library-and-decks/#search-syntax) as the Mac. The
**Filter** menu lists the tags, item types, and decks found when Library loads,
so it opens instantly in a large library; new tags appear after the next load. The
Library supports item detail, editing, multi-selection, bulk move, and bulk
delete. In an empty library, **Add First Item** has a 44-point touch target even
at the largest accessibility text size in landscape. **Home** also offers
**Try a Sample Deck** while the library is empty; it creates a five-card
practice deck, starts studying it, and leaves a **Remove Sample Deck** action
on Home that deletes the deck with its items in one step. After the first item
of an empty library, Home shows a one-line reminder of how grading works with
**Study Now** until you study or choose **Not Now**. When an edit adds or retires cards, the
editor's **Card changes** section names each card and why. After you add an item,
the toolbar offers **Add Item**. The Saved Responses shortcut keeps the
local-only status readable with increased contrast and accessibility text
sizes. Deleting items or changing
Card setups warns before removing saved spoken responses.

Use **Create → Item Types & Card Setups** to edit fields and Card setups in one
Studio save. On iPhone, choose **Fields** or open a Card setup. On wide iPad
windows, these destinations stay beside the editor. Each setup uses the same
**Compose**, **Response**, and **Generation** views as macOS. Select content
on the card to see its actions. Choose **Review & Save** when the item type is
ready. Study uses the same predefined, non-scrolling stage and fixed footer.
Its content, response, status, and action regions reserve their space in order,
so controls and text remain inside the screen. The footer's buttons sit
vertically centered in its bar, which reaches down behind the home indicator.
Deck-provided item types start read-only. Unlock the original for editing when
changes should affect its existing items and decks, or duplicate it for an
independent editable type.

**Deck Settings → Manage Item Types** controls attachments, the default, and
parent inheritance. Unlocking an imported type keeps it scoped to its deck;
**Make Available Everywhere** is a separate action.

Deck settings support rename, nesting, daily new-card limits, progress reset,
and deletion policies. After **Delete and Unassign Items** succeeds, NeoAnki2
closes Deck Settings and the removed deck's detail screen, returning to the
previous deck list; its former items remain available under **Unassigned**.
**Settings → Study → New day begins** sets the local rollover time and saves
automatically. Retention, maximum
interval, content-cohort learning, probation, and fallback are fixed automatic
behavior with no controls or status surface. Maintenance runs locally after
eligible sessions, sync, startup, or idle time; it never runs inline while a
grade is saved.

Inside **Add Word**, choose **Use Custom Item Type…** for dictionary-assisted
field filling. Look up a word, set up the dictionary–deck pair once, and add the
prepared item. Each pair remembers its item type, field mappings, and preferred
content variants on this device. Add stays above the keyboard, and the flow
stays open for the next word. See [Quick vocabulary capture](../authoring-items/#add-a-word-quickly).

The standard **New Item** form contains the selected type's fields. For
dictionary-assisted capture, choose **Add Word → Use Custom Item Type…**.
Install or download packs through **Settings → Vocabulary Packs**. See
[Quick vocabulary capture](../authoring-items/#add-a-word-quickly).

## Import, export, and build decks

Use **Settings → Import or Export** to choose a JSON, CSV, or `.neodeck` file
through the system document picker. Export prepares a `.neodeck` file for the selected deck and presents the system save
sheet. The same [format and conflict rules](../import-export/) apply on Mac and
iOS. When rows in a JSON or CSV file are invalid, the import review lists each
problem row with its field and reason, and **Import** stays unavailable until you
choose a corrected file.

The **Library Backup** section on the same screen offers **Back Up Library…**,
**Verify Backup…**, and **Restore from Backup…**. A backup is one verified file
with every deck, item, review, schedule, and media file; save it to Files or
another location off the device. See
[Back up and restore your library](../troubleshooting/#back-up-and-restore-your-library).

**Create → Build Deck** offers guided **Poem Deck**, **Prose Deck**, and
**Vocabulary from Text** builders.
Created poems and prose passages are placed in their selected parent
decks. Editing a generated unit from item details opens the whole source
editor for that passage.
**Vocabulary Packs** imports and removes local `.neovocab` directories, and
**Download Packs** there installs [ready-made packs](../import-export/#download-a-ready-made-pack). Packs
and generated previews stay on the device until you explicitly import their
result into the library.

Builder previews show the actual cue and hidden answer for each card. A poem
adds **Recall the first line.** only when its title differs from its opening
line after ignoring punctuation, case, Unicode representation, and spacing.
Prose always includes one **Opening unit** card. The whole-source editor previews
opening-card additions and retirement before you save.

Saved Audio Submission responses remain available after a session ends.
Completion counts saved submissions separately from graded reviews; playback
and deletion remain in Saved Responses on the device where you recorded them.

## Mobile data and feature boundaries

The SQLite library, media, sync metadata, pre-sync backup, settings, saved
spoken responses, and vocabulary packs live in the app's private container.
Use **Back Up Library…** for a complete copy and portable export to share
decks, rather than trying to copy or edit those files directly.

Optional iCloud sync transfers library structure, items, scheduling state,
review history, and shared media through the user's private CloudKit database.
Local saves start syncing within a short upload window. With the app active,
reviews and due counts can update while iCloud finishes downloading attachments.
After you leave the app, it sends your latest grades and edits immediately and
keeps its background time until iCloud accepts them, then can catch
up during silent iCloud notifications or scheduled background refresh. Received
reviews update Home counts and the app icon badge. iOS controls when background
work runs. Longer background processing is requested only while changes or
attachments are still waiting, so an idle library uses little battery. Open the
app for an immediate catch-up request.

In **Settings → iCloud Sync**, **Library and reviews up to date** can appear
while updates to existing cards are still transferring. The status shows the
remaining uploads and incoming updates.
When enabled, imported vocabulary packs upload automatically; on another device,
choose when to download them from **Vocabulary Packs**. Downloaded packs work
offline. **Delete from iCloud** removes an uploaded pack for all your devices. Device consent, reminder settings, and saved Audio Submission
recordings remain local. The macOS loopback automation API and Mac keyboard
command menus are not mobile features.

Continue with [iCloud, reminders, and widgets](../sync-reminders-widgets/) or
the [first study session](../first-study-session/).
