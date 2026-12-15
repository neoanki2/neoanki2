---
title: Courses
description: Read a deck's course lessons in order, practice the cards each lesson introduces, and follow course progress across your devices.
audience: user
nav_order: 5
parent: User Guide
---

# Courses

A course puts a deck's material in order. It is divided into units, and each
unit into lessons. A lesson is an item you read. It lists the practice items
whose new cards it introduces. The deck still schedules every card and applies
its daily limits. The course decides which new cards come first and when each
lesson is read.

A deck has at most one course. Its lessons and practice items are in that deck
or its subdecks.

<nav class="local-toc" aria-label="On this page" markdown="1">
**On this page**

- [Where courses come from](#where-courses-come-from)
- [Study a course](#study-a-course)
- [Strict and suggested courses](#strict-and-suggested-courses)
- [Course progress](#course-progress)
- [Read a lesson](#read-a-lesson)
- [Readings shown on request](#readings-shown-on-request)
- [Practice audio](#practice-audio)
- [Devices, backups, and exports](#devices-backups-and-exports)
- [Not available yet](#not-available-yet)
</nav>

## Where courses come from

There is no screen for creating or editing a course yet. A library gets a
course in two ways:

- **Japanese Academy decks are converted automatically.** When you open a
  library on this version, a deck imported from Japanese Academy becomes a
  course. Its lesson order, the lessons you have read, the next lesson, and
  the next new cards stay the same, and no card, schedule, or review changes.
  The `neoanki:lesson-read` tags on read lessons are removed, because reading
  progress is now stored separately. Lesson order no longer comes from tags.

## Study a course

1. Select the course's deck.
2. Choose **Study**.

When the next lesson is ready, it opens before the cards it introduces. Scroll
through it, then choose **Continue**. On Mac, Return also chooses **Continue**.
The lesson is marked read and Study moves on to its new cards. A lesson can
open even when the deck has no cards due.

New cards in the deck are introduced in course order: each lesson's practice
cards, in the order the course lists them, then the next lesson's. New cards
that aren't part of the course come after the course's cards, in their usual
order. Reading a lesson doesn't use a new-card slot and doesn't create a grade.
New cards still follow the deck's
[daily new-card limit](../scheduling/#limit-new-cards-per-day), and cards you
have already learned come back for review on their usual schedule.

If the course's lessons are in subdecks, you can select one subdeck to study
only its lessons and cards.

In **All Decks**, new cards keep their library-wide due order rather than course
order. A strict course still opens a lesson before the first new card it
introduces.

## Strict and suggested courses

Each course uses one of two kinds of gating:

- **Strict:** a lesson must be read before Study introduces the new cards that
  practice it. Those new cards have no **Skip**. While a lesson is ready to read,
  **Study Extra Cards** is not offered; read the lesson first. Converted
  Japanese Academy decks are strict.
- **Suggested:** lessons never hold cards back. The deck home names the next
  unread lesson as suggested, and Study introduces new cards in course order
  without opening lessons.

## Course progress

A deck with a course shows **Course progress** on its home:

- where you are, for example "Unit 2, lesson 3 is ready to read.", "Unit 2,
  lesson 3 is next, after today's new cards.", "Unit 2, lesson 3 is suggested
  next.", or "Every lesson is read."; and
- how many lessons you have read and how many of the course's cards have been
  introduced.

These numbers describe reading and introductions. How well you remember the
cards appears in the card counts and in [Statistics](../statistics/).

## Read a lesson

You can read any lesson outside Study. Find it in Browse on Mac, or in
**Library** on iPhone and iPad, and open its item detail. Reading a lesson there
doesn't mark it read.

Lessons usually use the built-in **Lesson** item type: a **Title** and a
**Content** field of the [Document](../content-and-media/#documents) type. A
lesson item has no cards, so it never adds to due or new counts.

A lesson document can contain headings, lists, tables, highlighted boxes,
example sentences with translations and recordings, images, audio, and
sections you open on request. Tap a small play button to hear a sentence
while keeping your place. Table columns fit their content, and long text
wraps; a table scrolls sideways only when it can't fit. A long lesson
appears progressively as you scroll.

To change a lesson's text, edit its item; see
[Edit an item](../authoring-items/#edit-an-item).

## Readings shown on request

A reading above a word, such as furigana, is either always shown or shown on
request. Readings you add with **Add Reading** are always shown. Course
lessons and cards can mark readings to show on request instead.

- A word whose reading is shown on request has a faint dotted underline. The
  space above it stays reserved, so the text doesn't move.
- Tap or click the word to show its reading. Tap or click again to hide it.
- With VoiceOver, use the **Show Readings** and **Hide Readings** actions on the
  text. A hidden reading isn't spoken.
- To show every reading without tapping, turn on **Show all readings**. On Mac
  it is in **Settings → Study** under **Reading**. On iPhone and iPad it is in
  **Settings → Study**.

## Practice audio

A course can play its practice cards' audio in sequence. When a practice card
appears, every recording on the prompt plays in order. Recordings revealed with
the answer play after you reveal it. Use **Play Audio** to replay one. With
**Reduce Motion** on, nothing plays automatically; use **Play Audio** instead.

This is a setting of the course, not of the item type. Converted Japanese
Academy courses use it. Cards of the same item type outside the course keep
their usual playback.

## Devices, backups, and exports

With [iCloud sync](../sync-reminders-widgets/#what-syncs) on, lesson progress
and courses sync to your other devices. When the same lesson is marked on two
devices, the newer change wins. When a course is changed differently on two
devices, the synced version stays in place and the other is archived on the
device as a conflict copy. **Show all readings** stays on the device where you
set it.

Every device that syncs the library must run this version. Older versions
can't read courses, lesson progress, or Document fields.

A [library backup](../troubleshooting/#back-up-and-restore-your-library)
includes courses and lesson progress. A portable deck export includes the
lesson items and their content, but not the course or your reading progress.
Deleting a deck deletes its course. Deleting a lesson item deletes its
reading progress.

## Not available yet

- Creating or editing a course, or adding lessons and practice items to one.
- Marking a lesson unread, or removing a course from a deck.
- Opening a suggested course's lesson from Study, or marking it read.
- Applying a course import to your library, or exporting a course with its deck.

---

**Next:** [Studying](../studying/)

**Related:** [Content and media](../content-and-media/) · [Command-line tools](../cli/) · [Scheduling](../scheduling/)
