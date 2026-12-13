import Foundation
import NeoAnkiApplication
import NeoAnkiFeatures
import Testing

@Suite struct SyncStatusPresentationTests {
    @Test func everyStatusHasTheDocumentedSettingsWording() {
        #expect(SyncStatusPresentation.title(.offline) == "Offline")
        #expect(SyncStatusPresentation.title(.syncing) == "Syncing")
        #expect(SyncStatusPresentation.title(.current(lastSync: nil)) == "Current")
        #expect(SyncStatusPresentation.title(.accountUnavailable) == "Account unavailable")
        #expect(SyncStatusPresentation.title(.waitingForCloud(retryAt: .now)).hasPrefix("iCloud busy · retries at "))
        #expect(SyncStatusPresentation.title(.reconcilingCardUpdates(pendingUploads: 1, pendingIncoming: 0, retryAt: nil))
            == "Library and reviews up to date")
        // Both shells say the same thing; the Sync Issues row carries the count.
        #expect(SyncStatusPresentation.title(.needsAttention(issueCount: 1)) == "Needs attention")
        #expect(SyncStatusPresentation.title(.needsAttention(issueCount: 3)) == "Needs attention")
        #expect(SyncStatusPresentation.needsAttention(.needsAttention(issueCount: 2)))
        #expect(!SyncStatusPresentation.needsAttention(.offline))
        #expect(SyncStatusPresentation.symbol(.needsAttention(issueCount: 1)) == "exclamationmark.icloud")
    }

    @Test func reconciliationAndAttachmentLinesCountOnlyPendingWork() {
        let status = SyncStatus.reconcilingCardUpdates(pendingUploads: 2, pendingIncoming: 0, retryAt: nil)
        #expect(SyncStatusPresentation.reconciliationLines(status) == ["2 card updates to upload"])
        #expect(SyncStatusPresentation.retryLine(status) == nil)
        #expect(SyncStatusPresentation.reconciliationLines(.syncing).isEmpty)
        let retrying = SyncStatus.reconcilingCardUpdates(pendingUploads: 0, pendingIncoming: 4, retryAt: .now)
        #expect(SyncStatusPresentation.reconciliationLines(retrying) == ["4 card updates to apply"])
        #expect(SyncStatusPresentation.retryLine(retrying)?.hasPrefix("iCloud retries at ") == true)
        #expect(SyncStatusPresentation.attachmentUploads(1) == "1 attachment to upload")
        #expect(SyncStatusPresentation.attachmentDownloads(3) == "3 attachments to download")
    }

    @Test func consentAsksBeforeTheFirstMergeOnEveryPlatform() {
        #expect(SyncConsentCopy.enableAction == "Enable iCloud Sync…")
        #expect(SyncConsentCopy.title == "Enable iCloud Sync?")
        #expect(SyncConsentCopy.confirm == "Create Backup & Enable")
        #expect(SyncConsentCopy.decline == "Not Now")
        #expect(SyncConsentCopy.message.contains("verified local backup"))
    }
}
