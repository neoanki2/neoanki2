import NeoAnkiCore
import NeoAnkiApplication
import NeoAnkiDeckBuilderKit
import NeoAnkiSharedUI
import NeoAnkiCloudSync
import PoemDeckBuilder
import ProseDeckBuilder
import NeoAnkiTextEditing
import OSLog
import SwiftUI

private struct InitialLibraryPayload: Sendable {
    let library: SQLiteLibraryRepository
    let mediaStore: MediaStore?
    let snapshot: ColdLibraryHomeSnapshot?
    let vocabularyRootURL: URL
}

private let isDocumentationScreenshotCapture =
    ProcessInfo.processInfo.environment["NEOANKI_DOC_SCREENSHOTS"] == "1"
private let isFunctionalUITestRun =
    ProcessInfo.processInfo.environment["NEOANKI_TESTING"] == "1"
// The functional test scene includes a 52-point title/toolbar region. Keeping
// its content at 588 points produces the intended 640-point outer window while
// still fitting the smallest macOS CI screen's visible frame.
private let functionalUITestContentHeight: CGFloat = 588

private let documentationScreenshotColorScheme: ColorScheme? = {
    guard isDocumentationScreenshotCapture else { return nil }
    return ProcessInfo.processInfo.environment["NEOANKI_DOC_APPEARANCE"] == "light"
        ? .light
        : .dark
}()

@main
struct NeoAnki2App: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var itemsModel: ItemsModel?
    @State private var decksModel: DecksModel?
    @State private var schedulingModel: SchedulingModel?
    @State private var library: SQLiteLibraryRepository?
    @State private var vocabularyLibraryModel: VocabularyLibraryModel?
    @State private var apiControlModel: APIControlModel?
    @State private var bootstrapError: String?
    @State private var syncService: OfflineFirstSyncService?
    @State private var syncStatusModel = MacCloudSyncStatusModel()
    @Environment(\.openWindow) private var openWindow
    @AppStorage(AppPreferences.cloudSyncEnabled) private var cloudSyncEnabled = false
#if DEBUG
    @State private var testConfiguration: UITestRuntimeConfiguration?
    @State private var testGeneration = 0
#endif
    @State private var isBootstrapping = false
#if DEBUG
    @State private var testControlMonitor = UITestControlMonitor()
#endif
    private let initialLibraryTask: Task<InitialLibraryPayload, Error>?

    init() {
        AppStartupTrace.mark("app_init")
        if AppDatabase.isTesting {
            AppPreferences.resetForTesting()
        }
        let shouldFail = AppDatabase.isTesting
            && ProcessInfo.processInfo.environment["NEOANKI_TEST_BOOTSTRAP_FAILURE"] == "1"
            || ProcessInfo.processInfo.arguments.contains("-NeoAnkiBootstrapFailure")
        if shouldFail {
            initialLibraryTask = nil
        } else {
            let databaseURL = AppDatabase.defaultURL
            initialLibraryTask = Task.detached(priority: .userInitiated) {
                AppStartupTrace.mark("bootstrap_begin")
                try FileManager.default.createDirectory(
                    at: databaseURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let library = try SQLiteLibraryRepository(databaseURL: databaseURL)
                AppStartupTrace.mark("store_opened")
                try await library.bootstrap()
                AppStartupTrace.mark("store_bootstrapped")
                try await UITestScenarioSeeder.seedIfRequested(store: library)
                AppStartupTrace.mark("scenario_ready")
                // Counts first; maturity evidence is read after Home appears.
                let snapshot = try? await library.initialHomeSnapshot(
                    scope: .allDecks,
                    asOf: .now
                )
                AppStartupTrace.mark("snapshot_ready")
                return InitialLibraryPayload(
                    library: library,
                    mediaStore: await library.mediaStore(),
                    snapshot: snapshot,
                    vocabularyRootURL: databaseURL.deletingLastPathComponent()
                        .appendingPathComponent("Vocabulary Packs", isDirectory: true)
                )
            }
        }
    }

    var body: some Scene {
        WindowGroup(id: "library") {
            ZStack {
                if let itemsModel, let decksModel, let schedulingModel, let vocabularyLibraryModel,
                   let library {
#if DEBUG
                    ContentView(
                        itemsModel: itemsModel,
                        decksModel: decksModel,
                        schedulingModel: schedulingModel,
                        vocabularyLibraryModel: vocabularyLibraryModel,
                        library: library,
                        deckBuilderRegistry: .production,
                        testingEnvironment: activeTestingEnvironment,
                        testingInitialRoute: testConfiguration?.initialRoute
                            ?? initialTestingRoute
                    )
                    .id(testGeneration)
#else
                    ContentView(
                        itemsModel: itemsModel,
                        decksModel: decksModel,
                        schedulingModel: schedulingModel,
                        vocabularyLibraryModel: vocabularyLibraryModel,
                        library: library,
                        deckBuilderRegistry: .production
                    )
#endif
                } else if case let .failed(message) = AppLaunchPresentation(
                    libraryReady: false,
                    bootstrapError: bootstrapError
                ) {
                    ContentUnavailableView {
                        Label(AppLaunchPresentation.failureTitle, systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    }
                    .accessibilityIdentifier(AppLaunchPresentation.failureIdentifier)
                } else {
                    ProgressView("Starting…")
                }
            }
            .frame(
                minWidth: isDocumentationScreenshotCapture ? 1_024 : isFunctionalUITestRun ? 960 : nil,
                maxWidth: isDocumentationScreenshotCapture ? 1_024 : isFunctionalUITestRun ? 960 : nil,
                minHeight: isDocumentationScreenshotCapture
                    ? 680
                    : isFunctionalUITestRun ? functionalUITestContentHeight : nil,
                maxHeight: isDocumentationScreenshotCapture
                    ? 680
                    : isFunctionalUITestRun ? functionalUITestContentHeight : nil
            )
            .textFieldStyle(.roundedBorder)
            .environment(appDelegate.portableDeckOpenRequests)
            .environment(syncStatusModel)
            .environment(\.mediaRecovery, mediaRecovery)
            .task {
                // The loading view disappears as models are assigned. Keep
                // startup on the stable root so that it cannot cancel sync.
                await bootstrap()
                installUITestControlIfNeeded()
            }
            .onChange(of: decksModel?.selectedDeckID) { _, deckID in
                Task { await syncService?.prioritizeMedia(in: deckID.map { .deck($0) }) }
            }
            .preferredColorScheme(documentationScreenshotColorScheme)
            .alert(
                "Approve Local API Client?",
                isPresented: Binding(
                    get: { apiControlModel?.pendingPairing != nil },
                    set: { visible in
                        if !visible { apiControlModel?.resolvePairing(approved: false) }
                    }
                ),
                presenting: apiControlModel.flatMap(\.pendingPairing)
            ) { (_: APIPairingPrompt) in
                Button("Deny", role: .cancel) {
                    apiControlModel?.resolvePairing(approved: false)
                }
                Button("Approve") {
                    apiControlModel?.resolvePairing(approved: true)
                }
            } message: { (prompt: APIPairingPrompt) in
                let origin = prompt.request.origin.map { "\nOrigin: \($0)" } ?? ""
                let scopes = prompt.request.requestedScopes.map(\.rawValue).sorted()
                    .joined(separator: ", ")
                let responseAccess = prompt.request.requestedScopes.contains(.studyResponsesDelete)
                    ? "\nThis client can read and permanently delete your saved spoken responses."
                    : prompt.request.requestedScopes.contains(.studyResponsesRead)
                        ? "\nThis client can read and download your saved spoken responses."
                        : ""
                Text("\(prompt.request.displayName) requests access.\(origin)\nScopes: \(scopes)\(responseAccess)")
            }
        }
        .defaultSize(
            width: isDocumentationScreenshotCapture ? 1_024 : 960,
            height: isDocumentationScreenshotCapture ? 680 : 640
        )
        .windowResizability(
            isDocumentationScreenshotCapture || isFunctionalUITestRun
                ? .contentSize
                : .automatic
        )
        .onChange(of: appDelegate.portableDeckOpenRequests.next, initial: true) { _, source in
            guard source != nil, !NSApplication.shared.windows.contains(where: {
                $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized)
            }) else { return }
            openWindow(id: "library")
        }
        .commands {
            TextEditingCommands()
            NativeEditingCommands()
            LibraryCommands()
            StudyCommands(schedulingModel: schedulingModel)
        }

        Settings {
            TabView {
                StudySettingsView()
                    .tabItem { Label("Study", systemImage: "rectangle.stack") }

                if let apiControlModel {
                    APISettingsView(model: apiControlModel)
                        .tabItem { Label("Local API", systemImage: "network") }
                }

                if let library {
                    MacCloudSyncSettings(
                        isEnabled: $cloudSyncEnabled,
                        syncModel: syncStatusModel,
                        library: library,
                        isAvailable: CKSyncEngineTransport.isAvailable,
                        onChange: { enabled in await updateCloudSync(enabled: enabled, library: library) },
                        synchronize: { await syncService?.synchronize(); await vocabularyLibraryModel?.sync.refresh(); await syncStatusModel.refresh() }
                    )
                    .tabItem { Label("iCloud", systemImage: "icloud") }
                }
            }
            .textFieldStyle(.roundedBorder)
        }
    }

    private var mediaRecovery: MediaRecoveryActions {
        let model = syncStatusModel
        return MediaRecoveryActions(
            availability: { await model.mediaAvailability(hashes: $0) },
            request: { await model.requestMedia(hashes: $0) }
        )
    }

    @MainActor
    private func bootstrap() async {
        guard !isBootstrapping, itemsModel == nil else { return }
        isBootstrapping = true
        defer { isBootstrapping = false }

        if let failure = AppLaunchPresentation.forcedFailure(
            isTesting: AppDatabase.isTesting,
            environment: activeTestingEnvironment,
            arguments: ProcessInfo.processInfo.arguments
        ) {
            bootstrapError = failure
            return
        }
        do {
            let payload: InitialLibraryPayload
#if DEBUG
            if let testConfiguration {
                AppStartupTrace.mark("bootstrap_begin")
                let databaseURL = URL(
                    fileURLWithPath: testConfiguration.databaseDirectory,
                    isDirectory: true
                ).appendingPathComponent("test.sqlite")
                payload = try await prepareLibrary(
                    at: databaseURL,
                    scenario: testConfiguration.scenario,
                    environment: testConfiguration.environment
                )
            } else if let initialLibraryTask {
                payload = try await initialLibraryTask.value
            } else {
                AppStartupTrace.mark("bootstrap_begin")
                payload = try await prepareLibrary(at: AppDatabase.defaultURL)
            }
#else
            if let initialLibraryTask {
                payload = try await initialLibraryTask.value
            } else {
                AppStartupTrace.mark("bootstrap_begin")
                payload = try await prepareLibrary(at: AppDatabase.defaultURL)
            }
#endif
            let reads = NativeLibraryReadCoordinator(library: payload.library)
            let newItemsModel = ItemsModel(
                library: payload.library,
                mediaStore: payload.mediaStore,
                reads: reads
            )
            let newDecksModel = DecksModel(
                library: payload.library,
                onDueCountChange: AppDelegate.updateDockBadge,
                reads: reads
            )
            if let snapshot = payload.snapshot {
                newDecksModel.applyColdHomeSnapshot(snapshot)
                newItemsModel.setCachedScope(.allDecks)
                newItemsModel.addItemDeckID = newDecksModel.defaultDeckIDForNewItem
                newItemsModel.applyColdHomeSnapshot(snapshot, scope: .allDecks)
                if snapshot.lacksMaturity {
                    // Fills in maturity in place, without a loading state.
                    Task {
                        await newDecksModel.refreshCounts()
                        await newItemsModel.refreshCounts()
                    }
                }
            }
            itemsModel = newItemsModel
            decksModel = newDecksModel
            library = payload.library
            schedulingModel = SchedulingModel(library: payload.library)
            vocabularyLibraryModel = VocabularyLibraryModel(rootURL: payload.vocabularyRootURL,
                cloudTransport: !AppDatabase.isTesting && CKSyncEngineTransport.isAvailable ? CKVocabularyPackCloudTransport() : nil)
            let apiModel = APIControlModel(
                library: payload.library,
                vocabularyRootURL: payload.vocabularyRootURL
            )
            apiControlModel = apiModel
            await apiModel.restore()
            if cloudSyncEnabled, !AppDatabase.isTesting {
                await updateCloudSync(enabled: true, library: payload.library)
            }
            AppStartupTrace.mark("models_ready")
        } catch {
            bootstrapError = UserFacingError.message(from: error)
        }
    }

    @MainActor
    private func updateCloudSync(enabled: Bool, library: SQLiteLibraryRepository) async {
        guard enabled else {
            appDelegate.synchronizeCloudChanges = nil
            appDelegate.cloudSyncActivationChanged = nil
            vocabularyLibraryModel?.sync.setEnabled(false)
            syncStatusModel.stop()
            await syncService?.stop()
            syncService = nil
            return
        }
        guard CKSyncEngineTransport.isAvailable else {
            cloudSyncEnabled = false
            syncService = nil
            syncStatusModel.stop(status: .accountUnavailable)
            return
        }
        do {
            let root = AppDatabase.defaultURL.deletingLastPathComponent()
            let metadata = SyncMetadataStore(directory: root.appendingPathComponent("Cloud Sync", isDirectory: true))
            let transport = try await CKSyncEngineTransport.make(metadataStore: metadata)
            let service = OfflineFirstSyncService(
                repository: library,
                adapter: SQLiteLibrarySyncAdapter(repository: library),
                transport: transport,
                metadataStore: metadata,
                learningTime: try await LearningTimeSyncService.make(repository: library,
                    directory: root.appendingPathComponent("Learning Time Sync", isDirectory: true)),
                statistics: try await StatisticsSyncService.make(repository: library,
                    directory: root.appendingPathComponent("Statistics Sync", isDirectory: true)),
                knownWords: try await VocabularyJudgmentSyncService.make(repository: library,
                    directory: root.appendingPathComponent("Known Words Sync", isDirectory: true)),
                // The Dock badge needs incoming reviews while another app has focus.
                inactiveRecoveryPollInterval: .seconds(10),
                backupURL: { root.appendingPathComponent("pre-cloud-merge.sqlite") }
            )
            syncService = service
            appDelegate.cloudSyncActivationChanged = { [weak service] in
                Task { await service?.setForeground(NSApp.isActive) }
            }
            await service.setForeground(NSApp.isActive)
            await service.prioritizeMedia(in: decksModel?.selectedDeckID.map { .deck($0) })
            appDelegate.synchronizeCloudChanges = { [weak service] scope in _ = await service?.receiveRemoteChanges(scope) }
            NSApplication.shared.registerForRemoteNotifications()
            await syncStatusModel.observe(service) {
                let now = Date.now
                await decksModel?.refreshCounts(asOf: now)
                await itemsModel?.refreshAfterSync(asOf: now)
                Logger(subsystem: "com.neoanki2.sync", category: "Latency").info("Mac library projections refreshed")
            }
            await service.start()
            await syncStatusModel.refresh()
            vocabularyLibraryModel?.sync.setEnabled(true)
        } catch {
            syncStatusModel.stop(status: .accountUnavailable)
        }
    }

    private func prepareLibrary(
        at databaseURL: URL,
        scenario: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> InitialLibraryPayload {
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let library = try SQLiteLibraryRepository(databaseURL: databaseURL)
        AppStartupTrace.mark("store_opened")
        try await library.bootstrap()
        AppStartupTrace.mark("store_bootstrapped")
        if scenario == nil {
            try await UITestScenarioSeeder.seedIfRequested(store: library)
        } else {
            try await UITestScenarioSeeder.seed(
                scenario: scenario,
                environment: environment,
                store: library
            )
        }
        AppStartupTrace.mark("scenario_ready")
        let snapshot = try? await library.initialHomeSnapshot(
            scope: .allDecks,
            asOf: .now
        )
        AppStartupTrace.mark("snapshot_ready")
        return InitialLibraryPayload(
            library: library,
            mediaStore: await library.mediaStore(),
            snapshot: snapshot,
            vocabularyRootURL: databaseURL.deletingLastPathComponent()
                .appendingPathComponent("Vocabulary Packs", isDirectory: true)
        )
    }

    private var activeTestingEnvironment: [String: String] {
#if DEBUG
        testConfiguration?.environment ?? ProcessInfo.processInfo.environment
#else
        ProcessInfo.processInfo.environment
#endif
    }

#if DEBUG
    private var initialTestingRoute: UITestRoute {
        ProcessInfo.processInfo.environment["NEOANKI_TEST_INITIAL_ROUTE"]
            .flatMap(UITestRoute.init(rawValue:)) ?? .library
    }
#endif

    @MainActor
    private func installUITestControlIfNeeded() {
#if DEBUG
        testControlMonitor.start { command in
            await applyUITestCommand(command)
        }
#endif
    }

#if DEBUG
    @MainActor
    private func applyUITestCommand(_ command: UITestCommand) async -> UITestAcknowledgement {
        guard AppDatabase.isTesting else {
            return UITestAcknowledgement(
                sessionID: command.sessionID,
                sequence: command.sequence,
                state: .failed,
                scenario: command.scenario,
                route: command.initialRoute,
                message: "UI test control is disabled"
            )
        }

        if command.action == .exportPortable {
            guard let library,
                  let deckID = decksModel?.selectedDeckID,
                  let path = command.path,
                  !path.isEmpty else {
                return UITestAcknowledgement(
                    sessionID: command.sessionID,
                    sequence: command.sequence,
                    state: .failed,
                    scenario: command.scenario,
                    route: command.initialRoute,
                    message: "Portable export requires an open library, selected deck, and destination"
                )
            }
            let transfer = PortableDeckTransferModel(library: library)
            let succeeded = await transfer.exportDeck(
                id: deckID,
                to: URL(fileURLWithPath: path)
            )
            return UITestAcknowledgement(
                sessionID: command.sessionID,
                sequence: command.sequence,
                state: succeeded ? .ready : .failed,
                scenario: command.scenario,
                route: command.initialRoute,
                message: succeeded ? nil : transfer.notice?.message
            )
        }

        itemsModel = nil
        decksModel = nil
        schedulingModel = nil
        vocabularyLibraryModel = nil
        bootstrapError = nil
        var environment = command.environment
        switch command.action {
        case .reset:
            break
        case .openImport:
            environment["NEOANKI_TEST_IMPORT_PATH"] = command.path
        case .openPortableImport:
            environment["NEOANKI_TEST_PORTABLE_IMPORT_PATH"] = command.path
        case .exportPortable:
            break
        case .setPortableBusy:
            environment["NEOANKI_TEST_PORTABLE_BUSY"] = command.enabled == true ? "1" : "0"
        }

        testConfiguration = UITestRuntimeConfiguration(
            sequence: command.sequence,
            databaseDirectory: command.databaseDirectory,
            scenario: command.scenario,
            initialRoute: command.initialRoute,
            environment: environment
        )
        testGeneration = command.sequence
        AppPreferences.resetForTesting()
        await bootstrap()

        return UITestAcknowledgement(
            sessionID: command.sessionID,
            sequence: command.sequence,
            state: bootstrapError == nil ? .ready : .failed,
            scenario: command.scenario,
            route: command.initialRoute,
            message: bootstrapError
        )
    }
#endif
}

extension DeckBuilderRegistry {
    static var production: DeckBuilderRegistry {
        DeckBuilderRegistry([
            PoemDeckBuilderFeature.makeFeature(),
            ProseDeckBuilderFeature.makeFeature(),
        ])
    }
}
