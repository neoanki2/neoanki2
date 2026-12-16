import Foundation
import NeoAnkiCore
import Testing
@testable import NeoAnkiFeatures

@MainActor
@Suite("Rich document editor model")
struct RichDocumentEditorModelTests {
    private func paragraph(_ text: String) -> DocumentBlock { .paragraph([.span(Span(text))]) }
    private let audio = MediaRef(kind: .audio, assetHash: String(repeating: "a", count: 64), fileExtension: "m4a")

    @Test func insertsEachBlockKindAfterTheSelectionOrAtTheEnd() {
        let model = RichDocumentEditorModel()
        for kind in DocumentBlockKind.allCases { model.insert(kind) }
        #expect(model.document.blocks.compactMap(DocumentBlockKind.init) == DocumentBlockKind.allCases)
        #expect(model.validationIssue == nil)

        model.selection = DocumentBlockAddress(index: 0)
        let inserted = model.insert(.divider)
        #expect(inserted == DocumentBlockAddress(index: 1))
        #expect(model.document.blocks[1] == .divider)
        #expect(model.selection == inserted)

        model.insert(.heading, at: 0)
        #expect(DocumentBlockKind(model.document.blocks[0]) == .heading)
        model.insert(.paragraph, below: DocumentBlockAddress(index: 0))
        #expect(DocumentBlockKind(model.document.blocks[1]) == .paragraph)
    }

    @Test func deletesAndMovesBlocks() {
        let model = RichDocumentEditorModel(document: RichDocument(blocks: [paragraph("a"), paragraph("b"), paragraph("c")]))
        #expect(!model.canMove(DocumentBlockAddress(index: 0), by: -1))
        model.moveDown(DocumentBlockAddress(index: 0))
        #expect(model.document.blocks == [paragraph("b"), paragraph("a"), paragraph("c")])
        #expect(model.selection == DocumentBlockAddress(index: 1))
        model.moveUp(DocumentBlockAddress(index: 2))
        #expect(model.document.blocks == [paragraph("b"), paragraph("c"), paragraph("a")])
        model.moveUp(DocumentBlockAddress(index: 0))
        #expect(model.document.blocks == [paragraph("b"), paragraph("c"), paragraph("a")])
        model.delete(DocumentBlockAddress(index: 1))
        #expect(model.document.blocks == [paragraph("b"), paragraph("a")])
        model.delete(DocumentBlockAddress(index: 9))
        #expect(model.document.blocks.count == 2)
    }

    @Test func editsInlineTextThroughSpansAndGroupsTypingForUndo() {
        let model = RichDocumentEditorModel()
        let address = model.insert(.paragraph)!
        model.setSpans([Span("H")], at: address, slot: .content)
        model.setSpans([Span("He")], at: address, slot: .content)
        model.setSpans([Span("Hello", styles: [.bold])], at: address, slot: .content)
        #expect(model.spans(at: address, slot: .content) == [Span("Hello", styles: [.bold])])

        // One undo removes the burst of typing, the next the insertion.
        model.undo()
        #expect(model.document.blocks == [.paragraph([])])
        model.undo()
        #expect(model.document.blocks.isEmpty)
        #expect(!model.canUndo)
        model.redo()
        model.redo()
        #expect(model.spans(at: address, slot: .content) == [Span("Hello", styles: [.bold])])
        #expect(!model.canRedo)

        // A new edit clears redo.
        model.undo()
        #expect(model.canRedo)
        model.setSpans([Span("Hi")], at: address, slot: .content)
        #expect(!model.canRedo)
    }

    @Test func structuralEditsAreSeparateUndoSteps() {
        let model = RichDocumentEditorModel()
        let heading = model.insert(.heading)!
        model.setSpans([Span("Title")], at: heading, slot: .content)
        model.setHeadingLevel(1, at: heading)
        model.setHeadingLevel(7, at: heading)
        #expect(model.document.blocks == [.heading([.span(Span("Title"))], level: 3)])
        model.undo()
        #expect(model.document.blocks == [.heading([.span(Span("Title"))], level: 1)])
        model.undo()
        #expect(model.document.blocks == [.heading([.span(Span("Title"))], level: 2)])
    }

    @Test func existingHeadingNumberSurvivesLevelChanges() {
        let model = RichDocumentEditorModel(document: RichDocument(blocks: [.heading([.span(Span("Title"))], level: 2, number: 4)]))
        model.setHeadingLevel(1, at: DocumentBlockAddress(index: 0))
        #expect(model.document.blocks == [.heading([.span(Span("Title"))], level: 1, number: 4)])
    }

    @Test func listStyleStartAndItems() {
        let model = RichDocumentEditorModel()
        let list = model.insert(.list)!
        model.setListStyle(.upperAlpha, at: list)
        model.setListStart(0, at: list)
        model.addListItem(at: list)
        model.addListItem(at: list, after: 0)
        let first = DocumentBlockAddress(model.listItemContainer(list, item: 0), index: 0)
        model.setSpans([Span("one")], at: first, slot: .content)
        guard case let .list(style, start, items) = model.document.blocks[0] else { Issue.record("not a list"); return }
        #expect(style == .upperAlpha)
        #expect(start == 1)
        #expect(items.count == 3)
        #expect(items[0] == [paragraph("one")])

        model.removeListItem(at: list, item: 2)
        model.removeListItem(at: list, item: 1)
        model.removeListItem(at: list, item: 0)
        guard case let .list(_, _, remaining) = model.document.blocks[0] else { Issue.record("not a list"); return }
        #expect(remaining == [[paragraph("one")]], "A list keeps its last item.")
        #expect(model.validationIssue == nil)
    }

    @Test func tableRowsColumnsHeaderAndCells() {
        let model = RichDocumentEditorModel()
        let table = model.insert(.table)!
        #expect(model.hasHeaderRow(at: table))
        model.addTableRow(at: table)
        model.addTableColumn(at: table, after: 0)
        guard case let .table(rows) = model.document.blocks[0] else { Issue.record("not a table"); return }
        #expect(rows.count == 3)
        #expect(rows.allSatisfy { $0.cells.count == 3 })
        #expect(rows[0].cells[1].isHeader)
        #expect(!rows[2].cells[1].isHeader)

        let cell = DocumentBlockAddress(model.cellContainer(table, row: 1, cell: 2), index: 0)
        model.setSpans([Span("Paris")], at: cell, slot: .content)
        model.setHeaderRow(false, at: table)
        #expect(!model.hasHeaderRow(at: table))
        model.removeTableRow(at: table, row: 0)
        model.removeTableColumn(at: table, column: 0)
        guard case let .table(edited) = model.document.blocks[0] else { Issue.record("not a table"); return }
        #expect(edited.count == 2)
        #expect(edited[0].cells.count == 2)
        #expect(edited[0].cells[1].blocks == [paragraph("Paris")])
        #expect(model.validationIssue == nil)

        model.removeTableColumn(at: table, column: 0)
        model.removeTableColumn(at: table, column: 0)
        model.removeTableRow(at: table, row: 0)
        model.removeTableRow(at: table, row: 0)
        guard case let .table(minimal) = model.document.blocks[0] else { Issue.record("not a table"); return }
        #expect(minimal.count == 1 && minimal[0].cells.count == 1)
    }

    @Test func calloutKindTitleAndNestedBlocks() {
        let model = RichDocumentEditorModel()
        let callout = model.insert(.callout)!
        model.setCalloutKind(.incorrect, at: callout)
        model.setSpans([Span("Avoid")], at: callout, slot: .title)
        let body = model.bodyContainer(callout)
        let nested = model.insert(.example, in: body)!
        model.setSpans([Span("Je suis allé")], at: nested, slot: .sentence)
        #expect(model.document.blocks == [.callout(kind: .incorrect, title: [.span(Span("Avoid"))], blocks: [
            .paragraph([]), .example(sentence: [.span(Span("Je suis allé"))], translation: []),
        ])])
        // Clearing an optional title stores none.
        model.setSpans([], at: callout, slot: .title)
        guard case let .callout(_, title, _) = model.document.blocks[0] else { Issue.record("not a callout"); return }
        #expect(title == nil)

        model.moveUp(nested)
        model.delete(DocumentBlockAddress(body, index: 1))
        #expect(model.blocks(in: body).count == 1)
    }

    @Test func collapsibleTitleAndBody() {
        let model = RichDocumentEditorModel()
        let section = model.insert(.collapsible)!
        model.setSpans([Span("More")], at: section, slot: .title)
        model.insert(.divider, in: model.bodyContainer(section))
        #expect(model.document.blocks == [.collapsible(title: [.span(Span("More"))], blocks: [.paragraph([]), .divider])])
    }

    @Test func inlineRecordingsKeepTheirTextPosition() {
        let inlines: [DocumentInline] = [.span(Span("Say ")), .audio(audio), .span(Span("hello", styles: [.bold]))]
        let edited = DocumentInlineEditing.replacingSpans(
            in: inlines, with: [Span("Now say "), Span("hello", styles: [.bold])]
        )
        // The recording stays after the fourth character.
        #expect(edited == [.span(Span("Now ")), .audio(audio), .span(Span("say ")), .span(Span("hello", styles: [.bold]))])
        #expect(DocumentText.plainText(edited) == "Now say hello")

        // Text shorter than the anchor puts the recording at the end.
        let shortened = DocumentInlineEditing.replacingSpans(in: inlines, with: [Span("S")])
        #expect(shortened == [.span(Span("S")), .audio(audio)])

        let model = RichDocumentEditorModel(document: RichDocument(blocks: [.paragraph(inlines)]))
        let address = DocumentBlockAddress(index: 0)
        #expect(model.spans(at: address, slot: .content) == [Span("Say "), Span("hello", styles: [.bold])])
        model.removeInlineAudio(at: address, slot: .content, position: 0)
        #expect(DocumentInlineEditing.audio(in: model.inlines(at: address, slot: .content)).isEmpty)
    }

    @Test func recordingAnchorsAtExactOffset() {
        let inlines: [DocumentInline] = [.span(Span("ab")), .audio(audio), .span(Span("cd"))]
        #expect(DocumentInlineEditing.replacingSpans(in: inlines, with: [Span("abcd")])
            == [.span(Span("ab")), .audio(audio), .span(Span("cd"))])
    }

    @Test func exampleAudioAndMediaCaptionAreEditableAndRemovable() {
        let image = MediaRef(kind: .image, assetHash: String(repeating: "b", count: 64), fileExtension: "png")
        let model = RichDocumentEditorModel(document: RichDocument(blocks: [
            .example(sentence: [.span(Span("Hola"))], audio: audio), .media(image),
        ]))
        model.setSpans([Span("Hello")], at: DocumentBlockAddress(index: 0), slot: .translation)
        model.removeExampleAudio(at: DocumentBlockAddress(index: 0))
        model.setSpans([Span("A map")], at: DocumentBlockAddress(index: 1), slot: .caption)
        #expect(model.document.blocks == [
            .example(sentence: [.span(Span("Hola"))], translation: [.span(Span("Hello"))]),
            .media(image, caption: [.span(Span("A map"))]),
        ])
    }

    @Test func validationReportsStructuralProblems() {
        let model = RichDocumentEditorModel(document: RichDocument(blocks: [.list(style: .bullet, items: [])]))
        #expect(model.validationIssue?.pointer == "/blocks/0/items")
        model.addListItem(at: DocumentBlockAddress(index: 0))
        #expect(model.validationIssue == nil)
    }

    @Test func replacingTheDocumentClearsHistory() {
        let model = RichDocumentEditorModel()
        model.insert(.paragraph)
        #expect(model.canUndo)
        model.replace(with: RichDocument(blocks: [.divider]))
        #expect(!model.canUndo && !model.canRedo)
        #expect(model.document.blocks == [.divider])
        // The same document is not a replacement.
        model.insert(.paragraph)
        model.replace(with: model.document)
        #expect(model.canUndo)
    }

    @Test func undoHistoryIsBounded() {
        let model = RichDocumentEditorModel()
        for _ in 0..<(RichDocumentEditorModel.maximumUndoDepth + 20) { model.insert(.divider) }
        var undone = 0
        while model.canUndo { model.undo(); undone += 1 }
        #expect(undone == RichDocumentEditorModel.maximumUndoDepth)
        #expect(model.document.blocks.count == 20)
    }

    @Test func convertsTextBlocksKeepingText() {
        let model = RichDocumentEditorModel(document: RichDocument(blocks: [paragraph("Intro")]))
        let address = DocumentBlockAddress(index: 0)
        model.convert(address, to: .heading)
        #expect(model.document.blocks == [.heading([.span(Span("Intro"))], level: 2)])
        model.convert(address, to: .paragraph)
        #expect(model.document.blocks == [paragraph("Intro")])
    }
}
