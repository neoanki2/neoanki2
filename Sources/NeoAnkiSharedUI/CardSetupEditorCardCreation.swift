import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

/// **Create cards from**: the selected lists with their roles inline, a live
/// preview of the generated cards, the progression rule and clean-attempt
/// description, and **New cards from one item**. Mac, iPhone, and iPad show
/// the same controls in the same order; a Form places each one in its own row.
struct CardCreationSettingsEditor: View {
    @Binding var draft: ItemTypeStudioDraft
    let cardSetupID: UUID
    /// True inside a grouped Form (iPhone and iPad), false in a stacked inspector.
    let isForm: Bool
    var sampleItem: Item? = nil
    @State private var limitNote: String?

    var body: some View {
        if let setup = draft.cardSetups.first(where: { $0.id == cardSetupID }) {
            content(setup, creation: setup.cardCreation ?? CardCreation())
        }
    }

    @ViewBuilder
    private func content(_ setup: CardSetupDraft, creation: CardCreation) -> some View {
        let selected = creation.listIDs.compactMap { id in draft.lists.first { $0.id == id } }
        LabeledContent("Source", value: creation.listIDs.isEmpty
            ? "Item" : creation.listIDs.count == 1 ? "One card per row" : "One card per combination")
        listMenu(creation)
        ForEach(selected) { list in listRow(list, setup: setup, creation: creation) }
        generationSummary(setup)
        if creation.progression != nil {
            Label(PracticeProgressionAuthoring.unlockRuleLine, systemImage: "lock.open")
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(ItemTypeStudioAccessibilityID.unlockRule)
            cleanAttemptEditor(creation)
        }
        newCardsEditor(creation)
        filtersMenu(setup, creation: creation)
        Toggle("Start new cards suspended", isOn: Binding(
            get: { creation.startSuspended },
            set: { suspended in update { $0.startSuspended = suspended } }
        ))
    }

    // MARK: Lists and roles

    private func listMenu(_ creation: CardCreation) -> some View {
        Menu("Select Lists") {
            Button("Item") { update { $0 = PracticeProgressionAuthoring.useItemOnly($0) }; limitNote = nil }
            ForEach(draft.lists) { list in
                Toggle(list.name.isEmpty ? "Untitled list" : list.name, isOn: Binding(
                    get: { creation.listIDs.contains(list.id) },
                    set: { selected in
                        update { $0 = PracticeProgressionAuthoring.setSelected(selected, list: list, in: $0) }
                    }
                ))
            }
        }
        .disabled(draft.lists.isEmpty)
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.selectLists)
    }

    private func listRow(_ list: ItemList, setup: CardSetupDraft, creation: CardCreation) -> some View {
        let role = PracticeProgressionAuthoring.role(of: list.id, in: creation)
        let rows = list.sharedRows.map { "\($0.count) row\($0.count == 1 ? "" : "s")" } ?? "Rows per item"
        let title = HStack(spacing: 4) {
            Text(list.name.isEmpty ? "Untitled list" : list.name).fontWeight(.semibold)
            Text("· \(rows)").foregroundStyle(.secondary)
        }
        .lineLimit(1)
        return VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    title
                    Spacer(minLength: 8)
                    rolePicker(list, role: role, creation: creation).fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    title
                    rolePicker(list, role: role, creation: creation)
                }
            }
            Text(role.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
            if role == .progression, let order = stageOrder(list) {
                Text("Stage order: \(order)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(ItemTypeStudioAccessibilityID.stageOrder)
            }
            if let column = list.columns.first,
               !setup.components.contains(where: { component in
                   list.columns.contains { $0.id == component.source.fieldID }
               }) {
                // A selected list's rows only reach the card once a column is shown.
                Button("Show \(column.name.isEmpty ? "row" : column.name) in the prompt", systemImage: "plus.rectangle") {
                    var current = draft
                    CardSetupEditorReducer.apply(.addComponent(source: .field(column.id), hole: .question),
                                                 to: &current, cardSetupID: cardSetupID)
                    draft = current
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .accessibilityIdentifier(ItemTypeStudioAccessibilityID.showListInPrompt(list.id))
            }
            if role == .variation, creation.progression != nil {
                Picker("Progress", selection: Binding(
                    get: { PracticeProgressionAuthoring.sharing(of: list.id, in: creation) },
                    set: { sharing in
                        update { $0 = PracticeProgressionAuthoring.setSharing(sharing, for: list.id, in: $0) }
                    }
                )) {
                    ForEach(CardCreationProgressSharing.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("\(list.name) progress")
                .accessibilityIdentifier(ItemTypeStudioAccessibilityID.listSharing(list.id))
            }
        }
        .padding(.vertical, isForm ? 2 : 0)
        .accessibilityElement(children: .contain)
    }

    private func rolePicker(_ list: ItemList, role: CardCreationListRole, creation: CardCreation) -> some View {
        Picker("Role", selection: Binding(
            get: { role },
            set: { newRole in
                let edit = PracticeProgressionAuthoring.setRole(newRole, for: list.id,
                                                               in: currentCreation, lists: draft.lists)
                update { $0 = edit.creation }
                limitNote = edit.creation.progression == nil ? nil : edit.note ?? limitNote
            }
        )) {
            ForEach(CardCreationListRole.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("\(list.name) role")
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.listRole(list.id))
    }

    private func stageOrder(_ list: ItemList) -> String? {
        guard let rows = list.sharedRows else { return nil }
        return CardCreationPreviewSummary.stageOrder(rows.map { PracticeProgression.rowLabel($0, in: list) })
    }

    // MARK: Preview

    @ViewBuilder
    private func generationSummary(_ setup: CardSetupDraft) -> some View {
        if let sampleItem, sampleItem.itemTypeID == draft.id {
            let proof = CardSetupEditorProof(draft: draft, setup: setup, sampleItem: sampleItem)
            if let template = proof.template {
                if proof.isLimited {
                    Text("The preview shows a sample of the generated combinations.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                previewSummary(CardCreationPreviewSummary.make(
                    template: template, type: proof.type, item: proof.item
                ))
            }
        } else if let summary = CardCreationPreviewSummary.make(setup: setup, draft: draft) {
            previewSummary(summary)
        }
    }

    private func previewSummary(_ summary: CardCreationPreviewSummary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Preview").font(.subheadline.weight(.semibold))
            Text(summary.headline).font(.callout)
            ForEach(summary.samples, id: \.self) { sample in
                Text(sample).font(.caption).foregroundStyle(.secondary)
            }
            if let note = summary.note {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.cardCreationPreview)
    }

    // MARK: Progression rules

    private func cleanAttemptEditor(_ creation: CardCreation) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(PracticeProgressionAuthoring.cleanAttemptTitle).font(.subheadline.weight(.semibold))
            TextField(PracticeProgressionAuthoring.cleanAttemptPlaceholder, text: Binding(
                get: { currentCreation.progression?.cleanAttempt ?? "" },
                set: { text in update { $0 = PracticeProgressionAuthoring.setCleanAttempt(text, in: $0) } }
            ), axis: .vertical)
            .lineLimit(1...3)
            .modifier(RoundedFieldOutsideForm(isForm: isForm))
            .accessibilityLabel(PracticeProgressionAuthoring.cleanAttemptTitle)
            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.cleanAttempt)
            Text(PracticeProgressionAuthoring.cleanAttemptHint)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func newCardsEditor(_ creation: CardCreation) -> some View {
        let choice = ItemIntroductionLimitChoice(creation.introductionLimit)
        let count = PracticeProgressionAuthoring.perDayCount(in: creation)
        VStack(alignment: .leading, spacing: 4) {
            Text(PracticeProgressionAuthoring.newCardsTitle).font(.subheadline.weight(.semibold))
            Picker(PracticeProgressionAuthoring.newCardsTitle, selection: Binding(
                get: { choice },
                set: { newChoice in
                    update { $0 = PracticeProgressionAuthoring.setLimit(newChoice, in: $0) }
                    limitNote = nil
                }
            )) {
                ForEach(ItemIntroductionLimitChoice.allCases) { Text($0.title(count: count)).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.newCardsFromOneItem)
            if choice == .perStudyDay {
                let countBinding = Binding(
                    get: { PracticeProgressionAuthoring.perDayCount(in: currentCreation) },
                    set: { value in update { $0 = PracticeProgressionAuthoring.setLimit(.perStudyDay, count: value, in: $0) } }
                )
                Stepper(value: countBinding, in: 1...ItemIntroductionLimit.maximumPerStudyDay) {
                    HStack(spacing: 6) {
                        Text("Cards per study day")
                        TextField("Cards", value: countBinding, format: .number)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 52)
                            .modifier(RoundedFieldOutsideForm(isForm: isForm))
                            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.newCardsPerDay)
                    }
                }
                .accessibilityLabel("New cards per study day")
            }
            if let limitNote, creation.progression != nil, choice == .perStudyDay {
                Label(limitNote, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(ItemTypeStudioAccessibilityID.newCardsNote)
            } else if creation.progression != nil, choice == .onePerStudyDay {
                Label(PracticeProgressionAuthoring.onePerDayProgressionCaution, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(ItemTypeStudioAccessibilityID.newCardsNote)
            }
        }
    }

    @ViewBuilder
    private func filtersMenu(_ setup: CardSetupDraft, creation: CardCreation) -> some View {
        let checkboxes = draft.sourceFields(for: setup).filter { $0.type == .checkbox }
        if !checkboxes.isEmpty {
            Menu("Filters") {
                ForEach(checkboxes) { field in
                    Toggle(field.name, isOn: Binding(
                        get: { creation.checkedFieldIDs?.contains(field.id) == true },
                        set: { selected in
                            update { next in
                                var ids = next.checkedFieldIDs ?? []
                                if selected { ids.append(field.id) } else { ids.removeAll { $0 == field.id } }
                                next.checkedFieldIDs = ids.isEmpty ? nil : ids
                            }
                        }
                    ))
                }
            }
        }
    }

    // MARK: Draft access

    private var currentCreation: CardCreation {
        draft.cardSetups.first { $0.id == cardSetupID }?.cardCreation ?? CardCreation()
    }

    /// Resolves the setup on every write so a delayed control commit follows
    /// its identity or is ignored.
    private func update(_ change: (inout CardCreation) -> Void) {
        var current = draft
        guard let index = current.cardSetups.firstIndex(where: { $0.id == cardSetupID }) else { return }
        var creation = current.cardSetups[index].cardCreation ?? CardCreation()
        change(&creation)
        current.cardSetups[index].cardCreation = creation
        draft = current
    }
}

private struct RoundedFieldOutsideForm: ViewModifier {
    let isForm: Bool
    var sampleItem: Item? = nil

    func body(content: Content) -> some View {
        if isForm { content } else { content.textFieldStyle(.roundedBorder) }
    }
}
