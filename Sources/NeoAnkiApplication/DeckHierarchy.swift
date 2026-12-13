import Foundation
import NeoAnkiCore

/// Placement rules for the deck tree, built on Core's `DeckTree`. The Mac
/// sidebar's move commands, both platforms' parent pickers, and search's deck
/// filter paths read these instead of each walking the summaries themselves.
public struct DeckHierarchy: Sendable {
    public let summaries: [DeckSummary]
    private let byID: [UUID: DeckSummary]

    public init(_ summaries: [DeckSummary]) {
        self.summaries = summaries
        byID = Dictionary(summaries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func summary(id: UUID) -> DeckSummary? { byID[id] }

    /// Every deck reachable from the top level, parents before their subdecks,
    /// siblings in learner-defined order.
    public var displayOrder: [DeckSummary] {
        func flatten(_ nodes: [DeckNode]) -> [DeckSummary] {
            nodes.flatMap { [$0.summary] + flatten($0.children) }
        }
        return flatten(DeckTree.build(from: summaries))
    }

    /// The deck and its siblings in display order; empty for an unknown deck.
    public func siblings(of id: UUID) -> [DeckSummary] {
        guard let deck = byID[id] else { return [] }
        return summaries.filter { $0.parentID == deck.parentID }.sorted(by: DeckTree.areInDisplayOrder)
    }

    /// Whether the store would accept the move: the target exists and the
    /// deck would not become its own ancestor.
    public func canMove(_ id: UUID, to destination: DeckMoveDestination) -> Bool {
        guard byID[id] != nil else { return false }
        let destinationParentID: UUID?
        switch destination {
        case let .before(targetID), let .after(targetID):
            guard targetID != id, let target = byID[targetID] else { return false }
            destinationParentID = target.parentID
        case let .inside(parentID):
            guard parentID != id, byID[parentID] != nil else { return false }
            destinationParentID = parentID
        case .topLevel:
            destinationParentID = nil
        }
        return !DeckTree.wouldCreateCycle(deckID: id, newParentID: destinationParentID, in: summaries)
    }

    /// Before the previous sibling, or nil at the top of its level.
    public func moveUpDestination(for id: UUID) -> DeckMoveDestination? {
        let siblings = siblings(of: id)
        guard let index = siblings.firstIndex(where: { $0.id == id }), index > siblings.startIndex else { return nil }
        return .before(siblings[index - 1].id)
    }

    /// After the next sibling, or nil at the bottom of its level.
    public func moveDownDestination(for id: UUID) -> DeckMoveDestination? {
        let siblings = siblings(of: id)
        guard let index = siblings.firstIndex(where: { $0.id == id }),
              index < siblings.index(before: siblings.endIndex) else { return nil }
        return .after(siblings[index + 1].id)
    }

    /// Directly after its parent, one level up; nil for a top-level deck.
    public func moveOutDestination(for id: UUID) -> DeckMoveDestination? {
        byID[id]?.parentID.map { .after($0) }
    }

    /// Decks that may hold this deck as a subdeck: every deck except the deck
    /// itself and its own subdecks, in display order.
    public func parentCandidates(for id: UUID) -> [DeckSummary] {
        let excluded = DeckTree.descendantIDs(of: id, in: summaries)
        return displayOrder.filter { !excluded.contains($0.id) }
    }

    /// "Move to" targets: the parent candidates other than the current parent.
    public func movableParentDecks(for id: UUID) -> [DeckSummary] {
        let currentParentID = byID[id]?.parentID
        return parentCandidates(for: id).filter { $0.id != currentParentID }
    }

    /// Deck names from the root down to the deck; stops at a missing parent
    /// or a cycle in damaged data.
    public func pathComponents(for id: UUID) -> [String] {
        var names: [String] = []
        var visited: Set<UUID> = []
        var cursor = byID[id]
        while let deck = cursor, visited.insert(deck.id).inserted {
            names.append(deck.name)
            cursor = deck.parentID.flatMap { byID[$0] }
        }
        return names.reversed()
    }

    public func path(for id: UUID, separator: String = " › ") -> String {
        pathComponents(for: id).joined(separator: separator)
    }
}
