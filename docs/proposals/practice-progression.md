---
title: Practice progression
description: Design record for variation and progression lists, motor maturity, practice introduction allowances, and recovery in NeoAnki2.
audience: developer
---

# NeoAnki2 practice progression

**Status** · Implemented. This page remains the design record for the
introduction, maturity, and lapse rules, the split between variation and
progression lists, and configurable sibling introduction for practice. See
[Unlock stages with Progression]({{ '/user/item-types-and-templates/' | relative_url }}#unlock-stages-with-progression)
for the user guide.

## The experience

I want NeoAnki2 to bring back the tempos I can already play and introduce a faster tempo once I’ve demonstrated that I’m ready for it. For C major with the right hand, I start at 60 BPM. An **Easy** grade at 60, or enough clean performances to reach **Motor maturity**, unlocks a new card for C major, right hand, at 63 BPM. The 60 BPM card keeps coming back whenever FSRS schedules it. When I meet the same criterion at 63, the 66 BPM card unlocks.

Variety is different from difficulty. I want every key and every hand from the start, because practicing them mixed together is part of the skill. Only tempo is earned. I might be practicing C major, right hand, at 66 BPM while C major, left hand, and G major are still at 60. Every unlocked card stays in ordinary review rotation until I explicitly suspend or remove it.

## Variation and progression lists

Each list selected under **Create cards from** has a role.

| Role | Examples | What NeoAnki2 does |
| --- | --- | --- |
| **Variation** | Key, Hand, Dynamic, Articulation, Position | Every row is available from the start. Each combination of variation rows forms its own track. |
| **Progression** | Tempos, exercise durations, repetitions, other ordered steps | Rows are ordered stages. Each track starts with its first eligible stage. Later stages unlock through performance. |

Variation is the default. A Card Setup can mark at most one selected list as
**Progression**. Each variation list also chooses how its rows advance:

- **Advances separately**, the default. Each row of the list is part of the
  track identity, so C major · Right hand and C major · Left hand progress
  independently.
- **Shares progress**. The list's rows share one track, so one unlock applies to
  every row. If Hand shares progress, the tracks are the keys, and unlocking
  C major at 63 BPM makes 63 available for the right hand, the left hand, and
  both hands together.

In a shared track, a stage's cards are evaluated together, in review order.
Easy on any of them qualifies the successor stage. Motor maturity counts
clean attempts across the stage's cards. An Again on any card pauses the
track until that card recovers. Each card keeps its own FSRS state and review
history. A setup without a Progression list behaves as it does today:
every selected list is a variation, and every generated card is available.
Changing a list's role uses the existing card-change preview. Generated cards,
their identities, and their review histories stay the same, and only
availability changes.

**Available from the start** means a card is never held back by performance.
It still enters Study through the introduction allowances described in
[Introducing cards from one item](#introducing-cards-from-one-item). Variation
cards are only waiting for a slot. Progression stages are locked until earned.

## Authoring

An author enables **Progression** on one of a Card Setup's selected lists. The order comes from the authored rows. For scales, **Tempos** contains 60, 63, 66, 69, 72, 76, and 80 BPM in that order. **Key** and **Hand** remain variation lists. The same control can use a list of strumming tempos, exercise durations, or other steps an author defines.

| Card Setup setting | Scale example |
| --- | --- |
| Create cards from | Key × Hand × Tempos |
| List roles | Key and Hand: Variation, each advancing separately. Tempos: Progression, in list order |
| Unlock next stage after | Easy **or** Motor maturity |
| Motor maturity | Two clean performances in a row |
| New cards from one item | Up to 6 per study day |
| Lapse recovery | Keep unlocked cards in rotation. Pause further unlocks until the lower tempo has two clean performances in a row. |
| Response | On your own |

A **track** is one item and Card Setup with one combination of variation rows.
Here, each track is a key and hand, such as **C major · Right hand**. Each track
walks the eligible tempo rows in authored order. Existing filters determine
which rows are eligible. If a track excludes one tempo, the next eligible row is
its successor. A Scale item with 12 keys, three hands (Right, Left, and
Together), and seven tempos prepares **252 cards in 36 tracks**, with **36 first
stages available and 216 later stages locked**. All 36 first stages are
available immediately, subject to the setup's introduction allowance and the
deck's daily new-card limit. If Hand shares progress instead, the same item has
**12 tracks**. Each stage contains three cards, one per hand. The 36 first-stage
cards are still available, and each unlock makes three cards available.

## Introducing cards from one item

### The current rule

Today, cards that share a study family are introduced one at a time. A new card
is held back when any of these conditions applies:

1. Another card in its family was reviewed today.
2. A learned card in its family is due.
3. An earlier new card in its family is waiting.

The result is **one new card per family per study day**. An ordinary item's
cards form one family. Context Examples share a family by language and
expression, vocabulary items by term, and course entries by lesson item.
Poem Line and Prose Unit works are exempt and use source order. Held-back cards
do not use the deck's daily allowance. This rule suits recall, where siblings
interfere with each other and the learner benefits from spacing them.

For practice, the same rule breaks the design:

- The 36 first stages would take 36 study days to introduce, so variation would
  not be available from the start.
- Grading C major · Right hand · 60 counts as a review today, so an unlock earned
  by that grade could never join the current session.
- A due 60 BPM review would hold back the 63 BPM card that the learner has
  already earned.

### The practice allowance

Each Card Setup gets a **New cards from one item** setting.

| Option | Behavior |
| --- | --- |
| **One per study day** | The current rule, unchanged. This option is the default for every existing and new Card Setup. |
| **Up to N per study day** | A practice allowance. The setup's cards can introduce up to N new cards from one item per study day. |
| **Deck limit only** | A practice allowance without an item cap. Only the deck's daily new-card limit applies. |

When a Card Setup uses a practice allowance, these rules apply to its cards:

- **Separate group.** The setup's cards for one item form their own
  introduction group, keyed by item and Card Setup. Other setups of the same
  item keep the shared item rule among themselves. A review in the practice
  group does not hold back a new card from another setup, such as **Name the
  notes** for the same scale. Reviews from other setups do not hold back
  practice cards either.
- **Only introductions count.** Rules 1 and 2 do not apply inside the group.
  Reviews earlier in the day and due learned cards leave new practice cards
  eligible. Due reviews still come first in the queue under the existing
  learned-before-new order.
- **The count is first grades.** The allowance counts the group's cards that
  received their first grade during the current study day. This uses the same
  review evidence as the current rule: unreverted logs since each card's
  scheduling origin, measured from the study-day rollover. Undoing a first grade
  restores that slot.
- **The deck limit still applies.** The deck's daily new-card limit still applies
  after the item allowance. Cards held back by the item allowance do not use the
  deck's allowance.
- **Locked stages are never candidates.** A locked progression stage cannot be
  introduced and never holds back another card. This rule also applies under
  **One per study day**.
- **Variations go first.** When more new cards are waiting than the allowance
  allows, first stages that have not started enter first, in authored
  variation-row order. The first selected variation list is outermost, so
  C major's hands come before G major's. Unlocked successors follow, in the
  order they were unlocked. Breadth of variation is established before
  any track moves faster. An earned stage stays unlocked while it waits.
- **Session spacing.** Session spacing is unchanged. The preference for five
  intervening cards between related reviews only affects order, and a small
  deck still finishes every due card.

Enabling Progression on a setup that uses **One per study day** switches it to
**Up to 6 per study day** and explains why. The default is a fixed number, so a
large variation grid cannot use a whole deck's allowance on one item. The
author can change the number or pick another option. With
**One per study day**, an earned stage unlocks normally but enters on a later
study day, and the confirmation says so.

### What stays unchanged

- Every existing Card Setup keeps **One per study day**. The setting is stored only
  when it differs from the default, so no data changes on upgrade and existing
  queues are identical.
- Context Example, vocabulary, and course families keep their shared rule. If an
  item belongs to one of those families, the editor disables the setting and
  explains that the family's rule applies. Poem Line and Prose Unit works remain
  exempt.
- Home counts and the study queue use the same eligibility, including after a
  grade or an undo.
- A device that does not recognize the setting applies **One per study day** to
  those cards. An older client can introduce fewer practice cards but never
  more. The setting syncs with the item type.

## What happens in Study

The examples use the **C major · Right hand** track, an allowance of **Up to 6 per
study day**, and a deck with new-card slots left.

| What happens | What NeoAnki2 does |
| --- | --- |
| The Scale item is saved | All 36 first stages are available. Six of them, starting with C major's three hands at 60 BPM, can enter today's session. |
| You grade C major · Right hand · 60 **Easy** | FSRS records the Easy grade for 60 and schedules its next review. C major · Right hand · 63 unlocks. It enters after the first stages that are still waiting. Once every key and hand has started, it can join the current session when the item and deck allowances have room, even though its track was reviewed today. |
| You instead reach Motor maturity at C major · Right hand · 60 | The review that satisfies Motor maturity unlocks the same 63 BPM card. |
| C major · Right hand · 63 is introduced | It starts as a new card with its own FSRS state. The 60 BPM card keeps its scheduled review. C major · Left hand stays at its own stage. |
| You reach the unlock criterion at 63 | The 66 BPM card unlocks. Other tracks advance when their own performances qualify. |
| You later grade C major · Right hand · 60 **Again** | FSRS schedules more practice for 60. Previously earned higher stages stay in rotation. Future unlocks for this track pause until 60 recovers. |
| You qualify at 63 while 60 is recovering | The 66 BPM unlock stays pending. After two clean performances in a row at 60, 66 unlocks and can join the current session if there is room. |

**Unlocked** means a card can enter Study when eligible. After a qualifying
grade, the active session checks the item and deck allowances. If no first
stage is waiting, it can admit the unlocked stage at the next new-card
opportunity. Due reviews keep their priority. Multiple stages of the same track can enter on one day if each unlock
is earned in order and both allowances have room. If either allowance runs out,
the stage stays unlocked and can enter a later session when a slot becomes
available.

After a qualifying grade, the app shows a short confirmation, such as **C major ·
Right hand · 63 BPM unlocked**. If an allowance is exhausted, it names the
allowance and explains when another slot becomes available. During recovery it
can show **C major · Right hand · 66 BPM pending recovery at 60 BPM**. Deck home
separates available new cards, cards waiting for an introduction slot, and
locked stages. At 80 BPM, the track shows **All tempos unlocked** and continues
normal reviews.

## Motor maturity

Motor maturity is a performance criterion for advancing a stage. The author supplies a short description of a clean attempt, such as playing the correct notes evenly with a steady pulse at the shown tempo. The learner evaluates the attempt using the existing grades.

- **Good** counts as a clean attempt at the target tempo.
- **Easy** counts as a clean attempt with enough control to try the next step. It qualifies the successor for an unlock immediately, even before the maturity threshold is met.
- **Hard** or **Again** clears the current clean-attempt streak. Each still records its own normal FSRS review.

The maturity threshold is **two clean attempts in a row**, with no Hard or
Again between them. Days don't matter. Good followed by Good qualifies, whether
the second attempt comes from a learning step on the same day or a scheduled
review weeks later. Good, Hard, Good does not qualify. Maturity and recovery
use the same count. FSRS spacing decides when attempts happen, and the
progression rules count only the attempts.

## Lapses and recovery

An **Again** on an unlocked stage pauses future unlocks above that stage in the
same track. Unlocked cards continue on their own FSRS schedules. Qualification
earned during the pause stays pending, including a maturity streak that a higher
stage continues to build. When the recovery criterion clears the last failed
lower stage, the pending successor unlocks and can join that session if there
is room.

**Recovery** requires **two clean performances in a row**, graded **Good** or
**Easy**, on the card that got Again. Days don't matter: the two performances
can happen on the same day or weeks apart, whenever FSRS or a learning step
schedules them. Hard or Again before the second clean performance restarts the
count. Each failed lower stage needs its own two clean performances. Hard clears
a maturity streak, while Again adds a recovery requirement. A lapse in one track never affects another track,
including other variations of the same key.

## Persistence, edits, and sync

- Generate stage cards with the existing item, setup, and row identities. Store each list's role and the setup's introduction allowance in the Card Setup. Store progression eligibility alongside each track’s stages. FSRS owns each card’s review history, due date, and interval.
- Record an unlock once for its successor, tied to the qualifying review and, when applicable, the recovery evidence. A grade and any resulting unlock commit together. Sync reconciles the same unlock across devices and derives qualification and recovery from merged valid reviews. When those disagree, a successor that has a valid review of its own stays unlocked.
- Undo recomputes the qualification. If the original evidence was the only reason for the unlock and the successor has no valid reviews, it returns to locked. If the successor already has a valid review, preserve its history and its place in rotation.
- Treat row order as the forward path for future unlocks. Preview how insertions, reordering, and deletions change that path. Retain earned unlocks and reviewed stages by stable ID. Removing a stage uses the existing card-retirement confirmation.
- Adding a variation row creates a new track at its first stage. Removing one retires that track's cards through the existing confirmation. A suspended stage stays in its track, and its successor unlocks only from the suspended stage's own evidence.
- For an existing flat setup, preview conversion before saving. With no review history, a converted Scale track starts with 60 unlocked. Stages with existing reviews retain those reviews, their FSRS schedules, and eligibility. The preview identifies any remaining gaps in that track.
- Study relations are derived today from one family per item. Practice allowances need a group per item and Card Setup, plus a counted allowance in place of the "earlier new card is waiting" check. The eligibility query keeps its family-first, index-bounded lookups. The compact count query used by deck home changes in the same way, so counts and the queue cannot drift.

## Acceptance checks

1. Preview 12 keys × three hands × seven tempos. The app reports 252 cards, 36 tracks, 36 first stages available, and 216 locked. Current-day availability reflects the item allowance and the deck's limit.
2. With **Up to 6 per study day**, save the item. Six first stages, C major's three hands first, can enter today's session. The remaining 30 first stages are available but waiting for a slot rather than locked.
3. Introduce every first stage, then grade C major · Right hand · 60 Easy while both allowances have room. Exactly one card, C major · Right hand · 63, unlocks and enters the same session. C major · Right hand · 66 stays locked, and C major · Left hand stays at its own stage.
4. Earn Motor maturity with two Good grades in a row, including two on the same study day. The same next stage unlocks without an Easy grade. Good, Hard, Good does not unlock it.
5. Review 60 after unlocking 63. The original card ID, its earlier reviews, and its separate FSRS schedule are available throughout the trajectory.
6. Undo an unused unlock and sync simultaneous qualifying reviews from two devices. Verify that an unused successor can relock after undo, and that both devices converge on one successor and one review history per card. Undoing a first grade restores that introduction slot.
7. Insert a tempo between two existing rows. Verify that the preview explains the new forward path and that already reviewed cards remain in rotation.
8. Exhaust the item allowance, then earn an unlock. Verify that the stage stays unlocked, the message names the item allowance, and on later study days every first stage that has not started enters before it.
9. After introducing 63, grade 60 Again, then grade 63 Easy. Verify that 63 stays in rotation and 66 stays pending. Grade 60 Good, Hard, Good and verify that 66 is still pending. Grade 60 Good again on the same day and verify that 66 unlocks without another qualifying grade on 63.
10. Mark Hand as **Shares progress**. The preview reports 12 tracks. Easy on C major · Left hand · 60 unlocks 63 for all three hands, and Again on any C major 60 card pauses the C major track until that card recovers.
11. Give the same item type a second **One per study day** setup, such as **Name the notes**. Practice reviews do not hold back its new card, and it still introduces one card per study day.
12. Regression: existing ordinary items, Context Examples, vocabulary items, course entries, and Poem Line or Prose Unit works produce identical queues and home counts before and after the change.

## Resolved decisions

1. Variation lists choose **Advances separately** (default) or **Shares progress**, so an author can make one unlock apply to every hand.
2. Recovery requires two clean performances in a row on the failed card, regardless of study days.
3. When the item allowance is short, first stages that have not started enter before earned stages.
4. Enabling Progression suggests a fixed allowance, **Up to 6 per study day**, rather than the deck limit.
5. Motor maturity requires two clean performances in a row, regardless of study days.
