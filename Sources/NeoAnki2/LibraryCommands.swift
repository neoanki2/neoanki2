import NeoAnkiSharedUI
import SwiftUI

struct LibraryCommandHandlers {
    var openAddItem: (() -> Void)?
    var openImport: (() -> Void)?
    var openPortableDeckImport: (() -> Void)?
    var openPortableDeckExport: (() -> Void)?
    var openLibraryBackup: ((LibraryBackupAction) -> Void)?
    var openVocabularyPacks: (() -> Void)?
    var openAddFromVocabulary: (() -> Void)?
    var openDeckBuilder: (() -> Void)?
    var openTemplates: (() -> Void)?
    var openBrowse: (() -> Void)?
    var toggleAnswerColumn: (() -> Void)?
    var showSidebar: (() -> Void)?
    var isAnswerColumnVisible = false
    var canToggleAnswerColumn = false
    var canAddItem = false
    var canImport = false
    var canImportPortableDeck = false
    var canExportPortableDeck = false
    var canManageLibraryBackup = false
    var canOpenVocabularyPacks = false
    var canAddFromVocabulary = false
    var canOpenDeckBuilder = false
    var canOpenTemplates = false
    var canBrowse = false
}

private struct LibraryCommandHandlersKey: FocusedValueKey {
    typealias Value = LibraryCommandHandlers
    static var defaultValue: LibraryCommandHandlers? { nil }
}

extension FocusedValues {
    var libraryCommandHandlers: LibraryCommandHandlers? {
        get { self[LibraryCommandHandlersKey.self] }
        set { self[LibraryCommandHandlersKey.self] = newValue }
    }
}

struct LibraryCommands: Commands {
    @FocusedValue(\.libraryCommandHandlers) private var handlers

    var body: some Commands {
        // Adding an item is the second most common thing anyone does here, so it
        // belongs where Mac users look first — and it is the only path VoiceOver
        // menu navigation can find. The standard New group is replaced rather
        // than extended because documents, windows, and tabs mean nothing here.
        CommandGroup(replacing: .newItem) {
            Button(LibraryCommandAvailability.newItemTitle) {
                handlers?.openAddItem?()
            }
            .keyboardShortcut(LibraryCommandShortcut.newItem)
            .disabled(!(handlers?.canAddItem ?? false))

            Button("Add Word…") {
                handlers?.openAddFromVocabulary?()
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(!(handlers?.canAddFromVocabulary ?? false))
        }

        CommandGroup(after: .importExport) {
            Button("Import…") {
                handlers?.openImport?()
            }
            .disabled(!(handlers?.canImport ?? false))

            Divider()

            Button("Import Deck…") {
                handlers?.openPortableDeckImport?()
            }
            .disabled(!(handlers?.canImportPortableDeck ?? false))

            Button("Export Deck…") {
                handlers?.openPortableDeckExport?()
            }
            .disabled(!(handlers?.canExportPortableDeck ?? false))

            Divider()

            Button("Back Up Library…") {
                handlers?.openLibraryBackup?(.backUp)
            }
            .disabled(!(handlers?.canManageLibraryBackup ?? false))

            Button("Verify Backup…") {
                handlers?.openLibraryBackup?(.verify)
            }
            .disabled(!(handlers?.canManageLibraryBackup ?? false))

            Button("Restore from Backup…") {
                handlers?.openLibraryBackup?(.restore)
            }
            .disabled(!(handlers?.canManageLibraryBackup ?? false))

            Divider()

            Button("Build Deck…") {
                handlers?.openDeckBuilder?()
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .disabled(!(handlers?.canOpenDeckBuilder ?? false))
        }

        CommandMenu("Library") {
#if DEBUG
            if AppDatabase.isTesting {
                Button("Show Sidebar") {
                    handlers?.showSidebar?()
                }
                .keyboardShortcut("0", modifiers: .command)

                Divider()
            }
#endif
            Button(LibraryCommandAvailability.browseItemsTitle) {
                handlers?.openBrowse?()
            }
            .keyboardShortcut(LibraryCommandShortcut.browseItems)
            .disabled(!(handlers?.canBrowse ?? false))

            Button(
                LibraryCommandAvailability.answerColumnTitle(
                    isVisible: handlers?.isAnswerColumnVisible == true
                )
            ) {
                handlers?.toggleAnswerColumn?()
            }
            .keyboardShortcut(LibraryCommandShortcut.toggleAnswerColumn)
            .disabled(!(handlers?.canToggleAnswerColumn ?? false))

            Divider()

            Button("Vocabulary Packs…") {
                handlers?.openVocabularyPacks?()
            }
            .disabled(!(handlers?.canOpenVocabularyPacks ?? false))

            Divider()

            Button("Item Types…") {
                handlers?.openTemplates?()
            }
            .keyboardShortcut(TemplatesNavigatorPolicy.openShortcut)
            .disabled(!(handlers?.canOpenTemplates ?? false))
        }
    }
}
