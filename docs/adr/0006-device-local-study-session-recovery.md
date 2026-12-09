---
title: "ADR 0006: Device-local study session recovery and ordered undo"
description: Persist an unsynchronized snapshot of an ordinary study session, revalidate it against live library state on resume, and keep a bounded ordered undo history.
audience: developer
---

# ADR 0006: Device-local study session recovery and ordered undo

- Status: Accepted, amended 2026-12-09 (no visible resume offer)
- Date: 2026-12-09

## Context

`StudySessionState` deliberately had no persistence dependency. Reviews are
committed one at a time, so quitting never lost a grade, but it did lose the
queue position and order (including skips), failed cards waiting for their
in-session repeat, the single pending undo, and the response being typed.
Backgrounding only paused timing. Undo covered one grade, and a mistaken grade
needed Undo followed by a second grade.

A session is personal working state for one screen on one device. The library
synchronizes through CloudKit as an offline-first replica ([ADR 0002]({{ '/adr/0002-cloudkit-offline-first-sync/' | relative_url }})).
Session contents become stale as soon as another device reviews, edits, or
deletes cards.

## Decision

### Snapshot, not synchronized state

An ordinary study session writes a `StudySessionSnapshot` beside its library
(`StudySessions/session.json` in the library directory) after every committed session change:
grade, undo, skip, discard, saved response, lesson completion, and a reload
that changes the queue. The current card's response is written separately to
`draft.json` as it changes and when the app leaves the foreground.

The snapshot contains only identities and bookkeeping: library ID, scope,
title, start and save time, remaining card/item IDs in session order (bounded
to 1,000 entries), pending repeat IDs, the undo stack, and the review and
membership counters. It contains no card content or scheduling memory except
each undo entry's post-review memory, which is used only as a validation token.

The snapshot is never synchronized. Synchronizing it would turn per-screen UI
state into a multi-writer resource with no meaningful merge, and it would be
invalidated anyway by the reviews it describes. The reviews, reverts, and
statistics events it refers to already synchronize through the normal journal.
Snapshots are best-effort cache: a failed or missing write loses only the
ability to resume.

There is one slot per library on a device. A session writes it only after it
has progress (a grade, a saved response, undo history, or a draft), so opening
another deck to look does not replace it. Completing a session clears it.
Ending early keeps it so Study can continue from it. Extra Study batches are not
persisted because their eligibility is defined at batch start.

### Continuing is what Study does

There is no separate resume offer, Resume button, or Discard action. A
"session" is an internal concept; the learner just studies. When the learner
chooses Study for a scope on Mac, iPhone, or iPad,
`StudyFeatureModel.continueOrStart(scope:title:)` loads the snapshot and, if it
is valid and was saved for that same scope, restores it as described below.
Otherwise Study starts normally:

- An invalid snapshot (see below) is deleted first.
- A valid snapshot for a different scope is left in place. Study for the
  requested scope starts fresh and replaces the slot once it has progress of
  its own, so a quick look at another deck does not lose the learner's place.
- Launching the app never opens study by itself.

The original design showed a Home card ("Resume *Scope* session" with Resume and
Discard). It was removed because it exposed an implementation term and asked
the learner to manage state that Study can handle on its own. Discard is not
needed: committed reviews are never affected by the snapshot, the snapshot
expires with the study day, and finishing or studying another scope replaces it.

### Validation on restore

Restoring is a pure transition, `StudySessionState.restore(_:due:hydrated:)`,
fed by two live reads: the scope's current due queue and individual item
snapshots for undoable or repeating cards that the due query may omit.

- A snapshot from another library, an older format, another study day (using
  the current rollover setting), or more than 24 hours ago is discarded and a
  fresh session starts.
- Remaining cards keep their saved order if they are still due. A card that
  was reviewed elsewhere is no longer due, and a deleted, suspended, or retired
  card cannot be read; both drop out. A card this session failed stays if it is
  still in learning or relearning.
- Due cards the snapshot did not contain follow at the end, as the in-memory
  session's own end-of-queue due check would add them.
- Content always comes from the live read, so edits made elsewhere appear.
- The undo stack is kept newest-first until the first entry whose card cannot be
  read or whose newest session grade no longer matches the live memory (it was
  reviewed, undone, or reset elsewhere). Older grades of the same card are valid
  only through the newer ones, so only the newest entry per card is compared.
- A restored draft applies only if the restored current card is the draft's
  card. Choices and arrangements must still match the rebuilt interaction.

### Ordered undo

`pendingGradeUndo` became `undoStack`, bounded to 25 entries. Every reviewed
queue position from the oldest entry to the current index belongs to exactly
one entry, so popping restores each earlier position and the session walks
forward again. Skip keeps the history because it reorders only unreviewed
positions. A saved audio submission clears it because Undo cannot remove the
response and would otherwise show the completed card again. An item reload
that retires an undoable card truncates the history at that card.

Undo still calls `revertReview`, which reverts only the newest unreverted review
of a card and synchronizes the revert. If another device's newer review of the
same card has arrived, the revert is rejected; the session clears its undo
history and reports that the grade can no longer be undone rather than
overwriting the other device.

**Change Grade** is Undo followed by a grade of the same card, in one action.
The replacement reuses the original attempt's duration, prompt/answer time, and
check result. These are two journaled operations, not one transaction: if the
replacement fails to save, the card remains revealed and ungraded.

### Answer correction

**I Was Right** changes an automatic `.incorrect` judgment to `.correct` for the
current attempt only. The learner still chooses the grade. The review's
`checkedCorrect` statistic is recorded as `true`. The card's accepted answers
are not changed. Self-graded and unavailable checks cannot be overridden.

## Consequences

- Choosing Study costs one snapshot file read before the normal start. When it
  continues, restoring costs one due-queue read plus at most one item read per
  undoable or repeating card, bounded by the undo depth and the repeat set.
- Session Statistics after continuing start a new learning-time session.
- A learner cannot explicitly abandon their place; studying the same scope
  always continues it until it completes, expires, or is replaced.
- Unsaved audio drafts are not restored. The recorder owns a temporary file
  and audio session per platform, and restoring it is a separate change.
- A correction from review history outside the active session is not part of
  this decision.
