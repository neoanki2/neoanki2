---
title: Library and decks
description: Create, nest, rename, select, and safely remove decks while understanding All Decks and Unassigned.
audience: user
nav_order: 2
parent: User Guide
---

# Library and decks

Editing and saving a Card setup updates its generated cards in place when their
identities still match. Existing review history, scheduling, and suspension
settings remain attached to surviving cards.

Moving a selection validates every selected item and its original deck
assignment before changing any assignments. If an item disappeared or moved
elsewhere, refresh and select again; the whole move is rejected. Renaming a deck
preserves progress. If review evidence is damaged, maturity is labeled
unavailable while items and study remain accessible. Maturity is computed from each card's
saved grades and review times, so a large review history loads quickly. Each card's history
is replayed on its own, in review order. Studying keeps the computed maturity
and updates only cards whose reviews changed.

Choose a deck's **Statistics** action to open its activity, learning-time,
progress, and workload reports. The shared Statistics screen includes subdeck
controls; current due counts stay on the deck home. Historical time follows the
item's current deck. See [Statistics](../statistics/) and
[Learning time](../learning-time/) for counting and attribution rules.

The sidebar controls which items and due cards appear in the detail area.
Decks organize items without changing their item type or generated cards.
Before a large reorganization or deletion, a
[library backup](../troubleshooting/#back-up-and-restore-your-library)
preserves the whole deck hierarchy, items, and progress in one file.

**Add Word → Create Cards** adds a single item with two independently scheduled
cards. Choose a destination deck in the composer.

[![A populated library and its item list]({{ site.baseurl }}/assets/screenshots/library-populated.png)]({{ site.baseurl }}/assets/screenshots/library-populated.png)

## Choose a scope

Choose a deck that has a [course](../courses/), such as a converted Japanese
Academy deck, to follow its complete lesson sequence. The order is stored in
the course itself, whether the lessons share one deck or sit in subdecks. If
the course has chapter or lesson subdecks, choosing one starts Study within
that part of the course. You can reopen any lesson from the Library with the
course's items.

Use one of the three kinds of sidebar row:

- **All Decks** shows every item, including items that have no deck.
- A **deck** shows items in that deck and all of its descendant subdecks.
  Starting a study session here uses the same recursive scope.
- **Unassigned** shows only items with no deck. It appears only while at least
  one unassigned item exists, keeping an empty library sidebar uncluttered.

Changing scope reloads the scope home and its counts. A deck's caption counts the
items and due cards in that deck **and all its subdecks**, which is the same
scope you get by selecting it — so a deck that only organizes subdecks reports
their contents rather than reading as empty. A caption says **No items** only
when the deck and everything under it is empty. **Unassigned** reports its own
item and due counts. Every count in one reload is measured at the same instant,
so the sidebar and the detail pane always agree.

Selecting a scope opens its **scope home**, described below.

With iCloud sync, due counts use the latest saved review outcomes. Opening a
library also repairs schedules and deck assignments left behind by older synced
card snapshots. Generated cards follow their saved item's deck, and the repair
preserves review history. To find items whose images, audio, or video haven't
reached this device, use [Check Missing Media](../sync-reminders-widgets/#missing-attachments);
it re-requests files without changing items or schedules.
While a large import is still uploading, the new deck can appear on your other
devices in stages. Reviews you make in the meantime still reach your other
devices promptly.

Background count updates keep the **Study** action in sync with the current due
count. The scope home says **You’re caught up** when no cards are due; it also
updates while badges and other summaries refresh.

On iPhone and iPad, choose **Add Word** inside a deck to capture vocabulary
directly into it. On Mac, select the deck and choose **File → Add Word…**.
From **All Decks**, Add Word picks the deck you last added cards to in the
word's learning language, or leaves the cards unassigned until you choose one.
Renaming a deck preserves its saved dictionary setup because the pairing uses
the deck's stable identity.

Opening **Known Words** shows the vocabulary list for the selected learning
language. Marking a word as known leaves existing cards and due dates intact.
If you choose **Create Cards**, the new set belongs to the deck you select or
to **Unassigned**.

The app icon's due-count badge always uses **All Decks**, including Unassigned.
It counts cards available to study, excluding branches opted out of All Decks
study, suspended cards, and new cards deferred by daily limits. Changing a
deck's settings can update that total. Selecting a different scope leaves it
unchanged. The badge clears when All Decks has no cards due.

## Create a top-level deck

1. Choose the **+** button in the deck sidebar toolbar.
2. Enter a non-empty name.
3. Choose **Create**.

Leading and trailing whitespace is removed. Mac, iPhone, and iPad check the
name, the daily new-card limit, and the parent deck the same way before
anything is saved. The new deck becomes the selected scope. Choosing **Cancel** leaves the tree unchanged.

## Create nested decks

1. Control-click or right-click the intended parent deck.
2. Choose **New Subdeck**.
3. Enter a name and choose **Create**.

Parents with children appear as disclosure groups. Use the disclosure triangle
to expand or collapse them. Clicking a parent deck's row selects its scope
without changing whether its children are visible. When a child deck becomes
selected through another action, its ancestors expand so the selection remains
visible in the hierarchy.

[![Nested decks in the sidebar]({{ site.baseurl }}/assets/screenshots/decks-nested.png)]({{ site.baseurl }}/assets/screenshots/decks-nested.png)

Selecting a parent includes content in every level below it. Selecting a child
limits the list and study session to that child's subtree.

## Rearrange decks

Drag the small reorder handle beside a deck to change its position or parent.
The rest of the compact row remains a normal click target for selecting the
deck:

- Drop near the top or bottom edge of another deck to insert before or after it.
- Drop in the middle of another deck to make it a subdeck.
- Drop on the **Decks** row above the deck list to move it to the top level.

The insertion line or highlighted folder previews the result before you drop.
A deck can't move into one of its own subdecks. On iPhone and iPad, a deck's
**Parent** menu lists only the decks it can move under, in deck-list order.
NeoAnki2 prevents moves that would put a deck inside itself or one of its own
subdecks. The order and hierarchy persist after relaunching the app.

For a non-drag alternative, Control-click a deck and open **Move**. You can move
it up or down among siblings, out one level, to the top level, or directly into
another eligible deck. VoiceOver exposes move actions on each deck row as well.

## Study a deck separately

In **Deck Settings**, turn off **Include in All Decks study** and save. The
deck and its subdecks are left out of the All Decks study queue and due count.
Open the deck and choose **Study** to review it at its usual due dates. Its
items still appear when you browse All Decks. This is useful for practice
that requires an instrument or other equipment.

Open [Infinite Study](../studying/#infinite-study) with the **∞** button on the
deck or in All Decks. In a deck, extra new cards follow that deck’s order once
its limit is used. In All Decks, they follow the mix of decks that introduced
new cards today, so a deck paused at a limit of **0** stays paused. Cards it
adds start at **Not started** maturity like any new card, and the number of
early reviews each one costs is set in Settings, three by default.

## Set a daily new-card limit

1. Control-click or right-click the deck.
2. Choose **Deck Settings…**.
3. Turn on **Limit new cards per day**, choose the allowance, and save.

The setting is one shared allowance for the deck and all of its subdecks. A new
card graded anywhere in that subtree consumes one of the parent's slots. A
subdeck can add a stricter limit of its own; cards there must fit both limits.
Turn the limit off to remove that deck's cap, or set it to **0** to pause new
cards in regular study throughout its subtree while continuing scheduled
learning and reviews. Once the deck is caught up, [Study Extra Cards](../studying/#study-extra-new-cards)
can temporarily bypass a limit set on the deck or one of its ancestors.

The available-new and due totals also account for related-card spacing. New
siblings of one item, or context examples of the same language and expression,
share one introduction per study day. A due learned relative takes precedence.
Deferred relatives do not consume the deck's allowance or change maturity;
their next opportunity is shown at study-day rollover. Poetry and prose builder
cards retain their existing eligibility. A Card setup with a
[practice allowance](../item-types-and-templates/#new-cards-from-one-item)
introduces up to its own number of new cards from one item instead, and locked
[progression stages](../item-types-and-templates/#unlock-stages-with-progression)
never count as available.

Daily limits are local study preferences. They are not included in portable deck
files. See [Scheduling](../scheduling/) for first-grade accounting,
undo behavior, and the configurable study-day rollover. Undoing a new card's
first grade, including several grades in a row, returns each slot to that
deck's allowance.
Poem and Prose Deck builders create child decks with no separate limit, so
their new cards use the selected parent's allowance unless you later set a
stricter limit on the child.

With iCloud sync enabled, a new card first reviewed on another device also
uses today’s shared deck allowance. Its original deck and study day travel
with the review, so moving the item later does not charge a different deck.
This affects availability, not the card’s maturity status.

## Rename a deck

1. Control-click or right-click the deck.
2. Choose **Rename**.
3. Edit the name and choose **Save**.

Names cannot be empty after trimming whitespace. Renaming changes the label,
not the deck's items or hierarchy. Choose **Cancel** to retain the old name.

## Delete a deck

1. Control-click or right-click the deck.
2. Choose **Delete**.
3. Read the confirmation and choose **Delete Deck**.

**Deleting a deck destroys its contents.** It removes the deck, every subdeck
beneath it, every item in any of them, and the study cards those items
generated, along with all review history. Nothing moves to the parent deck, and
there is no undo.

Because a deck's sidebar caption counts its whole subtree, that caption tells
you what you are about to lose. To keep the items, move them out first — open
browse mode on the deck, select them, and use **Move to Deck** — then delete the
empty deck.

Cancel the confirmation or press Escape to keep the deck unchanged. If the
deleted deck was selected, NeoAnki2 returns to **All Decks**.

A deck created with **Try a Sample Deck** shows a **Sample Deck** strip on its
scope home. Choose **Remove Sample Deck…** and confirm to delete it with its
items and cards in one step. Ordinary deck deletion works for it too.

## Put new items in a deck

When a named deck is selected, **Add Item** preselects that deck. From **All
Decks** or **Unassigned**, a new item defaults to **Unassigned**. If the
library has decks, use the Deck picker in the add form to choose any deck or
Unassigned before saving.

The form asks for **Deck** before **Item type**. Its primary type picker shows
only that deck's effective choices. A valid last successful choice is remembered
on this device; otherwise the default or sole attached type is selected. Use
**Use another type…** for common types or deliberate linked reuse from another deck.

Open **Deck Settings → Manage Item Types** to manage attachments and the default.
The alphabetical **Item Types** catalog lists each definition once. A type can
appear in several deck pickers through attachments, even though it has one
catalog entry.
Subdecks inherit their parent's choices unless **Use parent’s types** is turned
off. Removing an attachment changes future authoring choices; it does not remove
items, generated cards, maturity state, or review history. Moving an item keeps
its type without adding it to the destination deck's new-item picker.

On Mac, when a deck or All Decks has no items, choose **Add Item** in the
center of the scope home or browser. When there are items, use **Add Item**
in the toolbar. In **Unassigned**, the action is in the toolbar even when
the scope is empty.
Generated **Prose Unit** items stay together in their passage deck. Opening one
for editing opens the whole source passage, where you can preview changed cues
before saving.

## Read the scope home

On iPhone and iPad, returning to the app checks current availability before
showing whether you are caught up. During ordinary refreshes, the last due
count stays visible until its replacement is ready. After a study review,
Home shows **Checking due cards…** if the updated count is still loading.
Incoming attachments refresh availability when their course items or schedules
are saved. Library and maturity summaries can finish separately from the due
count.

Choosing a scope opens its home, which answers one question: is there anything
to study right now?

- The **due count** leads, with **Study** beside it. Studying is one click from
  the moment you pick a scope. When the count mixes kinds of work, a line below
  it splits it into due reviews (one pile, however long ago they fell due),
  learning steps, and new cards today's limits admit. When those limits have used up today's new
  cards, it says how many new cards, at most, the next study day brings.
- Below the study controls, the overview shows total cards and the counts
  for **New**, **Learning**, and **Mature**. A parent deck includes its
  subdecks. Suspended cards appear separately and count toward the total.
- On Mac, **Today so far** shows recorded study time and distinct cards reviewed
  in the selected scope. On **All Decks**, **Today by deck** breaks down both
  totals in two pie charts and lists decks from most to least study time. Each
  top-level deck includes its subdecks, using their current deck assignments.
  For longer periods, open [Statistics](../statistics/) and look for
  **Activity by deck** in **Overview**. **Coming up** shows scheduled card
  counts for today and the next six study days, including days with no scheduled
  cards.
  **Today** includes every card already due and reviews scheduled for later in
  the study day. Unintroduced cards are excluded; counts change as you study. It is not a
  simulation of repeated reviews. Narrow windows stack today's activity below
  the Study action.
- A deck with a [course](../courses/#course-progress) adds **Course
  progress**: the next unit and lesson, lessons read, and course cards
  introduced. These describe reading and introductions, not how well cards are
  remembered.
- When nothing is due, the count is replaced by when the next card comes back —
  for example, "The next card is due in 3 hours." There is no disabled Study
  button left sitting there without explanation. Home shows only counts,
  next-due times, and actions; it has no motivational or restating captions, and
  empty decks show just a title and **Add Item**.
- **Statistics** opens the scoped reports. Card counts and Maintaining progress
  appear under Memory, and review/time history appears under Activity.
- When a daily limit defers new cards, the next-study message reports when more
  become available.
- If cards in the scope have lapsed at least eight times, a one-line note says
  how many and offers **Review Affected Items**. This opens Browse filtered to the items
  that generated those cards. Select one or more rows and choose
  **Mark Selected OK** if the content does not need editing; the warning stays
  dismissed until one of those cards lapses again. Open a row to edit unclear
  content, or choose **Show All Items** to remove the filter.
- Use the **Browse** toolbar button or Library menu to open browse mode. Home
  omits duplicate Browse and Statistics links.

The scope home never shows an item's answer. Open **Statistics → Memory** for
historical progress and a more detailed breakdown.

The overview's **New** count covers active cards waiting for their first
review, including cards whose progress you reset. Locked progression stages are
not part of **New**. When a scope has practice cards, the counts add **N
waiting** for available cards held for a later introduction slot by their
item's allowance, and **N locked** for stages that need more practice. Both
appear only when they aren't zero. **Learning** covers active
cards you have started that have yet to reach **Mature**, the same status
called **Maintaining** in Statistics. Maturity describes demonstrated
long-term recall. A card qualifies after two Good or Easy recalls that
each follow a gap of at least seven days since the previous review, and when
its estimated stability reaches 30 days. An Again clears that evidence; Hard
preserves it unless stability falls below 30 days. New cards are Not started,
and suspended cards are Inactive and excluded from deck progress. Becoming due,
however long ago, does not by itself change maturity, and maturity never changes the
review schedule. Item details show the status of each generated card.
Removing an item's source in item details leaves card maturity unchanged.

Editing a generated poem preserves the progress of its continuation cards.
When the title differs from the opening line, the source preview can add a new
opening card. An existing opening card can instead be updated or retired;
review that change before saving. Existing card maturity remains attached to
the surviving card identities.

## Browse and search items

Search results follow your current sort order as saved items are added or removed.

A course lesson can have document and media fields without study cards. Open
the lesson from Browse to read it; opening it there doesn't mark it read.
Maturity appears when the item generates cards. Search matches the text of
document fields.

If item detail reports that an image cannot be read, see
[media troubleshooting](../troubleshooting/#item-and-media-errors).
The library stores image files alongside the database, so back them up together.

Open browse mode from the **Browse** toolbar button, **Library ▸ Browse Items**, or
with ⌥⌘B. Press Escape or choose **Done** to return to the scope home.

Browse mode is a sortable table, one row per item:

| Column | Shows |
| --- | --- |
| Prompt | Content from the item's first field |
| Due | When the item's soonest card is due, or **Now** |
| State | New, Learning, Relearning, or Review for that card, or **Suspended** when every card is suspended |
| Lapses | How many times the item's cards have been forgotten |
| Tags | The item's tags |
| Type | The item type name |
| Cards | How many cards the item generated |
| Answer | Hidden by default — see below |

Click a column header to sort by it; click again to reverse. Items with no
scheduled card group together at one end.

Browse displays up to 500 matching items at a time. The footer reports the
visible item range and current page; use its Previous Page and Next Page buttons
to move through larger result sets. Search and sorting still apply to the whole
scope, then return to the first page of the newly ordered or filtered results.
Search filter choices are collected once when a scope loads rather than each
time the window redraws.

**The Answer column is hidden on purpose.** Reading an answer before you have
been asked the question spends the review. When you do need to verify content —
proofreading an import, hunting a typo — choose **Library ▸ Show Answer Column**
or press ⌥⌘A, and **Library ▸ Hide Answer Column** when you are done. Your choice
is remembered, so the column stays as you left it the next time you browse.
Control-clicking the table header works too.

Search still matches answer text whether or not the column is visible, so you
can find an item by a half-remembered answer without being shown it.

Use the search field to find items by the content of any field, not only the
prompt and answer: list rows, cloze text, media descriptions, and the item type
name are searched too. Matching ignores case, accents, and extra spaces. The
window subtitle reports how many of the scope's items are showing.

### Search syntax

Words combine, so every term must match. Add filters to the same search:

| Write | Finds |
| --- | --- |
| `paris` or `"capital of france"` | Items containing the word or exact phrase in any field |
| `tag:verbs` | Items tagged `verbs`, or any tag beneath it such as `verbs::irregular` |
| `type:"Basic (reversed)"` | Items of that item type |
| `deck:Spanish` | Items in that deck or any of its subdecks; use `deck:"Languages::Spanish"` for one nested deck |
| `is:due` | Items with a studied card due now |
| `is:new`, `is:learning`, `is:suspended` | Items with a new, learning, or suspended card |
| `-tag:hard`, `-"false friend"` | A leading minus excludes matches for any term |

An unrecognized `word:value`, such as a time like `10:30`, is searched as
ordinary text. Tags use `::` as the hierarchy separator.

### Filter chips and saved filters

Choose **Filter** in the browse toolbar to add a tag, item type, deck, or state
without typing. Each choice writes the matching search term, and every filter in
the search appears as a chip above the table. Click a chip's label to switch
between including and excluding it, its remove button to drop it, or
**Clear Filters** to keep only the words you typed.

**Filter ▸ Save Current Search…** names the current search so you can apply it
again from the same menu; **Delete Saved Filter** removes one. Saved filters
are stored on this device and are not synchronized, because they are a viewing
preference rather than library content.

Items can record where they came from (see
[Keep an item's source](../authoring-items/#keep-an-items-source)), but
filtering by source is not available yet.

Double-click a row to open the item. Select several rows to act on them
together:

- **Move to Deck** moves the whole selection, including to **No Deck**.
- **Organize ▸ Add Tag…** and **Remove Tag…** add or remove one tag on every
  selected item.
- **Organize ▸ Suspend** and **Unsuspend** take every card of the selection
  out of study, or return it.
- **Organize ▸ Forget…** resets the selection's cards to New after a
  confirmation.
- **Delete** asks for confirmation and removes the items and their cards.

To list only the items with one tag, Control-click an item and choose
**Show Items Tagged**, or choose **Show Items** for that tag in the **Tags**
window. Both add a `tag:` filter chip; remove the chip to show every item again.

### Possible duplicates

While you add an item on Mac, iPhone, or iPad, NeoAnki2 compares its first field
with existing items of the same item type, ignoring case, accents, and spacing.
A **Possible duplicate** notice lists up to three matches, and says when an item
with the same content in every field exists. Select a match to open it without
losing your draft. The notice never blocks saving.

An item's source is not part of search or duplicate checks, and changing or
removing it never changes the item's cards or their maturity.

## Organize items in bulk

Each bulk action applies to the whole selection in one step: if any selected
item has been deleted or moved elsewhere meanwhile, nothing changes and you are
asked to refresh. A bar above the table reports what changed, for example
“Added “unit 1” to 12 items.” Items that already had the requested state are
left alone and are not counted.

Choose **Undo** in that bar to reverse the most recent move, tag change,
suspension, or forget. Undo restores only what that action changed, and only
where nothing has changed since: an item you edited, moved, or retagged
afterward, or a card you studied after forgetting it, keeps its newer state, and
the bar says how many changes were kept. A later bulk action replaces the undo
offer. Deleting items is never undoable and always asks for confirmation.

- **Suspend** keeps the item, its cards, and their scheduling, but leaves the
  cards out of every study queue and due count until you unsuspend them.
- **Forget** returns every studied card of the selection to New, in authored
  order, so the cards are introduced again under the deck's daily new-card
  limit. The confirmation states how many studied cards and reviews are
  affected. Reviews are kept in your history and statistics but no longer
  influence scheduling, exactly as after **Reset All Progress** for a deck.
  Cards that are already new are left unchanged.

Bulk changes synchronize like any other edit. Undo is available on the device
that made the change, while its result bar is showing.

## Manage tags

Tags label items for your own organization; they never change cards or
schedules. Add them while creating or editing an item (see
[Authoring items](../authoring-items/#add-tags)), or to a selection in browse
mode.

Choose **Tags** in the browse toolbar on Mac, or **Library ▸ Tags** on iPhone
and iPad, to see every tag with the number of items carrying it:

- **Rename or Merge…** renames the tag on every item. Entering the name of an
  existing tag merges the two; the dialog says how many items share the result.
- **Remove…** removes the tag from every item after confirmation. Items and
  cards are kept.

The latest rename, merge, or removal can be undone from the same screen.

## Move an existing item

1. Open browse mode and select the item, or open it from the table.
2. In item detail, open the **Deck** menu.
3. Choose another deck or **Unassigned**.

The move happens immediately; there is no separate Save button. Counts and the
current scoped list refresh after the move. If the destination is outside the
active scope, choose the destination scope to find the item. A move into a
subdeck remains visible when the active scope includes that subdeck. Successful
deletes remove their rows while summary counts refresh; deleting unassigned
items leaves items assigned to decks intact.

For several items at once, select them in browse mode and use **Move to Deck**;
see [Organize items in bulk](#organize-items-in-bulk) for undo.
