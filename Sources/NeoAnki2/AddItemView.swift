import NeoAnkiCore
import NeoAnkiApplication
import NeoAnkiFeatures
import NeoAnkiSharedUI
import SwiftUI

struct AddItemView: View {
    @Bindable var model: ItemsModel
    @Bindable var decksModel: DecksModel
    let editingItem: Item?
    let editingItemType: ItemType?
    var onDismiss: () -> Void = {}

    @State private var confirmsCardRetirement = false
    @State private var snapshot = ItemEditorState.empty(for: nil)
    @State private var occlusionDraftReferences: [MediaRef] = []
    @State private var actionError: String?
    @State private var showTypeChooser = false
    @State private var deckRequestGeneration = 0
    @State private var pendingDeckID: UUID?
    @State private var showDeckChangeConfirmation = false
    @State private var selectedDeckID: UUID?
    @State private var saveOperation = EditorSaveOperation()
    private var isSaving: Bool { saveOperation.isSaving }
    @State private var processingAttachments = 0
    @State private var didInitialize = false
    @State private var initialSnapshot: ItemEditorSnapshot?
    @State private var showDiscardConfirmation = false
    @State private var showTypeChangeConfirmation = false
    @State private var pendingItemTypeID: UUID?
    @State private var tagUsage: [TagUsage] = []
    @State private var duplicates: [ItemDuplicateMatch] = []
    @FocusState private var focusedFieldID: UUID?

    init(
        model: ItemsModel,
        decksModel: DecksModel,
        editingItem: Item? = nil,
        editingItemType: ItemType? = nil,
        onDismiss: @escaping () -> Void = {}
    ) {
        self.model = model
        self.decksModel = decksModel
        self.editingItem = editingItem
        self.editingItemType = editingItemType
        self.onDismiss = onDismiss
        _selectedDeckID = State(
            initialValue: editingItem?.deckID ?? model.addItemDeckID
        )
    }

    private var itemType: ItemType? { editingItemType ?? model.itemType }
    private var isEditing: Bool { editingItem != nil }

    var body: some View {
        Form {
            if !isEditing {
                Section {
                    Picker("Deck", selection: deckBinding) {
                        Text("Unassigned").tag(UUID?.none)
                        ForEach(decksModel.summaries) { deck in Text(deck.name).tag(Optional(deck.id)) }
                    }.accessibilityIdentifier("addItemDeckPicker")
                    Picker("Item type", selection: addItemTypeBinding) {
                        Text("Choose a type").tag(ItemType.ID?.none)
                        ForEach(model.policyItemTypes) { type in Text(type.name).tag(Optional(type.id)) }
                    }
                    .accessibilityIdentifier("addItemTypePicker")
                    .disabled(processingAttachments > 0)
                    Button("Use another type…") { showTypeChooser = true }
                        .disabled(processingAttachments > 0)
                }
            }

            if let itemType {
                Section {
                    ForEach(ContextExamplePreset.authoringFields(in: itemType)) { field in
                        fieldEditor(for: field)
                    }
                }
                listSections(itemType)
                if !isEditing, !duplicates.isEmpty {
                    Section {
                        PossibleDuplicateNotice(matches: duplicates) { match in
                            ExistingItemPreview(model: model, itemID: match.id)
                        }
                    }
                }
                Section("Tags") {
                    ItemTagsEditor(tags: $snapshot.tags, usage: tagUsage)
                }
            }

            if let candidate = cardPreviewCandidate, let itemType {
                Section("Card changes") {
                    CardCreationChangesView(preview: CardCreationSummary.preview(candidate, type: itemType, original: editingItem))
                    ItemGeneratedCardPreview(item: candidate, type: itemType, mediaStore: model.mediaStore)
                }
            } else if let editCardChanges {
                // Ordinary edits explain each card they add or retire before Save.
                Section("Card changes") {
                    CardCreationChangesView(preview: editCardChanges)
                }
            }

            if let errorMessage = actionError ?? saveOperation.error?.message ?? model.errorMessage {
                Section {
                    ErrorBanner(message: errorMessage)
                }
            }
        }
        .disabled(isSaving)
        .onChange(of: snapshot) { _, _ in saveOperation.beginEditing() }
        .environment(\.attachmentProcessing, processingAttachments > 0)
        .onPreferenceChange(AttachmentProcessingPreferenceKey.self) { processingAttachments = $0 }
        .formStyle(.grouped)
        .neoAnkiFormTypography()
        .navigationTitle(isEditing ? "Edit Item" : "Add Item")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { requestDismissal() }
                    .disabled(isSaving)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier(isEditing ? "cancelEditItem" : "cancelAddItem")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if (cardPreview?.retired ?? 0) > 0 { confirmsCardRetirement = true }
                    else { Task { await save() } }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isSaving || processingAttachments > 0 || !canSave)
                .accessibilityIdentifier(isEditing ? "saveEditItem" : "saveAddItem")
            }
        }
        .frame(minWidth: 420, minHeight: 360)
        .interactiveDismissDisabled(isSaving || initialSnapshot != currentSnapshot)
        .onAppear {
            initializeIfNeeded()
        }
        .task { tagUsage = await model.tagUsage() }
        .task(id: duplicateDraft) {
            // The lookup is one indexed query; a newer keystroke cancels it.
            guard let draft = duplicateDraft else { duplicates = []; return }
            let found = await model.possibleDuplicates(of: draft)
            if !Task.isCancelled { duplicates = found }
        }
        .task {
            guard !isEditing else { return }
            await model.configureAddItem(for: selectedDeckID)
        }
        .onChange(of: model.addItemTypeID) { _, _ in
            guard !isEditing else { return }
            resetFields()
            initialSnapshot = currentSnapshot
        }
        .sheet(isPresented: $showTypeChooser) {
            ItemTypeChooserView(model: model.makeTypeChooser(deckID: selectedDeckID)) { type in
                await model.configureAddItem(for: selectedDeckID, resolveSelection: false)
                addItemTypeBinding.wrappedValue = type.id
            }
        }
        .confirmationDialog("Save card changes?", isPresented: $confirmsCardRetirement, titleVisibility: .visible) {
            Button("Save Changes", role: .destructive) { Task { await save() } }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            if let cardPreview { Text(CardCreationSummary.message(for: cardPreview)) }
        }
        .confirmationDialog("Use this type in the new deck?", isPresented: $showDeckChangeConfirmation, titleVisibility: .visible) {
            if pendingDeckID != nil {
                Button("Attach Type and Keep Content") {
                    Task {
                        do {
                            if let id = itemType?.id, let deck = pendingDeckID { try await model.attachType(id: id, to: deck) }
                            selectedDeckID = pendingDeckID; model.addItemDeckID = pendingDeckID
                            await model.configureAddItem(for: selectedDeckID, resolveSelection: false)
                        } catch { actionError = error.localizedDescription }
                    }
                }
            }
            Button("Clear Content and Change Deck", role: .destructive) {
                Task {
                    selectedDeckID = pendingDeckID; model.addItemDeckID = pendingDeckID
                    await model.configureAddItem(for: selectedDeckID)
                    resetFields()
                }
            }
            Button("Keep Original Deck", role: .cancel) {}
        } message: { Text("The current type is not available in that deck. Your entered content has been kept.") }
        .confirmationDialog(
            "Discard item changes?",
            isPresented: $showDiscardConfirmation,
            titleVisibility: .visible
        ) {
            Button("Discard Changes", role: .destructive) { closeEditor() }
                .accessibilityIdentifier("confirmDiscardItem")
            Button("Keep Editing", role: .cancel) {}
                .accessibilityIdentifier("cancelDiscardItem")
        } message: {
            Text("Your unsaved changes will be lost.")
        }
        .confirmationDialog(
            "Change item type and clear entered content?",
            isPresented: $showTypeChangeConfirmation,
            titleVisibility: .visible
        ) {
            Button("Change Item Type", role: .destructive) {
                model.addItemTypeID = pendingItemTypeID
                pendingItemTypeID = nil
            }
            .accessibilityIdentifier("confirmChangeItemType")
            Button("Keep Current Type", role: .cancel) {
                pendingItemTypeID = nil
            }
            .accessibilityIdentifier("cancelChangeItemType")
        } message: {
            Text("Fields differ between item types, so the content already entered will be cleared.")
        }
    }

    private func listSections(_ type: ItemType) -> some View {
        ForEach(type.lists.filter { $0.sharedRows == nil }) { list in
            Section(list.name) {
                ItemListRowsEditor(list: VocabularySet.authoringList(list, in: type), rows: listRowsBinding(list.id),
                                   richTextEditor: RichTextFieldEditor.listCell)
            }
        }
    }

    private func listRowsBinding(_ id: UUID) -> Binding<[ItemListRow]> {
        Binding(get: { snapshot.listRows[id] ?? [] }, set: { snapshot.listRows[id] = $0 })
    }

    @ViewBuilder
    private func fieldEditor(for field: FieldDef) -> some View {
        switch field.type {
        case .text, .richText:
            RichTextFieldEditor(
                label: fieldLabel(field),
                spans: spanBinding(for: field.id),
                accessibilityIdentifier: "field-\(field.name)",
                isFocused: richTextFocusBinding(for: field.id)
            )
        case .studyExercise:
            StudyExerciseFieldEditor(label: fieldLabel(field), text: textBinding(for: field.id),
                                     defaultMode: itemType?.preferredStudyExerciseMode ?? .target)
        case .checkbox:
            Toggle(fieldLabel(field), isOn: Binding(
                get: { snapshot.fieldText[field.id] == "true" },
                set: { snapshot.fieldText[field.id] = String($0) }
            ))
        case .number:
            TextField(fieldLabel(field), text: textBinding(for: field.id))
                .focused($focusedFieldID, equals: field.id)
                .accessibilityIdentifier("field-\(field.name)")
        case .audio, .image, .gif, .video:
            if let kind = field.type.mediaKind {
                MediaFieldEditor(
                    label: fieldLabel(field),
                    kind: kind,
                    media: mediaBinding(for: field.id),
                    altText: mediaAltTextBinding(for: field.id),
                    mediaStore: model.mediaStore,
                    accessibilityIdentifier: "field-\(field.name)"
                )
            }
        case .imageOcclusion:
            ImageOcclusionFieldEditor(label: fieldLabel(field), content: Binding(
                get: { snapshot.fieldOcclusions[field.id] }, set: { value in
                    if let value { occlusionDraftReferences.append(value.image) }
                    snapshot.fieldOcclusions[field.id] = value
                }
            ), mediaStore: model.mediaStore)
        case .cloze:
            ClozeFieldEditor(
                label: fieldLabel(field),
                text: textBinding(for: field.id),
                blanks: clozeBlanksBinding(for: field.id),
                accessibilityIdentifier: "field-\(field.name)"
            )
            .focused($focusedFieldID, equals: field.id)
        }
    }

    private var deckBinding: Binding<UUID?> {
        Binding(get: { selectedDeckID }, set: { deckID in
            guard deckID != selectedDeckID, !isSaving, processingAttachments == 0 else { return }
            deckRequestGeneration += 1
            let generation = deckRequestGeneration
            Task {
                do {
                    let choices = try await model.authoringChoices(for: deckID)
                    guard generation == deckRequestGeneration, !isSaving else { return }
                    if hasEnteredContent, let id = itemType?.id, !choices.itemTypes.contains(where: { $0.id == id }) {
                        pendingDeckID = deckID; showDeckChangeConfirmation = true
                    } else {
                        selectedDeckID = deckID; model.addItemDeckID = deckID
                        await model.configureAddItem(for: deckID, resolveSelection: !hasEnteredContent)
                    }
                } catch { if generation == deckRequestGeneration { actionError = error.localizedDescription } }
            }
        })
    }

    private var addItemTypeBinding: Binding<ItemType.ID?> {
        Binding(
            get: { model.addItemTypeID },
            set: { newValue in
                guard newValue != model.addItemTypeID else { return }
                if hasEnteredContent {
                    pendingItemTypeID = newValue
                    showTypeChangeConfirmation = true
                } else {
                    model.addItemTypeID = newValue
                }
            }
        )
    }

    private var hasEnteredContent: Bool {
        snapshot.fieldSpans.values.contains {
            !SpanFormatting.plainText(from: $0)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
        }
            || snapshot.fieldText.values.contains {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            || snapshot.listRows.values.contains { !$0.isEmpty }
            || !snapshot.fieldOcclusions.isEmpty
            || !snapshot.fieldMedia.isEmpty
            || snapshot.fieldMediaAltText.values.contains {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            || snapshot.fieldClozeBlanks.values.contains { !$0.isEmpty }
    }

    private var canSave: Bool {
        ItemEditorState.canSave(currentSnapshot, itemType: itemType)
    }

    private func fieldLabel(_ field: FieldDef) -> String {
        field.isRequired ? field.name : "\(field.name) (optional)"
    }

    private func spanBinding(for fieldID: UUID) -> Binding<[Span]> {
        Binding(
            get: { snapshot.fieldSpans[fieldID, default: []] },
            set: { snapshot.fieldSpans[fieldID] = $0 }
        )
    }

    private func richTextFocusBinding(for fieldID: UUID) -> Binding<Bool> {
        Binding(
            get: { focusedFieldID == fieldID },
            set: { isFocused in
                if isFocused {
                    focusedFieldID = fieldID
                } else if focusedFieldID == fieldID {
                    focusedFieldID = nil
                }
            }
        )
    }

    private func textBinding(for fieldID: UUID) -> Binding<String> {
        Binding(
            get: { snapshot.fieldText[fieldID, default: ""] },
            set: { snapshot.fieldText[fieldID] = $0 }
        )
    }

    private func mediaBinding(for fieldID: UUID) -> Binding<MediaRef?> {
        Binding(
            get: { snapshot.fieldMedia[fieldID] },
            set: { snapshot.fieldMedia[fieldID] = $0 }
        )
    }

    private func mediaAltTextBinding(for fieldID: UUID) -> Binding<String> {
        Binding(
            get: { snapshot.fieldMediaAltText[fieldID, default: ""] },
            set: { snapshot.fieldMediaAltText[fieldID] = $0 }
        )
    }

    private func clozeBlanksBinding(for fieldID: UUID) -> Binding<[ClozeSpan]> {
        Binding(
            get: { snapshot.fieldClozeBlanks[fieldID, default: []] },
            set: { snapshot.fieldClozeBlanks[fieldID] = $0 }
        )
    }

    private func resetFields() {
        // Tags are independent of the item type, so they survive a type change.
        var empty = ItemEditorState.empty(for: itemType)
        empty.tags = snapshot.tags
        apply(empty)
        focusFirstField()
    }

    private func initializeIfNeeded() {
        guard !didInitialize else { return }
        didInitialize = true
        if let editingItem {
            loadFields(from: editingItem)
        } else {
            resetFields()
        }
        initialSnapshot = currentSnapshot
    }

    private func loadFields(from item: Item) {
        guard let itemType else { return }
        apply(ItemEditorState.hydrated(from: item, itemType: itemType))
        focusFirstField()
    }

    private func apply(_ snapshot: ItemEditorSnapshot) {
        self.snapshot = snapshot
        saveOperation.beginEditing()
    }

    private var currentSnapshot: ItemEditorSnapshot { snapshot }

    private func closeEditor() {
        let refs = occlusionDraftReferences + snapshot.fieldOcclusions.values.map(\.image)
        Task { for ref in refs { try? await model.mediaStore?.discardDraftReference(ref) } }
        onDismiss()
    }

    private func requestDismissal() {
        guard !isSaving else { return }
        switch EditorDecisionState.dismissalDecision(initial: initialSnapshot, current: currentSnapshot) {
        case .confirmDiscard: showDiscardConfirmation = true
        case .dismiss: closeEditor()
        }
    }

    private func focusFirstField() {
        guard let firstFieldID = itemType?.fields.first(where: \.supportsTextInput)?.id else {
            focusedFieldID = nil
            return
        }
        Task { @MainActor in
            await Task.yield()
            focusedFieldID = firstFieldID
        }
    }

    private var cardPreview: CardCreationPreview? {
        guard let itemType, let candidate = cardPreviewCandidate else { return nil }
        return CardCreationSummary.preview(candidate, type: itemType, original: editingItem)
    }

    /// Cards an ordinary edit would add or retire. Types with explicit card
    /// creation settings use the fuller `cardPreview` section instead.
    private var editCardChanges: CardCreationPreview? {
        guard let itemType, let editingItem,
              let fields = try? ItemEditorState.fields(from: snapshot, itemType: itemType, preserving: editingItem)
        else { return nil }
        let candidate = Item(id: editingItem.id, itemTypeID: itemType.id, fields: fields, deckID: selectedDeckID)
        let preview = CardCreationSummary.preview(candidate, type: itemType, original: editingItem)
        return CardCreationSummary.changesCards(preview) ? preview : nil
    }

    private var cardPreviewCandidate: Item? {
        guard let itemType, itemType.templates.contains(where: { $0.cardCreation != nil }),
              let fields = try? ItemEditorState.fields(from: snapshot, itemType: itemType, preserving: editingItem)
        else { return nil }
        return Item(id: editingItem?.id ?? itemType.id, itemTypeID: itemType.id, fields: fields, deckID: selectedDeckID)
    }

    /// The draft a new item would save, used only to look for duplicates.
    private var duplicateDraft: Item? {
        guard !isEditing, let itemType,
              let fields = try? ItemEditorState.fields(from: snapshot, itemType: itemType, preserving: nil)
        else { return nil }
        let item = Item(id: itemType.id, itemTypeID: itemType.id, fields: fields)
        return ItemSearchIndexEntry.firstFieldKey(of: item, in: itemType) == nil ? nil : item
    }

    private func save() async {
        guard !isSaving, processingAttachments == 0 else { return }
        let didSave: Bool? = await saveOperation.perform {
            let result: Bool
            if let editingItem {
                result = await model.updateItem(
                    id: editingItem.id,
                    fieldSpans: snapshot.fieldSpans,
                    fieldText: snapshot.fieldText,
                    fieldMedia: snapshot.fieldMedia,
                    fieldMediaAltText: snapshot.fieldMediaAltText,
                    fieldClozeBlanks: snapshot.fieldClozeBlanks,
                    fieldOcclusions: snapshot.fieldOcclusions,
                    listRows: snapshot.listRows,
                    tags: snapshot.tags
                )
            } else {
                result = await model.addItem(
                    fieldSpans: snapshot.fieldSpans,
                    fieldText: snapshot.fieldText,
                    fieldMedia: snapshot.fieldMedia,
                    fieldMediaAltText: snapshot.fieldMediaAltText,
                    fieldClozeBlanks: snapshot.fieldClozeBlanks,
                    fieldOcclusions: snapshot.fieldOcclusions,
                    listRows: snapshot.listRows,
                    deckID: selectedDeckID,
                    tags: snapshot.tags
                )
            }
            guard result else { throw NeoAnkiApplication.UserFacingError(title: "Could Not Save", message: model.errorMessage ?? "Please try again.") }
            return true
        }
        if didSave == true { closeEditor() }
    }
}


/// Read-only view of an existing item, opened from a duplicate notice
/// without leaving the draft.
private struct ExistingItemPreview: View {
    let model: ItemsModel
    let itemID: UUID
    @State private var loaded: (item: Item, itemType: ItemType)?
    @State private var failed = false

    var body: some View {
        ScrollView {
            if let loaded {
                ItemReadingPreview(item: loaded.item, itemType: loaded.itemType, mediaStore: model.mediaStore)
                    .frame(maxWidth: DesignSystem.readingColumnMaxWidth)
                    .padding(DesignSystem.Spacing.lg)
                    .frame(maxWidth: .infinity)
            } else if failed {
                ContentUnavailableView("Item Unavailable", systemImage: "questionmark.square.dashed")
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Existing Item")
        .task {
            loaded = try? await model.item(id: itemID)
            failed = loaded == nil
        }
    }
}
