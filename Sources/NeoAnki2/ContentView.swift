import AppKit
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiDeckBuilderKit
import NeoAnkiFeatures
import NeoAnkiSharedUI
import SwiftUI
import UniformTypeIdentifiers

private struct ImportNotice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

enum ContentLayoutPolicy {
    static func usesLibrarySplitView(for route: AppRoute) -> Bool {
        switch route {
        case .study, .itemTypes:
            return false
        default:
            return true
        }
    }
}

struct ContentView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(PortableDeckOpenRequests.self) private var portableDeckOpenRequests
    @Environment(MacCloudSyncStatusModel.self) private var syncStatusModel: MacCloudSyncStatusModel?
    @Bindable var itemsModel: ItemsModel
    @Bindable var decksModel: DecksModel
    @Bindable var schedulingModel: SchedulingModel
    @Bindable var vocabularyLibraryModel: VocabularyLibraryModel
    @State private var appSession = AppSession()
    /// Persisted per user, not per browse session: whether you want to see
    /// answers is a standing preference, not something to rediscover.
    @AppStorage(AppPreferences.browseShowsAnswerColumn) private var browseShowsAnswerColumn = false
    @State private var itemBrowserFilter: ItemBrowserFilter = .all
    @State private var studyModel: StudyModel?
    @State private var sessionRecovery: StudySessionRecoveryModel
    @State private var studyScope: StudyScope = .allDecks
    @State private var templatesModel: ItemTypesFeatureModel?
    @State private var isEditingTemplate = false
    @State private var endSessionTrigger = false
    /// Lives here rather than in `StudyView` because the Study menu opens the
    /// card editor, and every study command has to stand down while it is open:
    /// the grade keys are unmodified, so they would otherwise land in a field.
    @State private var isEditingStudyCard = false
    @State private var statisticsSessionID: UUID?
    @State private var statisticsWorkspace: StatisticsWorkspace
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var importModel: ImportModel?
    @State private var isChoosingImportFile = false
    @State private var importNotice: ImportNotice?
    @State private var isCreatingGeneratedDeck = false
    @State private var portableDeckTransfer: PortableDeckTransferModel
    @State private var finderDeckSource: URL?
    @State private var firstStudy: FirstStudyGuide
    @State private var libraryWasEmptyAtAdd = false
    @State private var confirmsSampleDeckRemoval = false
    @State private var firstStudyError: String?
    @State private var libraryBackup: LibraryBackupFeatureModel?
    @State private var libraryBackupRequest: LibraryBackupRequest?
    private let libraryDirectory: URL?
    private let features: LibraryFeatureFactory
    private let makeStudyModel: () -> StudyModel
    private let makeImportModel: () -> ImportModel
    private let loadHome: (DeckScope, Date) async throws -> ColdLibraryHomeSnapshot
    private let deckBuilderRegistry: DeckBuilderRegistry

    private var isAddingItem: Bool {
        get { appSession.route == .addItem }
        nonmutating set { updateRoute(active: newValue, route: .addItem) }
    }

    private var isManagingTemplates: Bool {
        get { appSession.route == .itemTypes }
        nonmutating set { updateRoute(active: newValue, route: .itemTypes) }
    }

    private var isStudying: Bool {
        get {
            if case .study = appSession.route { return true }
            return false
        }
        nonmutating set {
            updateRoute(active: newValue, route: .study(studyScope.filter), matchingStudy: true)
        }
    }

    private var isBrowsing: Bool {
        get { appSession.route == .browse }
        nonmutating set { updateRoute(active: newValue, route: .browse) }
    }

    private var isShowingSavedResponses: Bool {
        get { appSession.route == .savedResponses }
        nonmutating set { updateRoute(active: newValue, route: .savedResponses) }
    }

    private var selectedItemID: SavedItemSummary.ID? {
        get {
            if case let .itemDetail(id) = appSession.route { return id }
            return nil
        }
        nonmutating set {
            if let newValue {
                appSession.route = .itemDetail(newValue)
            } else if case .itemDetail = appSession.route {
                appSession.route = .scopeHome
            }
        }
    }

    private var isShowingImport: Bool {
        get { appSession.presentation == .importItems }
        nonmutating set { updatePresentation(active: newValue, presentation: .importItems) }
    }

    private var isShowingDeckBuilder: Bool {
        get { appSession.presentation == .deckBuilder }
        nonmutating set { updatePresentation(active: newValue, presentation: .deckBuilder) }
    }

    private var isShowingVocabularyPacks: Bool {
        get { appSession.presentation == .vocabularyPacks }
        nonmutating set { updatePresentation(active: newValue, presentation: .vocabularyPacks) }
    }

    private var isAddingFromVocabulary: Bool {
        get {
            if case .wordCapture = appSession.presentation { return true }
            return false
        }
        nonmutating set {
            if newValue {
                appSession.show(.wordCapture(deckID: decksModel.selectedDeckID))
            } else if case .wordCapture = appSession.presentation {
                appSession.dismissPresentation()
            }
        }
    }

    private var importPresentation: Binding<Bool> {
        Binding(get: { isShowingImport }, set: { isShowingImport = $0 })
    }

    private var deckBuilderPresentation: Binding<Bool> {
        Binding(get: { isShowingDeckBuilder }, set: { isShowingDeckBuilder = $0 })
    }

    private var vocabularyPacksPresentation: Binding<Bool> {
        Binding(get: { isShowingVocabularyPacks }, set: { isShowingVocabularyPacks = $0 })
    }

    private var wordCapturePresentation: Binding<Bool> {
        Binding(get: { isAddingFromVocabulary }, set: { isAddingFromVocabulary = $0 })
    }

    private var syncIssuesPresentation: Binding<Bool> {
        Binding(
            get: { appSession.presentation == .syncIssues },
            set: { updatePresentation(active: $0, presentation: .syncIssues) }
        )
    }
#if DEBUG
    private let testingEnvironment: [String: String]
    private let testingInitialRoute: UITestRoute
#endif

#if DEBUG
    init(
        itemsModel: ItemsModel,
        decksModel: DecksModel,
        schedulingModel: SchedulingModel,
        vocabularyLibraryModel: VocabularyLibraryModel,
        library: any LibraryRepository,
        deckBuilderRegistry: DeckBuilderRegistry,
        testingEnvironment: [String: String] = [:],
        testingInitialRoute: UITestRoute = .library
    ) {
        self.itemsModel = itemsModel
        self.decksModel = decksModel
        self.schedulingModel = schedulingModel
        self.vocabularyLibraryModel = vocabularyLibraryModel
        self.features = LibraryFeatureFactory(library: library)
        self.libraryDirectory = (library as? SQLiteLibraryRepository)?.libraryDirectory
        _statisticsWorkspace = State(initialValue: features.makeStatisticsWorkspace())
        _sessionRecovery = State(initialValue: StudySessionRecoveryModel(library: library))
        _firstStudy = State(initialValue: features.makeFirstStudyGuide())
        self.makeStudyModel = { StudyModel(library: library) }
        self.makeImportModel = { ImportModel(itemsModel: itemsModel, library: library) }
        self.loadHome = { try await library.coldHomeSnapshot(scope: $0, asOf: $1) }
        _portableDeckTransfer = State(
            initialValue: PortableDeckTransferModel(library: library)
        )
        self.deckBuilderRegistry = deckBuilderRegistry
        self.testingEnvironment = testingEnvironment
        self.testingInitialRoute = testingInitialRoute
    }
#else
    init(
        itemsModel: ItemsModel,
        decksModel: DecksModel,
        schedulingModel: SchedulingModel,
        vocabularyLibraryModel: VocabularyLibraryModel,
        library: any LibraryRepository,
        deckBuilderRegistry: DeckBuilderRegistry
    ) {
        self.itemsModel = itemsModel
        self.decksModel = decksModel
        self.schedulingModel = schedulingModel
        self.vocabularyLibraryModel = vocabularyLibraryModel
        self.features = LibraryFeatureFactory(library: library)
        self.libraryDirectory = (library as? SQLiteLibraryRepository)?.libraryDirectory
        _statisticsWorkspace = State(initialValue: features.makeStatisticsWorkspace())
        _sessionRecovery = State(initialValue: StudySessionRecoveryModel(library: library))
        _firstStudy = State(initialValue: features.makeFirstStudyGuide())
        self.makeStudyModel = { StudyModel(library: library) }
        self.makeImportModel = { ImportModel(itemsModel: itemsModel, library: library) }
        self.loadHome = { try await library.coldHomeSnapshot(scope: $0, asOf: $1) }
        _portableDeckTransfer = State(
            initialValue: PortableDeckTransferModel(library: library)
        )
        self.deckBuilderRegistry = deckBuilderRegistry
    }
#endif

    var body: some View {
        rootContent
        .tint(DesignSystem.accent)
        .navigationTitle(windowTitle)
        .toolbar {
            if portableDeckTransfer.isBusy || testingForcePortableBusy {
                ToolbarItem(placement: .status) {
                    ProgressView("Transferring deck…")
                        .controlSize(.small)
                        .accessibilityIdentifier("portableDeckTransferBusy")
                }
            }
            if vocabularyLibraryModel.isImporting {
                ToolbarItem(placement: .status) {
                    ProgressView("Importing vocabulary pack…")
                        .controlSize(.small)
                        .accessibilityIdentifier("vocabularyPackImportBusy")
                }
            }
            if isManagingTemplates && !isEditingTemplate {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        closeItemTypes()
                    }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("templatesDone")
                }
            }
        }
        .onChange(of: isManagingTemplates) { _, managing in
            setTemplatesFocus(managing)
        }
        .onChange(of: isAddingItem) { _, adding in
            setAddItemFocus(adding)
        }
        .onChange(of: decksModel.selectedScope) { _, _ in
            if case .statistics = appSession.route { appSession.route = .statistics(decksModel.studyScope.filter) }
            selectedItemID = nil
            if isShowingSavedResponses { isShowingSavedResponses = false }
            Task { await reloadScope() }
        }
        .onAppear {
            AppStartupTrace.mark("content_appeared")
            if !decksModel.needsInitialLoad, !itemsModel.needsInitialLoad {
                AppStartupTrace.mark("home_ready")
            }
        }
        .onChange(of: nextFinderDeckSource, initial: true) { _, source in
            if source != nil {
                finderDeckSource = portableDeckOpenRequests.claimNext()
            }
        }
        .onDisappear {
            if let source = finderDeckSource {
                finderDeckSource = nil
                portableDeckOpenRequests.release(source)
            }
        }
        .environment(\.vocabularyPackRootURL, vocabularyLibraryModel.rootURL)
        .task {
            await refreshLibrary()
#if DEBUG
            await openTestingTransfersIfRequested()
            openTestingInitialRouteIfRequested()
#else
            if AppDatabase.isTesting,
               ProcessInfo.processInfo.environment["NEOANKI_TEST_INITIAL_ROUTE"] == "browse" {
                openBrowse()
            }
#endif
        }
        .task {
            await vocabularyLibraryModel.load()
        }
        .task {
            await trackDueCounts()
        }
        .onChange(of: scenePhase) { _, phase in
            updateForScenePhase(phase)
            // Coming back to the app can cross any amount of time, including a
            // study day rollover, so the counts are re-read before they are read.
            guard phase == .active else { return }
            Task { await refreshCounts() }
        }
        .fileImporter(
            isPresented: $isChoosingImportFile,
            allowedContentTypes: [.json, .commaSeparatedText],
            allowsMultipleSelection: false,
            onCompletion: handleImportFile
        )
        .sheet(isPresented: importPresentation) {
            if let importModel {
                ImportView(
                    model: importModel,
                    itemTypes: itemsModel.itemTypes,
                    decks: decksModel.summaries,
                    scope: decksModel.studyScope,
                    onCancel: { isShowingImport = false },
                    onImported: finishImport
                )
            }
        }
        .sheet(item: $libraryBackupRequest) { request in
            if let libraryBackup {
                LibraryBackupSheet(model: libraryBackup, initialAction: request.action,
                                   testingDirectory: libraryBackupTestingDirectory) {
                    libraryBackupRequest = nil
                }
            }
        }
        .sheet(isPresented: deckBuilderPresentation) {
            DeckBuilderSheet(
                registry: deckBuilderRegistry,
                context: deckBuilderContext,
                isImporting: portableDeckTransfer.isBusy || isCreatingGeneratedDeck,
                onGenerated: importGeneratedDeck,
                onCancel: { isShowingDeckBuilder = false },
                onPrepared: createPreparedDeck
            )
        }
        .sheet(isPresented: vocabularyPacksPresentation) {
            VocabularyPacksView(
                model: vocabularyLibraryModel,
                onImport: openVocabularyPackImport,
                onDone: { isShowingVocabularyPacks = false }
            )
        }
        .sheet(isPresented: wordCapturePresentation, onDismiss: {
            Task { await vocabularyLibraryModel.load() }
        }) {
            if let vocabulary = features.personalVocabulary {
                let refresh: @MainActor () async -> Void = {
                    await decksModel.load(asOf: .now)
                    await reloadScope()
                }
                VocabularyComposerView(vocabulary: vocabulary, decks: features.vocabularyDecks, startsCreating: true,
                                       deckID: decksModel.selectedDeckID, packRoot: vocabularyLibraryModel.rootURL,
                                       makeCustomCapture: {
                                           features.makeWordCapture(rootURL: vocabularyLibraryModel.rootURL, onSaved: refresh)
                                       }, onSaved: refresh)
            }
        }
        .sheet(isPresented: $schedulingModel.isShowingSettings) {
            SchedulingSettingsView(model: schedulingModel) {
                // A new rollover redraws the day's budget, which is a count
                // change across every scope and nothing more.
                await refreshCounts()
            }
        }
        .sheet(isPresented: syncIssuesPresentation) {
            if let syncStatusModel {
                MacSyncIssuesSheet(model: syncStatusModel) {
                    appSession.dismissPresentation(ifMatching: .syncIssues)
                }
            } else {
                NavigationStack {
                    SyncIssuesView(issues: appSession.syncIssues)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { appSession.dismissPresentation(ifMatching: .syncIssues) }
                            }
                        }
                }
                .frame(minWidth: 480, minHeight: 360)
            }
        }
        .alert(item: $importNotice) { notice in
            Alert(
                title: Text(notice.title),
                message: Text(notice.message),
                dismissButton: .default(Text("OK"))
            )
        }
        .alert(item: $portableDeckTransfer.notice) { notice in
            Alert(
                title: Text(notice.title),
                message: Text(notice.message),
                dismissButton: .default(Text("OK"))
            )
        }
        .alert(
            "Import Deck?",
            isPresented: Binding(get: { finderDeckSource != nil }, set: { _ in }),
            presenting: finderDeckSource
        ) { source in
            Button("Cancel", role: .cancel) {
                finderDeckSource = nil
                portableDeckOpenRequests.finish(source)
            }
            Button("Import Deck") {
                finderDeckSource = nil
                Task {
                    defer { portableDeckOpenRequests.finish(source) }
                    await importSelectedDeck(from: source)
                }
            }
        } message: { source in
            Text("Add “\(source.lastPathComponent)” to your library? Importing the same deck again creates a copy.")
        }
        .alert(item: $vocabularyLibraryModel.notice) { notice in
            Alert(
                title: Text(notice.title),
                message: Text(notice.message),
                dismissButton: .default(Text("OK"))
            )
        }
        .confirmationDialog(
            "Item Type Conflict",
            isPresented: Binding(
                get: { portableDeckTransfer.conflictingSource != nil },
                set: { if !$0 { portableDeckTransfer.cancelConflict() } }
            ),
            titleVisibility: .visible
        ) {
            Button("Use Matching Local Type") {
                resolvePortableDeckConflict(using: .useMatchingSchema)
            }
            .accessibilityIdentifier("portableDeckConflictUseLocal")
            Button("Import as New Type") {
                resolvePortableDeckConflict(using: .importAsDistinctRevision)
            }
            .accessibilityIdentifier("portableDeckConflictImportNew")
            Button("Cancel", role: .cancel) {
                portableDeckTransfer.cancelConflict()
            }
            .accessibilityIdentifier("portableDeckConflictCancel")
        } message: {
            Text(
                "This deck carries a different revision of an item type already in your library. "
                    + "You can reuse an identical local schema, keep both revisions, or cancel."
            )
        }
        .focusedSceneValue(\.studyCommandHandlers, studyCommandHandlers)
        .focusedSceneValue(\.libraryCommandHandlers, libraryCommandHandlers)
    }

    @ViewBuilder
    private var rootContent: some View {
        if ContentLayoutPolicy.usesLibrarySplitView(for: appSession.route) {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                DeckSidebarView(
                    decksModel: decksModel,
                    selection: $decksModel.selectedScope,
                    isShowingStatistics: Binding(
                        get: { if case .statistics = appSession.route { return true }; return false },
                        set: { statisticsSessionID = nil; appSession.route = $0 ? .statistics(.allDecks) : .scopeHome }
                    ),
                    isShowingSavedResponses: Binding(
                        get: { isShowingSavedResponses },
                        set: { showing in
                            if showing { selectedItemID = nil }
                            isShowingSavedResponses = showing
                        }
                    ),
                    isShowingKnownWords: Binding(
                        get: { appSession.route == .knownWords },
                        set: { updateRoute(active: $0, route: .knownWords) }
                    ),
                    onDeleteAllUnassigned: {
                        Task {
                            _ = await itemsModel.deleteAllUnassigned(scope: decksModel.studyScope)
                            await refreshLibrary(forceRefresh: true)
                        }
                    },
                    onDeckSettingsSaved: {
                        await refreshCounts()
                    },
                    onDeckProgressReset: {
                        await refreshLibrary(forceRefresh: true)
                    }
                )
                .navigationSplitViewColumnWidth(
                    min: DesignSystem.sidebarMin,
                    ideal: DesignSystem.sidebarIdeal,
                    max: DesignSystem.sidebarMax
                )
            } detail: {
                detail
            }
        } else {
            // Study and Item Types each own the full window. Keeping them
            // outside the library split prevents AppKit from reopening or
            // reserving space for a sidebar they do not use.
            detail
        }
    }

    private var windowTitle: String {
        if isStudying { return "Study" }
        if isManagingTemplates { return "Item Types" }
        if isShowingSavedResponses { return "Recordings" }
        if appSession.route == .knownWords { return "Known Words" }
        if isAddingItem { return "Add Item" }
        return "NeoAnki2"
    }

    private func updateRoute(
        active: Bool,
        route: AppRoute,
        matchingStudy: Bool = false
    ) {
        if active {
            appSession.route = route
            return
        }
        if matchingStudy {
            if case .study = appSession.route { appSession.route = .scopeHome }
        } else if appSession.route == route {
            appSession.route = .scopeHome
        }
    }

    private func updatePresentation(active: Bool, presentation: AppPresentation) {
        if active {
            appSession.show(presentation)
        } else {
            appSession.dismissPresentation(ifMatching: presentation)
        }
    }

    private var libraryCommandHandlers: LibraryCommandHandlers {
        LibraryCommandHandlers(
            openAddItem: { openAddItem() },
            openImport: { openImport() },
            openPortableDeckImport: openPortableDeckImport,
            openPortableDeckExport: { openPortableDeckExport() },
            openLibraryBackup: { openLibraryBackup($0) },
            openVocabularyPacks: { isShowingVocabularyPacks = true },
            openAddFromVocabulary: { isAddingFromVocabulary = true },
            openDeckBuilder: { isShowingDeckBuilder = true },
            openTemplates: { openTemplates() },
            openBrowse: { openBrowse() },
            toggleAnswerColumn: { browseShowsAnswerColumn.toggle() },
            showSidebar: { columnVisibility = .all },
            isAnswerColumnVisible: browseShowsAnswerColumn,
            canToggleAnswerColumn: isBrowsing,
            canAddItem: !itemsModel.itemTypes.isEmpty
                && !isStudying
                && !isManagingTemplates
                && !isAddingItem
                && !isShowingImport
                && !isShowingDeckBuilder
                && !isShowingVocabularyPacks
                && !isAddingFromVocabulary,
            canImport: !itemsModel.isLoading
                && !itemsModel.itemTypes.isEmpty
                && !isStudying
                && !isManagingTemplates
                && !isAddingItem
                && !isShowingImport
                && !isShowingDeckBuilder
                && !isShowingVocabularyPacks
                && !isAddingFromVocabulary,
            canImportPortableDeck: canTransferPortableDeck,
            canExportPortableDeck: canTransferPortableDeck && decksModel.selectedDeckID != nil,
            canManageLibraryBackup: libraryDirectory != nil && libraryBackupRequest == nil
                && !isStudying && !isShowingImport && !portableDeckTransfer.isBusy,
            canOpenVocabularyPacks: canUseVocabularyUI,
            canAddFromVocabulary: canUseVocabularyUI,
            canOpenDeckBuilder: canTransferPortableDeck && !deckBuilderRegistry.features.isEmpty,
            canOpenTemplates: !isStudying && !isManagingTemplates && !isAddingItem,
            canBrowse: !isBrowsing
                && !isStudying
                && !isManagingTemplates
                && !isAddingItem
                && itemsModel.scopeSummary.itemCount > 0
        )
    }

    private var canTransferPortableDeck: Bool {
        !portableDeckTransfer.isBusy
            && !testingForcePortableBusy
            && !isCreatingGeneratedDeck
            && finderDeckSource == nil
            && !itemsModel.isLoading
            && !decksModel.isLoading
            && !isStudying
            && !isManagingTemplates
            && !isAddingItem
            && !isShowingImport
            && !isShowingDeckBuilder
            && !isShowingVocabularyPacks
            && !isAddingFromVocabulary
    }

    private var nextFinderDeckSource: URL? {
        guard canTransferPortableDeck,
              scenePhase == .active,
              appSession.presentation == nil,
              !isChoosingImportFile,
              !schedulingModel.isShowingSettings,
              !vocabularyLibraryModel.isImporting,
              importNotice == nil,
              portableDeckTransfer.notice == nil,
              portableDeckTransfer.conflictingSource == nil,
              vocabularyLibraryModel.notice == nil else { return nil }
        return portableDeckOpenRequests.next
    }

    private var canUseVocabularyUI: Bool {
        !vocabularyLibraryModel.isImporting
            && !itemsModel.isLoading
            && !decksModel.isLoading
            && !isStudying
            && !isManagingTemplates
            && !isAddingItem
            && !isShowingImport
            && !isShowingDeckBuilder
            && !isShowingVocabularyPacks
            && !isAddingFromVocabulary
    }

    private var testingForcePortableBusy: Bool {
#if DEBUG
        portableDeckTransfer.testingForceBusy
            || (
                AppDatabase.isTesting
                    && testingEnvironment["NEOANKI_TEST_PORTABLE_BUSY"] == "1"
            )
#else
        portableDeckTransfer.testingForceBusy
#endif
    }

    private var deckBuilderContext: DeckBuilderHostContext {
        DeckBuilderHostContext(
            rootDecks: decksModel.summaries
                .filter { $0.parentID == nil }
                .map { DeckBuilderDeckOption(id: $0.id, name: $0.name) }
        )
    }

    private var studyCommandHandlers: StudyCommandHandlers {
        if isStudying, let studyModel {
            return StudyCommandHandlers(
                startStudy: nil,
                endSession: { endSessionTrigger = true },
                editCurrentCard: { isEditingStudyCard = true },
                grade: { rating in
                    Task { await studyModel.grade(rating) }
                },
                undoLastGrade: {
                    Task { await studyModel.undoLastGrade() }
                },
                changeLastGrade: { rating in
                    Task { await studyModel.changeLastGrade(to: rating) }
                },
                lastGradeRating: studyModel.pendingGradeUndo?.rating,
                canStartStudy: false,
                canEndSession: !isEditingStudyCard,
                canEditCurrentCard: studyModel.currentCard != nil
                    && !studyModel.isGrading
                    && !studyModel.isPreparingQueue
                    && !isEditingStudyCard,
                canGrade: studyModelCanGrade(studyModel),
                canUndoLastGrade: studyModel.canUndoLastGrade
                    && !studyModel.isGrading
                    && !isEditingStudyCard
            )
        }

        return StudyCommandHandlers(
            startStudy: { startStudy() },
            endSession: nil,
            editCurrentCard: nil,
            grade: nil,
            undoLastGrade: nil,
            canStartStudy: itemsModel.dueCount > 0 && !isStudying,
            canEndSession: false,
            canEditCurrentCard: false,
            canGrade: false,
            canUndoLastGrade: false
        )
    }

    private func studyModelCanGrade(_ studyModel: StudyModel) -> Bool {
        guard let card = studyModel.currentCard else { return false }
        return studyModel.isAnswerRevealed
            && !studyModel.isGrading
            && !studyModel.isPreparingQueue
            && !isEditingStudyCard
            && StudySupport.isSupportedInteraction(card.template.interaction)
    }

    @ViewBuilder
    private var detail: some View {
        if case let .statistics(scope) = appSession.route {
            StatisticsView(model: statisticsWorkspace.report(scope: scope, sessionID: statisticsSessionID))
                .id(scope)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Back to Deck") { appSession.route = .scopeHome }
                    }
                }
        } else if appSession.route == .knownWords, let vocabulary = features.personalVocabulary {
            KnownWordsView(vocabulary: vocabulary, decks: features.vocabularyDecks) {
                await refreshLibrary(forceRefresh: true)
            }
        } else if isShowingSavedResponses {
            SavedResponsesView(model: features.makeSavedResponses())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isManagingTemplates, let templatesModel {
            TemplatesView(
                model: templatesModel,
                isTemplateEditorPresented: $isEditingTemplate
            ) {
                await reloadScope()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isStudying, let studyModel {
            StudyView(
                model: studyModel,
                itemsModel: itemsModel,
                decksModel: decksModel,
                scope: studyScope,
                mediaStore: itemsModel.mediaStore,
                endSessionTrigger: $endSessionTrigger,
                isEditingCard: $isEditingStudyCard,
                prepareExtraStudy: { try await prepareExtraStudy(scope: studyScope, limit: $0) },
                onSessionStatistics: {
                    let sessionID = studyModel.learningTime.sessionID
                    let scope = studyScope.filter
                    endStudy()
                    statisticsSessionID = sessionID
                    appSession.route = .statistics(scope)
                }
            ) {
                endStudy()
            }
            .id(studyModel.session.id)
        } else if isAddingItem {
            NavigationStack {
                AddItemView(model: itemsModel, decksModel: decksModel) {
                    closeAddItem()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DesignSystem.detailBackground)
        } else if let selectedItemID,
                  let item = itemsModel.items.first(where: { $0.id == selectedItemID }) {
            NavigationStack {
                ItemDetailView(
                    model: itemsModel,
                    decksModel: decksModel,
                    scope: decksModel.studyScope,
                    summary: item,
                    onBack: { self.selectedItemID = nil },
                    onDeleted: {
                        self.selectedItemID = nil
                        // Deleting from the detail pane retires that item's cards,
                        // which the sidebar was counting.
                        Task { await refreshCounts() }
                    },
                    onSaved: { Task { await refreshCounts() } }
                )
            }
        } else if isBrowsing {
            ItemBrowserView(
                itemsModel: itemsModel,
                decksModel: decksModel,
                showsAnswerColumn: $browseShowsAnswerColumn,
                filter: $itemBrowserFilter,
                scope: decksModel.studyScope,
                onOpenItem: { selectedItemID = $0 },
                onAddItem: { openAddItem() },
                onStudy: { startStudy() },
                onDone: { closeBrowse() },
                onReady: { AppStartupTrace.mark("browse_ready") }
            )
        } else {
            let scope = decksModel.studyScope
            VStack(spacing: 0) {
            StudyResumeCard(recovery: sessionRecovery, onResume: resumeStudy)
            ScopeHomeView(
                itemsModel: itemsModel,
                statistics: statisticsWorkspace.home(scope: scope.filter),
                scope: scope,
                onStudy: { startStudy() },
                extraStudyAvailability: { try await features.extraStudyAvailability(in: scope.filter) },
                prepareExtraStudy: { try await prepareExtraStudy(scope: scope, limit: $0) },
                onBrowse: { openBrowse() },
                onBrowseItemsNeedingAttention: { openBrowse(filter: .needsAttention) },
                onAddItem: { openAddItem() },
                onOpenBacklog: {
                    statisticsSessionID = nil
                    statisticsWorkspace.report(scope: scope.filter).section = .workload
                    appSession.route = .statistics(scope.filter)
                },
                onTrySampleDeck: { trySampleDeck() },
                isPreparingSampleDeck: firstStudy.isWorking
            )
            .id(decksModel.studyScope.filter)
            .safeAreaInset(edge: .top, spacing: 0) {
                FirstStudyBanner(
                    guide: firstStudy,
                    dueCount: decksModel.allDecksDueCount,
                    isViewingSampleDeck: firstStudy.sampleDeckID.map { decksModel.selectedScope == .deck($0) } ?? false,
                    onStudyNow: {
                        decksModel.selectedScope = .allDecks
                        startStudy()
                    },
                    onRemoveSampleDeck: { confirmsSampleDeckRemoval = true }
                )
            }
            .confirmationDialog("Remove the sample deck?", isPresented: $confirmsSampleDeckRemoval, titleVisibility: .visible) {
                Button("Remove Sample Deck", role: .destructive) { removeSampleDeck() }
                    .accessibilityIdentifier("confirmRemoveSampleDeck")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This deletes Sample Deck with its items, cards, and review history.")
            }
            .alert("Sample Deck", isPresented: Binding(get: { firstStudyError != nil }, set: { if !$0 { firstStudyError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(firstStudyError ?? "") }
            .onChange(of: decksModel.summaries.map(\.id)) { _, ids in
                guard !decksModel.needsInitialLoad else { return }
                firstStudy.reconcile(deckIDs: Set(ids))
            }
            }
        }
    }

    private func openBrowse(filter: ItemBrowserFilter = .all) {
        selectedItemID = nil
        // Clear browse-only state while the table is not mounted. Doing this
        // from Done made SwiftUI rebuild the full table before dismissing it.
        itemBrowserFilter = filter
        itemsModel.searchText = ""
        let scope = decksModel.studyScope
        guard itemsModel.needsBrowseLoad else {
            isBrowsing = true
            return
        }
        itemsModel.beginBrowseLoad()
        isBrowsing = true
        Task {
            await itemsModel.load(scope: scope)
        }
    }

    private func closeBrowse() {
        isBrowsing = false
    }

    /// Creates the sample deck only on request, then opens its first session.
    private func trySampleDeck() {
        Task {
            do {
                let id = try await firstStudy.createSampleDeck()
                await decksModel.load()
                decksModel.selectedScope = .deck(id)
                await reloadScope()
                startStudy()
            } catch {
                firstStudyError = UserFacingError.message(from: error)
            }
        }
    }

    private func removeSampleDeck() {
        Task {
            do {
                try await firstStudy.removeSampleDeck()
                decksModel.selectedScope = .allDecks
                await refreshLibrary()
            } catch {
                firstStudyError = UserFacingError.message(from: error)
            }
        }
    }

    private func openAddItem() {
        libraryWasEmptyAtAdd = decksModel.libraryItemCount == 0
        selectedItemID = nil
        itemsModel.addItemDeckID = decksModel.defaultDeckIDForNewItem
        isAddingItem = true
    }

    private func openLibraryBackup(_ action: LibraryBackupAction) {
        guard let libraryDirectory else { return }
        if libraryBackup == nil {
            libraryBackup = features.makeLibraryBackup(
                plan: .beside(libraryDirectory: libraryDirectory, syncStateNames: MacLibraryBackup.syncStateNames),
                isSyncEnabled: { UserDefaults.standard.bool(forKey: AppPreferences.cloudSyncEnabled) },
                restoreBlockedReason: {
                    studyModel != nil || isStudying ? "End the current study session before restoring." : nil
                },
                onRestored: { _ in await reloadAfterLibraryRestore() }
            )
        }
        libraryBackupRequest = LibraryBackupRequest(action: action)
    }

    private var libraryBackupTestingDirectory: URL? {
#if DEBUG
        guard AppDatabase.isTesting, testingEnvironment["NEOANKI_TEST_BACKUP_FIXTURE"] == "1"
            || ProcessInfo.processInfo.environment["NEOANKI_TEST_BACKUP_FIXTURE"] == "1" else { return nil }
        return libraryDirectory?.appendingPathComponent("ui-test-backups", isDirectory: true)
#else
        nil
#endif
    }

    /// Every projection describes the replaced database; rebuild them.
    private func reloadAfterLibraryRestore() async {
        appSession.route = .scopeHome
        templatesModel = nil
        statisticsWorkspace = features.makeStatisticsWorkspace()
        await decksModel.load(asOf: .now)
        await reloadScope()
        await refreshCounts()
    }

    private func openImport() {
        importModel = makeImportModel()
        isChoosingImportFile = true
    }

    private func openVocabularyPackImport() {
        let panel = NSOpenPanel()
        panel.title = "Import Offline Vocabulary Pack"
        panel.prompt = "Import Pack"
        panel.message = "Select a local .neovocab directory. NeoAnki will validate and copy it."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let source = panel.url else { return }
        Task { _ = await vocabularyLibraryModel.importPack(from: source) }
    }

#if DEBUG
    private func openTestingTransfersIfRequested() async {
        guard AppDatabase.isTesting else { return }
        let environment = testingEnvironment.isEmpty
            ? ProcessInfo.processInfo.environment
            : testingEnvironment

        if let importPath = environment["NEOANKI_TEST_IMPORT_PATH"], !importPath.isEmpty {
            let source = URL(fileURLWithPath: importPath)
            guard let accessible = copyTestingTransferFile(source) else { return }
            importModel = makeImportModel()
            guard let importModel, await importModel.selectFile(accessible) else { return }
            isShowingImport = true
            return
        }

        if let portablePath = environment["NEOANKI_TEST_PORTABLE_IMPORT_PATH"], !portablePath.isEmpty {
            defer {
                if let completionPath = environment[
                    "NEOANKI_TEST_PORTABLE_IMPORT_COMPLETION_PATH"
                ] {
                    // AX snapshots can starve the main-thread state update that
                    // follows a fast import. A file acknowledgement lets the UI
                    // test wait for the real async boundary without querying AX.
                    _ = FileManager.default.createFile(
                        atPath: completionPath,
                        contents: Data()
                    )
                }
            }
            let source = URL(fileURLWithPath: portablePath)
            guard let accessible = copyTestingTransferFile(source) else { return }
            if let imported = await portableDeckTransfer.importDeck(from: accessible) {
                await refreshAfterPortableDeckImport(imported)
            }
        }
    }

    private func openTestingInitialRouteIfRequested() {
        guard AppDatabase.isTesting else { return }
        switch testingInitialRoute {
        case .library, .importSheet:
            break
        case .browse:
            openBrowse()
        case .addItem:
            openAddItem()
        case .templates:
            openTemplates()
        case .study:
            startStudy()
        }
    }
#endif

    private func copyTestingTransferFile(_ source: URL) -> URL? {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("neoanki-test-transfer-\(UUID().uuidString)")
            .appendingPathComponent(source.lastPathComponent)
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue {
                try FileManager.default.copyItem(at: source, to: destination)
            } else {
                try FileManager.default.copyItem(at: source, to: destination)
            }
            return destination
        } catch {
            return nil
        }
    }

    private func handleImportFile(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(urls):
            guard let url = urls.first else { return }
            Task {
                guard let importModel, await importModel.selectFile(url) else {
                    importNotice = ImportNotice(
                        title: "Could Not Import File",
                        message: importModel?.errorMessage ?? "Choose a JSON or CSV file."
                    )
                    return
                }
                isShowingImport = true
            }
        case let .failure(error):
            if let cocoaError = error as? CocoaError, cocoaError.code == .userCancelled {
                return
            }
            importNotice = ImportNotice(
                title: "Could Not Open File",
                message: "NeoAnki2 couldn’t open the selected file. Try choosing it again."
            )
        }
    }

    private func finishImport(_ count: Int) {
        isShowingImport = false
        let noun = count == 1 ? "item" : "items"
        importNotice = ImportNotice(
            title: "Import Complete",
            message: "\(count) \(noun) imported. To import the same file again without duplicates, turn on Skip items that already exist."
        )
        Task {
            let now = Date.now
            await decksModel.load(asOf: now)
        }
    }

    private func openPortableDeckImport() {
        switch PortableDeckImportSelection.choose() {
        case .cancelled:
            return
        case .invalidSelection:
            portableDeckTransfer.notice = PortableDeckTransferNotice(
                title: "Could Not Import Deck",
                message: "Choose a .neodeck file."
            )
        case let .selected(source):
            Task { await importSelectedDeck(from: source) }
        }
    }

    private func importSelectedDeck(from source: URL) async {
        if let imported = await portableDeckTransfer.importDeck(from: source) {
            await refreshAfterPortableDeckImport(imported)
        }
    }

    private func createPreparedDeck(_ creation: GeneratedDeckCreation) {
        guard !isCreatingGeneratedDeck else { return }
        isCreatingGeneratedDeck = true
        Task {
            defer { isCreatingGeneratedDeck = false }
            do {
                let outcome = try await features.deckCreation.create(creation.prepared, parentDeckID: creation.parentDeckID, context: creation.command)
                await refreshAfterPortableDeckImport(outcome.result)
                portableDeckTransfer.notice = PortableDeckTransferNotice(title: "Deck Imported",
                    message: outcome.warnings.first ?? "\(outcome.result.itemCount) items imported.")
                isShowingDeckBuilder = false
            } catch {
                portableDeckTransfer.notice = PortableDeckTransferNotice(title: "Could Not Create Deck", message: error.localizedDescription)
            }
        }
    }

    private func importGeneratedDeck(_ generated: GeneratedDeckBundle) {
        guard !isCreatingGeneratedDeck else { generated.cleanup(); return }
        isCreatingGeneratedDeck = true
        Task {
            defer { generated.cleanup(); isCreatingGeneratedDeck = false }
            do {
                let result = try await features.deckCreation.importGeneratedBundle(
                    from: generated.bundleURL, parentDeckID: generated.destinationDeckID)
                await refreshAfterPortableDeckImport(result)
                isShowingDeckBuilder = false
            } catch {
                portableDeckTransfer.notice = PortableDeckTransferNotice(title: "Could Not Create Deck", message: error.localizedDescription)
            }
        }
    }

    private func refreshAfterPortableDeckImport(_ result: PortableDeckImportResult) async {
        let now = Date.now
        await decksModel.load(asOf: now)
        if let rootID = result.deckIDs.first,
           decksModel.summaries.contains(where: { $0.id == rootID }) {
            decksModel.selectedScope = .deck(rootID)
        }
        itemsModel.invalidateItemTypes()
        await reloadScope(asOf: now)
        await templatesModel?.load()
    }

    private func resolvePortableDeckConflict(
        using resolution: PortableDeckTypeConflictResolution
    ) {
        Task {
            guard let imported = await portableDeckTransfer.resolveConflict(using: resolution) else {
                return
            }
            await refreshAfterPortableDeckImport(imported)
        }
    }

    private func openPortableDeckExport() {
        guard let deckID = decksModel.selectedDeckID else { return }
#if DEBUG
        if AppDatabase.isTesting,
           let exportPath = testingEnvironment["NEOANKI_TEST_PORTABLE_EXPORT_PATH"],
           !exportPath.isEmpty {
            let destination = URL(fileURLWithPath: exportPath)
            Task {
                await portableDeckTransfer.exportDeck(id: deckID, to: destination)
            }
            return
        }
#endif
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.neoDeck]
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let deckName = decksModel.deckName(for: deckID) ?? "Deck"
        panel.nameFieldStringValue = "\(safeExportFileName(deckName)).\(PortableDeck.fileExtension)"
        guard panel.runModal() == .OK, var destination = panel.url else { return }
        if destination.pathExtension.lowercased() != PortableDeck.fileExtension {
            destination.appendPathExtension(PortableDeck.fileExtension)
        }
        Task {
            await portableDeckTransfer.exportDeck(id: deckID, to: destination)
        }
    }

    private func safeExportFileName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:")
        let components = name.components(separatedBy: invalid)
        let safe = components.joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return safe.isEmpty ? "Deck" : safe
    }

    private func closeAddItem() {
        isAddingItem = false
        columnVisibility = .all
        // A new item changes deck counts too, so the sidebar reloads with it.
        let wasEmpty = libraryWasEmptyAtAdd
        libraryWasEmptyAtAdd = false
        Task {
            await decksModel.refreshCounts()
            // Offer "Study now" once, after the first item of an empty library.
            firstStudy.itemCreated(libraryWasEmpty: wasEmpty && decksModel.libraryItemCount > 0)
        }
    }

    private func updateForScenePhase(_ phase: ScenePhase) {
        if phase == .active {
            studyModel?.resumeReviewTiming()
        } else {
            studyModel?.pauseReviewTiming()
        }
    }

    private func reloadScope(asOf now: Date = .now) async {
        let scope = decksModel.studyScope
        itemsModel.setCachedScope(scope)
        itemsModel.addItemDeckID = decksModel.defaultDeckIDForNewItem
        if isBrowsing {
            await itemsModel.load(scope: scope, asOf: now)
        } else {
            await itemsModel.loadHome(scope: scope, asOf: now)
        }
    }

    /// Reloads decks and the selected scope against one instant. Two separate
    /// `.now` reads are what let the sidebar total and the detail pane disagree
    /// about how many cards are due.
    private func refreshLibrary(forceRefresh: Bool = false) async {
        if !forceRefresh,
           !decksModel.needsInitialLoad,
           !itemsModel.needsInitialLoad {
            AppStartupTrace.mark("home_ready")
            return
        }
        let now = Date.now
        if decksModel.needsInitialLoad || itemsModel.needsInitialLoad {
            let scope = decksModel.studyScope
            do {
                let snapshot = try await loadHome(scope.filter, now)
                decksModel.applyColdHomeSnapshot(snapshot)
                itemsModel.setCachedScope(scope)
                itemsModel.addItemDeckID = decksModel.defaultDeckIDForNewItem
                itemsModel.applyColdHomeSnapshot(snapshot, scope: scope)
                AppStartupTrace.mark("home_ready")
                return
            } catch {
                // Preserve the established model-owned error presentation.
            }
        }
        await decksModel.loadOrRefresh(asOf: now)
        await reloadScope(asOf: now)
        AppStartupTrace.mark("home_ready")
    }

    private func refreshAfterStudy(studiedItemIDs: Set<UUID>) async {
        let now = Date.now
        await decksModel.refreshCounts(asOf: now)
        await itemsModel.refreshSchedules(for: studiedItemIDs, asOf: now)
        // Last, and only after the visible surfaces are true: fitting is the
        // one thing here the learner is not waiting to see. New parameters
        // affect grades from here on, not any due time already on screen.
        await schedulingModel.requestAutomaticMaintenance()
    }

    /// Re-reads only what is due, on both surfaces, against one instant. This is
    /// the path for changes the learner did not ask to see — a card falling due,
    /// a save elsewhere — so it revises numbers in place and never reloads.
    private func refreshCounts() async {
        let now = Date.now
        await decksModel.refreshCounts(asOf: now)
        await itemsModel.refreshCounts(asOf: now)
    }

    /// Keeps the due counts true while the window just sits there. Cards come
    /// back on a schedule, so this waits for the next one rather than polling on
    /// a fixed beat: precise when something is about to fall due, near-free when
    /// nothing is.
    ///
    /// It runs in every mode. Study reads its own queue and is forbidden from
    /// showing these numbers, and the editors cover them, so a revision there is
    /// invisible rather than wrong — and skipping it would mean trusting flags
    /// this long-lived task cannot see change.
    private func trackDueCounts() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(dueCountRefreshDelay))
            guard !Task.isCancelled else { return }
            await refreshCounts()
        }
    }

    private var dueCountRefreshDelay: TimeInterval {
        // The ceiling bounds how stale decks outside the selected scope can get.
        // The floor keeps an already-overdue card from spinning this loop.
        let ceiling: TimeInterval = 60
        guard let nextStudyAt = itemsModel.scopeSummary.nextStudyAt else { return ceiling }
        return min(max(nextStudyAt.timeIntervalSinceNow, 5), ceiling)
    }

    private func startStudy() {
        studyScope = decksModel.studyScope
        studyModel = makeStudyModel()
        isStudying = true
    }

    private func resumeStudy(_ offer: StudySessionRecoveryModel.Offer) {
        sessionRecovery.consume()
        studyScope = StudyScope(filter: offer.scope, label: offer.title)
        let model = makeStudyModel()
        model.resumesSavedSession = true
        studyModel = model
        isStudying = true
    }

    private func prepareExtraStudy(scope: StudyScope, limit: Int) async throws -> (@MainActor () -> Void) {
        let extra = makeStudyModel()
        try await extra.session.startExtraStudy(scope: scope.filter, title: scope.label, limit: limit)
        return {
            let studiedItemIDs = studyModel?.reviewedItemIDs ?? []
            if !studiedItemIDs.isEmpty {
                Task { await refreshAfterStudy(studiedItemIDs: studiedItemIDs) }
            }
            studyScope = scope
            studyModel = extra
            isStudying = true
        }
    }

    private func endStudy() {
        isStudying = false
        isEditingStudyCard = false
        let studiedItemIDs = studyModel?.reviewedItemIDs ?? []
        studyModel = nil
        Task {
            await refreshAfterStudy(studiedItemIDs: studiedItemIDs)
        }
    }

    private func closeItemTypes() {
        isEditingTemplate = false
        Task {
            itemsModel.invalidateItemTypes()
            await reloadScope()
            isManagingTemplates = false
            columnVisibility = .all
        }
    }

    private func openTemplates() {
        if templatesModel == nil {
            guard let studio = features.makeItemTypesModel() else { return }
            templatesModel = studio
        }
        templatesModel?.creationDeckID = decksModel.selectedDeckID
        selectedItemID = nil
        isEditingTemplate = false
        isManagingTemplates = true
        setTemplatesFocus(true)
    }

    private func setAddItemFocus(_ focused: Bool) {
        let update = {
            columnVisibility = focused ? .detailOnly : .all
        }
        if reduceMotion || AppDatabase.isTesting {
            update()
        } else {
            withAnimation(.easeOut(duration: DesignSystem.revealDuration)) {
                update()
            }
        }
    }

    private func setTemplatesFocus(_ focused: Bool) {
        let update = {
            columnVisibility = focused ? .detailOnly : .all
        }
        if reduceMotion || AppDatabase.isTesting {
            update()
        } else {
            withAnimation(.easeOut(duration: DesignSystem.revealDuration)) {
                update()
            }
        }
    }

}
