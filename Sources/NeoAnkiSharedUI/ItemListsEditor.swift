import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

public struct ItemListsEditor: View {
    @Binding private var lists: [ItemList]
    private let richTextEditor: (FieldDef, Binding<[Span]>) -> AnyView

    public init(lists: Binding<[ItemList]>, richTextEditor: @escaping (FieldDef, Binding<[Span]>) -> AnyView) {
        _lists = lists
        self.richTextEditor = richTextEditor
    }

    public var body: some View {
        ForEach($lists) { $list in
            DisclosureGroup(list.name.isEmpty ? "Untitled list" : list.name) {
                TextField("List name", text: $list.name)
                Toggle("Share rows across items", isOn: Binding(
                    get: { list.sharedRows != nil },
                    set: { shared in list.sharedRows = shared ? [] : nil }
                ))
                ForEach($list.columns) { $column in
                    VStack(alignment: .leading) {
                        TextField("Column name", text: $column.name)
                        Picker("Column type", selection: $column.type) {
                            Text("Text").tag(FieldType.text)
                            Text("Rich Text").tag(FieldType.richText)
                            Text("Number").tag(FieldType.number)
                            Text("Checkbox").tag(FieldType.checkbox)
                            Text("Cloze").tag(FieldType.cloze)
                        }
                        Toggle("Required", isOn: $column.isRequired)
                        Button("Remove Column", role: .destructive) {
                            let id = column.id
                            list.columns.removeAll { $0.id == id }
                            for index in list.sharedRows?.indices ?? 0..<0 {
                                list.sharedRows?[index].values.removeAll { $0.fieldID == id }
                            }
                        }
                    }
                }
                Button("Add Column", systemImage: "plus") {
                    list.columns.append(FieldDef(name: "", type: .text))
                }
                if list.sharedRows != nil {
                    ItemListRowsEditor(list: list, rows: Binding(
                        get: { list.sharedRows ?? [] },
                        set: { list.sharedRows = $0 }
                    ), richTextEditor: richTextEditor)
                }
                Button("Remove List", role: .destructive) {
                    let id = list.id
                    lists.removeAll { $0.id == id }
                }
            }
        }
        Button("Add List", systemImage: "plus") {
            lists.append(ItemList(name: "", columns: [FieldDef(name: "", type: .text)]))
        }
    }
}

public struct ItemListRowsEditor: View {
    let list: ItemList
    @Binding var rows: [ItemListRow]
    let richTextEditor: (FieldDef, Binding<[Span]>) -> AnyView

    public init(list: ItemList, rows: Binding<[ItemListRow]>,
                richTextEditor: @escaping (FieldDef, Binding<[Span]>) -> AnyView) {
        self.list = list
        _rows = rows
        self.richTextEditor = richTextEditor
    }

    public var body: some View {
        ForEach($rows) { $row in
            let title = row.values.lazy.map(\.value.plainText).first { !$0.isEmpty }
            DisclosureGroup(title ?? "Row \((rows.firstIndex { $0.id == row.id } ?? 0) + 1)") {
                ForEach(list.columns) { column in
                    ListCellEditor(column: column, value: Binding(
                        get: { row.values.first { $0.fieldID == column.id }?.value ?? .empty },
                        set: { value in
                            row.values.removeAll { $0.fieldID == column.id }
                            if !value.isEmpty { row.values.append(FieldValue(fieldID: column.id, value: value)) }
                        }
                    ), richTextEditor: richTextEditor)
                }
                Button("Remove Row", role: .destructive) {
                    let id = row.id
                    rows.removeAll { $0.id == id }
                }
            }
        }
        Button("Add Row", systemImage: "plus") { rows.append(ItemListRow()) }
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
    public static func message(for preview: CardCreationPreview) -> String {
        CardCreationExplanation.message(for: preview)
    }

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
