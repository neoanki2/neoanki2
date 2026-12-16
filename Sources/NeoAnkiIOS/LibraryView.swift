import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiSharedUI
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
import UIKit

// Mobile direction: calm native lists, prompt-led browsing, deliberate selection,
// focused authoring, and a single blue forward action. Native toolbar sizing is
// retained; reading content stays within a comfortable iPad measure.
struct LibraryView: View {
    @Bindable var model: MobileAppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var scope: DeckScope = .allDecks
    var embedsNavigation = true
    var navigationPath: Binding<NavigationPath>? = nil
    /// The shared item browser behind this list: its rows for `scope` and the
    /// library query search. Sort order and the attention filter stay here.
    @State private var itemBrowser: ItemBrowserFeatureModel?
    @State private var isAddingItem = false
    @State private var sampleDeckError: String?
    @State private var path = NavigationPath()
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
    @State private var rowFacets = LibraryFilterRowFacets()

    /// The browser's search results, then this list's attention filter and
    /// order. The browser keeps reading order, so that order needs no pass.
    private struct BrowseArrangement: Equatable {
        let matched: [SavedItemSummary]
        let sort: ItemSortOrder
        let attentionOnly: Bool

        var usesReadingOrder: Bool { sort == .createdAscending && !attentionOnly }
    }

    private var items: [SavedItemSummary] { itemBrowser?.items ?? [] }
    private var searchText: Binding<String> {
        Binding(get: { itemBrowser?.searchText ?? "" }, set: { itemBrowser?.searchText = $0 })
    }
    private var arrangement: BrowseArrangement {
        BrowseArrangement(matched: itemBrowser?.visibleItems ?? [], sort: sort, attentionOnly: attentionOnly)
    }
    private var visibleItems: [SavedItemSummary] { arrangement.usesReadingOrder ? arrangement.matched : arrangedItems }

    private func arrangeRows(_ request: BrowseArrangement) async {
        guard !request.usesReadingOrder else { return }
        let worker = Task.detached(priority: .userInitiated) {
            ItemBrowsing.arrange(MobileLibraryRowPresentation.rows(request.matched, attentionOnly: request.attentionOnly),
                                 sort: request.sort)
        }
        let arranged = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, request == arrangement else { return }
        arrangedItems = arranged
    }

    private func updateFacets(_ rows: [SavedItemSummary]) async {
        let facets = await Task.detached(priority: .userInitiated) { LibraryFilterRowFacets(rows: rows) }.value
        guard !Task.isCancelled else { return }
        rowFacets = facets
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
        .task(id: items) { await updateFacets(items) }
        // The browser refreshes itself after committed changes, except while
        // Study is open; closing Study reads what changed meanwhile.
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
                        LibraryFilterMenu(query: searchText, options: filterOptions, savedFilters: savedFilters)
                            .frame(minHeight: 44)
                        if LibraryFilterChips.hasChips(searchText.wrappedValue) {
                            LibraryFilterChips(query: searchText)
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
                    ContentUnavailableView(MobileLibraryRowPresentation.emptyTitle(attentionOnly: attentionOnly),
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
                            if MobileLibraryRowPresentation.offersMarkOK(item) {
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
        .searchable(text: searchText, prompt: "Search items")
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
            Text(item.itemTypeName + (ItemBatchPresentation.isFullySuspended(item) ? " · Suspended" : "")
                 + (item.schedule?.needsAttention == true ? " · Needs attention" : ""))
                .font(.caption).foregroundStyle(.secondary)
            ItemTagsLine(tags: item.tags).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.vertical, 4)
    }
    private var libraryPresentation: MobileLibraryPresentation {
        MobileLibraryPresentation(itemCount: items.count, concealsAnswers: model.concealsAnswers)
    }
    private var filterOptions: LibraryFilterOptions {
        LibraryFilterOptions(facets: rowFacets, itemTypes: model.itemTypes, decks: model.decks)
    }
    private func selectedTags(_ ids: Set<UUID>) -> [String] {
        ItemBatchPresentation.sortedTags(of: ids, in: items)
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
    /// Overlapping loads are ordered by the browser's own generation check.
    private func load() async {
        let browser = itemBrowser ?? model.makeItemBrowser()
        if itemBrowser == nil { itemBrowser = browser }
        await browser.load(scope: StudyScope(filter: scope, label: model.scopeTitle(scope)))
        if let failure = browser.loadFailure { errorMessage = failure }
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
    /// The draft for the selected type; nil until a type is chosen.
    @State private var draft: ItemEditorDraft?
    /// Tags survive choosing no type and then another one.
    @State private var carriedTags: [String] = []
    @State private var media = MobileMediaImporter()
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var tagUsage: [TagUsage] = []
    @State private var duplicates: [ItemDuplicateMatch] = []

    private var selectedType: ItemType? {
        model.itemTypes.first(where: { $0.id == selectedTypeID }) ?? typeChoices.first(where: { $0.id == selectedTypeID })
    }

    private var snapshot: ItemEditorSnapshot { draft?.snapshot ?? ItemEditorState.empty(for: nil) }
    private var hasChanges: Bool { draft?.hasChanges ?? false }
    private var canSave: Bool { draft?.canSave ?? false }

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
                        .disabled(media.isBusy)
                        Button("Use another type…") { showTypeChooser = true }
                            .disabled(media.isBusy)
                    }

                    if let current = draft {
                        let binding = Binding(get: { draft ?? current }, set: { draft = $0 })
                        MobileItemContentSection(draft: binding, mode: .adding, importer: media,
                                                 target: mediaTarget, focusedField: $focusedField)
                        if current.itemType.templates.contains(where: { $0.cardCreation != nil }),
                           let candidate = try? current.item() {
                            Section("Card changes") {
                                CardCreationChangesView(preview: CardCreationSummary.preview(candidate, type: current.itemType))
                                ItemGeneratedCardPreview(item: candidate, type: current.itemType, mediaStore: model.mediaStore)
                            }
                        }
                        MobileItemListSections(draft: binding)
                        if !duplicates.isEmpty {
                            Section {
                                PossibleDuplicateNotice(matches: duplicates) { match in
                                    ItemDetailView(model: model, itemID: match.id)
                                }
                            }
                        }
                        Section("Tags") {
                            ItemTagsEditor(tags: binding.snapshot.tags, usage: tagUsage)
                        }
                    }
                }
            }
            .disabled(media.isPreparing)
            .mobileMediaImport(media, into: mediaTarget)
            .task { await loadChoices() }
            .task { tagUsage = (try? await model.tagUsage()) ?? [] }
            .task(id: draft?.duplicateCandidate) {
                // One indexed lookup; a newer keystroke cancels it.
                guard let candidate = draft?.duplicateCandidate else { duplicates = []; return }
                let found = await model.possibleDuplicates(of: candidate)
                if !Task.isCancelled { duplicates = found }
            }
            .onChange(of: selectedType?.id) { _, _ in syncDraftType() }
            .onChange(of: selectedDeckID) { _, deckID in draft?.deckID = deckID }
            .sheet(isPresented: $showTypeChooser) {
                ItemTypeChooserView(model: model.features.makeTypeChooser(deckID: selectedDeckID)) { type in
                    await model.refresh()
                    await loadChoices(resolve: false)
                    typeBinding.wrappedValue = type.id
                }
            }
            .confirmationDialog("Change type and clear entered content?", isPresented: $confirmsTypeChange, titleVisibility: .visible) {
                Button("Change Item Type", role: .destructive) { selectedTypeID = pendingTypeID }
                Button("Keep Current Type", role: .cancel) {}
            }
            .confirmationDialog("Use this type in the new deck?", isPresented: $confirmsDeckChange, titleVisibility: .visible) {
                if pendingDeckID != nil {
                    Button("Attach Type and Keep Content") {
                        Task {
                            do {
                                if let id = selectedTypeID, let deck = pendingDeckID { try await model.attachType(id: id, to: deck) }
                                selectedDeckID = pendingDeckID; await loadChoices(resolve: false)
                            } catch { errorMessage = UserFacingErrorMessages.message(from: error) }
                        }
                    }
                }
                Button("Clear Content and Change Deck", role: .destructive) {
                    draft?.clearContent(); selectedDeckID = pendingDeckID; Task { await loadChoices() }
                }
                Button("Keep Original Deck", role: .cancel) {}
            } message: { Text("The current type is not available in that deck. Your entered content has been kept.") }
            .navigationTitle("New Item")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                MobileKeyboardDoneToolbar(mode: .adding, focusedField: $focusedField)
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
                            .disabled(!canSave || media.isBusy)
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
        }
    }

    private var mediaTarget: MobileMediaTarget {
        MobileMediaTarget(
            model: model,
            description: { draft?.snapshot.fieldMediaAltText[$0] ?? "" },
            attach: { reference, fieldID in draft?.attachMedia(reference, for: fieldID) },
            report: { errorMessage = $0 }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    /// A different type starts an empty draft; tags carry over.
    private func syncDraftType() {
        guard draft?.itemType.id != selectedType?.id else { return }
        if let draft { carriedTags = draft.snapshot.tags }
        draft = selectedType.map { ItemEditorDraft(newItemOf: $0, deckID: selectedDeckID, tags: carriedTags) }
    }

    private var typeBinding: Binding<UUID?> {
        Binding(get: { selectedTypeID }, set: { id in
            switch AddItemDraftPolicy.typeSelection(from: selectedTypeID, to: id, draft: snapshot) {
            case .unchanged: return
            case .confirmClearingContent: pendingTypeID = id; confirmsTypeChange = true
            case .apply: selectedTypeID = id
            }
        })
    }

    private var deckBinding: Binding<UUID?> {
        Binding(get: { selectedDeckID }, set: { id in
            guard id != selectedDeckID, !isSaving, !media.isBusy else { return }
            deckRequestGeneration += 1
            let generation = deckRequestGeneration
            Task {
                do {
                    let choices = try await model.authoringChoices(for: id)
                    guard generation == deckRequestGeneration, !isSaving else { return }
                    switch AddItemDraftPolicy.deckSelection(draft: snapshot, currentItemTypeID: selectedTypeID,
                                                            availableItemTypeIDs: choices.itemTypes.map(\.id)) {
                    case .confirmTypeUnavailable:
                        pendingDeckID = id; confirmsDeckChange = true
                    case let .apply(resolvesItemType):
                        selectedDeckID = id; await loadChoices(resolve: resolvesItemType)
                    }
                } catch { errorMessage = UserFacingErrorMessages.message(from: error) }
            }
        })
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
                selectedTypeID = AuthoringTypeMemory().selection(libraryID: libraryID, deckID: deckID, choices: choices)
            }
        } catch { if generation == typeLoadGeneration { errorMessage = UserFacingErrorMessages.message(from: error) } }
    }

    private func save() {
        guard !media.isBusy, let draft else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                var draft = draft
                draft.deckID = selectedDeckID
                let libraryID = try await model.libraryIdentity()
                try await model.createItem(draft)
                AuthoringTypeMemory().remember(draft.itemType.id, libraryID: libraryID, deckID: selectedDeckID)
                closeEditor()
            } catch {
                errorMessage = MobileAppModel.message(for: error)
            }
        }
    }

    private func closeEditor() {
        // Unsaved occlusion images are draft media; saved ones are kept by the store.
        media.close(discarding: draft?.snapshot.fieldOcclusions.values.map(\.image) ?? [], from: model.mediaStore)
        dismiss()
    }
}

private struct ItemDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: MobileAppModel
    let itemID: UUID
    @State private var loaded: (item: Item, itemType: ItemType)?
    @State private var cardMaturityDetails: [CardMaturityDetail] = []
    @State private var maturityIssue: String?
    @State private var practiceLadder: StudyPracticeLadder?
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
                                ContentValueView(value: value, mediaStore: model.mediaStore)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .multilineTextAlignment(.leading)
                            }
                        }
                    }
                    if let source = loaded.item.source {
                        Section("Source") {
                            ItemSourceSection(source: source) {
                                Task {
                                    do {
                                        try await model.removeItemSource(itemID: itemID)
                                        self.loaded?.item.source = nil
                                    } catch {
                                        deletionError = MobileAppModel.message(for: error)
                                    }
                                }
                            }
                        }
                    }
                    if let maturityIssue { Section("Card maturity") { Text(maturityIssue) } }
                    if !cardMaturityDetails.isEmpty {
                        Section("Card maturity") {
                            ForEach(cardMaturityDetails) { detail in
                                LabeledContent(
                                    MaturityPresentation.cardName(detail, itemType: loaded.itemType),
                                    value: detail.status.displayName
                                )
                            }
                        }
                    }
                    if let practiceLadder {
                        Section("Progression") {
                            ForEach(practiceLadder.setups) { setup in
                                if practiceLadder.setups.count > 1 {
                                    Text(setup.name).font(.subheadline.weight(.medium))
                                }
                                ForEach(setup.tracks) { track in
                                    StudyPracticeTrackDisclosure(
                                        track: track, initiallyExpanded: practiceLadder.expandsTracksInitially)
                                }
                            }
                        }
                        .accessibilityIdentifier("itemPracticeLadder")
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
            maturityIssue = MaturityPresentation.unavailableMessage(for: error)
        }
        // Progression is supplementary: a failed read leaves the rest of the item readable.
        if let itemType = loaded?.itemType {
            practiceLadder = try? await model.practiceLadder(itemID: itemID, itemType: itemType)
        } else {
            practiceLadder = nil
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

struct ItemEditMobileView: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: UUID?
    @Bindable var model: MobileAppModel
    @State private var draft: ItemEditorDraft
    let itemType: ItemType
    let onSaved: ((item: Item, itemType: ItemType)) -> Void
    @State private var errorMessage: String?
    @State private var saveOperation = EditorSaveOperation()
    private var isSaving: Bool { saveOperation.isSaving }
    @State private var media = MobileMediaImporter()
    @State private var confirmsCardRetirement = false
    @State private var confirmsDiscard = false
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
                MobileItemContentSection(draft: $draft, mode: .editing, importer: media,
                                         target: mediaTarget, focusedField: $focusedField)
                MobileItemListSections(draft: $draft)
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
            .disabled(media.isPreparing || isSaving)
            .mobileMediaImport(media, into: mediaTarget)
            .onChange(of: draft) { _, _ in saveOperation.beginEditing() }
            .task { tagUsage = (try? await model.tagUsage()) ?? [] }
            .navigationTitle("Edit Item").navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                MobileKeyboardDoneToolbar(mode: .editing, focusedField: $focusedField)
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
                    .disabled(isSaving || media.isBusy || !draft.canSave)
                }
            }
            .interactiveDismissDisabled(isSaving || draft.hasChanges)
            .alert("Could Not Save", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "Please try again.") }
            .confirmationDialog("Save card changes?", isPresented: $confirmsCardRetirement, titleVisibility: .visible) {
                Button("Save Changes", role: .destructive) { Task { await save() } }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                if let cardPreview { Text(CardCreationExplanation.message(for: cardPreview)) }
            }
            .confirmationDialog("Discard changes?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { closeEditor() }
                Button("Keep Editing", role: .cancel) {}
            }
        }
    }

    private var mediaTarget: MobileMediaTarget {
        MobileMediaTarget(
            model: model,
            description: { draft.snapshot.fieldMediaAltText[$0] ?? "" },
            attach: { reference, fieldID in draft.attachMedia(reference, for: fieldID) },
            report: { errorMessage = $0 }
        )
    }

    private func closeEditor() {
        media.close(from: model.mediaStore)
        dismiss()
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
        guard !isSaving, !media.isBusy else { return }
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
