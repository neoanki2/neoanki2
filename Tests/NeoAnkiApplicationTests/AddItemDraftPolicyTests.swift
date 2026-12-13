import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Testing

/// The New Item decisions both native shells share: when a type or deck
/// change asks first, and which draft the duplicate lookup reads.
@Suite struct AddItemDraftPolicyTests {
    private let front = FieldDef(name: "Front", type: .text, isRequired: true)
    private let back = FieldDef(name: "Back", type: .text)
    private let basic: ItemType

    init() { basic = ItemType(name: "Basic", fields: [front, back], templates: []) }

    private func draft(_ edit: (inout ItemEditorDraft) -> Void = { _ in }) -> ItemEditorDraft {
        var draft = ItemEditorDraft(newItemOf: basic)
        edit(&draft)
        return draft
    }

    @Test func onlyEnteredContentCountsAndTagsDoNot() {
        #expect(!AddItemDraftPolicy.hasEnteredContent(draft().snapshot))
        #expect(!AddItemDraftPolicy.hasEnteredContent(draft { $0.snapshot.tags = ["Kept"] }.snapshot))
        #expect(!AddItemDraftPolicy.hasEnteredContent(draft { $0.setText(" \n ", for: front.id) }.snapshot))
        #expect(!AddItemDraftPolicy.hasEnteredContent(draft { $0.setMediaDescription("  ", for: front.id) }.snapshot))
        #expect(AddItemDraftPolicy.hasEnteredContent(draft { $0.setText("swift", for: back.id) }.snapshot))
        #expect(AddItemDraftPolicy.hasEnteredContent(draft { $0.setMediaDescription("An oak", for: front.id) }.snapshot))
    }

    @Test func aTypeChangeAsksOnlyWhenContentWouldBeCleared() {
        let current = basic.id, other = UUID()
        #expect(AddItemDraftPolicy.typeSelection(from: current, to: current, draft: draft().snapshot) == .unchanged)
        #expect(AddItemDraftPolicy.typeSelection(from: current, to: other, draft: draft().snapshot) == .apply)
        #expect(AddItemDraftPolicy.typeSelection(from: current, to: nil, draft: draft { $0.snapshot.tags = ["Kept"] }.snapshot) == .apply)
        #expect(AddItemDraftPolicy.typeSelection(from: current, to: other, draft: draft { $0.setText("swift", for: front.id) }.snapshot)
            == .confirmClearingContent)
    }

    @Test func aDeckChangeAsksOnlyWhenTheTypeIsUnavailableForEnteredContent() {
        let typed = draft { $0.setText("swift", for: front.id) }.snapshot
        #expect(AddItemDraftPolicy.deckSelection(draft: draft().snapshot, currentItemTypeID: basic.id, availableItemTypeIDs: [])
            == .apply(resolvesItemType: true))
        #expect(AddItemDraftPolicy.deckSelection(draft: typed, currentItemTypeID: basic.id, availableItemTypeIDs: [basic.id])
            == .apply(resolvesItemType: false))
        #expect(AddItemDraftPolicy.deckSelection(draft: typed, currentItemTypeID: basic.id, availableItemTypeIDs: [UUID()])
            == .confirmTypeUnavailable)
        #expect(AddItemDraftPolicy.deckSelection(draft: typed, currentItemTypeID: nil, availableItemTypeIDs: [])
            == .apply(resolvesItemType: false))
    }

    @Test func theDuplicateCandidateNeedsACompleteDraftWithAFirstFieldKey() throws {
        #expect(AddItemDraftPolicy.duplicateCandidate(draft().snapshot, itemType: basic) == nil)
        #expect(AddItemDraftPolicy.duplicateCandidate(draft { $0.setText("swift", for: back.id) }.snapshot, itemType: basic) == nil,
                "Missing the required first field")
        let typed = draft { $0.setText("swift", for: front.id) }
        let candidate = try #require(AddItemDraftPolicy.duplicateCandidate(typed.snapshot, itemType: basic))
        #expect(candidate.id == basic.id, "Stable while typing, so the lookup task is not restarted needlessly")
        #expect(candidate.value(for: front.id) == .text("swift"))
        #expect(typed.duplicateCandidate == candidate)
    }
}
