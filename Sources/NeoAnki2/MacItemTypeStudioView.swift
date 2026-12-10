import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiSharedUI
import SwiftUI

private struct PendingFieldRemoval {
    let id: UUID
    let name: String
    let affectedSetupNames: [String]
}

/// Builds confirmation content through the same mutation that will be applied
/// after confirmation. This includes references held in reversible editing
/// state, such as an Audio Submission setup's stashed expected answers.
enum MacItemTypeStudioFieldRemovalPolicy {
    static func affectedSetupNames(
        removing fieldID: UUID,
        from draft: ItemTypeStudioDraft
    ) -> [String] {
        var preview = draft
        let changes = preview.removeField(id: fieldID)
        return draft.cardSetups.compactMap { setup in
            changes.affectedCardSetupIDs.contains(setup.id) ? setup.name : nil
        }
    }
}

/// Prevents a lazy editor control from resurrecting a draft after Save/Cancel,
/// or from overwriting a rebased/new draft that happens to occupy the same
/// presentation slot while the old SwiftUI subtree is tearing down.
enum MacItemTypeStudioDraftBindingPolicy {
    static func isSameMountedDraft(
        _ active: ItemTypeStudioDraft?,
        as mounted: ItemTypeStudioDraft
    ) -> Bool {
        active?.id == mounted.id
            && active?.originalSnapshot == mounted.originalSnapshot
    }
}

/// Document-level decisions of the macOS Studio shell, kept outside the view
/// so they can be exercised headlessly.
enum MacItemTypeStudioPolicy {
    static let saveShortcut = KeyboardShortcut("s", modifiers: .command)
    static let addFieldShortcut = KeyboardShortcut("f", modifiers: [.command, .shift])
    static let dividerWidth: CGFloat = 1

    /// A pristine creation draft is still unsaved work: dismissing it loses
    /// the new stable identity, fields, and prefilled Card setup together.
    static func requiresDiscardConfirmation(_ draft: ItemTypeStudioDraft?) -> Bool {
        guard let draft else { return false }
        return draft.originalSnapshot == nil || draft.isDirty
    }

    /// The outline rail and the Card setup editor share the proposed width
    /// without overlapping: the editor starts after the outline and divider.
    static func columnWidths(totalWidth: CGFloat) -> (outline: CGFloat, editor: CGFloat) {
        let outline = min(272, max(232, totalWidth * 0.25))
        return (outline, max(0, totalWidth - outline - dividerWidth))
    }

    /// Appends an optional text field and returns its identity for focus.
    @discardableResult
    static func addField(to draft: inout ItemTypeStudioDraft) -> UUID {
        let field = ItemTypeFieldDraft(
            name: "Field \(draft.fields.count + 1)",
            type: .text,
            isRequired: false
        )
        draft.fields.append(field)
        return field.id
    }

    static func fieldCountValue(_ count: Int) -> String {
        count == 1 ? "1 field" : "\(count) fields"
    }

    static func canMoveField(
        _ id: UUID,
        _ direction: ItemTypeStudioFieldMoveDirection,
        in fields: [ItemTypeFieldDraft]
    ) -> Bool {
        guard let index = fields.firstIndex(where: { $0.id == id }) else { return false }
        switch direction {
        case .up: return index > fields.startIndex
        case .down: return index < fields.index(before: fields.endIndex)
        }
    }

    /// commitSave rebases edits made while persistence was awaiting the
    /// repository. Close only the clean saved draft; retain any newer or
    /// different draft so a reentrant edit is never erased.
    static func closesAfterSave(active: ItemTypeStudioDraft?, saved: ItemType) -> Bool {
        guard let active else { return false }
        return active.id == saved.id
            && active.originalSnapshot == saved
            && active.isDirty == false
    }
}

/// macOS shell for the shared Item Type Studio authoring state and Card setup
/// editor. The shell owns document-level actions and confirmations only.
struct MacItemTypeStudioView: View {
    @Bindable var model: ItemTypesFeatureModel
    var onSaved: () async -> Void = {}

    @State private var selectedCardSetupID: UUID?
    @State private var validationFocus: ItemTypeStudioValidationTarget?
    @State private var pendingSave: ItemTypeStudioSavePreparation?
    @State private var pendingFieldRemoval: PendingFieldRemoval?
    @State private var showDiscardConfirmation = false
    @State private var errorMessage: String?
    @State private var repairMessage: String?
    @State private var isSaving = false
    @FocusState private var isNameFocused: Bool
    @FocusState private var focusedFieldID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            studioToolbar
            Divider()

            if let errorMessage {
                ErrorBanner(message: errorMessage)
                    .accessibilityIdentifier(ItemTypeStudioAccessibilityID.validationSummary)
            }
            if let warning = model.refreshWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, DesignSystem.Spacing.md)
                    .padding(.vertical, DesignSystem.Spacing.xs)
                    .accessibilityIdentifier("itemTypeStudioRefreshWarning")
            }
            if let repairMessage {
                HStack(spacing: DesignSystem.Spacing.xs) {
                    Image(systemName: "wrench.and.screwdriver")
                    Text(repairMessage)
                    Spacer()
                }
                .font(.callout)
                .foregroundStyle(.orange)
                .padding(.horizontal, DesignSystem.Spacing.md)
                .padding(.vertical, DesignSystem.Spacing.xs)
                .accessibilityIdentifier("itemTypeStudioRepairRequired")
            }

            if model.studioDraft != nil {
                GeometryReader { geometry in
                    let dividerWidth = MacItemTypeStudioPolicy.dividerWidth
                    let columns = MacItemTypeStudioPolicy.columnWidths(totalWidth: geometry.size.width)
                    let outlineWidth = columns.outline
                    let editorWidth = columns.editor

                    HStack(spacing: 0) {
                        studioOutline
                            .frame(width: outlineWidth, height: geometry.size.height)
                        Divider()
                            .frame(width: dividerWidth, height: geometry.size.height)
                        editor
                            .frame(width: editorWidth, height: geometry.size.height)
                    }
                    // AppKit's split view performs another fitting-size pass after
                    // the editor's lazy content mounts. That intrinsic width can
                    // otherwise escape the proposed viewport and grow the entire
                    // window. Finite SwiftUI column proposals keep the static
                    // Studio layout responsive as its content settles.
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DesignSystem.detailBackground)
        .onAppear { selectFirstCardSetupIfNeeded() }
        .onChange(of: model.studioDraft?.cardSetups.map(\.id)) { _, _ in
            selectFirstCardSetupIfNeeded()
        }
        .confirmationDialog(
            "Discard Item Type Studio changes?",
            isPresented: $showDiscardConfirmation,
            titleVisibility: .visible
        ) {
            Button("Discard Changes", role: .destructive) { model.discardStudioDraft() }
                .accessibilityIdentifier("confirmDiscardItemTypeStudio")
            Button("Keep Editing", role: .cancel) {}
                .accessibilityIdentifier("cancelDiscardItemTypeStudio")
        } message: {
            Text("Unsaved field and Card setup changes will be lost together.")
        }
        .confirmationDialog(
            "Save Item Type changes?",
            isPresented: Binding(
                get: { pendingSave != nil },
                set: { if !$0 { pendingSave = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Save Changes") {
                guard let preparation = pendingSave else { return }
                pendingSave = nil
                Task { await commit(preparation) }
            }
            .accessibilityLabel(saveImpactConfirmationLabel)
            .accessibilityIdentifier("confirmItemTypeStudioSaveImpact")
            if (pendingSave?.impact.linkedDeckPaths.count ?? 0) > 1 {
                Button("Make an Independent Copy") {
                    pendingSave = nil
                    Task { do { try await model.makeIndependentCopyForCurrentDeck() } catch { errorMessage = error.localizedDescription } }
                }
            }
            Button("Review Changes", role: .cancel) { pendingSave = nil }
                .accessibilityIdentifier("cancelItemTypeStudioSaveImpact")
        } message: {
            if let impact = pendingSave?.impact { Text((impact.linkedDeckPaths.isEmpty ? "" : "Changes affect: " + impact.linkedDeckPaths.joined(separator: ", ") + ".\n") + saveImpactMessage(impact)) }
        }
        .confirmationDialog(
            "Remove \(pendingFieldRemoval?.name ?? "field")?",
            isPresented: Binding(
                get: { pendingFieldRemoval != nil },
                set: { if !$0 { pendingFieldRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove Field", role: .destructive) { confirmFieldRemoval() }
                .accessibilityIdentifier("confirmRemoveStudioField")
            Button("Cancel", role: .cancel) { pendingFieldRemoval = nil }
                .accessibilityIdentifier("cancelRemoveStudioField")
        } message: {
            if let removal = pendingFieldRemoval {
                if removal.affectedSetupNames.isEmpty {
                    Text("The field is not currently used by a Card setup.")
                } else {
                    Text("Mappings will be cleared in \(removal.affectedSetupNames.joined(separator: ", ")). Repair those Card setups before saving.")
                }
            }
        }
    }

    private var draft: Binding<ItemTypeStudioDraft> {
        let mountedDraft = model.studioDraft ?? ItemTypeStudioDraft.new()
        return Binding(
            get: {
                guard MacItemTypeStudioDraftBindingPolicy.isSameMountedDraft(
                    model.studioDraft,
                    as: mountedDraft
                ) else { return mountedDraft }
                return model.studioDraft ?? mountedDraft
            },
            set: { updatedDraft in
                guard MacItemTypeStudioDraftBindingPolicy.isSameMountedDraft(
                    model.studioDraft,
                    as: mountedDraft
                ) else { return }
                model.studioDraft = updatedDraft
            }
        )
    }

    private var studioToolbar: some View {
        HStack(spacing: DesignSystem.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.studioDraft?.originalSnapshot == nil ? "New Item Type" : "Item Type Studio")
                    .font(DesignSystem.Typography.uiSection)
                Text("Edit fields and Card setups, then save them as one change.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isSaving { ProgressView().controlSize(.small).accessibilityLabel("Saving") }
            Button("Cancel") { cancel() }
                .keyboardShortcut(.cancelAction)
                .disabled(isSaving)
                .accessibilityIdentifier("cancelItemTypeStudio")
            Button("Save") { Task { await prepareSave() } }
                .keyboardShortcut(MacItemTypeStudioPolicy.saveShortcut)
                .buttonStyle(.borderedProminent)
                .disabled(isSaving)
                .accessibilityHint("Validates and saves all fields and Card setups together")
                .accessibilityIdentifier("saveItemTypeStudio")
        }
        .padding(.horizontal, DesignSystem.Spacing.md)
        .padding(.vertical, DesignSystem.Spacing.sm)
    }

    private var studioOutline: some View {
        VStack(spacing: 0) {
            List(selection: $selectedCardSetupID) {
                Section {
                    VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                        if model.studioDraft?.originalSnapshot == nil {
                            Picker("Create in", selection: $model.creationDeckID) {
                                Text("Available Everywhere").tag(UUID?.none)
                                ForEach(model.decks) { deck in Text(deck.name).tag(Optional(deck.id)) }
                            }
                        }
                        Text("Item Type Name").font(.caption).foregroundStyle(.secondary)
                        TextField("Item Type Name", text: draft.name)
                            .textFieldStyle(.roundedBorder)
                            .focused($isNameFocused)
                            .accessibilityIdentifier("itemTypeStudioName")
                    }
                    .padding(.vertical, DesignSystem.Spacing.rowTight)
                }

                CardSetupCollectionView(draft: draft, selection: $selectedCardSetupID)

                Section("Fields") {
                    Button("Add Field", systemImage: "plus") { addField() }
                        .buttonStyle(.borderless)
                        .frame(
                            maxWidth: .infinity,
                            minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget,
                            alignment: .leading
                        )
                        .contentShape(Rectangle())
                        .keyboardShortcut(MacItemTypeStudioPolicy.addFieldShortcut)
                        .accessibilityIdentifier("addStudioField")
                        .accessibilityValue(
                            MacItemTypeStudioPolicy.fieldCountValue(draft.wrappedValue.fields.count)
                        )

                    ForEach(draft.wrappedValue.fields) { field in
                        fieldEditor(field)
                            .listRowInsets(EdgeInsets(
                                top: DesignSystem.Spacing.rowTight,
                                leading: 0,
                                bottom: DesignSystem.Spacing.rowTight,
                                trailing: 0
                            ))
                    }
                }
                Section("Lists") { ItemListsEditor(lists: draft.lists, richTextEditor: RichTextFieldEditor.listCell) }
            }
            .listStyle(.sidebar)
            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.cardSetupListScroll)
        }
        .background(DesignSystem.sidebarBackground)
        .accessibilityIdentifier("itemTypeStudioOutline")
    }

    private func fieldEditor(_ field: ItemTypeFieldDraft) -> some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            HStack(spacing: DesignSystem.Spacing.xs) {
                TextField("Field name", text: fieldNameBinding(field.id))
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedFieldID, equals: field.id)
                    .accessibilityIdentifier("studioFieldName-\(field.id.uuidString)")
                Button("Remove", systemImage: "trash", role: .destructive) {
                    prepareFieldRemoval(field)
                }
                .labelStyle(.iconOnly)
                .accessibilityLabel("Remove \(field.name)")
                .accessibilityIdentifier("removeStudioField-\(field.id.uuidString)")
                .frame(
                    minWidth: CardSetupEditorLayoutMetrics.minimumTouchTarget,
                    minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget
                )
            }
            HStack {
                Picker("Type", selection: fieldTypeBinding(field.id)) {
                    ForEach(FieldType.allCases, id: \.self) { type in
                        Text(type.studioDisplayName).tag(type)
                    }
                }
                .labelsHidden()
                .accessibilityLabel("\(field.name) field type")
                .accessibilityIdentifier("studioFieldType-\(field.id.uuidString)")
                Toggle("Required", isOn: fieldRequiredBinding(field.id))
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("studioFieldRequired-\(field.id.uuidString)")
                Spacer()
            }
            HStack(spacing: 0) {
                Spacer()
                Button("Move Up", systemImage: "arrow.up") {
                    moveField(field.id, .up)
                }
                .labelStyle(.iconOnly)
                .disabled(!canMoveField(field.id, .up))
                .help("Move \(field.name) up")
                .accessibilityLabel("Move \(field.name) up")
                .accessibilityIdentifier("moveStudioFieldUp-\(field.id.uuidString)")
                .frame(
                    minWidth: CardSetupEditorLayoutMetrics.minimumTouchTarget,
                    minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget
                )
                Button("Move Down", systemImage: "arrow.down") {
                    moveField(field.id, .down)
                }
                .labelStyle(.iconOnly)
                .disabled(!canMoveField(field.id, .down))
                .help("Move \(field.name) down")
                .accessibilityLabel("Move \(field.name) down")
                .accessibilityIdentifier("moveStudioFieldDown-\(field.id.uuidString)")
                .frame(
                    minWidth: CardSetupEditorLayoutMetrics.minimumTouchTarget,
                    minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget
                )
            }
        }
        .padding(DesignSystem.Spacing.sm)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studioFieldRow-\(field.id.uuidString)")
    }

    @ViewBuilder
    private var editor: some View {
        if let selectedCardSetupID,
           draft.wrappedValue.cardSetups.contains(where: { $0.id == selectedCardSetupID }) {
            CardSetupEditorView(
                draft: draft,
                cardSetupID: selectedCardSetupID,
                validationFocus: $validationFocus,
                validationMessage: $errorMessage,
                presentation: .workspace
            )
        } else {
            ContentUnavailableView {
                Label("Select a Card setup", systemImage: "rectangle.on.rectangle")
            } description: {
                Text("Choose a Card setup to fill its static wireframe.")
            }
        }
    }

    private func fieldNameBinding(_ id: UUID) -> Binding<String> {
        Binding(
            get: { model.studioDraft?.fields.first(where: { $0.id == id })?.name ?? "" },
            set: { value in
                guard var current = model.studioDraft,
                      let index = current.fields.firstIndex(where: { $0.id == id }) else { return }
                current.fields[index].name = value
                model.studioDraft = current
            }
        )
    }

    private func fieldTypeBinding(_ id: UUID) -> Binding<FieldType> {
        Binding(
            get: { model.studioDraft?.fields.first(where: { $0.id == id })?.type ?? .text },
            set: { value in
                guard var current = model.studioDraft else { return }
                _ = ItemTypeStudioDraftReducer.changeFieldType(
                    fieldID: id,
                    to: value,
                    in: &current
                )
                model.studioDraft = current
            }
        )
    }

    private func fieldRequiredBinding(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { model.studioDraft?.fields.first(where: { $0.id == id })?.isRequired ?? false },
            set: { value in
                guard var current = model.studioDraft,
                      let index = current.fields.firstIndex(where: { $0.id == id }) else { return }
                current.fields[index].isRequired = value
                model.studioDraft = current
            }
        )
    }

    private func addField() {
        guard var current = model.studioDraft else { return }
        let fieldID = MacItemTypeStudioPolicy.addField(to: &current)
        model.studioDraft = current
        focusedFieldID = fieldID
    }

    private func canMoveField(
        _ id: UUID,
        _ direction: ItemTypeStudioFieldMoveDirection
    ) -> Bool {
        guard let fields = model.studioDraft?.fields else { return false }
        return MacItemTypeStudioPolicy.canMoveField(id, direction, in: fields)
    }

    private func moveField(
        _ id: UUID,
        _ direction: ItemTypeStudioFieldMoveDirection
    ) {
        guard var current = model.studioDraft,
              current.moveField(id: id, direction) else { return }
        model.studioDraft = current
    }

    private func prepareFieldRemoval(_ field: ItemTypeFieldDraft) {
        guard let current = model.studioDraft else { return }
        pendingFieldRemoval = PendingFieldRemoval(
            id: field.id,
            name: field.name,
            affectedSetupNames: MacItemTypeStudioFieldRemovalPolicy.affectedSetupNames(
                removing: field.id,
                from: current
            )
        )
    }

    private func confirmFieldRemoval() {
        guard let removal = pendingFieldRemoval, var current = model.studioDraft else { return }
        let change = current.removeField(id: removal.id)
        model.studioDraft = current
        pendingFieldRemoval = nil
        if let affectedID = change.affectedCardSetupIDs.first {
            selectedCardSetupID = affectedID
            // Keep the canvas available for direct repair. Opening the compact
            // Inspector here would make it modal before validation and prevent
            // the Studio-level Command-S shortcut from reaching Save.
            validationFocus = nil
        }
        repairMessage = removal.affectedSetupNames.isEmpty
            ? nil
            : "Field mappings were cleared. Repair the affected Card setups before saving."
    }

    private func selectFirstCardSetupIfNeeded() {
        guard let setups = model.studioDraft?.cardSetups else {
            selectedCardSetupID = nil
            return
        }
        if let selectedCardSetupID, setups.contains(where: { $0.id == selectedCardSetupID }) {
            return
        }
        selectedCardSetupID = setups.first?.id
    }

    private func cancel() {
        if hasUnsavedStudioChanges {
            showDiscardConfirmation = true
        } else {
            model.discardStudioDraft()
        }
    }

    private var hasUnsavedStudioChanges: Bool {
        MacItemTypeStudioPolicy.requiresDiscardConfirmation(model.studioDraft)
    }

    private func prepareSave() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            let preparation = try await model.prepareSave()
            errorMessage = nil
            repairMessage = nil
            if preparation.impact.requiresConfirmation {
                pendingSave = preparation
            } else {
                await commit(preparation)
            }
        } catch ItemTypesFeatureError.invalidDraft(let issues) {
            focusFirstIssue(issues)
        } catch ItemTypesFeatureError.finalCardSetupRequired {
            errorMessage = ItemTypesFeatureError.finalCardSetupRequired.localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func focusFirstIssue(_ issues: [ItemTypeStudioValidationIssue]) {
        guard let first = issues.first else { return }
        errorMessage = first.message
        switch first.target {
        case .itemTypeName:
            validationFocus = first.target
            isNameFocused = true
        case let .field(id):
            validationFocus = first.target
            focusedFieldID = id
        case let .cardSetup(id),
             let .component(cardSetupID: id, componentID: _),
             let .availability(cardSetupID: id),
             let .answerMethod(cardSetupID: id),
             let .layout(cardSetupID: id),
             let .recipe(cardSetupID: id, purpose: _):
            // The target can belong to a different Card setup. Clear it first,
            // mount that editor, then publish the focus request so its
            // on-change handler observes a real nil-to-target transition.
            validationFocus = nil
            selectedCardSetupID = id
            Task { @MainActor in
                await Task.yield()
                guard selectedCardSetupID == id else { return }
                validationFocus = first.target
            }
        }
    }

    private func commit(_ preparation: ItemTypeStudioSavePreparation) async {
        isSaving = true
        defer { isSaving = false }
        do {
            let saved = try await model.commitSave(preparation)
            errorMessage = nil
            if MacItemTypeStudioPolicy.closesAfterSave(active: model.studioDraft, saved: saved) {
                model.discardStudioDraft()
            }
            model.requestOwnerRefresh { await onSaved() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveImpactMessage(_ impact: ItemTypeStudioSaveImpact) -> String {
        var messages: [String] = []
        if let preview = impact.cardCreationPreview {
            messages.append(CardCreationSummary.message(for: preview))
        }
        if !impact.removedFields.isEmpty {
            messages.append("Remove \(impact.removedFields.map(\.name).joined(separator: ", ")).")
        }
        if !impact.changedFields.isEmpty {
            messages.append("Change \(impact.changedFields.count) field definition\(impact.changedFields.count == 1 ? "" : "s").")
        }
        if impact.schemaChange.affectedItemCount > 0 {
            messages.append("Affect \(impact.schemaChange.affectedItemCount) populated item\(impact.schemaChange.affectedItemCount == 1 ? "" : "s").")
        }
        if !impact.removedCardSetups.isEmpty {
            messages.append("Remove Card setups \(impact.removedCardSetups.map(\.name).joined(separator: ", ")).")
        }
        if impact.cardCreationPreview == nil, impact.generatedCardRetirementCount > 0 {
            let count = impact.generatedCardRetirementCount
            messages.append("Retire \(count) generated card\(count == 1 ? "" : "s").")
        }
        if impact.persistentSpokenResponseCount > 0 {
            let count = impact.persistentSpokenResponseCount
            messages.append("Permanently delete \(count) saved spoken response\(count == 1 ? "" : "s").")
        }
        return messages.isEmpty
            ? "Save the complete item type and its Card setups together?"
            : messages.joined(separator: " ")
    }

    private var saveImpactConfirmationLabel: String {
        guard let impact = pendingSave?.impact else { return "Save Changes" }
        return "Save Changes. \(saveImpactMessage(impact))"
    }
}
