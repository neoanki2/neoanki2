import Foundation
import NeoAnkiApplication
import NeoAnkiFeatures

// The deck navigator (`DeckListFeatureModel`), item browser
// (`ItemBrowserFeatureModel`), and their commands live in `NeoAnkiFeatures`;
// the Mac shell keeps the sidebar, `Table`, menus, keyboard shortcuts, and
// drag and drop.

extension DeckListFeatureModel {
    /// The Mac deck navigator. Deleting a deck on the Mac deletes its subdecks
    /// and every item they contain, after a confirmation that counts them.
    convenience init(
        library: any LibraryBrowsing & LibraryDeckManaging,
        onDueCountChange: (@MainActor (Int) -> Void)? = nil,
        reads: NativeLibraryReadCoordinator? = nil
    ) {
        self.init(library: library, deckRemoval: .deleteSubtreeAndItems,
                  onDueCountChange: onDueCountChange, reads: reads)
    }
}
