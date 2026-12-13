#if os(iOS)
import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures

typealias MobileAppModel = LibraryFeatureModel

enum MobileScope: Hashable, Sendable {
    case allDecks
    case unassigned
    case deck(UUID)

    var filter: DeckScope {
        switch self {
        case .allDecks: .allDecks
        case .unassigned: .unassigned
        case let .deck(id): .deck(id)
        }
    }

    init(_ scope: DeckScope) {
        switch scope {
        case .allDecks: self = .allDecks
        case .unassigned: self = .unassigned
        case let .deck(id, _): self = .deck(id)
        }
    }
}

extension LibraryFeatureModel {
    func scopeTitle(_ scope: MobileScope) -> String {
        switch scope {
        case .allDecks: "All Decks"
        case .unassigned: "Unassigned"
        case let .deck(id): decks.first(where: { $0.id == id })?.name ?? "Deck"
        }
    }

    func summary(for scope: MobileScope) async throws -> ScopeSummary {
        try await scopeSummary(for: scope.filter)
    }

    func beginStudy(scope: MobileScope) async {
        await beginStudy(scope: scope.filter, title: scopeTitle(scope))
    }

    func createDeck(name: String) async throws {
        try await createDeck(name: name, parentID: nil, newCardsPerDay: nil)
    }
}
#endif
