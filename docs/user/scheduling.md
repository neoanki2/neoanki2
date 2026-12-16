---
title: Scheduling
description: Understand FSRS grading and how scheduling tunes itself after sufficient review history.
audience: user
nav_order: 8
parent: User Guide
---

# Scheduling

Deck due counts and daily new-card limits remain separate from maturity. A
maturity-unavailable warning does not reset schedules or prevent study.
On iPhone and iPad, due counts are checked again on return to the app and when
a due date or study-day boundary arrives while it is open, including when you
practice entirely offline on that device. Renaming
a deck does not recalculate review evidence; grading, undo, suspension, and
progress reset update the affected maturity values.

Learning-time totals measure active study independently of FSRS review-duration
samples, maturity, daily new-card limits, and due dates. A skipped or unfinished
attempt keeps its learning time; undoing a grade or resetting scheduling does
not erase it. Reporting days use the same configured study-day rollover. See
[Learning time](../learning-time/).

**Statistics → Workload** separates current due dates from simulated future
reviews. Scenarios compare configured settings with a chosen new-card pace or
desired retention, honor today's consumed introductions and parent limits, and
never reschedule actual cards. Recall and maturity reports live under Memory;
see [Statistics](../statistics/) for assumptions and coverage.

NeoAnki2 uses FSRS-6 (Free Spaced Repetition Scheduler) to decide when each card
is due. You do not set an interval while studying. Instead, reveal the answer
and describe your recall:

- **Again (1):** you did not remember. The card remains unresolved and returns
  at the end of the current session queue, including after repeated failures.
- **Hard (2):** you remembered with difficulty. FSRS may schedule the next
  review later the same day.
- **Good (3):** you remembered correctly.
- **Easy (4):** it was too easy; wait longer before the next review.

Each grade updates that card's memory state and appends a review outcome. A new
or newly imported card starts never-reviewed and is due immediately. Portable
deck imports do not carry scheduling history.
Synced review outcomes take precedence over older card schedules. Automatic
repair keeps the recorded grade and interval rather than scheduling a new
review, and respects explicit scheduling resets.
Words saved through **Add Word** follow these same rules: the selected item
type generates the cards, and the destination deck's daily limits determine
when new cards are available. Dictionary setup does not change scheduling.

Each card in a **Vocabulary Set** or a previously saved **Context Example**
is independently scheduled and uses its deck’s daily allowance.

Independent cards receive **±15% interval variation** after successful recall,
so cards learned together gradually acquire different due dates. Existing due
dates are preserved until another grade. Again keeps immediate repair.

Related examples use **one new related card per study day**, across creation
batches and decks. A due learned relative takes precedence; a review today
postpones new relatives until rollover. Ordinary cards generated from one item
share the same rule by default. Deferred new cards do not use the deck's daily allowance.

A Card setup with a practice allowance, **Up to N per study day** or **Deck
limit only** under
[**New cards from one item**](../item-types-and-templates/#new-cards-from-one-item),
introduces up to that allowance from one item each study day. Only first
grades count, so reviews and due learned cards don't postpone its new cards.
The deck's daily limit still applies. Locked
[progression stages](../item-types-and-templates/#unlock-stages-with-progression)
are never introduced. Each unlocked stage starts as a new card with its own
FSRS state, and earlier stages keep their schedules.

Poetry and prose builder cards are exempt from these new spacing rules. Their
scheduling and eligibility stay unchanged; eligible parts appear in source order
inside each session. See [Study queue order](../studying/#study-queue-order).

The separate [maturity status](../library-and-decks/#read-the-scope-home) uses
spaced successful recalls and estimated stability to show when a card is in
maintenance. It never changes FSRS intervals or the due queue.

Upgrading legacy template definitions to study compositions changes presentation
only. Card identities, memory state, due dates, and append-only review outcomes
remain attached to the same cards.

A newly added poem opening card starts New and uses the same daily allowance
as the other cards in its deck. Putting it first changes introduction order
among New cards; it does not reschedule cards you have already learned or
rewrite their review history.

Home keeps the due count and Study action. Open **Statistics → Workload** from
the sidebar or tab bar to inspect upcoming work; select the deck there instead
of using a duplicate statistics link on Home.

List-generated cards use FSRS and the deck’s existing daily introduction limit.
Choose **Start new cards suspended** in Card Setup to release them in batches;
select released items in browse mode and choose **Organize ▸ Unsuspend**.
A deck excluded from All Decks study still uses its own limit when you study
that deck directly.

## Limit new cards per day

In a deck with a [course](../courses/), reading a lesson leaves the daily
new-card allowance available for the cards it introduces, and the allowance
admits the course's new cards in course order. Previously introduced cards
remain eligible for reviews on their normal schedule.

The cards of a sample deck are ordinary new cards. They follow the same
daily new-card allowance as any other deck.

At launch, Home shows how many new cards today's allowance admits before the
maturity breakdown finishes loading.

To see which items still wait to be introduced, search Browse or Library for
`is:new`; `is:due` lists items with a studied card due now.

To pace unfamiliar material, Control-click a deck, choose **Deck Settings…**,
and turn on **Limit new cards per day**. Existing decks are unlimited until you
set a limit. A limit of **0** pauses new cards in that deck and its subdecks
without hiding learning or review cards. When you’re caught up,
[Study Extra Cards](../studying/#study-extra-new-cards) can introduce a batch
beyond that day’s limit, including a limit of **0**.

The allowance is shared by the deck and its entire subtree. When you set a
parent deck to 20, at most 20 new cards total are available from that parent and
all of its subdecks that study day. A subdeck can add a stricter limit of its
own; cards in that subdeck must fit both allowances. Unassigned cards remain
unlimited. Use the scope home's due count to see what you can study now. It
counts new cards only when today's allowance makes them eligible. Once that
allowance is used up, **Up to N new cards tomorrow.** gives the next study day's
allowance, limited by the new cards that remain eligible; it never counts the
whole unintroduced pool.

On Mac, iPhone, and iPad, **Coming up** shows current due dates of introduced
cards for today and the next six study days. **Today** includes overdue cards
and intraday reviews scheduled for later today. It excludes unintroduced cards, so changing
an introduction limit need not change those bars. The chart uses the configured
study-day rollover, rather than calendar midnight, and is not a simulation of
future grades or repeated attempts. A backlog line below the chart counts
overdue reviews and the oldest one's age, and links to the backlog chart in
Statistics. For recorded study, use the **Activity by
deck** charts in [Statistics](../statistics/).

Recording or removing an item's source creates no cards, so it never uses
a deck's daily new-card allowance.

### Preview the workload before saving

**Deck Settings** on Mac, iPhone, and iPad includes **Projected Workload**. As
you change the new-card limit, it simulates the deck and its subdecks for the
next four weeks and shows median reviews per day and minutes per day, each with
the typical range (10th–90th percentile). The simulation runs in the background.
It starts as soon as Deck Settings opens and updates shortly after you stop
adjusting the limit, while the previous preview stays visible. Minutes need timed
reviews from this deck; without them the preview shows reviews only.

Choose a **Daily time budget**, then **Suggest a Limit** to find the largest
new-card pace whose busiest projected week fits that time. **Use** applies the
suggestion to the editor; nothing changes until you choose **Save**. When
scheduled reviews alone already exceed the budget, the suggestion says so
instead of recommending a limit. Reviews are never limited, and the preview uses
the same model as [Statistics workload scenarios](../statistics/#workload-scenarios).

Generated poem and prose decks are children of the selected root without their
own default cap. Their new cards share the parent's allowance as soon as the
save completes. Creating a deck does not consume that allowance; first grading
a new card does. Cards newly generated by an item edit enter a later study
session and must still fit the same daily allowance. Editing content does not
use another introduction for a surviving card.
When a saved limit has been edited, **Cancel** asks before discarding it. Limit
controls are unavailable while a save or progress reset is running.
Other scope-home notices, including the affected-items link for repeatedly
forgotten cards, do not change the daily allowance or hide cards from study.
Marking an affected item OK only acknowledges its cards at their current lapse
counts. It does not change those counts, their due dates, or their place in the
study queue; another lapse makes the warning appear again.

Moving a deck moves its entire subtree. From the next study session onward,
new cards in that subtree use the limits inherited from the deck's new parents;
limits saved directly on the moved deck remain with it.

Deck-included item types affect which fields and Card setups are offered while
authoring; they do not create a separate allowance. New cards generated from
those types consume the destination deck's existing daily allowance in the
same way as cards from ordinary Item Types.

A new card consumes one slot when you grade it for the first time, including
**Again**. Ending a session before grading does not consume a slot. Undoing that
first grade restores the slot, including when you choose **Undo Last Grade**
from the session completion screen. Learning, relearning, and review cards
never count toward this limit.

Choose **Study → Study Day Settings…** to set when a new study day begins
in local time. The default is **4:00 AM**. The app follows the Mac's current
time zone, and deferred new cards become available at the next rollover.
The [place kept for picking up where you left off]({{ '/user/studying/' | relative_url }}#pick-up-where-you-left-off)
is also forgotten at rollover, so Study never carries yesterday's queue or
new-card allowance into the new day.

## Reset a deck's progress

A progress reset keeps item attachments. For an unreadable image, use
[media troubleshooting](../troubleshooting/#item-and-media-errors); resetting
progress does not restore missing media files.

Control-click a deck, choose **Deck Settings…**, then choose **Reset All Progress…**
to return every card in that deck and its subdecks to New. NeoAnki2
shows a destructive confirmation before committing the reset. Items, deck
settings, and suspended-card state are preserved. Earlier review rows remain as
append-only statistical evidence, but the reset origin excludes them from the
card's replay and future schedule. The
reset also clears any repeated-lapse acknowledgements because those lapse
counts no longer apply. The
operation cannot be undone, so
[back up the library](../troubleshooting/#back-up-and-restore-your-library)
first when progress matters. Restoring that backup returns every card's
schedule and review history to the moment the backup was made.

To reset only some items, select them in browse mode and choose
**Organize ▸ Forget…**. It applies the same rules to just those items' cards,
including the new history origin and the daily new-card limit when they are
reintroduced, and it can be undone until you study the cards again. See
[Organize items in bulk](../library-and-decks/#organize-items-in-bulk).

Learning and relearning use immediate **repair**. Every Again keeps the card in
the current session and moves it behind cards already waiting. If the card
receives Again repeatedly, it repeats again in the same session; the session
does not complete until the card is remembered or you explicitly end it. The
repair card remains in the remaining-card count. Repeated failures in the same
repair sequence do not add extra lapses, but every attempt still updates the
card's FSRS memory state.
Hard, Good, or Easy graduates the card. After successful recall, FSRS-6 chooses
the next due time from the card's stability. That due time keeps fractional-day
precision, so a weak short-term memory can return in hours while established
memories normally return in days or longer. The memory-state transition also
uses exact elapsed time converted to fractional days; it is not rounded down
to whole 24-hour periods. Cards last updated under an older elapsed-time policy
are replayed from their saved history before the next preview or grade. Due
dates already in the queue are not rewritten in bulk.

## Optimization happens on its own

There is no **Optimize Scheduling** command, scheduler toggle, model selector,
restore action, or rollback action. Once there is enough varied history,
NeoAnki2 learns a hierarchy of models automatically: a global model, a model
for each item-type-and-Card-setup cohort, and each card's own memory state.
Decks do not define cohorts, so moving a card cannot change the content model
that learns from it. Sparse cohorts inherit the current global parameters.
Saved 19-parameter FSRS-5
profiles are migrated with the official compatibility mapping: their learned
weights are preserved, short-term decay starts disabled, and the forgetting
curve retains FSRS-5's fixed decay until the next optimization.

Nothing is announced. A better fit changes only how later grades schedule cards,
which is not something to acknowledge mid-study, and a fit that cannot be made
leaves the working parameters in place. The end of a session looks the same
either way.

Optimization is deterministic and uses review sequences with at least two
valid reviews for a card, beginning with its new-card review. The first review
establishes state; each later review after positive elapsed time contributes
one usable outcome. Invalid or incomplete history is excluded.

Global and content-cohort fits are trained independently. A content fit begins
from its current parent/global parameters. NeoAnki2 validates the learned
direction on a chronological held-out tail, requires improvement over both the
active model and empirical recall base rate, checks calibration and elapsed-time
slices, and replays scheduling invariants deterministically. It then advances
the active model by at most one eighth of that distance. It automatically
halves the step when necessary until the
5th-to-95th-percentile interval change stays between **0.8× and 1.25×** and the
estimated aggregate review-load change is no more than **5%**. There is no
approval state. A step that cannot meet those bounds remains inactive evidence,
and new review evidence starts another automatic attempt.

The current app has no retention control: the target remains the built-in
**90%**, and the maximum interval remains **36,500 days**. Optimization tunes
FSRS weights only. It does not rewrite cards' existing due dates; new parameters
take effect as later previews or grades lazily replay and schedule those cards.
Existing cards and review history remain in place; every accepted step is an
immutable scheduling-parameter version with cohort provenance, fit, step size,
interval spread, and estimated workload effect recorded for read-only
diagnostics. Unsafe probation automatically falls back to the previous approved
set or the global parent.

Review logs are append-only and survive item/card deletion. Unless a grade was
explicitly undone, outcomes from a deleted studied item can still contribute to
later optimization. Do not create and grade artificial duplicates to influence
the optimizer.

[![Library after a study session, with no optimization prompt]({{ site.baseurl }}/assets/screenshots/scheduling-result.png)]({{ site.baseurl }}/assets/screenshots/scheduling-result.png)

## When a fit is attempted

Fitting requires at least **400 usable elapsed-review outcomes** across at
least **75 cards**, including at least **30 failures** over **21 study days**.
This is not necessarily the same as 400 button presses: an
answer contributes an outcome only when positive time has elapsed since the
previous answer for that card. Fractional days are retained, including for
same-day answers; an exact-repeat answer remains sequence context only.
The gate also requires two elapsed-time buckets with 20 targets each and a
chronological validation tail with at least 150 targets and 8 failures. Below
those gates, sessions end without a fit and nothing changes.

After the first fit, a cohort is reconsidered after 100 new usable targets or
after 30 days when new evidence exists. A session containing only exact-repeat
answers does not produce new optimization evidence. Unchanged or previously
failed input is never refitted.

Review work time is measured automatically with a monotonic foreground timer.
Background time is excluded and stored values are capped at 30 minutes; only
samples from 250 milliseconds through 10 minutes affect workload safety checks.
This timing never appears as another study control.

Because this is automatic, there is nothing to retry and no benefit to
fabricating grades. Grade honestly and let cards return over time. If a fit
cannot be made from the available history, or its result cannot be saved, the
parameters already in use continue to schedule normally and a later session
tries again.

## Practical guidance

- Study due cards regularly rather than forcing large one-time sessions.
- Choose the grade that describes recall, not the interval you hope to receive.
- Use **Undo Last Grade** or **Command-Z** immediately after an accidental
  grade; the card and review history are restored.
- Treat `.neodeck` exports as content exchange, not scheduling backups. To
  preserve progress, back up the whole local library folder.

The 400-outcome threshold and other documented limits are checked against
production constants by the automated [documentation claims registry](../maintaining-documentation/#high-risk-factual-claims).

## Deck types and scheduling

A deck's item-type inheritance controls what you can add. It is separate from
the daily new-card limit inherited by its study subtree. Attaching, detaching,
or automatically organizing a type does not change card identities, due dates,
maturity, or review history. Editing a linked definition still uses the existing
card-reconciliation safeguards and can affect cards in every deck using it.
