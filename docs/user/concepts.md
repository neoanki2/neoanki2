---
title: Concepts and glossary
description: Understand how knowledge becomes independently scheduled retrieval cards in NeoAnki2.
audience: user
nav_order: 20
parent: User Guide
---

# Concepts and glossary

NeoAnki2 separates what you know, how you practice it, and when you practice it.
The shortest useful model is:

```text
Item type defines fields and Card setups
                  ↓
Item fills those fields with one piece of knowledge
                  ↓
Each applicable Card setup generates one card
                  ↓
Each card keeps its own reviews, memory state, and due date
```

## The model in one example

A Basic item can store Front = “Capital of France” and Back = “Paris.” Its
starter Card setup turns those fields into one reveal card. If an item type has
two applicable Card setups, one item can generate two cards—for example,
country → capital and capital → country—and each card is scheduled
independently.

A deck does not generate cards or choose their review intervals. It groups
items, defines a scope for browsing and studying, and can optionally throttle
how many of its own new cards are introduced each study day. A parent deck's
scope includes its descendant decks.

## Glossary

**Item**  
One structured piece of knowledge. It stores field values and optionally
belongs to a deck.

**Item type**  
The reusable schema for items: which fields they contain and which Card setups
can generate cards. Basic and Cloze are starter item types, not special
hard-coded subjects.

**Included item type**
An import-provided schema owned by a deck. It can be recommended for that
deck without crowding the ordinary Item Types list. It starts read-only. Choose
**Unlock for Editing…** to adopt the same definition and update its existing
items, or **Duplicate as Item Type…** to create an independent copy.

**Deck item-type policy**
The ordered types a deck offers for new items and, optionally, its recommended
default. Descendants inherit the nearest policy unless they declare their own.

**Field**  
One named value in an item, such as Front, Back, image, audio, number, or cloze
text. A field definition sets its content type and whether it is required.

**Card setup**
A data recipe that selects a Question, Answer method, Answer, and static layout.
One applicable Card setup generates one card for an item. The persisted model,
API, and portable formats retain the domain term `Template`.

**Card**  
One retrieval probe generated from an item and a Card setup. A card carries its
own memory state, so sibling cards from the same item can become due at
different times.

**Progression**\\
A Card setup list whose rows are ordered stages, such as tempos. Every row of
a **Variation** list is available from the start; a later progression stage
stays **Locked** until an **Easy** grade or two clean performances in a row on
the stage before it. See
[Unlock stages with Progression](../item-types-and-templates/#unlock-stages-with-progression).

**Interaction**  
How a card asks you to respond: reveal, type, choose, record, audio submission,
cloze, or arrange. Record is a temporary compare-and-grade exercise; Audio
Submission persistently saves one local spoken response and completes without grading.
Automatic checking, when available, gives feedback; you still choose the grade.

**Deck**
A hierarchical organizer and study scope. Deleting a deck deletes everything
inside it — subdecks, items, their cards, and any course. Move items out first if you want
to keep them.

**Course**\\
An ordered path through one deck's material: units of lessons, each listing
the practice items whose new cards it introduces. Reading a lesson is tracked
separately from card memory and is never a grade. See [Courses](../courses/).

**Due card**  
A card whose saved due date has arrived. A study session loads the cards due
now in the selected scope; future cards are not included.

**Study session**  
A due-card queue reviewed as prompt → response or reveal → grade. A first
failure can return for immediate repair; a repeated failure follows its
FSRS-computed due time and does not keep the session open.

**Review / review log**  
One saved Again, Hard, Good, or Easy result. NeoAnki2 appends a review record
and updates the card's memory state.

**Again / Hard / Good / Easy**  
The four self-grades, also available as 1–4. They express recall quality and
feed scheduling; automatic correctness feedback does not select a grade.

**Memory state**  
Per-card scheduling data including difficulty, stability, phase, review and
lapse counts, and due date.

**FSRS**  
The scheduler that updates memory state from review history and chooses the
next due date for a target retention. NeoAnki2 learns a global model and stable
item-type-plus-Card-setup cohorts automatically; every card retains its own
memory state.

**All Decks / Unassigned**  
Library scopes. All Decks includes every item; Unassigned includes only items
without a deck.

## A useful design rule

Store a coherent fact once as an item, then use Card setups for the distinct
retrieval routes worth practicing. Do not duplicate an item merely to reverse
the prompt and answer. Each generated card remains an atomic, independently
scheduled test.

---

**Next:** [Choose a task](../tasks/)

**Related:** [Item types and Card setups](../item-types-and-templates/) · [Scheduling](../scheduling/)
