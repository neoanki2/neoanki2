---
title: Item Types and Card Setups
description: Define reusable fields and fill the static layouts that generate accessible study cards.
audience: user
nav_order: 4
parent: User Guide
---

# Item Types and Card Setups

A JSON or CSV import into a deck attaches its existing item type in the same
save as the imported items and cards. If the type changes during import or the
destination disappears, the import fails without a partial batch. Item Type
Studio retains its preview, authorization, and history-preservation safeguards.

Learning-time history belongs to the studied item, rather than a generated card
or Card setup definition. Regenerating cards for a surviving item preserves its
time. Editing item types or Card setups is excluded from active study timing.
Statistics can filter recorded reviews by item type, Card setup, skill, and
answer method. New measurements capture those classifications at review time;
older unsupported values are labeled Unknown. See [Statistics](../statistics/)
and [Learning time](../learning-time/).

An **item type** defines the fields that store one piece of knowledge. Its
**Card setups** decide which fields appear on a study card, which of five
static layouts presents them, and how the learner answers. The saved data model
calls a Card setup a `Template`; the friendlier name is only a change in the
app's interface.

**Add Word → Create Cards** makes one Vocabulary Set item with a meaning-recall
card and a Cloze card. Existing Context Example items are editable in the item editor.
Context Examples saved as Vocabulary Sets keep the source passage in an
**Examples** row and retain the attached audio and provenance.
Course recognition cards in Vocabulary Sets, such as those in a converted
Japanese Academy deck, keep their course prompts, audio, and illustrations.
They contribute to Japanese Known Words through the same review rules as other
recognition cards.

Open **Item Types** on Mac, or **Create → Item Types & Card Setups** on iPhone
and iPad. The Item Type Studio edits fields and Card setups together and saves
the complete definition as one change.
Each generated card has its own maturity status. Editing a Card setup preserves
that status when the card identity survives reconciliation; a newly generated
card starts Not started. Sync repairs stale schedules on surviving cards from
their review history without replacing their Card setups or suspension settings.

Due counts, including the app icon badge, count generated cards rather than
items. An item with multiple Card setups can therefore contribute more than
one due card. After saving a definition, library refreshes update those counts
to reflect the cards that are currently eligible for study. Saved changes to
Card setups also invalidate previously loaded due counts; returning to the app
checks the current generated cards before confirming an empty queue.
New cards generated from the same item share one introduction per study day,
unless a Card setup uses a practice allowance under
[**New cards from one item**](#new-cards-from-one-item). Learned cards retain
their individual due dates. See [Study queue
order](../studying/#study-queue-order) for related-card deferrals.

Saved item-type definitions use the same [iCloud sync](../sync-reminders-widgets/)
path as items and reviews. A committed edit opens a short upload window; further
edits can join it without restarting the wait. Offline edits remain queued until
a connection is available.
During a large sync, definitions and new items can upload ahead of older
scheduling snapshots so another device can build its library sooner. If a card
is rescheduled several times before it uploads, only its latest schedule is
sent.
The picker refreshes when a definition or a deck's type assignments change.

[![The Item Types manager]({{ site.baseurl }}/assets/screenshots/item-types.png)]({{ site.baseurl }}/assets/screenshots/item-types.png)

<nav class="local-toc" aria-label="On this page" markdown="1">
**On this page**

- [Start with a complete item type](#start-with-a-complete-item-type)
- [Edit fields and Card setups together](#edit-fields-and-card-setups-together)
- [Fill a static layout](#fill-a-static-layout)
- [Choose an Answer method](#choose-an-answer-method)
- [Use Advanced settings](#use-advanced-settings)
- [Handle changes safely](#handle-changes-safely)
- [Use item types included with decks](#use-item-types-included-with-decks)
- [Repair or delete an item type](#repair-or-delete-an-item-type)
</nav>

Choose **Use Custom Item Type…** in **Add Word**, then use **Card Setup** to map
dictionary content to the item type's fields. The app saves the mapping for the
dictionary–deck pair. Editing one word does not change that mapping. If a field
is deleted or its type changes, repair the pair's setup before adding again;
the app does not silently redirect content to another field. Standard
**Add Item** uses the selected type's fields without dictionary lookup.

To inspect items after changing their type or card setup, use the **Browse**
toolbar action on Mac or **Library** on iPhone/iPad. Home no longer repeats those
navigation links. Statistics filters can narrow reviews to a type or card setup.

## Start with a complete item type

To find every item of one type, search Browse or Library with
`type:"Type Name"`, or choose it under **Filter ▸ Item Type**. Possible-duplicate
notices compare items only within the same item type.

Choose **New Item Type** (on Mac, **Add** in the Item Types list) and pick a
starting point. **Basic** contains required Text fields named **Front** and
**Back** and a valid Reveal Card setup that asks with Front and answers with
Back. **Image Occlusion** starts from an Image Occlusion field. Name the type,
adjust the fields and setup if needed, then choose **Save** once for the whole
definition.

The **Starters** group offers complete, domain-neutral recipes:

| Starter | Fields | Card setups |
| --- | --- | --- |
| **Definition** | Term, Definition, Example, Also Ask in Reverse | Term to Definition; Definition to Term only for items with **Also Ask in Reverse** checked |
| **Worked Example** | Problem, Answer, Steps | Solve: recall the answer, then see the steps |
| **Diagram** | Diagram (Image Occlusion), Labels | Name the Part: one card per hidden region |
| **Procedure** | Procedure, Steps (one per line), Notes | Put the Steps in Order: arrange the lines |
| **Quotation** | Quote (Cloze), Author, Source | Complete the Quote: one card per blank group |
| **Listening** | Audio, Transcript, Meaning | Listen and Recall: hear the audio, then reveal the transcript |
| **Practice Ladder** | Exercise, Practice Notes; lists Key, Hand, and Tempo | Play: every key and hand from the start, with faster tempos unlocked as you play cleanly |

A starter opens an unsaved draft; nothing is added to your library until you
choose **Save**. The saved type is an independent, fully editable copy: it is
not a hidden built-in, and later changes to NeoAnki2's starters never alter it.
Starters are never added to existing libraries automatically.

Each starter is a fixed recipe. Portable decks match item types by their
schema rather than by identifiers, so an unedited copy made from the same
starter in another library is reused when you import a deck that uses it. An
edited copy is treated as its own version.

NeoAnki2 also creates ordinary Basic and Cloze starter types on first run.
Basic uses Front → Back Reveal. Cloze stores marked blanks in a Cloze field and
generates an independently scheduled card for each distinct blank group.
Starter types follow the same edit and deletion rules as custom types.
Generated Poem Line items are edited as one poem on iPhone and iPad, so changing
line order also updates the generated Card setups and their sequence together.
The Prose Deck builder includes a **Prose Unit** type with one Reveal card per
unit. Its stored order and separators reconstruct the passage in the whole-text
editor; changing a unit's cue or answer retires that card and creates a new one.

**Add Word** can create a Vocabulary Set or add an example to a matching set in
the same deck. Choose recognition, Cloze, or both for each example. Edit the
item’s **Examples** list to change sentences, sources, or which cards an
example creates. The selected Cloze blank is the production answer. Deleting a
set whose recognition card is mature keeps the word in Known Words, marked
**Kept from deleted cards**.

## Edit fields and Card setups together

An image field can hold a selected or pasted image with no description; the
image description is optional. An image-occlusion item generates study cards
from its masks or groups, so an image without masks does not yet produce cards.
See [Images and image occlusion](../content-and-media/) for attachment,
replacement, and mask-editing steps.

On Mac, Studio takes over the Item Types window while a draft is open. The
library navigator and its Done action return after Save or Cancel with the
previous item type still selected. One compact rail contains the item-type
name, **Card setups**, then **Fields**; the selected card remains visible in the
main canvas without scrolling.

Select content directly on the card to highlight it and open its contextual
controls. At the default window width, use the labeled **Inspector** button for
setup, selected-content, and Advanced settings. On a wide window, the same
inspector stays open as a trailing pane. On iPhone and iPad, select a Card setup
to push the existing stacked editor at the device's adaptive width. System Back
returns to the complete item-type draft without saving it; use the draft's
top-level **Save** or **Cancel** action when the whole definition is ready.

For each field, set:

- **Name:** nonblank and unique within the type, ignoring case.
- **Type:** Text, Rich Text, Document, Number, Checkbox, Study exercise, Audio,
  Image, Image Occlusion, GIF, Video, or Cloze. A
  [Document](../content-and-media/#documents) holds long, structured content
  such as a lesson.
- **Required:** whether every item must contain that value.

Use a Rich Text field for words with pronunciation readings. Card setups can
show the same field on either side of the card. Each item's reading appears
above its base text wherever the field is shown during study.

Add, rename, change, or remove fields in the draft. Card setup removals are
also drafts: **Undo Remove** restores the latest one until Save. The last Card
setup cannot be removed because every item type must be able to generate a
card. The built-in **Lesson** type is the one exception; see
[Use item types included with decks](#use-item-types-included-with-decks).

Save stays reachable when the draft is invalid. Choosing it explains the
problems and moves focus to the first field, Card setup, content entry, or
Advanced rule that needs attention. Cancel closes an untouched existing
definition directly. A new item type always asks before discarding its new
identity and prefilled setup; edited definitions ask when they have unsaved work.

## Fill a static layout

Choose **Prompt** for the format the learner sees. **Standard** displays the
mapped content. **Cloze** hides the selected group of blanks. **Image Occlusion**
covers the selected masks.

Choose **Response** for what the learner does. **On your own** uses **Show
Answer** and self-grading. **Type an answer** checks the mapped answer, the
selected Cloze blank, or the answer text attached to the selected image masks.
Standard prompts can also use **Choose**, **Arrange**, **Record**, or **Audio
Submission**.

Choose fields for Question and Answer in the Inspector, then fill any empty
named hole directly on the canvas: **Instruction**, **Question**, **Media**,
**Context**, and **Answer**. Use **Add content** when a filled hole needs another
entry. A source can be a compatible field or **Fixed text**, such as
“Translate:” or “Explain why:”. Source pickers are searchable when the type has
many fields.

Choose one of five code-owned layouts:

- **Focus** emphasizes one question and a compact answer.
- **Split** gives question and answer comparable space.
- **Media Aside** places visual media beside supporting text.
- **Media Hero** gives an image, GIF, or video the dominant region.
- **Action Stage** gives an interactive response room to work.

The initial recommendation is visible, but choosing another layout is sticky.
Later Question or Answer changes may produce a new recommendation; they never
silently replace your chosen layout or Learning route.

For a large text prompt that should use the available Study Stage, turn on
**Fit study area** in the Card setup's layout settings. This opt-in setting
scales the question text to fit while keeping **Show Answer** available. It
does not change the revealed answer's reading size, and existing Card setups
leave it off by default. The setting is included in sync and deck transfers.

Card setups control the content inside the Study Stage, not the surrounding
session chrome. On Mac, every layout keeps the shared scope/progress header,
its visible **End Session** control and **More** menu, a fixed response/status region, and the fixed
primary-action or grading footer, with its controls centered vertically. On
iPhone and iPad the footer is compact, like a toolbar: its background reaches
down behind the home indicator, and its buttons sit vertically centered in it,
with as much space above them as below, including the home-indicator strip.
The Study Stage reserves those regions and
its bottom padding before giving the remaining space to the static card
composition; it does not scroll the template, and scales text only when
**Fit study area** is enabled. Changing a layout
therefore cannot move session actions offscreen or embed them in the authored
card composition.

[![A fillable Card setup wireframe]({{ site.baseurl }}/assets/screenshots/template-editor.png)]({{ site.baseurl }}/assets/screenshots/template-editor.png)

A hole can contain more than one entry. Select an entry, then use the Inspector
to change its source, move it, duplicate it, or remove it; dragging is not
required. **Show Answer** switches the same canvas from question to revealed
state. Expected answers stay concealed before reveal even if an unusual older
definition placed them in another region.

Playback appears only for compatible media. Reveal and blur controls appear
for content that supports them, and Fixed text can be edited in the Inspector.

An entry can show its field's name as a small caption above the content, for
example **Meaning** above a definition. VoiceOver reads a short value together
with its caption. Card setups from a portable deck or the local API can turn
this on; the Card setup editor has no control for it yet. A deck that uses
field captions exports as portable deck version 12.
The canvas uses deterministic placeholders rather than personal item content
or media and never grades, records, or saves a response.

Older definitions may contain valid placements that do not correspond to a
named hole. They remain ordered under **Additional content** and round-trip
unchanged. Only **Move into named hole** converts one of those entries to the
current canonical placement.

## Choose an Answer method

**Add Card Setup** immediately creates a valid Basic Reveal setup. The adjacent
menu offers recipes that apply to the current fields:

- **Reverse** asks in the opposite direction.
- **Type Answer** compares typed text before self-grading.
- **Visual** uses compatible image, GIF, or video content and can be conditional.
- **Image Occlusion** starts with an Image Occlusion field and creates one
  setup for its mask groups; each generated card conceals the other groups
  while testing one group.
- **Cloze** conceals the current blank in a Cloze field.
- **Audio Submission** saves one private spoken response on this device and
  completes without grading.

The Answer method picker also supports Reveal, Type Answer, Choose, Arrange,
Record, Audio Submission, and Cloze. Choose and Arrange ordinarily use textual
answers. In a Choose setup with an image, GIF, or video in the question, a
Study Exercise can supply the answer choices. The media stays visible while
the learner selects an option. Use the [local HTTP API](../local-api/) to add
Study Exercise values.

Record is a temporary compare-and-grade exercise. During study,
learners can record an answer or choose **Reveal & Self-Grade**. Audio
Submission has no expected answer. Converting an existing setup asks before
removing its answer. If you switch back before Save, the Studio restores the
stashed answer.

## Use Advanced settings

[![Advanced Card setup settings]({{ site.baseurl }}/assets/screenshots/template-advanced.png)]({{ site.baseurl }}/assets/screenshots/template-advanced.png)

Open **Inspector → Advanced** only when a setup needs conditional generation or
an explicit learning route.

### Availability

Turn on **Availability rule** to generate the Card setup only when a selected
field is present or absent. Start with one rule. Add **All** or **Any** groups
only when several nested rules are necessary. Incomplete field references are
reported before Save. Existing legacy definitions with empty **All** or **Any**
groups are preserved exactly rather than silently normalized.

Availability is useful for optional media: for example, generate a visual card
only when an Image field is present. With no rule, the setup normally generates
for every valid item; Cloze still generates once per distinct blank group.
Daily deck limits control when generated cards can enter regular study.
An [extra study session](../studying/#study-extra-new-cards) can include cards
held back by a daily limit once the deck is caught up. Generated cards beyond
the limit are not counted as arriving tomorrow; the scope home reports only the
next study day's allowance.

### Learning route

The stored **Learning route** records input modality, output modality, and the
cognitive operation for generated cards. The Studio may recommend a route from
the current Question and Answer fields. Choose **Use recommendation** to adopt
it explicitly. Existing stored learning metadata remains authoritative until
you do.

## Handle changes safely

Image occlusion fields retain their underlying image through sync and media
cleanup. Multiple items can share that file; removing one reference leaves
the others available. If that file hasn't reached a device, the occlusion card
offers to download it from iCloud instead of showing a blank image.

Saving an item type also recomputes how its items' cards are spaced in study,
so a large type can take a moment longer to save than a single item.

Save validates the complete candidate and summarizes consequences before
changing the library:

- Removing or changing a field reports affected populated items.
- Removing a referenced field clears those draft mappings, identifies every
  affected Card setup, and requires repair before Save.
- Removing a Card setup retires only the cards generated by that setup. Cards
  from surviving setup identities keep their scheduling and review history.
- Removing an Audio Submission setup reports the persistent spoken responses
  that will be deleted and requires confirmation.

For an item type that creates cards from lists or checked fields, the
confirmation also names each card a change adds or retires and why,
for example **Cloze: cloze Group 3 removed — its schedule is deleted; recorded
reviews are kept** or **new Examples row 4 — starts as a new card**. The same
change on many items is listed once with its card count.

These checks are performed again during the single save transaction. If the
library changed since confirmation, the save stops instead of applying a stale
authorization. Existing Card setup and content identities, order, conditions,
layout, Answer method, and Learning route remain unchanged when you open and
save without editing them. For a large redesign, a
[library backup](../troubleshooting/#back-up-and-restore-your-library) keeps
every item type, Card setup, and generated card's history in one restorable file.

Item types and Card setups define both how knowledge is presented and the
stable content cohort used by automatic scheduling. Each generated card keeps
the cohort derived from its item-type and Card-setup identities even when its
item moves between decks. A cohort with too little evidence silently inherits
the global model; once its own history passes the optimizer's evidence and
safety gates, it can use personalized parameters without exposing controls or
changing existing due dates merely because the cohort was created.

Generated siblings still keep independent memory states and review histories,
but ordinary items introduce at most one new sibling per study day. A Card setup
with a practice allowance introduces up to its own allowance instead; see
[New cards from one item](#new-cards-from-one-item). All generated
cards remain saved even when only one is eligible today. Learned relatives are
spaced within the session when alternatives exist. Recognized poem and prose
builder cards retain their scheduling and use source order among eligible parts.
A card generated by a setup edit can join an open session when the app checks
for more eligible cards at the end of the queue. When you
[pick up where you left off]({{ '/user/studying/' | relative_url }}#pick-up-where-you-left-off)
after a setup edit, cards show the current content, and cards the edit retired
are left out.

An item's source is stored on the item rather than in a field, so every card
setup can keep one without a dedicated field. Card setups do not show it on
cards. Saving an item type that rewrites its items, and rebuilding a poem or
prose deck, keeps each item's source.

## Use item types included with decks

A course uses separate item types for lessons and practice. NeoAnki2 includes
a **Lesson** type with a required **Title** text field and a **Content**
Document field. It is the only item type that can have no Card setups, so its
lessons are read in the [course](../courses/) and never scheduled. Converted Japanese
Academy decks keep their own lesson and vocabulary types: the lesson's first
field is its title, and the vocabulary type generates the word-and-sentence
cards you review. Playing every recording in order is a setting of the course,
not of these item types; see [Practice audio](../courses/#practice-audio).

Custom item types belong to decks. Find them by deck path under **Included with
Decks** in Item Types. Open the deck's **Deck Settings** and, under **Item
Types**, choose **Manage Item Types** to create a type, attach an existing definition, choose a default, or remove an
attachment. Subdecks inherit their parent's choices until you turn off
**Use parent’s types**. An empty custom set uses the types available everywhere.

The Add Item picker shows this deck's types. **Use another type…** opens common
types and explicit reuse from another deck. Reuse links the same definition;
**Make an independent copy** keeps future changes separate. Type changes ask
before clearing entered content. When switching decks, you can attach the current
type and keep the draft, keep the original deck, or clear the draft and choose again.

**Available Everywhere** is a deliberately small collection, initially Basic and
Cloze. Creating a type asks where it belongs. **Make Available Everywhere** is an
explicit action; unlocking an imported definition does not change its availability.
Imported definitions start protected until you unlock or duplicate them.

A lesson item with no eligible Card setup is available in **Browse**. The
course deck's home counts the course's lessons and practice cards in **Course
progress**; lesson items never add to card counts. Which items are lessons is
stored in the course, not recognized from item type names or tags.

Existing libraries are organized automatically using imported ownership and item
usage. Types used in several decks retain one linked identity. **Needs
Organization** lists types whose scope is still undecided. You can attach them
to a deck or make them available everywhere. Items keep their generated card
identities, schedules, and review history.

Generated poem and prose decks attach their item types to the new deck. When an
equivalent definition is reused, its existing availability choices and the
learning history of existing cards are retained. Creation does not edit that
shared definition to fit the new content.

Removing an attachment changes future authoring choices. Existing items stay
editable. Moving an item preserves its type without automatically adding that
type to the destination picker. Deck deletion retains definitions used elsewhere;
orphaned definitions appear under Needs Organization.

When a type has existing cards and is linked to multiple decks, saving lists
those decks and offers an independent copy. Changes to stored field values and
card creation can also require confirmation.

Scope and editing protection sync independently from the definition. Update all
devices to this version before changing type organization; older clients do not
understand the new scope records. Portable format 7 preserves defaults and empty
inheritance overrides, and the importer continues reading supported older formats.
Imported types remain scoped to their decks.

## Repair or delete an item type

If a definition is unreadable, choose **Repair**, then **Archive Original and
Repair**. NeoAnki2 archives the damaged definition, preserves linked items, and
installs a minimal editable replacement with Front, Back, and a Basic Card
setup. Repair cannot reconstruct unreadable custom fields or setups, so inspect
the result before studying.

Delete is available only when no items use the selected editable type. The
confirmation removes the type and all of its Card setups. Included read-only
types must first be unlocked or duplicated according to the outcome you want.

A [library backup](../troubleshooting/#back-up-and-restore-your-library)
includes every item type and Card setup. Verifying it opens the embedded
library copy read-only to confirm those definitions can be restored.

When a save adds or retires cards, deck due counts refresh right away and
count new cards the same way Study admits them.

## Save a mobile Studio draft

On iPhone and iPad, Studio keeps field reordering and Card setup changes in one
draft. Open a field to move it, return to the setup, and choose **Save** only
when the complete definition is ready. **Cancel** discards the draft.

After a successful save, the saved definition is available even if refreshing
the surrounding type list fails. A refresh warning is separate from a failed
save; inspect the saved definition before trying to create or duplicate it again.

The shared editor offers Layout, Answer method, Availability, and Learning
route screens. A Media Aside layout requires a Media component; select a
compatible layout before saving if the setup contains only text. Scroll a
control fully into view before activating it, especially with large text.


## Create cards from lists

In Item Type Studio, open **Lists** and choose **Add List**. Name the list,
choose its column types, and decide whether the rows are shared across the item
type. Add shared rows in Studio. Add item-specific rows in **Add Item** or
**Edit Item**. Rows with up to three text, number, or checkbox columns edit
inline. To add many rows at once, choose **Paste Rows** and paste one row per
line, with a tab or comma between columns. The preview marks lines that can't
be added, such as a number column with text, and **Add Rows** adds only the
valid lines. Removing a list also removes it from every Card setup.

In Card Setup, use **Create cards from** to select one or more lists. With no
lists selected, the setup creates cards from the item. One list creates a card
per row. Several lists combine one row from each list. Map item fields and
columns from selected lists into the prompt or answer. If none of a selected
list's columns is on the card yet, choose **Show** *column* **in the prompt**.
The **Preview** line counts the cards a setup creates, such as **252 cards · 36
tracks · 36 available · 216 locked**, with sample rows. Use **Filters** to
require checked columns, and use **Availability** to require other mapped
content. The card changes preview shows what will be kept, added, or retired.
**Start new cards suspended** applies to cards created after the setting changes.
Unsuspend a batch from browse mode with **Organize ▸ Unsuspend**. Tags belong to
the item, not its item type, so editing an item type never changes tags.

### Practice the 12 major scales

1. Create an item type with a **Scale** text field for the prompt and a
   **Practice notes** text field for what to check after playing.
2. Add four shared lists with one column each. For **Tempos**, use numbers
   60, 72, 84, 96, and 108. For **Hands**, use Left, Right, and Both. For
   **Dynamics**, use Piano, Mezzo forte, and Forte. For **Rhythms**, use Even,
   Long–short, and Short–long.
3. Set one Card Setup to **Standard** and **On your own**. Select the four lists
   under **Create cards from**. Map **Scale** as the prompt, the selected
   columns as supporting content, and **Practice notes** as the answer.
4. Create one item for each major key. Each item produces 135 combinations,
   for 1,620 cards across 12 keys. To introduce faster tempos only as you earn
   them, mark **Tempos** as **Progression**; see
   [Unlock stages with Progression](#unlock-stages-with-progression).
5. Play what the prompt asks for, use **Show Answer** to check your practice
   notes, and grade the attempt. Each combination has its own FSRS schedule.

### Unlock stages with Progression

Each list under **Create cards from** has a role. **Variation**, the default,
makes every row available from the start. **Progression** makes one selected
list's rows ordered stages that unlock through performance, in row order. A
Card setup can have one Progression list.

Each combination of variation rows forms a track, such as **C major · Right
hand**. Every track starts at its first eligible stage; later stages are
**Locked** until earned. Each variation list either **Advances separately**,
the default, so each of its rows has its own track, or **Shares progress**, so
one unlock applies to every row of that list. If Hand shares progress, the
tracks are the keys, and unlocking C major at 63 BPM unlocks it for every hand.

The setup shows the rule as **Unlock next stage: Easy or two clean
performances in a row**:

- **Easy** on a stage unlocks the next stage right away.
- **Good** is a clean performance. Two in a row unlock the next stage, whether
  they come on the same day or weeks apart. **Hard** or **Again** restarts the
  count.
- **Clean attempt** is your short description of a clean performance, such as
  correct notes at a steady pulse. Study shows it with **Good**.

Unlocked stages stay in rotation on their own schedules. **Again** on a stage
pauses further unlocks above it in that track. Two clean performances in a row
on the card that got Again resume the track. A lapse in one track never affects
another. Changing a list's role uses the card changes preview: cards, their
identities, and review history stay the same, and only availability changes.

An item's **Progression** section shows each track's ladder with a text state
for every stage, such as **In rotation**, **Unlocked**, or **Locked**, and
which stage to qualify at next.

### New cards from one item

**New cards from one item** sets how many new cards a Card setup introduces
from one item per study day:

| Option | Behavior |
| --- | --- |
| **One per study day** | The default. The setup follows the shared rule for cards from one item. |
| **Up to N per study day** | A practice allowance of up to N new cards from one item per study day. Set N with **Cards per study day**, from 1 to 999. |
| **Deck limit only** | A practice allowance without an item cap. Only the deck's daily limit applies. |

With a practice allowance, the setup's cards for one item form their own
group. Reviews earlier in the day and due learned cards don't hold back its new
cards, and its reviews don't hold back other Card setups of the same item. Only
cards graded for the first time today count toward the allowance; undoing that
grade restores the slot. The deck's daily new-card limit still applies. When
more cards are waiting than the allowance admits, first stages that have not
started enter first, in list order, followed by unlocked stages in the order
they were unlocked. Locked stages are never introduced and never hold back
another card.

Enabling **Progression** on a **One per study day** setup switches it to
**Up to 6 per study day**. You can change the number or pick another option.
With **One per study day**, an earned stage still unlocks but enters on a later
study day. Context Example, vocabulary, and course cards keep their shared
rule, and Poem Line and Prose Unit works keep source order. A device running an
earlier version of NeoAnki2 applies **One per study day**, so it can introduce
fewer practice cards but never more. Saving the item type on such a device
removes these settings, so update every device before relying on them.
Portable decks that use progression or a
practice allowance export as portable deck version 13.

### Start from the Practice Ladder

The **Practice Ladder** starter sets this up. Its fields are **Exercise** and
**Practice Notes**. Its lists are **Key** with the 12 major keys, **Hand** with
**Right hand**, **Left hand**, and **Hands together**, and **Tempo** with 60,
63, 66, 69, 72, 76, and 80 BPM. Key and Hand are variations that advance
separately, Tempo is the Progression, and the setup uses **Up to 6 per study
day**. One item yields 252 cards in 36 tracks: 36 first stages available and
216 locked.
