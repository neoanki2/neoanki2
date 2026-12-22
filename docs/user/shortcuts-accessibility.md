---
title: Shortcuts and accessibility
description: Use NeoAnki2 by keyboard and distinguish automated accessibility coverage from unverified behavior.
audience: user
nav_order: 9
parent: User Guide
---

# Shortcuts and accessibility

While you type an answer on iPhone or iPad, the card's question stays visible
and readable above the field, so VoiceOver and larger text sizes still reach it.
After checking a typed answer, the submitted and expected answers stay visible
and the software keyboard dismisses. Explanations appear only when opened.
Library recovery messages identify unavailable maturity or an incomplete device
update without replacing usable item fields and study controls.

Statistics uses shared native filters, Swift Charts selection, exact-value
data tables, and CSV export on Mac, iPhone, and iPad. Its layout adapts to width
and Dynamic Type. Chart selection reserves its detail space so hovering does
not shift the charts below it. Learning-time durations are reported under Activity. The study timer runs automatically and has no pause or resume button.
Save errors and retry actions remain available on completion and totals screens.
These are implemented semantics, not a claim of live assistive-technology verification.
See [Statistics](../statistics/) and [Learning time](../learning-time/).

NeoAnki2 uses standard macOS menus, controls, focus behavior, and semantic
system colors. Menu items are disabled when their action is unsafe—for example,
imports are disabled during study and portable export requires a selected
deck.

## Accessibility evidence and limits

Current automated tests verify specific behavior, not general accessibility
conformance:

- routing logic produces announcements and answer/error focus targets, and
  suppresses only consecutive duplicate announcements;
- concealed content policies cover every content/reveal combination without
  putting hidden answer text in accessibility labels;
- Reduce Motion suppresses time-based audio/video autoplay and GIF animation;
- optional image and GIF descriptions provide meaningful VoiceOver labels;
- each document callout kind has its own icon, color, and spoken name, and
  readings shown on request toggle per word and follow **Show all readings**;
- study tests check the action behind selected keys, without pressing them:
  Space to reveal, `3` to grade Good, Command-Z to undo, Right Arrow to
  self-grade, and Command-Down Arrow during arrange;
- every Mac menu shortcut is checked against its documented key and against
  collisions with another command or a standard macOS shortcut; and
- the shared colors' text meets WCAG AA contrast (4.5:1) in light and dark
  appearance, with and without Increase Contrast, and shared controls reserve
  the minimum touch target.

The test suite does **not** run the apps, a live VoiceOver session, or the
platform accessibility audits. It does not verify spoken output or focus
movement end to end, audit every screen at every text size, measure the
contrast of rendered screens, or establish WCAG conformance. Full keyboard traversal, Voice
Control, Switch Control, Zoom, and localization with assistive technology are
also unverified as complete user journeys.

The sections below document behavior implemented in current source. Treat
anything outside the tested list above as implemented but not independently
verified with its assistive technology. If you depend on one of those paths,
test the current development build and [report a minimal, privacy-redacted
issue](../support/#report-an-issue-safely).

## Menus

The app adds these commands to the standard macOS menu bar.

### File

- **New Item** — **Command-N** — adds an item to the selected scope.
- **Add Word…** — **Command-Shift-N** — opens the word composer for the selected
  deck. Choose **Find Examples** for a meaning-recall and Cloze pair. Under
  **Use Custom Item Type…**, arrow keys navigate dictionary matches, Return
  selects one, and **Command-Return** adds a valid word without closing the sheet.
- **Import…** opens a JSON or CSV file.
- **Import Deck…** opens a `.neodeck` file. You can also double-click the file
  in Finder and confirm the import.
- **Export Deck…** exports the selected real deck as `.neodeck`.
- **Build Deck…** opens the catalog containing Poem Deck, Prose Deck, and
  Vocabulary from Text.
- **Back Up Library…**, **Verify Backup…**, and **Restore from Backup…** open
  the Library Backup sheet. They are unavailable during a study session, and
  restore asks you to turn off iCloud sync first.

There is no **New Window** or **New Tab**; NeoAnki2 has one library. Create decks
with the controls in the sidebar.

### Library

- **Browse Items** — **Command-Option-B**
- **Show / Hide Answer Column** — **Command-Option-A** (browse mode only)
- **Review Affected Items** on the scope home opens the same keyboard-navigable
  Browse table filtered to repeatedly forgotten cards' source items.
- Select one or more rows and choose **Mark Selected OK** to remove reviewed
  warnings without editing their items. The action is disabled with no
  selection, is also available from the row context menu, and each item returns
  after another lapse.
- **Show All Items** clears that filter.
- **Vocabulary Packs…** lists installed packs, imports local `.neovocab` directories, and downloads ready-made packs through **Download Packs…**.
- **Item Types…** — **Command-Shift-T**

### Study

- **Start Study** — **Command-Shift-S**. [Infinite Study](../studying/#infinite-study) has no
  shortcut; VoiceOver reads its button as **Infinite Study** on the scope
  home, and its waiting screen as **Waiting for the Next Card** with a
  **Leave** button.
- **End Session**
- **Edit Card…** — **Command-E** — opens the current card's item editor.
- **Continue** — **Space** before reveal; **Return** also activates the
  in-view default action.
- **Grade: Again** — **1**
- **Grade: Hard** — **2**
- **Grade: Good** — **3** or **Space** after reveal
- **Grade: Easy** — **4**
- **Undo Last Grade** — **Command-Z**; repeat for earlier grades
- **Change Last Grade** replaces the newest grade with another rating.
- **Study Day Settings…** sets when a new study day begins.

Commands become available only in the relevant state. Grades are disabled until
the answer is revealed, and every study command is disabled while the card
editor is open. In the **Study Extra Cards** picker on Mac, type a batch size
or use the stepper, then press Return to start the session.
The Prose Deck preview presents each cue and answer in reading order and uses
labeled **Split here** and **Join with next unit** buttons for boundary edits.

Inside a session, the header keeps **Skip** and **End Session** visible beside a
labeled **More** menu for **Edit Card** and **Grade Help**. A saved grade and its
**Undo** and **Change** actions appear in that same header row. The primary action or
grading footer remains fixed with bottom clearance, and the Mac window stays
within the visible screen so its controls are not clipped on short displays.
On Record and Audio Submission cards, that footer also owns the recording
workflow: its primary action changes from **Start Recording** to **Stop
Recording**, then to **Reveal & Compare** or **Save & Complete**. Playback,
replacement, and draft deletion move into the adjacent **Recording** menu once
they are relevant, so a second primary action is not stranded at the lower edge
of the card content.

## Keyboard shortcuts by task

### Library and editors

- **Command-N:** add an item from the library view.
- **Command-Shift-S:** start studying when the selected scope has due cards.
- **Command-Option-B:** open browse mode for the selected scope.
- **Command-Option-A:** show or hide the Answer column while browsing.
- **Command-Shift-T:** open the alphabetical Item Types catalog.
- In Studio, tab to a card entry, select it, and use **Move → Earlier** or
  **Later**. **Order** also exposes entries that are hidden on the current
  sample card.
- **Escape:** clear a nonempty Browse search; press again to leave Browse.
  This also removes the search's filter chips.
- **Filter** in the Browse toolbar adds tag, item type, deck, and state filters.
  VoiceOver reads each chip, for example "Tag: verbs" or "Not Suspended", with
  separate buttons to switch it between including and excluding and to remove it.
- **Previous Page / Next Page:** move through Browse results when more than 500
  items match. The footer also exposes the visible item range and page number.
- **Return:** activate the default save, create, import, check, or reveal action
  in the current sheet or editor.
- **Escape:** cancel a sheet/editor or close Item Types with **Done**.

Text fields keep normal typing and editing commands. Study shortcuts are
available when their action is valid and text entry does not have focus, so
typing a number into an answer does not grade the card. A Type card's answer
field is focused as the card appears; while it is empty, Space, Right Arrow,
Command-E, and Escape keep their study actions, and until you type in it,
Command-Z still undoes the last grade. The field is not focused after reveal,
so the grade keys work. On Mac, that field shows focus with an accent-colored
border instead of the system focus ring; its background and resting border use
semantic system colors, so they follow Light, Dark, and Increased Contrast.

### Study

In a course lesson, the title heading introduces the lesson's content.
**Continue** stays in the study footer, and Return activates it on Mac once
the lesson is ready. In a strict course, **Skip** is unavailable for the new
cards a lesson introduces.

- **Space** or **Return:** reveal the answer or run the current interaction's
  primary check action. Choice cards have no check step, so these keys do
  nothing there until reveal. After reveal, **Space** grades Good.
- **Right Arrow:** reveal without automatic checking and self-grade on typed,
  choice, record, and arrange cards. The same action is in **More → Reveal &
  Self-Grade** on Mac. Stop an active recording before using it.
- **1–4:** select Again, Hard, Good, or Easy after reveal. With Fail / Pass
  grades enabled, **1** selects Fail (Again) and **2** selects Pass (Good).
  Before reveal, the same number keys choose and check a multiple-choice
  option, and **0** chooses **I don’t know**.
- **Command-E:** edit the item behind the current card, then **Return** to save
  or **Escape** to cancel.
- **Command-Z:** undo the most recent grade when undo is available. Repeat to
  undo earlier grades of the session in order.
- **Return** on the Mac completion screen activates **Done**.
- **Escape:** end the session immediately.
- **Command-R:** start, stop, or redo a recording on Record and Audio
  Submission cards.
- **Command-P:** play or stop the current study recording.
- **Command-1** through **Command-9:** select one of the first nine items on an
  arrange card.
- **Command-Up Arrow / Command-Down Arrow:** move the selected arrange item.

On a record card, stop the recording before **Reveal & Compare** becomes
available in the footer. Use the adjacent **Recording** menu to play or replace
your recording before reveal. After reveal, **Play My Recording** remains
available beside the written answer. A separate reference-audio control appears
only when the card contains real answer audio. If it does not, NeoAnki2 says
that no reference audio is available; it does not synthesize a voice from the
answer text. Audio Submission cards use the same footer position, but replace
**Reveal & Compare** with **Save & Complete** because they are completed without
answer reveal or grading.

Related-card spacing uses the same session order for keyboard, touch, and
VoiceOver review. Poetry and prose parts already eligible for a session follow
source order, including when a New part precedes a learned part. Skip defers a
part to a later pass; failed recalls return in an ordered repair pass. The app
keeps the displayed card fixed while preparing the rest of the session.
After the last grade, any newly due cards appear with the usual prompt and
answer controls.

Card Setup exposes **Prompt**, **Response**, and **Create cards from** as
separate controls. In a generated card preview, use **Next Card** to move
between variants and **Show Answer** to inspect the answer.

## VoiceOver and focus

Rows combine their important text into one useful VoiceOver label: deck rows
include counts, item rows include title, summary, card count, and item type, and
study progress is labeled as progress. Choice and arrange controls announce
their position and selected state. **Try a Sample Deck** carries a hint that it
creates a removable practice deck and starts studying it. Each item type
starter in the **New Item Type** menu exposes its summary as a hint. Each
**Card changes** line names the card, the reason, and what happens to its
schedule.

In Infinite Study, VoiceOver reads the earned stars as one progress label,
such as “2 of 3 stars toward a new card.” When a card is introduced, that
label becomes **New card**.

A missing attachment is announced with its status, such as downloading from
iCloud, and its download action is a labeled button. In **Sync Issues**, each
issue reads its title, explanation, and next step before its actions; technical
details stay collapsed until you open them.

In item editors, each tag token is a button labeled “Remove tag” with its name,
and each suggestion is labeled “Add tag” with its name. The Mac browse table's
Tags column reads “No tags” when an item has none. The bulk-action result and
its **Undo** button appear above the item list as ordinary text and a button.

On deck overviews, VoiceOver reads the total and the labeled card counts
together, including **waiting** and **locked** practice cards. After a practice
grade, VoiceOver announces the confirmation, such as "C major · Right hand · 63
BPM unlocked. Available this session." The confirmation appears over the top of
the card without moving the prompt, answer field, or grade buttons, and it
closes after a few seconds or when you activate it. Each stage in an item's
**Progression** section has a text state, so the ladder doesn't depend on
color. The breakdown reflows into a column when space is limited.
On **All Decks** on Mac, the **Today by deck** list gives each deck's study time
and reviewed card count in text. The same values are represented in the two
pie charts above the list.

The active study stage follows the preset's semantic region order and omits
concealed answer regions from VoiceOver until reveal. Its fixed regions reserve
space for response and status content before the stable grading footer; the
stage does not scroll or scale.
For Focus compositions, reveal preserves the authored order: the original
question remains first, the expected answer follows immediately, and
supplemental answer details remain last. VoiceOver focus still moves to the
newly revealed answer.

Scheduling maintenance has no user-facing status or actions. The Study Day
rollover control remains readable with Dynamic Type.

Parent deck selection and disclosure remain separate actions. Activating the
row selects that deck's scope without expanding it; use the disclosure triangle
to show or hide its children. A unit test verifies both actions.

Pointer users can drag the small reorder handle beside a deck without changing
the row selection. Each deck row also exposes accessibility actions for moving
it up or down, moving it out one level, moving it to the top level, or placing
it inside another eligible deck. The same operations are available from the
row's **Move** context menu when dragging is inconvenient.

NeoAnki2 also routes important changes to accessibility focus:

- revealing an answer announces **Answer revealed** and moves focus to the
  answer;
- saving a grade exposes its rating and **Undo** together in the session header;
- recording failures announce the recording error and focus its message; and
- error banners announce **Error** plus the message and receive focus.

Consecutive duplicate announcements are suppressed. Hidden or blurred answer
media is announced as concealed rather than exposing its description early.

In documents, such as course lessons, headings and table header cells are
announced as headings. Each callout's icon is announced by its kind: **Note**,
**Tip**, **Warning**, **Correct example**, or **Incorrect example**, so the
meaning doesn't depend on color. A collapsible section is a disclosure control
that starts closed. A card component that shows its field name as a caption
reads a short value together with it, such as "Meaning, apple"; for media and
documents, the caption is announced as a heading before the content.

A reading shown on request isn't spoken while it is hidden; VoiceOver reads
the base text. Text with such readings offers the **Show Readings** and **Hide
Readings** actions, which show or hide all of its readings at once. Tapping or
clicking a word shows or hides only that word's reading. With **Show all
readings** on, every reading is shown and spoken. Hidden readings are marked by
a dotted underline, and their space is reserved, so showing one doesn't move
the text.
Use **More ▸ Grade Help** in a study session for the meaning of each grade
and a compact shortcut reminder.

## Text size, contrast, and color

The interface uses semantic macOS text styles and preferred AppKit fonts, so it
responds to the user's text-size and Dynamic Type settings. Study prompts,
answers, editor text, captions, and empty states preserve their hierarchy as
the preferred size changes. An empty state without a message reads only its
title to VoiceOver. On iPhone and iPad, Home has no navigation title; VoiceOver
users reach it through the selected **Home** tab or sidebar item.

Colors come from system window, control, accent, highlight, and status colors,
including Light, Dark, and Increased Contrast variants. Errors use an icon,
the word **Error** in their accessibility label, and text—not red alone.
Selected choice and arrange states also have labels or values rather than
depending on checkmark color.

## Reduce Motion

With **Reduce motion** enabled in macOS Accessibility settings, answer and
navigation reveal transitions occur without animation. Audio, GIF, and video
marked for autoplay do not autoplay, and GIF animation remains stopped even if
its template requests autoplay or looping. Manual media controls remain
available. The practice confirmation after a grade fades in and out instead of
sliding.

## Media descriptions

**Play Audio** and **Pause Audio** include the clip description when one is
available. A clip’s position slider is labeled **Playback position**.

Image, GIF, and image occlusion descriptions are optional. If you add one,
write a short description that communicates the information the image contributes,
not its filename. NeoAnki2 uses it as the image's VoiceOver label and uses a
generic media label when no description is provided.

Descriptions for audio and video are optional but recommended; they appear as
supporting text and accessibility labels. A play-on-tap audio control includes
the description in its label. If answer media is hidden until reveal, its
description is not announced before the answer. If a revealed iCloud attachment
is still transferring, the view shows its unavailable state and refreshes when
the file arrives.

## Keyboard and assistive-technology tips

- In **Known Words**, use the **Learning language** picker to change the list
  and **Add Word** to open the form. The vocabulary form labels the learning
  language separately from the language of the meaning.
- Use macOS **Keyboard navigation** or VoiceOver navigation to reach toolbar,
  sidebar, form, and dialog controls.
- If a shortcut types into a focused text field instead of acting, move focus
  out of the field or use the equivalent menu/button.
- Number keys intentionally change meaning by study phase: options before
  reveal, grades after reveal. Arrange selection uses Command-number to avoid
  that conflict.
- A disabled command generally means the app is loading, transferring, showing
  another workflow, or lacks the required selection—not that the shortcut is
  broken.

---

**Next:** [Troubleshoot app behavior](../troubleshooting/)

**Related:** [First study session](../first-study-session/) · [Build and support](../support/)
