import NeoAnkiCore
import SwiftUI
import Testing

@testable import NeoAnkiSharedUI

@MainActor
struct ItemListEditingBindingTests {
    @Test func nameBindingsFollowIDsAndIgnoreCommitsAfterRemoval() {
        let tempo = FieldDef(name: "BPM", type: .number)
        let unit = FieldDef(name: "Unit", type: .text)
        let tempos = ItemList(name: "Tempos", columns: [tempo, unit])
        let rhythms = ItemList(name: "Rhythms", columns: [])
        var lists = [tempos, rhythms]
        let list = ItemListEditingBindings.element(tempos, in: Binding(get: { lists }, set: { lists = $0 }))
        let listName = list.name
        let columnName = ItemListEditingBindings.element(tempo, in: list.columns).name

        lists.reverse()
        lists[1].columns.reverse()
        listName.wrappedValue = "Practice tempos"
        columnName.wrappedValue = "Beats per minute"
        #expect(lists[0] == rhythms)
        #expect(lists[1].name == "Practice tempos")
        #expect(lists[1].columns.map(\.name) == ["Unit", "Beats per minute"])

        lists[1].columns.removeLast()
        #expect(columnName.wrappedValue == tempo.name)
        columnName.wrappedValue = "Finished editing"
        #expect(lists[1].columns == [unit])

        lists.removeLast()
        #expect(listName.wrappedValue == tempos.name)
        listName.wrappedValue = "Finished editing"
        #expect(lists == [rhythms])
    }

    @Test func cellBindingFollowsItsRowAndIgnoresCommitsAfterRemoval() {
        let column = FieldDef(name: "BPM", type: .number)
        let slow = ItemListRow(values: [FieldValue(fieldID: column.id, value: .number(60))])
        let fast = ItemListRow(values: [FieldValue(fieldID: column.id, value: .number(100))])
        var rows = [slow, fast]
        let row = ItemListEditingBindings.element(slow, in: Binding(get: { rows }, set: { rows = $0 }))
        let cell = ItemListEditingBindings.cell(column, in: row, list: .constant(ItemList(name: "Tempos", columns: [column])))

        rows.reverse()
        cell.wrappedValue = .number(70)
        #expect(rows[0] == fast)
        #expect(rows[1].values == [FieldValue(fieldID: column.id, value: .number(70))])

        rows.removeLast()
        #expect(cell.wrappedValue == .number(60))
        cell.wrappedValue = .number(80)
        #expect(rows == [fast])
    }

    @Test func sharedCellIgnoresCommitsWhenItsColumnOrRowsDisappear() {
        let column = FieldDef(name: "BPM", type: .number)
        let tempo = ItemListRow()
        var list = ItemList(name: "Tempos", columns: [column], sharedRows: [tempo])
        let listBinding = Binding(get: { list }, set: { list = $0 })
        let rows = ItemListEditingBindings.sharedRows(in: listBinding)
        let row = ItemListEditingBindings.element(tempo, in: rows)
        let cell = ItemListEditingBindings.cell(column, in: row, list: listBinding)

        list.columns[0].type = .text
        cell.wrappedValue = .number(60)
        #expect(list.sharedRows == [tempo])

        list.columns.removeAll()
        cell.wrappedValue = .number(70)
        #expect(list.sharedRows == [tempo])

        list.columns = [column]
        list.sharedRows = nil
        #expect(cell.wrappedValue == .empty)
        cell.wrappedValue = .number(80)
        rows.wrappedValue = [tempo]
        #expect(list.sharedRows == nil)
    }
}
