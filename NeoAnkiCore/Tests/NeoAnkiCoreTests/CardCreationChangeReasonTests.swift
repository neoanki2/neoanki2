import Foundation
import Testing
@testable import NeoAnkiCore

@Suite struct CardCreationChangeReasonTests {
    private let cloze = BuiltInItemTypes.cloze

    private func clozeItem(id: UUID, groups: [Int]) -> Item {
        let text = "alpha beta gamma delta"
        return Item(id: id, itemTypeID: cloze.id, fields: [
            .init(fieldID: BuiltInItemTypes.clozeTextFieldID, value: .cloze(text, blanks: groups.enumerated().map {
                ClozeSpan(group: $0.element, start: $0.offset * 6, length: 5)
            })),
        ])
    }

    private func preview(_ original: Item, _ updated: Item, previous: ItemType? = nil, type: ItemType) -> CardCreationPreview {
        CardCreationPreview(
            existing: CardGenerator.cards(for: original, type: previous ?? type),
            desired: CardGenerator.cards(for: updated, type: type),
            context: CardCreationContext(previousType: previous ?? type, updatedType: type, original: original, updated: updated)
        )
    }

    @Test func namesRemovedAndAddedClozeGroups() {
        let id = UUID()
        let result = preview(clozeItem(id: id, groups: [1, 2, 3]), clozeItem(id: id, groups: [1, 2, 4]), type: cloze)
        #expect(result.kept == 2 && result.added == 1 && result.retired == 1)
        #expect(result.changes.map(\.kind) == [.added, .retired])
        #expect(result.changes.map(\.reason) == [.clozeGroupAdded(4), .clozeGroupRemoved(3)])
        #expect(result.changes.allSatisfy { $0.cardSetupName == "Cloze" })
    }

    @Test func addedOnlyEditsListTheirNewCards() {
        let id = UUID()
        let result = preview(clozeItem(id: id, groups: [1]), clozeItem(id: id, groups: [1, 2]), type: cloze)
        #expect(result.retired == 0)
        #expect(result.changes == [CardCreationChange(
            kind: .added, key: result.changes[0].key, cardSetupName: "Cloze", reason: .clozeGroupAdded(2)
        )])
    }

    @Test func identifiesNewAndRemovedListRowsByPosition() {
        let column = FieldDef(name: "Word", type: .text, isRequired: true)
        let list = ItemList(name: "Examples", columns: [column])
        var type = BuiltInItemTypes.basic
        type.lists = [list]
        type.templates[0].cardCreation = CardCreation(listIDs: [list.id])
        let rows = (1...3).map { ItemListRow(values: [.init(fieldID: column.id, value: .text("w\($0)"))]) }
        func item(_ rows: [ItemListRow]) -> Item {
            Item(id: UUID(uuidString: "00000000-0000-4000-8000-000000000123")!, itemTypeID: type.id, fields: [
                .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Front")),
                .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Back")),
                .init(fieldID: list.id, value: .rows(rows)),
            ])
        }
        let added = ItemListRow(values: [.init(fieldID: column.id, value: .text("w4"))])
        let result = preview(item(rows), item([rows[0], rows[2], added]), type: type)
        #expect(result.changes.map(\.reason) == [
            .listRowAdded(list: "Examples", row: 3, label: "w4"),
            .listRowRemoved(list: "Examples", row: 2, label: "w2"),
        ])
    }

    @Test func distinguishesRemovedSetupsAndUnmetConditions() {
        let item = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Front")),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Back")),
        ])
        var expanded = BuiltInItemTypes.basic
        var reverse = expanded.templates[0]
        reverse = Template(name: "Reverse", layout: reverse.layout, components: reverse.components, interaction: .reveal, skill: reverse.skill,
                           generateWhen: .fieldNotEmpty(BuiltInItemTypes.backFieldID))
        expanded.templates.append(reverse)

        let removed = preview(item, item, previous: expanded, type: BuiltInItemTypes.basic)
        #expect(removed.changes.map(\.reason) == [.cardSetupRemoved])
        #expect(removed.changes.first?.cardSetupName == "Reverse")

        let addedSetup = preview(item, item, previous: BuiltInItemTypes.basic, type: expanded)
        #expect(addedSetup.changes.map(\.reason) == [.cardSetupAdded])

        var emptied = item
        emptied.fields[1] = .init(fieldID: BuiltInItemTypes.backFieldID, value: .empty)
        let unmet = preview(item, emptied, type: expanded)
        #expect(unmet.changes.map(\.reason) == [.conditionNoLongerMet])
        #expect(preview(emptied, item, type: expanded).changes.map(\.reason) == [.conditionMet])
    }

    @Test func equalityComparesCountsSoAuthorizationStaysStable() {
        let id = UUID()
        let detailed = preview(clozeItem(id: id, groups: [1]), clozeItem(id: id, groups: [2]), type: cloze)
        #expect(detailed == CardCreationPreview(kept: 0, added: 1, retired: 1))
        #expect((detailed + detailed).changes.count == 4)
    }
}
