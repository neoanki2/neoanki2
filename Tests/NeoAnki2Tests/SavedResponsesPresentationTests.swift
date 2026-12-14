import Foundation
import NeoAnkiCore
import NeoAnkiSharedUI
import Testing

// Both shells render `SavedResponsesScreen`; only wording and row layout differ.

@Test func macSavedResponsesKeepRecordingsWordingAndCompactRows() {
    let mac = SavedResponsesPresentation.mac
    #expect(mac.title == "Recordings")
    #expect(mac.emptyTitle == "No Recordings Yet")
    #expect(mac.deleteActionTitle == "Delete Recording")
    #expect(mac.rowLayout == .compact)
    #expect(mac.showsRefreshButton)
    #expect(mac.subtitle(responseCount: nil) == "Stored only on this Mac")
    #expect(mac.subtitle(responseCount: 1) == "1 recording · Stored only on this Mac")
    #expect(mac.subtitle(responseCount: 3) == "3 recordings · Stored only on this Mac")
}

@Test func mobileSavedResponsesKeepSavedResponsesWordingAndStackedRows() {
    let mobile = SavedResponsesPresentation.mobile
    #expect(mobile.title == "Saved Responses")
    #expect(mobile.emptyTitle == "No Saved Responses")
    #expect(mobile.deleteConfirmationTitle == "Delete this saved response?")
    #expect(mobile.storageNote == "Saved locally · Not synced")
    #expect(mobile.rowLayout == .stacked)
    #expect(!mobile.showsRefreshButton)
}

@Test func savedResponseRowsNameUntitledSources() {
    func response(_ title: String) -> StudyResponse {
        StudyResponse(id: UUID(), cardID: UUID(), itemID: UUID(), mediaHash: "hash", fileExtension: "m4a",
                      byteSize: 1, durationMilliseconds: 1_000, capturedAt: .now, submittedAt: .now,
                      sourceTitle: title)
    }
    let titled = response("Describe your day")
    let untitled = response("")
    #expect(SavedResponsesPresentation.sourceTitle(titled) == "Describe your day")
    #expect(SavedResponsesPresentation.sourceTitle(untitled) == "Untitled source")
}
