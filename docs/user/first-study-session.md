---
title: First study session
description: Create one Basic item and complete a tested prompt-reveal-grade loop in five minutes.
audience: user
nav_order: 2
parent: User Guide
---

# Your first five-minute success

The guided in-app steps take about five minutes. Cloning and the first compile
depend on network and Mac speed, so complete them before starting the timer.

## Before the five-minute timer

You need macOS 14 or newer and developer tools that provide Git and Swift 6.
For the full checks and recovery steps, use [Getting
started](../getting-started/). From a directory where you keep source code, the
complete clone-and-launch path is:

```bash
git clone https://github.com/neoanki2/neoanki2.git
cd neoanki2
./Scripts/run-app.sh
```

Expected result: the build ends with **App bundle ready at
.../.build/NeoAnki2.app** and **Launching NeoAnki2...**, then the app opens at
**All Decks**. A fresh library has no sample items: NeoAnki2 never adds
practice content on its own.

Start the timer once that window is open. This path deliberately skips deck
setup and advanced card design: one Basic item is enough to complete a real
review.

## Or try a sample deck first

The empty library also offers **Try a Sample Deck** (on iPhone and iPad, on
**Home** below **Add First Item**). Choosing it creates a deck named **Sample
Deck** with five short Basic cards about how studying works, then opens its
first session right away. The cards are domain-neutral, so they fit any subject.

The sample deck is created only when you choose it. After that it is ordinary
content: it syncs like any deck and you can edit it. To remove it in one step,
select **Sample Deck** on Mac and choose **Remove Sample Deck…**, or choose
**Remove Sample Deck** on **Home** on iPhone and iPad. Removal deletes the deck
with its items and cards. Once your library has any items, the offer no longer
appears.

## 1. Add one thing to remember

1. Choose **Add Item** in the empty state.
2. Leave **Type** set to **Basic**.
3. Enter `Capital of France` in **Front**.
4. Enter `Paris` in **Back**.
5. Choose **Save**.

Expected result: the form closes and an item row titled **Capital of France**
appears. It reports one generated card. The starter Basic type has one Card setup,
so saving this item creates one study card; this exact one-item/one-card result
is covered by the onboarding flow test.

When this is the first item in an empty library, a one-line hint appears above
the library home (on iPhone and iPad, on **Home**) reminding you to recall the
answer, reveal it, then grade how it went, with **Study Now** while the card is
due. Choose **Not Now** to hide
it. It appears only once, for that first item.

If **Save** is disabled, both Front and Back need nonblank text. If **Add Item**
or Basic is missing, go to [Troubleshooting](../troubleshooting/).

## 2. Recall before revealing

1. Choose **Study**. Its due count should be `1`.
2. Read **Capital of France** and answer from memory before using the controls.
3. Choose **Show Answer**, or press Space or Return.

Expected result: **Paris** is revealed and the four grade choices become
available. Grades cannot be used before reveal.

## 3. Record the result

Choose **Good** or press Space or `3` if you recalled Paris correctly without unusual
difficulty.

Expected result: NeoAnki2 shows **Session Complete** with one card reviewed.
Choose **Done** to return to the library. **Study** is now disabled for this
scope because no card is currently due.

That is a complete learning loop:

1. the item stored the fact;
2. its Basic Card setup generated a retrieval card;
3. the session asked you to recall before revealing; and
4. the Good grade updated that card's memory state and removed it from the
   current due queue.

The core flow tests assert one due card before grading, one review record after
grading Good, and zero cards due afterward. The UI study test performs the same
add, reveal, Good, complete sequence.

## What to do next

- Add a few more focused facts with [Authoring items](../authoring-items/).
- Create decks only when organization helps; decks do not change card content
  or scheduling.
- During later reviews, use **Again**, **Hard**, **Good**, and **Easy** to
  describe the quality of recall—not how much you like the item.

---

**Next:** [Understand items, Card setups, cards, and reviews](../concepts/)

**Related:** [Studying in detail](../studying/) · [Shortcuts and accessibility](../shortcuts-accessibility/)
