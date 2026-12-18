import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

/// The Studio proves a draft using the same generated card coordinates and
/// content resolution as Study. A proof never records or grades a review.
struct CardSetupEditorProof {
    private static let maximumRowCombinations = 256

    let item: Item
    let type: ItemType
    let template: Template?
    let cards: [Card]
    let isSavedSample: Bool
    let isLimited: Bool
    let emptyReason: String

    init(draft: ItemTypeStudioDraft, setup: CardSetupDraft, sampleItem: Item?) {
        let savedSample = sampleItem.flatMap { $0.itemTypeID == draft.id ? $0 : nil }
        let source = savedSample ?? Self.exampleItem(for: draft, setup: setup)
        let template = try? setup.template()
        let prepared = Self.boundedSource(source, lists: draft.lists, selected: setup.cardCreation?.listIDs ?? [])
        let type = ItemType(id: draft.id, name: draft.name, fields: draft.fields.map(\.fieldDefinition),
                            templates: template.map { [$0] } ?? [], lists: prepared.lists)
        let cards = CardGenerator.cards(for: prepared.item, type: type, deterministicIDs: true)
        self.item = prepared.item
        self.type = type
        self.template = template
        self.cards = cards
        isSavedSample = savedSample != nil
        isLimited = prepared.limited
        emptyReason = Self.emptyReason(
            template: template, source: source, lists: draft.lists,
            selected: setup.cardCreation?.listIDs ?? [],
            fields: draft.sourceFields(for: setup), limited: prepared.limited
        )
    }

    var sampleLabel: String {
        guard isSavedSample else { return "Example values" }
        for field in type.fields where field.type == .text || field.type == .richText {
            guard let value = item.value(for: field.id) else { continue }
            let title = ItemDisplay.plainText(from: value)
            if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return title }
        }
        return "Saved item"
    }

    func card(_ selectedID: UUID?) -> DueCard? {
        guard let template, let card = cards.first(where: { $0.id == selectedID }) ?? cards.first else { return nil }
        return DueCard(card: card, item: item, itemType: type, template: template)
    }

    func coordinate(_ card: Card) -> String {
        var labels = card.rowSelections.compactMap { selection -> String? in
            guard let list = type.lists.first(where: { $0.id == selection.listID }),
                  let row = list.rows(in: item).first(where: { $0.id == selection.rowID }) else { return nil }
            return PracticeProgression.rowLabel(row, in: list)
        }
        if let group = card.clozeGroup { labels.append("Blank \(group)") }
        if let group = card.occlusionGroup { labels.append("Mask \(group)") }
        return labels.isEmpty ? "Card" : labels.joined(separator: " · ")
    }

    private static func exampleItem(for draft: ItemTypeStudioDraft, setup: CardSetupDraft) -> Item {
        let absent = setup.availability?.condition.map { missingFields(for: $0) } ?? []
        let fields = draft.fields.compactMap { field -> FieldValue? in
            guard !absent.contains(field.id), let value = exampleValue(for: field) else { return nil }
            return FieldValue(fieldID: field.id, value: value)
        }
        return Item(id: draft.id, itemTypeID: draft.id, fields: fields)
    }

    private static func missingFields(for condition: SlotCondition) -> Set<UUID> {
        switch condition {
        case let .fieldEmpty(id): [id]
        case .fieldNotEmpty: []
        case let .any(children), let .all(children):
            children.reduce(into: Set<UUID>()) { $0.formUnion(missingFields(for: $1)) }
        }
    }

    private static func exampleValue(for field: ItemTypeFieldDraft) -> ContentValue? {
        let name = field.name.isEmpty ? "Field" : field.name
        switch field.type {
        case .text:
            return .text("Example \(name)")
        case .richText:
            return .rich([Span("Example \(name)")])
        case .number:
            return .number(42)
        case .checkbox:
            return .checkbox(true)
        case .cloze:
            return .cloze("A sample sentence.", blanks: [.init(group: 1, start: 2, length: 6, hint: "example")])
        case .document:
            return .document(RichDocument(blocks: [.paragraph([.span(Span("Example \(name)"))])]))
        case .audio, .image, .gif, .video, .imageOcclusion, .studyExercise:
            return nil
        }
    }

    /// Keep a pathological cartesian product from blocking the editor. The
    /// limit belongs to the interactive proof, never to the save/review plan.
    private static func boundedSource(
        _ source: Item, lists: [ItemList], selected: [UUID]
    ) -> (item: Item, lists: [ItemList], limited: Bool) {
        var item = source
        var lists = lists
        var remaining = maximumRowCombinations
        var limited = false
        for listID in selected {
            guard let index = lists.firstIndex(where: { $0.id == listID }) else { continue }
            let rows = lists[index].rows(in: source)
            guard !rows.isEmpty else { continue }
            let shown = Array(rows.prefix(remaining))
            remaining = max(1, remaining / shown.count)
            guard shown.count < rows.count else { continue }
            limited = true
            if lists[index].sharedRows != nil {
                lists[index].sharedRows = shown
            } else if let field = item.fields.firstIndex(where: { $0.fieldID == listID }) {
                item.fields[field].value = .rows(shown)
            }
        }
        return (item, lists, limited)
    }

    private static func emptyReason(
        template: Template?, source: Item, lists: [ItemList], selected: [UUID],
        fields: [ItemTypeFieldDraft], limited: Bool
    ) -> String {
        guard let template else { return "Complete the setup to preview a generated card." }
        if let empty = lists.first(where: { selected.contains($0.id) && $0.rows(in: source).isEmpty }) {
            return "“\(empty.name)” has no rows for this sample."
        }
        if limited { return "The combinations shown in this proof do not generate a card." }
        if let condition = template.generateWhen {
            let rule = describe(condition, fields: fields)
            return "No card matches the generation rules for this sample. Generate only when \(rule)."
        }
        if let filters = template.cardCreation?.checkedFieldIDs, !filters.isEmpty {
            let names = filters.compactMap { id in fields.first(where: { $0.id == id })?.name }
            let checkboxes = names.isEmpty ? "the required fields" : names.joined(separator: ", ")
            return "No card matches the required checked values: \(checkboxes)."
        }
        switch template.promptFormat {
        case .cloze: return "Choose a sample with a marked blank."
        case .imageOcclusion: return "Choose a sample with an image and a mask group."
        case .standard: return "This setup does not generate a card for the sample."
        }
    }
    private static func describe(_ condition: SlotCondition, fields: [ItemTypeFieldDraft]) -> String {
        func name(_ id: UUID) -> String {
            fields.first(where: { $0.id == id })?.name ?? "the selected field"
        }
        switch condition {
        case let .fieldNotEmpty(id): return "“\(name(id))” has a value"
        case let .fieldEmpty(id): return "“\(name(id))” is empty"
        case let .all(children):
            return children.map { "(\(describe($0, fields: fields)))" }.joined(separator: " and ")
        case let .any(children):
            return children.map { "(\(describe($0, fields: fields)))" }.joined(separator: " or ")
        }
    }

}

struct CardSetupEditorStudyCard<Component: View>: View {
    let card: DueCard
    let revealed: Bool
    let mediaStore: MediaStore?
    let mobileReading: Bool
    let allowsAutoplay: Bool
    @ViewBuilder let component: (ResolvedTemplateComponent, ContentValueView) -> Component

    var body: some View {
        let item = card.studyItem
        let layout = StudyStageGeometry.effectiveLayout(for: card.template, item: item)
        let centered = !mobileReading && layout == .focus && card.response == .onYourOwn
        let components = TypedClozeStudyPresentation.components(
            for: card.template, item: item, clozeGroup: card.card.clozeGroup, isAnswerRevealed: revealed
        )
        StudyAnswerReview(
            layout: layout,
            components: components,
            isAnswerRevealed: revealed,
            inlineAnswer: card.inlineStudyAnswer,
            mobileReading: mobileReading,
            centersAnswer: centered
        ) { value, hole in
            let content = ContentValueView(
                value: value.value,
                presentation: presentation(for: value),
                isAnswerRevealed: revealed,
                mediaStore: mediaStore,
                isStudyContent: true,
                occlusionGroup: card.card.occlusionGroup,
                clozeGroup: card.card.clozeGroup,
                textStyle: .forStudyHole(hole),
                alignment: revealed && !centered
                    && (layout == .focus || hole == .answer || hole == .context) ? .leading : .center,
                label: ContentValueLabel.fieldName(for: value, in: card.template, itemType: card.itemType)
            )
            if card.template.fitStudyArea && !revealed && hole == .question && value.purpose == .question,
               case .text = value.value {
                StudyAreaFittedPrompt { component(value, content) }
                    .frame(minHeight: 140)
            } else {
                component(value, content)
            }
        }
        .cardWireframeIntrinsicSizing(referenceHeight: 240)
    }

    private func presentation(for component: ResolvedTemplateComponent) -> Presentation {
        var presentation = component.presentation
        if !allowsAutoplay, presentation.media == .autoplay || presentation.media == .loop {
            presentation.media = .playOnTap
        }
        return presentation
    }
}

/// Measure the target instead of assuming every block is a one-line row. The
/// before/after drop uses the same operation as the visible Move commands.
struct StudioContentDragTarget: ViewModifier {
    let id: UUID
    let move: (UUID, UUID, Bool) -> Bool
    @State private var height = CGFloat.zero
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .draggable(id.uuidString)
            .dropDestination(for: String.self) { payload, point in
                guard let dragged = payload.first.flatMap(UUID.init(uuidString:)) else { return false }
                return move(dragged, id, point.y < height / 2)
            } isTargeted: { targeted = $0 }
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
    }
}
