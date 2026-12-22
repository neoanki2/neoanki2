import NeoAnkiApplication
import NeoAnkiFeatures
import NeoAnkiCloudSync
import NeoAnkiMobile
import SwiftUI
import UIKit
import OSLog

/// The production adapters: the SQLite library, CloudKit sync and dictionary
/// catalog, and the system notification, badge, and widget publishers.
extension MobileAppAdapters where Library == SQLiteLibraryRepository {
    static var iOS: Self {
        MobileAppAdapters(
            openLibrary: { try SQLiteLibraryRepository(databaseURL: $0.databaseURL) },
            makeSyncService: { LazySyncCoordinator(repository: $0, layout: $1) },
            makePackCloudTransport: { CKVocabularyPackCloudTransport() },
            makeNotifier: { IOSNotificationScheduler() },
            makeWidgetPublisher: { AppGroupWidgetPublisher() },
            makeBadgePublisher: { IOSAppIconBadgePublisher() },
            makeSettingsStore: { UserDefaultsMobileSettingsStore() }
        )
    }
}

@main
struct NeoAnkiIOSApp: App {
    @UIApplicationDelegateAdaptor(IOSCloudSyncAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: LibraryFeatureModel
    private let composition: MobileAppComposition

    init() {
        if Bundle.main.object(forInfoDictionaryKey: "NeoAnkiWorkersAIEnabledByDefault") as? String == "YES",
           ContextGenerationSettings.workersAIEndpoint != nil {
            UserDefaults.standard.register(defaults: [ContextGenerationSettings.workersAIEnabledKey: true])
        }
        let composition = try! MobileAppComposition(
            libraryDirectory: LibraryStorageLayout.standardLibraryDirectory(), adapters: .iOS,
            studyAnalytics: .shared)
        self.composition = composition
        _model = State(initialValue: composition.model)
        IOSBackgroundRefresh.shared.model = composition.model
    }

    var body: some Scene {
        WindowGroup {
            NeoAnkiMobileScene(composition: composition)
        }
        .onChange(of: scenePhase, initial: true) { previous, phase in
            Task { await model.setSyncForeground(phase == .active) }
            if phase == .active {
                model.studyAnalytics?.flush()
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
        guard !requestedRemoteNotifications else { return }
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
