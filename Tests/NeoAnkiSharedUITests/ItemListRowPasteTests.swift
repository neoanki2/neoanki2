import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Testing

@testable import NeoAnkiSharedUI

struct ItemListRowPasteTests {
    private let bpm = FieldDef(name: "BPM", type: .number, isRequired: true)

    @Test func sevenTemposPasteAsNumberRowsInOrder() {
        let lines = ItemListRowPaste.parse("60\n63\n66\n\n69\n72 BPM\n76\n80\n", columns: [bpm], locale: Locale(identifier: "en_US"))
        #expect(lines.allSatisfy { $0.problem == nil })
        #expect(lines.compactMap(\.row).map { $0.values.first?.value } == [60, 63, 66, 69, 72, 76, 80].map { ContentValue.number($0) })
        let list = ItemList(name: "Tempo", columns: [bpm])
        #expect(lines.compactMap(\.row).map { PracticeProgression.rowLabel($0, in: list) }.first == "60 BPM")
    }

    @Test func invalidValuesAreReportedNextToTheirLines() {
        let hand = FieldDef(name: "Hand", type: .text, isRequired: true)
        let warmUp = FieldDef(name: "Warm-up", type: .checkbox, isRequired: false)
        let lines = ItemListRowPaste.parse("6O\n63", columns: [bpm], locale: Locale(identifier: "en_US"))
        #expect(lines.map(\.problem) == ["“6O” is not a number", nil])
        #expect(lines.first?.text == "6O")

        let pair = ItemListRowPaste.parse("Right hand\tyes\n\tno\nLeft hand, maybe\nA, yes, extra",
                                          columns: [hand, warmUp])
        #expect(pair.map(\.problem) == [nil, "Hand is required", "Use yes or no for Warm-up", "3 values for 2 columns"])
        #expect(pair[0].row?.values.map(\.value) == [.text("Right hand", lang: nil), .checkbox(true)])
    }

    @Test func simpleColumnsEditInlineAndRichColumnsKeepTheirEditor() {
        #expect(ItemListRowPaste.editsInline([bpm, FieldDef(name: "Hand", type: .text)]))
        #expect(!ItemListRowPaste.editsInline([FieldDef(name: "Notes", type: .richText)]))
        #expect(ItemListRowPaste.supportsPaste([FieldDef(name: "Notes", type: .richText)]))
        #expect(!ItemListRowPaste.supportsPaste([FieldDef(name: "Blank", type: .cloze)]))
    }
}
