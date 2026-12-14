import NeoAnkiApplication
import NeoAnkiFeatures
import NeoAnkiCloudSync
import NeoAnkiVocabularyKit
import NeoAnkiMobile
import SwiftUI
import UIKit
import OSLog

@main
struct NeoAnkiIOSApp: App {
    @UIApplicationDelegateAdaptor(IOSCloudSyncAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: LibraryFeatureModel
    private let fixtures: MobileUITestFixtures
    private let storage: LibraryStorageLayout
    private var packCloudTransport: (any VocabularyPackCloudTransport)? {
        if ProcessInfo.processInfo.arguments.contains("-NeoAnkiUITestingReset") {
            return MobileVocabularyCloudUITestTransport.makeIfRequested()
        }
        return CKVocabularyPackCloudTransport()
    }

    private var usesAccessibilityUITestEnvironment: Bool {
        ProcessInfo.processInfo.arguments.contains("-NeoAnkiUITestingAccessibility")
    }

    private var usesCardSetupAccessibilityTestHost: Bool {
        let process = ProcessInfo.processInfo
        return process.arguments.contains("-NeoAnkiUITestingReset")
            && process.arguments.contains("-NeoAnkiUITestingAccessibility")
            && process.arguments.contains("-NeoAnkiUITestingCardSetupAccessibilityEditor")
            && process.environment["NEOANKI_TEST_SCENARIO"] == "item-type-studio"
    }

    init() {
        let libraryDirectory = LibraryStorageLayout.standardLibraryDirectory()
        try! FileManager.default.createDirectory(at: libraryDirectory, withIntermediateDirectories: true)
        let storage = LibraryStorageLayout.iOS(libraryDirectory: libraryDirectory)
        self.storage = storage
        let usesAccessibilityUITestEnvironment = ProcessInfo.processInfo.arguments.contains(
            "-NeoAnkiUITestingAccessibility"
        )
        if ProcessInfo.processInfo.arguments.contains("-NeoAnkiUITestingReset") {
            // Keep ordinary UI journeys deterministic, but leave UIKit motion
            // enabled for the accessibility matrix so the injected SwiftUI
            // reduced-motion environment remains the behavior under test.
            UIView.setAnimationsEnabled(usesAccessibilityUITestEnvironment)
            let fileManager = FileManager.default
            for url in [
                storage.databaseURL,
                URL(fileURLWithPath: storage.databaseURL.path + "-wal"),
                URL(fileURLWithPath: storage.databaseURL.path + "-shm"),
                storage.vocabularyPacksDirectory,
                storage.restorePlan.safetyDirectory,
                fileManager.temporaryDirectory.appendingPathComponent("ui-test-backups", isDirectory: true),
            ] + storage.restorePlan.syncStateDirectories {
                try? fileManager.removeItem(at: url)
            }
            for key in [MobilePreferences.concealsAnswers, StudyPreferences.usesPassFailGrades] {
                UserDefaults.standard.removeObject(forKey: key)
            }
            UserDefaultsMobileSettingsStore.reset()
        }
        let repository = try! SQLiteLibraryRepository(databaseURL: storage.databaseURL)
        let usesSyncFixture = ProcessInfo.processInfo.arguments.contains("-NeoAnkiUITestingReset")
            && ProcessInfo.processInfo.environment["NEOANKI_TEST_SCENARIO"] == "mobile-sync-recovery"
        let usesPackFixture = ProcessInfo.processInfo.arguments.contains("-NeoAnkiUITestingReset")
            && ProcessInfo.processInfo.environment["NEOANKI_TEST_SCENARIO"] == "mobile-vocabulary-cloud"
        if usesSyncFixture || usesPackFixture {
            UserDefaults.standard.set(true, forKey: UserDefaultsMobileSettingsStore.Key.syncEnabled)
        }
        let syncService: any SyncService
        if usesPackFixture { syncService = DisabledSyncService() }
        else if usesSyncFixture { syncService = MobileSyncRecoveryUITestService(repository: repository) }
        else { syncService = LazySyncCoordinator(repository: repository, layout: storage) }
        let badgePublisher: any AppIconBadgePublishing
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-NeoAnkiUITestingReset"),
           ProcessInfo.processInfo.environment["NEOANKI_TEST_HOLD_EDIT_BADGE"] == "1",
           let rawNonce = ProcessInfo.processInfo.environment["NEOANKI_EDITOR_GATE_NONCE"],
           let nonce = UUID(uuidString: rawNonce) {
            badgePublisher = IOSItemEditBadgeUITestGate(library: repository, nonce: nonce)
        } else {
            badgePublisher = IOSAppIconBadgePublisher()
        }
        #else
        badgePublisher = IOSAppIconBadgePublisher()
        #endif
        let model = LibraryFeatureModel(
            library: repository,
            syncService: syncService,
            notifier: IOSNotificationScheduler(),
            widgetPublisher: AppGroupWidgetPublisher(),
            badgePublisher: badgePublisher,
            settingsStore: UserDefaultsMobileSettingsStore()
        )
        model.libraryRestorePlan = storage.restorePlan
        _model = State(initialValue: model)
        fixtures = MobileUITestFixtures(library: repository)
        IOSBackgroundRefresh.shared.model = model
    }

    var body: some Scene {
        WindowGroup {
            if ProcessInfo.processInfo.arguments.contains("-NeoAnkiUITestingReset") && ProcessInfo.processInfo.environment["NEOANKI_TEST_SCENARIO"] == "image-occlusion" {
                MobileImageOcclusionTestHost(model: model).environment(\.mobileUITestFixtures, fixtures)
            } else if usesAccessibilityUITestEnvironment && usesCardSetupAccessibilityTestHost {
                MobileCardSetupAccessibilityTestHost(model: model).environment(\.mobileUITestFixtures, fixtures)
                    .preferredColorScheme(.dark)
                    .dynamicTypeSize(.accessibility5)
                    .environment(\.neoAnkiAccessibilityReduceMotionOverride, true)
            } else if usesAccessibilityUITestEnvironment {
                NeoAnkiMobileScene(model: model, vocabularyRootURL: storage.vocabularyPacksDirectory, packCloudTransport: packCloudTransport, fixtures: fixtures)
                    .preferredColorScheme(.dark)
                    .dynamicTypeSize(.accessibility5)
                    .environment(\.neoAnkiAccessibilityReduceMotionOverride, true)
            } else if ProcessInfo.processInfo.arguments.contains("-NeoAnkiUITestingReset")
                        && ProcessInfo.processInfo.arguments.contains("-NeoAnkiUITestingLargeText") {
                NeoAnkiMobileScene(model: model, vocabularyRootURL: storage.vocabularyPacksDirectory, packCloudTransport: packCloudTransport, fixtures: fixtures)
                    .preferredColorScheme(.dark)
                    .dynamicTypeSize(.xxxLarge)
            } else {
                NeoAnkiMobileScene(model: model, vocabularyRootURL: storage.vocabularyPacksDirectory, packCloudTransport: packCloudTransport, fixtures: fixtures)
            }
        }
        .onChange(of: scenePhase, initial: true) { previous, phase in
            Task { await model.setSyncForeground(phase == .active) }
            if phase == .active {
                model.dueCounts.setForeground(true)
                Task {
                    guard model.loadState == .ready else { return }
                    await model.refresh()
                }
            } else {
                model.dueCounts.setForeground(false)
                if phase == .background {
                    IOSBackgroundRefresh.shared.schedule()
                    if model.syncEnabled {
                        // Requests the processing task too, when work remains.
                        IOSBackgroundRefresh.shared.finishSyncOnBackgrounding()
                    }
                } else if previous == .active, model.syncEnabled {
                    // `.inactive` precedes `.background`; start the final upload now.
                    IOSBackgroundRefresh.shared.finishSyncOnBackgrounding()
                }
            }
        }
        .onChange(of: model.syncEnabled) { _, enabled in
            if enabled {
                appDelegate.registerForCloudNotifications(UIApplication.shared)
            } else {
                IOSBackgroundRefresh.shared.cancelLibraryProcessing()
            }
        }
    }
}

@MainActor
final class IOSCloudSyncAppDelegate: NSObject, UIApplicationDelegate {
    private static let logger = Logger(subsystem: "com.neoanki2.ios", category: "CloudSyncPush")
    private var requestedRemoteNotifications = false

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        IOSBackgroundRefresh.shared.register()
        if UserDefaultsMobileSettingsStore.syncEnabled() {
            registerForCloudNotifications(application)
        }
        return true
    }

    func registerForCloudNotifications(_ application: UIApplication) {
        guard !requestedRemoteNotifications,
              !ProcessInfo.processInfo.arguments.contains("-NeoAnkiUITestingReset") else { return }
        requestedRemoteNotifications = true
        application.registerForRemoteNotifications()
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Self.logger.notice("Registered for remote change notifications")
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        requestedRemoteNotifications = false
        Self.logger.error("Remote notification registration failed: \((error as NSError).code, privacy: .public)")
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        let background = IOSBackgroundRefresh.shared
        guard let scope = CKSyncEngineTransport.notificationScope(userInfo),
              let model = background.model else { completionHandler(.noData); return }
        Self.logger.notice("Received CloudKit change notification")
        var deadline: Task<Void, Never>?
        let work = Task {
            defer { deadline?.cancel() }
            if model.loadState != .ready { await model.bootstrap(startSync: false) }
            guard !Task.isCancelled else { return }
            guard model.loadState == .ready else { completionHandler(.failed); return }
            guard model.syncEnabled else { completionHandler(.noData); return }
            background.schedule()
            let result = await model.receiveRemoteChanges(scope)
            guard !Task.isCancelled else { return }
            // Attachments and any unfinished catch-up continue in the processing task.
            let remaining = await model.needsBackgroundProcessing()
            if result == .failed || remaining { background.scheduleLibraryProcessing() }
            switch result {
            case .changed: completionHandler(.newData)
            case .noData: completionHandler(.noData)
            case .failed: completionHandler(.failed)
            }
        }
        deadline = Task {
            // Report completion before iOS's 30-second push deadline. The
            // scheduled processing task can resume the durable queue later.
            do { try await Task.sleep(for: .seconds(25)) }
            catch { return }
            work.cancel()
            background.scheduleLibraryProcessing()
            completionHandler(.failed)
        }
    }
}
