import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Testing

@Suite struct ItemTypeStarterTests {
    @Test(arguments: ItemTypeStarter.allCases)
    func everyStarterIsACompleteValidUnsavedDraft(_ starter: ItemTypeStarter) throws {
        var draft = starter.makeDraft()
        // Basic is the blank starter: the learner names it.
        if starter == .basic { draft.name = "My Cards" }
        #expect(draft.originalSnapshot == nil)
        #expect(draft.validationIssues.isEmpty)
        let type = try draft.candidateItemType()
        try ItemTypeValidation.validate(type)
        #expect(!type.templates.isEmpty)
        if starter != .basic { #expect(type.name == starter.title) }
    }

    @Test(arguments: ItemTypeStarter.gallery)
    func copiesAreIndependentButShareThePortableSchema(_ starter: ItemTypeStarter) throws {
        let first = try starter.makeDraft().candidateItemType()
        let second = try starter.makeDraft().candidateItemType()
        #expect(first.id != second.id)
        #expect(Set(first.fields.map(\.id)).isDisjoint(with: second.fields.map(\.id)))
        // Unedited copies in different libraries match on portable import.
        #expect(try first.portableSchemaDigest() == second.portableSchemaDigest())
        #expect(!BuiltInItemTypes.isBuiltIn(first.id))
        #expect(starter.recipeID == "neoanki.starter.\(starter.rawValue).v1")
    }

    @Test func galleryCoversTheDocumentedStarters() {
        #expect(ItemTypeStarter.gallery.map(\.title) == [
            "Definition", "Worked Example", "Diagram", "Procedure", "Quotation", "Listening", "Practice Ladder",
        ])
    }

    @Test func definitionReverseCardIsOptInPerItem() throws {
        let type = try ItemTypeStarter.definition.makeDraft().candidateItemType()
        let field = { (name: String) in type.fields.first { $0.name == name }!.id }
        var item = Item(itemTypeID: type.id, fields: [
            .init(fieldID: field("Term"), value: .text("Entropy")),
            .init(fieldID: field("Definition"), value: .rich([Span("A measure of disorder.")])),
        ])
        #expect(CardGenerator.cards(for: item, type: type).map(\.templateID) == [type.templates[0].id])
        item.fields.append(.init(fieldID: field("Also Ask in Reverse"), value: .checkbox(true)))
        #expect(CardGenerator.cards(for: item, type: type).count == 2)
    }

    @Test func procedureOrdersOneStepPerLine() throws {
        let type = try ItemTypeStarter.procedure.makeDraft().candidateItemType()
        #expect(type.templates.map(\.interaction) == [.arrange])
        let quotation = try ItemTypeStarter.quotation.makeDraft().candidateItemType()
        #expect(quotation.templates.map(\.interaction) == [.cloze])
        let listening = try ItemTypeStarter.listening.makeDraft().candidateItemType()
        #expect(listening.fields.first?.type == .audio)
        let diagram = try ItemTypeStarter.diagram.makeDraft().candidateItemType()
        #expect(diagram.templates.map(\.interaction) == [.imageOcclusion])
    }
}

@Suite struct CardCreationExplanationTests {
    private func change(_ kind: CardCreationChange.Kind, _ reason: CardCreationChangeReason, group: Int?) -> CardCreationChange {
        let card = Card(itemID: UUID(), templateID: BuiltInItemTypes.clozeTemplateID, skill: Skill(input: .text, output: .text, operation: .recall), memory: .new(), clozeGroup: group)
        return CardCreationChange(kind: kind, key: CardGenerationKey(card), cardSetupName: "Cloze", reason: reason)
    }

    @Test func namesEachChangeAndWhy() {
        let preview = CardCreationPreview(kept: 2, added: 1, retired: 1, changes: [
            change(.added, .clozeGroupAdded(4), group: 4),
            change(.retired, .clozeGroupRemoved(3), group: 3),
        ])
        #expect(CardCreationExplanation.lines(for: preview) == [
            "Cloze: new cloze Group 4 — starts as a new card.",
            "Cloze: cloze Group 3 removed — its schedule is deleted; recorded reviews are kept.",
        ])
        #expect(CardCreationExplanation.summary(for: preview) == "Keep 2, add 1, and retire 1 cards.")
    }

    @Test func addedOnlyEditsGetALightweightSummary() {
        let preview = CardCreationPreview(kept: 3, added: 1, changes: [
            CardCreationChange(kind: .added, key: change(.added, .conditionMet, group: nil).key,
                               cardSetupName: nil, reason: .listRowAdded(list: "Examples", row: 4)),
        ])
        #expect(CardCreationExplanation.summary(for: preview) == "Adds 1 card; 3 cards keep their schedules.")
        #expect(CardCreationExplanation.lines(for: preview) == ["New Examples row 4 — starts as a new card."])
    }

    @Test func groupsRepeatedChangesAcrossItems() {
        let changes = (0..<3).map { _ in change(.retired, .cardSetupRemoved, group: nil) }
        let preview = CardCreationPreview(retired: 3, changes: changes)
        #expect(CardCreationExplanation.lines(for: preview) == [
            "Cloze: Card setup removed — its schedule is deleted; recorded reviews are kept. (3 cards)",
        ])
        let many = CardCreationPreview(added: 10, changes: (1...10).map { change(.added, .clozeGroupAdded($0), group: $0) })
        #expect(CardCreationExplanation.lines(for: many, limit: 8).last == "2 more changes not shown.")
    }
}
