import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiSharedUI
import NeoAnkiTextEditing
import SwiftUI

/// Prevents a lazy editor control from resurrecting a draft after Save or Cancel,
/// or from overwriting a rebased draft while the old view is tearing down.
enum MacItemTypeStudioDraftBindingPolicy {
    static func isSameMountedDraft(
        _ active: ItemTypeStudioDraft?,
        as mounted: ItemTypeStudioDraft
    ) -> Bool {
        active?.id == mounted.id
            && active?.originalSnapshot == mounted.originalSnapshot
    }
}

enum MacItemTypeStudioPolicy {
    static let saveShortcut = KeyboardShortcut("s", modifiers: .command)
    static let addFieldShortcut = KeyboardShortcut("f", modifiers: [.command, .shift])
    static let dividerWidth: CGFloat = 1
    static let compactWorkspaceWidth: CGFloat = 720

    static func columnWidths(totalWidth: CGFloat) -> (outline: CGFloat, editor: CGFloat) {
        let outline = min(272, max(232, totalWidth * 0.25))
        return (outline, max(0, totalWidth - outline - dividerWidth))
    }
}

/// One document workspace with separate destinations for field definitions and
/// Card setups. Both destinations edit the same atomic draft.
struct MacItemTypeStudioView: View {
    private enum Workspace: Hashable {
        case fields
        case cardSetup(UUID)
    }

    @Bindable var model: ItemTypesFeatureModel
    var onSaved: () async -> Void = {}

    @State private var selectedWorkspace: Workspace?
    @State private var linkedFieldID: UUID?
    @State private var selectedComponents: [UUID: UUID] = [:]
    @State private var validationFocus: ItemTypeStudioValidationTarget?
    @State private var pendingSave: ItemTypeStudioSavePreparation?
    @State private var reviewNotice: String?
    @State private var showDiscardConfirmation = false
    @State private var errorMessage: String?
    @State private var isSaving = false
    @FocusState private var isNameFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let active = model.studioDraft {
                let draft = binding(for: active)
                studioToolbar(draft)
                    .disabled(isSaving)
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

                studioWorkspace(draft)
                    .disabled(isSaving)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DesignSystem.detailBackground)
        .onChange(of: model.studioDraft?.id, initial: true) { _, _ in
            selectedWorkspace = nil
            linkedFieldID = nil
            selectedComponents.removeAll()
            validationFocus = nil
            chooseWorkspaceIfNeeded()
            if model.studioDraft?.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                isNameFocused = true
            }
        }
        .onChange(of: model.studioDraft?.cardSetups.map(\.id)) { _, _ in
            chooseWorkspaceIfNeeded()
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
        .sheet(isPresented: showsReview) {
            if let preparation = pendingSave {
                VStack(spacing: 0) {
                    if let reviewNotice {
                        ErrorBanner(message: reviewNotice)
                    }
                    ItemTypeStudioReviewView(
                        preparation: preparation,
                        isSaving: isSaving,
                        onBack: closeReview,
                        onSave: { Task { await commit(preparation) } },
                        onIndependentCopy: preparation.impact.linkedDeckPaths.count > 1
                            ? { Task { await makeIndependentCopy() } }
                            : nil
                    )
                }
                .interactiveDismissDisabled(isSaving)
            }
        }
    }

    private func binding(for mountedDraft: ItemTypeStudioDraft) -> Binding<ItemTypeStudioDraft> {
        Binding(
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

    private var isLocked: Bool {
        guard let draft = model.studioDraft else { return false }
        return draft.id == CourseLessonItemType.id || model.isReadOnlyItemType(id: draft.id)
    }

    private var showsReview: Binding<Bool> {
        Binding(
            get: { pendingSave != nil },
            set: { if !$0 && !isSaving { closeReview() } }
        )
    }

    private func studioToolbar(_ draft: Binding<ItemTypeStudioDraft>) -> some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            HStack(spacing: DesignSystem.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(draft.wrappedValue.originalSnapshot == nil ? "New Item Type" : "Item Type Studio")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if isLocked {
                        Text(draft.wrappedValue.name)
                            .font(DesignSystem.Typography.uiSection)
                    } else {
                        TextField("Item Type Name", text: draft.name)
                            .font(DesignSystem.Typography.uiSection)
                            .textFieldStyle(.plain)
                            .focused($isNameFocused)
                            .help("Edit the item type name")
                            .accessibilityIdentifier("itemTypeStudioName")
                    }
                }
                .frame(maxWidth: 350, alignment: .leading)

                Spacer(minLength: DesignSystem.Spacing.xs)
                if isSaving {
                    ProgressView().controlSize(.small).accessibilityLabel("Working")
                } else if draft.wrappedValue.isDirty {
                    Text("Unsaved changes")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(-1)
                }
                Button(isLocked ? "Done" : "Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("cancelItemTypeStudio")
                if !isLocked {
                    Button("Review & Save") { Task { await prepareSave() } }
                        .keyboardShortcut(MacItemTypeStudioPolicy.saveShortcut)
                        .buttonStyle(.borderedProminent)
                        .accessibilityHint("Checks changes before saving fields and Card setups together")
                        .accessibilityIdentifier("saveItemTypeStudio")
                }
            }

            if draft.wrappedValue.originalSnapshot == nil {
                Picker("Create in", selection: $model.creationDeckID) {
                    Text("Available Everywhere").tag(UUID?.none)
                    ForEach(model.decks) { deck in
                        Text(deck.name).tag(Optional(deck.id))
                    }
                }
                .fixedSize()
            } else if isLocked {
                Label("Read only", systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, DesignSystem.Spacing.md)
        .padding(.vertical, DesignSystem.Spacing.sm)
    }

    private func studioWorkspace(_ draft: Binding<ItemTypeStudioDraft>) -> some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < MacItemTypeStudioPolicy.compactWorkspaceWidth
            let columns = MacItemTypeStudioPolicy.columnWidths(totalWidth: geometry.size.width)
            let dividerWidth = MacItemTypeStudioPolicy.dividerWidth
            let layout = compact
                ? AnyLayout(VStackLayout(spacing: 0))
                : AnyLayout(HStackLayout(spacing: 0))

            layout {
                Group {
                    if compact {
                        studioCompactNavigator(draft)
                    } else {
                        studioSidebar(draft)
                    }
                }
                .frame(
                    width: compact ? geometry.size.width : columns.outline,
                    height: compact ? nil : geometry.size.height
                )

                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(
                        width: compact ? geometry.size.width : dividerWidth,
                        height: compact ? dividerWidth : geometry.size.height
                    )
                    .accessibilityHidden(true)

                VStack(spacing: 0) {
                    if model.studioSampleItems.count > 1 {
                        HStack {
                            Spacer(minLength: 0)
                            ItemTypeStudioSamplePicker(model: model)
                                .pickerStyle(.menu)
                                .controlSize(.small)
                                .frame(maxWidth: 350)
                        }
                        .padding(.horizontal, DesignSystem.Spacing.md)
                        .padding(.vertical, DesignSystem.Spacing.xs)
                        Divider()
                    }
                    workspace(draft)
                }
                    .frame(width: compact ? geometry.size.width : columns.editor)
                    .frame(height: compact ? nil : geometry.size.height)
                    .frame(maxHeight: .infinity)
            }
            // Keep AppKit's fitting-size pass inside the available window,
            // including while lazy content and text editors mount.
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
    }

    private func studioSidebar(_ draft: Binding<ItemTypeStudioDraft>) -> some View {
        ScrollViewReader { reader in
            List(selection: $selectedWorkspace) {
                HStack(spacing: DesignSystem.Spacing.xs) {
                    Label("Fields", systemImage: "list.bullet.rectangle")
                    Spacer(minLength: 0)
                    if !isLocked { quickAddFieldButton }
                }
                .id(Workspace.fields)
                .tag(Workspace.fields)
                .accessibilityIdentifier("itemTypeStudioFields")

                Section {
                    ForEach(draft.wrappedValue.cardSetups) { setup in
                        setupRow(setup)
                            .id(Workspace.cardSetup(setup.id))
                            .tag(Workspace.cardSetup(setup.id))
                    }
                    if CardSetupCollectionPolicy.showsUndoRemoval(in: draft.wrappedValue) && !isLocked {
                        undoRemovalButton
                    }
                } header: {
                    HStack {
                        Text("Card setups")
                        Spacer(minLength: 0)
                        if !isLocked { addSetupMenu(draft) }
                    }
                }
                .accessibilityIdentifier(ItemTypeStudioAccessibilityID.cardSetupList)
            }
            .listStyle(.sidebar)
            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.cardSetupListScroll)
            .onChange(of: selectedWorkspace) { _, selected in
                if let selected { reader.scrollTo(selected) }
            }
        }
        .background(DesignSystem.sidebarBackground)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("itemTypeStudioOutline")
    }

    private func studioCompactNavigator(_ draft: Binding<ItemTypeStudioDraft>) -> some View {
        HStack(spacing: DesignSystem.Spacing.sm) {
            Picker("Studio workspace", selection: $selectedWorkspace) {
                Label("Fields", systemImage: "list.bullet.rectangle").tag(Optional(Workspace.fields))
                ForEach(draft.wrappedValue.cardSetups) { setup in
                    Text(setupName(setup)).tag(Optional(Workspace.cardSetup(setup.id)))
                }
            }
            .labelsHidden()
            .accessibilityLabel("Studio workspace")

            Spacer(minLength: 0)
            if !isLocked {
                quickAddFieldButton
                addSetupMenu(draft)
                if CardSetupCollectionPolicy.canRemove(from: draft.wrappedValue),
                   case let .cardSetup(id) = selectedWorkspace,
                   let setup = draft.wrappedValue.cardSetups.first(where: { $0.id == id }) {
                    setupActionsMenu(setup)
                }
                if CardSetupCollectionPolicy.showsUndoRemoval(in: draft.wrappedValue) {
                    undoRemovalButton.labelStyle(.iconOnly)
                }
            }
        }
        .padding(.horizontal, DesignSystem.Spacing.md)
        .padding(.vertical, DesignSystem.Spacing.xs)
        .background(DesignSystem.sidebarBackground)
        .accessibilityIdentifier("itemTypeStudioOutline")
    }

    private var quickAddFieldButton: some View {
        Button("Add Text Field", systemImage: "plus") {
            guard var active = model.studioDraft else { return }
            let id = active.appendNewField()
            model.studioDraft = active
            openFields(focusing: id, editingName: true)
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .keyboardShortcut(MacItemTypeStudioPolicy.addFieldShortcut)
        .help("Add a text field")
        .accessibilityIdentifier("addStudioTextField")
    }

    private func addSetupMenu(_ draft: Binding<ItemTypeStudioDraft>) -> some View {
        let fields = draft.wrappedValue.fields
        return Menu("Add Card Setup", systemImage: "plus.rectangle.on.rectangle") {
            if CardSetupStarter.basic.isApplicable(to: fields) {
                Button("Basic") { addSetup(.basic) }
                    .accessibilityIdentifier(ItemTypeStudioAccessibilityID.addBasicCardSetup)
            }
            ForEach(CardSetupCollectionPolicy.alternativeStarters(for: fields), id: \.rawValue) { starter in
                Button(starter.editorDisplayName) { addSetup(starter) }
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .labelStyle(.iconOnly)
        .disabled(!CardSetupStarter.allCases.contains(where: { $0.isApplicable(to: fields) }))
        .help("Add a Card setup")
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.addCardSetupMenu)
    }

    private func setupRow(_ setup: CardSetupDraft) -> some View {
        HStack(spacing: DesignSystem.Spacing.xs) {
            VStack(alignment: .leading, spacing: 2) {
                Label(setupName(setup), systemImage: "rectangle.on.rectangle")
                    .lineLimit(1)
                Text(setup.interaction.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.cardSetup(setup.id))
            Spacer(minLength: 0)
            if selectedWorkspace == .cardSetup(setup.id),
               (model.studioDraft?.cardSetups.count ?? 0) > 1, !isLocked {
                setupActionsMenu(setup)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(setupName(setup))
        .contextMenu {
            if !isLocked { removeSetupButton(setup) }
        }
    }

    private func setupActionsMenu(_ setup: CardSetupDraft) -> some View {
        Menu("Card Setup Actions", systemImage: "ellipsis.circle") {
            removeSetupButton(setup)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .labelStyle(.iconOnly)
        .help("Actions for \(setupName(setup))")
    }

    private func removeSetupButton(_ setup: CardSetupDraft) -> some View {
        Button("Remove Card Setup", systemImage: "trash", role: .destructive) {
            guard var active = model.studioDraft else { return }
            let preferredIndex = active.cardSetups.firstIndex(where: { $0.id == setup.id }) ?? 0
            guard active.removeCardSetup(id: setup.id) else { return }
            model.studioDraft = active
            selectedComponents[setup.id] = nil
            if selectedWorkspace == .cardSetup(setup.id) {
                selectedWorkspace = .cardSetup(active.cardSetups[min(preferredIndex, active.cardSetups.count - 1)].id)
            }
        }
        .disabled((model.studioDraft?.cardSetups.count ?? 0) < 2)
        .accessibilityLabel(CardSetupCollectionPolicy.removeLabel(for: setup))
    }

    private var undoRemovalButton: some View {
        Button("Undo Remove", systemImage: "arrow.uturn.backward") {
            guard var active = model.studioDraft else { return }
            let before = Set(active.cardSetups.map(\.id))
            guard active.undoLastCardSetupRemoval(),
                  let restored = active.cardSetups.first(where: { !before.contains($0.id) }) else { return }
            model.studioDraft = active
            selectedWorkspace = .cardSetup(restored.id)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.undoCardSetupRemoval)
    }

    private func addSetup(_ starter: CardSetupStarter) {
        guard var active = model.studioDraft,
              let id = CardSetupCollectionPolicy.add(starter, to: &active) else { return }
        model.studioDraft = active
        selectedWorkspace = .cardSetup(id)
    }

    private func setupName(_ setup: CardSetupDraft) -> String {
        setup.name.isEmpty ? "Untitled Card setup" : setup.name
    }

    @ViewBuilder
    private func workspace(_ draft: Binding<ItemTypeStudioDraft>) -> some View {
        if case let .cardSetup(id) = selectedWorkspace,
           let setup = draft.wrappedValue.cardSetups.first(where: { $0.id == id }) {
            CardSetupEditorView(
                draft: draft,
                cardSetupID: id,
                validationFocus: $validationFocus,
                validationMessage: $errorMessage,
                presentation: .workspace,
                sampleItem: model.studioSampleItem,
                mediaStore: model.studioSampleMediaStore,
                onOpenField: { openFields(focusing: $0) },
                onEditSample: model.studioSampleItem.map { _ in
                    {
                        let sources = setup.availability?.referencedFieldIDs ?? []
                        let editableTypes: Set<FieldType> = [.text, .richText, .number, .checkbox]
                        let field = draft.wrappedValue.fields.first {
                            sources.contains($0.id) && editableTypes.contains($0.type)
                        }
                        openFields(focusing: field?.id)
                    }
                },
                initialSelectedComponentID: selectedComponents[id],
                onSelectionChange: { selectedComponents[id] = $0 }
            )
            .id(id)
            .disabled(isLocked)
        } else {
            ItemTypeStudioDataView(
                draft: draft,
                validationTarget: validationFocus,
                isLocked: isLocked,
                focusedFieldID: linkedFieldID,
                sampleItem: model.studioSampleItem,
                onChangeSampleItem: model.setStudioSampleItem,
                richTextEditor: RichTextFieldEditor.listCell
            )
        }
    }

    private func openFields(focusing id: UUID? = nil, editingName: Bool = false) {
        linkedFieldID = id
        validationFocus = editingName ? id.map(ItemTypeStudioValidationTarget.field) : nil
        selectedWorkspace = .fields
    }

    private func chooseWorkspaceIfNeeded() {
        guard let setups = model.studioDraft?.cardSetups else {
            selectedWorkspace = nil
            return
        }
        if selectedWorkspace == .fields { return }
        if case let .cardSetup(id) = selectedWorkspace,
           setups.contains(where: { $0.id == id }) { return }
        selectedWorkspace = setups.first.map { .cardSetup($0.id) } ?? .fields
    }

    private func cancel() {
        if !isLocked && ItemTypeStudioShellRules.requiresDiscardConfirmation(model.studioDraft) {
            showDiscardConfirmation = true
        } else {
            model.discardStudioDraft()
        }
    }

    private func closeReview() {
        pendingSave = nil
        reviewNotice = nil
    }

    private func prepareSave() async {
        guard let draft = model.studioDraft, !isSaving, !isLocked else { return }
        if draft.originalSnapshot != nil && !draft.isDirty {
            model.discardStudioDraft()
            return
        }

        isSaving = true
        defer { isSaving = false }
        do {
            let preparation = try await model.prepareSave()
            errorMessage = nil
            reviewNotice = nil
            pendingSave = preparation
        } catch {
            presentPreparationError(error)
        }
    }

    private func presentPreparationError(_ error: Error) {
        if case let ItemTypesFeatureError.invalidDraft(issues) = error {
            focusFirstIssue(issues)
        } else {
            errorMessage = error.localizedDescription
        }
    }

    private func focusFirstIssue(_ issues: [ItemTypeStudioValidationIssue]) {
        guard let first = issues.first else { return }
        errorMessage = first.message
        validationFocus = nil
        switch first.target {
        case .itemTypeName:
            break
        case let .field(id):
            openFields(focusing: id)
        case let .cardSetup(id),
             let .component(cardSetupID: id, componentID: _),
             let .availability(cardSetupID: id),
             let .answerMethod(cardSetupID: id),
             let .layout(cardSetupID: id),
             let .recipe(cardSetupID: id, purpose: _):
            selectedWorkspace = .cardSetup(id)
        }

        // Publish after the destination mounts. Resetting first also lets the
        // editor focus the same failing control on a second review attempt.
        let mountedID = model.studioDraft?.id
        let workspace = selectedWorkspace
        Task { @MainActor in
            await Task.yield()
            guard model.studioDraft?.id == mountedID, selectedWorkspace == workspace else { return }
            validationFocus = first.target
            if first.target == .itemTypeName { isNameFocused = true }
        }
    }

    private func commit(_ preparation: ItemTypeStudioSavePreparation) async {
        guard !isSaving, pendingSave == preparation else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            let saved = try await model.commitSave(preparation)
            closeReview()
            errorMessage = nil
            if ItemTypeStudioShellRules.closesAfterSave(active: model.studioDraft, saved: saved) {
                model.discardStudioDraft()
            }
            model.requestOwnerRefresh { await onSaved() }
        } catch let error as ItemTypeUpdateError {
            if case .staleDefinition = error {
                closeReview()
                errorMessage = error.localizedDescription
            } else {
                await refreshSaveReview(after: error)
            }
        } catch ItemTypesFeatureError.staleSavePreparation {
            await refreshSaveReview(after: ItemTypesFeatureError.staleSavePreparation)
        } catch {
            reviewNotice = error.localizedDescription
        }
    }

    private func refreshSaveReview(after error: Error) async {
        do {
            pendingSave = try await model.prepareSave()
            reviewNotice = error.localizedDescription
        } catch {
            closeReview()
            presentPreparationError(error)
        }
    }

    private func makeIndependentCopy() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await model.makeIndependentCopyForCurrentDeck()
            closeReview()
            errorMessage = nil
            model.requestOwnerRefresh { await onSaved() }
        } catch {
            reviewNotice = error.localizedDescription
        }
    }
}
