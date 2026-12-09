---
title: "ADR 0010: Apply staged sync changes without waiting for CloudKit"
description: Remote changes already staged on a device apply locally after an upload or at launch, and waiting attachments no longer turn a card reconciliation into thousands of sync issues.
audience: developer
---

# ADR 0010: Apply staged sync changes without waiting for CloudKit

- Status: Accepted
- Date: 2026-12-10
- Amends: [ADR 0009]({{ '/adr/0009-review-schedules-ahead-of-bulk-sync/' | relative_url }})

## Context

After 1.0.372 (ADR 0009), the Mac and the iPhone showed the same due counts,
but the iPhone's **Copy Sync Details** reported "16421 sync issues". The
Mac's queues were empty. A read-only copy of the iPhone's sync metadata,
taken at 21:46 and again at 21:55 UTC, held the following:

- 4,394 queued card snapshots: stale migration snapshots whose cards the Mac
  had since changed.
- 12,037 staged incoming records: 11,992 card schedules from the Mac and 45
  attachments. No queued local snapshot held any of them, and only 72
  awaited a confirmation read.
- 16,530 card conflict issues, every one for a card that was still staged.
  They were recorded at 21:33 and 21:44, when uploads met the Mac's newer
  versions.
- Since launch, 76 upload requests (33 throttled) and only 63 zone reads in
  six hours.

Replaying that copy through the production service, SQLite adapter, and
repository on a Mac applied all 11,920 ready records in one pass, about 7
seconds, even with every upload throttled. Nothing in the data blocked the
apply. Nothing on the phone had changed between the two copies.

Two causes combined:

1. `CKSyncEngineTransport.prepareOutgoing` records an upload's conflicts, and
   stages the newer server versions, before it sends the batch. When
   CloudKit then throttled the send, nothing applied those staged versions.
   Only a zone read applied staged records, and zone reads were waiting
   for CloudKit's retry deadline and recovery rotation. Changes already on
   the device waited for the network.
2. Card conflict copies are archived automatically once the card's staged
   server version applies. Until then, status reports a card reconciliation
   ("reconciling card updates") only when every queued and staged record is
   an update of a card already in iCloud. The 45 waiting attachments broke
   that rule, so status counted the 16,530 automatic conflicts as sync
   issues.

## Decision

- Applying staged records is local work. It no longer requires a CloudKit
  request. The service applies every staged record that does not await
  confirmation:
  - when library preparation finishes at launch, before any CloudKit
    request;
  - after an upload batch, whether CloudKit accepted it or rejected it.
    Conflicts are staged before the send, so a throttled send can still
    leave newer server versions ready.
- This pass uses the same serialized local apply as a zone read, including
  the settlement of held card snapshots (ADR 0009). A failure in this pass
  never fails the upload or the launch. The next zone read retries the apply
  and reports the error.
- Records that need a confirmation read, and attachments, keep the ordinary
  zone-read and attachment paths.
- Attachments have their own queue and progress. The card reconciliation
  status ignores them, so waiting files no longer turn automatic card
  conflicts into sync issues.

## Verification

- `OfflineFirstSyncServiceTests.conflictReplacementsStagedByAThrottledUploadApplyWithoutAZoneRead`:
  the upload stages a newer server card and is throttled, and the zone read
  is throttled too. The card applies anyway, its conflict is archived, and
  status waits for CloudKit. The test fails without the change.
- `SyncMetadataStoreTests.waitingAttachmentsDoNotHideACardReconciliation`:
  queued and staged attachments leave the card backlog status in place.
- The iPhone's copied state was replayed with every CloudKit request
  throttled. With the change, launch preparation applied its ready records
  in 12 seconds on a Mac: 117 records stayed staged (72 awaiting
  confirmation and 45 attachments), and 73 issues remained. Without the
  change, all 12,037 stayed staged and 16,531 issues remained.

## Consequences

The phone's issue count drops to the few records that still need
confirmation as soon as the app launches or attempts an upload. Its remaining
stale snapshots still go through upload attempts. Most of those meet newer
server versions and are archived as conflict copies.
