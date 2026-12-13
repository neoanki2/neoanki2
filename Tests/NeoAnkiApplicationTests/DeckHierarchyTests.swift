import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Testing

/// Languages ─┬─ Spanish ── Verbs
///            └─ French
/// History
struct DeckHierarchyTests {
    let languages = UUID(), spanish = UUID(), verbs = UUID(), french = UUID(), history = UUID()

    var hierarchy: DeckHierarchy {
        DeckHierarchy([
            summary(history, "History", parent: nil, position: 1),
            summary(verbs, "Verbs", parent: spanish, position: 0),
            summary(french, "French", parent: languages, position: 1),
            summary(languages, "Languages", parent: nil, position: 0),
            summary(spanish, "Spanish", parent: languages, position: 0),
        ])
    }

    @Test func displayOrderPlacesParentsBeforeSubdecksInSiblingOrder() {
        #expect(hierarchy.displayOrder.map(\.name) == ["Languages", "Spanish", "Verbs", "French", "History"])
        #expect(hierarchy.siblings(of: french).map(\.name) == ["Spanish", "French"])
        #expect(hierarchy.siblings(of: history).map(\.name) == ["Languages", "History"])
        #expect(hierarchy.siblings(of: UUID()).isEmpty)
    }

    @Test func movesNeverMakeADeckItsOwnAncestor() {
        #expect(hierarchy.canMove(languages, to: .inside(history)))
        #expect(hierarchy.canMove(verbs, to: .topLevel))
        #expect(hierarchy.canMove(verbs, to: .after(history)))
        #expect(!hierarchy.canMove(languages, to: .inside(verbs)))
        #expect(!hierarchy.canMove(languages, to: .before(verbs)))
        #expect(!hierarchy.canMove(languages, to: .inside(languages)))
        #expect(!hierarchy.canMove(languages, to: .after(languages)))
        #expect(!hierarchy.canMove(UUID(), to: .topLevel))
        #expect(!hierarchy.canMove(spanish, to: .inside(UUID())))
    }

    @Test func stepMovesStayWithinTheirLevel() {
        #expect(hierarchy.moveUpDestination(for: spanish) == nil)
        #expect(hierarchy.moveDownDestination(for: spanish) == .after(french))
        #expect(hierarchy.moveUpDestination(for: french) == .before(spanish))
        #expect(hierarchy.moveDownDestination(for: french) == nil)
        #expect(hierarchy.moveDownDestination(for: languages) == .after(history))
        #expect(hierarchy.moveOutDestination(for: verbs) == .after(spanish))
        #expect(hierarchy.moveOutDestination(for: history) == nil)
    }

    /// The iOS Parent picker once offered a deck's own subdecks, which the
    /// store rejects on Save.
    @Test func parentChoicesExcludeTheDeckAndItsSubdecks() {
        #expect(hierarchy.parentCandidates(for: languages).map(\.name) == ["History"])
        #expect(hierarchy.parentCandidates(for: spanish).map(\.name) == ["Languages", "French", "History"])
        // "Move to" also leaves out the parent the deck is already in.
        #expect(hierarchy.movableParentDecks(for: spanish).map(\.name) == ["French", "History"])
        #expect(hierarchy.movableParentDecks(for: history).map(\.name) == ["Languages", "Spanish", "Verbs", "French"])
    }

    @Test func pathsWalkToTheRootAndSurviveDamagedData() {
        #expect(hierarchy.path(for: verbs) == "Languages › Spanish › Verbs")
        #expect(hierarchy.path(for: verbs, separator: "::") == "Languages::Spanish::Verbs")
        #expect(hierarchy.path(for: UUID()).isEmpty)

        let a = UUID(), b = UUID()
        let cycle = DeckHierarchy([summary(a, "A", parent: b), summary(b, "B", parent: a)])
        #expect(cycle.pathComponents(for: a) == ["B", "A"])
        let orphan = DeckHierarchy([summary(a, "A", parent: UUID())])
        #expect(orphan.path(for: a) == "A")
    }

    @Test func searchDeckPathsUseTheSameWalk() {
        #expect(LibrarySearchExecution.deckPaths(hierarchy.summaries) == [
            "History", "Languages", "Languages::French", "Languages::Spanish", "Languages::Spanish::Verbs",
        ])
    }

    private func summary(_ id: UUID, _ name: String, parent: UUID?, position: Int64 = 0) -> DeckSummary {
        DeckSummary(id: id, name: name, parentID: parent, sortPosition: position, itemCount: 0, dueCount: 0)
    }
}
