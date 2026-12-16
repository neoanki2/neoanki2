---
title: Practice progression UX
description: Design record for the authoring and study flows of ordered practice stages in NeoAnki2.
audience: developer
---

# Practice progression UX

**Status** · Implemented. This page remains the design record for the
authoring and study flows; see
[Unlock stages with Progression]({{ '/user/item-types-and-templates/' | relative_url }}#unlock-stages-with-progression)
for the user guide.

This proposal shows how to author a progression, understand which cards can enter Study, and see what a grade changed. [Practice progression design]({{ '/proposals/practice-progression/' | relative_url }})

## Create a ladder

The author works in the existing Item Type Studio. **Progression** sits under **Create cards from** in the Card Setup inspector. Mac, iPhone, and iPad use the same labels and sequence.

1. Create the **Key**, **Hand**, and **Tempos** lists. Add, paste, or reorder rows directly in the list editor. Pasting one value per line into **Tempos** previews seven number rows in the pasted order. Show invalid values next to their rows before committing the paste.
2. Select the three lists in a single **Create cards from** picker. Each list shows its role. Key and Hand stay **Variation**, available from the start, and each one either **Advances separately** or **Shares progress**. Mark **Tempos** as **Progression**, and set **New cards from one item**. Then map **Major key**, **Hand**, and **BPM** onto the visible prompt.
3. Preview a real combination. The preview shows the stages in order and indicates which cards are locked. Saving applies the same authoring and card-change confirmation flow as other Card Setup edits.

```text
Play Scale

Create cards from   Key × Hand × Tempos
Variation          Key, Hand · available from the start
Progression        Tempos
Stage order        60 → 63 → 66 → 69 → 72 → 76 → 80 BPM
Unlock next stage  Easy or two clean performances in a row
New cards          Up to 6 per study day from one item

Preview            252 cards · 36 tracks · 36 available · 216 locked
                   C major · Right hand · 60 BPM · Available
                   C major · Right hand · 63 BPM · Locked
```

For a fresh item, selecting a key and hand starts the preview at its 60 BPM row. Show labels such as **60 BPM · 12 cards** in card-change summaries so an author can check the rows without leaving the editor.

## Practice and advance

The learner sees the key, BPM, and playing instruction. After performing, they tap **Show Answer**, check the Practice Notes, and grade the attempt. The rating hint for **Good** describes a clean performance at the target BPM. **Easy** describes a clean performance with enough control to try the next tempo.

```text
Play the major scale at the indicated BPM.

C major
60 BPM

Show Answer
```

After the grade, show the consequence in a short status message. The message stays concise enough for the learner to continue studying.

| Situation | Feedback |
| --- | --- |
| First clean performance in a row | **C major · 60 BPM · 1 of 2 clean performances** |
| Easy or the second clean performance in a row, with a new-card slot | **C major · 63 BPM unlocked. Available this session.** |
| A stage unlocks after the deck reaches its allowance | **C major · 63 BPM unlocked. Available when the deck has a new-card slot.** |
| A stage unlocks after this item's daily practice allowance is used | **C major · 63 BPM unlocked. Available next study day.** |
| A stage unlocks while other keys or hands have not started | **C major · 63 BPM unlocked. Available after the remaining keys and hands start.** |
| Again at 60 after higher tempos have entered rotation | **C major progression paused. Play 60 BPM cleanly twice in a row to resume.** |
| You qualify at 63 during that pause | **66 BPM is ready to unlock after recovery at 60 BPM.** |
| You clear the final recovery requirement | **C major progression resumed. 66 BPM unlocked.** if a stage was pending |

When a slot is available, the unlocked stage enters the next new-card opportunity in the same session, even though its track was just reviewed. Reviews of earlier tempos stay in the normal FSRS queue.

## Review the ladder

From the deck, the learner can open a key’s progression to see their next step and the reason a stage is waiting. Use text labels for each state so the display works without color cues.

```text
C major · Right hand

60 BPM   In rotation · next review Friday
63 BPM   Unlocked · available this session
66 BPM   Locked · qualify at 63 BPM
69 BPM   Locked
```

On deck home, **Due** counts cards that can enter Study now. **New** counts unlocked cards awaiting their first grade, including any that are due. **Waiting** counts available cards held for a later introduction slot, such as hands and keys not yet started. **Locked** counts stages that require more practice. The total includes these cards and reviews scheduled for later. This explains why a deck can contain 252 cards and show a smaller Study queue.

## Usability findings from the scale setup

The 12-key, seven-tempo setup worked in the installed Mac app. Adding the item was straightforward after the Card Setup was saved. Preparing the type took substantially more interaction.

- I entered 19 list rows individually, opening each row to edit it. Inline editing and multi-row paste address the most repetitive part.
- I moved between the canvas and Inspector to set the key, tempo, and response behavior. Putting the progression selector and its card-count preview next to **Create cards from** gives authors a single place to verify the generation rules.
- Two types named **Scale** made the deck-scoped definition hard to find. The deck path under **Included with Decks** gives authors a place to find it in the global catalog.
- The preview showed **Tempos row 1** through **Tempos row 7**, and the study grading hints used memorization language. Showing the actual BPM and describing performance makes both steps easier to verify.

## Acceptance walkthrough

- On Mac, iPhone, and iPad, an author can paste the seven BPM values, verify their order, see which lists are Variation and which is Progression, and identify the 36 available starters before saving.
- After **Easy** at C major 60 BPM, the learner can tell whether 63 is in the current session or waiting on the deck allowance.
- After **Again** at 60, the learner can find the recovery requirement and still review an already unlocked 63 BPM card when due.
- The learner can distinguish the full generated card count from the current Study queue without opening the Inspector.
