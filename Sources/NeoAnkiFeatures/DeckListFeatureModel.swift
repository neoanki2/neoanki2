import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Observation

/// Identifies a row in a deck navigator.
public enum DeckListSelection: Hashable, Sendable {
    case allDecks
    case unassigned
    case deck(UUID)
}

/// A study and list scope with the title the navigator shows for it.
public struct StudyScope: Sendable, Equatable {
    public var filter: DeckScope
    public var label: String

    public init(filter: DeckScope, label: String) {
        self.filter = filter
        self.label = label
    }

    public static let allDecks = StudyScope(filter: .allDecks, label: "All Decks")
    public static let unassigned = StudyScope(filter: .unassigned, label: "Unassigned")

    public static func deck(_ id: UUID, name: String, includeDescendants: Bool = true) -> StudyScope {
        StudyScope(filter: .deck(id, includeDescendants: includeDescendants), label: name)
    }
}

/// The deck navigator both shells share: the deck tree, the library-wide and
/// unassigned summaries, the selected row, and every deck command. Placement
/// rules come from `DeckHierarchy`; commands from `LibraryDeckCommands`.
///
/// Configuration keeps each platform's behaviour: `deckRemoval` says what
/// deleting a deck does with its items (the Mac deletes them, iOS unassigns
/// them), and a composition that owns its own read lane (iOS
/// `LibraryFeatureModel`) passes `onCommit` and feeds home snapshots through
/// `applyColdHomeSnapshot` instead of letting the list reload itself.
///
/// Reloads assign only what changed, so an unchanged library costs no view
/// updates, and a selection whose deck disappears falls back to All Decks.
@MainActor
@Observable
public final class DeckListFeatureModel {
    public private(set) var deckTree: [DeckNode] = []
    public private(set) var summaries: [DeckSummary] = []
    public private(set) var allDecksDueCount = 0 {
        didSet { onDueCountChange?(allDecksDueCount) }
    }
    public private(set) var unassignedDueCount = 0
    public private(set) var unassignedItemCount = 0
    /// The library-wide and unassigned scheduling summaries of the last home
    /// snapshot; the counts above are their headline numbers.
    public private(set) var allDecksSummary: ScopeSummary = .empty
    public private(set) var unassignedSummary: ScopeSummary = .empty
    /// Items in the whole library; zero means the library is empty.
    public private(set) var libraryItemCount = 0
    /// True only until the navigator first has something to show. Later
    /// reloads revise the counts in place, because replacing the tree the
    /// learner is pointing at with a progress view loses their place to say
    /// nothing new.
    public private(set) var isLoading = true
    public private(set) var errorMessage: String?

    private var hasLoaded = false
    private let reads: NativeLibraryReadCoordinator
    private var loadGeneration: UInt64 = 0
    public var needsInitialLoad: Bool { !hasLoaded }

    public var selectedScope: DeckListSelection = .allDecks

    private let library: any LibraryBrowsing & LibraryDeckManaging
    private let commands: LibraryDeckCommands
    /// What deleting a deck does with its contents on this platform.
    public let deckRemoval: DeckRemoval
    public let features: LibraryFeatureFactory?
    private let onDueCountChange: (@MainActor (Int) -> Void)?
    private let onCommit: (@MainActor () -> Void)?

    /// - Parameters:
    ///   - deckRemoval: What deleting a deck does with its contents.
    ///   - commandFinished: Receives each successful command's receipt and
    ///     recovery warnings.
    ///   - onCommit: Runs after every committed deck command in place of the
    ///     list's own reload, for a composition that refreshes every read model
    ///     together.
    public init(
        library: any LibraryBrowsing & LibraryDeckManaging,
        deckRemoval: DeckRemoval,
        onDueCountChange: (@MainActor (Int) -> Void)? = nil,
        reads: NativeLibraryReadCoordinator? = nil,
        features: LibraryFeatureFactory? = nil,
        commandFinished: @escaping @MainActor (NativeCommandReceipt?, [String]) -> Void = { _, _ in },
        onCommit: (@MainActor () -> Void)? = nil
    ) {
        self.library = library
        self.commands = LibraryDeckCommands(library: library, commandFinished: commandFinished)
        self.deckRemoval = deckRemoval
        self.features = features ?? (library as? any LibraryRepository).map { LibraryFeatureFactory(library: $0) }
        self.reads = reads ?? NativeLibraryReadCoordinator(library: library)
        self.onDueCountChange = onDueCountChange
        self.onCommit = onCommit
    }

    public var studyScope: StudyScope {
        switch selectedScope {
        case .allDecks:
            return .allDecks
        case .unassigned:
            return .unassigned
        case let .deck(id):
            let name = summaries.first(where: { $0.id == id })?.name ?? "Deck"
            return .deck(id, name: name)
        }
    }

    public var selectedDeckID: UUID? {
        if case let .deck(id) = selectedScope { return id }
        return nil
    }

    public var defaultDeckIDForNewItem: UUID? {
        selectedDeckID
    }

    public var showsUnassigned: Bool { unassignedItemCount > 0 }

    /// Every count in one reload is measured against the same instant, so the
    /// navigator totals cannot drift from the detail pane's.
    public func load(asOf now: Date = .now) async {
        isLoading = !hasLoaded
        errorMessage = nil
        do {
            try await applyCounts(asOf: now)
            hasLoaded = true
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
        }
        isLoading = false
    }

    public func applyColdSnapshot(_ snapshot: ColdLibrarySnapshot) {
        applyCold(decks: snapshot.deckSummaries, allDecks: snapshot.allDecksSummary,
                  unassigned: snapshot.unassignedSummary)
    }

    public func applyColdHomeSnapshot(_ snapshot: ColdLibraryHomeSnapshot) {
        applyCold(decks: snapshot.deckSummaries, allDecks: snapshot.allDecksSummary,
                  unassigned: snapshot.unassignedSummary)
    }

    private func applyCold(decks: [DeckSummary], allDecks: ScopeSummary, unassigned: ScopeSummary) {
        apply(decks: decks, allDecks: allDecks, unassigned: unassigned)
        if errorMessage != nil { errorMessage = nil }
        hasLoaded = true
        if isLoading { isLoading = false }
    }

    /// Assigns only what changed, then drops a selection the snapshot hid.
    private func apply(decks: [DeckSummary], allDecks: ScopeSummary, unassigned: ScopeSummary) {
        if summaries != decks {
            summaries = decks
            deckTree = DeckTree.build(from: decks)
        }
        if allDecksSummary != allDecks { allDecksSummary = allDecks }
        if unassignedSummary != unassigned { unassignedSummary = unassigned }
        if allDecksDueCount != allDecks.dueNow { allDecksDueCount = allDecks.dueNow }
        if unassignedDueCount != unassigned.dueNow { unassignedDueCount = unassigned.dueNow }
        if unassignedItemCount != unassigned.itemCount { unassignedItemCount = unassigned.itemCount }
        if libraryItemCount != allDecks.itemCount { libraryItemCount = allDecks.itemCount }
        resetHiddenSelectionIfNeeded()
        if case let .deck(id) = selectedScope, !decks.contains(where: { $0.id == id }) {
            selectedScope = .allDecks
        }
    }

    /// Revises the counts alone, leaving `isLoading` and the error banner
    /// untouched. What is due changes on a schedule and after every save, so
    /// this runs often; anything that made the navigator flicker would run
    /// often too. A failure here keeps the previous numbers rather than
    /// interrupting.
    public func refreshCounts(asOf now: Date = .now) async {
        guard hasLoaded else { return }
        try? await applyCounts(asOf: now)
    }

    /// Loads the navigator on first presentation and otherwise takes the
    /// non-flickering count refresh path.
    public func loadOrRefresh(asOf now: Date = .now) async {
        if hasLoaded {
            await refreshCounts(asOf: now)
        } else {
            await load(asOf: now)
        }
    }

    /// Reads every count before assigning any, so the navigator never renders
    /// a half-updated set, and assigns only what changed.
    private func applyCounts(asOf now: Date) async throws {
        loadGeneration &+= 1
        let generation = loadGeneration
        let snapshot = try await reads.load(scope: studyScope.filter, demand: [.home], asOf: now)
        guard generation == loadGeneration, let home = snapshot.home else { return }
        errorMessage = snapshot.maturityIssue.map(MaturityPresentation.unavailableMessage)
        apply(decks: home.deckSummaries, allDecks: home.allDecksSummary, unassigned: home.unassignedSummary)
    }

    // MARK: - Commands that throw
    //
    // For shells that present their own errors. Each refreshes after a commit:
    // through `onCommit` when configured, otherwise by reloading the list.

    /// Creates a deck after checking its name, limit, and parent.
    @discardableResult
    public func addDeck(name: String, parentID: UUID? = nil, newCardsPerDay: Int? = nil) async throws -> Deck {
        let created = try await commands.create(name: name, parentID: parentID, newCardsPerDay: newCardsPerDay)
        await didCommit(reloading: true)
        return created
    }

    /// Saves every setting of a deck's settings form together. A `nil`
    /// `includeInAllDecksStudy` leaves that setting unchanged.
    public func saveDeck(id: UUID, name: String, parentID: UUID?, newCardsPerDay: Int?,
                         includeInAllDecksStudy: Bool? = nil) async throws {
        try await commands.update(id: id) { deck in
            deck.name = name
            deck.parentID = parentID
            deck.newCardsPerDay = newCardsPerDay
            if let includeInAllDecksStudy { deck.includeInAllDecksStudy = includeInAllDecksStudy }
        }
        await didCommit(reloading: true)
    }

    /// What deleting the deck would remove or unassign, under `deckRemoval`
    /// unless the caller names another removal.
    public func deckDeletionImpact(id: UUID, removal: DeckRemoval? = nil) async throws -> DeckDeletionImpact {
        try await commands.deletionImpact(id: id, removal: removal ?? deckRemoval)
    }

    /// Deletes the deck as `deckRemoval` describes, unless the caller names
    /// another removal. A selection inside the deleted subtree falls back to
    /// All Decks. Returns false when the deck no longer exists.
    @discardableResult
    public func removeDeck(id: UUID, removal: DeckRemoval? = nil) async throws -> Bool {
        guard try await commands.delete(id: id, removal: removal ?? deckRemoval) else { return false }
        if case let .deck(selectedID) = selectedScope,
           DeckTree.descendantIDs(of: id, in: summaries).contains(selectedID) {
            selectedScope = .allDecks
        }
        await didCommit(reloading: true)
        return true
    }

    /// Returns the number of cards returned to new.
    @discardableResult
    public func resetDeckProgress(id: UUID, asOf now: Date = .now) async throws -> Int {
        let resetCount = try await commands.resetProgress(id: id, asOf: now)
        await didCommit(reloading: false, asOf: now)
        return resetCount
    }

    private func didCommit(reloading: Bool, asOf now: Date = .now) async {
        if let onCommit { onCommit() }
        else if reloading { await load(asOf: now) }
        else { await refreshCounts(asOf: now) }
    }

    // MARK: - Commands that report through `errorMessage`

    /// Creates a deck and selects it.
    public func createDeck(name: String, parentID: UUID? = nil) async -> Deck? {
        errorMessage = nil
        do {
            let created = try await addDeck(name: name, parentID: parentID)
            selectedScope = .deck(created.id)
            return created
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
            return nil
        }
    }

    public func renameDeck(id: UUID, name: String) async -> Bool {
        errorMessage = nil
        do {
            let trimmed = try LibraryDeckCommands.validatedName(name)
            try await commands.update(id: id) { $0.name = trimmed }
            await didCommit(reloading: true)
            return true
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
            return false
        }
    }

    public func updateStudySettings(id: UUID, limit: Int?, includeInAllDecksStudy: Bool? = nil) async -> Bool {
        errorMessage = nil
        do {
            try LibraryDeckCommands.validateNewCardLimit(limit)
            try await commands.update(id: id) { deck in
                deck.newCardsPerDay = limit
                if let includeInAllDecksStudy { deck.includeInAllDecksStudy = includeInAllDecksStudy }
            }
            await didCommit(reloading: false)
            return true
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
            return false
        }
    }

    public func moveDeck(id: UUID, to destination: DeckMoveDestination) async -> Bool {
        errorMessage = nil
        guard canMoveDeck(id: id, to: destination) else { return false }
        do {
            guard try await commands.move(id: id, to: destination) else { return false }
            await didCommit(reloading: true)
            return true
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
            return false
        }
    }

    /// Placement rules over the loaded summaries; see `DeckHierarchy`.
    public var hierarchy: DeckHierarchy { DeckHierarchy(summaries) }

    public func canMoveDeck(id: UUID, to destination: DeckMoveDestination) -> Bool {
        hierarchy.canMove(id, to: destination)
    }

    public func canMoveDeckUp(id: UUID) -> Bool { hierarchy.moveUpDestination(for: id) != nil }

    public func canMoveDeckDown(id: UUID) -> Bool { hierarchy.moveDownDestination(for: id) != nil }

    public func canMoveDeckOutOneLevel(id: UUID) -> Bool { hierarchy.moveOutDestination(for: id) != nil }

    public func moveDeckUp(id: UUID) async -> Bool {
        guard let destination = hierarchy.moveUpDestination(for: id) else { return false }
        return await moveDeck(id: id, to: destination)
    }

    public func moveDeckDown(id: UUID) async -> Bool {
        guard let destination = hierarchy.moveDownDestination(for: id) else { return false }
        return await moveDeck(id: id, to: destination)
    }

    public func moveDeckOutOneLevel(id: UUID) async -> Bool {
        guard let destination = hierarchy.moveOutDestination(for: id) else { return false }
        return await moveDeck(id: id, to: destination)
    }

    public func movableParentDecks(for id: UUID) -> [DeckSummary] {
        hierarchy.movableParentDecks(for: id)
    }

    public func deckPath(for id: UUID) -> String {
        hierarchy.path(for: id)
    }

    /// Deletes the deck as `deckRemoval` describes. A selection inside the
    /// deleted subtree falls back to All Decks.
    public func deleteDeck(id: UUID) async -> Bool {
        errorMessage = nil
        do {
            return try await removeDeck(id: id)
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
            return false
        }
    }

    public func deletionImpact(id: UUID) async -> DeckDeletionImpact? {
        do {
            return try await deckDeletionImpact(id: id)
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
            return nil
        }
    }

    public func resetProgress(id: UUID, now: Date = .now) async -> Int? {
        errorMessage = nil
        do {
            return try await resetDeckProgress(id: id, asOf: now)
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
            return nil
        }
    }

    public func deckName(for id: UUID) -> String? {
        summaries.first(where: { $0.id == id })?.name
    }

    private func resetHiddenSelectionIfNeeded() {
        if selectedScope == .unassigned, !showsUnassigned {
            selectedScope = .allDecks
        }
    }
}
