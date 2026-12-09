import Foundation
import NeoAnkiApplication

/// The shell state that decides which library commands are available. The
/// window collects it from its models and session; keeping the decision here
/// lets the menu gating be tested without a window.
struct LibraryShellState: Equatable {
    var route: AppRoute = .scopeHome
    var presentation: AppPresentation?
    var isLoadingItems = false
    var isLoadingDecks = false
    var hasItemTypes = true
    var scopeItemCount = 0
    var selectedDeckID: UUID?
    /// A portable import or export is running.
    var isPortableTransferBusy = false
    /// Test fixtures can hold the transfer indicator on without a transfer.
    var forcesPortableTransferBusy = false
    var isCreatingGeneratedDeck = false
    var hasPendingFinderDeck = false
    var isVocabularyImporting = false
    var hasLibraryDirectory = true
    var isLibraryBackupOpen = false
    var hasDeckBuilders = true
}

/// Which File and Library menu commands the Mac shell enables.
struct LibraryCommandAvailability: Equatable {
    let state: LibraryShellState

    init(_ state: LibraryShellState) {
        self.state = state
    }

    var isStudying: Bool {
        if case .study = state.route { return true }
        return false
    }

    var isManagingTemplates: Bool { state.route == .itemTypes }
    var isAddingItem: Bool { state.route == .addItem }
    var isBrowsing: Bool { state.route == .browse }
    var isShowingImport: Bool { state.presentation == .importItems }
    var isShowingDeckBuilder: Bool { state.presentation == .deckBuilder }
    var isShowingVocabularyPacks: Bool { state.presentation == .vocabularyPacks }

    var isAddingFromVocabulary: Bool {
        if case .wordCapture = state.presentation { return true }
        return false
    }

    /// The toolbar shows "Transferring deck…" while this is true.
    var showsPortableTransferBusy: Bool {
        state.isPortableTransferBusy || state.forcesPortableTransferBusy
    }

    /// Study, Item Types, Add Item, and every library sheet own the window.
    private var hasExclusiveDestination: Bool {
        isStudying || isManagingTemplates || isAddingItem || isShowingImport
            || isShowingDeckBuilder || isShowingVocabularyPacks || isAddingFromVocabulary
    }

    var canAddItem: Bool {
        state.hasItemTypes && !hasExclusiveDestination
    }

    var canImport: Bool {
        !state.isLoadingItems && state.hasItemTypes && !hasExclusiveDestination
    }

    var canTransferPortableDeck: Bool {
        !showsPortableTransferBusy
            && !state.isCreatingGeneratedDeck
            && !state.hasPendingFinderDeck
            && !state.isLoadingItems
            && !state.isLoadingDecks
            && !hasExclusiveDestination
    }

    var canImportPortableDeck: Bool { canTransferPortableDeck }

    /// A portable deck is exported from one selected deck, never from a
    /// virtual scope such as All Decks.
    var canExportPortableDeck: Bool {
        canTransferPortableDeck && state.selectedDeckID != nil
    }

    var canManageLibraryBackup: Bool {
        state.hasLibraryDirectory && !state.isLibraryBackupOpen
            && !isStudying && !isShowingImport && !state.isPortableTransferBusy
    }

    var canUseVocabularyUI: Bool {
        !state.isVocabularyImporting
            && !state.isLoadingItems
            && !state.isLoadingDecks
            && !hasExclusiveDestination
    }

    var canOpenDeckBuilder: Bool {
        canTransferPortableDeck && state.hasDeckBuilders
    }

    var canOpenTemplates: Bool {
        !isStudying && !isManagingTemplates && !isAddingItem
    }

    var canBrowse: Bool {
        !isBrowsing && !isStudying && !isManagingTemplates && !isAddingItem && state.scopeItemCount > 0
    }

    var canToggleAnswerColumn: Bool { isBrowsing }
}

extension ContentLayoutPolicy {
    /// Add Item and Item Types focus the window on their editor: the library
    /// sidebar collapses while they are open. Add Item keeps the split view,
    /// so the learner can still reveal the sidebar; Item Types has none.
    static func collapsesSidebar(for route: AppRoute) -> Bool {
        switch route {
        case .addItem, .itemTypes:
            return true
        default:
            return false
        }
    }
}

/// What the library window shows while, and after, the library opens.
enum AppLaunchPresentation: Equatable {
    case starting
    case library
    case failed(message: String)

    static let failureTitle = "Could Not Start"
    static let failureIdentifier = "bootstrapError"
    static let forcedTestingFailureMessage = "NeoAnki2 couldn’t open the test library."

    init(libraryReady: Bool, bootstrapError: String?) {
        if libraryReady {
            self = .library
        } else if let bootstrapError {
            self = .failed(message: bootstrapError)
        } else {
            self = .starting
        }
    }

    /// Library commands and the toolbar exist only once a library is open; a
    /// failed start shows its explanation instead.
    var showsLibrary: Bool { self == .library }

    /// The failure that test fixtures request through their launch
    /// environment or arguments, if any.
    static func forcedFailure(
        isTesting: Bool,
        environment: [String: String],
        arguments: [String]
    ) -> String? {
        let requested = isTesting && environment["NEOANKI_TEST_BOOTSTRAP_FAILURE"] == "1"
            || arguments.contains("-NeoAnkiBootstrapFailure")
        return requested ? forcedTestingFailureMessage : nil
    }
}

/// How a choice from the system file importer continues the import.
enum ImportFilePickerOutcome: Equatable {
    /// The learner closed the picker; nothing opens and nothing is reported.
    case cancelled
    case selected(URL)
    case failed(title: String, message: String)

    init(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(urls):
            if let url = urls.first {
                self = .selected(url)
            } else {
                self = .cancelled
            }
        case let .failure(error):
            if let cocoaError = error as? CocoaError, cocoaError.code == .userCancelled {
                self = .cancelled
            } else {
                self = .failed(
                    title: "Could Not Open File",
                    message: "NeoAnki2 couldn’t open the selected file. Try choosing it again."
                )
            }
        }
    }
}
