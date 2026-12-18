import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Observation

public enum ItemTypesFeatureLoadState: Sendable, Equatable {
    case loading
    case ready
    case failed(UserFacingError)
}

public enum ItemTypesFeatureError: LocalizedError, Sendable, Equatable {
    case noSelection
    case itemTypeNotFound(UUID)
    case readOnlyItemType
    case includedItemTypeRequired
    case invalidDraft([ItemTypeStudioValidationIssue])
    case finalCardSetupRequired
    case staleSavePreparation
    case itemTypeHasItems(Int)
    case deletionFailed

    public var errorDescription: String? {
        switch self {
        case .noSelection:
            "Select an item type first."
        case .itemTypeNotFound:
            "The selected item type is no longer available."
        case .readOnlyItemType:
            "Deck-provided item types are read-only. Unlock or duplicate this definition to edit it."
        case .includedItemTypeRequired:
            "Select an item type provided by a deck."
        case .invalidDraft:
            "Fix the highlighted Item Type Studio errors before saving."
        case .finalCardSetupRequired:
            "An item type must have at least one Card setup."
        case .staleSavePreparation:
            "The draft changed after its save impact was prepared. Review the changes and save again."
        case let .itemTypeHasItems(count):
            "Remove the \(count) existing item\(count == 1 ? "" : "s") before deleting this item type."
        case .deletionFailed:
            "The item type was not deleted."
        }
    }
}

/// One field changed in place while retaining its stable identity.
public struct ItemTypeStudioFieldUpdate: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let previousName: String
    public let updatedName: String
    public let previousType: FieldType
    public let updatedType: FieldType
    public let previousRequired: Bool
    public let updatedRequired: Bool

    public init(previous: FieldDef, updated: FieldDef) {
        id = previous.id
        previousName = previous.name
        updatedName = updated.name
        previousType = previous.type
        updatedType = updated.type
        previousRequired = previous.isRequired
        updatedRequired = updated.isRequired
    }
}

/// A Card setup removal and the generated-card state that the atomic repository
/// update will retire. Persistent spoken responses are counted separately so a
/// shell can request explicit confirmation before committing the same update.
public struct ItemTypeStudioCardSetupRemoval: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }

    public var retiresGeneratedCards: Bool { true }
}

public struct ItemTypeStudioSaveImpact: Sendable, Equatable {
    public let linkedDeckPaths: [String]
    public let removedFields: [FieldDef]
    public let changedFields: [ItemTypeStudioFieldUpdate]
    public let schemaChange: ItemTypeSchemaChangeImpact
    public let removedCardSetups: [ItemTypeStudioCardSetupRemoval]
    /// Presentation-safe count. Exact card identities stay in the private save
    /// authorization and are never exposed to Studio views.
    public let generatedCardRetirementCount: Int
    public let persistentSpokenResponseCount: Int
    public let cardCreationPreview: CardCreationPreview?
    public let removedSharedRows: [String]

    public init(
        removedFields: [FieldDef],
        changedFields: [ItemTypeStudioFieldUpdate],
        schemaChange: ItemTypeSchemaChangeImpact,
        removedCardSetups: [ItemTypeStudioCardSetupRemoval],
        generatedCardRetirementCount: Int,
        persistentSpokenResponseCount: Int,
        linkedDeckPaths: [String] = [],
        cardCreationPreview: CardCreationPreview? = nil,
        removedSharedRows: [String] = []
    ) {
        self.linkedDeckPaths = linkedDeckPaths
        self.cardCreationPreview = cardCreationPreview
        self.removedSharedRows = removedSharedRows
        self.removedFields = removedFields
        self.changedFields = changedFields
        self.schemaChange = schemaChange
        self.removedCardSetups = removedCardSetups
        self.generatedCardRetirementCount = generatedCardRetirementCount
        self.persistentSpokenResponseCount = persistentSpokenResponseCount
    }

    public var retiresGeneratedCards: Bool { generatedCardRetirementCount > 0 }

    /// Whether a platform should present the final Save action as destructive.
    /// Generated-card retirement can result from retained setup edits, so it
    /// must not be inferred only from removed Card setups.
    public var isDestructive: Bool {
        !removedFields.isEmpty
            || !removedSharedRows.isEmpty
            || !removedCardSetups.isEmpty
            || generatedCardRetirementCount > 0
            || persistentSpokenResponseCount > 0
            || schemaChange.requiresConfirmation
    }

    public var requiresConfirmation: Bool {
        cardCreationPreview.map { $0.added > 0 || $0.retired > 0 } == true
            || linkedDeckPaths.count > 1
            || !removedSharedRows.isEmpty
            || schemaChange.requiresConfirmation
            || !removedCardSetups.isEmpty
            || generatedCardRetirementCount > 0
            || persistentSpokenResponseCount > 0
    }

    public static let none = ItemTypeStudioSaveImpact(
        removedFields: [],
        changedFields: [],
        schemaChange: ItemTypeSchemaChangeImpact(
            affectedItemCount: 0,
            removedPopulatedFields: [],
            typeChangedPopulatedFields: []
        ),
        removedCardSetups: [],
        generatedCardRetirementCount: 0,
        persistentSpokenResponseCount: 0
    )
}

/// Immutable result of validation and impact calculation. `commitSave` accepts
/// only a preparation matching the active draft, preventing a stale confirmation
/// from authorizing later changes.
public struct ItemTypeStudioSavePreparation: Sendable, Equatable {
    public let candidate: ItemType
    public let impact: ItemTypeStudioSaveImpact

    fileprivate let originalSnapshot: ItemType?
    fileprivate let updateAuthorization: ItemTypeUpdateAuthorization?

    fileprivate init(
        candidate: ItemType,
        originalSnapshot: ItemType?,
        impact: ItemTypeStudioSaveImpact,
        updateAuthorization: ItemTypeUpdateAuthorization?
    ) {
        self.candidate = candidate
        self.originalSnapshot = originalSnapshot
        self.impact = impact
        self.updateAuthorization = updateAuthorization
    }

    public var createsItemType: Bool { originalSnapshot == nil }
}

/// Shared Item Type Studio workflow for macOS and iOS. This type owns all
/// item-type repository mutations so fields and Card setups are persisted as
/// one complete `ItemType` update instead of independent template mutations.
@MainActor @Observable
public final class ItemTypesFeatureModel {
    public private(set) var itemTypes: [ItemType] = []
    public private(set) var includedItemTypeGroups: [IncludedItemTypeGroup] = []
    public private(set) var corruptedDefinitions: [QuarantinedItemTypeDefinition] = []
    public private(set) var loadState: ItemTypesFeatureLoadState = .loading
    public private(set) var selectedItemTypeID: UUID?
    public var studioDraft: ItemTypeStudioDraft?
    public private(set) var studioSampleItems: [Item] = []
    public private(set) var studioSampleMediaStore: MediaStore?
    public var selectedStudioSampleID: UUID?
    public var studioSampleItem: Item? {
        studioSampleItems.first { $0.id == selectedStudioSampleID } ?? studioSampleItems.first
    }
    @ObservationIgnored private var studioSampleTask: Task<Void, Never>?
    public private(set) var decks: [DeckSummary] = []
    public var destinationDeckID: UUID?
    public var creationDeckID: UUID?
    public var createsSharedType = true
    public private(set) var needsOrganization: [ItemType] = []
    /// One row per definition, even when several decks link the same type.
    /// The catalog's deck scope is already applied when its sources are loaded.
    public var catalogItemTypes: [ItemType] {
        let types = itemTypes + includedItemTypeGroups.flatMap(\.itemTypes) + needsOrganization
        var seen = Set<UUID>()
        return types.filter { seen.insert($0.id).inserted }.sorted { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
        }
    }

    public func needsCatalogPlacement(id: UUID) -> Bool {
        needsOrganization.contains { $0.id == id }
    }

    public var hasCatalogTypes: Bool {
        !itemTypes.isEmpty || !includedItemTypeGroups.isEmpty || !needsOrganization.isEmpty
    }
    public var refreshWarning: String? {
        let warnings = [catalogRefreshWarning, ownerRefreshWarning].compactMap { $0 }
        return warnings.isEmpty ? nil : warnings.joined(separator: "\n")
    }
    private var catalogRefreshWarning: String?
    private var ownerRefreshWarning: String?
    private typealias OwnerRefresh = @MainActor @Sendable () async throws -> Void
    @ObservationIgnored private var ownerRefreshWorker: LatestAsyncWork<OwnerRefresh>?
    @ObservationIgnored private var catalogRefreshWorker: LatestAsyncWork<Void>?
    private var catalogReadGeneration: UInt64 = 0
    private var readOnlyIDs: Set<UUID> = []
    private var committedTypes: [UUID: ItemType] = [:]

    private let library: any LibraryBrowsing
        & LibraryItemTypeManaging
        & LibraryItemTypeEditingSafeguarding
        & LibraryItemTypeStudioSaving
    private let errorMapper: any UserFacingErrorMapping

    public init(
        library: any LibraryBrowsing
            & LibraryItemTypeManaging
            & LibraryItemTypeEditingSafeguarding
            & LibraryItemTypeStudioSaving,
        errorMapper: any UserFacingErrorMapping = DefaultUserFacingErrorMapper()
    ) {
        self.library = library
        self.errorMapper = errorMapper
    }

    public var selectedItemType: ItemType? {
        guard let selectedItemTypeID else { return nil }
        return committedTypes[selectedItemTypeID] ?? itemTypes.first { $0.id == selectedItemTypeID }
            ?? needsOrganization.first { $0.id == selectedItemTypeID }
            ?? includedItemTypeGroups.lazy
                .flatMap(\.itemTypes)
                .first { $0.id == selectedItemTypeID }
    }

    public var selectedIncludedGroup: IncludedItemTypeGroup? {
        guard let selectedItemTypeID else { return nil }
        return includedItemTypeGroups.first { group in
            group.itemTypes.contains { $0.id == selectedItemTypeID }
        }
    }

    public var isSelectedItemTypeReadOnly: Bool { selectedItemTypeID.map(readOnlyIDs.contains) ?? false }

    public func load() async {
        loadState = .loading
        do {
            try await reloadCatalog(selecting: selectedItemTypeID)
            catalogRefreshWarning = nil
            loadState = .ready
        } catch {
            loadState = .failed(errorMapper.map(error))
        }
    }

    public func selectItemType(id: UUID?) {
        guard let id else {
            selectedItemTypeID = nil
            return
        }
        guard itemType(id: id) != nil else { return }
        selectedItemTypeID = id
    }

    public func beginCreatingItemType(id: UUID = UUID(), imageOcclusion: Bool = false) {
        beginCreatingItemType(id: id, starter: imageOcclusion ? .imageOcclusion : .basic)
    }

    /// Opens an unsaved draft copied from a gallery starter. Nothing is
    /// persisted until Save, and the saved type is ordinary and editable.
    public func beginCreatingItemType(id: UUID = UUID(), starter: ItemTypeStarter) {
        if let destinationDeckID { creationDeckID = destinationDeckID }
        selectedItemTypeID = nil
        clearStudioSample()
        studioDraft = starter.makeDraft(id: id)
    }

    @discardableResult
    public func beginEditingSelectedItemType() -> Bool {
        guard let selectedItemType else { return false }
        studioDraft = ItemTypeStudioDraft(itemType: selectedItemType)
        loadStudioSample(for: selectedItemType.id)
        return true
    }

    public func discardStudioDraft() {
        clearStudioSample()
        studioDraft = nil
    }

    public func setStudioSampleItem(_ item: Item) {
        guard studioDraft?.id == item.itemTypeID,
              let index = studioSampleItems.firstIndex(where: { $0.id == item.id }) else { return }
        studioSampleItems[index] = item
    }

    private func clearStudioSample() {
        studioSampleTask?.cancel()
        studioSampleTask = nil
        studioSampleItems = []
        selectedStudioSampleID = nil
        studioSampleMediaStore = nil
    }

    private func loadStudioSample(for itemTypeID: UUID) {
        clearStudioSample()
        guard let source = library as? any LibraryItemTypeStudioSampling else { return }
        let mediaSource = library as? any LibraryBootstrapping
        studioSampleTask = Task { [weak self] in
            async let samples = try? source.studioSampleItems(itemTypeID: itemTypeID)
            async let media = mediaSource?.mediaStore()
            let (items, store) = await (samples, media)
            guard !Task.isCancelled, self?.studioDraft?.id == itemTypeID else { return }
            self?.studioSampleItems = items ?? []
            self?.studioSampleMediaStore = store
            self?.studioSampleTask = nil
        }
    }

    /// Validates the entire candidate and obtains every persistence impact
    /// before any repository mutation occurs.
    public func prepareSave() async throws -> ItemTypeStudioSavePreparation {
        guard let draft = studioDraft else { throw ItemTypesFeatureError.noSelection }
        guard draft.cardSetups.isEmpty == false else {
            throw ItemTypesFeatureError.finalCardSetupRequired
        }
        guard draft.validationIssues.isEmpty else {
            throw ItemTypesFeatureError.invalidDraft(draft.validationIssues)
        }

        let candidate = try draft.candidateItemType()
        guard candidate.templates.isEmpty == false else {
            throw ItemTypesFeatureError.finalCardSetupRequired
        }

        guard let original = draft.originalSnapshot else {
            return ItemTypeStudioSavePreparation(
                candidate: candidate,
                originalSnapshot: nil,
                impact: .none,
                updateAuthorization: nil
            )
        }
        guard isReadOnlyItemType(id: original.id) == false else {
            throw ItemTypesFeatureError.readOnlyItemType
        }
        guard itemType(id: original.id) != nil else {
            throw ItemTypesFeatureError.itemTypeNotFound(original.id)
        }

        let authorization = try await library.prepareItemTypeUpdateAuthorization(
            from: original,
            to: candidate
        )
        let updatedFields = Dictionary(uniqueKeysWithValues: candidate.fields.map { ($0.id, $0) })
        let removedFields = original.fields.filter { updatedFields[$0.id] == nil }
        let removedSharedRows = original.lists.compactMap { previous -> String? in
            guard let rows = previous.sharedRows, !rows.isEmpty else { return nil }
            let updatedRows = candidate.lists.first { $0.id == previous.id }?.sharedRows ?? []
            let retained = Set(updatedRows.map(\.id))
            let removed = rows.filter { !retained.contains($0.id) }
            guard !removed.isEmpty else { return nil }
            let labels = removed.prefix(3).map { PracticeProgression.rowLabel($0, in: previous) }.joined(separator: ", ")
            let more = removed.count > 3 ? " and \(removed.count - 3) more" : ""
            return "\(previous.name) · \(labels)\(more)"
        }
        let changedFields = original.fields.compactMap { previous -> ItemTypeStudioFieldUpdate? in
            guard let updated = updatedFields[previous.id], updated != previous else { return nil }
            return ItemTypeStudioFieldUpdate(previous: previous, updated: updated)
        }
        let removedCardSetups: [ItemTypeStudioCardSetupRemoval]
        let linkedPaths: [String]
        if authorization.hasExistingCards, candidate != original {
            let candidateSetupIDs = Set(candidate.templates.map(\.id))
            removedCardSetups = original.templates.compactMap { template in
                guard !candidateSetupIDs.contains(template.id) else { return nil }
                return ItemTypeStudioCardSetupRemoval(id: template.id, name: template.name)
            }
            linkedPaths = try await library.itemTypeEditingImpact(id: original.id).deckPaths
        } else {
            removedCardSetups = []
            linkedPaths = []
        }
        return ItemTypeStudioSavePreparation(
            candidate: candidate,
            originalSnapshot: original,
            impact: ItemTypeStudioSaveImpact(
                removedFields: removedFields,
                changedFields: changedFields,
                schemaChange: authorization.schemaChangeImpact,
                removedCardSetups: removedCardSetups,
                generatedCardRetirementCount: authorization.expectedGeneratedCardRetirementCount,
                persistentSpokenResponseCount: authorization.expectedStudyResponseDeletionCount,
                linkedDeckPaths: linkedPaths,
                cardCreationPreview: authorization.cardCreationPreview,
                removedSharedRows: removedSharedRows
            ),
            updateAuthorization: authorization
        )
    }

    /// Persists one complete candidate with exactly one create/update call.
    /// Core performs generated-card reconciliation transactionally inside the
    /// update; this feature installs that durable result before optional catalog refresh.
    @discardableResult
    public func commitSave(
        _ preparation: ItemTypeStudioSavePreparation,
        asOf now: Date = .now
    ) async throws -> ItemType {
        guard let draft = studioDraft,
              draft.originalSnapshot == preparation.originalSnapshot,
              try draft.candidateItemType() == preparation.candidate
        else {
            throw ItemTypesFeatureError.staleSavePreparation
        }
        let committedDraft = draft
        let selectionAtCommit = selectedItemTypeID

        let saved: ItemType
        if preparation.createsItemType {
            saved = try await library.createItemType(preparation.candidate, deckID: creationDeckID, availableEverywhere: creationDeckID == nil && createsSharedType)
        } else {
            guard isReadOnlyItemType(id: preparation.candidate.id) == false else {
                throw ItemTypesFeatureError.readOnlyItemType
            }
            guard let authorization = preparation.updateAuthorization else {
                throw ItemTypesFeatureError.staleSavePreparation
            }
            do {
                saved = try await library.updateItemType(
                    preparation.candidate,
                    authorization: authorization,
                    asOf: now
                )
            } catch let error as ItemTypeUpdateError {
                if case .staleDefinition = error {
                    try? await reloadCatalog(selecting: preparation.candidate.id)
                    if preparation.candidate == preparation.originalSnapshot,
                       studioDraft == committedDraft,
                       let refreshed = itemType(id: preparation.candidate.id) {
                        studioDraft = ItemTypeStudioDraft(itemType: refreshed)
                    }
                }
                throw error
            }
        }

        installCommittedType(saved, selecting: selectedItemTypeID == selectionAtCommit)
        if studioDraft == committedDraft {
            studioDraft = ItemTypeStudioDraft(itemType: saved)
        } else if var newerDraft = studioDraft,
                  newerDraft.id == committedDraft.id,
                  newerDraft.originalSnapshot == committedDraft.originalSnapshot {
            newerDraft.rebaseOriginalSnapshot(
                to: saved,
                discardingTransientStateFrom: committedDraft
            )
            studioDraft = newerDraft
        }
        loadState = .ready
        scheduleCatalogRefresh()
        return saved
    }

    /// Prepares the exact deck-provided definition named by the initiating UI
    /// action, independent of later navigator selection changes.
    public func editingImpactForIncludedItemType(id: UUID) async throws -> ItemTypeEditingImpact {
        guard itemType(id: id) != nil else { throw ItemTypesFeatureError.itemTypeNotFound(id) }
        guard isReadOnlyItemType(id: id) else {
            throw ItemTypesFeatureError.includedItemTypeRequired
        }
        return try await library.itemTypeEditingImpact(id: id)
    }

    /// Unlocks the exact definition authorized by a shell confirmation. The
    /// catalog is rechecked at execution time and reload selects that identity.
    @discardableResult
    public func unlockItemType(id: UUID) async throws -> ItemType {
        guard itemType(id: id) != nil else { throw ItemTypesFeatureError.itemTypeNotFound(id) }
        guard isReadOnlyItemType(id: id) else {
            throw ItemTypesFeatureError.includedItemTypeRequired
        }
        let unlocked = try await library.unlockItemType(id: id)
        readOnlyIDs.remove(unlocked.id)
        installCommittedType(unlocked)
        scheduleCatalogRefresh()
        loadState = .ready
        return unlocked
    }

    @discardableResult
    public func duplicateSelectedIncludedItemType(name: String) async throws -> ItemType {
        guard let selectedItemTypeID else { throw ItemTypesFeatureError.noSelection }
        guard isReadOnlyItemType(id: selectedItemTypeID) else {
            throw ItemTypesFeatureError.includedItemTypeRequired
        }
        guard let original = itemType(id: selectedItemTypeID) else { throw ItemTypesFeatureError.itemTypeNotFound(selectedItemTypeID) }
        let targetDeckID = destinationDeckID ?? creationDeckID
        let duplicate = try await library.createItemType(original.duplicated(name: name), deckID: targetDeckID, availableEverywhere: targetDeckID == nil)
        installCommittedType(duplicate)
        scheduleCatalogRefresh()
        loadState = .ready
        return duplicate
    }

    @discardableResult
    public func repairDefinition(
        _ corruption: QuarantinedItemTypeDefinition,
        asOf now: Date = .now
    ) async throws -> ItemType {
        guard let id = corruption.repairableID else {
            throw DatabaseError.invalidItemType(
                "This damaged item type has an invalid identifier and needs manual recovery."
            )
        }
        let repaired = try await library.repairItemTypeDefinition(id: id, asOf: now)
        installCommittedType(repaired)
        scheduleCatalogRefresh()
        loadState = .ready
        return repaired
    }

    public func selectedItemTypeDeletionImpact() async throws -> Int {
        guard let selectedItemTypeID else { throw ItemTypesFeatureError.noSelection }
        guard isReadOnlyItemType(id: selectedItemTypeID) == false else {
            throw ItemTypesFeatureError.readOnlyItemType
        }
        return try await library.countItems(itemTypeID: selectedItemTypeID)
    }

    public func deleteSelectedItemType() async throws {
        guard let selectedItemTypeID else { throw ItemTypesFeatureError.noSelection }
        guard isReadOnlyItemType(id: selectedItemTypeID) == false else {
            throw ItemTypesFeatureError.readOnlyItemType
        }
        let itemCount = try await library.countItems(itemTypeID: selectedItemTypeID)
        guard itemCount == 0 else { throw ItemTypesFeatureError.itemTypeHasItems(itemCount) }
        guard try await library.deleteItemType(id: selectedItemTypeID) else {
            throw ItemTypesFeatureError.deletionFailed
        }
        studioDraft = nil
        committedTypes.removeValue(forKey: selectedItemTypeID)
        itemTypes.removeAll { $0.id == selectedItemTypeID }
        needsOrganization.removeAll { $0.id == selectedItemTypeID }
        includedItemTypeGroups = includedItemTypeGroups.compactMap { group in
            let types = group.itemTypes.filter { $0.id != selectedItemTypeID }
            guard !types.isEmpty else { return nil }
            return IncludedItemTypeGroup(rootDeck: group.rootDeck, deckPath: group.deckPath, itemTypes: types)
        }
        self.selectedItemTypeID = itemTypes.first?.id ?? needsOrganization.first?.id
        scheduleCatalogRefresh()
        loadState = .ready
    }

    public func attachSelectedType(to deckID: UUID) async throws {
        guard let id = selectedItemTypeID else { throw ItemTypesFeatureError.noSelection }
        try await library.attachItemType(id: id, to: deckID)
        scheduleCatalogRefresh()
    }
    public func makeIndependentCopyForCurrentDeck() async throws {
        guard let type = selectedItemType else { throw ItemTypesFeatureError.noSelection }
        let source = try studioDraft?.candidateItemType() ?? type
        let targetDeckID = destinationDeckID ?? creationDeckID
        let copy = try await library.createItemType(source.duplicated(), deckID: targetDeckID, availableEverywhere: targetDeckID == nil)
        installCommittedType(copy)
        studioDraft = ItemTypeStudioDraft(itemType: copy)
        loadStudioSample(for: copy.id)
        scheduleCatalogRefresh()
    }

    public func makeSelectedTypeAvailableEverywhere() async throws {
        guard let id = selectedItemTypeID else { throw ItemTypesFeatureError.noSelection }
        try await library.setItemTypeAvailability(id: id, availableEverywhere: true)
        scheduleCatalogRefresh()
    }

    private func itemType(id: UUID) -> ItemType? {
        committedTypes[id] ?? itemTypes.first { $0.id == id }
            ?? needsOrganization.first { $0.id == id }
            ?? includedItemTypeGroups.lazy.flatMap(\.itemTypes).first { $0.id == id }
    }

    public func isReadOnlyItemType(id: UUID) -> Bool {
        readOnlyIDs.contains(id)
    }

    private func installCommittedType(_ type: ItemType, selecting shouldSelect: Bool = true) {
        // Invalidate older catalog reads before publishing the durable result.
        catalogReadGeneration &+= 1
        committedTypes[type.id] = type
        let knownInCatalog = itemTypes.contains { $0.id == type.id }
            || needsOrganization.contains { $0.id == type.id }
            || includedItemTypeGroups.contains { $0.itemTypes.contains { $0.id == type.id } }
        if let index = itemTypes.firstIndex(where: { $0.id == type.id }) { itemTypes[index] = type }
        else if !knownInCatalog, creationDeckID == nil { itemTypes.append(type) }
        if let index = needsOrganization.firstIndex(where: { $0.id == type.id }) { needsOrganization[index] = type }
        includedItemTypeGroups = includedItemTypeGroups.map { group in
            .init(rootDeck: group.rootDeck, deckPath: group.deckPath,
                  itemTypes: group.itemTypes.map { $0.id == type.id ? type : $0 })
        }
        if shouldSelect { selectedItemTypeID = type.id }
        catalogRefreshWarning = nil
    }

    private func scheduleCatalogRefresh() {
        if catalogRefreshWorker == nil {
            catalogRefreshWorker = LatestAsyncWork { [weak self] (_: Void) in
                guard let self else { return }
                let generation = catalogReadGeneration &+ 1
                do {
                    try await reloadCatalog(selecting: selectedItemTypeID)
                    if generation == catalogReadGeneration { catalogRefreshWarning = nil }
                } catch {
                    if generation == catalogReadGeneration {
                        catalogRefreshWarning = "Saved. Catalog refresh could not finish: \(UserFacingErrorMessages.message(from: error))"
                    }
                }
            }
        }
        catalogRefreshWorker?.request(())
    }

    /// Native owners enqueue their optional projections here, so refresh
    /// failure cannot turn a committed Studio save into a failed save.
    public func requestOwnerRefresh(_ callback: @escaping @MainActor @Sendable () async throws -> Void) {
        if ownerRefreshWorker == nil {
            ownerRefreshWorker = LatestAsyncWork { [weak self] callback in
                do { try await callback(); self?.ownerRefreshWarning = nil }
                catch { self?.ownerRefreshWarning = "Saved. Owner refresh could not finish: \(UserFacingErrorMessages.message(from: error))" }
            }
        }
        ownerRefreshWorker?.request(callback)
    }

    public func awaitOwnerRefresh() async { await ownerRefreshWorker?.waitUntilSettled() }

    public func awaitCatalogRefresh() async { await catalogRefreshWorker?.waitUntilSettled() }

    private func reloadCatalog(selecting preferredID: UUID?) async throws {
        catalogReadGeneration &+= 1
        let generation = catalogReadGeneration
        let selectionAtStart = selectedItemTypeID
        let catalog = try await library.loadItemTypeCatalog()
        let refreshedDecks: [DeckSummary]?
        if let deckLibrary = library as? any LibraryDeckManaging { refreshedDecks = try await deckLibrary.deckSummaries(asOf: .now) }
        else { refreshedDecks = nil }
        let refreshedTypes: [ItemType]
        if let destinationDeckID { refreshedTypes = try await library.authoringItemTypes(for: destinationDeckID).itemTypes }
        else { refreshedTypes = catalog.itemTypes }
        guard generation == catalogReadGeneration else { return }
        if let refreshedDecks { decks = refreshedDecks }
        needsOrganization = destinationDeckID == nil ? catalog.needsOrganization : []
        readOnlyIDs = catalog.readOnlyIDs
        itemTypes = refreshedTypes
        includedItemTypeGroups = destinationDeckID == nil ? catalog.includedWithDecks : []
        corruptedDefinitions = catalog.corruptions
        committedTypes.removeAll()

        // A delayed optional refresh cannot select over newer user navigation.
        guard selectedItemTypeID == selectionAtStart else { return }
        if let preferredID, itemType(id: preferredID) != nil {
            selectedItemTypeID = preferredID
        } else if let current = selectedItemTypeID, itemType(id: current) != nil {
            selectedItemTypeID = current
        } else {
            selectedItemTypeID = itemTypes.first?.id
                ?? needsOrganization.first?.id
                ?? includedItemTypeGroups.first?.itemTypes.first?.id
        }
    }
}
