import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiSharedUI
import SwiftUI

enum ItemBrowserFilter: Equatable {
    case all
    case needsAttention

    func apply(to items: [SavedItemSummary]) -> [SavedItemSummary] {
        switch self {
        case .all:
            items
        case .needsAttention:
            items.filter { $0.schedule?.isLeech == true }
        }
    }
}

/// A pending bulk tag prompt.
private struct BulkTagRequest: Identifiable {
    let id = UUID()
    let adding: Bool
    let ids: Set<SavedItemSummary.ID>
}

/// Deliberate browse mode: find, inspect, and triage items by their scheduling
/// state. The answer column is available but hidden, so opening the library
/// never spoils a card you have not been asked yet.
struct ItemBrowserView: View {
    @Bindable var itemsModel: ItemsModel
    @Bindable var decksModel: DecksModel
    /// Owned by the window so the choice survives leaving browse mode, and
    /// driven by a menu command so it is discoverable and keyboard-reachable
    /// rather than hiding behind a right-click on a table header.
    @Binding var showsAnswerColumn: Bool
    @Binding var filter: ItemBrowserFilter
    let scope: StudyScope
    let onOpenItem: (SavedItemSummary.ID) -> Void
    let onAddItem: () -> Void
    let onStudy: () -> Void
    let onDone: () -> Void
    let onReady: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selection: Set<SavedItemSummary.ID> = []
    @State private var columnCustomization = TableColumnCustomization<SavedItemSummary>()
    @State private var pendingDeleteIDs: Set<SavedItemSummary.ID>?
    @State private var affectedResponseCount = 0
    @State private var isMarkingOK = false
    @State private var pageIndex = 0
    @State private var tagRequest: BulkTagRequest?
    @State private var tagUsage: [TagUsage] = []
    @State private var pendingForgetIDs: Set<SavedItemSummary.ID>?
    @State private var forgetImpact: ItemForgetImpact?
    @State private var showsTagManagement = false
    @State private var savedFilters = SavedLibraryFiltersModel()

    /// Reads the table's own state, so revealing the column through the header
    /// context menu and revealing it through the Library menu stay in agreement.
    private var answerColumnIsVisible: Bool {
        columnCustomization[visibility: ItemBrowserColumns.answerID] != .hidden
    }

    var body: some View {
        VStack(spacing: 0) {
#if DEBUG
            if AppDatabase.isTesting, !itemsModel.isLoading {
                Text("Library ready")
                    .font(.system(size: 1))
                    .frame(width: 1, height: 1)
                    .opacity(0.001)
                    .accessibilityIdentifier("libraryReady")
            }
#endif
            if let errorMessage = itemsModel.errorMessage, !itemsModel.isLoading {
                ErrorBanner(message: errorMessage)
            }
            if let message = itemsModel.organizationMessage {
                organizationBar(message)
            }
            if LibraryFilterChips.hasChips(itemsModel.searchText) {
                LibraryFilterChips(query: $itemsModel.searchText)
                    .padding(.horizontal, DesignSystem.Spacing.sm)
                    .frame(minHeight: 40)
                    .background(DesignSystem.sidebarBackground)
                    .overlay(alignment: .bottom) { Divider() }
            }

            Group {
                switch content {
                case .loading:
                    ProgressView("Loading items…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier(content.accessibilityIdentifier ?? "")
                case .emptyScope:
                    emptyScope
                case .noItemsNeedingAttention:
                    noItemsNeedingAttention
                case .noSearchResults:
                    ContentUnavailableView.search(text: itemsModel.searchText)
                        .accessibilityIdentifier(content.accessibilityIdentifier ?? "")
                case .table:
                    paginatedTable
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(DesignSystem.detailBackground)
        .navigationTitle(scope.label)
        .navigationSubtitle(subtitle)
        .searchable(text: $itemsModel.searchText, placement: .toolbar, prompt: "Search items")
        .help("Search every field. Filters: tag:name type:\"Item Type\" deck:\"Deck\" is:due|new|learning|suspended; prefix - to exclude.")
        .onExitCommand {
            switch BrowseModeNavigation.exitAction(searchText: itemsModel.searchText) {
            case .clearSearch: itemsModel.searchText = ""
            case .done: onDone()
            }
        }
        .onChange(of: showsAnswerColumn, initial: true) { _, shows in
            columnCustomization[visibility: ItemBrowserColumns.answerID] =
                ItemBrowserColumns.answerVisibility(showsAnswerColumn: shows)
        }
        .onChange(of: answerColumnIsVisible) { _, visible in
            showsAnswerColumn = visible
        }
        .onChange(of: scope.filter) { _, _ in
            resetPagination()
        }
        .onChange(of: itemsModel.searchText) { _, _ in
            resetPagination()
        }
        .task(id: itemsModel.items.count) { tagUsage = await itemsModel.tagUsage() }
        .onChange(of: filter) { _, _ in
            resetPagination()
        }
        .onChange(of: browserItems.count, initial: true) { _, count in
            let pagination = ItemBrowserPagination(
                itemCount: count,
                requestedPageIndex: pageIndex
            )
            if pageIndex != pagination.pageIndex {
                pageIndex = pagination.pageIndex
                selection = []
            }
        }
        .toolbar {
            if !selection.isEmpty {
                ToolbarItem(placement: .automatic) {
                    moveMenu(for: selection)
                }
                if itemsModel.supportsItemOrganization {
                    ToolbarItem(placement: .automatic) {
                        organizeMenu(for: selection)
                    }
                }
                ToolbarItem(placement: .automatic) {
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        let ids = selection
                        Task {
                            affectedResponseCount = await itemsModel.studyResponseCount(itemIDs: ids)
                            pendingDeleteIDs = ids
                        }
                    }
                    .accessibilityIdentifier("browseDeleteSelection")
                }
            }
            ToolbarItem(placement: .automatic) {
                LibraryFilterMenu(query: $itemsModel.searchText, options: filterOptions, savedFilters: savedFilters)
            }
            if itemsModel.supportsItemOrganization {
                ToolbarItem(placement: .automatic) {
                    Button("Tags", systemImage: "tag") { showsTagManagement = true }
                        .help("Rename, merge, or remove tags")
                        .accessibilityIdentifier("browseManageTags")
                }
            }
            ToolbarItem(placement: .automatic) {
                Button("Study", systemImage: "play.fill") {
                    onStudy()
                }
                .disabled(itemsModel.dueCount == 0)
                .help(studyHelp)
                .accessibilityIdentifier("studyButton")
            }
            if !itemsModel.isLoading && (!itemsModel.items.isEmpty || scope.filter == .unassigned) {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Item", systemImage: "plus") {
                        onAddItem()
                    }
                    .accessibilityIdentifier("addItemToolbar")
                }
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") {
                    onDone()
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("browseDone")
            }
        }
        .confirmationDialog(
            deleteConfirmationTitle,
            isPresented: Binding(
                get: { pendingDeleteIDs != nil },
                set: { if !$0 { pendingDeleteIDs = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                guard let ids = pendingDeleteIDs else { return }
                pendingDeleteIDs = nil
                Task {
                    let now = Date.now
                    await itemsModel.deleteItems(ids: ids, scope: scope, asOf: now)
                    selection = []
                    await decksModel.refreshCounts(asOf: now)
                }
            }
            .accessibilityIdentifier("browseConfirmDelete")
            Button("Cancel", role: .cancel) {
                pendingDeleteIDs = nil
            }
            .accessibilityIdentifier("browseCancelDelete")
        } message: {
            if affectedResponseCount > 0 {
                Text("This also permanently deletes the generated study cards and \(affectedResponseCount) saved spoken \(affectedResponseCount == 1 ? "response" : "responses").")
            } else {
                Text("This also deletes the study cards these items generated. It can't be undone.")
            }
        }
        .confirmationDialog(
            ItemBatchPresentation.forgetTitle(itemCount: pendingForgetIDs?.count ?? 0),
            isPresented: Binding(
                get: { pendingForgetIDs != nil },
                set: { if !$0 { pendingForgetIDs = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Reset to New", role: .destructive) {
                guard let ids = pendingForgetIDs else { return }
                pendingForgetIDs = nil
                runBatch { await itemsModel.forgetItems(ids, asOf: $0) }
            }
            .disabled((forgetImpact?.studiedCardCount ?? 0) == 0)
            .accessibilityIdentifier("browseConfirmForget")
            Button("Cancel", role: .cancel) { pendingForgetIDs = nil }
        } message: {
            if let forgetImpact { Text(ItemBatchPresentation.forgetMessage(forgetImpact)) }
        }
        .sheet(item: $tagRequest) { request in
            BulkTagSheet(
                adding: request.adding,
                selectionCount: request.ids.count,
                usage: tagUsage,
                selectedTags: tags(of: request.ids)
            ) { tag in
                let now = Date.now
                await itemsModel.changeTag(tag, adding: request.adding, itemIDs: request.ids, asOf: now)
            }
        }
        .sheet(isPresented: $showsTagManagement) {
            NavigationStack {
                TagManagementView(
                    load: { await itemsModel.tagUsage() },
                    rename: { source, destination in
                        await itemsModel.renameTag(source, to: destination)
                        return itemsModel.organizationMessage ?? itemsModel.errorMessage ?? ""
                    },
                    remove: { tag in
                        await itemsModel.removeTag(tag)
                        return itemsModel.organizationMessage ?? itemsModel.errorMessage ?? ""
                    },
                    undo: {
                        await itemsModel.undoLastOrganizationBatch()
                        return itemsModel.organizationMessage ?? itemsModel.errorMessage ?? ""
                    },
                    filterByTag: { tag in
                        showsTagManagement = false
                        showItems(taggedWith: tag)
                    }
                )
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showsTagManagement = false }
                    }
                }
            }
            .frame(minWidth: 420, minHeight: 420)
        }
    }

    private func organizationBar(_ message: String) -> some View {
        HStack(spacing: DesignSystem.Spacing.sm) {
            Text(message)
                .font(DesignSystem.Typography.uiSecondary)
                .accessibilityIdentifier("browseOrganizationMessage")
            Spacer()
            if itemsModel.lastOrganizationBatch != nil {
                Button("Undo") {
                    Task {
                        let now = Date.now
                        await itemsModel.undoLastOrganizationBatch(asOf: now)
                        await decksModel.refreshCounts(asOf: now)
                    }
                }
                .accessibilityIdentifier("browseUndoBatch")
            }
            Button("Dismiss", systemImage: "xmark") { itemsModel.dismissOrganizationMessage() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, DesignSystem.Spacing.sm)
        .frame(minHeight: 36)
        .background(DesignSystem.sidebarBackground)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
    }

    private func organizeMenu(for ids: Set<SavedItemSummary.ID>) -> some View {
        Menu("Organize", systemImage: "square.stack.3d.up") {
            organizeActions(for: ids)
        }
        .accessibilityIdentifier("browseOrganize")
    }

    @ViewBuilder
    private func organizeActions(for ids: Set<SavedItemSummary.ID>) -> some View {
        Button("Add Tag…", systemImage: "tag") { requestTag(adding: true, ids: ids) }
            .accessibilityIdentifier("browseAddTag")
        Button("Remove Tag…", systemImage: "tag.slash") { requestTag(adding: false, ids: ids) }
            .disabled(tags(of: ids).isEmpty)
            .accessibilityIdentifier("browseRemoveTag")
        Divider()
        Button("Suspend", systemImage: "pause.circle") {
            runBatch { await itemsModel.setItemsSuspended(ids, isSuspended: true, asOf: $0) }
        }
        .accessibilityIdentifier("browseSuspend")
        Button("Unsuspend", systemImage: "play.circle") {
            runBatch { await itemsModel.setItemsSuspended(ids, isSuspended: false, asOf: $0) }
        }
        .accessibilityIdentifier("browseUnsuspend")
        Button("Forget…", systemImage: "arrow.counterclockwise") {
            Task {
                guard let impact = await itemsModel.forgetImpact(ids) else { return }
                forgetImpact = impact
                pendingForgetIDs = ids
            }
        }
        .accessibilityIdentifier("browseForget")
    }

    private func tags(of ids: Set<SavedItemSummary.ID>) -> [String] {
        var seen: Set<String> = []
        return itemsModel.items.lazy.filter { ids.contains($0.id) }.flatMap(\.tags)
            .filter { seen.insert($0).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func requestTag(adding: Bool, ids: Set<SavedItemSummary.ID>) {
        Task {
            tagUsage = await itemsModel.tagUsage()
            tagRequest = BulkTagRequest(adding: adding, ids: ids)
        }
    }

    private func runBatch(_ action: @escaping (Date) async -> Bool) {
        Task {
            let now = Date.now
            if await action(now) { selection = [] }
            await decksModel.refreshCounts(asOf: now)
        }
    }

    private var subtitle: String {
        let total = itemsModel.items.count
        let shown = browserItems.count
        let noun = total == 1 ? "item" : "items"
        if filter == .needsAttention {
            let shownNoun = shown == 1 ? "item" : "items"
            return "\(shown) \(shownNoun) need attention"
        }
        if shown != total {
            return "\(shown) of \(total) \(noun)"
        }
        return "\(total) \(noun)"
    }

    /// Tag filters are ordinary search clauses, shown as a removable chip.
    private func showItems(taggedWith tag: String) {
        filter = .all
        itemsModel.searchText = LibrarySearchQuery(clauses: [.init(.tag(tag))]).text
    }

    private var filterOptions: LibraryFilterOptions {
        LibraryFilterOptions(
            tags: tagUsage.map(\.name),
            itemTypes: itemsModel.itemTypes.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending },
            decks: LibrarySearchExecution.deckPaths(decksModel.summaries)
        )
    }

    private var studyHelp: String {
        itemsModel.dueCount > 0
            ? "Study the \(itemsModel.dueCount) cards due in this scope"
            : "Nothing is due in this scope yet"
    }

    private var deleteConfirmationTitle: String {
        let count = pendingDeleteIDs?.count ?? 0
        return count == 1 ? "Delete this item?" : "Delete \(count) items?"
    }

    // MARK: - Table

    private var browserItems: [SavedItemSummary] {
        filter.apply(to: itemsModel.visibleItems)
    }

    private var content: ItemBrowserContent {
        ItemBrowserContent(isLoading: itemsModel.isLoading, itemCount: itemsModel.items.count,
                           browserItemCount: browserItems.count, filter: filter)
    }

    private var selectedAffectedItemIDs: Set<SavedItemSummary.ID> {
        Set(browserItems.lazy.filter { $0.schedule?.isLeech == true }.map(\.id))
            .intersection(selection)
    }

    private var pagination: ItemBrowserPagination {
        ItemBrowserPagination(
            itemCount: browserItems.count,
            requestedPageIndex: pageIndex
        )
    }

    private var pageItems: ArraySlice<SavedItemSummary> {
        browserItems[pagination.itemRange]
    }

    private var tableSort: Binding<[KeyPathComparator<SavedItemSummary>]> {
        Binding(
            get: { itemsModel.tableSort },
            set: { newSort in
                resetPagination()
                itemsModel.tableSort = newSort
            }
        )
    }

    private var paginatedTable: some View {
        VStack(spacing: 0) {
            if filter == .needsAttention {
                attentionFilterBar
            }
            table
            if pagination.hasMultiplePages {
                paginationBar
            }
        }
    }

    private var attentionFilterBar: some View {
        HStack(spacing: DesignSystem.Spacing.sm) {
            Label("Affected items", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                .font(DesignSystem.Typography.uiSecondary.weight(.medium))

            Text(
                "Cards lapsed \(ScopeSummary.leechThreshold)+ times. Select items to edit, "
                    + "or mark them OK until another lapse."
            )
                .font(DesignSystem.Typography.uiCaption)
                .foregroundStyle(.secondary)

            Spacer()

            markOKButton(for: selectedAffectedItemIDs, title: "Mark Selected OK")

            Button("Show All Items") {
                filter = .all
            }
            .accessibilityIdentifier("browseShowAllItems")
        }
        .padding(.horizontal, DesignSystem.Spacing.sm)
        .frame(minHeight: 44)
        .background(DesignSystem.sidebarBackground)
        .overlay(alignment: .bottom) {
            Divider()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browseAttentionFilter")
    }

    private var table: some View {
        Table(
            of: SavedItemSummary.self,
            selection: $selection,
            sortOrder: tableSort,
            columnCustomization: $columnCustomization
        ) {
            TableColumn("Prompt", value: \.title) { item in
                Text(item.title)
                    .lineLimit(textLineLimit)
                    .help(item.title)
                    .accessibilityLabel(accessibilityLabel(for: item))
                    .accessibilityIdentifier(ItemBrowserColumns.rowIdentifier(for: item))
            }
            .width(min: promptMinWidth, ideal: promptIdealWidth)
            .customizationID("prompt")

            TableColumn("Due", value: \.dueSortKey) { item in
                Text(dueText(for: item))
                    .foregroundStyle(item.schedule?.isDue() == true ? .primary : .secondary)
                    .accessibilityLabel(dueAccessibilityLabel(for: item))
            }
            .customizationID("due")

            TableColumn("State", value: \.phaseSortKey) { item in
                Text(phaseText(for: item))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(phaseAccessibilityLabel(for: item))
            }
            .customizationID("state")

            TableColumn("Lapses", value: \.lapseSortKey) { item in
                Text(item.lapseSortKey == 0 ? "" : "\(item.lapseSortKey)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(lapseAccessibilityLabel(for: item))
            }
            .customizationID("lapses")

            TableColumn("Tags", value: \.tagSortKey) { item in
                Text(item.tags.joined(separator: ", "))
                    .lineLimit(1)
                    .help(item.tags.joined(separator: ", "))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(item.tags.isEmpty ? "No tags" : "Tags: \(item.tags.joined(separator: ", "))")
            }
            .customizationID("tags")

            TableColumn("Type", value: \.itemTypeName) { item in
                Text(item.itemTypeName)
                    .foregroundStyle(.secondary)
            }
            .customizationID("type")

            TableColumn("Cards", value: \.cardCount) { item in
                Text("\(item.cardCount)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(item.cardCount) cards")
            }
            .customizationID("cards")

            TableColumn("Answer", value: \.subtitle) { item in
                Text(ItemBrowserColumns.answerText(for: item))
                    .lineLimit(textLineLimit)
                    .help(ItemBrowserColumns.answerText(for: item))
                    .foregroundStyle(.secondary)
            }
            .customizationID(ItemBrowserColumns.answerID)
        } rows: {
            ForEach(pageItems) { item in
                TableRow(item)
            }
        }
        .contextMenu(forSelectionType: SavedItemSummary.ID.self) { ids in
            if ids.isEmpty {
                Button("Add Item", systemImage: "plus", action: onAddItem)
                    .accessibilityIdentifier("browseMenuAddItem")
            } else {
                if ids.count == 1, let id = ids.first {
                    Button("Open", systemImage: "arrow.forward") { onOpenItem(id) }
                        .accessibilityIdentifier("browseMenuOpen")
                }
                let affectedIDs = Set(
                    browserItems.lazy
                        .filter { ids.contains($0.id) && $0.schedule?.isLeech == true }
                        .map(\.id)
                )
                if !affectedIDs.isEmpty {
                    markOKButton(for: affectedIDs)
                }
                moveMenu(for: ids)
                if itemsModel.supportsItemOrganization {
                    Menu("Organize", systemImage: "square.stack.3d.up") { organizeActions(for: ids) }
                }
                if ids.count == 1, let tags = browserItems.first(where: { ids.contains($0.id) })?.tags, !tags.isEmpty {
                    Menu("Show Items Tagged", systemImage: "line.3.horizontal.decrease") {
                        ForEach(tags, id: \.self) { tag in Button(tag) { showItems(taggedWith: tag) } }
                    }
                }
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) {
                    let ids = ids
                    Task {
                        affectedResponseCount = await itemsModel.studyResponseCount(itemIDs: ids)
                        pendingDeleteIDs = ids
                    }
                }
                .accessibilityIdentifier("browseMenuDelete")
            }
        } primaryAction: { ids in
            guard ids.count == 1, let id = ids.first else { return }
            onOpenItem(id)
        }
        .accessibilityIdentifier("itemBrowserTable")
        .task {
            // Let the native table commit its first bounded update before the
            // startup benchmark calls Browse ready.
            await Task.yield()
            onReady()
        }
    }

    private var paginationBar: some View {
        HStack(spacing: DesignSystem.Spacing.xs) {
            Text(
                "Items \(pagination.firstItemNumber.formatted())–"
                    + "\(pagination.lastItemNumber.formatted()) of "
                    + "\(pagination.itemCount.formatted())"
            )
            .font(DesignSystem.Typography.uiCaption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .accessibilityIdentifier("browsePageRange")

            Spacer()

            Button("Previous Page", systemImage: "chevron.left") {
                showPage(pagination.previousPageIndex)
            }
            .labelStyle(.iconOnly)
            .disabled(!pagination.canGoBackward)
            .help("Previous Page")
            .accessibilityIdentifier("browsePreviousPage")

            Text(
                "Page \((pagination.pageIndex + 1).formatted()) of "
                    + pagination.pageCount.formatted()
            )
                .font(DesignSystem.Typography.uiCaption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .accessibilityIdentifier("browsePageNumber")

            Button("Next Page", systemImage: "chevron.right") {
                showPage(pagination.nextPageIndex)
            }
            .labelStyle(.iconOnly)
            .disabled(!pagination.canGoForward)
            .help("Next Page")
            .accessibilityIdentifier("browseNextPage")
        }
        .controlSize(.small)
        .padding(.horizontal, DesignSystem.Spacing.sm)
        .frame(minHeight: 36)
        .background(DesignSystem.sidebarBackground)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func showPage(_ index: Int) {
        guard index != pageIndex else { return }
        pageIndex = index
        selection = []
    }

    private func resetPagination() {
        pageIndex = 0
        selection = []
    }

    private func moveMenu(for ids: Set<SavedItemSummary.ID>) -> some View {
        Menu("Move to Deck", systemImage: "folder") {
            ForEach(decksModel.summaries) { deck in
                Button(deck.name) {
                    move(ids, to: deck.id)
                }
                .accessibilityIdentifier("browseMoveToDeck-\(deck.name)")
            }
            if !decksModel.summaries.isEmpty {
                Divider()
            }
            Button("No Deck") {
                move(ids, to: nil)
            }
            .accessibilityIdentifier("browseMoveToNoDeck")
        }
        .accessibilityIdentifier("browseMoveToDeck")
    }

    private func move(_ ids: Set<SavedItemSummary.ID>, to deckID: UUID?) {
        Task {
            // One instant for both reloads; two `.now` reads are exactly how the
            // sidebar total and the detail pane learned to disagree.
            let now = Date.now
            await itemsModel.moveItems(ids: ids, to: deckID, scope: scope, asOf: now)
            selection = []
            await decksModel.refreshCounts(asOf: now)
        }
    }

    private func markOKButton(
        for ids: Set<SavedItemSummary.ID>,
        title: String = "Mark OK"
    ) -> some View {
        Button(title, systemImage: "checkmark.circle") {
            markOK(ids)
        }
        .disabled(ids.isEmpty || isMarkingOK)
        .help("Hide these warnings until one of their cards lapses again")
        .accessibilityHint("The items return to this list if a card lapses again")
        .accessibilityIdentifier("browseMarkOK")
    }

    private func markOK(_ ids: Set<SavedItemSummary.ID>) {
        guard !ids.isEmpty, !isMarkingOK else { return }
        isMarkingOK = true
        Task {
            let result = await itemsModel.markRepeatedLapsesOK(itemIDs: ids)
            if result != nil {
                selection.subtract(ids)
            }
            isMarkingOK = false
        }
    }

    // MARK: - Dynamic Type
    //
    // A table row cannot grow without limit, so at accessibility sizes the prompt
    // gets a third line and a wider measure, and hover carries the full text. A
    // truncated prompt is a failed lookup, and this surface exists to look things
    // up.

    private var textLineLimit: Int {
        dynamicTypeSize.isAccessibilitySize ? 3 : 2
    }

    private var promptMinWidth: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 240 : 160
    }

    private var promptIdealWidth: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 420 : 320
    }

    // MARK: - Cell text

    private func dueText(for item: SavedItemSummary) -> String {
        guard let dueAt = item.schedule?.dueAt else { return "—" }
        if dueAt <= .now { return "Now" }
        return dueAt.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
    }

    private func phaseText(for item: SavedItemSummary) -> String {
        if let schedule = item.schedule, item.cardCount > 0, schedule.suspendedCardCount >= item.cardCount {
            return "Suspended"
        }
        guard let phase = item.schedule?.phase else { return "—" }
        switch phase {
        case .new: return "New"
        case .learning: return "Learning"
        case .relearning: return "Relearning"
        case .review: return "Review"
        }
    }

    /// The row's headline for VoiceOver. Card count and type stop here because
    /// their own cells already announce them; repeating them makes a
    /// cell-by-cell traversal say everything twice.
    private func accessibilityLabel(for item: SavedItemSummary) -> String {
        "\(item.title), \(phaseText(for: item)), due \(dueText(for: item))"
    }

    private func dueAccessibilityLabel(for item: SavedItemSummary) -> String {
        item.schedule?.dueAt == nil ? "Not scheduled" : "Due \(dueText(for: item))"
    }

    /// An em-dash placeholder reads as nothing at all, so the empty cases say
    /// what they mean.
    private func phaseAccessibilityLabel(for item: SavedItemSummary) -> String {
        item.schedule?.phase == nil ? "No cards yet" : phaseText(for: item)
    }

    private func lapseAccessibilityLabel(for item: SavedItemSummary) -> String {
        item.lapseSortKey == 0 ? "No lapses" : "\(item.lapseSortKey) lapses"
    }

    // MARK: - Empty

    private var noItemsNeedingAttention: some View {
        ContentUnavailableView {
            Label("No Items Need Attention", systemImage: "checkmark.circle")
        } description: {
            if itemsModel.searchText.isEmpty {
                Text("All repeated-lapse warnings are reviewed. An item returns after another lapse.")
            } else {
                Text("No affected items match “\(itemsModel.searchText)”.")
            }
        } actions: {
            Button("Show All Items") {
                filter = .all
            }
            .accessibilityIdentifier("browseShowAllItems")
        }
        .accessibilityIdentifier("browseNoItemsNeedingAttention")
    }

    @ViewBuilder
    private var emptyScope: some View {
        switch scope.filter {
        case .allDecks:
            SidebarEmptyState(
                title: "Nothing to Remember Yet",
                message: nil,
                systemImage: "rectangle.stack.badge.plus",
                actionTitle: "Add Item",
                action: onAddItem,
                actionIdentifier: "addItemEmptyState",
                contentIdentifier: "emptyLibraryState"
            )
        case .unassigned:
            SidebarEmptyState(
                title: "No Unassigned Items",
                message: "Items you add without choosing a deck collect here.",
                systemImage: "tray",
                actionTitle: nil,
                action: nil,
                actionIdentifier: nil,
                contentIdentifier: "emptyUnassignedState"
            )
        case .deck:
            SidebarEmptyState(
                title: "No Items in This Deck",
                message: nil,
                systemImage: "folder.badge.plus",
                actionTitle: "Add Item",
                action: onAddItem,
                actionIdentifier: "addItemEmptyState",
                contentIdentifier: "emptyDeckState"
            )
        }
    }
}

extension SavedItemSummary {
    /// `Table` needs a total order per column, so unscheduled items collapse to
    /// a sentinel that keeps them together at one end.
    var dueSortKey: Date { schedule?.dueAt ?? .distantFuture }

    /// Ordered by how far a card has progressed, not alphabetically.
    var phaseSortKey: Int {
        switch schedule?.phase {
        case .new: 0
        case .learning: 1
        case .relearning: 2
        case .review: 3
        case nil: 4
        }
    }

    var lapseSortKey: Int { schedule?.lapses ?? 0 }

    var tagSortKey: String { tags.joined(separator: ", ") }
}
