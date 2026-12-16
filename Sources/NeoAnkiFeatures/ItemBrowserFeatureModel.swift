import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Observation

private enum ItemEditingError: Error {
    case missingItem
}

/// The browse table and scope home of one selected scope: its items, search,
/// sort, scheduling summary, and every item command. Commands patch the loaded
/// rows by identity, then refresh the summary and, when needed, the rows.
///
/// Reads that overlap a command are discarded by generation, so a snapshot
/// taken before a write never replaces rows published after it. The Mac shell
/// binds its `Table`, menus, and drag and drop to this model; each iOS library
/// list owns one for its rows and library query search (see
/// `LibraryFeatureModel.makeItemBrowser()`), keeping its own sort and filter.
@MainActor
@Observable
public final class ItemBrowserFeatureModel {
    public private(set) var items: [SavedItemSummary] = [] {
        didSet { refreshVisibleItems() }
    }
    public private(set) var itemTypes: [ItemType] = []
    private var authoringLoadGeneration = 0
    private var loadGeneration: UInt64 = 0
    private let reads: NativeLibraryReadCoordinator
    @ObservationIgnored private var libraryChangesTask: Task<Void, Never>?
    /// The library change stream, registered asynchronously after `init`. A
    /// load waits for it, so a commit after any load's read is never missed.
    @ObservationIgnored private let changeSubscription: Task<AsyncStream<Int64>, Never>
    public private(set) var lastCommandReceipt: NativeCommandReceipt?
    public private(set) var normalItemTypes: [ItemType] = []
    public private(set) var effectiveItemTypePolicy: DeckItemTypePolicy?
    /// The one scheduling snapshot for the selected scope. Everything the app
    /// says about what is due comes from here, so no two surfaces can disagree.
    public private(set) var scopeSummary: ScopeSummary = .empty
    private var loadedSummaryScope: DeckScope?
    public private(set) var maturityUnavailable = false
    /// True only until the pane first has something to show. Later reloads
    /// revise what is on screen in place; a progress view where the numbers
    /// were is not an improvement on numbers a moment out of date.
    public private(set) var isLoading = true
    public private(set) var errorMessage: String?
    /// The last `load` failure alone, without the maturity and damaged item
    /// type notices `errorMessage` also carries. Cleared by a successful load.
    public private(set) var loadFailure: String?

    private var hasLoaded = false
    private var itemTypesLoaded = false
    private var itemTypeWarning: String?
    private var loadedItemsScope: DeckScope?
    private var browseDataInvalidated = true
    public var needsInitialLoad: Bool { !hasLoaded }
    public var needsBrowseLoad: Bool {
        browseDataInvalidated || loadedItemsScope != cachedScope.filter
    }

    public var addItemTypeID: ItemType.ID?
    public var addItemDeckID: UUID?

    /// Browse-mode ordering, and the single ordering authority once items are
    /// loaded. Sorting stays local because a header click should not cost a
    /// query. The initial comparator mirrors `ItemSortOrder.createdAscending`,
    /// the order the store already returns.
    public static let defaultSort = [KeyPathComparator<SavedItemSummary>(\.createdAt, order: .forward)]
    public var tableSort = ItemBrowserFeatureModel.defaultSort {
        didSet { if tableSort != oldValue { sortLoadedItems() } }
    }
    @ObservationIgnored private var browseSortTask: Task<Void, Never>?
    private var browseSortGeneration = 0

    private func sortLoadedItems() {
        browseSortTask?.cancel()
        browseSortGeneration &+= 1
        let generation = browseSortGeneration
        let order = tableSort
        let rows = items
        // Preserve immediate ordering for short lists and keep large sorts
        // from blocking the native table's update cycle.
        if rows.count < 256 {
            items.sort(using: order)
            browseSortTask = nil
            return
        }
        browseSortTask = Task.detached(priority: .userInitiated) { [weak self] in
            let sorted = rows.sorted(using: order)
            guard !Task.isCancelled else { return }
            await self?.publishSortedItems(sorted, previous: rows, generation: generation)
        }
    }

    private func publishSortedItems(_ sorted: [SavedItemSummary], previous: [SavedItemSummary],
                                    generation: Int) {
        guard generation == browseSortGeneration else { return }
        browseSortTask = nil
        if items == previous { items = sorted }
    }

    public var searchText = "" {
        didSet { scheduleVisibleItemsRefresh() }
    }

    public var dueCount: Int { scopeSummary.dueNow }

    public func scopeSummary(for scope: DeckScope) -> ScopeSummary? {
        guard loadedSummaryScope == scope else { return nil }
        return scopeSummary
    }

    private func applyScopeSummary(_ summary: ScopeSummary, for scope: DeckScope) {
        if scopeSummary != summary { scopeSummary = summary }
        if loadedSummaryScope != scope { loadedSummaryScope = scope }
    }

    /// Items after the browse search, kept separate from `items` so a search
    /// never invalidates a selection or a lookup by identifier. Stored rather
    /// than computed: a table reads it several times per render pass, and each
    /// read would otherwise rescan every item.
    public private(set) var visibleItems: [SavedItemSummary] = []
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    private var searchGeneration = 0

    private func refreshVisibleItems() {
        scheduleVisibleItemsRefresh()
    }

    /// Search input is published immediately by `searchText`. The query is
    /// parsed here; library lookups (content index, decks, card states) run on
    /// the store's actor and row filtering leaves the main actor. Generation
    /// checks make rapid typing deterministic even when an older search
    /// finishes after a newer one.
    private func scheduleVisibleItemsRefresh() {
        searchTask?.cancel()
        searchGeneration &+= 1
        let generation = searchGeneration
        let query = LibrarySearchQuery(parsing: searchText)

        guard !query.isEmpty else {
            visibleItems = items
            searchTask = nil
            return
        }

        let snapshot = items
        let library = self.library
        searchTask = Task { [weak self] in
            guard let filtered = await LibrarySearchExecution.filter(snapshot, query: query, library: library),
                  !Task.isCancelled else { return }
            self?.publishVisibleItems(filtered, generation: generation)
        }
    }

    /// Possible duplicates of an item being created.
    public func possibleDuplicates(of item: Item) async -> [ItemDuplicateMatch] {
        await LibrarySearchExecution.possibleDuplicates(of: item, library: library)
    }

    private func publishVisibleItems(_ filtered: [SavedItemSummary], generation: Int) {
        guard generation == searchGeneration else { return }
        visibleItems = filtered
        searchTask = nil
    }

    /// Waits for the current search to settle, including a replacement scan
    /// scheduled by a library refresh while the first scan was running.
    public func waitForPendingSearch() async {
        while let task = browseSortTask ?? searchTask {
            await task.value
        }
    }

    public func courseProgress(in scope: DeckScope) async -> CourseProgress? {
        try? await (library as? any LibraryCourseStudying)?.courseProgress(in: scope)
    }

    /// Waiting and locked practice cards for scope home; nil when unavailable.
    public func practiceIntroductionCounts(in scope: DeckScope, asOf now: Date = .now) async -> PracticeIntroductionCounts? {
        try? await (library as? any LibraryPracticeProgressionReading)?.practiceIntroductionCounts(scope: scope, asOf: now)
    }

    /// The item's practice ladder; nil when it has no progression.
    public func practiceLadder(itemID: UUID, itemType: ItemType, asOf now: Date = .now) async throws -> StudyPracticeLadder? {
        try await StudyPracticeLadderLoader.load(itemID: itemID, itemType: itemType, library: library, now: now)
    }

    private let library: any LibraryBrowsing & LibraryItemMutating & LibraryItemTypeManaging
        & LibraryStudyResponses & LibraryCoordinatedItemEditing
    public let mediaStore: MediaStore?
    private let refreshesAutomatically: @MainActor () -> Bool

    /// - Parameter refreshesAutomatically: Asked on each committed library
    ///   change. When it returns false the change only marks the rows stale
    ///   and the next `load` reads them; iOS answers false during Study, so a
    ///   review never re-reads a hidden list.
    public init(
        library: any LibraryBrowsing & LibraryItemMutating & LibraryItemTypeManaging
            & LibraryStudyResponses & LibraryCoordinatedItemEditing,
        mediaStore: MediaStore?,
        reads: NativeLibraryReadCoordinator? = nil,
        refreshesAutomatically: @escaping @MainActor () -> Bool = { true }
    ) {
        self.library = library
        self.mediaStore = mediaStore
        self.refreshesAutomatically = refreshesAutomatically
        let reads = reads ?? NativeLibraryReadCoordinator(library: library)
        self.reads = reads
        let subscription = Task { await reads.invalidations() }
        changeSubscription = subscription
        libraryChangesTask = Task { [weak self] in
            for await _ in await subscription.value {
                guard !Task.isCancelled, let self else { return }
                browseDataInvalidated = true
                guard hasLoaded else { continue }
                invalidateItemTypes()
                guard self.refreshesAutomatically() else { continue }
                scheduleCommittedRefresh(browse: loadedItemsScope != nil)
            }
        }
    }

    deinit { libraryChangesTask?.cancel(); searchTask?.cancel(); browseSortTask?.cancel() }

    public var generatedDeckEditing: GeneratedDeckEditing { .init(library: library) }
    public func makeTypeChooser(deckID: UUID?) -> ItemTypeChooserFeatureModel {
        .init(authoring: .init(library: library), deckID: deckID)
    }
    public func authoringChoices(for deckID: UUID?) async throws -> AuthoringItemTypes {
        try await ItemTypeAuthoring(library: library).choices(for: deckID)
    }
    public func attachType(id: UUID, to deckID: UUID) async throws {
        try await ItemTypeAuthoring(library: library).attach(id: id, to: deckID)
    }
    public func item(id: UUID) async throws -> (item: Item, itemType: ItemType)? { try await library.item(id: id) }
    public func cardMaturityDetails(itemID: UUID) async throws -> [CardMaturityDetail] {
        try await library.cardMaturityDetails(itemID: itemID)
    }

    public var itemType: ItemType? {
        guard let addItemTypeID else { return nil }
        return itemTypes.first { $0.id == addItemTypeID }
    }

    public var policyItemTypes: [ItemType] {
        effectiveItemTypePolicy?.itemTypes ?? []
    }

    public var retainedItemType: ItemType? {
        guard let itemType,
              !policyItemTypes.contains(where: { $0.id == itemType.id }),
              !normalItemTypes.contains(where: { $0.id == itemType.id })
        else { return nil }
        return itemType
    }

    public func isRecommendedItemType(_ itemTypeID: UUID) -> Bool {
        effectiveItemTypePolicy?.defaultItemTypeID == itemTypeID
    }

    /// `asOf` is passed in so the sidebar and the detail pane read the same
    /// instant. Letting each surface call `.now` is what made them disagree.
    public func load(scope: StudyScope = .allDecks, asOf now: Date = .now) async {
        await load(scope: scope, asOf: now, browse: true)
    }

    public func loadHome(scope: StudyScope = .allDecks, asOf now: Date = .now) async {
        await load(scope: scope, asOf: now, browse: false)
    }

    private func load(scope: StudyScope, asOf now: Date, browse: Bool) async {
        updateCachedScope(scope)
        loadGeneration &+= 1
        let generation = loadGeneration
        isLoading = isLoading || !hasLoaded
        errorMessage = itemTypeWarning
        do {
            var demand: Set<NativeLibraryReadDemand> = [.summary]
            if browse { demand.insert(.browse) }
            if !itemTypesLoaded { demand.insert(.catalog) }
            _ = await changeSubscription.value
            let snapshot = try await reads.load(scope: scope.filter, demand: demand, asOf: now)
            guard generation == loadGeneration, cachedScope.filter == scope.filter else { return }
            if let catalog = snapshot.catalog {
                applyItemTypes(ItemTypeLoadResult(itemTypes: catalog.allItemTypes, corruptions: catalog.corruptions))
            }
            if let rows = snapshot.items {
                items = rows
                if tableSort != Self.defaultSort { sortLoadedItems() }
                loadedItemsScope = scope.filter
                browseDataInvalidated = false
            }
            if let summary = snapshot.summary { applyScopeSummary(summary, for: scope.filter) }
            maturityUnavailable = snapshot.maturityIssue != nil
            errorMessage = snapshot.maturityIssue.map(MaturityPresentation.unavailableMessage) ?? itemTypeWarning
            loadFailure = nil
            hasLoaded = true
        } catch {
            guard generation == loadGeneration else { return }
            errorMessage = UserFacingErrorMessages.message(from: error)
            loadFailure = errorMessage
        }
        if generation == loadGeneration { isLoading = false }
    }

    public func beginBrowseLoad() {
        if needsBrowseLoad {
            isLoading = true
        }
    }

    public func applyColdSnapshot(_ snapshot: ColdLibrarySnapshot, scope: StudyScope) {
        loadGeneration &+= 1
        updateCachedScope(scope)
        applyItemTypes(snapshot.itemTypes)
        // The snapshot arrives in creation order. Honor the browse comparator
        // for the same reason `load` does: this path also runs when only the
        // sidebar is uninitialized, and a chosen column order has to survive it.
        items = snapshot.items
        if tableSort != Self.defaultSort { sortLoadedItems() }
        applyScopeSummary(snapshot.selectedScopeSummary, for: scope.filter)
        hasLoaded = true
        loadedItemsScope = scope.filter
        browseDataInvalidated = false
        isLoading = false
    }

    public func applyColdHomeSnapshot(
        _ snapshot: ColdLibraryHomeSnapshot,
        scope: StudyScope
    ) {
        loadGeneration &+= 1
        updateCachedScope(scope)
        applyItemTypes(snapshot.itemTypes)
        items = []
        loadedItemsScope = nil
        browseDataInvalidated = true
        applyScopeSummary(snapshot.selectedScopeSummary, for: scope.filter)
        hasLoaded = true
        isLoading = false
    }

    private func applyItemTypes(_ result: ItemTypeLoadResult) {
        itemTypes = result.itemTypes
        normalItemTypes = result.itemTypes
        if addItemTypeID == nil
            || !itemTypes.contains(where: { $0.id == addItemTypeID }) {
            addItemTypeID = itemTypes.first?.id
        }
        if result.corruptions.isEmpty {
            itemTypeWarning = nil
        } else {
            let count = result.corruptions.count
            itemTypeWarning = count == 1
                ? "One damaged item type and its linked items were skipped. Open Item Types to archive the original and repair it."
                : "\(count) damaged item types and their linked items were skipped. Open Item Types to archive the originals and repair them."
        }
        errorMessage = itemTypeWarning
        itemTypesLoaded = true
    }

    public func invalidateItemTypes() {
        itemTypesLoaded = false
    }

    /// Applies committed rows by identity. A deck browser resolves descendant
    /// membership through the shared read coordinator.
    public func applyImportedItems(
        _ imported: [SavedItemSummary],
        scope: StudyScope,
        asOf now: Date = .now
    ) async {
        loadGeneration &+= 1
        errorMessage = nil
        cachedScope = scope
        let importedIDs = Set(imported.map(\.id))
        items.removeAll { importedIDs.contains($0.id) }
        switch scope.filter {
        case .allDecks, .unassigned:
            let visibleImported = scope.filter == .unassigned ? imported.filter { $0.deckID == nil } : imported
            let sortedImported = visibleImported.sorted(using: tableSort)
            var updated = items
            if let last = updated.last,
               let first = sortedImported.first,
               compareUsingTableSort(last, first) == .orderedDescending {
                updated.append(contentsOf: sortedImported)
                updated.sort(using: tableSort)
            } else {
                // Native imports are normally newer than the loaded library,
                // so created-ascending order can append without sorting every
                // existing row again.
                updated.append(contentsOf: sortedImported)
            }
            items = updated
        case .deck:
            await load(scope: scope, asOf: now)
        }
        guard scope.filter == currentScopeFilter() else { return }
        let generation = loadGeneration
        do {
            let summary = try await library.scopeSummary(scope: scope.filter, asOf: now)
            guard generation == loadGeneration else { return }
            applyScopeSummary(summary, for: scope.filter)
        } catch {
            guard generation == loadGeneration else { return }
            errorMessage = UserFacingErrorMessages.message(from: error)
        }
    }

    private func compareUsingTableSort(
        _ lhs: SavedItemSummary,
        _ rhs: SavedItemSummary
    ) -> ComparisonResult {
        for comparator in tableSort {
            let result = comparator.compare(lhs, rhs)
            if result != .orderedSame {
                return result
            }
        }
        return .orderedSame
    }

    /// Resolves authoring choices only after the destination deck is known.
    /// An ambiguous imported policy intentionally leaves the selection empty.
    public func configureAddItem(for deckID: UUID?, resolveSelection: Bool = true) async {
        authoringLoadGeneration += 1
        let generation = authoringLoadGeneration
        errorMessage = nil
        do {
            let catalog = try await library.loadItemTypeCatalog()
            let choices = try await library.authoringItemTypes(for: deckID)
            let libraryID = try await library.libraryID()
            guard generation == authoringLoadGeneration else { return }
            itemTypes = catalog.allItemTypes
            normalItemTypes = []
            effectiveItemTypePolicy = DeckItemTypePolicy(sourceDeckID: choices.sourceDeckID ?? deckID ?? libraryID,
                itemTypes: choices.itemTypes, defaultItemTypeID: choices.defaultItemTypeID)
            guard resolveSelection else { return }
            addItemTypeID = AuthoringTypeMemory().selection(libraryID: libraryID, deckID: deckID, choices: choices)
        } catch {
            guard generation == authoringLoadGeneration else { return }
            errorMessage = UserFacingErrorMessages.message(from: error)
        }
    }

    /// Field-by-field form of `addItem(_:deckID:)`; `tags` replace the
    /// snapshot's.
    public func addItem(
        fieldSpans: [UUID: [Span]],
        fieldText: [UUID: String] = [:],
        fieldMedia: [UUID: MediaRef] = [:],
        fieldMediaAltText: [UUID: String] = [:],
        fieldClozeBlanks: [UUID: [ClozeSpan]] = [:],
        fieldOcclusions: [UUID: ImageOcclusionContent] = [:],
        listRows: [UUID: [ItemListRow]] = [:],
        fieldDocuments: [UUID: RichDocument] = [:],
        deckID: UUID? = nil,
        tags: [String] = []
    ) async -> Bool {
        await addItem(ItemEditorSnapshot(fieldSpans: fieldSpans, fieldText: fieldText, fieldMedia: fieldMedia,
            fieldMediaAltText: fieldMediaAltText, fieldClozeBlanks: fieldClozeBlanks,
            fieldOcclusions: fieldOcclusions, listRows: listRows, fieldDocuments: fieldDocuments, tags: tags), deckID: deckID)
    }

    /// Saves the editor's snapshot as a new item of the selected type. The
    /// snapshot becomes an `ItemEditorDraft`, the input both shells' New Item
    /// forms save through `LibraryItemCommands.create(_:)`.
    public func addItem(_ snapshot: ItemEditorSnapshot, deckID: UUID? = nil) async -> Bool {
        errorMessage = nil
        guard let itemType else {
            errorMessage = "No item type is available."
            return false
        }

        let resolvedDeckID = deckID ?? addItemDeckID

        do {
            var draft = ItemEditorDraft(newItemOf: itemType, deckID: resolvedDeckID)
            draft.snapshot = snapshot
            let rememberedLibraryID = try? await library.libraryID()
            let selectedScope = currentScopeFilter()
            let destinationIsVisible = await scopeContains(deckID: resolvedDeckID, scope: selectedScope)
            guard let saved = try await commands.create(draft) else { scheduleCommittedRefresh(browse: true); return true }
            if let libraryID = rememberedLibraryID {
                AuthoringTypeMemory().remember(itemType.id, libraryID: libraryID, deckID: resolvedDeckID)
            }
            if selectedScope == currentScopeFilter(), destinationIsVisible == true {
                items.removeAll { $0.id == saved.id }
                items.append(saved)
                items.sort(using: tableSort)
            }
            scheduleCommittedRefresh(browse: selectedScope != currentScopeFilter() || destinationIsVisible == nil)
            return true
        } catch DatabaseError.requiredFieldEmpty(let field) {
            errorMessage = "\(field) is required."
            return false
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
            return false
        }
    }

    public func updateItem(
        id: UUID,
        fieldSpans: [UUID: [Span]],
        fieldText: [UUID: String] = [:],
        fieldMedia: [UUID: MediaRef] = [:],
        fieldMediaAltText: [UUID: String] = [:],
        fieldClozeBlanks: [UUID: [ClozeSpan]] = [:],
        fieldOcclusions: [UUID: ImageOcclusionContent] = [:],
        listRows: [UUID: [ItemListRow]]? = nil,
        fieldDocuments: [UUID: RichDocument]? = nil,
        tags: [String]? = nil
    ) async -> Bool {
        errorMessage = nil

        do {
            guard let stored = try await library.item(id: id) else {
                throw ItemEditingError.missingItem
            }

            var draft = ItemEditorDraft(item: stored.item, itemType: stored.itemType)
            draft.snapshot = ItemEditorSnapshot(fieldSpans: fieldSpans, fieldText: fieldText,
                fieldMedia: fieldMedia, fieldMediaAltText: fieldMediaAltText,
                fieldClozeBlanks: fieldClozeBlanks, fieldOcclusions: fieldOcclusions, listRows: listRows ?? draft.snapshot.listRows,
                fieldDocuments: fieldDocuments ?? draft.snapshot.fieldDocuments,
                tags: tags ?? draft.snapshot.tags)
            let item = try draft.item()
            guard let saved = try await commands.commitEdit(item, stored: stored).row else {
                scheduleCommittedRefresh(browse: true); return true
            }
            if let index = items.firstIndex(where: { $0.id == saved.id }) {
                items[index] = saved
            }
            scheduleCommittedRefresh()
            return true
        } catch DatabaseError.requiredFieldEmpty(let field) {
            errorMessage = "\(field) is required."
            return false
        } catch ItemEditingError.missingItem {
            errorMessage = "This item no longer exists."
            return false
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
            return false
        }
    }

    public func deleteItem(id: UUID, scope: StudyScope = .allDecks) async -> Bool {
        await deleteItems(ids: [id], scope: scope) == 1
    }

    public func deleteAllUnassigned(scope: StudyScope = .unassigned) async -> Int {
        errorMessage = nil
        do {
            let outcome = try await commands.perform("delete-unassigned") { try await library.deleteAllUnassignedItems() }
            let deleted = outcome.value ?? outcome.affectedCount ?? 0
            items.removeAll { $0.deckID == nil }
            scheduleCommittedRefresh()
            return deleted
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
            return 0
        }
    }

    /// Removes an item's source; fields, cards, and schedules are unchanged.
    public func removeSource(itemID: UUID) async -> Bool {
        errorMessage = nil
        do {
            try await commands.removeSource(itemID: itemID)
            scheduleCommittedRefresh(browse: true)
            return true
        } catch DatabaseError.itemNotFound {
            errorMessage = "This item no longer exists."
            return false
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
            return false
        }
    }

    public func moveItem(id: UUID, to deckID: UUID?, scope: StudyScope = .allDecks, asOf now: Date = .now) async -> Bool {
        await moveItems(ids: [id], to: deckID, scope: scope, asOf: now) == 1
    }

    /// Selection validation and all assignments commit together.
    @discardableResult
    public func moveItems(ids: Set<UUID>, to deckID: UUID?, scope: StudyScope = .allDecks,
        asOf now: Date = .now) async -> Int {
        errorMessage = nil
        do {
            let rows = items
            _ = try NativeLibraryCommands.selection(ids, rows: rows)
            let selectedScope = currentScopeFilter()
            let destinationIsVisible = await scopeContains(deckID: deckID, scope: selectedScope)
            let moved = try await commands.move(ids, rows: rows, to: deckID, organizer: organizer)
            // Publish the committed selection before any optional read. A journal
            // reload can supersede another reload while either is suspended.
            if selectedScope == currentScopeFilter() {
                items = items.compactMap { row in
                    guard ids.contains(row.id) else { return row }
                    guard destinationIsVisible == true else { return nil }
                    return SavedItemSummary(id: row.id, itemTypeID: row.itemTypeID,
                        itemTypeName: row.itemTypeName, title: row.title, subtitle: row.subtitle,
                        cardCount: row.cardCount, deckID: deckID, createdAt: row.createdAt,
                        schedule: row.schedule, tags: row.tags)
                }
            }
            scheduleCommittedRefresh(browse: true, asOf: now)
            return moved
        } catch { errorMessage = UserFacingErrorMessages.message(from: error); return 0 }
    }

    // MARK: - Commands, bulk organization, and undo

    /// Shared item commands. Read snapshots overlapping a command are
    /// invalidated; recovery warnings join the browser banner.
    @ObservationIgnored private lazy var commands = LibraryItemCommands(library: library,
        commandBoundary: { [weak self] in self?.loadGeneration &+= 1 },
        commandFinished: { [weak self] receipt, warnings in self?.recordCommand(receipt, warnings: warnings) })

    /// Shared batch commands and undo token, with the same boundary.
    @ObservationIgnored public private(set) lazy var organizer = LibraryItemOrganizer(library: library,
        commandBoundary: { [weak self] in self?.loadGeneration &+= 1 },
        commandFinished: { [weak self] receipt, warnings in self?.recordCommand(receipt, warnings: warnings) })

    private func recordCommand(_ receipt: NativeCommandReceipt?, warnings: [String]) {
        lastCommandReceipt = receipt
        if let warning = warnings.first { errorMessage = warning }
    }

    /// The latest undoable batch and its result, shown in the browser until
    /// another batch replaces it or the learner dismisses it.
    public var lastOrganizationBatch: ItemBatchReceipt? { organizer.lastBatch }
    public var organizationMessage: String? { organizer.message }
    public var supportsItemOrganization: Bool { organizer.isSupported }

    @discardableResult
    public func changeTag(_ tag: String, adding: Bool, itemIDs: Set<UUID>, asOf now: Date = .now) async -> Bool {
        await runBatch(asOf: now) { try await $0.changeTag(tag, adding: adding, itemIDs: itemIDs, asOf: now) }
    }

    @discardableResult
    public func setItemsSuspended(_ itemIDs: Set<UUID>, isSuspended: Bool, asOf now: Date = .now) async -> Bool {
        await runBatch(asOf: now) { try await $0.setSuspended(itemIDs, isSuspended: isSuspended, asOf: now) }
    }

    public func forgetImpact(_ itemIDs: Set<UUID>) async -> ItemForgetImpact? {
        do { return try await organizer.forgetImpact(itemIDs) }
        catch { errorMessage = UserFacingErrorMessages.message(from: error); return nil }
    }

    @discardableResult
    public func forgetItems(_ itemIDs: Set<UUID>, asOf now: Date = .now) async -> Bool {
        await runBatch(asOf: now) { try await $0.forget(itemIDs, asOf: now) }
    }

    public func tagUsage() async -> [TagUsage] {
        do { return try await organizer.tagUsage() }
        catch { errorMessage = UserFacingErrorMessages.message(from: error); return [] }
    }

    /// Renaming onto an existing tag merges the two.
    @discardableResult
    public func renameTag(_ source: String, to destination: String, asOf now: Date = .now) async -> Bool {
        await runBatch(asOf: now) { try await $0.renameTag(source, to: destination, asOf: now) }
    }

    @discardableResult
    public func removeTag(_ tag: String, asOf now: Date = .now) async -> Bool {
        await runBatch(asOf: now) { try await $0.removeTag(tag, asOf: now) }
    }

    public func undoLastOrganizationBatch(asOf now: Date = .now) async {
        guard lastOrganizationBatch != nil else { return }
        await runBatch(asOf: now) { try await $0.undoLastBatch(asOf: now) }
    }

    public func dismissOrganizationMessage() { organizer.dismissMessage() }

    @discardableResult
    private func runBatch<Result>(asOf now: Date,
                                  _ operation: (LibraryItemOrganizer) async throws -> Result) async -> Bool {
        errorMessage = nil
        do {
            _ = try await operation(organizer)
            scheduleCommittedRefresh(browse: true, asOf: now)
            return true
        } catch { errorMessage = UserFacingErrorMessages.message(from: error); return false }
    }

    /// Acknowledges the selected rows at their cards' current lapse counts,
    /// then patches only those rows and the loaded scope summary.
    public func markRepeatedLapsesOK(
        itemIDs: Set<UUID>,
        asOf now: Date = .now
    ) async -> Int? {
        guard !itemIDs.isEmpty else { return 0 }
        errorMessage = nil
        do {
            let acknowledgedCards = try await library.acknowledgeRepeatedLapses(
                itemIDs: itemIDs,
                asOf: now
            )
            await refreshSchedules(for: itemIDs, asOf: now)
            return acknowledgedCards
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
            return nil
        }
    }

    @discardableResult
    public func deleteItems(ids: Set<UUID>, scope: StudyScope = .allDecks, asOf now: Date = .now) async -> Int {
        errorMessage = nil
        do {
            let deleted = try await commands.delete(ids, asOf: now)
            items.removeAll { ids.contains($0.id) }
            scheduleCommittedRefresh(asOf: now)
            return deleted
        } catch { errorMessage = UserFacingErrorMessages.message(from: error); return 0 }
    }

    public func studyResponseCount(itemIDs: Set<UUID>) async -> Int {
        do {
            return try await library.studyResponseCount(itemIDs: itemIDs)
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
            return 0
        }
    }

    private struct CommittedRefresh: Sendable {
        let scope: DeckScope
        let generation: UInt64
        let asOf: Date
        let browse: Bool
    }

    @ObservationIgnored private lazy var committedSummaryRefresh = LatestAsyncWork<CommittedRefresh> { [weak self] request in
        await self?.refreshCommittedSummary(request)
    }

    public func awaitReadModels() async { await committedSummaryRefresh.waitUntilSettled() }

    private func scheduleCommittedRefresh(browse: Bool = false, asOf now: Date = .now) {
        if browse { browseDataInvalidated = true }
        let needsRows = browse || (browseDataInvalidated && loadedItemsScope != nil)
        committedSummaryRefresh.request(CommittedRefresh(scope: currentScopeFilter(),
            generation: loadGeneration, asOf: now, browse: needsRows))
    }

    private func refreshCommittedSummary(_ request: CommittedRefresh) async {
        guard request.generation == loadGeneration, request.scope == currentScopeFilter() else { return }
        do {
            var demand: Set<NativeLibraryReadDemand> = [.summary]
            if request.browse { demand.insert(.browse) }
            if !itemTypesLoaded { demand.insert(.catalog) }
            let snapshot = try await reads.load(scope: request.scope, demand: demand, asOf: request.asOf)
            guard request.generation == loadGeneration, request.scope == currentScopeFilter() else { return }
            if let catalog = snapshot.catalog {
                applyItemTypes(ItemTypeLoadResult(itemTypes: catalog.allItemTypes, corruptions: catalog.corruptions))
            }
            if let rows = snapshot.items {
                items = rows
                if tableSort != Self.defaultSort { sortLoadedItems() }
                loadedItemsScope = request.scope
                browseDataInvalidated = false
            }
            if let summary = snapshot.summary { applyScopeSummary(summary, for: request.scope) }
            maturityUnavailable = snapshot.maturityIssue != nil
            errorMessage = snapshot.maturityIssue.map(MaturityPresentation.unavailableMessage) ?? itemTypeWarning
        } catch {
            guard request.generation == loadGeneration, request.scope == currentScopeFilter() else { return }
            errorMessage = "Saved. Refresh could not finish: " + UserFacingErrorMessages.message(from: error)
        }
    }

    /// Resolve descendant membership before committing, so publishing a move
    /// never waits for a read after the durable write. Older adapters may leave
    /// ancestry unknown; their optional browse refresh supplies the final rows.
    private func scopeContains(deckID: UUID?, scope: DeckScope) async -> Bool? {
        switch scope {
        case .allDecks: return true
        case .unassigned: return deckID == nil
        case let .deck(root, includeDescendants):
            guard var candidate = deckID else { return false }
            if candidate == root { return true }
            guard includeDescendants else { return false }
            guard let decks = library as? any LibraryDeckManaging else { return nil }
            var visited: Set<UUID> = []
            while visited.insert(candidate).inserted {
                guard let deck = try? await decks.deck(id: candidate) else { return nil }
                guard let parent = deck.parentID else { return false }
                if parent == root { return true }
                candidate = parent
            }
            return false
        }
    }

    private var cachedScope: StudyScope = .allDecks

    private func currentScopeFilter() -> DeckScope {
        cachedScope.filter
    }

    public func setCachedScope(_ scope: StudyScope) {
        updateCachedScope(scope)
    }

    private func updateCachedScope(_ scope: StudyScope) {
        if cachedScope.filter != scope.filter {
            loadGeneration &+= 1
            browseDataInvalidated = true
        }
        cachedScope = scope
    }

    /// Re-reads the scheduling snapshot for the loaded scope without touching
    /// `isLoading` or the error banner. Cards come due while the app sits idle,
    /// so this is the path that keeps the headline honest between reloads.
    public func refreshCounts(asOf now: Date = .now) async {
        let scope = currentScopeFilter()
        let generation = loadGeneration
        guard hasLoaded,
              let summary = try? await library.scopeSummary(
                  scope: scope,
                  asOf: now
              )
        else { return }

        guard generation == loadGeneration, scope == currentScopeFilter() else { return }
        applyScopeSummary(summary, for: scope)
    }

    /// Sync can change row content and schedules as well as the headline. Keep
    /// an unloaded browser lazy; update already-visible rows without a spinner.
    public func refreshAfterSync(asOf now: Date = .now) async {
        invalidateItemTypes()
        browseDataInvalidated = true
        if loadedItemsScope != nil {
            await load(scope: cachedScope, asOf: now)
        } else {
            await refreshCounts(asOf: now)
        }
    }

    /// Patches browse schedule columns for specific items without reloading the
    /// whole list. Used after study when titles and membership are unchanged.
    public func refreshSchedules(for itemIDs: Set<UUID>, asOf now: Date = .now) async {
        guard hasLoaded, !itemIDs.isEmpty else { return }
        guard let schedules = try? await library.itemBrowseSchedules(itemIDs: Array(itemIDs)) else {
            return
        }

        var updated = items
        for index in updated.indices {
            let id = updated[index].id
            guard itemIDs.contains(id), let browseSchedule = schedules[id] else { continue }
            let existing = updated[index]
            updated[index] = SavedItemSummary(
                id: existing.id,
                itemTypeID: existing.itemTypeID,
                itemTypeName: existing.itemTypeName,
                title: existing.title,
                subtitle: existing.subtitle,
                cardCount: browseSchedule.cardCount,
                deckID: existing.deckID,
                createdAt: existing.createdAt,
                schedule: browseSchedule.schedule,
                tags: existing.tags
            )
        }
        items = updated
        await refreshCounts(asOf: now)
    }
}
