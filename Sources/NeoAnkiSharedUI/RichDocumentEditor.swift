import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI

/// The block editor for a document field, on every platform. Blocks are
/// listed in order with per-type controls; text edits through the same
/// native rich-text editor as rich-text fields. `RichDocumentEditorModel`
/// owns every operation, undo, and validation.
public struct RichDocumentEditor: View {
    let label: String?
    @Binding var document: RichDocument
    let accessibilityIdentifier: String
    @State private var model = RichDocumentEditorModel()

    public init(label: String?, document: Binding<RichDocument>, accessibilityIdentifier: String) {
        self.label = label
        _document = document
        self.accessibilityIdentifier = accessibilityIdentifier
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if let label { Text(label).font(.callout) }
                Spacer()
                Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!model.canUndo)
                    .accessibilityLabel("Undo")
                    .accessibilityIdentifier("\(accessibilityIdentifier)-undo")
                Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!model.canRedo)
                    .accessibilityLabel("Redo")
                    .accessibilityIdentifier("\(accessibilityIdentifier)-redo")
            }
            DocumentBlockList(model: model, container: .root, identifier: accessibilityIdentifier)
            if let issue = model.validationIssue {
                Label(issue.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("\(accessibilityIdentifier)-issue")
            }
        }
        .buttonStyle(.borderless)
        .onAppear { model.replace(with: document) }
        .onChange(of: document) { _, document in model.replace(with: document) }
        .onChange(of: model.document) { _, edited in
            if edited != document { document = edited }
        }
    }
}

/// A run of blocks with an Add Block menu after them.
private struct DocumentBlockList: View {
    let model: RichDocumentEditorModel
    let container: DocumentBlockContainer
    let identifier: String

    var body: some View {
        let count = model.blocks(in: container).count
        VStack(alignment: .leading, spacing: 10) {
            ForEach(0..<count, id: \.self) { index in
                DocumentBlockEditor(model: model, address: DocumentBlockAddress(container, index: index),
                                    identifier: identifier)
            }
            DocumentBlockKindMenu(title: "Add Block", systemImage: "plus") { kind in
                model.insert(kind, at: count, in: container)
            }
            .accessibilityIdentifier("\(identifier)-addBlock\(container.identifier)")
        }
    }
}

/// A container holding a single paragraph edits as that paragraph's text;
/// anything richer shows its full block list.
private struct CompactBlocksEditor: View {
    let model: RichDocumentEditorModel
    let container: DocumentBlockContainer
    let label: String
    let identifier: String

    var body: some View {
        let blocks = model.blocks(in: container)
        if blocks.count == 1, case .paragraph = blocks[0] {
            InlineSlotEditor(model: model, address: DocumentBlockAddress(container, index: 0), slot: .content,
                             label: label, identifier: "\(identifier)-block\(container.identifier)-0-text")
        } else {
            DocumentBlockList(model: model, container: container, identifier: identifier)
        }
    }
}

private struct DocumentBlockKindMenu: View {
    let title: String
    let systemImage: String
    let action: (DocumentBlockKind) -> Void

    var body: some View {
        Menu {
            ForEach(DocumentBlockKind.allCases) { kind in
                Button { action(kind) } label: { Label(kind.title, systemImage: kind.systemImage) }
            }
        } label: {
            Label(title, systemImage: systemImage)
        }
        .fixedSize()
    }
}

/// One block: a header naming it with its controls and an actions menu,
/// then its content editor.
private struct DocumentBlockEditor: View {
    let model: RichDocumentEditorModel
    let address: DocumentBlockAddress
    let identifier: String

    private var blockIdentifier: String { "\(identifier)-block\(address.identifier)" }

    var body: some View {
        if let block = model.block(at: address) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Label(Self.title(of: block), systemImage: Self.systemImage(of: block))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    headerControls(block)
                    actions
                }
                content(block)
            }
            .padding(8)
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(model.selection == address ? 0.6 : 0.25), lineWidth: 1)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(blockIdentifier)
        }
    }

    private var actions: some View {
        Menu {
            Button { model.moveUp(address) } label: { Label("Move Up", systemImage: "arrow.up") }
                .disabled(!model.canMove(address, by: -1))
            Button { model.moveDown(address) } label: { Label("Move Down", systemImage: "arrow.down") }
                .disabled(!model.canMove(address, by: 1))
            DocumentBlockKindMenu(title: "Insert Below", systemImage: "text.insert") { kind in
                model.insert(kind, below: address)
            }
            Divider()
            Button(role: .destructive) { model.delete(address) } label: { Label("Delete Block", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .fixedSize()
        .accessibilityLabel("Block actions")
        .accessibilityIdentifier("\(blockIdentifier)-actions")
    }

    @ViewBuilder
    private func headerControls(_ block: DocumentBlock) -> some View {
        switch block {
        case let .heading(_, level, _):
            Picker("Level", selection: Binding(get: { level }, set: { model.setHeadingLevel($0, at: address) })) {
                ForEach(Array(RichDocumentValidation.headingLevels), id: \.self) { Text("H\($0)").tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("\(blockIdentifier)-level")
        case let .list(style, _, _):
            Picker("Style", selection: Binding(get: { style }, set: { model.setListStyle($0, at: address) })) {
                ForEach(DocumentListStyle.allCases, id: \.self) { Text(Self.title(of: $0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("\(blockIdentifier)-style")
        case let .callout(kind, _, _):
            Picker("Kind", selection: Binding(get: { kind }, set: { model.setCalloutKind($0, at: address) })) {
                ForEach(DocumentCalloutKind.allCases, id: \.self) { kind in
                    Label(RichDocumentLayout.calloutStyle(kind).accessibilityLabel,
                          systemImage: RichDocumentLayout.calloutStyle(kind).systemImage).tag(kind)
                }
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("\(blockIdentifier)-kind")
        case .table:
            Toggle("Header row", isOn: Binding(
                get: { model.hasHeaderRow(at: address) }, set: { model.setHeaderRow($0, at: address) }
            ))
            .fixedSize()
            .accessibilityIdentifier("\(blockIdentifier)-headerRow")
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func content(_ block: DocumentBlock) -> some View {
        switch block {
        case .paragraph:
            slot(.content, label: "Text")
        case .heading:
            slot(.content, label: "Heading")
        case let .list(style, start, items):
            DocumentListEditor(model: model, address: address, style: style, start: start, itemCount: items.count,
                               identifier: identifier)
        case .table:
            DocumentTableEditor(model: model, address: address, identifier: identifier)
        case .callout:
            slot(.title, label: "Title (optional)")
            DocumentBlockList(model: model, container: model.bodyContainer(address), identifier: identifier)
                .padding(.leading, 8)
        case let .example(_, _, audio):
            slot(.sentence, label: "Sentence")
            slot(.translation, label: "Translation (optional)")
            if audio != nil {
                RecordingRow(title: "Recording") { model.removeExampleAudio(at: address) }
                    .accessibilityIdentifier("\(blockIdentifier)-audio")
            }
        case let .media(reference, _):
            Label(reference.altText.map { "\(Self.title(of: reference.kind)): \($0)" } ?? Self.title(of: reference.kind),
                  systemImage: Self.systemImage(of: reference.kind))
                .foregroundStyle(.secondary)
            slot(.caption, label: "Caption (optional)")
        case .collapsible:
            slot(.title, label: "Title")
            DocumentBlockList(model: model, container: model.bodyContainer(address), identifier: identifier)
                .padding(.leading, 8)
        case .divider:
            Divider()
        }
    }

    private func slot(_ slot: DocumentInlineSlot, label: String) -> some View {
        InlineSlotEditor(model: model, address: address, slot: slot, label: label,
                         identifier: "\(blockIdentifier)-\(Self.name(of: slot))")
    }

    private static func name(of slot: DocumentInlineSlot) -> String {
        switch slot {
        case .content: "text"
        case .title: "title"
        case .sentence: "sentence"
        case .translation: "translation"
        case .caption: "caption"
        }
    }

    static func title(of block: DocumentBlock) -> String {
        if case let .media(reference, _) = block { return title(of: reference.kind) }
        return DocumentBlockKind(block)?.title ?? ""
    }

    static func systemImage(of block: DocumentBlock) -> String {
        if case let .media(reference, _) = block { return systemImage(of: reference.kind) }
        return DocumentBlockKind(block)?.systemImage ?? "doc"
    }

    static func title(of kind: MediaKind) -> String {
        switch kind {
        case .audio: "Audio"
        case .image: "Image"
        case .gif: "GIF"
        case .video: "Video"
        }
    }

    static func systemImage(of kind: MediaKind) -> String {
        switch kind {
        case .audio: "waveform"
        case .image: "photo"
        case .gif: "photo.stack"
        case .video: "film"
        }
    }

    static func title(of style: DocumentListStyle) -> String {
        switch style {
        case .bullet: "Bulleted"
        case .decimal: "1, 2, 3"
        case .lowerAlpha: "a, b, c"
        case .upperAlpha: "A, B, C"
        }
    }
}

/// The inline text of one block slot, with any inline recordings listed
/// below it for removal.
private struct InlineSlotEditor: View {
    let model: RichDocumentEditorModel
    let address: DocumentBlockAddress
    let slot: DocumentInlineSlot
    let label: String
    let identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PlatformRichTextEditor(
                label: label,
                spans: Binding(get: { model.spans(at: address, slot: slot) },
                               set: { model.setSpans($0, at: address, slot: slot) }),
                accessibilityIdentifier: identifier
            )
            let recordings = DocumentInlineEditing.audio(in: model.inlines(at: address, slot: slot))
            ForEach(recordings.indices, id: \.self) { position in
                RecordingRow(title: "Inline recording \(position + 1)") {
                    model.removeInlineAudio(at: address, slot: slot, position: position)
                }
            }
        }
    }
}

private struct RecordingRow: View {
    let title: String
    let remove: () -> Void

    var body: some View {
        HStack {
            Label(title, systemImage: "waveform").foregroundStyle(.secondary)
            Spacer()
            Button(role: .destructive, action: remove) { Image(systemName: "minus.circle.fill") }
                .accessibilityLabel("Remove \(title)")
        }
    }
}

private struct DocumentListEditor: View {
    let model: RichDocumentEditorModel
    let address: DocumentBlockAddress
    let style: DocumentListStyle
    let start: Int
    let itemCount: Int
    let identifier: String

    private var blockIdentifier: String { "\(identifier)-block\(address.identifier)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if style != .bullet {
                Stepper(value: Binding(get: { start }, set: { model.setListStart($0, at: address) }),
                        in: RichDocumentValidation.listStarts) {
                    Text("Starts at \(RichDocumentLayout.listMarker(style: style, start: start, index: 0))")
                }
                .accessibilityIdentifier("\(blockIdentifier)-start")
            }
            ForEach(0..<itemCount, id: \.self) { item in
                HStack(alignment: .top, spacing: 8) {
                    Text(RichDocumentLayout.listMarker(style: style, start: start, index: item))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                    CompactBlocksEditor(model: model, container: model.listItemContainer(address, item: item),
                                        label: "Item \(item + 1)", identifier: identifier)
                    Button(role: .destructive) { model.removeListItem(at: address, item: item) } label: {
                        Image(systemName: "minus.circle")
                    }
                    .disabled(itemCount <= 1)
                    .accessibilityLabel("Remove item \(item + 1)")
                    .accessibilityIdentifier("\(blockIdentifier)-item\(item)-remove")
                }
            }
            Button { model.addListItem(at: address) } label: { Label("Add Item", systemImage: "plus") }
                .accessibilityIdentifier("\(blockIdentifier)-addItem")
        }
    }
}

/// A grid of cells; choosing one edits it below the grid, with row and
/// column controls relative to it.
private struct DocumentTableEditor: View {
    let model: RichDocumentEditorModel
    let address: DocumentBlockAddress
    let identifier: String
    @State private var selected: TableCellPosition?

    private struct TableCellPosition: Hashable {
        var row: Int
        var cell: Int
    }

    private var blockIdentifier: String { "\(identifier)-block\(address.identifier)" }

    var body: some View {
        let rows: [DocumentTableRow] = if case let .table(rows)? = model.block(at: address) { rows } else { [] }
        let current = selected.flatMap { position in
            rows.indices.contains(position.row) && rows[position.row].cells.indices.contains(position.cell)
                ? position : nil
        }
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 4, verticalSpacing: 4) {
                    ForEach(rows.indices, id: \.self) { row in
                        GridRow {
                            ForEach(rows[row].cells.indices, id: \.self) { cell in
                                cellButton(rows[row].cells[cell], position: TableCellPosition(row: row, cell: cell),
                                           isSelected: current == TableCellPosition(row: row, cell: cell))
                                    .gridCellColumns(max(1, rows[row].cells[cell].columnSpan))
                            }
                        }
                    }
                }
                .padding(1)
            }
            if let current {
                CompactBlocksEditor(model: model,
                                    container: model.cellContainer(address, row: current.row, cell: current.cell),
                                    label: "Row \(current.row + 1), cell \(current.cell + 1)", identifier: identifier)
                    .id(current)
            } else {
                Text("Choose a cell to edit it.").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button { model.addTableRow(at: address, after: current?.row) } label: {
                    Label("Add Row", systemImage: "plus")
                }
                .accessibilityIdentifier("\(blockIdentifier)-addRow")
                Button { model.addTableColumn(at: address, after: current?.cell) } label: {
                    Label("Add Column", systemImage: "plus")
                }
                .accessibilityIdentifier("\(blockIdentifier)-addColumn")
                if let current {
                    Button(role: .destructive) { model.removeTableRow(at: address, row: current.row) } label: {
                        Label("Remove Row", systemImage: "minus")
                    }
                    .disabled(rows.count <= 1)
                    .accessibilityIdentifier("\(blockIdentifier)-removeRow")
                    Button(role: .destructive) { model.removeTableColumn(at: address, column: current.cell) } label: {
                        Label("Remove Column", systemImage: "minus")
                    }
                    .disabled(rows.contains { $0.cells.count <= 1 })
                    .accessibilityIdentifier("\(blockIdentifier)-removeColumn")
                }
            }
            .font(.caption)
        }
    }

    private func cellButton(_ cell: DocumentTableCell, position: TableCellPosition, isSelected: Bool) -> some View {
        let text = RichDocument(blocks: cell.blocks).plainText
        return Button { selected = position } label: {
            Text(text.isEmpty ? " " : text)
                .fontWeight(cell.isHeader ? .semibold : .regular)
                .lineLimit(2)
                .frame(minWidth: 72, minHeight: 28, alignment: .leading)
                .padding(4)
                .background(isSelected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 4))
        }
        .accessibilityLabel("Row \(position.row + 1), cell \(position.cell + 1)\(text.isEmpty ? ", empty" : ", \(text)")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("\(blockIdentifier)-r\(position.row)c\(position.cell)")
    }
}
