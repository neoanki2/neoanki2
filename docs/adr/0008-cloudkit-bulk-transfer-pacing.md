---
title: "ADR 0008: Paced CloudKit bulk transfers and local transfer metrics"
description: Share one CloudKit request budget across sync workers, keep capacity for reviews and undos, coalesce superseded card snapshots, and measure transfers on the device.
audience: developer
---

# ADR 0008: Paced CloudKit bulk transfers and local transfer metrics

- Status: Accepted; amended by [ADR 0009]({{ '/adr/0009-review-schedules-ahead-of-bulk-sync/' | relative_url }})
- Date: 2026-12-09
- Extends: [ADR 0002]({{ '/adr/0002-cloudkit-offline-first-sync/' | relative_url }})

## Context

On December 9, 2026, a scheduler migration replayed 20,100 card schedules.
Hours later, 12,462 card snapshots were still queued on the Mac, and CloudKit
had returned HTTP 429 for more than six hours. Large deck imports have the same
shape: back-to-back record batches and one server lookup per attachment. Every
sync worker (upload, download, attachments, statistics, learning time, Known
Words) used the same container. Nothing limited their combined request rate,
and nothing kept a review or undo from waiting behind bulk traffic. Apple
publishes the throttling behavior but not the quotas
([TN3162](https://developer.apple.com/documentation/technotes/tn3162-understanding-cloudkit-throttles)).

A first fix, already merged, rotates the post-throttle recovery probe so
queued downloads can proceed after a throttled upload. It also confirms
overlapping records in persisted batches of 200.

## Decision

### One request budget per sync service

`CloudRequestPacer` is a token bucket shared by all workers of an
`OfflineFirstSyncService`. Every CloudKit call is charged before it starts:
two requests for each record batch (lookup and send), one for each zone page,
confirmation batch, attachment download, and batched attachment lookup, and
one or two for each attachment upload.

Requests have one of two classes:

- **Priority**: zone reads, uploads whose batch contains a review or review
  undo, and confirmation batches containing them. These are never delayed by
  the budget. They may overdraw it, which then delays bulk work. ADR 0009 adds
  the graded card snapshots that travel with reviews.
- **Bulk**: other record batches, confirmations, attachment transfers, and
  (since ADR 0009) the activity zones.
  These run only while the bucket stays above a reserve. Otherwise the worker
  records a deferral and schedules a wake-up for when the tokens refill. It
  holds no request open while waiting. A later local change re-evaluates the
  queue, so a new review never waits for a bulk wake-up.

The production policy allows a 30-request burst and three requests per second,
with 10 reserved for priority work. Pacing uses the injectable `SyncTiming`
clock, so tests can replay it exactly.

### CloudKit's deadline first, then progressive bulk backoff

`CKError.retryAfterSeconds`, including the largest value from partial
failures, still sets one deadline for every worker (ADR 0002). No worker may
start a new request before it. A worker already preparing a request when
another worker is throttled checks the deadline again and re-queues itself. If
CloudKit throttles without a deadline, the wait doubles from five seconds up
to one minute.

Concurrent rejections count as one throttle episode. After repeated episodes,
bulk work also waits past CloudKit's deadline: 15 seconds after the second,
doubling to a 15-minute maximum. ADR 0009 counts only rejected bulk requests
as episodes and gives activity zones their own deferral. Priority work resumes as soon as CloudKit's
deadline passes. A recovery probe that the budget postponed made no request,
so it does not clear the deadline. The next queued operation takes the probe.
Each 20 successful attempts forgive one step of the streak.

### Coalesce superseded card snapshots

A card record is a complete, mutable state snapshot. Only the newest unsent
snapshot of each card is kept, both when changes are appended to the durable
queue and before each upload. This is safe because:

- conflict detection compares the server with `serverBaseline`, which an
  unsent snapshot never changes, so the newest snapshot is checked against the
  same server version. If there is a conflict, the newest local state is the
  preserved copy;
- acknowledgements and inbound confirmation are keyed by exact content. Every
  version of a card with an in-flight upload is kept until that upload ends;
- reviews and undos are separate immutable records and are never removed.
  Deletions and attachments are not coalesced, and no snapshot is coalesced
  across a deletion.

### Batch attachment lookups

Before uploading a run of attachments, the media worker looks up the server
state of up to 200 of them in one `records(for:)` call. Each following upload
uses its entry once. Entries expire after five minutes and are cleared when
the transport stops. A stale entry is safe: the conditional save reports a
server change, which is handled like a concurrent upload from another device.

### Durable checkpoints and device-local metrics

`SyncTransferMetrics` is stored in `cloud-sync-diagnostics.plist` next to the
sync metadata and is never uploaded. It holds:

- requests, throttles, and deferrals for each operation;
- the largest queue depth and the start, finish, and peak depth of each bulk
  transfer (a queue larger than one batch);
- review delivery latency, from the local commit until iCloud accepts the
  record;
- the number of superseded card snapshots skipped;
- the pacing checkpoint: CloudKit's deadline, the bulk hold, and the streak.

A relaunch restores the checkpoint before any request, so quitting the app
cannot bypass a retry deadline. Record queues already resume from the durable
inbox, outbound queue, and zone token (ADR 0002). The new attachment lookup
cache is deliberately not durable. Losing it costs one extra lookup.

Reports contain counts, durations, and timestamps only, never identifiers or
content. **Copy Sync Details** in Mac iCloud settings (Troubleshooting) and in
iPhone/iPad Settings (iCloud Sync) puts the report on the clipboard. It adds no
new status surface.

## Verification

`BulkSyncSimulationTests` runs the production service, metadata store, SQLite
adapter, and repositories for a Mac and a phone against a fake private
database. The fake has an account-wide request quota and scripted HTTP 429
responses. One device imports cards with attachments while both devices study
and undo. The run relaunches the Mac in the middle of the import. The test
asserts the following:

- each review or undo reaches the other device within a bounded number of
  one-second rounds;
- no device starts a call before the deadline it was given;
- the import finishes;
- both libraries match, including review history and schedules;
- every attachment is installed.

A separate run simulates a scheduler migration that replays every card twice
while CloudKit throttles. It asserts that only the newest snapshot of each
card is sent and that reviews go first. The PR lane runs a scaled-down version
of each. `fullScaleBulkImportCampaign` (20,000 cards) and
`fullScaleBulkMigrationCampaign` (20,100 replays) run in extended validation.

Live CloudKit verification is a manual release check that needs a Mac and an
iPhone signed in to the same test account. Import a 20,000-card deck with
attachments on one device while studying on both, interrupt and resume the
import, and compare the libraries and Copy Sync Details on both devices.

## Rejected alternatives

- **Per-worker limits**: workers would still compete without a shared view,
  and none could reserve capacity for reviews.
- **A separate zone or queue for reviews**: this would change the record
  schema and add cross-zone ordering problems. Classifying requests keeps one
  library zone.
- **Pacing downloads**: during an import, reviews arrive in server change order
  behind the new records. Slowing zone reads would delay reviews.
- **Uploading metrics to iCloud**: diagnostics would create CloudKit traffic
  of their own, and they are only needed for troubleshooting.
- **Moving off CloudKit now**: keep CloudKit until realistic imports still
  delay reviews after batching and pacing.

## Consequences

Bulk imports and migrations take longer to finish, but they no longer compete
with study history. The pacing constants are estimates and may need tuning
from live diagnostics. Request counts in reports are estimates. CKSyncEngine
can split a send internally, and the final page of a zone read may be counted
as one extra request.
