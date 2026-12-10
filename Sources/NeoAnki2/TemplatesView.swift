import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiSharedUI
import SwiftUI

private struct PendingItemTypeUnlock {
    let itemTypeID: UUID
    let itemTypeName: String
    let impact: ItemTypeEditingImpact
}

/// Navigator decisions for the macOS Item Types screen, kept outside the view
/// so they can be exercised headlessly.
enum TemplatesNavigatorPolicy {
    enum DeletionDecision: Equatable {
        case confirm
        case blocked(String)
    }

    /// Library > Item Types… opens this screen from anywhere in the library.
    static let openShortcut = KeyboardShortcut("t", modifiers: [.command, .shift])

    /// Studio is a focused document task: while a draft is open the navigator
    /// is removed from the hierarchy (and from keyboard/VoiceOver traversal).
    @MainActor
    static func showsStudio(_ model: ItemTypesFeatureModel) -> Bool {
        model.studioDraft != nil
    }

    /// Deleting is offered only for an Item Type without existing items.
    static func deletionDecision(itemCount: Int) -> DeletionDecision {
        guard itemCount == 0 else {
            return .blocked(
                "Remove the \(itemCount) existing item\(itemCount == 1 ? "" : "s") before deleting this Item Type."
            )
        }
        return .confirm
    }

    static func itemTypeRowID(_ name: String, readOnly: Bool) -> String {
        readOnly ? "includedItemTypeRow-\(name)" : "itemTypeRow-\(name)"
    }

    static func cardSetupRowID(_ name: String, readOnly: Bool) -> String {
        readOnly ? "includedCardSetupRow-\(name)" : "cardSetupRow-\(name)"
    }

    static func repairButtonID(_ name: String) -> String {
        "repairItemType-\(name)"
    }
}

/// The macOS Item Types navigator. Editing is delegated to one atomic Studio
/// draft so fields and Card setups are never persisted independently.
struct TemplatesView: View {
    @Bindable var model: ItemTypesFeatureModel
    @Binding private var isTemplateEditorPresented: Bool
    var onTemplatesChanged: () async -> Void = {}

    @State private var expandedIncludedGroupIDs: Set<UUID> = []
    @State private var definitionToRepair: QuarantinedItemTypeDefinition?
    @State private var pendingUnlock: PendingItemTypeUnlock?
    @State private var pendingSelectionID: UUID?
    @State private var showDiscardForSelection = false
    @State private var showDuplicatePrompt = false
    @State private var duplicateName = ""
    @State private var showDeleteConfirmation = false
    @State private var actionError: String?
    @State private var isWorking = false

    init(
        model: ItemTypesFeatureModel,
        isTemplateEditorPresented: Binding<Bool> = .constant(false),
        onTemplatesChanged: @escaping () async -> Void = {}
    ) {
        self.model = model
        _isTemplateEditorPresented = isTemplateEditorPresented
        self.onTemplatesChanged = onTemplatesChanged
    }

    var body: some View {
        Group {
            if TemplatesNavigatorPolicy.showsStudio(model) {
                // Studio is a focused document task. Removing the library
                // navigator from the hierarchy also removes it from keyboard
                // and VoiceOver traversal until Save or Cancel restores it.
                MacItemTypeStudioView(model: model, onSaved: onTemplatesChanged)
            } else {
                GeometryReader { geometry in
                    let dividerWidth: CGFloat = 1
                    let navigatorWidth = min(
                        geometry.size.width,
                        min(
                            DesignSystem.sidebarMax,
                            max(DesignSystem.sidebarMin, geometry.size.width * 0.26)
                        )
                    )
                    let detailWidth = max(0, geometry.size.width - navigatorWidth - dividerWidth)

                    HStack(spacing: 0) {
                        itemTypesNavigator
                            .frame(width: navigatorWidth, height: geometry.size.height)
                        Divider()
                            .frame(width: dividerWidth, height: geometry.size.height)
                        detail
                            .frame(width: detailWidth, height: geometry.size.height)
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await model.load() }
        .onChange(of: model.selectedItemTypeID) { _, _ in
            if let group = model.selectedIncludedGroup {
                expandedIncludedGroupIDs.insert(group.id)
            }
        }
        .onChange(of: model.studioDraft != nil, initial: true) { _, active in
            isTemplateEditorPresented = active
        }
        .confirmationDialog(
            "Discard unsaved Studio changes?",
            isPresented: $showDiscardForSelection,
            titleVisibility: .visible
        ) {
            Button("Discard Changes", role: .destructive) {
                model.discardStudioDraft()
                model.selectItemType(id: pendingSelectionID)
                pendingSelectionID = nil
            }
            .accessibilityIdentifier("discardItemTypeStudioSelection")
            Button("Keep Editing", role: .cancel) { pendingSelectionID = nil }
                .accessibilityIdentifier("keepEditingItemTypeStudioSelection")
        } message: {
            Text("Fields and Card setup changes have not been saved.")
        }
        .confirmationDialog(
            deleteDialogTitle,
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete Item Type", role: .destructive) {
                Task { await deleteSelectedItemType() }
            }
            .accessibilityIdentifier("confirmDeleteItemType")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("cancelDeleteItemType")
        } message: {
            Text("This removes the Item Type and all of its Card setups. This cannot be undone.")
        }
        .confirmationDialog(
            "Repair damaged item type?",
            isPresented: Binding(
                get: { definitionToRepair != nil },
                set: { if !$0 { definitionToRepair = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Archive Original and Repair") {
                guard let definitionToRepair else { return }
                Task { await repair(definitionToRepair) }
            }
            .accessibilityIdentifier("confirmRepairItemType")
            Button("Cancel", role: .cancel) { definitionToRepair = nil }
                .accessibilityIdentifier("cancelRepairItemType")
        } message: {
            Text("NeoAnki2 preserves the unreadable definition before creating a minimal editable replacement. Existing items are not deleted.")
        }
        .alert("Duplicate as Item Type", isPresented: $showDuplicatePrompt) {
            TextField("Name", text: $duplicateName)
                .accessibilityLabel("New Item Type Name")
                .accessibilityIdentifier("duplicateItemTypeName")
            Button("Cancel", role: .cancel) {}
            Button("Duplicate") { Task { await duplicateSelectedItemType() } }
                .disabled(duplicateName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("confirmDuplicateItemType")
        } message: {
            Text("The copy is an independent, editable Item Type.")
        }
        .confirmationDialog(
            "Unlock \(pendingUnlock?.itemTypeName ?? "item type") for editing?",
            isPresented: Binding(
                get: { pendingUnlock != nil },
                set: { if !$0 { pendingUnlock = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let requested = pendingUnlock {
                Button("Unlock for Editing") { Task { await unlockItemType(requested) } }
                    .accessibilityIdentifier("confirmUnlockIncludedItemType")
            }
            Button("Cancel", role: .cancel) { pendingUnlock = nil }
                .accessibilityIdentifier("cancelUnlockIncludedItemType")
        } message: {
            if let impact = pendingUnlock?.impact { Text(unlockImpactMessage(impact)) }
        }
    }

    private var selection: Binding<UUID?> {
        Binding(
            get: { model.selectedItemTypeID },
            set: { requestedID in
                guard requestedID != model.selectedItemTypeID else { return }
                if hasUnsavedStudioChanges {
                    pendingSelectionID = requestedID
                    showDiscardForSelection = true
                } else {
                    model.discardStudioDraft()
                    model.selectItemType(id: requestedID)
                }
            }
        )
    }

    /// New Studio drafts have no persisted snapshot even before the user types.
    /// Switching the navigator must therefore offer the same discard safeguard
    /// as an edited existing definition.
    private var hasUnsavedStudioChanges: Bool {
        MacItemTypeStudioPolicy.requiresDiscardConfirmation(model.studioDraft)
    }

    @ViewBuilder
    private var itemTypesNavigator: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Item Types")
                    .font(DesignSystem.Typography.uiSection)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("templatesItemTypesHeader")
                Spacer()
                Menu("Add", systemImage: "plus") {
                    ItemTypeStarterMenuItems { model.beginCreatingItemType(starter: $0) }
                }
                    .disabled(model.studioDraft != nil)
                    .accessibilityIdentifier("addItemTypeToolbar")
            }
            .padding(.horizontal, DesignSystem.Spacing.md)
            .padding(.vertical, DesignSystem.Spacing.sm)

            if let actionError {
                ErrorBanner(message: actionError)
                    .accessibilityIdentifier("itemTypeStudioActionError")
            }
            if let warning = model.refreshWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, DesignSystem.Spacing.md)
                    .accessibilityIdentifier("itemTypeStudioRefreshWarning")
            }

            ForEach(model.corruptedDefinitions) { corruption in
                HStack {
                    Text(corruption.name).lineLimit(1)
                    Spacer()
                    Button("Repair") { definitionToRepair = corruption }
                        .accessibilityIdentifier(TemplatesNavigatorPolicy.repairButtonID(corruption.name))
                }
                .padding(.horizontal, DesignSystem.Spacing.md)
                .padding(.vertical, DesignSystem.Spacing.xs)
            }

            switch model.loadState {
            case .loading:
                ProgressView("Loading item types…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(error):
                ContentUnavailableView {
                    Label(error.title, systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error.message)
                }
            case .ready:
                if model.itemTypes.isEmpty && model.needsOrganization.isEmpty {
                    SidebarEmptyState(
                        title: "No Item Types",
                        message: "Create an Item Type with fields and a ready-to-use Card setup.",
                        systemImage: "square.grid.2x2",
                        actionTitle: "Add Item Type",
                        action: { model.beginCreatingItemType() },
                        actionIdentifier: "addItemTypeEmptyState"
                    )
                } else {
                    List(selection: selection) {
                        Section(model.destinationDeckID == nil ? "Available Everywhere" : "This Deck") {
                            ForEach(model.itemTypes) { itemType in
                                itemTypeRow(itemType, readOnly: false).tag(itemType.id)
                            }
                        }
                        if !model.needsOrganization.isEmpty, model.destinationDeckID == nil {
                            DisclosureGroup("Needs Organization") {
                                ForEach(model.needsOrganization) { type in
                                    itemTypeRow(type, readOnly: false).tag(type.id)
                                        .contextMenu {
                                            Button("Make Available Everywhere") { model.selectItemType(id: type.id); Task { do { try await model.makeSelectedTypeAvailableEverywhere() } catch { actionError = error.localizedDescription } } }
                                            Menu("Attach to Deck") {
                                                ForEach(model.decks) { deck in
                                                    Button(deck.name) { model.selectItemType(id: type.id); Task { do { try await model.attachSelectedType(to: deck.id) } catch { actionError = error.localizedDescription } } }
                                                }
                                            }
                                        }
                                }
                            }
                        }
                    }
                    .listStyle(.sidebar)
                }
            }
        }
        .background(DesignSystem.sidebarBackground)
    }

    private func itemTypeRow(_ itemType: ItemType, readOnly: Bool) -> some View {
        HStack(spacing: DesignSystem.Spacing.xs) {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.rowTight) {
                Text(itemType.name).font(DesignSystem.Typography.uiRowTitle).lineLimit(1)
                Text("\(cardSetupCount(itemType.templates.count)) · \(fieldCount(itemType.fields.count))")
                    .font(DesignSystem.Typography.uiRowMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: DesignSystem.Spacing.xs)
            if readOnly {
                Image(systemName: "lock").foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .padding(.vertical, DesignSystem.Spacing.rowTight)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(itemType.name), \(cardSetupCount(itemType.templates.count)), \(fieldCount(itemType.fields.count))")
        .accessibilityValue(readOnly ? "Read-only" : "Editable")
        .accessibilityIdentifier(TemplatesNavigatorPolicy.itemTypeRowID(itemType.name, readOnly: readOnly))
    }

    private func includedGroupButton(_ group: IncludedItemTypeGroup) -> some View {
        Button {
            if !expandedIncludedGroupIDs.insert(group.id).inserted {
                expandedIncludedGroupIDs.remove(group.id)
            }
        } label: {
            HStack(spacing: DesignSystem.Spacing.xs) {
                Image(systemName: expandedIncludedGroupIDs.contains(group.id) ? "chevron.down" : "chevron.right")
                    .frame(width: DesignSystem.Spacing.sm)
                Image(systemName: "folder")
                Text(group.deckPath).lineLimit(1)
                Spacer()
                Text(group.itemTypes.count == 1 ? "1 type" : "\(group.itemTypes.count) types")
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(group.deckPath), \(group.itemTypes.count) item types")
        .accessibilityValue(expandedIncludedGroupIDs.contains(group.id) ? "Expanded" : "Collapsed")
        .accessibilityIdentifier("includedDeckGroup-\(group.deckPath)")
    }

    @ViewBuilder
    private var detail: some View {
        if model.studioDraft != nil {
            MacItemTypeStudioView(model: model, onSaved: onTemplatesChanged)
        } else if let itemType = model.selectedItemType {
            selectedItemTypeOverview(itemType)
        } else if case .ready = model.loadState {
            ContentUnavailableView {
                Label("Select an Item Type", systemImage: "square.grid.2x2")
            } description: {
                Text("Choose an Item Type, or create one with a prefilled Basic Card setup.")
            }
        } else {
            ProgressView()
        }
    }

    private func selectedItemTypeOverview(_ itemType: ItemType) -> some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(itemType.name)
                        .font(DesignSystem.Typography.uiSection)
                        .accessibilityIdentifier("templatesDetailTitle-\(itemType.name)")
                    Text("\(fieldCount(itemType.fields.count)) · \(cardSetupCount(itemType.templates.count))")
                        .foregroundStyle(.secondary)
                    if let group = model.selectedIncludedGroup {
                        Text("From \(group.deckPath)" + (model.isSelectedItemTypeReadOnly ? " · Read-only" : ""))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("includedItemTypeOwner")
                    }
                }
                Spacer()
                if model.isSelectedItemTypeReadOnly {
                    Button("Unlock for Editing…", systemImage: "lock.open") {
                        Task { await prepareUnlock(itemType) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isWorking)
                    .accessibilityIdentifier("unlockIncludedItemType")
                    Button("Duplicate as Item Type…", systemImage: "plus.square.on.square") {
                        duplicateName = "\(itemType.name) Copy"
                        showDuplicatePrompt = true
                    }
                    .accessibilityIdentifier("duplicateIncludedItemType")
                } else {
                    Button("Edit in Studio", systemImage: "pencil") {
                        _ = model.beginEditingSelectedItemType()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("editItemType")
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        Task { await prepareDeleteSelectedItemType() }
                    }
                    .disabled(isWorking)
                    .accessibilityIdentifier("deleteItemType")
                }
            }
            .padding(DesignSystem.Spacing.md)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.lg) {
                    overviewSection("Fields") {
                        ForEach(itemType.fields) { field in
                            HStack {
                                Text(field.name)
                                Spacer()
                                Text(field.type.studioDisplayName).foregroundStyle(.secondary)
                                Text(field.isRequired ? "Required" : "Optional").foregroundStyle(.tertiary)
                            }
                            .accessibilityIdentifier("itemTypeFieldRow-\(field.name)")
                        }
                    }
                    overviewSection("Card setups") {
                        ForEach(itemType.templates) { setup in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(setup.name)
                                    Text(setup.interaction.studioAnswerMethodName)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(setup.layout.displayName).foregroundStyle(.secondary)
                            }
                            .accessibilityIdentifier(TemplatesNavigatorPolicy.cardSetupRowID(
                                setup.name,
                                readOnly: model.isSelectedItemTypeReadOnly
                            ))
                        }
                    }
                }
                .padding(DesignSystem.Spacing.lg)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(DesignSystem.detailBackground)
    }

    private func overviewSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.sm) {
            Text(title).font(DesignSystem.Typography.uiTitle)
            VStack(spacing: DesignSystem.Spacing.sm) { content() }
                .padding(DesignSystem.Spacing.md)
                .background(DesignSystem.sidebarBackground, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var deleteDialogTitle: String {
        "Delete \(model.selectedItemType?.name ?? "item type")?"
    }

    private func prepareDeleteSelectedItemType() async {
        isWorking = true
        defer { isWorking = false }
        do {
            switch TemplatesNavigatorPolicy.deletionDecision(
                itemCount: try await model.selectedItemTypeDeletionImpact()
            ) {
            case .confirm:
                showDeleteConfirmation = true
            case let .blocked(message):
                actionError = message
            }
        } catch { actionError = error.localizedDescription }
    }

    private func deleteSelectedItemType() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await model.deleteSelectedItemType()
            actionError = nil
            model.requestOwnerRefresh { await onTemplatesChanged() }
        } catch { actionError = error.localizedDescription }
    }

    private func repair(_ definition: QuarantinedItemTypeDefinition) async {
        isWorking = true
        defer { isWorking = false; definitionToRepair = nil }
        do {
            _ = try await model.repairDefinition(definition)
            actionError = nil
        } catch { actionError = error.localizedDescription }
    }

    private func prepareUnlock(_ itemType: ItemType) async {
        isWorking = true
        defer { isWorking = false }
        do {
            pendingUnlock = PendingItemTypeUnlock(
                itemTypeID: itemType.id,
                itemTypeName: itemType.name,
                impact: try await model.editingImpactForIncludedItemType(id: itemType.id)
            )
        } catch { actionError = error.localizedDescription }
    }

    private func unlockItemType(_ requested: PendingItemTypeUnlock) async {
        isWorking = true
        defer { isWorking = false; pendingUnlock = nil }
        do {
            _ = try await model.unlockItemType(id: requested.itemTypeID)
            actionError = nil
            model.requestOwnerRefresh { await onTemplatesChanged() }
        } catch { actionError = error.localizedDescription }
    }

    private func duplicateSelectedItemType() async {
        isWorking = true
        defer { isWorking = false }
        do {
            _ = try await model.duplicateSelectedIncludedItemType(name: duplicateName)
            actionError = nil
            model.requestOwnerRefresh { await onTemplatesChanged() }
        } catch { actionError = error.localizedDescription }
    }

    private func unlockImpactMessage(_ impact: ItemTypeEditingImpact) -> String {
        let itemText = impact.itemCount == 1 ? "1 existing item" : "\(impact.itemCount) existing items"
        let deckText = impact.deckCount == 1 ? "1 deck" : "\(impact.deckCount) decks"
        return "This definition is used by \(itemText) across \(deckText). Unlocking makes it editable without changing its stable identity."
    }

    private func cardSetupCount(_ count: Int) -> String {
        count == 1 ? "1 Card setup" : "\(count) Card setups"
    }

    private func fieldCount(_ count: Int) -> String {
        count == 1 ? "1 field" : "\(count) fields"
    }
}

extension FieldType {
    var studioDisplayName: String {
        switch self {
        case .text: "Text"
        case .richText: "Rich Text"
        case .audio: "Audio"
        case .image: "Image"
        case .gif: "GIF"
        case .video: "Video"
        case .number: "Number"
        case .checkbox: "Checkbox"
        case .studyExercise: "Study exercise"
        case .imageOcclusion: "Image Occlusion"
        case .cloze: "Cloze"
        }
    }
}

extension Interaction {
    var studioAnswerMethodName: String {
        switch self {
        case .reveal: "Show answer"
        case .type: "Type answer"
        case .choose: "Choose"
        case .record: "Record"
        case .audioSubmission: "Audio submission"
        case .imageOcclusion: "Image Occlusion"
        case .cloze: "Cloze"
        case .arrange: "Arrange"
        }
    }
}
