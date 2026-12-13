import Foundation
import NeoAnkiCore

public extension PortableDeck {
    /// The file name an export suggests for a deck: its name with path
    /// separators replaced, or "Deck" when nothing remains.
    static func suggestedFileName(forDeckNamed name: String) -> String {
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/:"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(safe.isEmpty ? "Deck" : safe).\(fileExtension)"
    }
}
