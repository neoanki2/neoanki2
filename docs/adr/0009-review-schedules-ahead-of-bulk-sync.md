---
title: "ADR 0009: Graded card schedules ahead of bulk sync, and isolated activity zones"
description: Upload a graded card's schedule with its review, keep activity-zone throttles out of library pacing, settle held remote card schedules, and recover pacing state saved by 1.0.371.
audience: developer
---

# ADR 0009: Graded card schedules ahead of bulk sync, and isolated activity zones

- Status: Accepted; amended by [ADR 0010]({{ '/adr/0010-apply-staged-sync-changes-locally/' | relative_url }})
- Date: 2026-12-09
- Amends: [ADR 0008]({{ '/adr/0008-cloudkit-bulk-transfer-pacing/' | relative_url }})

## Context

After 1.0.371 (ADR 0008), a Mac showed 47 cards due and the paired iPhone
showed 72. The Mac's saved sync state, read at 18:03 local time, showed the
following:

- 11,555 queued card snapshots, mostly left over from the morning's scheduler
  migration. 110 of the 379 cards graded on the Mac that day were among them.
  Their reviews had reached iCloud, but each card snapshot waited in the
  first-in, first-out bulk queue.
- 10,010 staged incoming card records. Every one was held because the Mac had
  its own queued snapshot of the same card. 9,804 were the Mac's own records
  echoed back, identical to the server copy it already had. 206 came from the
  iPhone. Confirmation reads skipped held records, so nothing could apply
  until the Mac's whole upload backlog had drained.
- Since launch, the statistics and learning-time zones had each made 53
  requests, and CloudKit had throttled all 53. Library reads made 77 requests
  with no throttles. Library uploads made 4 requests and had 81 deferrals.
  The throttle streak was 54, and the bulk hold was at its 15-minute maximum.

The cause was in recovery. Activity zones were priority requests, so each
recovery rotation sent their probes, and CloudKit throttled every one. Each
throttle became a new library episode: it raised the shared streak and
extended the bulk hold. The library upload probe was bulk work, so the hold
deferred it, and a deferred probe proves nothing. Library uploads almost never
ran.

## Decision

### A grade's card schedule travels with its review

The metadata store marks a queued card snapshot as graded when a review or an
undo for that card is staged in the same pass. A grade commits the review and
the card in one transaction, so both are staged together. An undo record names
its review, and the store finds that review's card in the same pass, in the
queue, or in the server baseline. The marks are kept in the sync metadata and
cleared when the marked snapshot leaves the queue. When newer snapshots
replace older ones, the mark stays with the card.

Upload batches are ordered reviews and undos first, then graded snapshots of
cards already in iCloud, then everything else as before. A batch that starts
with this urgent part is a priority request. If bulk pacing or a bulk hold
would postpone the rest of the batch, only the urgent part is sent, and the
backlog wakes up when pacing allows. A migration or import backlog therefore
never delays a graded schedule; only CloudKit's own retry deadline does.

Receivers already repair schedules from review history. The card record is
still needed for the full card state, such as the scheduler parameter set and
suspension, and for devices that receive the card record before the review.

### Activity zones are the lowest priority and back off on their own

Statistics, learning time, and Known Words now use the bulk budget, so they
wait out any bulk hold. They never act as recovery probes: recovery rotates
only between library upload, download, and attachments. If only activity work
is waiting when the deadline passes, a library zone read serves as the probe.

A throttled activity zone waits for its own CloudKit deadline and then backs
off progressively, using the same doubling steps as the bulk backoff, up to
15 minutes. It does not set the shared deadline and does not change the
library throttle streak or the bulk hold. In the investigation, CloudKit
rejected every activity-zone call while library reads kept succeeding.
Library work that CloudKit throttles still sets the shared deadline for every
worker (ADR 0002).

### Only rejected bulk work extends the bulk hold

A throttled priority request, such as a zone read or a review upload, honors
CloudKit's deadline. It no longer raises the streak or extends the bulk hold.
Otherwise frequent zone reads could keep pushing back a backlog that has not
had a turn. Each hold now ends unless the bulk work itself is throttled
again, so bulk uploads get at least one attempt every 15 minutes even under
sustained throttling. Priority uploads can send as soon as CloudKit's deadline
passes.

### Remote card schedules are not held behind the local backlog

Before confirmation reads and before each apply pass, the store settles staged
library records that a queued local snapshot is holding:

- A staged record with the same content as the server baseline carries no
  change. It is retired without a confirmation read. On the Mac, this covers
  the 9,804 echoes.
- A card snapshot from another device that differs from the baseline is a
  newer server version. Uploading the local snapshot would meet exactly that
  conflict, and the existing rule accepts the server version and preserves
  the local one as a conflict copy (ADR 0002). The store applies that outcome
  now: it records the copy, drops the queued snapshot, and the next inbox pass
  applies the remote card. Review history still reconciles the schedule, and
  card conflict copies are archived automatically.
- Records still awaiting confirmation, and snapshots whose upload is in
  flight, keep the ordinary path. A held remote card that needs confirmation
  is read first, as priority work.

`beginUpload` returns only records that are still queued. An upload that was
being prepared can therefore never send a snapshot that was settled in the
meantime.

### Recovering state saved by 1.0.371

- On first load, metadata without graded marks gets them once. Each queued
  snapshot of a card already in iCloud is marked if its last grade differs
  from the server copy. Schedule replays and bulk edits keep the last grade.
  On the investigated Mac, this marks 100 cards.
- A relaunch honors the saved CloudKit deadline exactly. It restores at most 3
  steps of the saved throttle streak, and caps the saved bulk hold at the
  deadline plus that streak's backoff (30 seconds). The saved streak cannot
  show which throttles came from activity zones, and real library throttles
  rebuild the backoff within a few episodes. Pacing state built up within the
  running process is kept as is.

## Verification

`BulkSyncSimulationTests` runs the production service, metadata store, SQLite
adapter, and repositories:

- `gradedSchedulesOvertakeAMigrationBacklogUnderThrottling`: a 1,199-snapshot
  backlog meets repeated throttle episodes and a statistics zone that CloudKit
  always rejects. A fresh grade on the Mac reaches iCloud as a card record,
  and the phone shows the same card and due date within 6 one-second rounds,
  while more than half of the backlog is still queued. The backlog then
  drains. `fullScaleBulkGradedScheduleCampaign` repeats this with 12,500 cards
  in the extended lane, with a bound of 15 rounds (observed: 6, with 12,499
  snapshots still queued).
- `upgradedStateSendsGradedCardsFirstAndCapsTheStaleBulkHold`: relaunches into
  1.0.371-style metadata (no marks, streak 59, a 15-minute hold) and checks
  three things. No call is made before the saved deadline. The graded cards
  upload within 5 seconds after it. The backlog starts within 2 minutes.
- `remoteScheduleIsNotHeldBehindTheLocalBacklog`: the phone's newer card
  applies on the Mac within 5 rounds, while the Mac's bulk uploads cannot run.
- `throttledActivityZonesDoNotParalyzeLibraryUploads`: a 2,010-snapshot backlog
  drains while statistics are always throttled. The streak stays at 0, and
  the zone makes at most 12 attempts in 30 minutes.

## Consequences

Activity-zone data (statistics, learning time, Known Words) can reach other
devices up to 15 minutes later while CloudKit rejects those zones or while
bulk work is on hold. That data is local-first and not needed for scheduling.
Remote card snapshots that win under the existing conflict rule now apply
before the local backlog drains, so the losing local snapshot is archived
earlier rather than after a long wait.
