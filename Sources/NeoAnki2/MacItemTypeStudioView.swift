import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiSharedUI
import NeoAnkiTextEditing
import SwiftUI

private struct PendingFieldRemoval {
    let id: UUID
    let name: String
    let affectedSetupNames: [String]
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

    /// The outline rail and the Card setup editor share the proposed width
    /// without overlapping: the editor starts after the outline and divider.
    static func columnWidths(totalWidth: CGFloat) -> (outline: CGFloat, editor: CGFloat) {
        let outline = min(272, max(232, totalWidth * 0.25))
        return (outline, max(0, totalWidth - outline - dividerWidth))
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
            if let impact = pendingSave?.impact { Text(ItemTypeStudioShellRules.saveConfirmationMessage(impact)) }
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
                Text(ItemTypeStudioShellRules.fieldRemovalMessage(affectedSetupNames: removal.affectedSetupNames))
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
                            ItemTypeStudioShellRules.fieldCountValue(draft.wrappedValue.fields.count)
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
                TextField("Field name", text: ItemTypeStudioFieldBindings.name(field.id, in: draft))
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
                Picker("Type", selection: ItemTypeStudioFieldBindings.type(field.id, in: draft)) {
                    ForEach(FieldType.allCases, id: \.self) { type in
                        Text(type.displayName).tag(type)
                    }
                }
                .labelsHidden()
                .accessibilityLabel("\(field.name) field type")
                .accessibilityIdentifier("studioFieldType-\(field.id.uuidString)")
                Toggle("Required", isOn: ItemTypeStudioFieldBindings.isRequired(field.id, in: draft))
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

    private func addField() {
        guard var current = model.studioDraft else { return }
        let fieldID = current.appendNewField()
        model.studioDraft = current
        focusedFieldID = fieldID
    }

    private func canMoveField(
        _ id: UUID,
        _ direction: ItemTypeStudioFieldMoveDirection
    ) -> Bool {
        model.studioDraft?.canMoveField(id, direction) ?? false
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
            affectedSetupNames: current.cardSetupNamesAffected(byRemovingField: field.id)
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
            : ItemTypeStudioShellRules.fieldMappingsClearedNotice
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
        ItemTypeStudioShellRules.requiresDiscardConfirmation(model.studioDraft)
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
            if ItemTypeStudioShellRules.closesAfterSave(active: model.studioDraft, saved: saved) {
                model.discardStudioDraft()
            }
            model.requestOwnerRefresh { await onSaved() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var saveImpactConfirmationLabel: String {
        guard let impact = pendingSave?.impact else { return "Save Changes" }
        return "Save Changes. \(ItemTypeStudioShellRules.saveImpactMessage(impact))"
    }
}
