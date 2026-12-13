import Foundation
import NeoAnkiCore
import UniformTypeIdentifiers

public extension UTType {
    /// Portable `.neodeck` file declared by both app bundles. The extension
    /// fallback keeps pickers working where the declaration isn't registered.
    static let neoDeck: UTType = UTType("com.neoanki2.portable-deck")
        ?? UTType(filenameExtension: PortableDeck.fileExtension, conformingTo: .data)
        ?? .data
}
