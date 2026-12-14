import Foundation
import NeoAnkiApplication
import NeoAnkiFeatures

/// The Mac shell's names for the shared library models. The deck navigator,
/// item browser, and their commands live in `NeoAnkiFeatures`; the shell keeps
/// the sidebar, `Table`, menus, keyboard shortcuts, and drag and drop.
typealias DecksModel = DeckListFeatureModel
typealias ItemsModel = ItemBrowserFeatureModel
typealias SidebarSelection = DeckListSelection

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
