import Foundation
import NeoAnkiCore
import Observation

/// Where a run of blocks lives in a document: the top level, or the body of a
/// callout or collapsible, a list item, or a table cell, nested to any depth.
public struct DocumentBlockContainer: Hashable, Sendable {
    public enum Step: Hashable, Sendable {
        /// The body of the callout or collapsible at `block`.
        case body(block: Int)
        case listItem(block: Int, item: Int)
        case tableCell(block: Int, row: Int, cell: Int)
    }

    public var steps: [Step]

    public init(_ steps: [Step] = []) { self.steps = steps }

    public static let root = DocumentBlockContainer()

    public func appending(_ step: Step) -> DocumentBlockContainer { DocumentBlockContainer(steps + [step]) }

    /// A stable identifier fragment such as `0-item1`, for accessibility identifiers.
    public var identifier: String {
        steps.map { step in
            switch step {
            case let .body(block): "\(block)"
            case let .listItem(block, item): "\(block)-item\(item)"
            case let .tableCell(block, row, cell): "\(block)-r\(row)c\(cell)"
            }
        }.joined(separator: "-")
    }
}

/// One block: its container and its index there.
public struct DocumentBlockAddress: Hashable, Sendable {
    public var container: DocumentBlockContainer
    public var index: Int

    public init(_ container: DocumentBlockContainer = .root, index: Int) {
        self.container = container
        self.index = index
    }

    public var identifier: String {
        container.steps.isEmpty ? "\(index)" : "\(container.identifier)-\(index)"
    }
}

/// The inline runs a block can hold.
public enum DocumentInlineSlot: Hashable, Sendable {
    /// A paragraph's or heading's text.
    case content
    /// A callout's or collapsible's title.
    case title
    case sentence
    case translation
    case caption
}

/// The block types the editor can insert. Media blocks need an attachment and
/// arrive from import; the editor shows and removes them.
public enum DocumentBlockKind: String, CaseIterable, Sendable, Identifiable {
    case paragraph, heading, list, table, callout, example, collapsible, divider

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .paragraph: "Paragraph"
        case .heading: "Heading"
        case .list: "List"
        case .table: "Table"
        case .callout: "Callout"
        case .example: "Example"
        case .collapsible: "Collapsible Section"
        case .divider: "Divider"
        }
    }

    public var systemImage: String {
        switch self {
        case .paragraph: "text.alignleft"
        case .heading: "textformat.size"
        case .list: "list.bullet"
        case .table: "tablecells"
        case .callout: "exclamationmark.bubble"
        case .example: "quote.bubble"
        case .collapsible: "chevron.down.square"
        case .divider: "minus"
        }
    }

    /// The empty block a new insertion starts from.
    public var template: DocumentBlock {
        switch self {
        case .paragraph: .paragraph([])
        case .heading: .heading([], level: 2)
        case .list: .list(style: .bullet, items: [[.paragraph([])]])
        case .table:
            .table(rows: [
                DocumentTableRow(cells: [DocumentTableCell([], isHeader: true), DocumentTableCell([], isHeader: true)]),
                DocumentTableRow(cells: [DocumentTableCell([]), DocumentTableCell([])]),
            ])
        case .callout: .callout(kind: .note, blocks: [.paragraph([])])
        case .example: .example(sentence: [], translation: [])
        case .collapsible: .collapsible(title: [], blocks: [.paragraph([])])
        case .divider: .divider
        }
    }

    /// The kind of an existing block; nil for media, which the editor cannot create.
    public init?(_ block: DocumentBlock) {
        switch block {
        case .paragraph: self = .paragraph
        case .heading: self = .heading
        case .list: self = .list
        case .table: self = .table
        case .callout: self = .callout
        case .example: self = .example
        case .collapsible: self = .collapsible
        case .divider: self = .divider
        case .media: return nil
        }
    }
}

/// Editing state for one `RichDocument` field: block operations at any depth,
/// inline text through spans, undo and redo, and validation. Every platform's
/// document editor drives this model; it holds no view or platform state.
@MainActor @Observable
public final class RichDocumentEditorModel {
    public private(set) var document: RichDocument
    /// The block the last operation inserted or moved, for focus and "insert below".
    public var selection: DocumentBlockAddress?
    public private(set) var validationIssue: RichDocumentValidationError?

    @ObservationIgnored private var undoStack: [RichDocument] = []
    @ObservationIgnored private var redoStack: [RichDocument] = []
    @ObservationIgnored private var coalescingKey: AnyHashable?
    private(set) var undoDepth = 0
    private(set) var redoDepth = 0
    /// Typing edits are grouped, so one Undo removes a burst of typing in a
    /// block rather than one character; this bounds memory for long sessions.
    public static let maximumUndoDepth = 100

    public init(document: RichDocument = RichDocument()) {
        self.document = document
        validationIssue = Self.validate(document)
    }

    public var canUndo: Bool { undoDepth > 0 }
    public var canRedo: Bool { redoDepth > 0 }

    /// Takes a document changed outside the editor, such as a reset draft.
    /// History is cleared because it describes a different document.
    public func replace(with document: RichDocument) {
        guard document != self.document else { return }
        self.document = document
        undoStack.removeAll(); redoStack.removeAll(); coalescingKey = nil
        syncDepths()
        selection = nil
        validationIssue = Self.validate(document)
    }

    public func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(document)
        apply(previous)
    }

    public func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(document)
        apply(next)
    }

    // MARK: - Reading

    public func blocks(in container: DocumentBlockContainer) -> [DocumentBlock] {
        Self.blocks(in: document.blocks, at: container.steps[...]) ?? []
    }

    public func block(at address: DocumentBlockAddress) -> DocumentBlock? {
        let blocks = blocks(in: address.container)
        return blocks.indices.contains(address.index) ? blocks[address.index] : nil
    }

    public func inlines(at address: DocumentBlockAddress, slot: DocumentInlineSlot) -> [DocumentInline] {
        block(at: address).flatMap { Self.inlines(of: $0, slot: slot) } ?? []
    }

    /// The editable spans of a slot. Inline recordings are kept separately and
    /// restored at their text position by `setSpans`.
    public func spans(at address: DocumentBlockAddress, slot: DocumentInlineSlot) -> [Span] {
        DocumentInlineEditing.spans(in: inlines(at: address, slot: slot))
    }

    public func canMove(_ address: DocumentBlockAddress, by offset: Int) -> Bool {
        blocks(in: address.container).indices.contains(address.index + offset)
    }

    // MARK: - Block operations

    /// Inserts a new block. Without an index it goes after the selected block
    /// when the selection is in `container`, otherwise at the end.
    @discardableResult
    public func insert(_ kind: DocumentBlockKind, at index: Int? = nil,
                       in container: DocumentBlockContainer = .root) -> DocumentBlockAddress? {
        insertBlock(kind.template, at: index, in: container)
    }

    @discardableResult
    public func insertBlock(_ block: DocumentBlock, at index: Int? = nil,
                       in container: DocumentBlockContainer = .root) -> DocumentBlockAddress? {
        let count = blocks(in: container).count
        let target: Int
        if let index { target = min(max(0, index), count) }
        else if let selection, selection.container == container, selection.index < count { target = selection.index + 1 }
        else { target = count }
        guard mutateBlocks(in: container, { $0.insert(block, at: target) }) else { return nil }
        let address = DocumentBlockAddress(container, index: target)
        selection = address
        return address
    }

    /// Inserts a new block directly below `address`.
    @discardableResult
    public func insert(_ kind: DocumentBlockKind, below address: DocumentBlockAddress) -> DocumentBlockAddress? {
        insert(kind, at: address.index + 1, in: address.container)
    }

    public func delete(_ address: DocumentBlockAddress) {
        guard block(at: address) != nil else { return }
        if mutateBlocks(in: address.container, { $0.remove(at: address.index) }), selection == address {
            selection = nil
        }
    }

    public func move(_ address: DocumentBlockAddress, by offset: Int) {
        guard offset != 0, canMove(address, by: offset) else { return }
        let destination = address.index + offset
        if mutateBlocks(in: address.container, { $0.swapAt(address.index, destination) }) {
            selection = DocumentBlockAddress(address.container, index: destination)
        }
    }

    public func moveUp(_ address: DocumentBlockAddress) { move(address, by: -1) }
    public func moveDown(_ address: DocumentBlockAddress) { move(address, by: 1) }

    /// Replaces a paragraph, heading, or example with another text-holding
    /// type, keeping its text. Other blocks change by delete and insert.
    public func convert(_ address: DocumentBlockAddress, to kind: DocumentBlockKind) {
        update(address) { block in
            let text = Self.primaryInlines(of: block)
            switch kind {
            case .paragraph: block = .paragraph(text)
            case .heading:
                if case let .heading(_, level, number) = block { block = .heading(text, level: level, number: number) }
                else { block = .heading(text, level: 2) }
            case .example: block = .example(sentence: text, translation: [])
            default: break
            }
        }
    }

    public func setInlines(_ inlines: [DocumentInline], at address: DocumentBlockAddress, slot: DocumentInlineSlot) {
        update(address, coalescing: InlineEditKey(address: address, slot: slot)) { block in
            block = Self.replacingInlines(of: block, slot: slot, with: inlines)
        }
    }

    public func setSpans(_ spans: [Span], at address: DocumentBlockAddress, slot: DocumentInlineSlot) {
        let current = inlines(at: address, slot: slot)
        setInlines(DocumentInlineEditing.replacingSpans(in: current, with: spans), at: address, slot: slot)
    }

    public func setAlignment(_ alignment: DocumentAlignment, at address: DocumentBlockAddress) {
        update(address) { block in
            if case let .paragraph(inlines, _) = block { block = .paragraph(inlines, alignment: alignment) }
        }
    }

    // MARK: Headings

    public func setHeadingLevel(_ level: Int, at address: DocumentBlockAddress) {
        let level = min(max(level, RichDocumentValidation.headingLevels.lowerBound), RichDocumentValidation.headingLevels.upperBound)
        update(address) { block in
            if case let .heading(inlines, _, number) = block { block = .heading(inlines, level: level, number: number) }
        }
    }

    public func setHeadingNumber(_ number: Int?, at address: DocumentBlockAddress) {
        update(address) { block in
            if case let .heading(inlines, level, _) = block { block = .heading(inlines, level: level, number: number) }
        }
    }

    // MARK: Lists

    public func setListStyle(_ style: DocumentListStyle, at address: DocumentBlockAddress) {
        update(address) { block in
            if case let .list(_, start, items) = block { block = .list(style: style, start: start, items: items) }
        }
    }

    public func setListStart(_ start: Int, at address: DocumentBlockAddress) {
        let start = min(max(start, RichDocumentValidation.listStarts.lowerBound), RichDocumentValidation.listStarts.upperBound)
        update(address) { block in
            if case let .list(style, _, items) = block { block = .list(style: style, start: start, items: items) }
        }
    }

    /// Adds an empty item after `item`, or at the end.
    public func addListItem(at address: DocumentBlockAddress, after item: Int? = nil) {
        update(address) { block in
            guard case .list(let style, let start, var items) = block else { return }
            let index = item.map { min($0 + 1, items.count) } ?? items.count
            items.insert([.paragraph([])], at: index)
            block = .list(style: style, start: start, items: items)
        }
    }

    /// A list keeps at least one item; delete the list block to remove it.
    public func removeListItem(at address: DocumentBlockAddress, item: Int) {
        update(address) { block in
            guard case .list(let style, let start, var items) = block, items.count > 1, items.indices.contains(item)
            else { return }
            items.remove(at: item)
            block = .list(style: style, start: start, items: items)
        }
    }

    public func moveListItem(at address: DocumentBlockAddress, item: Int, by offset: Int) {
        update(address) { block in
            guard case .list(let style, let start, var items) = block,
                  items.indices.contains(item), items.indices.contains(item + offset) else { return }
            items.swapAt(item, item + offset)
            block = .list(style: style, start: start, items: items)
        }
    }

    // MARK: Tables

    /// Rows and columns are edited by cell position. Tables with merged cells
    /// still edit; the validation issue reports a span the change broke.
    public func addTableRow(at address: DocumentBlockAddress, after row: Int? = nil) {
        updateTable(address) { rows in
            let width = rows.first.map { $0.cells.reduce(0) { $0 + $1.columnSpan } } ?? 1
            let index = row.map { min($0 + 1, rows.count) } ?? rows.count
            rows.insert(DocumentTableRow(cells: (0..<max(width, 1)).map { _ in DocumentTableCell([]) }), at: index)
        }
    }

    /// A table keeps at least one row.
    public func removeTableRow(at address: DocumentBlockAddress, row: Int) {
        updateTable(address) { rows in
            guard rows.count > 1, rows.indices.contains(row) else { return }
            rows.remove(at: row)
        }
    }

    public func addTableColumn(at address: DocumentBlockAddress, after column: Int? = nil) {
        updateTable(address) { rows in
            for index in rows.indices {
                let isHeader = rows[index].cells.first?.isHeader == true && index == 0
                let position = column.map { min($0 + 1, rows[index].cells.count) } ?? rows[index].cells.count
                rows[index].cells.insert(DocumentTableCell([], isHeader: isHeader), at: position)
            }
        }
    }

    /// A table keeps at least one column.
    public func removeTableColumn(at address: DocumentBlockAddress, column: Int) {
        updateTable(address) { rows in
            guard rows.allSatisfy({ $0.cells.count > 1 }) else { return }
            for index in rows.indices where rows[index].cells.indices.contains(column) {
                rows[index].cells.remove(at: column)
            }
        }
    }

    public func hasHeaderRow(at address: DocumentBlockAddress) -> Bool {
        guard case let .table(rows)? = block(at: address), let first = rows.first else { return false }
        return !first.cells.isEmpty && first.cells.allSatisfy(\.isHeader)
    }

    public func setHeaderRow(_ isHeader: Bool, at address: DocumentBlockAddress) {
        updateTable(address) { rows in
            guard !rows.isEmpty else { return }
            for index in rows[0].cells.indices { rows[0].cells[index].isHeader = isHeader }
        }
    }

    /// The cell's container, so its blocks edit like any other block run.
    public func cellContainer(_ address: DocumentBlockAddress, row: Int, cell: Int) -> DocumentBlockContainer {
        address.container.appending(.tableCell(block: address.index, row: row, cell: cell))
    }

    // MARK: Callouts, collapsibles, examples, media

    public func setCalloutKind(_ kind: DocumentCalloutKind, at address: DocumentBlockAddress) {
        update(address) { block in
            if case let .callout(_, title, blocks) = block { block = .callout(kind: kind, title: title, blocks: blocks) }
        }
    }

    public func bodyContainer(_ address: DocumentBlockAddress) -> DocumentBlockContainer {
        address.container.appending(.body(block: address.index))
    }

    public func listItemContainer(_ address: DocumentBlockAddress, item: Int) -> DocumentBlockContainer {
        address.container.appending(.listItem(block: address.index, item: item))
    }

    /// Removes an example's recording.
    public func removeExampleAudio(at address: DocumentBlockAddress) {
        update(address) { block in
            if case let .example(sentence, translation, _) = block {
                block = .example(sentence: sentence, translation: translation, audio: nil)
            }
        }
    }

    /// Removes the inline recording at `position` among a slot's recordings.
    public func removeInlineAudio(at address: DocumentBlockAddress, slot: DocumentInlineSlot, position: Int) {
        var seen = 0
        let inlines = inlines(at: address, slot: slot).filter { inline in
            guard case .audio = inline else { return true }
            defer { seen += 1 }
            return seen != position
        }
        update(address) { $0 = Self.replacingInlines(of: $0, slot: slot, with: inlines) }
    }

    // MARK: - Mechanics

    private struct InlineEditKey: Hashable {
        let address: DocumentBlockAddress
        let slot: DocumentInlineSlot
    }

    private func update(_ address: DocumentBlockAddress, coalescing key: AnyHashable? = nil,
                        _ change: (inout DocumentBlock) -> Void) {
        mutateBlocks(in: address.container, coalescing: key) { blocks in
            guard blocks.indices.contains(address.index) else { return }
            change(&blocks[address.index])
        }
    }

    private func updateTable(_ address: DocumentBlockAddress, _ change: (inout [DocumentTableRow]) -> Void) {
        update(address) { block in
            guard case var .table(rows) = block else { return }
            change(&rows)
            block = .table(rows: rows)
        }
    }

    @discardableResult
    private func mutateBlocks(in container: DocumentBlockContainer, coalescing key: AnyHashable? = nil,
                              _ change: (inout [DocumentBlock]) -> Void) -> Bool {
        var blocks = document.blocks
        guard Self.mutate(&blocks, at: container.steps[...], change) else { return false }
        commit(RichDocument(blocks: blocks), coalescing: key)
        return true
    }

    private func commit(_ next: RichDocument, coalescing key: AnyHashable?) {
        guard next != document else { return }
        if key == nil || key != coalescingKey {
            undoStack.append(document)
            if undoStack.count > Self.maximumUndoDepth { undoStack.removeFirst(undoStack.count - Self.maximumUndoDepth) }
        }
        redoStack.removeAll()
        coalescingKey = key
        document = next
        syncDepths()
        validationIssue = Self.validate(next)
    }

    private func apply(_ next: RichDocument) {
        coalescingKey = nil
        document = next
        syncDepths()
        validationIssue = Self.validate(next)
        if let selection, block(at: selection) == nil { self.selection = nil }
    }

    private func syncDepths() {
        undoDepth = undoStack.count
        redoDepth = redoStack.count
    }

    private static func validate(_ document: RichDocument) -> RichDocumentValidationError? {
        do { try RichDocumentValidation.validate(document); return nil }
        catch let error as RichDocumentValidationError { return error }
        catch { return RichDocumentValidationError(error.localizedDescription, pointer: "") }
    }

    private static func blocks(in blocks: [DocumentBlock], at steps: ArraySlice<DocumentBlockContainer.Step>) -> [DocumentBlock]? {
        guard let step = steps.first else { return blocks }
        guard let nested = children(of: blocks, step: step) else { return nil }
        return self.blocks(in: nested, at: steps.dropFirst())
    }

    private static func children(of blocks: [DocumentBlock], step: DocumentBlockContainer.Step) -> [DocumentBlock]? {
        switch step {
        case let .body(index):
            guard blocks.indices.contains(index) else { return nil }
            switch blocks[index] {
            case let .callout(_, _, body), let .collapsible(_, body): return body
            default: return nil
            }
        case let .listItem(index, item):
            guard blocks.indices.contains(index), case let .list(_, _, items) = blocks[index],
                  items.indices.contains(item) else { return nil }
            return items[item]
        case let .tableCell(index, row, cell):
            guard blocks.indices.contains(index), case let .table(rows) = blocks[index],
                  rows.indices.contains(row), rows[row].cells.indices.contains(cell) else { return nil }
            return rows[row].cells[cell].blocks
        }
    }

    /// Applies `change` to the nested run of blocks at `steps`, rebuilding each
    /// enclosing block. Returns false when the path no longer exists.
    private static func mutate(_ blocks: inout [DocumentBlock], at steps: ArraySlice<DocumentBlockContainer.Step>,
                               _ change: (inout [DocumentBlock]) -> Void) -> Bool {
        guard let step = steps.first else { change(&blocks); return true }
        guard var nested = children(of: blocks, step: step),
              mutate(&nested, at: steps.dropFirst(), change) else { return false }
        switch step {
        case let .body(index):
            switch blocks[index] {
            case let .callout(kind, title, _): blocks[index] = .callout(kind: kind, title: title, blocks: nested)
            case let .collapsible(title, _): blocks[index] = .collapsible(title: title, blocks: nested)
            default: return false
            }
        case let .listItem(index, item):
            guard case .list(let style, let start, var items) = blocks[index] else { return false }
            items[item] = nested
            blocks[index] = .list(style: style, start: start, items: items)
        case let .tableCell(index, row, cell):
            guard case var .table(rows) = blocks[index] else { return false }
            rows[row].cells[cell].blocks = nested
            blocks[index] = .table(rows: rows)
        }
        return true
    }

    static func inlines(of block: DocumentBlock, slot: DocumentInlineSlot) -> [DocumentInline]? {
        switch (block, slot) {
        case let (.paragraph(inlines, _), .content), let (.heading(inlines, _, _), .content): inlines
        case let (.callout(_, title, _), .title): title ?? []
        case let (.collapsible(title, _), .title): title
        case let (.example(sentence, _, _), .sentence): sentence
        case let (.example(_, translation, _), .translation): translation ?? []
        case let (.media(_, caption), .caption): caption ?? []
        default: nil
        }
    }

    private static func primaryInlines(of block: DocumentBlock) -> [DocumentInline] {
        switch block {
        case let .paragraph(inlines, _), let .heading(inlines, _, _): inlines
        case let .example(sentence, _, _): sentence
        default: []
        }
    }

    /// Optional slots (a callout title, a translation, a caption) store no
    /// value once emptied, so the saved document stays as it was authored.
    static func replacingInlines(of block: DocumentBlock, slot: DocumentInlineSlot,
                                 with inlines: [DocumentInline]) -> DocumentBlock {
        let optional: [DocumentInline]? = inlines.isEmpty ? nil : inlines
        switch (block, slot) {
        case let (.paragraph(_, alignment), .content): return .paragraph(inlines, alignment: alignment)
        case let (.heading(_, level, number), .content): return .heading(inlines, level: level, number: number)
        case let (.callout(kind, _, blocks), .title): return .callout(kind: kind, title: optional, blocks: blocks)
        case let (.collapsible(_, blocks), .title): return .collapsible(title: inlines, blocks: blocks)
        case let (.example(_, translation, audio), .sentence):
            return .example(sentence: inlines, translation: translation, audio: audio)
        case let (.example(sentence, translation, audio), .translation):
            // A new example starts with an empty translation slot; keep that shape.
            return .example(sentence: sentence, translation: translation == nil ? optional : inlines, audio: audio)
        case let (.media(reference, _), .caption): return .media(reference, caption: optional)
        default: return block
        }
    }
}

/// Converts between a block's inline runs and the span list a rich-text
/// editor edits. Inline recordings are anchored to their text position.
public enum DocumentInlineEditing {
    public static func spans(in inlines: [DocumentInline]) -> [Span] {
        inlines.compactMap { inline -> Span? in
            if case let .span(span) = inline { return span }
            return nil
        }
    }

    public static func audio(in inlines: [DocumentInline]) -> [MediaRef] {
        inlines.compactMap { inline -> MediaRef? in
            if case let .audio(reference) = inline { return reference }
            return nil
        }
    }

    /// Replaces the text of `inlines` with `spans`, putting each recording back
    /// at the same character offset (clamped to the new text). A span with a
    /// reading is never split; its recording follows it instead.
    public static func replacingSpans(in inlines: [DocumentInline], with spans: [Span]) -> [DocumentInline] {
        var anchors: [(offset: Int, reference: MediaRef)] = []
        var offset = 0
        for inline in inlines {
            switch inline {
            case let .span(span): offset += span.text.count
            case let .audio(reference): anchors.append((offset, reference))
            }
        }
        guard !anchors.isEmpty else { return spans.map(DocumentInline.span) }
        var result: [DocumentInline] = []
        var position = 0
        var pending = anchors[...]
        for span in spans {
            var remaining = span
            while let anchor = pending.first, anchor.offset < position + remaining.text.count {
                let cut = max(0, anchor.offset - position)
                if cut > 0 {
                    if remaining.ruby != nil { break }
                    var head = remaining
                    head.text = String(remaining.text.prefix(cut))
                    remaining.text = String(remaining.text.dropFirst(cut))
                    result.append(.span(head))
                    position += cut
                }
                result.append(.audio(anchor.reference))
                pending.removeFirst()
            }
            if !remaining.text.isEmpty {
                result.append(.span(remaining))
                position += remaining.text.count
            }
        }
        result += pending.map { .audio($0.reference) }
        return result
    }
}
