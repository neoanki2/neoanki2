---
title: Authoring items
description: Create, edit, move, and delete structured study items without losing track of their generated cards.
audience: user
nav_order: 3
parent: User Guide
---

# Authoring items

After a successful save, a refresh or device-update warning does not mean the
item must be saved again. Refresh the library first. Selection moves preserve
content edits made after selection, and reject the entire move if any selected
item changed its deck assignment. Item detail can show a maturity warning while
keeping its fields available.

Updated apps retain content-free statistical evidence when an item or generated
card is removed. Explicit undo excludes a review; deleting content preserves
completed activity under **Statistics**. No card text, submitted answers, or
recordings are copied into this evidence. See [Statistics](../statistics/).

Deleting an item also preserves its recorded learning time under **Deleted
Content** in All Decks. Moving an item transfers its previous time to the current
deck, and regenerating its cards preserves that history. Time spent authoring or
editing is excluded. See [Learning time](../learning-time/).

An item stores one structured fact or prompt. Its item type determines the
fields you fill in and the Card setups that generate study cards.

While you add an item, a **Possible duplicate** notice appears when an item of
the same type already has the same first field, ignoring case, accents, and
spacing. Open the listed item to compare, or save anyway; see
[Possible duplicates](../library-and-decks/#possible-duplicates).
Search and duplicate checks read a rebuildable index on this device that is never synchronized.
A saved item appears in every open item list, including a list that was opening
at the moment you saved.

With [iCloud sync](../sync-reminders-widgets/) enabled, a committed save starts
syncing within a short upload window. Another active device refreshes its loaded
Browse rows when the change arrives, even while attachments are still downloading.
Offline edits remain queued locally. Browse refreshes saved items against your
current search text and sort order.

Moving an item also moves its generated cards on other devices once the item
change arrives. Later scheduling updates preserve that deck assignment and the
cards' review history.

Upgrading NeoAnki2 keeps every item, card, and review in your library. Each
version upgrades libraries from any public release since August 2026 in place.

Saving an item also refreshes the sibling and ordered-work links that spread
related cards apart in study. NeoAnki2 derives those links on each device and
refreshes only the items you changed, so a save stays quick in a large library.
Which [progression stages](../item-types-and-templates/#unlock-stages-with-progression)
are unlocked is also derived on each device, by replaying the item's reviews
that haven't been undone. Nothing extra is stored, so undo and sync can't leave
a stage unlocked without the reviews that earned it, and a stage with its own
reviews always stays unlocked.

## Known Words and vocabulary card sets

Open **Library → Known Words**. The **Learning language** menu lists languages
with at least one **Known**, **Learning**, or **Not known** word. Known Words
tracks each language separately and lists each dictionary headword once.
A saved dictionary form or an unambiguous match in an installed pack can group
forms such as *пагорків* and *пагорок*. You can find the row by searching either
its headword or a saved form. On Mac, open the filter menu to switch between
**Known**, **Learning**, **Not known**, and **Ignored**. The menu counts headwords
for the selected language. The first time a language opens, NeoAnki2 looks up
dictionary forms in the installed packs and remembers them on this device, so
the list opens quickly afterwards. Reading Mode reuses the same word states
until you change a word or study its cards. NeoAnki2 itself reads the page text
Reading Mode sends it: it splits the words, finds their dictionary forms in your
installed packs, and decides each word's state, so the browser and the app always
agree. On a video's subtitle line, the same states decide what a hover does:
resting the pointer on a word you don't know yet pauses the video, while Known and
Ignored words pause it only with Option/Alt held. The pause still comes when
Reading Mode redraws the line under a resting pointer. On English pages it also treats
regular inflections of a word, such as plurals, *-ed*, *-ing*, comparatives, and
possessives, as Known or Learning when the base word is; the Known Words list
itself still shows only the forms you saved. Lookups match a word with or without
stress marks and with any of the apostrophe spellings ’, ʼ, and ', so *лісу* finds
the pack's *лі́су*. Dictionary forms come only from the pack's own language and
alphabet, so a Russian entry or a Latin transliteration never makes a word known.
Known Words and the Reading Mode word panel use the same alphabet rule, so a
fullwidth Latin word such as *ＤＮＡ* counts as Latin in both.
When a word has no form as written, Ukrainian also tries the modern spelling of
older texts, so *осїннї* counts with *осінній*, and a loanword they wrote with *и*,
such as *економика*, counts with *економіка*.

### Set your languages once

In **Known Words**, choose **Languages** to list the languages you're
learning, each with the language you want its meanings in, such as
*Japanese → English* or *Ukrainian → English*. Choose **Add Language Pair**,
pick **I'm learning** and **Meanings in**, and remove a pair with its **−**
button. A language has at most
one pair; changes save as you make them. Once you have pairs, **Add Word**
offers only the languages you're learning and starts with the meaning language
of the word's pair. Before you set pairs, it offers the languages that already
have words in Known Words. Choose **Edit Language Pairs…** at the end of its
**Learning language** menu to add another language.
[Chrome Reading Mode](../chrome-companion/#use-reading-mode) picks the pair for
the page's language, so it doesn't ask either. With iCloud sync on, your pairs
reach your other devices with your known words: set them once on any device.
If two devices change them before syncing, the later change wins.

Use **Add Word** to choose a language and **Mark Known** to record a word or
phrase you already understand. You can also mark words while you read in
[Chrome Reading Mode](../chrome-companion/#use-reading-mode), and
[mine a sentence](../chrome-companion/#mine-a-sentence) there to create the same
meaning and Cloze card set as **Create Cards** below, with the page as its
source. A sentence edited only in case, spacing, or punctuation still keeps the
page as its source. On YouTube, Reading Mode reads the video's subtitles, checks
upcoming lines ahead of time so their words show their state as each line
appears, and a
[sentence mined from a video](../chrome-companion/#mine-sentences-from-youtube-videos)
also keeps its screenshot, its audio, and the moment it was said. The video
plays on while the cards finish saving, and a failed save can be retried
without recording the phrase again. Its card
sentence is the whole sentence from the video's captions, even across several
subtitle lines, and its audio is that sentence, with a moment of lead-in, not the
laughter or music around it. Its word shows as **Not known** until you review one of its cards, just
as it does here. On a page, though, unreviewed cards never hide a form you
already know: if you mined *spoke* the noun but know *speak*, *spoke* still
reads as known through *speak*, unless you mark *spoke* **Not known**. With
iCloud sync on, a word you mark is sent to your other devices right away.

Choose **Create Cards** in **Add Word** to practice a term in context. Give it a short
meaning and a sentence containing the term. **Understand in context** asks
what the highlighted term means. **Complete the sentence** hides the exact
occurrence from the sentence with a native Cloze blank. Recall the missing form
aloud or type it to compare, then choose your grade. Both cards have their own
review schedules.

Words can become **Known · From reviews** after spaced, successful meaning
recall. **Cloze recall** reflects production separately. Known words from
deleted card sets stay known and show **Kept from deleted cards**.
Course recognition cards saved as Vocabulary Sets, such as those in a
converted Japanese Academy deck, contribute to **Japanese**. Unreviewed course words start in **Not known**. The first
review, including **Again**, moves a word to **Learning**. Successful spaced
reviews can move it to **Known**.

Choose **Known**, **Learning**, **Not known**, or **Ignored** above the list to
see each group. Open a word's actions to correct it: **I Know This**, **Remove
from Known**, or **Ignore** for names, brands, and loanwords you don't want
highlighted while reading. **Use Review History** discards your judgment and
returns the word to the automatic estimate. **Undo** reverses the last change.

**I Know This** marks the word itself, so it counts as known in every meaning.
A card set still practices the meaning you gave it.

Use **Word List → Import Word List…** to add a text, CSV, or TSV file with one
word or phrase per line, or **Paste Word List…** to paste one. Choose the
language in the import sheet. The preview shows how many words will be marked
known and which lines were skipped. A CSV or TSV file with a header row can
also set `judgment`, `sense`, and `lemma` columns.
After importing, choose **Undo** to reverse the whole import. **Export Word
List…** saves the selected language as a CSV file you can import again.

For Vocabulary Sets with examples, **Add Word** can create a set or append to
a matching set in the same deck. A set saved with a screenshot or sentence
audio, such as one mined from a video, belongs to its one sentence, so
**Add Word** creates a new set instead of appending to it. Choose
Recognition, Cloze, or both for the example. Edit its **Examples** list to update the sentence or its card choices.
Each generated card retains its schedule when its row and blank group are kept.

## Add an item

1. Select the destination deck if you want the new item preassigned there.
2. Choose **Add Item** in the empty state or toolbar, choose **File ▸ New Item**,
   or press Command-N.
3. Choose a **Deck** or **Unassigned**.
4. Choose from this deck’s item types. Use **Use another type…** to attach a
   common type, link one from another deck, or create a type for this deck.
5. Complete the required fields.
6. Choose **Save** or press Return when Save is enabled.

After saving, the deck overview includes the cards generated by the item.
An item can generate several cards or, for a course lesson, none.
A new item's cards count as new until first graded; when the deck's daily limit
is already used, they can enter the next study day's allowance, which the scope
home reports as **Up to N new cards tomorrow.**

[![The Add Item form]({{ site.baseurl }}/assets/screenshots/item-add.png)]({{ site.baseurl }}/assets/screenshots/item-add.png)

The first text-capable field receives keyboard focus. Tab and Shift-Tab move
between controls. A manual item-type change that would clear entered content
asks for confirmation. Empty drafts resolve the destination deck's types. If
a populated draft's type is unavailable in another deck, choose **Attach Type
and Keep Content**, **Keep Original Deck**, or explicitly clear the content.

The selected item type is fixed when the item is created. The current UI
cannot change an existing item's type later. To use a different type, create a
new item and delete the old one after checking the result.

## Learn a word or phrase in context

Choose **Create → Add Word** on iPhone or iPad, or **File → Add Word…** on
Mac. Inside a deck, **Add Word** starts with that deck as the destination.
Otherwise it picks the deck you last added cards to in the word's learning
language, so English, Ukrainian, and Japanese words can each keep their own deck,
and switching the learning language switches to that language's deck. Adding to
another deck makes it that language's new choice; each device remembers it per
library. From **Known Words → Add Word**, choose **Create Cards**.

1. Enter a word or phrase. Press Return or choose **Find Examples** to search
   installed packs. Add Word selects the first meaning in Reading Mode’s
   dictionary order for an empty draft. You can choose another meaning or
   example. For instance, *wherefore* lists “why” before the noun in *the whys
   and wherefores*. The updated Ukrainian СУМ-11 pack includes literary
   quotations and citations.
2. Check the sentence and meaning. **Preview** shows the sentence with the
   word in bold; that is what the cloze card blanks.
3. Choose **Cards** (both, recognition only, or cloze only) and a deck, then
   choose **Add Cards**.

The sentence may use another form of the word or separate a phrase's words:
*took* for *take*, *took her coat off* for *take off*, *rufe … an* for
*anrufen*. Forms come from Apple's lemmatizer and installed dictionary packs,
and placeholders such as *sth*, *one's*, or *[object]* stand for the
sentence's own words. When the sentence uses another form, or the word is not
found, **Form in sentence** appears: type the words the sentence uses, with …
between separated parts, such as *took … off*. The set keeps the word or
phrase as you entered it.

The sentence is optional. Without one, the phrase stands alone, which suits
phrases that are sentences by themselves, such as *ごちそうさまでした*. The
recognition card then shows the phrase, and the cloze card asks for it from
its meaning.

A cloze card must not show its answer elsewhere. When the sentence uses the
word twice or the meaning contains it, a short note says so; choose
**Recognition** to keep the sentence anyway.

### Build vocabulary from a passage

On Mac, choose **File → Build Deck → Vocabulary from Text**. On iPhone or
iPad, open **Create → Build Deck → Vocabulary from Text**. Pick the learning
and meaning languages, paste a book passage or subtitles, and choose
**Find Words**. A source title is optional. Subtitle timestamps are removed.
When the subtitles do not give a clear sentence, the builder uses up to four
words on each side of the target as context.

Known and ignored words stay out of the preview. Select the words you want
to study and open a word to see its original sentence and dictionary meaning.
The preview shows up to 100 suggestions. New words with meanings start
selected. Words you are already studying or that need a meaning are available
to select individually.
English suggestions keep ordinary combinations such as *window seat* as
separate words and can group dictionary phrasal verbs such as *call off*.
The builder also filters English names it recognizes, including repeated
mentions it can link to a person named earlier or later in the passage.
Each suggestion starts with the dictionary’s top-ranked meaning. In the word
details, open the meaning menu to choose another dictionary meaning or enter a
custom one. The available examples follow the selected dictionary meaning.

Choose **I Know This** or **Ignore** beside any word to update Known Words
immediately. Either action removes the row and updates the card count. Use
**Undo** above the footer to restore the previous judgment and checkbox state.
Unchecking a word skips it for the current deck.

Each included example makes a recognition card. **Add Cloze cards** starts
on and also adds a Cloze card whenever the sentence and meaning support it.
The preview shows the total before you create a new deck or add to an
existing one.

Definitions and example sentences vary by dictionary meaning. When the
dictionary translates an example, such as JMdict's English for a Japanese
sentence, the translation appears beside it in the example list and below the
chosen example. If your
dictionaries have no example for the selected meaning, enter a sentence
yourself or choose **Generate Example**. NeoAnki uses on-device Apple
Intelligence where available. Builds configured with the online provider can
enable **Cloudflare Workers AI** in Settings. On Mac, use **Integrations**.
On iPhone or iPad, use **Example Generation**. The online provider sends the
word or phrase, meaning, and language only when you request an example.
Review the draft before saving. The selected source is saved with the item.

Existing **Context Example** items remain editable and studyable. In a
Vocabulary Set, edit the source text in **Examples**. Its recording and
provenance stay with the item, and its cards continue to follow the
[related-card scheduling rules](../studying/#study-queue-order).

## Create image occlusion items

Choose the **Image Occlusion** starter in Item Types, then create an item of
that type. Its focused image editor supports drawing and grouping rectangular
masks, both masking modes, and card previews. See [Image occlusion](content-and-media.md#image-occlusion)
for the complete authoring workflow.

## Meet validation requirements

Fields marked **(optional)** may be left empty. All other fields are required,
and whitespace-only text does not count as content. Save remains disabled
until the visible required content is present.

Additional content rules are checked when needed:

- A required number must parse as a numeric value.
- A populated cloze field needs text, at least one valid marked blank, and a
  cue for each blank. Vocabulary Sets use the definition as the cue.
- Each gap in a grammar exercise needs a cue, marked correction text, or a
  word bank. An article gap can use `article` as its cue even when the answer is
  to leave the gap empty.
- Image, GIF, and image occlusion descriptions are optional; adding one supplies
  a more informative accessibility label.
- A required media field needs an attached file of its declared kind.
- Tags are trimmed, normalized, deduplicated in their original order, and
  limited to 256 non-empty values of at most 1,024 UTF-8 bytes each.

If saving fails, the form remains open and displays an error. Correct the
field and save again.

## Add tags

Every item has an optional **Tags** section below its fields. Type a tag and
press Return, or type several separated by commas. As you type, existing tags
from your library are suggested; choose one to reuse its exact spelling. Click a
tag token to remove it. Tags are kept when you change the item type of a new
item, and editing an item never changes cards or scheduling because of its tags.

To tag many items at once, or to rename, merge, or remove a tag everywhere, see
[Organize items in bulk](../library-and-decks/#organize-items-in-bulk) and
[Manage tags](../library-and-decks/#manage-tags).

## Use text and rich text

Text-capable fields provide a native editor and formatting toolbar. Select
text, then toggle **Bold**, **Italic**, **Underline**, **Strikethrough**,
**Highlight**, or **Code**. The **More Formatting** menu adds superscript,
subscript, small/default/large text, adaptive system colors, links, and
**Clear Formatting**. A plain Text field stores ordinary text when no
formatting is used and preserves semantic rich spans when formatting is
applied; a Rich Text field always stores rich spans.

To add furigana, select the base text on one line and choose **Add Reading**.
On Mac, open **More Formatting**. On iPhone or iPad, use the text selection menu
in a Rich Text field. Select an annotated word to edit or remove its reading.
The reading appears above the base text while studying and travels with the
item through sync and portable deck export.

[![Rich-text formatting while authoring]({{ site.baseurl }}/assets/screenshots/item-rich-text.png)]({{ site.baseurl }}/assets/screenshots/item-rich-text.png)

Formatting is native data, not HTML or CSS. See [Content and
media](../content-and-media/) for number, cloze, and media procedures.

## Cancel or discard

Discarding a draft attachment keeps the same image if a saved item uses it,
including an item received through sync.

While adding a new item, **Cancel** immediately closes the form and discards
the unsaved item.

While editing an existing item:

- **Cancel** closes immediately if nothing changed.
- If fields changed, NeoAnki2 asks **Discard item changes?**
- Choose **Keep Editing** to return to the form.
- Choose **Discard Changes** to restore the saved item and close the editor.

Saving closes the form and refreshes the current library scope. On iPhone and
iPad, local due counts update separately from the broader library and maturity
summary, so those later updates do not hold the Study action.

## Add a word quickly

Open **Add Word**, then choose **Use Custom Item Type…** to map dictionary
content into a deck's existing item type. The form carries over the word and
selected deck. If you leave the deck unassigned, the last dictionary–deck pair
is restored.

1. Choose a deck and an installed dictionary, then type or paste a word or phrase.
   Dictionaries are listed with the language they teach and the language of
   their meanings, such as "Japanese → English". On first use, the app picks one
   that matches your Known Words language pair.
2. On first use of a pair, choose **Set Up**. Select one of this deck’s item types and
   choose the content for each field: typed word, dictionary headword/form,
   pronunciation text/audio, meaning, example, example translation, or content
   you enter yourself. A later field whose name contains "translation" starts as
   the example translation.
   Look up a word first to see actual examples and supplied pronunciation variants.
3. Save the setup. A unique relevant match prepares the fields automatically;
   choose the relevant entry, meaning, or pronunciation when several are supplied.
   Entries spelled as you typed come in the Reading Mode word panel's order, its
   first meaning first. Without one, entries that start with what you typed are
   listed in dictionary order.
4. Edit the prepared fields or fill required content, then choose **Add**.
   Optional fields are under **More details**. The sheet stays open with an empty
   word input so you can add another word; choose **Done** to finish.

The app remembers each dictionary–deck combination separately on this device.
Choosing a deck restores its last dictionary; choosing a dictionary keeps the
current destination deck. Renames preserve the setup. Deleted or changed fields
require reviewing the mappings. Edits to one word do not alter the saved setup.

For example, a pronunciation field can receive just the dictionary’s stressed
spelling or IPA rather than a complete dictionary entry. Meaning and example
fields receive their selected content separately. An example translation field
receives the translation of the example the Example field shows, once one is
chosen. Required fields still need
values; the app does not invent missing meanings, examples, or pronunciations.

Lookup uses installed dictionaries and works offline. Import a dictionary from
the capture sheet if needed, or use **Enter Manually** when no suitable entry is
available. On Mac, arrow keys navigate matches, Return chooses a highlighted
match, **Command-Return** adds a valid word, and Escape requests closing the sheet.

## Fill fields from a dictionary

Choose **Add Word → Use Custom Item Type…** to set up an installed
dictionary and a deck's item type, then map dictionary content
to its fields. The app remembers that setup for the dictionary–deck pair.
Standard **Add Item** uses the selected type's fields directly and has no
dictionary lookup section. See [Add a word quickly](#add-a-word-quickly) and
[item types](../item-types-and-templates/#choose-an-answer-method).

## Open item detail

Select an item row to open its detail view.

[![An item's detail view]({{ site.baseurl }}/assets/screenshots/item-detail.png)]({{ site.baseurl }}/assets/screenshots/item-detail.png)

The preview displays non-empty fields in item-type order. The first two fields
receive prompt-and-answer emphasis; later fields include their field names.
On iPhone and iPad, field names label the reading sections.
Below the preview, NeoAnki2 shows the generated card count, item type, and
each card's maturity status. These statuses describe long-term recall and do
not reveal a card's answer before study.

If a Card setup uses [Progression](../item-types-and-templates/#unlock-stages-with-progression),
a **Progression** section lists each track, such as **C major · Right hand**,
with its current stage first. Expand a track to see every stage with a text
state: **In rotation · next review** *date*, **Unlocked · available now**,
**Unlocked · waiting for a slot**, **Locked · qualify at 63 BPM**, **Locked ·
pending recovery at 60 BPM**, or **Locked**. Items with more than two tracks
start collapsed.

Use the Deck menu here to move the item immediately. Deck assignment is not
part of the edit sheet.

## Edit an item

Edit a course lesson from its item detail in the Library, like any other
item. Its place in the course and the cards it introduces are stored in the
deck's [course](../courses/), not in the item's tags, so editing its text or
tags doesn't change the course order. Keep lessons in the course's deck or its
subdecks: a lesson moved to another deck no longer opens when you study the
course's deck. A lesson's
[Document](../content-and-media/#documents) field opens in the block editor.

1. Open item detail.
2. Choose **Edit**.
3. Change field content.
4. Choose **Save**.

A card you are reviewing can be corrected without leaving the session; see [Fix
a card during a session](../studying/#fix-a-card-during-a-session).

Editing an item generated by the Poem builder opens **Edit Poem** instead of the
single-item form. Edit the canonical poem source, keeping the same nonblank line
count and using blank lines only for stanza boundaries. Choose **Preview
Changes** to inspect every prompt, answer, and stanza-spacing update, then
**Save Changes** to apply the coordinated repair atomically across the deck.
The preview also reports inconsistent stored context that the save will repair.
Changing the poem's line count is not supported yet.

For a generated **Prose Unit** item, **Edit Card** opens the whole passage.
Review the updated cues before saving. You may insert, remove, or revise units;
cards with unchanged cues and answers keep their review history. New or changed
units receive new cards, and unused cards are retired. The editor keeps
manually adjusted boundaries in paragraphs whose text did not change.

For other item types, editing preserves the item's type, tags, and untouched
field values, including formatting and language metadata. On Mac, use the
item detail's Deck menu to move the item; on iPhone and iPad, the ordinary
editor also offers a Deck picker. The item type stays fixed. Generated cards
are reconciled: cards whose generation conditions or cloze groups still exist
preserve their identity and history, while cards that no longer generate are
deleted. Recreating removed content later creates a new, never-reviewed card.
After saving, the detail preview and library row update.

Before you save, **Card changes** names every card the edit adds or retires and
why. Edits that only add cards show the same short notice. For example:

- **Cloze: new cloze Group 3 — starts as a new card.**
- **Cloze: cloze Group 2 removed — its schedule is deleted; recorded reviews are kept.**
- **Card: new Examples row Le chat dort — starts as a new card.**
- **Play: 84 BPM · 36 cards — new Tempo row; they start as new cards.**
- **Definition to Term: its creation condition is now met — starts as a new card.**

Edits that keep every card, such as fixing a typo in an answer, show nothing
here and keep each card's schedule. Item types with list-based card creation
also preview the generated cards, and still ask you to confirm before retiring
any card. A list row is named by its first value; a number is followed by its
column name, such as **84 BPM**. Several cards from the same row are grouped
with a count.

Save shows progress while storing the change and prevents a second submission.
A successful save can finish before counts, badges, reminders, or widgets
refresh. A refresh warning does not mean the stored edit failed; reopen the
item to inspect the saved content instead of creating another copy.

## Keep an item's source

An item can record where its content came from. The source is stored on the
item, not in a field. It holds the page or document title, an http or https
link, the original excerpt, and the excerpt's position: the surrounding text
on a page, a page number, or a time in a recording. Sources never change
which cards an item creates or how they are scheduled.

Item detail shows the source under the item's content on Mac, iPhone, and
iPad: the title, which opens the link in your browser, the site, the quoted
excerpt, any page or time, and when it was saved. Only http and https links
open. A time in a YouTube video or a linked audio or video file shows as
**Open at 1:23**, which opens the video at that moment.

Editing an item's fields keeps its source. To remove it, choose **Remove
Source** in item detail and confirm. The item's fields and cards stay the same,
and the removal syncs to your other devices.

A source title can contain at most 1,000 characters, a link at most 2,048 bytes, and an excerpt at most 10,000 characters.
Text kept around an excerpt to find it again is limited to 256 characters on each side.

## Delete an item

1. Open item detail.
2. Choose **Delete**.
3. Confirm with **Delete Item**.

The confirmation states how many generated study cards will also be removed.
Deleting an item removes the item and its generated cards; it cannot be undone.
Append-only review logs are retained when items or cards are deleted, for
history integrity, but no longer belong to an active card. Historical assignment snapshots keep retained outcomes attributable to their original
item type and Card setup cohort after deletion. Outcomes that were not undone
can therefore still contribute to global and attributable cohort optimization.
Database migrations and performance indexes do not change this retention rule. An
explicit **Reset All Progress** action in Deck Settings starts a new scheduling
history origin for the selected deck subtree. Earlier immutable review evidence
is retained for audit and sync integrity but is excluded from replay, previews,
and future optimizer input after that origin, including after the original card
or item is deleted.
The deck-order migration only adds a persistent sibling position used by the
sidebar. It does not rewrite items, cards, or append-only review outcomes.
The course migration in schema 43 moves `neoanki:lesson-read` tags into
separate [lesson progress](../courses/) and stores each converted course on its
deck. It removes only those tags, keeps each item's modification time, and
does not rewrite cards or review outcomes. Deleting a lesson item deletes its
reading progress.
Local API token verifiers are stored outside the library database and its snapshots,
so restoring library content does not authorize an API client.
Choosing **Mark Selected OK** in the repeated-lapse Browse filter does not edit
the item or rewrite its review history. It stores only an acknowledgement of
each affected card's current lapse count; a later lapse makes the item need
attention again, and resetting progress clears the acknowledgement.
The one-shot template-definition migration likewise preserves item, card,
review-log, saved-response, and media identities; it changes only the item type's
validated composition definition and its derived revision records.
Daily new-card introductions are reconstructed from retained first-review
evidence when upgrading an older library. This restores the consumed
allowance without creating new reviews or changing card maturity. New synced
reviews carry the original introduction deck and study day; deleting or moving
an item does not rewrite that historical quota context.

Media no longer referenced by any item is eligible for cleanup. Choose
**Cancel** to keep the item.

Deleting a deck is broader, not gentler: it deletes the deck's subdecks and every
item inside them too. See [Delete a
deck](../library-and-decks/#delete-a-deck).

Custom item type setup offers **Use another type…** for explicit reuse. An existing
pair mapping remains readable if its type is later detached from the deck;
detaching does not rewrite stored field mappings or existing words.
