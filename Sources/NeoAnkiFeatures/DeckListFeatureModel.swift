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

/// The deck navigator: the deck tree, the library-wide and unassigned due
/// counts, the selected row, and every deck command. Placement rules come from
/// `DeckHierarchy`; commands from `LibraryDeckCommands`.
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

    public init(
        library: any LibraryBrowsing & LibraryDeckManaging,
        deckRemoval: DeckRemoval,
        onDueCountChange: (@MainActor (Int) -> Void)? = nil,
        reads: NativeLibraryReadCoordinator? = nil
    ) {
        self.library = library
        self.commands = LibraryDeckCommands(library: library)
        self.deckRemoval = deckRemoval
        self.features = (library as? any LibraryRepository).map { LibraryFeatureFactory(library: $0) }
        self.reads = reads ?? NativeLibraryReadCoordinator(library: library)
        self.onDueCountChange = onDueCountChange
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
        summaries = decks
        deckTree = DeckTree.build(from: summaries)
        allDecksDueCount = allDecks.dueNow
        unassignedDueCount = unassigned.dueNow
        unassignedItemCount = unassigned.itemCount
        libraryItemCount = allDecks.itemCount
        resetHiddenSelectionIfNeeded()
        if case let .deck(id) = selectedScope,
           !summaries.contains(where: { $0.id == id }) {
            selectedScope = .allDecks
        }
        errorMessage = nil
        hasLoaded = true
        isLoading = false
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
        let loadedSummaries = home.deckSummaries
        let allDecksSummary = home.allDecksSummary
        let unassignedSummary = home.unassignedSummary
        errorMessage = snapshot.maturityIssue.map(MaturityPresentation.unavailableMessage)
        let allDecksDue = allDecksSummary.dueNow
        let unassignedDue = unassignedSummary.dueNow
        let unassignedItems = unassignedSummary.itemCount

        if summaries != loadedSummaries {
            summaries = loadedSummaries
            deckTree = DeckTree.build(from: loadedSummaries)
        }
        if allDecksDueCount != allDecksDue {
            allDecksDueCount = allDecksDue
        }
        if unassignedDueCount != unassignedDue {
            unassignedDueCount = unassignedDue
        }
        if unassignedItemCount != unassignedItems {
            unassignedItemCount = unassignedItems
        }
        if libraryItemCount != allDecksSummary.itemCount {
            libraryItemCount = allDecksSummary.itemCount
        }
        resetHiddenSelectionIfNeeded()

        if case let .deck(id) = selectedScope,
           !loadedSummaries.contains(where: { $0.id == id }) {
            selectedScope = .allDecks
        }
    }

    /// Creates a deck and selects it.
    public func createDeck(name: String, parentID: UUID? = nil) async -> Deck? {
        errorMessage = nil
        do {
            let created = try await commands.create(name: name, parentID: parentID)
            await load()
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
            await load()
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
            await refreshCounts()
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
            await load()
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
            guard try await commands.delete(id: id, removal: deckRemoval) else { return false }
            if case let .deck(selectedID) = selectedScope {
                if DeckTree.descendantIDs(of: id, in: summaries).contains(selectedID) {
                    selectedScope = .allDecks
                }
            }
            await load()
            return true
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
            return false
        }
    }

    public func deletionImpact(id: UUID) async -> DeckDeletionImpact? {
        do {
            return try await commands.deletionImpact(id: id, removal: deckRemoval)
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
            return nil
        }
    }

    public func resetProgress(id: UUID, now: Date = .now) async -> Int? {
        errorMessage = nil
        do {
            let resetCount = try await commands.resetProgress(id: id, asOf: now)
            await refreshCounts(asOf: now)
            return resetCount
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
