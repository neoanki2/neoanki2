import CloudKit
import Foundation
import NeoAnkiApplication
@testable import NeoAnkiCloudSync
import NeoAnkiCore
import Testing

struct SyncIssuePresentationTests {
    /// The exact shape written by releases before issue details existed.
    private let legacyJSON = """
    {"id":"6F1D8B3C-0E1A-4C2B-9A55-0B6B3A6E7D10","kind":"invalidRemoteChange","resourceID":"sync-batch",
     "summary":"Sync work was preserved for recovery: invalidPayload(\\"card-1\\")","createdAt":786000000}
    """

    @Test func legacyIssueDecodesAndHidesRawErrorBehindTechnicalDetails() throws {
        let issue = try JSONDecoder().decode(SyncIssue.self, from: Data(legacyJSON.utf8))
        #expect(issue.detail == nil && issue.cause == nil)
        let presentation = SyncIssuePresentation(issue)
        #expect(presentation.group == .incoming)
        #expect(presentation.title == "Some Changes Couldn’t Be Applied")
        #expect(!presentation.message.contains("invalidPayload"))
        #expect(presentation.nextStep.contains("Retry"))
        #expect(presentation.technicalDetail.contains("invalidPayload(\"card-1\")"))
        #expect(presentation.technicalDetail.contains("Reference: sync-batch"))
    }

    @Test func newFieldsRoundTripAndUnknownFutureCauseIsIgnored() throws {
        let issue = SyncIssue(kind: .mediaFailure, resourceID: "sync-media", summary: "Plain",
                              detail: "CKError 25", cause: .storageFull)
        let decoded = try JSONDecoder().decode(SyncIssue.self, from: JSONEncoder().encode(issue))
        #expect(decoded == issue)

        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(issue)) as? [String: Any])
        object["cause"] = "somethingFromTheFuture"
        let future = try JSONDecoder().decode(SyncIssue.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(future.cause == nil)
        #expect(future.detail == "CKError 25")
    }

    @Test func metadataWrittenByAnOlderReleaseStillLoads() throws {
        let issue = try JSONDecoder().decode(SyncIssue.self, from: Data(legacyJSON.utf8))
        let plist = try PropertyListEncoder().encode(SyncMetadata(issues: [issue]))
        let loaded = try PropertyListDecoder().decode(SyncMetadata.self, from: plist)
        #expect(loaded.issues == [issue])
    }

    @Test func issuesGroupByWhatTheLearnerCanDo() {
        let copy = SyncConflictCopy(resourceKind: "item", originalResourceID: "i", sourceDeviceID: "mac",
                                    payload: Data([1]))
        let issues = [
            SyncIssue(kind: .invalidRemoteChange, resourceID: "sync-upload", summary: "",
                      createdAt: Date(timeIntervalSince1970: 1)),
            SyncIssue(kind: .itemConflict, resourceID: "i",
                      summary: "A change from another device was accepted. Your prior version is preserved.",
                      conflictCopy: copy),
            SyncIssue(kind: .invalidRemoteChange, resourceID: "sync-statistics", summary: ""),
            SyncIssue(kind: .mediaFailure, resourceID: "sync-batch", summary: ""),
        ]
        #expect(issues.groupedForDisplay().map(\.group) == [.conflicts, .outgoing, .attachments, .history])
        let conflict = SyncIssuePresentation(issues[1])
        #expect(conflict.nextStep.contains("Restore as New Copy"))
        #expect(conflict.title == "An Item Changed on Two Devices")
    }

    @Test func storageFullFailuresTellTheLearnerToFreeICloudSpace() {
        let quota = CKError(.quotaExceeded)
        #expect(OfflineFirstSyncService.failureCause(quota) == .storageFull)
        let summary = SyncIssuePresentation.summary(kind: .invalidRemoteChange, resourceID: "sync-upload",
                                                    cause: .storageFull)
        let issue = SyncIssue(kind: .invalidRemoteChange, resourceID: "sync-upload", summary: summary,
                              detail: OfflineFirstSyncService.technicalDetail(quota), cause: .storageFull)
        let presentation = SyncIssuePresentation(issue)
        #expect(presentation.title == "iCloud Storage Is Full")
        #expect(presentation.message == summary)
        #expect(presentation.nextStep.contains("Free up iCloud storage"))
        #expect(presentation.technicalDetail.contains("CKError"))
    }

    @Test func failureCausesClassifyAdapterAndDatabaseErrors() {
        #expect(OfflineFirstSyncService.failureCause(SQLiteLibrarySyncError.unknownResourceKind("x")) == .newerFormat)
        #expect(OfflineFirstSyncService.failureCause(SQLiteLibrarySyncError.invalidAsset("x")) == .invalidData)
        #expect(OfflineFirstSyncService.failureCause(DatabaseError.deckNotFound(UUID())) == .missingDependency)
        #expect(OfflineFirstSyncService.failureCause(CocoaError(.fileReadUnknown)) == .unknown)
    }
}
