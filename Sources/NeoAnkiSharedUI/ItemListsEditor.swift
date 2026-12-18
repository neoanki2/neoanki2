import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

public struct ItemListsEditor: View {
    @Binding private var lists: [ItemList]
    private let richTextEditor: (FieldDef, Binding<[Span]>) -> AnyView
    private let removeList: ((UUID) -> Void)?

    public init(lists: Binding<[ItemList]>, richTextEditor: @escaping (FieldDef, Binding<[Span]>) -> AnyView) {
        _lists = lists
        self.richTextEditor = richTextEditor
        removeList = nil
    }

    /// Edits a Studio draft's lists. Removing a list also removes it from every
    /// Card Setup's **Create cards from**, including its role and filters.
    public init(draft: Binding<ItemTypeStudioDraft>, richTextEditor: @escaping (FieldDef, Binding<[Span]>) -> AnyView) {
        _lists = draft.lists
        self.richTextEditor = richTextEditor
        removeList = { id in
            var current = draft.wrappedValue
            current.removeList(id: id)
            draft.wrappedValue = current
        }
    }

    public var body: some View {
        ForEach(lists) { list in
            let listBinding = ItemListEditingBindings.element(list, in: $lists)
            DisclosureGroup(list.name.isEmpty ? "Untitled list" : list.name) {
                TextField("List name", text: listBinding.name)
                Toggle("Share rows across items", isOn: Binding(
                    get: { listBinding.wrappedValue.sharedRows != nil },
                    set: { shared in listBinding.wrappedValue.sharedRows = shared ? [] : nil }
                ))
                ForEach(list.columns) { column in
                    let columnBinding = ItemListEditingBindings.element(column, in: listBinding.columns)
                    VStack(alignment: .leading) {
                        TextField("Column name", text: columnBinding.name)
                        Picker("Column type", selection: columnBinding.type) {
                            Text("Text").tag(FieldType.text)
                            Text("Rich Text").tag(FieldType.richText)
                            Text("Number").tag(FieldType.number)
                            Text("Checkbox").tag(FieldType.checkbox)
                            Text("Cloze").tag(FieldType.cloze)
                        }
                        Toggle("Required", isOn: columnBinding.isRequired)
                        Button("Remove Column", role: .destructive) {
                            var current = listBinding.wrappedValue
                            current.columns.removeAll { $0.id == column.id }
                            for index in current.sharedRows?.indices ?? 0..<0 {
                                current.sharedRows?[index].values.removeAll { $0.fieldID == column.id }
                            }
                            listBinding.wrappedValue = current
                        }
                    }
                }
                Button("Add Column", systemImage: "plus") {
                    listBinding.wrappedValue.columns.append(FieldDef(name: "", type: .text))
                }
                if list.sharedRows != nil {
                    ItemListRowsEditor(list: listBinding, rows: ItemListEditingBindings.sharedRows(in: listBinding),
                                       richTextEditor: richTextEditor)
                }
                Button("Remove List", role: .destructive) {
                    if let removeList { removeList(list.id) } else { lists.removeAll { $0.id == list.id } }
                }
            }
        }
        Button("Add List", systemImage: "plus") {
            lists.append(ItemList(name: "", columns: [FieldDef(name: "", type: .text)]))
        }
    }
}

public struct ItemListRowsEditor: View {
    @Binding private var list: ItemList
    @Binding private var rows: [ItemListRow]
    private let richTextEditor: (FieldDef, Binding<[Span]>) -> AnyView
    @State private var isPasting = false
    @State private var pasteText = ""

    public init(list: ItemList, rows: Binding<[ItemListRow]>,
                richTextEditor: @escaping (FieldDef, Binding<[Span]>) -> AnyView) {
        self.init(list: .constant(list), rows: rows, richTextEditor: richTextEditor)
    }

    fileprivate init(list: Binding<ItemList>, rows: Binding<[ItemListRow]>,
                     richTextEditor: @escaping (FieldDef, Binding<[Span]>) -> AnyView) {
        _list = list
        _rows = rows
        self.richTextEditor = richTextEditor
    }

    public var body: some View {
        ForEach(rows) { row in
            let rowBinding = ItemListEditingBindings.element(row, in: $rows)
            Group {
                if ItemListRowPaste.editsInline(list.columns) {
                    inlineRow(row, binding: rowBinding)
                } else {
                    let title = row.values.lazy.map(\.value.plainText).first { !$0.isEmpty }
                    DisclosureGroup(title ?? "Row \((rows.firstIndex { $0.id == row.id } ?? 0) + 1)") {
                        ForEach(list.columns) { column in
                            ListCellEditor(column: column,
                                           value: ItemListEditingBindings.cell(column, in: rowBinding, list: $list),
                                           richTextEditor: richTextEditor)
                        }
                        Button("Remove Row", role: .destructive) {
                            rows.removeAll { $0.id == row.id }
                        }
                    }
                }
            }
            .contextMenu {
                Button("Move Up") { move(row.id, by: -1) }.disabled(rows.first?.id == row.id)
                Button("Move Down") { move(row.id, by: 1) }.disabled(rows.last?.id == row.id)
                Button("Remove Row", role: .destructive) { rows.removeAll { $0.id == row.id } }
            }
        }
        .onMove { rows.move(fromOffsets: $0, toOffset: $1) }
        HStack {
            Button("Add Row", systemImage: "plus") { rows.append(ItemListRow()) }
            if ItemListRowPaste.supportsPaste(list.columns) {
                Button("Paste Rows", systemImage: "doc.on.clipboard") { isPasting.toggle() }
                    .accessibilityHint("Add one row per line")
            }
        }
        .buttonStyle(.borderless)
        if isPasting { pasteEditor }
    }

    private func inlineRow(_ row: ItemListRow, binding rowBinding: Binding<ItemListRow>) -> some View {
        HStack(spacing: 8) {
            ForEach(list.columns) { column in
                ListCellEditor(column: column,
                               value: ItemListEditingBindings.cell(column, in: rowBinding, list: $list),
                               richTextEditor: richTextEditor)
            }
            Button("Remove Row", systemImage: "minus.circle", role: .destructive) {
                rows.removeAll { $0.id == row.id }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove row \((rows.firstIndex { $0.id == row.id } ?? 0) + 1)")
        }
    }

    @ViewBuilder
    private var pasteEditor: some View {
        let lines = ItemListRowPaste.parse(pasteText, columns: list.columns)
        let valid = lines.compactMap(\.row)
        VStack(alignment: .leading, spacing: 6) {
            Text(list.columns.count > 1
                 ? "Paste one row per line. Separate columns with a tab or comma."
                 : "Paste one value per line.")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $pasteText)
                .font(.body.monospaced())
                .frame(minHeight: 88, maxHeight: 180)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                .accessibilityLabel("Rows to paste")
                .accessibilityIdentifier("itemListPasteText")
            ForEach(lines) { line in
                if let problem = line.problem {
                    Label("\(line.text) — \(problem)", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if let row = line.row {
                    Label(PracticeProgression.rowLabel(row, in: list), systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Button(valid.count == 1 ? "Add 1 Row" : "Add \(valid.count) Rows") {
                    rows.append(contentsOf: valid)
                    // Invalid lines stay for correction.
                    pasteText = lines.filter { $0.problem != nil }.map(\.text).joined(separator: "\n")
                    if pasteText.isEmpty { isPasting = false }
                }
                .disabled(valid.isEmpty)
                .accessibilityIdentifier("itemListPasteCommit")
                Button("Cancel") { pasteText = ""; isPasting = false }
            }
            .buttonStyle(.borderless)
        }
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let index = rows.firstIndex(where: { $0.id == id }), rows.indices.contains(index + offset) else { return }
        rows.swapAt(index, index + offset)
    }
}

/// Parses pasted rows, one per line, before they are added, so an author can
/// see every invalid value next to its line.
enum ItemListRowPaste {
    struct Line: Identifiable, Equatable {
        let id: Int
        let text: String
        /// The row to add; nil when the line has a problem.
        let row: ItemListRow?
        let problem: String?
    }

    /// Text, number, and checkbox columns are edited in a single row line.
    static func editsInline(_ columns: [FieldDef]) -> Bool {
        !columns.isEmpty && columns.count <= 3 && columns.allSatisfy { inlineTypes.contains($0.type) }
    }

    static func supportsPaste(_ columns: [FieldDef]) -> Bool {
        !columns.isEmpty && columns.allSatisfy { pasteTypes.contains($0.type) }
    }

    private static let inlineTypes: Set<FieldType> = [.text, .number, .checkbox]
    private static let pasteTypes: Set<FieldType> = [.text, .richText, .number, .checkbox]

    static func parse(_ text: String, columns: [FieldDef], locale: Locale = .current) -> [Line] {
        text.components(separatedBy: .newlines).enumerated().compactMap { index, raw in
            // Keep tabs: a leading tab is an empty first column.
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: " "))
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            let cells = split(line, columns: columns.count)
            guard cells.count <= columns.count else {
                return Line(id: index, text: line, row: nil,
                            problem: "\(cells.count) values for \(columns.count) column\(columns.count == 1 ? "" : "s")")
            }
            var values: [FieldValue] = []
            for (offset, column) in columns.enumerated() {
                let cell = offset < cells.count ? cells[offset] : ""
                if cell.isEmpty {
                    if column.isRequired {
                        return Line(id: index, text: line, row: nil, problem: "\(columnName(column)) is required")
                    }
                    continue
                }
                switch value(cell, for: column, locale: locale) {
                case let .success(value): values.append(FieldValue(fieldID: column.id, value: value))
                case let .failure(problem): return Line(id: index, text: line, row: nil, problem: problem.message)
                }
            }
            return Line(id: index, text: line, row: ItemListRow(values: values), problem: nil)
        }
    }

    private struct Problem: Error { let message: String }

    private static func split(_ line: String, columns: Int) -> [String] {
        let separator: Character? = line.contains("\t") ? "\t" : columns > 1 && line.contains(",") ? "," : nil
        guard let separator else { return [line] }
        return line.split(separator: separator, omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func value(_ cell: String, for column: FieldDef, locale: Locale) -> Result<ContentValue, Problem> {
        switch column.type {
        case .number:
            // "60 BPM" in a BPM column is the number 60.
            var text = cell
            let unit = column.name.trimmingCharacters(in: .whitespaces)
            if !unit.isEmpty, text.lowercased().hasSuffix(" " + unit.lowercased()) {
                text = String(text.dropLast(unit.count)).trimmingCharacters(in: .whitespaces)
            }
            let formatter = NumberFormatter()
            formatter.locale = locale
            formatter.numberStyle = .decimal
            if let number = Double(text) ?? formatter.number(from: text)?.doubleValue {
                return .success(.number(number))
            }
            return .failure(Problem(message: "“\(cell)” is not a number"))
        case .checkbox:
            switch cell.lowercased() {
            case "yes", "y", "true", "1", "x", "✓": return .success(.checkbox(true))
            case "no", "n", "false", "0", "-": return .success(.checkbox(false))
            default: return .failure(Problem(message: "Use yes or no for \(columnName(column))"))
            }
        case .richText:
            return .success(.rich([Span(cell)]))
        default:
            return .success(.text(cell, lang: nil))
        }
    }

    private static func columnName(_ column: FieldDef) -> String {
        column.name.isEmpty ? "This column" : column.name
    }
}

enum ItemListEditingBindings {
    /// AppKit can finish editing after SwiftUI removes a field. Resolve its
    /// element on every access so a delayed write follows the ID or is ignored.
    static func element<Element: Identifiable & Sendable>(
        _ element: Element, in collection: Binding<[Element]>
    ) -> Binding<Element> where Element.ID: Sendable {
        let id = element.id
        return Binding(
            get: { collection.wrappedValue.first { $0.id == id } ?? element },
            set: { value in
                var current = collection.wrappedValue
                guard let index = current.firstIndex(where: { $0.id == id }) else { return }
                current[index] = value
                collection.wrappedValue = current
            }
        )
    }

    static func sharedRows(in list: Binding<ItemList>) -> Binding<[ItemListRow]> {
        Binding(
            get: { list.wrappedValue.sharedRows ?? [] },
            set: { rows in
                guard list.wrappedValue.sharedRows != nil else { return }
                list.wrappedValue.sharedRows = rows
            }
        )
    }

    static func cell(_ column: FieldDef, in row: Binding<ItemListRow>, list: Binding<ItemList>) -> Binding<ContentValue> {
        Binding(
            get: { row.wrappedValue.values.first { $0.fieldID == column.id }?.value ?? .empty },
            set: { value in
                guard list.wrappedValue.columns.contains(where: {
                    $0.id == column.id && $0.type == column.type
                }) else { return }
                var current = row.wrappedValue
                current.values.removeAll { $0.fieldID == column.id }
                if !value.isEmpty { current.values.append(FieldValue(fieldID: column.id, value: value)) }
                row.wrappedValue = current
            }
        )
    }
}

private struct ListCellEditor: View {
    let column: FieldDef
    @Binding var value: ContentValue
    let richTextEditor: (FieldDef, Binding<[Span]>) -> AnyView
    @State private var blankText = ""
    @State private var keepsSpanEditor = false

    var body: some View {
        switch column.type {
        case .checkbox:
            Toggle(column.name, isOn: Binding(
                get: { value == .checkbox(true) },
                set: { value = .checkbox($0) }
            ))
        case .number:
            TextField(column.name, value: Binding<Double?>(
                get: { if case let .number(number) = value { number } else { nil } },
                set: { value = $0.map(ContentValue.number) ?? .empty }
            ), format: .number)
        case .cloze:
            TextField(column.name, text: Binding(get: { value.plainText }, set: { text in
                let blanks = ClozeSpanRebaser.rebase(spans: clozeBlanks, from: value.plainText, to: text).spans
                value = .cloze(text, blanks: blanks)
            }), axis: .vertical)
            HStack {
                TextField("Text to hide", text: $blankText)
                Button("Add Blank") { addBlank() }
                    .buttonStyle(.borderless)
                    .disabled(blankRange == nil)
            }
            if !clozeBlanks.isEmpty {
                Text(ClozeValidation.displayText(from: value.plainText, blanks: clozeBlanks, revealed: false))
                    .foregroundStyle(.secondary)
                ForEach(clozeBlanks.indices, id: \.self) { index in
                    TextField("Cue for blank \(index + 1)", text: Binding(
                        get: { clozeBlanks.indices.contains(index) ? clozeBlanks[index].hint ?? "" : "" },
                        set: { cue in
                            var blanks = clozeBlanks
                            guard blanks.indices.contains(index) else { return }
                            let trimmed = cue.trimmingCharacters(in: .whitespacesAndNewlines)
                            blanks[index].hint = trimmed.isEmpty ? nil : trimmed
                            value = .cloze(value.plainText, blanks: blanks)
                        }
                    ))
                }
                Button("Clear Blanks") { value = .cloze(value.plainText, blanks: []) }
                    .buttonStyle(.borderless)
            }
        case .text, .richText:
            if column.type == .richText || usesSpans || keepsSpanEditor {
                richTextEditor(column, Binding(
                    get: {
                        switch value {
                        case let .rich(spans): spans
                        case let .text(text, language): [Span(text, language: language)]
                        default: []
                        }
                    },
                    set: { value = column.contentValue(from: $0) }
                ))
                .onAppear { keepsSpanEditor = true }
            } else {
                TextField(column.name, text: Binding(
                    get: { value.plainText },
                    set: { text in
                        let language: String? = if case let .text(_, language) = value { language } else { nil }
                        value = .text(text, lang: language)
                    }
                ), axis: .vertical)
            }
        default: EmptyView()
        }
    }

    private var usesSpans: Bool {
        if case .rich = value { return true }
        return false
    }

    private var clozeBlanks: [ClozeSpan] {
        guard case let .cloze(_, blanks) = value else { return [] }
        return blanks
    }

    private var blankRange: Range<String.Index>? {
        guard !blankText.isEmpty else { return nil }
        let text = value.plainText
        var start = text.startIndex
        while start < text.endIndex, let match = text.range(of: blankText, range: start..<text.endIndex) {
            let offset = text.distance(from: text.startIndex, to: match.lowerBound)
            let end = offset + text.distance(from: match.lowerBound, to: match.upperBound)
            if !clozeBlanks.contains(where: { offset < $0.start + $0.length && $0.start < end }) { return match }
            start = match.upperBound
        }
        return nil
    }

    private func addBlank() {
        guard let range = blankRange else { return }
        let text = value.plainText
        let group = (clozeBlanks.map(\.group).max() ?? 0) + 1
        value = .cloze(text, blanks: clozeBlanks + [ClozeSpan(
            group: group, start: text.distance(from: text.startIndex, to: range.lowerBound),
            length: text.distance(from: range.lowerBound, to: range.upperBound)
        )])
        blankText = ""
    }
}

private extension ContentValue {
    var plainText: String {
        if case let .cloze(text, _) = self { return text }
        return ItemDisplay.plainText(from: self)
    }
}

public enum CardCreationSummary {
    public static func preview(_ item: Item, type: ItemType, original: Item? = nil) -> CardCreationPreview {
        CardCreationPreview(
            existing: original.map { CardGenerator.cards(for: $0, type: type) } ?? [],
            desired: CardGenerator.cards(for: item, type: type),
            context: CardCreationContext(previousType: type, updatedType: type, original: original, updated: item)
        )
    }

    /// Whether an edit changes which cards exist, so the editor should explain it.
    public static func changesCards(_ preview: CardCreationPreview) -> Bool {
        preview.added > 0 || preview.retired > 0
    }
}

/// Names each card an edit adds or retires, and why. Added-only edits get the
/// same lightweight explanation as edits that retire cards.
public struct CardCreationChangesView: View {
    private let preview: CardCreationPreview

    public init(preview: CardCreationPreview) { self.preview = preview }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(CardCreationExplanation.summary(for: preview))
            ForEach(CardCreationExplanation.entries(for: preview), id: \.self) { line in
                Label(line.text, systemImage: Self.symbol(for: line.kind))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cardCreationChanges")
    }

    private static func symbol(for kind: CardCreationChange.Kind?) -> String {
        switch kind {
        case .added: "plus.circle"
        case .retired: "minus.circle"
        case nil: "ellipsis.circle"
        }
    }
}

/// Interactive preview of a generated card using the same resolved content and
/// answer evaluator as a regular session.
public struct ItemGeneratedCardPreview: View {
    private let cards: [Card]
    private let item: Item
    private let type: ItemType
    private let mediaStore: MediaStore?
    @State private var index = 0
    @State private var revealed = false
    @State private var typedAnswer = ""
    @State private var evaluation: AnswerEvaluation?

    public init(item: Item, type: ItemType, mediaStore: MediaStore? = nil) {
        self.item = item
        self.type = type
        self.mediaStore = mediaStore
        cards = CardGenerator.cards(for: item, type: type, deterministicIDs: true)
    }

    public var body: some View {
        if let card = cards.isEmpty ? nil : cards[min(index, cards.count - 1)],
           let template = type.templates.first(where: { $0.id == card.templateID }) {
            let due = DueCard(card: card, item: item, itemType: type, template: template)
            DisclosureGroup("Preview a card") {
                LabeledContent(template.name, value: "\(min(index + 1, cards.count)) of \(cards.count)")
                ForEach(due.studyComponents) { component in
                    if component.purpose != .expectedAnswer || revealed,
                       component.presentation.reveal == .always || revealed {
                        preview(component.value, card: card)
                    }
                }
                if !revealed {
                    if due.response == .type {
                        TextField("Type an answer", text: $typedAnswer)
                        Button("Check Answer") {
                            evaluation = StudyResponseEvaluator.evaluate(typedAnswer, for: due)
                            revealed = true
                        }
                        .disabled(typedAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Button("Show Answer") { revealed = true }
                }
                if let evaluation {
                    switch evaluation {
                    case .correct: Label("Correct", systemImage: "checkmark.circle")
                    case .incorrect: Label("Try again", systemImage: "xmark.circle")
                    case .unavailable: Text("No checkable answer")
                    }
                }
                if cards.count > 1 {
                    Button("Next Card") { index = (index + 1) % cards.count; resetAnswer() }
                }
            }
            .onChange(of: item.fields) { resetAnswer() }
        }
    }

    private func resetAnswer() {
        revealed = false
        typedAnswer = ""
        evaluation = nil
    }

    @ViewBuilder
    private func preview(_ value: ContentValue, card: Card) -> some View {
        switch value {
        case let .cloze(text, blanks):
            Text(SharedStudyClozePresentation.displayText(
                from: text, blanks: blanks, isAnswerRevealed: revealed, group: card.clozeGroup
            ))
        case let .imageOcclusion(content):
            ImageOcclusionStudyView(content: content, mediaStore: mediaStore, group: card.occlusionGroup, revealed: revealed)
        default:
            Text(ItemDisplay.plainText(from: value))
        }
    }
}
