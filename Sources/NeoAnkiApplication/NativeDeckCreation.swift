import Foundation
import NeoAnkiCore

/// Native generated creation shares the same command boundary on both
/// platforms. Platform views own only presentation.
public struct NativeDeckCreation: Sendable {
    private let library: any LibraryTransferring
    public init(library: any LibraryTransferring) { self.library = library }
    @MainActor
    public func create(_ prepared: PreparedGeneratedDeck, parentDeckID: UUID,
                       context: NativeCommandContext) async throws -> (result: PortableDeckImportResult, warnings: [String]) {
        try await NativeLibraryCommands.createGeneratedDeck(on: library,
            prepared: prepared, parentDeckID: parentDeckID, context: context)
    }
}
