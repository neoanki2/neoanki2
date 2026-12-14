---
title: "ADR 0015: Courses on decks"
description: A course is a definition attached to one deck, with lesson progress stored per lesson and a derived order table; schema 43 converts the recognized Japanese Academy decks deterministically.
audience: developer
---

# ADR 0015: Courses on decks

- Status: Accepted
- Date: 2026-12-14
- Context: [ADR 0002]({{ '/adr/0002-cloudkit-offline-first-sync/' | relative_url }}),
  [ADR 0014]({{ '/adr/0014-shared-content-rendering-and-editing/' | relative_url }}),
  [Courses]({{ '/user/courses/' | relative_url }}),
  [Feature roadmap]({{ '/roadmap/' | relative_url }})

## Context

Before schema 43, NeoAnki2 had one ordered course, the imported Japanese
Academy, and it was recognized by convention:

- Lessons were items of a type named "Japanese Academy Lesson". Vocabulary was
  a type named "Japanese Academy Vocabulary" or a Vocabulary Set with a course
  recognition card.
- Order came from source id tags and `lesson:<unit>.<lesson>` tags. Older
  imports also put each lesson in its own deck.
- A read lesson carried the tag `neoanki:lesson-read`.
- Study logic matched these names and tags directly, and the Academy
  vocabulary cards played every audio clip in order because of their type.

Nothing else could become a course. A renamed type or edited tag silently
changed study order. Reading progress was part of the item, so it travelled
into portable deck exports and changed the item's modification time. Milestone
4 needs courses in any subject, built from the same parts.

## Decision

1. **A course is a definition attached to a deck.** `deck_courses` stores at
   most one `CourseDefinition` per deck as JSON with sorted keys. It holds a
   title, summary, optional language tag, optional attribution, gating, an
   optional practice-audio option, and ordered units. Each unit lists lessons;
   each lesson is one item and lists the practice items whose new cards it
   introduces. An item can appear only once across all courses. Lessons and
   practice items must belong to the deck or its subdecks when saved locally.
   `CourseValidation.swift` sets the limits: 200-character titles, 4,000-
   character summaries, 1,000 units, 10,000 lessons, and 100,000 referenced items.
2. **Progress is stored per lesson.** `course_lesson_progress` has one row per
   lesson item with `read_at` (null when marked unread) and `updated_at`. It is
   not part of the item, so it no longer changes the item or travels in
   portable exports. Deleting the item deletes its progress. Deleting the deck
   deletes its course; removing only the course keeps items and progress.
3. **Study reads a derived order table.** `course_item_order` maps every
   referenced item to its course deck, position, and lesson. It is rebuilt in
   the same transaction as each definition write and is never synchronized.
   New-card queries rank course items by that position when the study scope is
   a deck. All Decks keeps the library-wide due order. A library with no course
   skips the ranking, so its query plans are unchanged.
4. **Two gating modes.**
   - **Strict:** a lesson opens in Study before the first new card it
     introduces, and those cards cannot be skipped. Extra study is not offered
     while a lesson is ready.
   - **Suggested:** cards are never held back. The deck home names the next
     unread lesson as suggested.

   Reading a lesson is never a grade and uses no new-card slot. Reviews of
   introduced cards keep their schedule.
5. **Sequential practice audio is a course option.** With `practiceAudio:
   sequential`, a practice card of that course plays every distinct visible
   clip in order: prompt clips when it appears, answer clips after reveal.
   It applies only to that course's practice items; other cards of the same
   item type keep their own playback. The key is omitted when unset, so
   existing definitions keep their bytes.
6. **A built-in Lesson item type.** `CourseLessonItemType` has fixed
   identities, a required **Title** text field, and a **Content** Document
   field. It is the only item type allowed to have no card setups, so lessons
   are never scheduled. It is created on first use.
7. **Two new sync kinds.**
   - `course` is an editable resource like decks and item types. When two
     devices change the same course differently, the server version is kept
     and the local one is preserved as a conflict copy. Identical definitions
     merge without one.
   - `lessonProgress` is last writer wins by `updated_at`; a tie prefers the
     later read. It never makes a conflict copy. A local change is always
     stamped after the state it replaces, and a local state that wins is
     published again.

   Both kinds follow items in the apply order, are remapped when a cross-library
   identifier collision is resolved, and are included in backups because they
   are library tables.
8. **The schema 43 migration is deterministic.** It runs in the migration
   transaction and touches no cards, schedules, review logs, or introductions.
   - Every `neoanki:lesson-read` tag becomes a progress row stamped with the
     item's synchronized modification time, and the tag is removed without
     changing that time.
   - Lessons and vocabulary recognized by the old rules become a strict course
     with sequential practice audio on the deck that owned them. For older
     imports with one deck per lesson, that is the deck two levels above the
     lesson's deck. Units are named "Unit N" and get name-based UUIDs.
   - Every value comes from synchronized data (identities, tags, creation and
     modification times, deck structure, type definitions). Two devices that
     migrate the same library independently write identical definitions,
     progress rows, items, and item types, so sync finds nothing to reconcile.
   - A deck that already has a course, for example one synced from a device
     that migrated first, keeps it.

   After the migration, the convention exists only in
   `LegacyCourseMigration.swift`. Study logic no longer reads type names or
   source id and `lesson:` tags.

## Consequences

- **Older apps.** An app from before schema 43 can't decode `course` or
  `lessonProgress` records, or items with Document values, from an updated
  device. Every device that syncs the library must be updated.
- **Converted Academy decks.** Their lesson order, read lessons, gating, next
  lesson, and next new cards stay the same. `CourseMigrationTests` checks this
  against a fixture, including that a second device's migration writes
  identical rows.
- **Portable decks** carry lesson items and their Document values, but not the
  course definition or lesson progress.
- **No authoring yet.** Courses come from the migration or, later, the course
  importer. There is no screen to create or edit one, mark a lesson unread, or
  remove a course, and the importer's `--apply` is not implemented.
- **Suggested courses** have no Study step yet: their lessons open from the
  Library, and nothing in the app marks them read.

## Future improvements

- A course editor on Mac and iOS, including adding lessons and practice items.
- Applying an importer plan to the library and writing a `.neodeck`.
- Course definitions in portable decks, so a course can be shared.
- Prerequisites, previews, and revisions, as Milestone 4 describes.
