import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures

#if os(iOS)
typealias MobileAppModel = LibraryFeatureModel

extension LibraryFeatureModel {
    func beginStudy(scope: DeckScope) async {
        await beginStudy(scope: scope, title: scopeTitle(scope))
    }

    func createDeck(name: String) async throws {
        try await createDeck(name: name, parentID: nil, newCardsPerDay: nil)
    }
}
#endif

extension LibraryFeatureModel {
    /// Text for an error alert, from the shared user-facing error table.
    static func message(for error: Error) -> String {
        UserFacingErrorMessages.message(from: error)
    }
}
