import NeoAnkiCore
import NeoAnkiApplication
import NeoAnkiFeatures
import NeoAnkiSharedUI
import NeoAnkiCloudSync
import NeoAnkiTextEditing
import OSLog
import SwiftUI

@main
struct NeoAnki2App: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var itemsModel: ItemBrowserFeatureModel?
    @State private var decksModel: DeckListFeatureModel?
    @State private var schedulingModel: SchedulingModel?
    @State private var library: SQLiteLibraryRepository?
    @State private var vocabularyLibraryModel: VocabularyPackLibraryModel?
    @State private var apiControlModel: APIControlModel?
    @State private var bootstrapError: String?
    @State private var syncService: OfflineFirstSyncService?
    @State private var syncStatusModel = SyncStatusFeatureModel()
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppPreferences.cloudSyncEnabled) private var cloudSyncEnabled = false
    @State private var bootstrapper: MacAppBootstrap<SQLiteLibraryRepository>
    private let studyAnalytics: StudyAnalytics?

    init() {
        AppStartupTrace.mark("app_init")
        if AppDatabase.isTesting {
            AppPreferences.resetForTesting()
        }
        let isTesting = AppDatabase.isTesting
        studyAnalytics = isTesting ? nil : .shared
        _bootstrapper = State(initialValue: MacAppBootstrap(
            databaseURL: AppDatabase.defaultURL,
            openLibrary: { try SQLiteLibraryRepository(databaseURL: $0) },
            vocabularyCloudTransport: {
                !isTesting && CKSyncEngineTransport.isAvailable ? CKVocabularyPackCloudTransport() : nil
            },
            onDueCountChange: AppDelegate.updateDockBadge,
            opensImmediately: true
        ))
    }

    var body: some Scene {
        WindowGroup(id: "library") {
            ZStack {
                if let itemsModel, let decksModel, let schedulingModel, let vocabularyLibraryModel,
                   let library {
                    ContentView(
                        itemsModel: itemsModel,
                        decksModel: decksModel,
                        schedulingModel: schedulingModel,
                        vocabularyLibraryModel: vocabularyLibraryModel,
                        library: library,
                        deckBuilderRegistry: .bundled,
                        studyAnalytics: studyAnalytics
                    )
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
            .textFieldStyle(.roundedBorder)
            .environment(appDelegate.portableDeckOpenRequests)
            .environment(syncStatusModel)
            .environment(\.mediaRecovery, mediaRecovery)
            .task {
                // The loading view disappears as models are assigned. Keep
                // startup on the stable root so that it cannot cancel sync.
                await bootstrap()
            }
            .onChange(of: decksModel?.selectedDeckID) { _, deckID in
                Task { await syncService?.prioritizeMedia(in: deckID.map { .deck($0) }) }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active { studyAnalytics?.flush() }
            }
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
        .defaultSize(width: 960, height: 640)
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

                Form {
                    StudyAnalyticsSettingsSection(analytics: studyAnalytics)
                    WorkersAISettingsSection()
                }
                    .formStyle(.grouped)
                    .frame(width: 440)
                    .tabItem { Label("Integrations", systemImage: "puzzlepiece.extension") }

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
        guard itemsModel == nil else { return }
        let outcome = await bootstrapper.start { models in
            bootstrapError = nil
            itemsModel = models.items
            decksModel = models.decks
            library = models.library
            schedulingModel = models.scheduling
            vocabularyLibraryModel = models.vocabulary
            apiControlModel = models.api
        }
        switch outcome {
        case .ready(let models)?:
            if cloudSyncEnabled, !AppDatabase.isTesting {
                await updateCloudSync(enabled: true, library: models.library)
            }
            AppStartupTrace.mark("models_ready")
        case .failed(let message)?:
            bootstrapError = message
        case nil:
            break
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
            let service = try await OfflineFirstSyncService.make(
                repository: library,
                layout: .mac(databaseURL: AppDatabase.defaultURL),
                // The Dock badge needs incoming reviews while another app has focus.
                inactiveRecoveryPollInterval: .seconds(10)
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
}
