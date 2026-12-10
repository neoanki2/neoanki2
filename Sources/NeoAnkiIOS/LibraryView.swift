import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiSharedUI
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
import UIKit

private func mediaDescriptionPrompt(_ type: FieldType) -> String {
    if type == .audio { return "Audio description (optional)" }
    return "Visual description (optional)"
}
// Mobile direction: calm native lists, prompt-led browsing, deliberate selection,
// focused authoring, and a single blue forward action. Native toolbar sizing is
// retained; reading content stays within a comfortable iPad measure.
struct LibraryView: View {
    @Bindable var model: MobileAppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var scope: DeckScope = .allDecks
    var embedsNavigation = true
    var navigationPath: Binding<NavigationPath>? = nil
    @State private var searchText = ""
    @State private var isAddingItem = false
    @State private var sampleDeckError: String?
    @State private var path = NavigationPath()
    @State private var items: [SavedItemSummary] = []
    @State private var loadGeneration: UInt64 = 0
    @State private var sort: ItemSortOrder = .createdAscending
    @State private var attentionOnly = false
    @State private var selecting = false
    @State private var selection: Set<UUID> = []
    @State private var pendingDeletion: Set<UUID> = []
    @State private var affectedResponseCount = 0
    @State private var showDeleteConfirmation = false
    @State private var errorMessage: String?
    @State private var savedFilters = SavedLibraryFiltersModel()
    @State private var tagRequest: MobileBulkTagRequest?
    @State private var tagUsage: [TagUsage] = []
    @State private var pendingForget: Set<UUID> = []
    @State private var forgetImpact: ItemForgetImpact?
    @State private var showForgetConfirmation = false

    @State private var arrangedItems: [SavedItemSummary] = []
    @State private var itemsRevision = 0

    private struct BrowseArrangement: Equatable {
        let revision: Int
        let sort: ItemSortOrder
        let search: String
        let attentionOnly: Bool

        var usesReadingOrder: Bool { sort == .createdAscending && search.isEmpty && !attentionOnly }
    }

    private var arrangement: BrowseArrangement {
        BrowseArrangement(revision: itemsRevision, sort: sort,
                          search: searchText.trimmingCharacters(in: .whitespacesAndNewlines),
                          attentionOnly: attentionOnly)
    }
    private var visibleItems: [SavedItemSummary] { arrangement.usesReadingOrder ? items : arrangedItems }

    private func arrangeRows(_ request: BrowseArrangement) async {
        guard !request.usesReadingOrder else { return }
        let rows = request.attentionOnly ? items.filter { $0.schedule?.needsAttention == true } : items
        // Field-aware search resolves through the library, off the main actor.
        guard let matched = await model.search(rows, query: LibrarySearchQuery(parsing: request.search)),
              !Task.isCancelled else { return }
        let worker = Task.detached(priority: .userInitiated) {
            ItemBrowsing.arrange(matched, sort: request.sort)
        }
        let arranged = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, request == arrangement else { return }
        arrangedItems = arranged
    }

    private var deckID: UUID? { if case let .deck(id, _) = scope { id } else { nil } }

    var body: some View {
        Group {
            if embedsNavigation { NavigationStack(path: navigationPath ?? $path) { browser.modifier(MobileTabBarVisibility()) } }
            else { browser }
        }
        .sheet(isPresented: $isAddingItem, onDismiss: { Task { await load() } }) {
            AddItemView(model: model, deckID: deckID)
        }
        .task { await load() }
        .task(id: arrangement) { await arrangeRows(arrangement) }
        .onChange(of: model.libraryRevision) { _, _ in
            if model.activeStudy == nil { Task { await load() } }
        }
        .onChange(of: model.activeStudy?.id) { previous, current in
            if previous != nil, current == nil { Task { await load() } }
        }
        .onChange(of: model.route, initial: true) { _, route in
            guard embedsNavigation else { return }
            if case let .itemDetail(id) = route {
                if let navigationPath { navigationPath.wrappedValue = NavigationPath([id]) } else { path = NavigationPath([id]) }
            }
        }
        .confirmationDialog(pendingDeletion.count == 1 ? "Delete this item?" : "Delete these items?",
                            isPresented: $showDeleteConfirmation, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                let ids = pendingDeletion
                Task { await perform { try await model.deleteItems(ids) } }
            }
            Button("Cancel", role: .cancel) { pendingDeletion = [] }
        } message: {
            Text(affectedResponseCount > 0
                 ? "This also permanently deletes \(affectedResponseCount) saved spoken responses."
                 : "This permanently deletes the selected items and their study cards.")
        }
        .confirmationDialog(ItemBatchPresentation.forgetTitle(itemCount: pendingForget.count),
                            isPresented: $showForgetConfirmation, titleVisibility: .visible) {
            Button("Reset to New", role: .destructive) {
                let ids = pendingForget
                Task { await perform { try await model.forgetItems(ids) } }
            }
            .disabled((forgetImpact?.studiedCardCount ?? 0) == 0)
            Button("Cancel", role: .cancel) { pendingForget = [] }
        } message: {
            if let forgetImpact { Text(ItemBatchPresentation.forgetMessage(forgetImpact)) }
        }
        .sheet(item: $tagRequest) { request in
            BulkTagSheet(adding: request.adding, selectionCount: request.ids.count, usage: tagUsage,
                         selectedTags: selectedTags(request.ids)) { tag in
                await perform { try await model.changeTag(tag, adding: request.adding, itemIDs: request.ids) }
            }
        }
        .alert("Could Not Update Library", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorMessage ?? "Please try again.") }
    }

    private var browser: some View {
        List {
            if embedsNavigation {
                Section {
                    if let vocabulary = model.features.personalVocabulary {
                        NavigationLink {
                            KnownWordsView(vocabulary: vocabulary, decks: model.features.vocabularyDecks) {
                                await model.refresh()
                            }
                        } label: {
                            Label("Known Words", systemImage: "text.book.closed")
                        }
                    }
                    NavigationLink { SavedResponsesMobileView(model: model.features.makeSavedResponses()) } label: {
                        Label("Saved Responses", systemImage: "waveform")
                    }
                    if model.supportsItemOrganization {
                        NavigationLink { MobileTagManagementView(model: model) } label: {
                            Label("Tags", systemImage: "tag")
                        }
                        .accessibilityIdentifier("library-manage-tags")
                    }
                }
            }
            if let message = model.organizationMessage {
                Section {
                    HStack {
                        Text(message).font(.subheadline).foregroundStyle(.secondary)
                            .accessibilityIdentifier("library-organization-message")
                        Spacer()
                        if model.lastOrganizationBatch != nil {
                            Button("Undo") { Task { await perform { try await model.undoLastOrganizationBatch() } } }
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("library-undo-batch")
                        }
                        Button("Dismiss", systemImage: "xmark") { model.dismissOrganizationMessage() }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
            }
            if !items.isEmpty {
                Section {
                    HStack(spacing: 12) {
                        LibraryFilterMenu(query: $searchText, options: filterOptions, savedFilters: savedFilters)
                            .frame(minHeight: 44)
                        if LibraryFilterChips.hasChips(searchText) {
                            LibraryFilterChips(query: $searchText)
                        } else {
                            Text("Filter by tag, type, deck, or state")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section {
                if libraryPresentation.showsAddFirstItem {
                    VStack(alignment: .leading, spacing: 16) {
                        Image(systemName: "rectangle.stack.badge.plus").font(.largeTitle).foregroundStyle(.blue).accessibilityHidden(true)
                        Text("Build Your Library").font(.title2.weight(.semibold))
                        Text("Add something you want to remember.")
                        Button { isAddingItem = true } label: { Text("Add First Item").frame(minHeight: 44) }
                            .buttonStyle(.borderedProminent).neoAnkiMobilePrimaryActionTint()
                        if FirstStudyGuide.offersSampleDeck(libraryItemCount: model.allDecksSummary.itemCount) {
                            Button {
                                Task {
                                    do { try await model.trySampleDeck() } catch { sampleDeckError = MobileAppModel.message(for: error) }
                                }
                            } label: { Text("Try a Sample Deck").frame(minHeight: 44) }
                                .buttonStyle(.bordered)
                                .disabled(model.firstStudy.isWorking || model.isStartingStudy)
                                .accessibilityHint("Creates a five-card practice deck you can remove in one step, then starts studying it.")
                                .accessibilityIdentifier("trySampleDeckLibrary")
                            if let sampleDeckError {
                                Label(sampleDeckError, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red)
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 24)
                    .accessibilityIdentifier("emptyLibraryScroll")
                    .listRowBackground(Color.clear)
                } else if visibleItems.isEmpty {
                    ContentUnavailableView(attentionOnly ? "Nothing Needs Attention" : "No Matching Items",
                                           systemImage: attentionOnly ? "checkmark.circle" : "magnifyingglass")
                } else {
                    ForEach(visibleItems) { item in
                        Group {
                            if selecting {
                                Button {
                                    if !selection.insert(item.id).inserted { selection.remove(item.id) }
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: selection.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                        itemRow(item)
                                    }.contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selection.contains(item.id) ? .isSelected : [])
                                .accessibilityIdentifier("library-select-\(item.id)")
                            } else {
                                // A value link records the detail in this tab's path, so
                                // it survives tab switches and rotation.
                                NavigationLink(value: item.id) { itemRow(item) }
                            }
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) { requestDeletion([item.id]) }
                            if item.schedule?.needsAttention == true {
                                Button("Mark OK") { Task { await markOK([item.id]) } }
                            }
                        }
                    }
                }
            } header: { Text(attentionOnly ? "Repeatedly Forgotten" : "Items") }
        }
        .navigationTitle(embedsNavigation ? "Library" : "Browse Items")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color(uiColor: .systemBackground), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .navigationDestination(for: UUID.self) { ItemDetailView(model: model, itemID: $0) }
        .searchable(text: $searchText, prompt: "Search items")
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await load() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Browse Options", systemImage: "line.3.horizontal.decrease") {
                    Picker("Sort", selection: $sort) {
                        Text("Reading Order").tag(ItemSortOrder.createdAscending)
                        Text("Newest First").tag(ItemSortOrder.createdDescending)
                        Text("Due Soonest").tag(ItemSortOrder.dueSoonest)
                        Text("Title").tag(ItemSortOrder.titleAscending)
                    }
                    Toggle("Repeatedly Forgotten", isOn: $attentionOnly)
                    Toggle("Conceal Answers", isOn: $model.concealsAnswers)
                    Button(selecting ? "Done Selecting" : "Select Items") { selecting.toggle(); selection = [] }
                }
            }
            if libraryPresentation.showsAddItemToolbarButton {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add Item", systemImage: "plus") { isAddingItem = true }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                VStack(spacing: 12) {
                    Text("\(selection.count) selected").font(.subheadline)
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(spacing: 8) { selectionActions }
                    } else {
                        HStack(spacing: 12) { selectionActions }
                    }
                }.padding(16).background(.bar)
            }
        }
    }

    @ViewBuilder
    private var selectionActions: some View {
        Menu {
            Button("Unassigned") { move(to: nil) }
            ForEach(model.decks) { deck in Button(deck.name) { move(to: deck.id) } }
        } label: { Label("Move", systemImage: "folder").frame(maxWidth: .infinity, minHeight: 44) }
            .disabled(selection.isEmpty).buttonStyle(.bordered)
        if model.supportsItemOrganization {
            Menu {
                Button("Add Tag…", systemImage: "tag") { requestTag(adding: true) }
                Button("Remove Tag…", systemImage: "tag.slash") { requestTag(adding: false) }
                    .disabled(selectedTags(selection).isEmpty)
                Divider()
                Button("Suspend", systemImage: "pause.circle") {
                    Task { await perform { try await model.setItemsSuspended(selection, isSuspended: true) } }
                }
                Button("Unsuspend", systemImage: "play.circle") {
                    Task { await perform { try await model.setItemsSuspended(selection, isSuspended: false) } }
                }
                Button("Forget…", systemImage: "arrow.counterclockwise") { requestForget(selection) }
                Divider()
                Button("Mark OK", systemImage: "checkmark.circle") { Task { await markOK(selection) } }
            } label: { Label("Organize", systemImage: "square.stack.3d.up").frame(maxWidth: .infinity, minHeight: 44) }
                .disabled(selection.isEmpty).buttonStyle(.bordered)
                .accessibilityIdentifier("library-organize")
        } else {
            Button { Task { await markOK(selection) } } label: { Text("Mark OK").frame(maxWidth: .infinity, minHeight: 44) }
                .disabled(selection.isEmpty).buttonStyle(.bordered)
        }
        Button(role: .destructive) { requestDeletion(selection) } label: { Label("Delete", systemImage: "trash").frame(maxWidth: .infinity, minHeight: 44) }
            .disabled(selection.isEmpty).buttonStyle(.bordered)
    }

    private func itemRow(_ item: SavedItemSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(libraryPresentation.title(for: item)).font(.body.weight(.medium)).lineLimit(3)
            if let subtitle = libraryPresentation.subtitle(for: item) {
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Text(item.itemTypeName + (isSuspended(item) ? " · Suspended" : "")
                 + (item.schedule?.needsAttention == true ? " · Needs attention" : ""))
                .font(.caption).foregroundStyle(.secondary)
            ItemTagsLine(tags: item.tags).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.vertical, 4)
    }
    private var libraryPresentation: MobileLibraryPresentation {
        MobileLibraryPresentation(itemCount: items.count, concealsAnswers: model.concealsAnswers)
    }
    private func isSuspended(_ item: SavedItemSummary) -> Bool {
        guard let schedule = item.schedule, item.cardCount > 0 else { return false }
        return schedule.suspendedCardCount >= item.cardCount
    }
    private var filterOptions: LibraryFilterOptions {
        LibraryFilterOptions(rows: items, itemTypes: model.itemTypes, decks: model.decks)
    }
    private func selectedTags(_ ids: Set<UUID>) -> [String] {
        Array(Set(items.filter { ids.contains($0.id) }.flatMap(\.tags)))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    private func requestTag(adding: Bool) {
        let ids = selection
        Task {
            do { tagUsage = try await model.tagUsage(); tagRequest = MobileBulkTagRequest(adding: adding, ids: ids) }
            catch { errorMessage = MobileAppModel.message(for: error) }
        }
    }
    private func requestForget(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        pendingForget = ids
        Task {
            do { forgetImpact = try await model.forgetImpact(ids); showForgetConfirmation = true }
            catch { errorMessage = MobileAppModel.message(for: error) }
        }
    }
    private func load() async {
        loadGeneration &+= 1
        let generation = loadGeneration
        let requestedScope = scope
        do {
            let rows = try await model.loadBrowse(scope: requestedScope)
            guard generation == loadGeneration, requestedScope == scope else { return }
            if items != rows {
                items = rows
                itemsRevision &+= 1
            }
        } catch {
            if generation == loadGeneration { errorMessage = MobileAppModel.message(for: error) }
        }
    }
    private func perform(_ action: () async throws -> Void) async {
        do { try await action(); selection = []; await load() }
        catch { errorMessage = MobileAppModel.message(for: error) }
    }
    private func move(to deck: UUID?) { Task { await perform { try await model.moveItems(selection, to: deck, rows: items) } } }
    private func markOK(_ ids: Set<UUID>) async {
        await perform { try await model.acknowledgeRepeatedLapses(itemIDs: ids) }
    }
    private func requestDeletion(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        pendingDeletion = ids
        Task {
            do { affectedResponseCount = try await model.studyResponseCount(itemIDs: ids); showDeleteConfirmation = true }
            catch { errorMessage = MobileAppModel.message(for: error) }
        }
    }
}

private struct MobileBulkTagRequest: Identifiable {
    let id = UUID()
    let adding: Bool
    let ids: Set<UUID>
}

private struct MobileTagManagementView: View {
    @Bindable var model: MobileAppModel

    var body: some View {
        TagManagementView(
            load: { try await model.tagUsage() },
            rename: { source, destination in
                try await model.renameTag(source, to: destination)
                return model.organizationMessage ?? ""
            },
            remove: { tag in
                try await model.removeTag(tag)
                return model.organizationMessage ?? ""
            },
            undo: {
                try await model.undoLastOrganizationBatch()
                return model.organizationMessage ?? ""
            }
        )
    }
}

struct AddItemView: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: UUID?
    @Bindable var model: MobileAppModel
    @State private var confirmsDiscard = false
    @State private var typeChoices: [ItemType] = []
    @State private var showTypeChooser = false
    @State private var pendingTypeID: UUID?
    @State private var confirmsTypeChange = false
    @State private var pendingDeckID: UUID?
    @State private var confirmsDeckChange = false
    @State private var deckRequestGeneration = 0
    @State private var typeLoadGeneration = 0
    @State private var selectedTypeID: UUID?
    @State private var selectedDeckID: UUID?
    @State private var values: [UUID: String] = [:]
    @State private var richValues: [UUID: [Span]] = [:]
    @State private var mediaValues: [UUID: MediaRef] = [:]
    @State private var mediaDescriptions: [UUID: String] = [:]
    @State private var occlusionDraftReferences: [MediaRef] = []
    @State private var occlusions: [UUID: ImageOcclusionContent] = [:]
    @State private var clozeBlanks: [UUID: [ClozeSpan]] = [:]
    @State private var selectedMediaField: FieldDef?
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var isImportingMediaFile = false
    @State private var isCapturingMedia = false
    @State private var isPreparingMedia = false
    @State private var processingAttachments = 0
    @State private var isEditorActive = true
    @State private var mediaImportTask: Task<Void, Never>?
    @State private var isSaving = false
    @State private var errorMessage: String?

    private func closeEditor() {
        isEditorActive = false
        mediaImportTask?.cancel()
        let refs = occlusionDraftReferences + occlusions.values.map(\.image)
        Task { for ref in refs { try? await model.mediaStore?.discardDraftReference(ref) } }
        dismiss()
    }

    @State private var listRows: [UUID: [ItemListRow]] = [:]
    @State private var tags: [String] = []
    @State private var tagUsage: [TagUsage] = []
    @State private var duplicates: [ItemDuplicateMatch] = []

    private func completeDraft(for itemType: ItemType) throws -> [FieldValue] {
        var snapshot = ItemEditorState.empty(for: itemType)
        snapshot.listRows = listRows
        snapshot.fieldText = values
        snapshot.fieldMedia = mediaValues
        snapshot.fieldMediaAltText = mediaDescriptions
        snapshot.fieldClozeBlanks = clozeBlanks
        snapshot.fieldOcclusions = occlusions
        for field in itemType.fields {
            if field.type == .text {
                let input = values[field.id] ?? ""
                snapshot.fieldSpans[field.id] = input.isEmpty ? [] : [Span(input)]
            } else if field.type == .richText {
                snapshot.fieldSpans[field.id] = richValues[field.id]
            } else if field.type == .number, let raw = values[field.id], !raw.isEmpty {
                let formatter = NumberFormatter()
                formatter.locale = .current
                formatter.numberStyle = .decimal
                guard let number = formatter.number(from: raw) else { throw ItemDraftError.invalidNumber(field.name) }
                snapshot.fieldText[field.id] = String(number.doubleValue)
            }
        }
        return try ItemEditorState.fields(from: snapshot, itemType: itemType)
    }

    /// The draft this item would save, used only to look for duplicates.
    private var duplicateDraft: Item? {
        guard let selectedType, let fields = try? completeDraft(for: selectedType) else { return nil }
        let item = Item(id: selectedType.id, itemTypeID: selectedType.id, fields: fields)
        return ItemSearchIndexEntry.firstFieldKey(of: item, in: selectedType) == nil ? nil : item
    }

    private var hasChanges: Bool {
        !tags.isEmpty || listRows.values.contains { !$0.isEmpty } || !occlusions.isEmpty || values.values.contains { !$0.isEmpty } || !richValues.isEmpty || !mediaValues.isEmpty || !clozeBlanks.isEmpty || mediaDescriptions.values.contains { !$0.isEmpty }
    }

    private var selectedType: ItemType? {
        model.itemTypes.first(where: { $0.id == selectedTypeID }) ?? typeChoices.first(where: { $0.id == selectedTypeID })
    }

    init(model: MobileAppModel, deckID: UUID? = nil) {
        self.model = model
        _selectedDeckID = State(initialValue: deckID)
        _selectedTypeID = State(initialValue: nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        Picker("Deck", selection: deckBinding) {
                            Text("Unassigned").tag(Optional<UUID>.none)
                            ForEach(model.decks) { Text($0.name).tag(Optional($0.id)) }
                        }.accessibilityIdentifier("add-card-deck")
                        Picker("Item type", selection: typeBinding) {
                            Text("Choose a type").tag(Optional<UUID>.none)
                            ForEach(typeChoices) { Text($0.name).tag(Optional($0.id)) }
                        }.accessibilityIdentifier("add-card-type")
                        .disabled(isPreparingMedia || processingAttachments > 0)
                        Button("Use another type…") { showTypeChooser = true }
                            .disabled(isPreparingMedia || processingAttachments > 0)
                    }

                    if let selectedType {
                        Section("Content") {
                            ForEach(ContextExamplePreset.authoringFields(in: selectedType)) { field in
                                MobileItemFieldRow(field: field) {
                                    fieldEditor(field)
                                    if let issue = validationIssue(field) {
                                        Label(issue, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red)
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                        }
                        if selectedType.templates.contains(where: { $0.cardCreation != nil }),
                           let fields = try? completeDraft(for: selectedType) {
                            Section("Card changes") {
                                let candidate = Item(id: selectedType.id, itemTypeID: selectedType.id, fields: fields, deckID: selectedDeckID)
                                CardCreationChangesView(preview: CardCreationSummary.preview(candidate, type: selectedType))
                                ItemGeneratedCardPreview(item: candidate, type: selectedType, mediaStore: model.mediaStore)
                            }
                        }
                        ForEach(selectedType.lists.filter { $0.sharedRows == nil }) { list in
                            Section(list.name) {
                                ItemListRowsEditor(list: VocabularySet.authoringList(list, in: selectedType), rows: Binding(
                                    get: { listRows[list.id, default: []] },
                                    set: { listRows[list.id] = $0 }
                                ), richTextEditor: RichSpanTextEditor.listCell)
                            }
                        }
                        if !duplicates.isEmpty {
                            Section {
                                PossibleDuplicateNotice(matches: duplicates) { match in
                                    ItemDetailView(model: model, itemID: match.id)
                                }
                            }
                        }
                        Section("Tags") { ItemTagsEditor(tags: $tags, usage: tagUsage) }
                    }
                }
            }
            .disabled(isPreparingMedia)
            .environment(\.attachmentProcessing, isPreparingMedia || processingAttachments > 0)
            .onPreferenceChange(AttachmentProcessingPreferenceKey.self) { processingAttachments = $0 }
            .onAppear { isEditorActive = true }
            .task { await loadChoices() }
            .task { tagUsage = (try? await model.tagUsage()) ?? [] }
            .task(id: duplicateDraft) {
                // One indexed lookup; a newer keystroke cancels it.
                guard let draft = duplicateDraft else { duplicates = []; return }
                let found = await model.possibleDuplicates(of: draft)
                if !Task.isCancelled { duplicates = found }
            }
            .sheet(isPresented: $showTypeChooser) {
                ItemTypeChooserView(model: model.features.makeTypeChooser(deckID: selectedDeckID)) { type in
                    await model.refresh()
                    await loadChoices(resolve: false)
                    typeBinding.wrappedValue = type.id
                }
            }
            .confirmationDialog("Change type and clear entered content?", isPresented: $confirmsTypeChange, titleVisibility: .visible) {
                Button("Change Item Type", role: .destructive) { clearFields(); selectedTypeID = pendingTypeID }
                Button("Keep Current Type", role: .cancel) {}
            }
            .confirmationDialog("Use this type in the new deck?", isPresented: $confirmsDeckChange, titleVisibility: .visible) {
                if pendingDeckID != nil {
                    Button("Attach Type and Keep Content") {
                        Task {
                            do {
                                if let id = selectedTypeID, let deck = pendingDeckID { try await model.attachType(id: id, to: deck) }
                                selectedDeckID = pendingDeckID; await loadChoices(resolve: false)
                            } catch { errorMessage = error.localizedDescription }
                        }
                    }
                }
                Button("Clear Content and Change Deck", role: .destructive) {
                    clearFields(); selectedDeckID = pendingDeckID; Task { await loadChoices() }
                }
                Button("Keep Original Deck", role: .cancel) {}
            } message: { Text("The current type is not available in that deck. Your entered content has been kept.") }
            .onDisappear { isEditorActive = false; mediaImportTask?.cancel() }
            .navigationTitle("New Item")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        focusedField = nil
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                        .accessibilityIdentifier("add-card-keyboard-done")
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if hasChanges { confirmsDiscard = true } else { closeEditor() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                            .accessibilityLabel("Saving item")
                    } else {
                        Button("Save") { save() }
                            .accessibilityIdentifier("add-card-save")
                            .disabled(!canSave || isPreparingMedia || processingAttachments > 0)
                    }
                }
            }
            .interactiveDismissDisabled(hasChanges)
            .confirmationDialog("Discard this item?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { closeEditor() }
                Button("Keep Editing", role: .cancel) {}
            }
            .alert("Could Not Save Item", isPresented: errorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "Please check the card and try again.")
            }
            .onChange(of: selectedPhoto) { _, item in
                guard let item, let field = selectedMediaField else { return }
                mediaImportTask?.cancel()
                mediaImportTask = Task { await ingest(item, for: field) }
            }
            .fileImporter(isPresented: $isImportingMediaFile, allowedContentTypes: allowedMediaTypes) { result in
                guard let field = selectedMediaField else { return }
                mediaImportTask?.cancel()
                mediaImportTask = Task { await ingestFile(result, for: field) }
            }
            .sheet(isPresented: $isCapturingMedia) {
                if let field = selectedMediaField {
                    MobileCameraPicker(allowsVideo: field.type == .video) { result in
                        isCapturingMedia = false
                        mediaImportTask?.cancel()
                        mediaImportTask = Task { await ingestCapture(result, for: field) }
                    }
                    .ignoresSafeArea()
                }
            }
        }
    }

    @ViewBuilder
    private func fieldEditor(_ field: FieldDef) -> some View {
        let photoTitle = mediaValues[field.id] == nil ? "Photos" : "Replace from Photos"
        switch field.type {
        case .checkbox:
            Toggle(field.name, isOn: Binding(
                get: { values[field.id] == "true" },
                set: { values[field.id] = String($0) }
            ))
        case .studyExercise:
            StudyExerciseFieldEditor(label: field.name, text: valueBinding(for: field.id),
                                     defaultMode: selectedType?.preferredStudyExerciseMode ?? .target)
        case .number:
            TextField("Enter \(field.name.lowercased())", text: valueBinding(for: field.id))
                .keyboardType(.decimalPad)
                .focused($focusedField, equals: field.id)
        case .richText:
            RichSpanTextEditor(spans: Binding(
                get: { richValues[field.id] ?? [] },
                set: { richValues[field.id] = $0 }
            ))
            .modifier(MobileTextEditorHeight())
        case .audio, .image, .gif, .video:
            VStack(alignment: .leading, spacing: 8) {
                TextField(mediaDescriptionPrompt(field.type), text: Binding(
                    get: { mediaDescriptions[field.id] ?? "" },
                    set: { description in
                        mediaDescriptions[field.id] = description
                        if var reference = mediaValues[field.id] {
                            reference.altText = description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : description
                            mediaValues[field.id] = reference
                        }
                    }
                ), axis: .vertical)
                .accessibilityIdentifier("add-card-description-\(field.name.lowercased())")
                .focused($focusedField, equals: field.id)
                if field.type != .audio {
                    PhotosPicker(selection: Binding(
                        get: { selectedPhoto },
                        set: { selectedMediaField = field; selectedPhoto = $0 }
                    ), matching: field.type == .image || field.type == .gif ? .images : .videos) {
                        Label(photoTitle, systemImage: "photo.on.rectangle")
                            .frame(minHeight: 44)
                    }
                    .disabled(processingAttachments > 0)
                }
                if field.type == .image {
                    ImageAttachmentPasteButton { result in
                        do { try await ingestData(try result.get().data, for: field) }
                        catch { errorMessage = MobileAppModel.message(for: error) }
                    }
                    .disabled(isPreparingMedia || model.mediaStore == nil)
                    .accessibilityIdentifier("image-paste-\(field.name.lowercased())")
                }
                if isPreparingMedia { ProgressView("Preparing attachment…") }
                MobileAdaptiveActionGroup {
                    Button {
                        selectedMediaField = field
                        isImportingMediaFile = true
                    } label: { Label("Files", systemImage: "folder").frame(minHeight: 44) }
                    if field.type == .image || field.type == .video {
                        Button {
                            selectedMediaField = field
                            isCapturingMedia = true
                        } label: { Label("Camera", systemImage: "camera").frame(minHeight: 44) }
                        .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
                    }
                }
                .disabled(processingAttachments > 0)
                if mediaValues[field.id] != nil {
                    if [.image, .gif].contains(field.type), let reference = mediaValues[field.id] {
                        MobileContentValueView(value: .media(reference), mediaStore: model.mediaStore, isAnswerRevealed: true)
                            .frame(maxHeight: 160)
                            .accessibilityIdentifier("add-card-preview-\(field.name.lowercased())")
                    }
                    Label("Media ready", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(role: .destructive) { mediaValues[field.id] = nil } label: { Text("Remove Media").frame(minHeight: 44) }
                        .disabled(processingAttachments > 0)
                }
            }
        case .imageOcclusion:
            ImageOcclusionFieldEditor(label: field.name, content: Binding(get: { occlusions[field.id] }, set: { value in
                if let value { occlusionDraftReferences.append(value.image) }
                occlusions[field.id] = value
            }), mediaStore: model.mediaStore)
        case .cloze:
            ClozeSelectionEditor(text: valueBinding(for: field.id), blanks: Binding(
                get: { clozeBlanks[field.id] ?? [] },
                set: { clozeBlanks[field.id] = $0 }
            ))
        case .text:
            TextField("Enter \(field.name.lowercased())", text: valueBinding(for: field.id), axis: .vertical)
                .accessibilityIdentifier("add-card-field-\(field.name.lowercased())")
                .focused($focusedField, equals: field.id)
                .lineLimit(2...6)
        }
    }

    private func validationIssue(_ field: FieldDef) -> String? {
        let value = (values[field.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if field.type == .imageOcclusion, let content = occlusions[field.id] {
            do { try ImageOcclusionValidation.validate(content) } catch { return error.localizedDescription }
        }
        if field.type == .number, !value.isEmpty {
            let formatter = NumberFormatter(); formatter.locale = .current; formatter.numberStyle = .decimal
            if formatter.number(from: value) == nil { return "Enter a valid number." }
        }
        return nil
    }

    private var canSave: Bool {
        guard let selectedType else { return false }
        var text = values
        for (id, spans) in richValues { text[id] = spans.map(\.text).joined() }
        return selectedType.fields.allSatisfy { validationIssue($0) == nil }
            && ItemDraftValidation.canSave(
                ItemDraftContent(text: text, media: mediaValues, mediaDescriptions: mediaDescriptions, clozeBlanks: clozeBlanks, occlusions: occlusions),
                itemType: selectedType
            )
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private func valueBinding(for fieldID: UUID) -> Binding<String> {
        Binding(
            get: { values[fieldID] ?? "" },
            set: { values[fieldID] = $0 }
        )
    }

    private var typeBinding: Binding<UUID?> {
        Binding(get: { selectedTypeID }, set: { id in
            guard id != selectedTypeID else { return }
            if hasChanges { pendingTypeID = id; confirmsTypeChange = true }
            else { clearFields(); selectedTypeID = id }
        })
    }
    private var deckBinding: Binding<UUID?> {
        Binding(get: { selectedDeckID }, set: { id in
            guard id != selectedDeckID, !isSaving, !isPreparingMedia, processingAttachments == 0 else { return }
            deckRequestGeneration += 1
            let generation = deckRequestGeneration
            Task {
                do {
                    let choices = try await model.authoringChoices(for: id)
                    guard generation == deckRequestGeneration, !isSaving else { return }
                    if hasChanges, let selectedTypeID, !choices.itemTypes.contains(where: { $0.id == selectedTypeID }) {
                        pendingDeckID = id; confirmsDeckChange = true
                    } else { selectedDeckID = id; await loadChoices(resolve: !hasChanges) }
                } catch { errorMessage = error.localizedDescription }
            }
        })
    }
    private func clearFields() {
        listRows = [:]
        values = [:]; richValues = [:]; mediaValues = [:]; mediaDescriptions = [:]; occlusions = [:]; clozeBlanks = [:]
    }
    private func loadChoices(resolve: Bool = true) async {
        typeLoadGeneration += 1
        let generation = typeLoadGeneration
        let deckID = selectedDeckID
        do {
            let choices = try await model.authoringChoices(for: deckID)
            let libraryID = try await model.libraryIdentity()
            guard generation == typeLoadGeneration, deckID == selectedDeckID else { return }
            typeChoices = choices.itemTypes
            if resolve {
                let remembered = UserDefaults.standard.string(forKey: "authoring.type.\(libraryID).\(deckID?.uuidString ?? "unassigned")").flatMap(UUID.init(uuidString:))
                selectedTypeID = remembered.flatMap { id in choices.itemTypes.contains { $0.id == id } ? id : nil } ?? choices.automaticItemTypeID
            }
        } catch { if generation == typeLoadGeneration { errorMessage = error.localizedDescription } }
    }

    private func save() {
        guard !isPreparingMedia, processingAttachments == 0, let selectedType else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                let fields = try completeDraft(for: selectedType)
                let content = Dictionary(uniqueKeysWithValues: fields.map { ($0.fieldID, $0.value) })
                let libraryID = try await model.libraryIdentity()
                try await model.createItem(itemType: selectedType, deckID: selectedDeckID, values: content, tags: tags)
                UserDefaults.standard.set(selectedType.id.uuidString, forKey: "authoring.type.\(libraryID).\(selectedDeckID?.uuidString ?? "unassigned")")
                closeEditor()
            } catch {
                errorMessage = MobileAppModel.message(for: error)
            }
        }
    }

    private func ingest(_ item: PhotosPickerItem, for field: FieldDef) async {
        guard !isPreparingMedia, isEditorActive else { return }
        isPreparingMedia = true
        defer { isPreparingMedia = false; selectedPhoto = nil }
        do {
            if field.type == .image {
                guard let image = try await item.loadTransferable(type: ImportedAttachmentImage.self) else { throw MediaError.readFailed }
                try await ingestData(image.image.data, for: field)
            } else if let data = try await item.loadTransferable(type: Data.self) {
                try await ingestData(data, for: field)
            }
        } catch { if isEditorActive && !Task.isCancelled { errorMessage = MobileAppModel.message(for: error) } }
    }

    private var allowedMediaTypes: [UTType] {
        guard let field = selectedMediaField else { return [.data] }
        return switch field.type {
        case .audio: [.audio]
        case .image: [.image]
        case .gif: [.gif]
        case .video: [.movie]
        default: [.data]
        }
    }

    private func ingestFile(_ result: Result<URL, Error>, for field: FieldDef) async {
        guard !isPreparingMedia, isEditorActive else { return }
        isPreparingMedia = true
        defer { isPreparingMedia = false }
        do {
            let url = try result.get()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if field.type == .image {
                let image = try await AttachmentImagePreparer.prepare(url: url)
                try await ingestData(image.data, for: field)
            } else {
                try await ingestData(Data(contentsOf: url, options: [.mappedIfSafe]), for: field)
            }
        } catch { if isEditorActive, !Task.isCancelled, (error as NSError).code != CocoaError.userCancelled.rawValue { errorMessage = MobileAppModel.message(for: error) } }
    }

    private func ingestCapture(_ result: Result<MobileCameraCapture, Error>, for field: FieldDef) async {
        defer {
            if case let .success(capture) = result, let url = capture.temporaryURL { try? FileManager.default.removeItem(at: url) }
        }
        guard !isPreparingMedia, isEditorActive else { return }
        isPreparingMedia = true
        defer { isPreparingMedia = false }
        do {
            let capture = try result.get()
            try await ingestData(capture.data, for: field)
        } catch { if isEditorActive, !Task.isCancelled, (error as NSError).code != CocoaError.userCancelled.rawValue { errorMessage = MobileAppModel.message(for: error) } }
    }

    private func ingestData(_ data: Data, for field: FieldDef) async throws {
        let kind: MediaKind = switch field.type { case .audio: .audio; case .image: .image; case .gif: .gif; case .video: .video; default: .image }
        guard isEditorActive, !Task.isCancelled else { return }
        var reference = try await model.reserveMedia(data: data, kind: kind, altText: mediaDescriptions[field.id] ?? "")
        guard isEditorActive, !Task.isCancelled else { try? await model.mediaStore?.discardDraftReference(reference); return }
        let description = (mediaDescriptions[field.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        reference.altText = description.isEmpty ? nil : description
        mediaValues[field.id] = reference
    }
}

private struct MobileCameraCapture {
    let data: Data
    let temporaryURL: URL?
}

private struct MobileCameraPicker: UIViewControllerRepresentable {
    let allowsVideo: Bool
    let completion: (Result<MobileCameraCapture, Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = allowsVideo ? [UTType.movie.identifier] : [UTType.image.identifier]
        picker.videoQuality = .typeHigh
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let completion: (Result<MobileCameraCapture, Error>) -> Void
        private var encodingTask: Task<Void, Never>?
        init(completion: @escaping (Result<MobileCameraCapture, Error>) -> Void) { self.completion = completion }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            encodingTask?.cancel()
            completion(.failure(CocoaError(.userCancelled)))
        }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                encodingTask?.cancel()
                encodingTask = Task {
                    let data = await Task.detached(priority: .userInitiated) { image.jpegData(compressionQuality: 0.92) }.value
                    guard !Task.isCancelled else { return }
                    if let data { completion(.success(MobileCameraCapture(data: data, temporaryURL: nil))) }
                    else { completion(.failure(MediaError.readFailed)) }
                }
            } else if let url = info[.mediaURL] as? URL {
                do { completion(.success(MobileCameraCapture(data: try Data(contentsOf: url, options: [.mappedIfSafe]), temporaryURL: url))) }
                catch { completion(.failure(error)) }
            } else {
                completion(.failure(CocoaError(.fileReadUnknown)))
            }
        }
    }
}

private struct ItemDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: MobileAppModel
    let itemID: UUID
    @State private var loaded: (item: Item, itemType: ItemType)?
    @State private var cardMaturityDetails: [CardMaturityDetail] = []
    @State private var maturityIssue: String?
    @State private var errorMessage: String?
    @State private var isEditing = false
    @State private var confirmsDelete = false
    @State private var affectedResponseCount = 0
    @State private var deletionError: String?

    var body: some View {
        Group {
            if let loaded {
                List {
                    ForEach(ContextExamplePreset.authoringFields(in: loaded.itemType)) { field in
                        if let value = loaded.item.value(for: field.id), !value.isEmpty {
                            Section(field.name) {
                                MobileContentValueView(
                                    value: value,
                                    mediaStore: model.mediaStore,
                                    isAnswerRevealed: true
                                )
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .multilineTextAlignment(.leading)
                            }
                        }
                    }
                    if let maturityIssue { Section("Card maturity") { Text(maturityIssue) } }
                    if !cardMaturityDetails.isEmpty {
                        Section("Card maturity") {
                            ForEach(cardMaturityDetails) { detail in
                                LabeledContent(
                                    cardMaturityName(detail, itemType: loaded.itemType),
                                    value: detail.status.displayName
                                )
                            }
                        }
                    }
                }
                .navigationTitle(loaded.itemType.name)
                .toolbar {
                    Button("Edit") { isEditing = true }
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        Task {
                            do { affectedResponseCount = try await model.studyResponseCount(itemIDs: [itemID]); confirmsDelete = true }
                            catch { deletionError = MobileAppModel.message(for: error) }
                        }
                    }
                }
            } else if let errorMessage {
                ContentUnavailableView(
                    "Could Not Load Item",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
            } else {
                ProgressView("Loading item…")
            }
        }
        .task {
            do {
                loaded = try await model.item(id: itemID)
                await loadMaturity()
                if loaded == nil { errorMessage = "This item no longer exists." }
            } catch {
                errorMessage = MobileAppModel.message(for: error)
            }
        }
        .sheet(isPresented: $isEditing) {
            if let loaded {
                if let context = GeneratedDeckEditorContext(item: loaded.item, itemType: loaded.itemType,
                    deckName: model.decks.first(where: { $0.id == loaded.item.deckID })?.name) {
                    GeneratedDeckEditorView(editing: model.features.generatedDeckEditing, context: context,
                        onSaved: {
                            isEditing = false
                            Task { await reloadAfterSourceEditing() }
                        }, onCancel: { isEditing = false })
                } else {
                    ItemEditMobileView(model: model, loaded: loaded) { self.loaded = $0 }
                }
            }
        }
        .confirmationDialog("Delete this item?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task {
                    do { try await model.deleteItems([itemID]); dismiss() }
                    catch { deletionError = MobileAppModel.message(for: error) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(affectedResponseCount > 0 ? "This also permanently deletes \(affectedResponseCount) saved spoken responses." : "This permanently deletes the item and its study cards.")
        }
        .alert("Could Not Delete Item", isPresented: Binding(get: { deletionError != nil }, set: { if !$0 { deletionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(deletionError ?? "Please try again.") }
    }

    private func loadMaturity() async {
        do {
            cardMaturityDetails = try await model.cardMaturityDetails(itemID: itemID)
            maturityIssue = nil
        } catch {
            maturityIssue = "Maturity is unavailable. " + error.localizedDescription
        }
    }

    private func reloadAfterSourceEditing() async {
        await model.refresh()
        do {
            // Reconciliation can replace the selected unit. Return to its scoped
            // browser rather than leaving a detail for a retired item mounted.
            guard let updated = try await model.item(id: itemID) else { dismiss(); return }
            loaded = updated
            await loadMaturity()
        } catch {
            loaded = nil
            errorMessage = MobileAppModel.message(for: error)
        }
    }

    private func cardMaturityName(_ detail: CardMaturityDetail, itemType: ItemType) -> String {
        let setup = itemType.templates.first(where: { $0.id == detail.templateID })?.name ?? "Card"
        if let group = detail.occlusionGroup { return "\(setup) · region group \(group)" }
        if let group = detail.clozeGroup { return "\(setup) · blank \(group)" }
        return setup
    }
}

struct MobileAdaptiveActionGroup<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder var content: () -> Content

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        layout { content() }
    }
}

private struct MobileItemFieldRow<Editor: View>: View {
    let field: FieldDef
    @ViewBuilder var editor: () -> Editor
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(field.name).font(.subheadline.weight(.medium))
                if field.isRequired { Text("Required").font(.caption).foregroundStyle(.secondary) }
            }
            editor()
        }.padding(.vertical, 4)
            .buttonStyle(.borderless)
    }
}

struct ItemEditMobileView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: MobileAppModel
    @State private var draft: ItemEditorDraft
    let itemType: ItemType
    let onSaved: ((item: Item, itemType: ItemType)) -> Void
    @State private var errorMessage: String?
    @State private var saveOperation = EditorSaveOperation()
    private var isSaving: Bool { saveOperation.isSaving }
    @State private var selectedMediaField: FieldDef?
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var isImportingMediaFile = false
    @State private var isCapturingMedia = false
    @State private var isPreparingMedia = false
    @State private var processingAttachments = 0
    @State private var isEditorActive = true
    @State private var mediaImportTask: Task<Void, Never>?
    @State private var confirmsCardRetirement = false
    @State private var confirmsDiscard = false
    @State private var occlusionDraftReferences: [MediaRef] = []
    @State private var tagUsage: [TagUsage] = []

    init(model: MobileAppModel, loaded: (item: Item, itemType: ItemType), onSaved: @escaping ((item: Item, itemType: ItemType)) -> Void) {
        self.model = model
        _draft = State(initialValue: ItemEditorDraft(item: loaded.item, itemType: loaded.itemType))
        itemType = loaded.itemType
        self.onSaved = onSaved
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Deck") {
                    Picker("Deck", selection: $draft.deckID) {
                        Text("Unassigned").tag(Optional<UUID>.none)
                        ForEach(model.decks) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                Section("Content") {
                    ForEach(ContextExamplePreset.authoringFields(in: itemType)) { field in
                        MobileItemFieldRow(field: field) {
                            editor(field)
                            if let issue = fieldIssue(field) {
                                Label(issue, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red)
                            }
                        }
                    }
                }
                ForEach(itemType.lists.filter { $0.sharedRows == nil }) { list in
                    Section(list.name) {
                        ItemListRowsEditor(list: VocabularySet.authoringList(list, in: itemType), rows: Binding(
                            get: { draft.snapshot.listRows[list.id, default: []] },
                            set: { set(.rows($0), list.id) }
                        ), richTextEditor: RichSpanTextEditor.listCell)
                    }
                }
                Section("Tags") { ItemTagsEditor(tags: $draft.snapshot.tags, usage: tagUsage) }
                if let cardPreview, let candidate = try? draft.item() {
                    Section("Card changes") {
                        CardCreationChangesView(preview: cardPreview)
                        ItemGeneratedCardPreview(item: candidate, type: itemType, mediaStore: model.mediaStore)
                    }
                } else if let editCardChanges {
                    // Ordinary edits explain each card they add or retire before Save.
                    Section("Card changes") { CardCreationChangesView(preview: editCardChanges) }
                }
                VocabularyAuthoringEntry(features: model.features, deckID: draft.deckID, fields: ContextExamplePreset.authoringFields(in: itemType),
                    text: { id in
                        switch draft.value(for: id) {
                        case let .text(value, _), let .cloze(value, _): value
                        case let .rich(spans): spans.map(\.text).joined()
                        default: ""
                        }
                    }, onSaved: { await model.authoringDidCommit() })
            }
            .disabled(isPreparingMedia || isSaving)
            .environment(\.attachmentProcessing, isPreparingMedia || processingAttachments > 0)
            .onPreferenceChange(AttachmentProcessingPreferenceKey.self) { processingAttachments = $0 }
            .onAppear { isEditorActive = true }
            .onDisappear { isEditorActive = false; mediaImportTask?.cancel() }
            .task { tagUsage = (try? await model.tagUsage()) ?? [] }
            .navigationTitle("Edit Item").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if draft.hasChanges { confirmsDiscard = true } else { closeEditor() } }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        if (cardPreview?.retired ?? 0) > 0 { confirmsCardRetirement = true }
                        else { Task { await save() } }
                    } label: {
                        if isSaving { ProgressView().accessibilityLabel("Saving changes") }
                        else { Text("Save") }
                    }
                    .disabled(isSaving || isPreparingMedia || processingAttachments > 0 || itemType.fields.contains { fieldIssue($0) != nil })
                }
            }
            .interactiveDismissDisabled(isSaving || draft.hasChanges)
            .alert("Could Not Save", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "Please try again.") }
            .confirmationDialog("Save card changes?", isPresented: $confirmsCardRetirement, titleVisibility: .visible) {
                Button("Save Changes", role: .destructive) { Task { await save() } }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                if let cardPreview { Text(CardCreationSummary.message(for: cardPreview)) }
            }
            .confirmationDialog("Discard changes?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { closeEditor() }
                Button("Keep Editing", role: .cancel) {}
            }
            .onChange(of: selectedPhoto) { _, selection in
                guard let selection, let field = selectedMediaField else { return }
                mediaImportTask?.cancel()
                mediaImportTask = Task { await ingest(selection, for: field) }
            }
            .fileImporter(isPresented: $isImportingMediaFile, allowedContentTypes: allowedMediaTypes) { result in
                guard let field = selectedMediaField else { return }
                mediaImportTask?.cancel()
                mediaImportTask = Task { await ingestFile(result, for: field) }
            }
            .sheet(isPresented: $isCapturingMedia) {
                if let field = selectedMediaField {
                    MobileCameraPicker(allowsVideo: field.type == .video) { result in
                        isCapturingMedia = false
                        mediaImportTask?.cancel()
                        mediaImportTask = Task { await ingestCapture(result, for: field) }
                    }
                    .ignoresSafeArea()
                }
            }
        }
    }

    @ViewBuilder private func editor(_ field: FieldDef) -> some View {
        let value = draft.value(for: field.id)
        let photoTitle = mediaReference(field.id) == nil ? "Photos" : "Replace from Photos"
        switch field.type {
        case .richText:
            let spans: [Span] = if case let .rich(value) = value { value } else { [] }
            RichSpanTextEditor(spans: Binding(get: { spansFor(field.id) ?? spans }, set: { set(.rich($0), field.id) }))
                .modifier(MobileTextEditorHeight())
        case .imageOcclusion:
            ImageOcclusionFieldEditor(label: field.name, content: Binding(get: {
                if case let .imageOcclusion(content) = draft.value(for: field.id) { return content }
                return nil
            }, set: { set($0.map(ContentValue.imageOcclusion) ?? .empty, field.id) }), mediaStore: model.mediaStore)
        case .cloze:
            let text = textFor(field.id) ?? ""
            let blanks: [ClozeSpan] = clozeFor(field.id) ?? []
            ClozeSelectionEditor(text: Binding(get: { textFor(field.id) ?? text }, set: { draft.setText($0, for: field.id); saveOperation.beginEditing() }), blanks: Binding(get: { clozeFor(field.id) ?? blanks }, set: { set(.cloze(textFor(field.id) ?? text, blanks: $0), field.id) }))
        case .audio, .image, .gif, .video:
            VStack(alignment: .leading, spacing: 8) {
                TextField(mediaDescriptionPrompt(field.type), text: Binding(
                    get: { draft.snapshot.fieldMediaAltText[field.id] ?? "" },
                    set: { description in
                        draft.snapshot.fieldMediaAltText[field.id] = description
                        if case .media(var reference) = draft.value(for: field.id) {
                            reference.altText = description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : description
                            set(.media(reference), field.id)
                        }
                    }
                ), axis: .vertical)
                .accessibilityIdentifier("edit-card-description-\(field.name.lowercased())")
                if field.type != .audio {
                    PhotosPicker(selection: Binding(
                        get: { selectedPhoto },
                        set: { selectedMediaField = field; selectedPhoto = $0 }
                    ), matching: field.type == .image || field.type == .gif ? .images : .videos) {
                        Label(photoTitle, systemImage: "photo.on.rectangle")
                            .frame(minHeight: 44)
                    }
                    .disabled(processingAttachments > 0)
                }
                if field.type == .image {
                    ImageAttachmentPasteButton { result in
                        do { try await ingestData(try result.get().data, for: field) }
                        catch { errorMessage = MobileAppModel.message(for: error) }
                    }
                    .disabled(isPreparingMedia || model.mediaStore == nil)
                    .accessibilityIdentifier("image-paste-\(field.name.lowercased())")
                }
                if isPreparingMedia { ProgressView("Preparing attachment…") }
                MobileAdaptiveActionGroup {
                    Button { selectedMediaField = field; isImportingMediaFile = true } label: { Label("Files", systemImage: "folder").frame(minHeight: 44) }
                    if field.type == .image || field.type == .video {
                        Button { selectedMediaField = field; isCapturingMedia = true } label: { Label("Camera", systemImage: "camera").frame(minHeight: 44) }
                            .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
                    }
                }
                .disabled(processingAttachments > 0)
                if mediaReference(field.id) != nil {
                    if [.image, .gif].contains(field.type), let reference = mediaReference(field.id) {
                        MobileContentValueView(value: .media(reference), mediaStore: model.mediaStore, isAnswerRevealed: true)
                            .frame(maxHeight: 160)
                    }
                    Label("Media ready", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(role: .destructive) { set(.empty, field.id) } label: { Text("Remove Media").frame(minHeight: 44) }
                        .disabled(processingAttachments > 0)
                }
            }
        case .studyExercise:
            StudyExerciseFieldEditor(label: field.name, text: Binding(
                get: { textFor(field.id) ?? "" },
                set: { draft.setText($0, for: field.id); saveOperation.beginEditing() }
            ), defaultMode: draft.itemType.preferredStudyExerciseMode)
        case .checkbox:
            Toggle(field.name, isOn: Binding(
                get: { draft.value(for: field.id) == .checkbox(true) },
                set: { set(.checkbox($0), field.id) }
            ))
        case .number:
            TextField("Number", value: Binding(get: { numberFor(field.id) }, set: { set($0.map(ContentValue.number) ?? .empty, field.id) }), format: .number)
                .keyboardType(.decimalPad)
        case .text:
            if draft.requiresSpanEditing(for: field.id) {
                RichSpanTextEditor(spans: Binding(
                    get: { spansFor(field.id) ?? [] },
                    set: { set(.rich($0), field.id) }
                ))
                .modifier(MobileTextEditorHeight())
                .accessibilityIdentifier("edit-card-field-\(field.name.lowercased())")
            } else {
                TextField(field.name, text: Binding(get: { textFor(field.id) ?? "" }, set: { set(.text($0), field.id) }), axis: .vertical)
                    .accessibilityIdentifier("edit-card-field-\(field.name.lowercased())")
            }
        }
    }
    private func fieldIssue(_ field: FieldDef) -> String? { draft.issue(for: field.id) }

    private func closeEditor() {
        isEditorActive = false
        mediaImportTask?.cancel()
        let refs = occlusionDraftReferences
        Task { for ref in refs { try? await model.mediaStore?.discardDraftReference(ref) } }
        dismiss()
    }

    private func set(_ value: ContentValue, _ fieldID: UUID) {
        if case let .imageOcclusion(content) = value { occlusionDraftReferences.append(content.image) }
        draft.setValue(value, for: fieldID)
        saveOperation.beginEditing()
    }
    private func textFor(_ id: UUID) -> String? { draft.text(for: id) }
    private func spansFor(_ id: UUID) -> [Span]? { draft.snapshot.fieldSpans[id] }
    private func clozeFor(_ id: UUID) -> [ClozeSpan]? { draft.snapshot.fieldClozeBlanks[id] }
    private func numberFor(_ id: UUID) -> Double? { Double(draft.snapshot.fieldText[id, default: ""]) }
    private func mediaReference(_ id: UUID) -> MediaRef? { draft.snapshot.fieldMedia[id] }
    private var allowedMediaTypes: [UTType] {
        guard let field = selectedMediaField else { return [.data] }
        return switch field.type { case .audio: [.audio]; case .image: [.image]; case .gif: [.gif]; case .video: [.movie]; default: [.data] }
    }
    private func ingest(_ selection: PhotosPickerItem, for field: FieldDef) async {
        guard !isPreparingMedia, isEditorActive else { return }
        isPreparingMedia = true
        defer { isPreparingMedia = false; selectedPhoto = nil }
        do {
            if field.type == .image {
                guard let image = try await selection.loadTransferable(type: ImportedAttachmentImage.self) else { throw MediaError.readFailed }
                try await ingestData(image.image.data, for: field)
            } else if let data = try await selection.loadTransferable(type: Data.self) {
                try await ingestData(data, for: field)
            }
        } catch { if isEditorActive && !Task.isCancelled { errorMessage = MobileAppModel.message(for: error) } }
    }

    private func ingestFile(_ result: Result<URL, Error>, for field: FieldDef) async {
        guard !isPreparingMedia, isEditorActive else { return }
        isPreparingMedia = true
        defer { isPreparingMedia = false }
        do {
            let url = try result.get()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if field.type == .image {
                let image = try await AttachmentImagePreparer.prepare(url: url)
                try await ingestData(image.data, for: field)
            } else {
                try await ingestData(Data(contentsOf: url, options: [.mappedIfSafe]), for: field)
            }
        } catch { if isEditorActive, !Task.isCancelled, (error as NSError).code != CocoaError.userCancelled.rawValue { errorMessage = MobileAppModel.message(for: error) } }
    }
    private func ingestCapture(_ result: Result<MobileCameraCapture, Error>, for field: FieldDef) async {
        defer {
            if case let .success(capture) = result, let url = capture.temporaryURL { try? FileManager.default.removeItem(at: url) }
        }
        guard !isPreparingMedia, isEditorActive else { return }
        isPreparingMedia = true
        defer { isPreparingMedia = false }
        do {
            let capture = try result.get()
            try await ingestData(capture.data, for: field)
        } catch { if isEditorActive, !Task.isCancelled, (error as NSError).code != CocoaError.userCancelled.rawValue { errorMessage = MobileAppModel.message(for: error) } }
    }
    private func ingestData(_ data: Data, for field: FieldDef) async throws {
        let kind: MediaKind = switch field.type { case .audio: .audio; case .image: .image; case .gif: .gif; case .video: .video; default: .image }
        guard isEditorActive, !Task.isCancelled else { return }
        var reference = try await model.reserveMedia(data: data, kind: kind, altText: draft.snapshot.fieldMediaAltText[field.id] ?? "")
        guard isEditorActive, !Task.isCancelled else { try? await model.mediaStore?.discardDraftReference(reference); return }
        let description = (draft.snapshot.fieldMediaAltText[field.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        reference.altText = description.isEmpty ? nil : description
        set(.media(reference), field.id)
    }
    private var editCardChanges: CardCreationPreview? {
        guard let candidate = try? draft.item() else { return nil }
        let preview = CardCreationSummary.preview(candidate, type: itemType, original: draft.original)
        return CardCreationSummary.changesCards(preview) ? preview : nil
    }

    private var cardPreview: CardCreationPreview? {
        guard itemType.templates.contains(where: { $0.cardCreation != nil }),
              let candidate = try? draft.item() else { return nil }
        return CardCreationSummary.preview(candidate, type: itemType, original: draft.original)
    }

    private func save() async {
        guard !isSaving, !isPreparingMedia, processingAttachments == 0 else { return }
        let saved: Item? = await saveOperation.perform {
            try await model.commitItemEdit(draft.item())
        }
        guard let saved else {
            errorMessage = saveOperation.error?.message
            return
        }
        onSaved((saved, itemType))
        closeEditor()
    }
}
#endif
