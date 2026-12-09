import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures

/// Identifies a sidebar row in the deck navigator.
enum SidebarSelection: Hashable, Sendable {
    case allDecks
    case unassigned
    case deck(UUID)
}

/// Study and list scope derived from sidebar selection.
struct StudyScope: Sendable, Equatable {
    var filter: DeckScope
    var label: String

    static let allDecks = StudyScope(filter: .allDecks, label: "All Decks")
    static let unassigned = StudyScope(filter: .unassigned, label: "Unassigned")

    static func deck(_ id: UUID, name: String, includeDescendants: Bool = true) -> StudyScope {
        StudyScope(
            filter: .deck(id, includeDescendants: includeDescendants),
            label: name
        )
    }
}

@MainActor
@Observable
final class DecksModel {
    private(set) var deckTree: [DeckNode] = []
    private(set) var summaries: [DeckSummary] = []
    private(set) var allDecksDueCount = 0 {
        didSet { onDueCountChange?(allDecksDueCount) }
    }
    private(set) var unassignedDueCount = 0
    private(set) var unassignedItemCount = 0
    /// Items in the whole library; zero means the library is empty.
    private(set) var libraryItemCount = 0
    /// True only until the sidebar first has something to show. Later reloads
    /// revise the counts in place, because replacing the tree the learner is
    /// pointing at with a progress view loses their place to say nothing new.
    private(set) var isLoading = true
    private(set) var errorMessage: String?

    private var hasLoaded = false
    private let reads: NativeLibraryReadCoordinator
    private var loadGeneration: UInt64 = 0
    var needsInitialLoad: Bool { !hasLoaded }

    var selectedScope: SidebarSelection = .allDecks

    private let library: any LibraryBrowsing & LibraryDeckManaging
    let features: LibraryFeatureFactory?
    private let onDueCountChange: (@MainActor (Int) -> Void)?

    init(
        library: any LibraryBrowsing & LibraryDeckManaging,
        onDueCountChange: (@MainActor (Int) -> Void)? = nil,
        reads: NativeLibraryReadCoordinator? = nil
    ) {
        self.library = library
        self.features = (library as? any LibraryRepository).map { LibraryFeatureFactory(library: $0) }
        self.reads = reads ?? NativeLibraryReadCoordinator(library: library)
        self.onDueCountChange = onDueCountChange
    }

    var studyScope: StudyScope {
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

    var scopeDueCount: Int {
        switch selectedScope {
        case .allDecks:
            allDecksDueCount
        case .unassigned:
            unassignedDueCount
        case let .deck(id):
            summaries.first(where: { $0.id == id })?.dueCount ?? 0
        }
    }

    var selectedDeckID: UUID? {
        if case let .deck(id) = selectedScope { return id }
        return nil
    }

    var defaultDeckIDForNewItem: UUID? {
        selectedDeckID
    }

    var showsUnassigned: Bool { unassignedItemCount > 0 }

    /// Every count in one reload is measured against the same instant, so the
    /// sidebar totals cannot drift from the detail pane's.
    func load(asOf now: Date = .now) async {
        isLoading = !hasLoaded
        errorMessage = nil
        do {
            try await applyCounts(asOf: now)
            hasLoaded = true
        } catch {
            errorMessage = UserFacingError.message(from: error)
        }
        isLoading = false
    }

    func applyColdSnapshot(_ snapshot: ColdLibrarySnapshot) {
        summaries = snapshot.deckSummaries
        deckTree = DeckTree.build(from: summaries)
        allDecksDueCount = snapshot.allDecksSummary.dueNow
        unassignedDueCount = snapshot.unassignedSummary.dueNow
        unassignedItemCount = snapshot.unassignedSummary.itemCount
        libraryItemCount = snapshot.allDecksSummary.itemCount
        resetHiddenSelectionIfNeeded()
        if case let .deck(id) = selectedScope,
           !summaries.contains(where: { $0.id == id }) {
            selectedScope = .allDecks
        }
        errorMessage = nil
        hasLoaded = true
        isLoading = false
    }

    func applyColdHomeSnapshot(_ snapshot: ColdLibraryHomeSnapshot) {
        summaries = snapshot.deckSummaries
        deckTree = DeckTree.build(from: summaries)
        allDecksDueCount = snapshot.allDecksSummary.dueNow
        unassignedDueCount = snapshot.unassignedSummary.dueNow
        unassignedItemCount = snapshot.unassignedSummary.itemCount
        libraryItemCount = snapshot.allDecksSummary.itemCount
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
    /// this runs often; anything that made the sidebar flicker would run often
    /// too. A failure here keeps the previous numbers rather than interrupting.
    func refreshCounts(asOf now: Date = .now) async {
        guard hasLoaded else { return }
        try? await applyCounts(asOf: now)
    }

    /// Loads the sidebar on first presentation and otherwise takes the
    /// non-flickering count refresh path.
    func loadOrRefresh(asOf now: Date = .now) async {
        if hasLoaded {
            await refreshCounts(asOf: now)
        } else {
            await load(asOf: now)
        }
    }

    /// Reads every count before assigning any, so the sidebar never renders a
    /// half-updated set, and assigns only what changed, so an unchanged library
    /// costs no view updates.
    private func applyCounts(asOf now: Date) async throws {
        loadGeneration &+= 1
        let generation = loadGeneration
        let snapshot = try await reads.load(scope: studyScope.filter, demand: [.home], asOf: now)
        guard generation == loadGeneration, let home = snapshot.home else { return }
        let loadedSummaries = home.deckSummaries
        let allDecksSummary = home.allDecksSummary
        let unassignedSummary = home.unassignedSummary
        errorMessage = snapshot.maturityIssue.map { "Maturity is unavailable. " + $0 }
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

    func createDeck(name: String, parentID: UUID? = nil) async -> Deck? {
        errorMessage = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Deck name can't be empty."
            return nil
        }

        do {
            if let parentID {
                do {
                    _ = try await library.deck(id: parentID)
                } catch {
                    errorMessage = "Parent deck could not be found."
                    return nil
                }
            }

            let deck = Deck(name: trimmed, parentID: parentID)
            let outcome = try await command("create-deck") { try await library.createDeck(deck) }
            let created = outcome.value ?? deck
            await load()
            selectedScope = .deck(created.id)
            return created
        } catch {
            errorMessage = UserFacingError.message(from: error)
            return nil
        }
    }

    func renameDeck(id: UUID, name: String) async -> Bool {
        errorMessage = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Deck name can't be empty."
            return false
        }

        do {
            var deck = try await library.deck(id: id)
            deck.name = trimmed
            _ = try await command("update-deck") { try await library.updateDeck(deck) }
            await load()
            return true
        } catch {
            errorMessage = UserFacingError.message(from: error)
            return false
        }
    }

    func updateStudySettings(id: UUID, limit: Int?, includeInAllDecksStudy: Bool? = nil) async -> Bool {
        errorMessage = nil
        if let limit, limit < 0 {
            errorMessage = "New cards per day cannot be negative."
            return false
        }

        do {
            var deck = try await library.deck(id: id)
            deck.newCardsPerDay = limit
            if let includeInAllDecksStudy { deck.includeInAllDecksStudy = includeInAllDecksStudy }
            _ = try await command("update-deck") { try await library.updateDeck(deck) }
            await refreshCounts()
            return true
        } catch {
            errorMessage = UserFacingError.message(from: error)
            return false
        }
    }

    func moveDeck(id: UUID, to destination: DeckMoveDestination) async -> Bool {
        errorMessage = nil
        guard canMoveDeck(id: id, to: destination) else { return false }
        do {
            let outcome = try await command("move-deck") { try await library.moveDeck(id: id, to: destination) }
            guard outcome.value ?? (outcome.receipt != nil) else { return false }
            await load()
            return true
        } catch {
            errorMessage = UserFacingError.message(from: error)
            return false
        }
    }

    func canMoveDeck(id: UUID, to destination: DeckMoveDestination) -> Bool {
        guard summaries.contains(where: { $0.id == id }) else { return false }
        let destinationParentID: UUID?
        switch destination {
        case let .before(targetID), let .after(targetID):
            guard targetID != id,
                  let target = summaries.first(where: { $0.id == targetID })
            else { return false }
            destinationParentID = target.parentID
        case let .inside(parentID):
            guard parentID != id,
                  summaries.contains(where: { $0.id == parentID })
            else { return false }
            destinationParentID = parentID
        case .topLevel:
            destinationParentID = nil
        }
        return !DeckTree.wouldCreateCycle(
            deckID: id,
            newParentID: destinationParentID,
            in: summaries
        )
    }

    func canMoveDeckUp(id: UUID) -> Bool {
        guard let index = siblingSummaries(containing: id).firstIndex(where: { $0.id == id })
        else { return false }
        return index > 0
    }

    func canMoveDeckDown(id: UUID) -> Bool {
        let siblings = siblingSummaries(containing: id)
        guard let index = siblings.firstIndex(where: { $0.id == id }) else { return false }
        return index < siblings.index(before: siblings.endIndex)
    }

    func moveDeckUp(id: UUID) async -> Bool {
        let siblings = siblingSummaries(containing: id)
        guard let index = siblings.firstIndex(where: { $0.id == id }), index > 0 else {
            return false
        }
        return await moveDeck(id: id, to: .before(siblings[index - 1].id))
    }

    func moveDeckDown(id: UUID) async -> Bool {
        let siblings = siblingSummaries(containing: id)
        guard let index = siblings.firstIndex(where: { $0.id == id }),
              index < siblings.index(before: siblings.endIndex)
        else { return false }
        return await moveDeck(id: id, to: .after(siblings[index + 1].id))
    }

    func moveDeckOutOneLevel(id: UUID) async -> Bool {
        guard let parentID = summaries.first(where: { $0.id == id })?.parentID else {
            return false
        }
        return await moveDeck(id: id, to: .after(parentID))
    }

    func canMoveDeckOutOneLevel(id: UUID) -> Bool {
        summaries.first(where: { $0.id == id })?.parentID != nil
    }

    func movableParentDecks(for id: UUID) -> [DeckSummary] {
        let descendants = DeckTree.descendantIDs(of: id, in: summaries)
        let currentParentID = summaries.first(where: { $0.id == id })?.parentID
        return flattenedDeckTree().filter {
            !descendants.contains($0.id) && $0.id != currentParentID
        }
    }

    func deckPath(for id: UUID) -> String {
        var names: [String] = []
        var cursor = summaries.first(where: { $0.id == id })
        var visited: Set<UUID> = []
        while let summary = cursor, visited.insert(summary.id).inserted {
            names.append(summary.name)
            cursor = summary.parentID.flatMap { parentID in
                summaries.first(where: { $0.id == parentID })
            }
        }
        return names.reversed().joined(separator: " › ")
    }

    func deleteDeck(id: UUID) async -> Bool {
        errorMessage = nil
        do {
            let outcome = try await command("delete-deck") { try await library.deleteDeck(id: id) }
            guard outcome.value ?? (outcome.receipt != nil) else { return false }
            if case let .deck(selectedID) = selectedScope {
                let deletedIDs = DeckTree.descendantIDs(of: id, in: summaries)
                if deletedIDs.contains(selectedID) {
                    selectedScope = .allDecks
                }
            }
            await load()
            return true
        } catch {
            errorMessage = UserFacingError.message(from: error)
            return false
        }
    }

    func deletionImpact(id: UUID) async -> DeckDeletionImpact? {
        do {
            return try await library.deckDeletionImpact(id: id, policy: .deleteSubtreeAndItems)
        } catch {
            errorMessage = UserFacingError.message(from: error)
            return nil
        }
    }

    func resetProgress(id: UUID, now: Date = .now) async -> Int? {
        errorMessage = nil
        do {
            let outcome = try await command("reset-deck") { try await library.resetDeckProgress(id: id, asOf: now) }
            let resetCount = outcome.value ?? outcome.affectedCount ?? 0
            await refreshCounts(asOf: now)
            return resetCount
        } catch {
            errorMessage = UserFacingError.message(from: error)
            return nil
        }
    }

    func deckName(for id: UUID) -> String? {
        summaries.first(where: { $0.id == id })?.name
    }

    private func command<Value: Sendable>(_ name: String,
        _ action: () async throws -> Value) async throws -> CommandOutcome<Value> {
        try await NativeLibraryCommands.perform(on: library,
            context: NativeCommandContext(operation: name, input: Data()), operation: action)
    }

    private func siblingSummaries(containing id: UUID) -> [DeckSummary] {
        guard let parentID = summaries.first(where: { $0.id == id })?.parentID else {
            return summaries.filter { $0.parentID == nil }.sorted(by: DeckTree.areInDisplayOrder)
        }
        return summaries.filter { $0.parentID == parentID }.sorted(by: DeckTree.areInDisplayOrder)
    }

    private func flattenedDeckTree() -> [DeckSummary] {
        func flatten(_ nodes: [DeckNode]) -> [DeckSummary] {
            nodes.flatMap { [$0.summary] + flatten($0.children) }
        }
        return flatten(deckTree)
    }

    private func resetHiddenSelectionIfNeeded() {
        if selectedScope == .unassigned, !showsUnassigned {
            selectedScope = .allDecks
        }
    }
}
