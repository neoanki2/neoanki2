---
title: Chrome companion
description: Read web pages in the language you're learning with vocabulary highlights, mark known words, and mine sentences into NeoAnki2 cards.
audience: user
nav_order: 11
parent: User Guide
permalink: /user/chrome-companion/
---

# Chrome companion

The optional NeoAnki2 Companion extension adds **Reading Mode** to Chrome.
It underlines the words on a page that you don't know yet. Click one to see
its meaning, mark it known, or **mine its sentence**: the word and the
sentence it appears in become a meaning card and a Cloze card in NeoAnki2,
with the page as their source. On a YouTube video, Reading Mode reads the
video's subtitles the same way, and a sentence mined there also keeps the
video's frame, the sentence's audio, and the moment it was said. The extension talks only to NeoAnki2 on this
Mac, through the [local automation API](../local-api/), and uses the offline
vocabulary packs installed there.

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
6. Optionally, choose a **Preferred vocabulary pack**. Each pack is listed with
   the language it teaches and the language of its meanings (`ja → en`).
   Reading Mode asks it first, and asks other installed packs when it needs to.
   **Let NeoAnki2 choose** leaves the choice to the app, which prefers a pack
   that matches your language pair, such as Japanese with English meanings.

Reading Mode needs a NeoAnki2 version with Reading analysis: the app segments
the page and looks up words, and the extension only shows the results. With an
older app the companion says "Update NeoAnki2 to use Reading Mode".

This is a local unpacked extension, not a Store download. After updating the
checkout, choose **Reload** for the extension on `chrome://extensions`. Moving
its folder may require pairing again.

## Use Reading Mode

First set your languages once in NeoAnki2's
[**Known Words → Languages**](../authoring-items/#set-your-languages-once), such as
*Japanese → English*. Then open a web page, click the companion's toolbar icon,
and choose **Start reading**. The popup asks no questions: it reads the page's
language as Chrome detects it from the text (then as the page declares it) and
shows the pair it will use, such as **Japanese → English**.

If the page's language isn't one of your pairs, or Chrome can't tell, the popup
lists your pairs instead; choose one to read the page as that language. Without
any pairs, Reading Mode reads the page's language with meanings in Chrome's
language and suggests setting your languages in NeoAnki2. Underlines show what
you still need, in one line style with two colors:

- A strong red: words you haven't learned yet. These are words you haven't
  assessed, and words you marked as not known that have no cards.
- A fainter red, closer to the page's background: words that have cards,
  whether or not you've reviewed them yet, and other forms of a word you're
  studying, such as *ran* when you mined *run*. A word you mine from the page
  changes to this color.

The panel still names each word's status. When Chrome uses forced colors, as
in Windows high-contrast mode, the page can't choose colors, so words with
cards keep a different line style instead.

Known words, ignored words, and numbers appear as ordinary text. The badge in
the corner shows how much of the page you know, such as
"Reading · Ukrainian · 82% known · 14 new". Ignored words and numbers don't
count. Reading Mode stays on as you follow links on the same site in this tab.
Use **Stop** in the badge, or **Stop reading** in the popup, to remove the
highlights.

Click an underlined word or select a phrase to open its panel. Its buttons
come first, right under the word, and stay in place while the definition and
details load below them. The panel shows the word's status (Known, Learning, Not known, Unassessed, or Ignored), why a word
is known (marked by you, from reviews, kept from deleted cards, or through its
dictionary form), and **Cloze recall** once you can produce the word. NeoAnki2
decides the status, so the panel and the underline on the page always agree. Known and ignored words open
with Option-click (Alt-click), so an ordinary click still selects text.

The definition appears in the panel. Reading Mode checks the selected pack
first, then tries other installed packs for the learning language when it needs
a definition in your chosen meaning language. A word with no entry of its own,
such as *looked* or *лісу*, shows the meaning of its dictionary form, and a
word written without stress marks still finds an entry stored with them. Notes
such as "genitive of …" are hidden when the pack has a real meaning, and so are
letters of the alphabet ("the 1st letter of the Roman alphabet"). The
selected definition fills **Meaning** when you mine the sentence and serves
as the Cloze hint.

In English, the panel starts with the meaning people use most. For
*come*, *see*, *have*, and *do* that is the verb, not a rarer noun. A common
form of another word starts with that word: *am* and *are* show *be*, *fell*
shows *fall*, and *said* shows *say*. A capital letter at the start of a
sentence doesn't change the word: *He* is the pronoun, not helium, and *Do* is
not a doctor's degree. A lowercase word that the pack lists only with capitals
is treated as having no entry: *windows* shows the meaning of *window*, and
*it* is not taken for the acronym *IT*. A capitalized word that is always
written so, such as *Mr* or *Christmas*, keeps its meaning at the start of a
sentence too. Function words such as *a*, *he*, *it*, *will*, and *cannot* show
a short note instead, because an English dictionary covers little of their
use. You can still choose one of those meanings. For words such as *as*,
*up*, and *like*, the panel shows the meaning with a note that the dictionary
covers only some of the word's uses. Capitals keep their meaning: *IT* is
information technology, and *May* inside a sentence is the month. The
NeoAnki English Dictionary ranks meanings by how often each is used, so
*wherefore* starts with "why"; packs without usage counts rank by the number
of meanings. The **Create Cards** sheet in NeoAnki2 lists meanings in the same
order, so a word's first meaning is the same in both places.

For Ukrainian definitions, stress, and literary examples, install the NeoAnki
Ukrainian Dictionary in NeoAnki2 and select it in the companion’s **Settings**.
If the local dictionary has no result, enter a meaning yourself.

- **I know this** marks the word known while reading and closes the panel at
  once. **Remove from Known** marks it not known again and closes the panel
  too. A message in the corner confirms the change and offers **Undo** for a
  few seconds, or says so if NeoAnki2 couldn't save it.
- **Ignore** hides names, brands, and loanwords from underlines and from the
  coverage count.
- **Use review history** clears your choice and lets your reviews decide.
- **Undo** reverses your last change in the panel (Ignore or Use review
  history).
These choices apply to the word as a whole.

### Mine a sentence

**Mine sentence** in the word panel turns the word and its sentence into one
meaning-recall card and one Cloze card for producing the word. The composer
shows the **Example sentence** from the page with a **Cloze preview** under
it, the **Meaning** (the panel's definition, which you can edit), the
**Deck**, and the language of the meaning. Choose **Save cards** to add them.

When the dictionary has an example of its own, you can choose it for the
Cloze card, or for both cards when the page has no usable sentence. NeoAnki2
offers only examples it can turn into a Cloze card (the word appears once, with
other words beside it) and leaves out the page's own sentence. The saved
set names its sources: the page's title and link when its sentence is used,
and the dictionary for its examples. When the page's sentence is used, the
item also keeps the page as its
[source](../authoring-items/#keep-an-items-source), with the sentence and the
text around it, so item detail shows where you read it. The Deck field
remembers your last choice for each learning language, including
**Unassigned**.

When the dictionary offers several meanings, the panel starts on the first
one, and you can choose another before mining the sentence. For common function
words, and for a word whose only match differs in capitalization, nothing is
chosen until you pick a meaning.

### Mine sentences from YouTube videos

Start Reading Mode on a YouTube video page (`youtube.com/watch` or
`/shorts`). Reading Mode replaces YouTube's captions with its own subtitle
line over the video, built by NeoAnki2 from the video's captions in your
learning language. Human captions are used before automatic ones. Each line is
one phrase, grouped at pauses, speaker changes, and sentence ends, and it stays
until the phrase has been said. During an ad the line waits for the video, and
YouTube's own captions stay visible until Reading Mode's subtitles are ready.
Words on the line are underlined like words on a page. Reading Mode analyzes
upcoming phrases ahead of time, so their underlines usually appear with the
words. A word whose state isn't known yet shows **Checking…** in its panel. **‹** and **›** move to the
previous and next phrase, and **↺** replays the current one.

Rest the pointer on a word you don't know yet for a moment to pause the video. Moving away
resumes it, and moving into the word's panel keeps it paused. Click a word to
open its panel; the video stays paused until you close the panel. If you play,
pause, or seek the video yourself meanwhile, Reading Mode leaves playback to you.
While you type in the panel, YouTube's keyboard shortcuts stay off, so a space
or a letter goes into the text instead of controlling the video.
**Mine sentence** uses the whole sentence the word belongs to, even when it
began on an earlier subtitle line. **Screenshot and audio** is on by default.
When you save, the companion plays the sentence once to record its audio and
takes the frame halfway through it, then returns the video to where it was and
lets it play on. When a caption holds more than one sentence and the video
doesn't time its words, the clip covers that whole caption, and the panel says
so. A sentence longer than the 28-second recording limit records the subtitle
line on screen instead. The cards finish saving in the background, and the
message in the corner says **Saving…** until they're in NeoAnki2. If saving fails, it
says why and offers **Retry**, which saves the same cards without recording
again. Turn off **Screenshot and audio** to save at once, with the moment the
sentence starts but no recording. If NeoAnki2 or the companion's connection can't
accept media, the option is off and says why. NeoAnki2 stores the audio as an `.m4a` file and the frame as a JPEG. The
set's source is the video's link with the moment the sentence starts, so item
detail offers **Open at 1:23**. The recognition card shows the screenshot and
plays the audio when you tap it. The Cloze card plays the audio only with the
answer, because the audio would say the missing word.

If the video doesn't allow its audio or frame to be captured, the set is saved
without them, with a notice. A companion paired before video mining asks you to
reconnect in **Settings** to approve media uploads. If a video has no captions
in your learning language, the subtitle line says so. Live streams aren't
supported yet. The panel isn't shown in full-screen video; leave full screen to
mine a sentence. On a YouTube video, Reading Mode reads only the subtitle line,
not the rest of the page.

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

Cards you haven't reviewed yet don't make a word you know read as not known.
If you mined *spoke* the noun but know *speak*, *spoke* on a page counts as
known until you review those cards or mark *spoke* **Not known**. This applies
in every language: a word you mined counts as known, or as learning, when its
dictionary forms would make it so.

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

### When NeoAnki2 isn't running

Reading Mode asks NeoAnki2 about each part of the page as you scroll to it. If
NeoAnki2 is closed, the badge says "NeoAnki2 is not running — showing words
already read": underlines already on the page stay, and the rest of the page
and any changes wait until NeoAnki2 is running again.

If the companion says "Update NeoAnki2 to mine sentences from videos", update
NeoAnki2 to use the subtitle line.

If you paired the companion before Reading Mode was added, reconnect in
**Settings** and approve Known Words access in NeoAnki2. If the companion says
"Update NeoAnki2 to use Reading Mode", the app is older than the extension;
update NeoAnki2, then start Reading Mode or open **Settings** again.

If access was revoked, the popup says so and offers **Open Settings**; connect
again there. If NeoAnki2 is unreachable, keep it running, enable Local API,
and check that both port settings agree and that no other program on this Mac
is already listening on that port; only one program can use a port at a time.

## Permissions and data

The extension uses `activeTab`, `scripting`, and `storage`, plus IPv4 loopback
(`127.0.0.1`) for the NeoAnki2 API. It reads a page only after you start
Reading Mode in that tab. Reading Mode sends the text of the page parts it
underlines to NeoAnki2 on this Mac, never elsewhere, and keeps no copy of your
known words in Chrome. All dictionary lookups use installed packs through this
local connection. On a YouTube video, it reads the caption tracks the player
already offers and sends them only to NeoAnki2. It records audio and takes a
frame only when you save a sentence with **Screenshot and audio**, and only
for that phrase. The recording goes only to NeoAnki2.

Pairing requests `library.read` (for the deck list), `items.write` (to save
mined cards), `vocabulary.read` (for meanings), `media.write` (for a video's
screenshot and audio), and `known-words.read` and
`known-words.write` (for underlines and your choices). The token is stored
locally in Chrome, with access restricted to trusted extension contexts,
rather than Chrome sync. The panel on the page never receives the token.
Cards saved into NeoAnki2 follow the app's sync settings.

Use **Disconnect** in extension Settings while NeoAnki2 is reachable to revoke
the client, or revoke it directly from NeoAnki2's Local API settings.

**Related:** [Local API](../local-api/) · [Author items](../authoring-items/)
