---
title: Chrome companion
description: Read with vocabulary highlights, mark known words, and turn web-page text into NeoAnki2 study cards.
audience: user
nav_order: 11
parent: User Guide
permalink: /user/chrome-companion/
---

# Chrome companion

The optional NeoAnki2 Companion extension saves selected text as a card
through the [local automation API](../local-api/): a Basic card from the
popup, or a card from any card setup with text fields in the
[Card Creator](#create-cards-in-context). Suggestions come from an
offline vocabulary pack already installed in NeoAnki2. You can edit or supply
the answer yourself.

## Install from a checkout

1. In Chrome, enter `chrome://extensions` and enable **Developer mode**.
2. Choose **Load unpacked** and select `Extensions/Chrome` inside your NeoAnki2
   checkout. Keep that directory at a stable location.
3. Pin **NeoAnki2 Companion** using Chrome's Extensions menu.
4. Keep NeoAnki2 running and enable **Settings → Local API → Enable local
   automation API**.
5. In the extension's **Settings**, check the port (default `8766`) and choose
   **Connect**. Approve **NeoAnki2 Chrome Companion** in NeoAnki2. Keep the
   extension settings tab open until it says it is connected.
6. Choose a local vocabulary pack, or **None** for manual answers.

Reading Mode, One-Click meanings, and **Estimate my level** need a NeoAnki2
version with Reading analysis: the app segments the page, looks up words, and
places your level, and the extension only shows the results. With an older
app the companion says "Update NeoAnki2 to use Reading Mode"; saving cards
from the popup still works.

One-Click and the Card Creator look a word up in the page's language. When a
page declares none, they use the Reading Mode language you last chose, then
the language of the selected vocabulary pack, or the only language your
installed packs cover. If none of these settles a language, the card is
created without an automatic meaning.

This is a local unpacked extension, not a Store download. After updating the
checkout, choose **Reload** for the extension on `chrome://extensions`. Moving
its folder may require pairing again.

## Save selected text

Highlight a word or phrase and click the extension's toolbar icon. Review Front
and Back, choose an existing deck or Unassigned, and choose **Save card**. The
extension remembers the last deck and keeps the page's title and link as the
item's source rather than adding them to Back.

A single exact dictionary match fills Back automatically. Multiple matches or
prefix matches appear as choices. Suggestions never overwrite your edited
answer; clear Back first to use another suggestion. Missing dictionaries or
unmatched phrases still allow manual answers.

Selectable YouTube transcript text works with this same flow. Automatic caption
capture, AI generation, audio, and bulk imports are outside this version.

## Create cards in context

The Card Creator opens on the page you're reading, so you don't have to leave
it. Select a word, phrase, or passage, then use one of these:

- **Alt+Shift+A** or **Create card from selection** in the companion popup
  opens the creator, filled in and ready to edit.
- **Alt+Shift+S** creates the card right away with your remembered choices
  (One-Click).

Change either shortcut on `chrome://extensions/shortcuts`.

The creator fills four parts:

- **Selection**: the text you selected.
- **Sentence**: the sentence around the selection, when it differs from it.
  It stays empty for text selected inside a text box.
- **Meaning**: a dictionary meaning from your selected pack, for selections
  of up to four words.
- **Notes**: empty, for anything you want to add.

Choose a **Deck**, a **Card setup**, and comma-separated **Tags**, then choose
**Create card** or press Command-Return (Ctrl+Enter). Escape closes the
creator without saving.

**Fields** chooses which field of the card setup each part fills. For Basic,
Selection fills Front and Meaning fills Back. Choose a field for Sentence or
Notes to include them; parts that share a field are separated by a blank line.
The extension remembers these choices for each card setup. It also remembers
the deck and card setup for each page language, so Spanish and English pages
keep their own decks. A page language you haven't used yet starts with the
last deck and card setup you chose.

To use the same choices on every page, open the companion's Settings and go to
**Card Creator defaults**. There you can pin a **Deck** (including
Unassigned), a **Card setup**, and **Default tags**, then choose **Save
defaults**. Pinned choices override what the creator remembers for each page
language, and new cards start with the default tags. You can still change
them for a single card. To go back to remembering, choose **Remember the last
one used**, clear the tags, and save. If a pinned deck or card setup is
deleted in NeoAnki2, the creator goes back to your remembered choice if it
still exists, otherwise to Unassigned and Basic, and Settings tells you.

Each card keeps its page as its source: the title, link, the text you
selected, and about 32 characters on either side so the passage can be found
again. See [Keep an item's source](../authoring-items/#keep-an-items-source).

After a card is created, a confirmation names its deck:

- **Edit** reopens it in the creator and saves your changes to the same
  item. Its cards, review history, and source are kept. Edit can't change the
  card setup. If the item changes in NeoAnki2 while you're editing it, saving
  stops and asks you to edit it again, so neither change is lost silently.
- **Undo** deletes the new item.

The confirmation disappears after about 12 seconds. Edit and Undo work only
for cards created in this Chrome session; use the item editor in NeoAnki2 for
anything else. Editing a card doesn't change the deck or fields the creator
remembers.

If a similar item already exists, the creator says "Possible duplicate" when
it opens and whenever you change Selection, and One-Click says it in the
confirmation. You can
still create the card. Later fixes use the normal item editor in NeoAnki2.

One-Click opens the creator instead when nothing is selected or a required
field would be empty.

### If a card doesn't finish saving

If NeoAnki2 stops responding or the response is lost, the creator keeps the
card in Chrome and offers **Retry**. Retry sends the same request again, so
it never creates a second item. The unfinished card survives closing the tab
and restarting Chrome: the next time you open the creator on any page, it
offers Retry for that card first, naming the page it came from, before you
start another. Retry is refused if you have since reconnected with a
different port or pairing. Choose **Discard** only after checking NeoAnki2,
because the card may already be saved.

If NeoAnki2 isn't running when you open the creator, it says it can't reach
NeoAnki2 and saves nothing.

## Use Reading Mode

Open the companion on a web page, expand **Reading Mode**, and choose your
learning language and the language you want to use for meanings. Select
**Start Reading Mode**. Underlines show what you still need:

- Dotted: words you haven't assessed yet.
- Dashed: words you marked as not known.
- Solid: words you're studying, after the first review of one of their cards.

A new card set leaves its word dashed until you review one of its cards. A
card made with **Create card** doesn't change a word's underline or status;
use **Create card set** for that.

Known words, ignored words, and numbers appear as ordinary text. The badge in
the corner shows how much of the page you know, such as
"Reading · Ukrainian · 82% known · 14 new". Ignored words and numbers don't
count. Reading Mode stays on as you follow links on the same site in this tab.
Use **Stop** to remove the highlights.

Click an underlined word or select a phrase to open its panel. It shows the
word's status (Known, Learning, Not known, Unassessed, or Ignored), why a word
is known (marked by you, from reviews, or kept from deleted cards), and
**Cloze recall** once you can produce the word. Known and ignored words open
with Option-click (Alt-click), so an ordinary click still selects text.

The definition appears in the panel. Reading Mode checks the selected pack
first, then tries other installed packs for the learning language when it needs
a definition in your chosen meaning language. A word with no entry of its own,
such as *looked* or *лісу*, shows the meaning of its dictionary form, and a
word written without stress marks still finds an entry stored with them. Notes
such as "genitive of …" are hidden when the pack has a real meaning, and so are
letters of the alphabet ("the 1st letter of the Roman alphabet"). The
selected definition fills
**Meaning** in the card set and serves as the Cloze hint.

In English, the panel and One-Click start with the meaning people use most. For
*come*, *see*, *have*, and *do* that is the verb, not a rarer noun. A common
form of another word starts with that word: *am* and *are* show *be*, *fell*
shows *fall*, and *said* shows *say*. A capital letter at the start of a
sentence doesn't change the word: *He* is the pronoun, not helium, and *Do* is
not a doctor's degree. A lowercase word that the pack lists only with capitals
is treated as having no entry: *windows* shows the meaning of *window*, and
*it* is not taken for the acronym *IT*. A capitalized word that is always
written so, such as *Mr* or *Christmas*, keeps its meaning at the start of a
sentence too. Function words such as *a*, *he*, *it*, *will*, and *cannot* show
a short note instead, because an English WordNet pack covers little of their
use. You can still choose one of those
meanings, and One-Click leaves Meaning empty for them. For words such as *as*,
*up*, and *like*, the panel shows the meaning with a note that the dictionary
covers only some of the word's uses. Capitals keep their meaning: *IT* is
information technology, and *May* inside a sentence is the month. For
the best results, rebuild an English WordNet pack with the current tools: it
then ranks meanings by how often each is used. Older packs still work and rank
by the number of meanings.

For Ukrainian definitions and literary examples, install the СУМ-11 examples
pack in NeoAnki2 and select it in the companion’s **Settings**. If the local
dictionary has no result, enter a meaning yourself.

- **I know this** marks the word known while reading. **Remove from Known**
  marks it not known again.
- **Ignore** hides names, brands, and loanwords from underlines and from the
  coverage count.
- **Use review history** clears your choice and lets your reviews decide.
- **Undo** reverses your last change in the panel.
- **Create card** opens the [Card Creator](#create-cards-in-context) on the
  page, filled with the word as Selection, its sentence, and the chosen
  meaning. The card keeps the page as its source.
- **Create card set** uses the selected word and its sentence to make one
  meaning-recall card and one Cloze card for producing the word. Review the
  meaning and Cloze preview before saving. You can choose a dictionary example
  for Cloze, or use one for both cards when the page has no usable sentence.
  The saved set includes the sources used. The Deck field remembers your last
  choice for each learning language, including **Unassigned**.

These choices apply to the word as a whole. When the dictionary offers several
meanings, choose one only for **Create card** or **Create card set**. If you
don't choose one, **Create card** looks up Meaning in your selected pack.

### Mark the rest of a page as known

After you've opened the words you don't know, choose **Mark the rest as known**
in the badge. The panel shows the count and a scrollable list of every word it
will mark. It skips words you opened on this page, words you're studying, and
words you already marked not known or ignored. Choose **× (Ignore)** beside a
word to save it as ignored when you choose **Apply changes**. Choose **↶ (Keep)**
to put it back among the words to mark known. **Undo** reverses the whole batch.

### Dictionary forms

Reading Mode recognizes other forms of a word you know. If you know *книжка*,
then *книжку* on a page counts as known too. It uses the selected pack's forms
when that pack covers the page language, and otherwise another installed pack
for that language. On English pages it also recognizes regular inflections of
words you know: plurals, *-ed*, *-ing*, comparatives, possessives, and
contractions such as *you're* and *don't*. An English word a pack lists under
several dictionary forms, such as *said*, counts as known when you know one of
them and none is marked **Not known**. The English rules also read *women* as
*woman*, *died* as *die*, and *cannot* as *can*.

A hyphenated English word is one word when the dictionary knows it, under any
spelling: *door-nail* is *doornail*, *to-morrow* is *tomorrow*, and
*rabbit-hole* is *rabbit hole*. Until the pack answers, and for words it doesn't
know, such as *whisk-tailed*, the parts count separately. Old spellings that
Wiktionary marks archaic, such as *develope* or *chuse*, count as their modern
word in an English WordNet pack built with the current tools.

On Japanese pages, a conjugated verb or adjective is one word. For example,
*食べました* and *云った* are each underlined once. Each counts as known when you
know its dictionary form, *食べる* or *云う*, and the panel shows that form's
meaning. Compounds in the dictionary, such as *下人*, also stay whole.
Particles such as *は*, *の*, and *を* are not underlined or counted. This
needs a Japanese pack with parts of speech, such as JMdict. Until the pack
answers, or without one, Japanese text shows the smaller pieces the browser
splits it into. On a long page, the text on screen is joined first, paragraph by
paragraph from the top, even when you open the page scrolled down, and the rest
of the page follows. The page keeps scrolling while it is joined; a screen full
of dense text takes a few seconds on a busy computer.

A Japanese word written in kana can belong to several dictionary words: *ある*
is *有る* or *或る*, and *なって* is *成る*, *鳴る*, or *生る*. Reading Mode uses
the likeliest one, which the pack lists first. *ある* counts as known when you
know *有る*, unless you marked one of its other dictionary forms **Not known**.
A Japanese word you mark is saved with that dictionary form, and the panel
shows its meaning first. A pack built with JMdict's priority tags orders these
words by how common they are. Older JMdict packs, built without them, use only
its other notes, such as "usually written in kana", and often choose a rarer
word; rebuild such a pack for better results.

On Ukrainian pages, a case form such as *лісі*, *руками*, or *мене* counts as
known when you know its dictionary form: *ліс*, *рука*, or *я*. A word that
can belong to two different words, such as *лиса* (*лис* "fox" or *лисий*
"bald"), counts as known only when you know both. Older spellings in classic
texts are read as their modern spelling when the pack has no entry for them as
written: *осїннї* counts as *осінній*, *кровъю* as *кров*, and *памятках* as
*пам'ятка*. For the best results, rebuild a Ukrainian Kaikki pack with the
current tools; older packs still work but leave more case forms unrecognized.

In every language, dictionary forms come only from the pack's entries in the
page language, written in the same alphabet as the word. A Latin word on a
Ukrainian page, such as *ja*, is not taken for a Ukrainian word, and the panel
does not offer *я* for it. A name or abbreviation, such as *Мен* (Maine), is
not used as the dictionary form when a lowercase one matches too, except on
German and Luxembourgish pages, where nouns are capitalized. The panel still
lists its meaning, after the lowercase word's. A few names whose spelling is
also a form of a common word, such as *Київ* (a form of *кий*), count as that
word.

Words you mark are saved with their dictionary form when the packs agree on
exactly one, or for Japanese, with the likeliest one. Without a pack for the
language, only the same spelling matches, apart from English inflections.

In every language, a word with no entry of its own and no English base, such
as a Ukrainian case form that a pack lists only under its dictionary form, shows
the meanings of the dictionary forms the packs list for it. It is saved with a
dictionary form only when there is exactly one.

### Estimate your level

In extension **Settings**, **Estimate my level** shows 20 sample words from
each frequency band of your pack: the most common 1,000 words, then 1,001–3,000,
3,001–5,000, and 5,001–10,000. Tick the words you know. If you know at least
80% of the samples in the first bands, choose **Mark the top N words as known**.
Words that already have a status and sample words you left unticked are skipped.
**Undo** reverses the step.

### When NeoAnki2 isn't running

Reading Mode asks NeoAnki2 about each part of the page as you scroll to it. If
NeoAnki2 is closed, the badge says "NeoAnki2 is not running — showing words
already read": underlines already on the page stay, and the rest of the page
and any changes wait until NeoAnki2 is running again.

If you paired the companion before Reading Mode was added, reconnect in
**Settings** and approve Known Words access in NeoAnki2. If the companion says
"Update NeoAnki2 to use Reading Mode", the app is older than the extension; update NeoAnki2, then start Reading Mode or open **Settings**
again.

## Recover an unfinished card

Closing the popup preserves your draft. **Use selection** starts over with the
current selection after confirming that the draft can be discarded.

If a save loses its connection, **Retry save** repeats the same request safely.
The fields remain locked until it is resolved or you discard the draft. A card
may already have been saved even if its response was lost; check NeoAnki2 before
discarding an unresolved draft or changing the connection.

If access was revoked, open extension Settings and connect again. If NeoAnki2
is unreachable, keep it running, enable Local API, and check that both port
settings agree. If Basic is missing or incompatible, create or repair a Basic item type with Front and Back
text fields and unconditional reveal card in NeoAnki2; the extension does not
change your card setups.

## Permissions and data

The extension reads selected text, the sentence around it, and the page's
title, link, and language only when you invoke it, and uses IPv4 loopback
(`127.0.0.1`) for the NeoAnki2 API. All dictionary lookups use installed packs
through this local connection.
It requests `library.read`, `items.write`, and
`vocabulary.read`. Reading Mode and **Estimate my level** also use
`known-words.read` and `known-words.write`. Reading Mode sends the text of the
page parts it underlines to NeoAnki2 on this Mac, never elsewhere, and keeps no
copy of your known words in Chrome. The token and unfinished draft are stored
locally in Chrome, with access
restricted to trusted extension contexts, rather than Chrome sync. The Card
Creator stores its unfinished cards and remembered choices the same way. The
panel on the page never receives the token. The creator uses the existing
`activeTab`, `scripting`, and `storage` permissions; its keyboard shortcuts add
none.
Cards saved into NeoAnki2 follow the app's sync settings.

Use **Disconnect** in extension Settings while NeoAnki2 is reachable to revoke
the client, or revoke it directly from NeoAnki2's Local API settings.

**Related:** [Local API](../local-api/) · [Author items](../authoring-items/)
