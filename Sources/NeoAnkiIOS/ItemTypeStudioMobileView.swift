#if os(iOS)
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiSharedUI
import NeoAnkiTextEditing
import SwiftUI

struct ItemTypeStudioCatalogMobileView: View {
    @Bindable var model: ItemTypesFeatureModel
    let reloadLibrary: () async throws -> Void

    @State private var presentsStudio = false
    @State private var errorMessage: String?

    init(
        model: ItemTypesFeatureModel,
        reloadLibrary: @escaping () async throws -> Void
    ) {
        self.model = model
        self.reloadLibrary = reloadLibrary
    }

    var body: some View {
        Group {
            switch model.loadState {
            case .loading:
                ProgressView("Loading item types…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(error):
                ContentUnavailableView {
                    Label("Item Types Unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error.message)
                } actions: {
                    Button("Try Again") { Task { await model.load() } }
                        .neoAnkiTouchTarget()
                }
            case .ready:
                catalog
            }
        }
        .navigationTitle("Item Types")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("New Item Type", systemImage: "plus") {
                    // A deck-provided selection belongs to the catalog, not to
                    // the new draft. Clear it before authoring so read-only
                    // actions can never target or replace the new identity.
                    ItemTypeStarterMenuItems { starter in
                        model.selectItemType(id: nil)
                        model.beginCreatingItemType(starter: starter)
                        presentsStudio = true
                    }
                }
                .neoAnkiTouchTarget()
                .accessibilityIdentifier("item-types.new")
            }
        }
        .navigationDestination(isPresented: $presentsStudio) {
            ItemTypeStudioMobileView(model: model, reloadLibrary: reloadLibrary)
        }
        .onChange(of: presentsStudio) { _, presented in
            if !presented {
                model.discardStudioDraft()
            }
        }
        .task {
            if case .loading = model.loadState {
                await model.load()
            }
        }
        .alert("Could Not Update Item Types", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "Please try again.")
        }
    }

    private var catalog: some View {
        List {
            if let warning = model.refreshWarning {
                Section {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("item-type-studio.refresh-warning")
                }
            }
            ForEach(model.catalogItemTypes) { itemType in
                itemTypeButton(itemType)
                    .contextMenu {
                        ItemTypeCatalogPlacementActions(model: model, itemTypeID: itemType.id) {
                            errorMessage = UserFacingErrorMessages.message(from: $0)
                        }
                    }
            }

            if !model.corruptedDefinitions.isEmpty {
                Section("Needs Repair") {
                    ForEach(model.corruptedDefinitions) { corruption in
                        VStack(alignment: .leading, spacing: 8) {
                            Label(corruption.name, systemImage: "wrench.and.screwdriver")
                                .font(.headline)
                            Text("NeoAnki could not read this stored definition. Repair restores a safe editable version while preserving its identity when possible.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Repair Definition") {
                                Task { await repair(corruption) }
                            }
                            .buttonStyle(.bordered)
                            .neoAnkiTouchTarget()
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            if !model.hasCatalogTypes && model.corruptedDefinitions.isEmpty {
                ContentUnavailableView(
                    "No Item Types",
                    systemImage: "rectangle.stack.badge.plus",
                    description: Text("Create an item type to define fields and Card setups together.")
                )
            }
        }
        .refreshable { await model.load() }
    }

    private func itemTypeButton(_ itemType: ItemType) -> some View {
        let readOnly = itemType.id == CourseLessonItemType.id || model.isReadOnlyItemType(id: itemType.id)
        return Button {
            model.selectItemType(id: itemType.id)
            guard model.beginEditingSelectedItemType() else { return }
            presentsStudio = true
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(itemType.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(itemType.fields.count) \(itemType.fields.count == 1 ? "field" : "fields") · \(itemType.templates.count) \(itemType.templates.count == 1 ? "Card setup" : "Card setups")")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if readOnly {
                        Label("Read-only", systemImage: "lock")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .neoAnkiTouchTarget()
        .accessibilityLabel(readOnly ? "\(itemType.name), read-only" : itemType.name)
        .accessibilityHint("Opens fields and Card setups")
        .accessibilityIdentifier("item-types.row.\(itemType.id.uuidString)")
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func repair(_ corruption: QuarantinedItemTypeDefinition) async {
        do {
            _ = try await model.repairDefinition(corruption)
            model.requestOwnerRefresh { try await reloadLibrary() }
        } catch {
            errorMessage = MobileAppModel.message(for: error)
        }
    }
}

private enum MobileStudioDestination: Hashable {
    case fields
    case setup(UUID)
}

/// Give repeated programmatic opens a fresh identity, including after an interactive Back.
private struct MobileStudioRoute: Identifiable, Hashable {
    let id = UUID()
    let destination: MobileStudioDestination
}

private struct MobileStudioFieldLink: Identifiable, Hashable {
    let id = UUID()
    let fieldID: UUID?
}

private struct MobileStudioReview: Identifiable {
    let id = UUID()
    var preparation: ItemTypeStudioSavePreparation
    var notice: String?
}

struct ItemTypeStudioMobileView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.neoAnkiAccessibilityReduceMotionOverride) private var reduceMotionOverride
    @Bindable var model: ItemTypesFeatureModel
    let reloadLibrary: () async throws -> Void

    @FocusState private var isNameFocused: Bool
    @State private var validationFocus: ItemTypeStudioValidationTarget?
    @State private var focusedFieldID: UUID?
    @State private var route: MobileStudioRoute?
    @State private var linkedField: MobileStudioFieldLink?
    @State private var workspace: MobileStudioDestination?
    @State private var lastSetupID: UUID?
    @State private var selectedComponentBySetup: [UUID: UUID] = [:]
    @State private var showsSidebar = false
    @State private var pendingSave: MobileStudioReview?
    @State private var unlockImpact: ItemTypeEditingImpact?
    @State private var pendingUnlockItemTypeID: UUID?
    @State private var confirmsDuplicate = false
    @State private var confirmsDiscard = false
    @State private var confirmsDelete = false
    @State private var isWorking = false
    @State private var errorTitle = "Could Not Save Item Type"
    @State private var errorMessage: String?
    @State private var pendingValidationRecovery: ItemTypeStudioValidationTarget?

    init(
        model: ItemTypesFeatureModel,
        reloadLibrary: @escaping () async throws -> Void
    ) {
        self.model = model
        self.reloadLibrary = reloadLibrary
    }

    var body: some View {
        studioNavigation
        .safeAreaInset(edge: .top) {
            if let warning = model.refreshWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .padding()
                    .accessibilityIdentifier("item-type-studio.refresh-warning")
            }
        }
        .sheet(item: $pendingSave) { review in
            ItemTypeStudioReviewView(
                preparation: review.preparation,
                isSaving: isWorking,
                onBack: { pendingSave = nil },
                onSave: { Task { await commit(review.preparation) } },
                onIndependentCopy: review.preparation.impact.linkedDeckPaths.count > 1
                    ? { Task { await saveIndependentCopy() } }
                    : nil
            )
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let notice = review.notice {
                    Label(notice, systemImage: "exclamationmark.triangle")
                        .multilineTextAlignment(.leading)
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(.bar)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            .interactiveDismissDisabled(isWorking)
        }
        .confirmationDialog(
            "Unlock this item type?",
            isPresented: Binding(
                get: { unlockImpact != nil },
                set: {
                    if !$0 {
                        unlockImpact = nil
                        pendingUnlockItemTypeID = nil
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("Unlock for Editing") { Task { await unlock() } }
            Button("Cancel", role: .cancel) {
                unlockImpact = nil
                pendingUnlockItemTypeID = nil
            }
        } message: {
            if let unlockImpact { Text(ItemTypeStudioShellRules.unlockImpactMessage(unlockImpact)) }
        }
        .confirmationDialog(
            "Duplicate this item type?",
            isPresented: $confirmsDuplicate,
            titleVisibility: .visible
        ) {
            Button("Duplicate") { Task { await duplicate() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Creates an editable copy with independent Card setups.")
        }
        .confirmationDialog("Discard unsaved changes?", isPresented: $confirmsDiscard) {
            Button("Discard", role: .destructive) { closeStudio() }
            Button("Keep Editing", role: .cancel) {}
        }
        .confirmationDialog("Delete this item type?", isPresented: $confirmsDelete) {
            Button("Delete Item Type", role: .destructive) { Task { await deleteItemType() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone. Item types with existing items cannot be deleted.")
        }
        .alert(errorTitle, isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "Please try again.")
        }
        .onChange(of: model.studioDraft?.id) { _, _ in
            workspace = nil
            lastSetupID = nil
            selectedComponentBySetup = [:]
        }
        .onChange(of: errorMessage) { _, message in
            guard message == nil, let target = pendingValidationRecovery else { return }
            pendingValidationRecovery = nil
            recoverFocus(target)
        }
    }

    private var studioNavigation: some View {
        Group {
            if let draftBinding {
                GeometryReader { geometry in
                    let sideBySide = sizeClass == .regular
                        && geometry.size.width >= 720
                        && !typeSize.isAccessibilitySize
                    Group {
                        if sideBySide {
                            HStack(spacing: 0) {
                                navigator(draftBinding, inSidebar: true)
                                    .frame(width: min(292, max(224, geometry.size.width * 0.29)))
                                Divider()
                                sidebarWorkspace(draftBinding)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        } else {
                            navigator(draftBinding, inSidebar: false)
                        }
                    }
                    .onChange(of: sideBySide, initial: true) { _, isWide in
                        showsSidebar = isWide
                        if isWide {
                            route = nil
                            linkedField = nil
                        }
                    }
                }
            } else {
                ContentUnavailableView(
                    "Item Type Unavailable",
                    systemImage: "exclamationmark.triangle",
                    description: Text("Return to Item Types and choose the definition again.")
                )
            }
        }
        .navigationTitle(studioTitle)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar { studioToolbar }
        .interactiveDismissDisabled(hasUnsavedStudioChanges || isWorking)
        .navigationDestination(item: $route) { route in
            if let draftBinding {
                workspaceContent(route.destination, draft: draftBinding)
                    .navigationTitle(title(for: route.destination, draft: draftBinding.wrappedValue))
                    .navigationBarTitleDisplayMode(.inline)
                    .navigationBarBackButtonHidden(false)
                    .navigationDestination(item: $linkedField) { link in
                        withSamplePicker {
                            fieldsWorkspace(draftBinding, focus: link.fieldID)
                        }
                            .navigationTitle("Fields")
                            .navigationBarTitleDisplayMode(.inline)
                            .navigationBarBackButtonHidden(false)
                    }
            }
        }
    }

    private func navigator(
        _ draft: Binding<ItemTypeStudioDraft>,
        inSidebar: Bool
    ) -> some View {
        ScrollViewReader { proxy in
            Group {
                if inSidebar {
                    navigationList(draft, inSidebar: true)
                        .listStyle(.sidebar)
                } else {
                    navigationList(draft, inSidebar: false)
                        .listStyle(.insetGrouped)
                }
            }
            .accessibilityIdentifier("item-type-studio.scroll")
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: validationFocus) { _, target in
                guard target == .itemTypeName else { return }
                if reduceMotionOverride ?? systemReduceMotion {
                    proxy.scrollTo(ItemTypeStudioValidationTarget.itemTypeName, anchor: .center)
                } else {
                    withAnimation {
                        proxy.scrollTo(ItemTypeStudioValidationTarget.itemTypeName, anchor: .center)
                    }
                }
                isNameFocused = true
            }
        }
    }

    private func navigationList(
        _ draft: Binding<ItemTypeStudioDraft>,
        inSidebar: Bool
    ) -> some View {
        List {
            if isDraftReadOnly {
                readOnlySection
            }
            identitySection
                .disabled(isDraftReadOnly || isWorking)

            Section {
                let definition = draft.wrappedValue
                let fieldCount = definition.fields.count + definition.lists.count
                navigatorRow(
                    title: "Fields",
                    detail: ItemTypeStudioShellRules.fieldCountValue(fieldCount),
                    icon: "list.bullet.rectangle",
                    destination: .fields,
                    draft: definition,
                    inSidebar: inSidebar
                )
                .accessibilityIdentifier("item-type-studio.fields")
            }

            Section("Card setups") {
                if isBuiltInLesson {
                    Text("Lessons are read in Courses and do not generate study cards.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ForEach(draft.wrappedValue.cardSetups) { setup in
                    setupRow(setup, draft: draft, inSidebar: inSidebar)
                }
                if !isDraftReadOnly {
                    setupActions(draft)
                }
            }
            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.cardSetupList)

            if !isDraftReadOnly, draft.wrappedValue.originalSnapshot != nil {
                Section {
                    Button("Delete Item Type", role: .destructive) {
                        Task { await prepareDelete() }
                    }
                    .neoAnkiTouchTarget()
                    .disabled(isWorking)
                    .accessibilityIdentifier("item-type-studio.delete")
                }
            }
        }
        .disabled(isWorking)
    }

    private func navigatorRow(
        title: String,
        detail: String,
        icon: String,
        destination: MobileStudioDestination,
        draft: ItemTypeStudioDraft,
        inSidebar: Bool
    ) -> some View {
        let isSelected = inSidebar && activeWorkspace(in: draft) == destination
        return Button {
            open(destination)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if isSelected || !inSidebar {
                    Image(systemName: isSelected ? "checkmark" : "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .listRowBackground(isSelected ? Color.accentColor.opacity(0.10) : Color.clear)
    }

    private func setupRow(
        _ setup: CardSetupDraft,
        draft: Binding<ItemTypeStudioDraft>,
        inSidebar: Bool
    ) -> some View {
        let definition = draft.wrappedValue
        let removeAllowed = !isDraftReadOnly && CardSetupCollectionPolicy.canRemove(from: definition)
        return navigatorRow(
            title: setupTitle(setup),
            detail: "\(setup.layout.displayName) · \(setup.interaction.displayName)",
            icon: "rectangle.on.rectangle",
            destination: .setup(setup.id),
            draft: definition,
            inSidebar: inSidebar
        )
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.cardSetup(setup.id))
        .accessibilityActions {
            if removeAllowed { removeSetupButton(setup, draft: draft) }
        }
        .contextMenu {
            if removeAllowed { removeSetupButton(setup, draft: draft) }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if removeAllowed { removeSetupButton(setup, draft: draft) }
        }
    }

    private func removeSetupButton(
        _ setup: CardSetupDraft,
        draft: Binding<ItemTypeStudioDraft>
    ) -> some View {
        Button("Remove Card Setup", systemImage: "trash", role: .destructive) {
            var value = draft.wrappedValue
            var selected = selectedSetupID
            let removedSelection = selected == setup.id
            guard CardSetupCollectionPolicy.remove(setup.id, from: &value, selection: &selected) else { return }
            draft.wrappedValue = value
            if removedSelection { workspace = selected.map(MobileStudioDestination.setup) }
            validationFocus = nil
        }
        .accessibilityLabel(CardSetupCollectionPolicy.removeLabel(for: setup))
    }

    @ViewBuilder
    private func setupActions(_ draft: Binding<ItemTypeStudioDraft>) -> some View {
        let fields = draft.wrappedValue.fields
        let compatible = CardSetupStarter.allCases.filter { $0.isApplicable(to: fields) }
        Menu("Add Card Setup", systemImage: "plus") {
            ForEach(compatible, id: \.rawValue) { starter in
                Button(starter.editorDisplayName) {
                    var value = draft.wrappedValue
                    guard let id = CardSetupCollectionPolicy.add(starter, to: &value) else { return }
                    draft.wrappedValue = value
                    open(.setup(id))
                }
            }
        }
        .neoAnkiTouchTarget()
        .disabled(compatible.isEmpty)
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.addCardSetupMenu)

        if CardSetupCollectionPolicy.showsUndoRemoval(in: draft.wrappedValue) {
            Button("Undo Remove", systemImage: "arrow.uturn.backward") {
                var value = draft.wrappedValue
                _ = value.undoLastCardSetupRemoval()
                draft.wrappedValue = value
            }
            .neoAnkiTouchTarget()
            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.undoCardSetupRemoval)
        }
    }

    private var selectedSetupID: UUID? {
        guard case let .setup(id)? = workspace else { return nil }
        return id
    }

    private func activeWorkspace(in draft: ItemTypeStudioDraft) -> MobileStudioDestination {
        switch workspace {
        case .fields:
            return .fields
        case let .setup(id) where draft.cardSetups.contains(where: { $0.id == id }):
            return .setup(id)
        default:
            return draft.cardSetups.first.map { .setup($0.id) } ?? .fields
        }
    }

    private func title(for destination: MobileStudioDestination, draft: ItemTypeStudioDraft) -> String {
        switch destination {
        case .fields:
            return "Fields"
        case let .setup(id):
            return draft.cardSetups.first { $0.id == id }.map(setupTitle) ?? "Card Setup"
        }
    }

    private func setupTitle(_ setup: CardSetupDraft) -> String {
        setup.name.isEmpty ? "Untitled Card Setup" : setup.name
    }

    private func sidebarWorkspace(_ draft: Binding<ItemTypeStudioDraft>) -> some View {
        let definition = draft.wrappedValue
        let destination = activeWorkspace(in: definition)
        let retainedSetupID = [selectedSetupID, lastSetupID, definition.cardSetups.first?.id]
            .compactMap { $0 }
            .first { id in definition.cardSetups.contains { $0.id == id } }
        return ZStack {
            // Fields can open from a card component or the sidebar. On iPad
            // keep the previous setup mounted so returning restores its proof.
            if let retainedSetupID {
                workspaceContent(.setup(retainedSetupID), draft: draft)
                    .opacity(destination == .fields ? 0 : 1)
                    .allowsHitTesting(destination != .fields)
                    .accessibilityHidden(destination == .fields)
            }
            if destination == .fields {
                workspaceContent(.fields, draft: draft)
            }
        }
    }

    private func workspaceContent(
        _ destination: MobileStudioDestination,
        draft: Binding<ItemTypeStudioDraft>
    ) -> some View {
        withSamplePicker {
            switch destination {
            case .fields:
                fieldsWorkspace(draft, focus: focusedFieldID)
            case let .setup(id):
                if draft.wrappedValue.cardSetups.contains(where: { $0.id == id }) {
                    MobileCardSetupDraftEditor(
                        model: model,
                        draft: draft.wrappedValue,
                        cardSetupID: id,
                        validationFocus: $validationFocus,
                        onOpenField: openLinkedField,
                        onEditSample: openSampleFields,
                        initialSelectedComponentID: selectedComponentBySetup[id],
                        onSelectionChange: { selectedComponentBySetup[id] = $0 }
                    )
                    .disabled(isWorking || isDraftReadOnly)
                    // A different setup gets its own selection and proof state.
                    .id(id)
                } else {
                    ContentUnavailableView("Card Setup Unavailable", systemImage: "rectangle.slash")
                }
            }
        }
    }

    private func withSamplePicker<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            if model.studioSampleItems.count > 1 {
                ItemTypeStudioSamplePicker(model: model)
                    .pickerStyle(.menu)
                    .neoAnkiTouchTarget()
                    .padding(.horizontal)
                Divider()
            }
            content()
        }
    }

    private func fieldsWorkspace(_ draft: Binding<ItemTypeStudioDraft>, focus: UUID?) -> some View {
        ItemTypeStudioDataView(
            draft: draft,
            validationTarget: validationFocus,
            isLocked: isDraftReadOnly || isWorking,
            focusedFieldID: focus,
            sampleItem: model.studioSampleItem,
            onChangeSampleItem: model.setStudioSampleItem,
            richTextEditor: RichSpanTextEditor.listCell
        )
    }

    private func open(_ destination: MobileStudioDestination, focus: UUID? = nil) {
        isNameFocused = false
        validationFocus = nil
        focusedFieldID = focus
        workspace = destination
        if case let .setup(id) = destination { lastSetupID = id }
        if !showsSidebar {
            linkedField = nil
            route = .init(destination: destination)
        }
    }

    private func openLinkedField(_ id: UUID) {
        openFieldsFromSetup(focusing: id)
    }

    private func openSampleFields() {
        openFieldsFromSetup(focusing: nil)
    }

    private func openFieldsFromSetup(focusing fieldID: UUID?) {
        if showsSidebar {
            open(.fields, focus: fieldID)
        } else {
            // This secondary push keeps the setup mounted so Back restores its
            // selected content and preview state.
            validationFocus = nil
            linkedField = .init(fieldID: fieldID)
        }
    }

    private var readOnlySection: some View {
        Section {
            if isBuiltInLesson {
                Label("Built-in · Read-only", systemImage: "lock")
                    .foregroundStyle(.secondary)
            } else {
                Label("Deck-provided · Read-only", systemImage: "lock")
                    .foregroundStyle(.secondary)
                Button("Unlock for Editing…", systemImage: "lock.open") {
                    Task { await prepareUnlock() }
                }
                .neoAnkiTouchTarget()
                Button("Duplicate as Item Type…", systemImage: "plus.square.on.square") {
                    confirmsDuplicate = true
                }
                .neoAnkiTouchTarget()
            }
        } footer: {
            if !isBuiltInLesson {
                Text("Unlock changes this shared definition. Duplicate makes an independent editable copy.")
            }
        }
    }

    private var identitySection: some View {
        Section("Item Type") {
            if model.studioDraft?.originalSnapshot == nil {
                Picker("Create in", selection: $model.creationDeckID) {
                    Text("Available Everywhere").tag(UUID?.none)
                    ForEach(model.decks) { deck in Text(deck.name).tag(Optional(deck.id)) }
                }
            }
            if let draftBinding {
                TextField("Name", text: draftBinding.name)
                    .focused($isNameFocused)
                    .id(ItemTypeStudioValidationTarget.itemTypeName)
                    .accessibilityIdentifier("item-type-studio.name")
            }
        }
    }

    @ToolbarContentBuilder
    private var studioToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(isDraftReadOnly ? "Done" : "Cancel") { requestCancel() }
                .disabled(isWorking)
                .accessibilityIdentifier("item-type-studio.cancel")
        }
        if !isDraftReadOnly {
            ToolbarItem(placement: .confirmationAction) {
                Button(hasUnsavedStudioChanges ? "Review & Save" : "Done") {
                    Task { await prepareSave() }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(isWorking)
                .accessibilityIdentifier("item-type-studio.save")
            }
        }
    }

    private var studioTitle: String {
        let name = draftBinding?.wrappedValue.name
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "New Item Type" : name
    }

    private var draftBinding: Binding<ItemTypeStudioDraft>? {
        guard let fallback = model.studioDraft else { return nil }
        return Binding(
            get: { model.studioDraft ?? fallback },
            set: { draft in
                if model.studioDraft != nil {
                    model.studioDraft = draft
                }
            }
        )
    }

    private var isBuiltInLesson: Bool {
        model.studioDraft?.id == CourseLessonItemType.id
    }

    private var isDraftReadOnly: Bool {
        guard let draft = model.studioDraft, draft.originalSnapshot != nil else { return false }
        return isBuiltInLesson || model.isReadOnlyItemType(id: draft.id)
    }

    private var hasUnsavedStudioChanges: Bool {
        ItemTypeStudioShellRules.requiresDiscardConfirmation(model.studioDraft)
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func prepareSave() async {
        guard let draft = model.studioDraft else { return }
        if let issue = draft.validationIssues.first {
            recover(from: issue)
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let preparation = try await model.prepareSave()
            if draft.isDirty || preparation.createsItemType || preparation.impact.requiresConfirmation {
                pendingSave = .init(preparation: preparation)
            } else {
                await commit(preparation)
            }
        } catch let ItemTypesFeatureError.invalidDraft(issues) {
            if let issue = issues.first { recover(from: issue) }
        } catch {
            present(error, title: "Could Not Prepare Save")
        }
    }

    private func commit(_ preparation: ItemTypeStudioSavePreparation) async {
        isWorking = true
        defer { isWorking = false }
        do {
            let saved = try await model.commitSave(preparation)
            model.requestOwnerRefresh { try await reloadLibrary() }
            pendingSave = nil
            // The save can finish after a subsequent edit has already entered
            // the draft. Close only the exact, clean saved revision.
            guard ItemTypeStudioShellRules.closesAfterSave(active: model.studioDraft, saved: saved) else { return }
            dismiss()
        } catch let error as ItemTypeUpdateError {
            if pendingSave == nil {
                present(error)
            } else if case .staleDefinition = error {
                pendingSave?.notice = MobileAppModel.message(for: error)
            } else {
                await refreshSaveImpact()
            }
        } catch ItemTypesFeatureError.staleSavePreparation {
            await refreshSaveImpact()
        } catch {
            if pendingSave == nil { present(error) }
            else { pendingSave?.notice = MobileAppModel.message(for: error) }
        }
    }

    private func refreshSaveImpact() async {
        do {
            let updated = try await model.prepareSave()
            pendingSave = .init(
                preparation: updated,
                notice: "The library changed. Review the updated impact before saving."
            )
        } catch let ItemTypesFeatureError.invalidDraft(issues) {
            pendingSave = nil
            if let issue = issues.first { recover(from: issue) }
        } catch {
            if pendingSave == nil { present(error, title: "Could Not Refresh Save Impact") }
            else { pendingSave?.notice = MobileAppModel.message(for: error) }
        }
    }

    private func saveIndependentCopy() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await model.makeIndependentCopyForCurrentDeck()
            pendingSave = nil
            workspace = nil
            validationFocus = nil
            focusedFieldID = nil
            model.requestOwnerRefresh { try await reloadLibrary() }
        } catch {
            pendingSave?.notice = MobileAppModel.message(for: error)
        }
    }

    private func recover(from issue: ItemTypeStudioValidationIssue) {
        pendingValidationRecovery = issue.target
        errorTitle = ItemTypeStudioMobileRecovery.alertTitle
        errorMessage = issue.message
    }

    private func recoverFocus(_ target: ItemTypeStudioValidationTarget) {
        switch ItemTypeStudioMobileRecovery(target) {
        case .itemTypeName:
            validationFocus = nil
            Task { @MainActor in
                await Task.yield()
                validationFocus = target
            }
        case let .field(id):
            open(.fields, focus: id)
            validationFocus = target
        case let .cardSetup(id):
            open(.setup(id))
            // Deliver focus after the pushed or split-view editor has mounted.
            Task { @MainActor in
                await Task.yield()
                guard workspace == .setup(id) else { return }
                validationFocus = target
            }
        }
    }

    private func prepareUnlock() async {
        guard isDraftReadOnly,
              let requestedID = model.studioDraft?.id,
              model.selectedItemTypeID == requestedID
        else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let impact = try await model.editingImpactForIncludedItemType(id: requestedID)
            guard isDraftReadOnly,
                  model.studioDraft?.id == requestedID,
                  model.selectedItemTypeID == requestedID
            else { return }
            pendingUnlockItemTypeID = requestedID
            unlockImpact = impact
        } catch {
            present(error, title: "Could Not Unlock Item Type")
        }
    }

    private func unlock() async {
        guard let requestedID = pendingUnlockItemTypeID,
              model.studioDraft?.id == requestedID
        else {
            unlockImpact = nil
            pendingUnlockItemTypeID = nil
            return
        }
        unlockImpact = nil
        pendingUnlockItemTypeID = nil
        isWorking = true
        defer { isWorking = false }
        do {
            _ = try await model.unlockItemType(id: requestedID)
            _ = model.beginEditingSelectedItemType()
            model.requestOwnerRefresh { try await reloadLibrary() }
        } catch {
            present(error, title: "Could Not Unlock Item Type")
        }
    }

    private func duplicate() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let originalName = model.selectedItemType?.name ?? "Item Type"
            _ = try await model.duplicateSelectedIncludedItemType(name: "\(originalName) Copy")
            _ = model.beginEditingSelectedItemType()
            model.requestOwnerRefresh { try await reloadLibrary() }
        } catch {
            present(error, title: "Could Not Duplicate Item Type")
        }
    }

    private func prepareDelete() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let itemCount = try await model.selectedItemTypeDeletionImpact()
            guard itemCount == 0 else {
                throw ItemTypesFeatureError.itemTypeHasItems(itemCount)
            }
            confirmsDelete = true
        } catch {
            present(error, title: "Could Not Delete Item Type")
        }
    }

    private func deleteItemType() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await model.deleteSelectedItemType()
            model.requestOwnerRefresh { try await reloadLibrary() }
            dismiss()
        } catch {
            present(error, title: "Could Not Delete Item Type")
        }
    }

    private func requestCancel() {
        guard hasUnsavedStudioChanges else {
            closeStudio()
            return
        }
        confirmsDiscard = true
    }

    private func closeStudio() {
        dismiss()
    }

    private func present(_ error: Error, title: String = "Could Not Save Item Type") {
        errorTitle = title
        errorMessage = MobileAppModel.message(for: error)
    }

}

/// Back the focused editor with SwiftUI state, writing each mutation through to
/// the Studio draft. Computed bindings to an observable optional do not publish
/// every nested draft mutation to a mounted navigation destination.
private struct MobileCardSetupDraftEditor: View {
    @Bindable var model: ItemTypesFeatureModel
    @State private var stagedDraft: ItemTypeStudioDraft
    let cardSetupID: UUID
    @Binding var validationFocus: ItemTypeStudioValidationTarget?
    let onOpenField: (UUID) -> Void
    let onEditSample: () -> Void
    let initialSelectedComponentID: UUID?
    let onSelectionChange: (UUID?) -> Void

    init(
        model: ItemTypesFeatureModel,
        draft: ItemTypeStudioDraft,
        cardSetupID: UUID,
        validationFocus: Binding<ItemTypeStudioValidationTarget?>,
        onOpenField: @escaping (UUID) -> Void,
        onEditSample: @escaping () -> Void,
        initialSelectedComponentID: UUID?,
        onSelectionChange: @escaping (UUID?) -> Void
    ) {
        self.model = model
        _stagedDraft = State(initialValue: draft)
        self.cardSetupID = cardSetupID
        _validationFocus = validationFocus
        self.onOpenField = onOpenField
        self.onEditSample = onEditSample
        self.initialSelectedComponentID = initialSelectedComponentID
        self.onSelectionChange = onSelectionChange
    }

    var body: some View {
        CardSetupEditorView(
            draft: Binding(
                get: { stagedDraft },
                set: { updated in
                    guard model.studioDraft != nil else { return }
                    stagedDraft = updated
                    model.studioDraft = updated
                }
            ),
            cardSetupID: cardSetupID,
            validationFocus: $validationFocus,
            presentation: .mobile,
            sampleItem: model.studioSampleItem,
            mediaStore: model.studioSampleMediaStore,
            onOpenField: onOpenField,
            onEditSample: onEditSample,
            initialSelectedComponentID: initialSelectedComponentID,
            onSelectionChange: onSelectionChange
        )
        .onChange(of: model.studioDraft) { _, value in
            if let value, value != stagedDraft { stagedDraft = value }
        }
    }
}

#endif
