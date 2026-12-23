---
title: "RFC: Infinite Study"
description: An endless study session that shows due cards first, then pulls nearly due reviews forward and unlocks one new card for every three reviews it clears.
audience: developer
---

# Infinite Study

- **Status** · Implemented
- **Date** · 2026-12-22

## Problem

When a learner is caught up, the only way to keep going is the numbered
**Study Extra Cards** batch. The learner has to stop, choose a count, and
start another session. The batch also introduces new cards with no regard
for the reviews they create. In one real library, a new card cost about
1.8 more reviews the same day and 0.82 on the next day, returning 44% of
the time. It also cost about 4.9 reviews in its first week. A batch of 50
therefore lands on the next days at full weight.

## Proposal

**Infinite Study** is a session with no end. The learner opens it and keeps
studying until they leave. Each next card comes from the first of these
layers that has one:

1. **Due cards.** Reviews and repairs that are due now, under the usual
   queue rules.
2. **Regular new cards.** New cards within today's deck limits, under the
   usual introduction rules.
3. **Extra Study.** Reviews that are nearly due relative to their interval
   are pulled forward. Every three that are cleared unlock one new card.

The layers are checked again before every card. A repair that comes due
during Extra Study, or a review reaching its due time, takes precedence
over the next pulled-forward review or extra introduction. The session
moves between the layers without a completion screen or a new start.

Offer **Infinite Study** on the scope home next to **Study**. Regular Study
still ends with **Session Complete**. It also gains one change, admitting
cards as they come due; see
[Cards that come due during a session](#cards-that-come-due-during-a-session).
**Study Extra Cards** remains the way to add a fixed batch.

Extra Study is meant to leave the coming week lighter, not heavier: the
reviews done ahead of time pay for the new cards. In a simulated hour in one
real library, the following eight days had about 50 fewer reviews than
without the session, and the learner gained about 30 new cards. See
[Simulation](#simulation).

## Cards that come due during a session

This change applies to regular Study as well as to Infinite Study's
due-cards layer.

Today a regular session reads the due queue when it starts. It checks for
more due cards only after the whole pass and its repairs are finished. With
fractional FSRS intervals, a failed review often gets a next due time
minutes or hours away, in the review phase rather than as an in-session
repair. That card then waits until every other queued card is done. In one
real library at 4 p.m., 180 reviews were still due later that day, arriving
at 12 to 33 an hour through the evening.

Instead, a card that comes due during a session joins it right away:

- **When.** At a move to the next card, read the reviews now due in the
  scope that are not already waiting in the session. The read happens at
  most once a minute, so a quick run of grades costs one query. A card on
  screen is never replaced or interrupted. New cards still join only when
  the pass and its repairs are done.
- **Where.** Insert newly due cards before the first new card still
  waiting after the card on screen, which is settled as soon as it becomes
  current and never moves. Without a waiting new card, insert them at the end of the
  current pass, before any repair round. This is the position the session
  already uses to admit unlocked practice cards. Due reviews keep their
  priority over new cards, and the reviewed part of the queue keeps its
  positions for Undo.
- **Order.** Apply the usual spacing for related cards to the inserted
  cards and the cards around them.
- **Any cause.** A card can come due because time passes, because another
  device synced a grade, or because an edit changed eligibility. It joins
  the session the same way in each case.

A regular session still ends with **Session Complete** when nothing in the
scope is due. Infinite Study uses the same admission for its due-cards
layer, so the two kinds of session agree on when a card is due.

## Extra Study

In this layer the session alternates between two kinds of card:

- **Pulled-forward reviews** are cards due after today's study day,
  chosen in order of lateness relative to their interval.
- **Extra introductions** are new cards. Each one costs three earned slots.

### Choosing the next review

A review is a candidate when it is due after the end of today's study day
and its **relative lateness** is at least **0.9**:

```text
relative lateness = (now − last review) / (due − last review)
```

The numerator is the time since the card's last review. The denominator is
the interval the scheduler gave it. A value close to 1 means the card is
almost due relative to its own interval. Order the candidates by relative
lateness, highest first. Break ties by earlier due time, then by card ID.
Recompute the order at each pick, because the value grows as time passes.

The 0.9 minimum, not the calendar, limits how far ahead Extra Study
reaches. A card 117 days into a 120-day interval is a cheaper early review
than a card 1 hour into a 0.8-day interval, though the first is due later:

| Card | Due | Interval | Reviewed | Relative lateness |
| --- | --- | --- | --- | --- |
| Mature vocabulary card | In 3 days | 120 days | 117 days ago | 0.98 |
| Poetry line | Tomorrow | 7 days | 6.4 days ago | 0.91 |
| Grammar card | In 6 days | 30 days | 24 days ago | 0.80 |
| Kanji card after a lapse | Tomorrow | 0.8 days | 1 hour ago | 0.05 |

The first two are candidates, in that order. The grammar card becomes a
candidate in three days, when it reaches 0.9. The Kanji card is not a
candidate, and it comes back through the due-cards layer tomorrow.

An early review gains less stability than an on-time one. With the default
FSRS-6 weights, a review at 0.9 of its interval keeps about 93% of the
normal stability gain. At 0.8 it keeps about 85%, and at 0.5 about 60%. In
one real library, a 0.9 minimum admitted 54 of the 217 reviews due tomorrow
and 38 more due within 30 days. A 0.8 minimum admitted 91 and 147. No review
due more than 30 days out qualified at either minimum.

A review due later today is never pulled forward. It enters through the
due-cards layer when its due time arrives, and it never earns a slot.

Each card is pulled forward at most once per study day. A pulled-forward
review that earns no slot keeps its new due time and is not offered again
that study day.

### Earning and spending slots

A pulled-forward review **earns one slot** when its saved grade moves the
card's next due time past the end of the study day it was due on. That
review no longer falls on that day or any earlier one. A grade that brings
the card due on or before its original study day earns nothing, and that
includes every **Again**.

An extra introduction **costs three slots** by default, spent by its first saved grade,
including **Again**. A recorded answer submitted for later grading spends
nothing, because the grade that would spend the slots is not saved during
the session. The price reflects what a new card costs. In the
simulation, a cleared review removed about 1.5 reviews from the following
eight days, counting the repeats it would have had in that window. A new
card added about 3.5. At one slot per new card the following week grew
heavier, and at three it grew lighter. The learner's history suggests that
real new cards cost more than the simulation shows, so three is a
conservative price, not a generous one.

Show the next new card when three things hold: the balance is at least
three, no due card or regular new card takes precedence, and the most
recent card was a review. Extra introductions therefore never come back to
back. The session shows the rate, such as **3 reviews → 1 new card**, and
how many slots are earned toward the next new card.

Slots are counted once per study day across the whole library. A card
earns at most one slot per study day, however many overlapping scopes it
belongs to. A slot earned in one scope can be spent in another. When the
balance is at least three but the scope has no eligible new card, the slots
stay available until rollover.

### Choosing the next new card

Extra introductions follow the mix of today's regular introductions in the
scope. Each deck's **weight** is the number of new cards it introduced today
in regular study. The next extra introduction comes from the deck with the
lowest value of:

```text
(extra introductions from the deck today + 1) / weight
```

Break ties by deck order in the sidebar. Within the chosen deck, the
existing order applies: course order first, then the deck's new-card order,
under the family rules for related cards. A deck with no eligible new card
is skipped for that pick.

Infinite Study reaches Extra Study only after the regular limits in the
scope are used up. At that point, today's introductions are exactly what
the learner's limits produce. That includes a parent's allowance shared by
its subdecks, a stricter subdeck limit, and a limit of 0 that pauses a deck.
Following the same mix keeps those priorities, and it needs no new setting.

If no deck in the scope introduced a regular new card today, the existing
extra-study order for a deck scope applies. That covers a single deck whose
limit is 0, which **Study Extra Cards** can already override. All Decks and
Unassigned have no such order, so without regular introductions today they
introduce nothing, and a deck paused at 0 stays paused there.

In one real library, the regular mix was the same on each of the last five
days: 25 cards from a grammar deck, 20 from a Kanji course, 5 each from a
vocabulary deck and a Japanese course, and 1 or 2 each from five smaller
decks. In a simulated hour, the 30 extra introductions came from these
decks:

| Rule | Where the 30 extra introductions came from |
| --- | --- |
| Creation order | All 30 from one poem, whose new cards were the oldest |
| Today's mix | About 13 grammar, 10 Kanji, 2 vocabulary, 2 Japanese, 1 each from three small decks |
| Equal share per deck | 3 from each of ten decks, so a 1-card-a-day deck matched the 25-card one |
| Cheapest deck first | 24 Japanese course, 6 vocabulary, none from the rest |

The cost of a new card varies by deck. In that library's history, a new
poem line cost 12.2 reviews in its first week, a Kanji card 3.9, a Japanese
course card 2.2, and a vocabulary card 1.3. Creation order would have
introduced the most expensive cards in the library. Cheapest first would
have starved every deck the learner gave the largest limits.

### Deriving the balance

The balance is computed from saved review history, not stored as a
separate counter:

```text
earned = cards whose first grade on study day D had a due time after the
         end of D, and whose resulting due time is after the end of the
         study day the card had been due on
spent  = new-card introductions on study day D marked as Extra Study
slots  = earned − 3 × spent
```

Each review log already records the due time before and after the grade.
Spending needs one addition: a mark on the introducing review that syncs
with the review log. The existing introduction record has no such flag.
The same mark gives each deck's count of extra introductions today, and the
existing introduction records give each deck's weight.

Several things follow from computing the balance this way:

- **Undo.** Undoing an earning grade removes its slot. Undoing an extra
  introduction's first grade returns its three slots.
- **Retries.** Retrying a save, or reopening the session, cannot earn or
  spend twice. The derivation counts saved grades, not attempts.
- **Shortfall.** If undo or a change on another device brings the balance
  below zero, saved new-card grades stay as they are. Extra introductions
  pause until new earning reviews bring the balance back to three.
- **Devices.** Review logs already sync, so every device derives the same
  balance. There are no reservations and no separate ledger. Two devices
  studying offline at the same time can each spend the same three slots,
  which costs at most one extra introduction per device. The next
  derivation shows the shortfall.

Before presenting or grading a card, check its scope, suspension state, and
eligibility again, and check the balance before presenting an extra
introduction. A card suspended or moved out of scope, or reviewed on
another device, can change the next action.

## Waiting

Sometimes no layer has a card. Everything due is reviewed, no review in
scope has reached the 0.9 minimum, and the balance is below three. Infinite
Study then shows a waiting state with the time the next card in the scope
comes due or reaches the minimum, whichever comes first. The session doesn't
end. When that card becomes available, it appears without any action from
the learner. The waiting state offers **Leave**, which returns to the
scope home.

## Study day and rollover

Use the configured study-day rollover to find where each study day starts
and ends. At rollover the session keeps going, but its study day advances.
The new day's due cards and regular new-card limits apply, and cards
pulled forward yesterday can be offered again. Slots for the old day
expire because the derivation is per study day. Deck weights start again
from the new day's regular introductions.

## Scheduling and related cards

Every grade uses the actual answer time and normal FSRS scheduling with
fractional elapsed days. An extra introduction can come due tomorrow even
when the reviews that earned its slots were due later. Every due count
reflects real due dates.

A pulled-forward review counts as reviewing a relative today. Under the
existing rules it defers new relatives of the same item until the next
study day. The order of pulled-forward reviews does not change because of
this. The learner sees fewer eligible new cards from items they have just
reviewed.

Regular new cards count toward today's deck limits as usual. An extra
introduction counts toward today's introductions without being limited by
them. Tomorrow's configured new-card limit applies normally, including
after the extra card becomes a review.

## Example

At 3 p.m. the scope has 4 due reviews and 1 regular new card left within
today's limit. Earlier today, regular study introduced 25 grammar cards and
5 vocabulary cards in this scope.

| What the learner does | What happens next |
| --- | --- |
| Opens **Infinite Study** | The 4 due reviews appear, then the regular new card. |
| Grades the new card **Again** | Its repair is due in a few minutes. Extra Study begins: the candidate with the highest relative lateness appears, a 30-day card due tomorrow and reviewed 29.5 days ago. |
| Grades it **Good**; FSRS schedules it for next month | One slot is earned. The repair is now due, so it appears first. |
| Grades the repair | The next candidate appears, a 60-day card due in 4 days. |
| Grades it **Good**; FSRS schedules it 2 months out | A second slot is earned, though the card was not due tomorrow. |
| Grades a 20-day card due tomorrow **Again** | No slot. Its repair comes due later today through the due-cards layer, and the card is not pulled forward again today. |
| Grades a 45-day card due in 2 days **Good** | A third slot is earned. The next card is an extra introduction from the grammar deck, which is furthest below its share. |
| Grades the extra card | Three slots are spent, and the next card is a review again. |
| Leaves the session | Three cleared reviews and one extra introduction are saved. The balance is 0. |

## Simulation

One-hour Infinite Study sessions were simulated in the All Decks scope of
one real library on the same afternoon, with 20 runs for each variant. The
simulation used each card's FSRS-6 parameters, recall odds from each card's
retrievability, and the learner's own grade split and answer times. For the
following seven days it assumed that every due review was done at its due
time. Each variant was compared with not opening Infinite Study.

At the start, six reviews were due, and today's regular new-card limits were
used up. Extra Study began within the first minute. About 90% of
pulled-forward reviews earned a slot. Due reviews and repairs of failed new
cards interrupted the session 4 to 18 times per 10 minutes.

### Minimum

With one slot per new card:

| | Minimum 0.8 | Minimum 0.9 |
| --- | --- | --- |
| Candidates at the start | 239 | 95 |
| Reviews pulled forward | 128 | 95, all of them |
| Extra introductions | 115 | 86 |
| Waiting | None | About 14 minutes after candidates ran out at minute 42 |

At 0.9, Extra Study stops pulling reviews forward on its own, about 40
minutes into the session in this library. At 0.8 the session did not run
out of candidates. The 0.9 minimum also loses less stability per early
review, so it is the default.

### Price

Change in reviews compared with not opening the session. The totals
exclude the session itself.

| Minimum | Slots per new card | Extra introductions | Rest of today | Tomorrow | The day after | Next five days | Eight days |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 0.9 | 1 | 90 | +35 | −23 | +22 | +86 | +120 |
| 0.9 | 3 | 29 | −10 | −37 | −31 | +26 | −53 |
| 0.9 | 5 | 18 | −22 | −48 | −30 | +8 | −92 |
| 0.8 | 3 | 64 | +32 | −50 | −44 | +10 | −52 |

At one slot per new card, tomorrow was protected but the day after was not.
A new card graded **Good** has a first interval of about 2.3 days, so extra
introductions came back on the day after tomorrow, already the busiest day
of the week in this library. At three slots that day was lighter too, and
about one card in four was new instead of one in two. At 0.8 with three
slots, the same eight-day saving came with 64 extra introductions, at the
cost of a larger stability loss on every early review.

### Measured after launch

The first real day of use did not match the simulation. In that library a
new card cost 1.2 more reviews on its first day and 3.7 over the next
seven, about 4.9 in all, where the simulation assumed about 3.3. Two thirds
of the 72 reviews pulled forward were due within a week, and only 2 were
forgotten. Each pulled review therefore removed about one review from the
week. At a price of three, each new card added about 1.7 reviews to the
following week, so an hour of Infinite Study added about 50, mostly in the
first two or three days. A price of five or six keeps the week about even.
Reviews pulled forward from further out lighten the weeks after. The price
is therefore a setting rather than a fixed rule.

### Deck mix

At three slots and a 0.9 minimum, each rule produced 30 extra introductions
an hour. Their sources are in [Choosing the next new card](#choosing-the-next-new-card).
The simulation gives every deck the same new-card difficulty, so it cannot
compare the rules' load. The per-deck costs come from the learner's history
instead.

### Limits of the simulation

The simulation applies no fuzz and approximates the family rules. It
probably understates the cost of new cards. The learner's history shows
about 6.7 reviews per new card in its first week, including the same day,
and the simulation produced about 3.3.

## Acceptance criteria

- Each card comes from the first layer that has one: due cards, then
  regular new cards within limits, then Extra Study. The layers are checked
  again before every card.
- In regular Study and Infinite Study, a review that comes due during the
  session appears, within a minute, before the first waiting new card. Without a waiting new
  card, it appears at the end of the current pass, before any repair round.
  It never waits for the whole queue to finish, and the card on screen is
  never replaced.
- Infinite Study never shows **Session Complete**. With no card to show, it
  waits for the next due time and shows that card when it comes due.
- Pulled-forward reviews are due after today's study day and have relative
  lateness of at least 0.9. They come in descending relative lateness, with
  ties broken by due time and then card ID. No calendar window applies.
- A review due later today is never pulled forward and never earns a slot.
- Opening the session, showing an answer, or saving a grade that leaves the
  card due on or before its original study day leaves the balance unchanged.
- Clearing six reviews allows at most two extra introductions, with at
  least one review between them. An extra introduction never earns a slot.
- Each extra introduction comes from the deck with the lowest ratio of
  extra introductions plus one to today's regular introductions, and
  decks without a regular introduction today get none. A deck scope with no
  regular introduction today uses the existing extra-study order.
- Undoing an earning grade changes the derived balance by one, and undoing
  an extra introduction's first grade changes it by three. A retried save
  changes nothing.
- Two devices studying the same library offline derive the same balance
  once their review logs sync.
- A session that runs past rollover continues on the new study day. The old
  day's slots and deck weights no longer count.
- With nothing available, the waiting state shows the earlier of the next
  due time and the time the next review reaches the minimum.

## Open questions

- Whether the 0.9 minimum should be a setting. A lower value offers more
  slots and wastes more stability gain.
- Whether the price should vary by deck. In one library, a new card's
  first-week cost ranged from 1.3 reviews in a vocabulary deck to 12.2 in a
  poem deck. A per-deck price could come from that history, but a single
  price is easier to explain. The single price is a setting from 1 to 10,
  three by default. It is set on each device. Each spend records the price
  it paid on its review log, so the balance derived from synced logs is
  the same everywhere. Spends saved before the setting count as three.

## Out of scope

- Introducing new cards without earned slots. Each one adds load to the
  following days, so the earned-slot rule is the limit.
- A workload budget that adds new cards while the forecast for tomorrow, or
  the next seven days, stays under a target. It needs no slot accounting,
  but it requires a review forecast that the study queue does not provide.
  It is worth comparing once that forecast exists.
- Replacing **Study Extra Cards**. A learner who wants 50 extra cards right
  away would have to clear 150 reviews first, so the batch stays for the
  learner who chooses that load.

The current study flow and the scheduling rules this builds on:
[Study extra new cards]({{ '/user/studying/' | relative_url }}#study-extra-new-cards),
[Scheduling]({{ '/user/scheduling/' | relative_url }}).
