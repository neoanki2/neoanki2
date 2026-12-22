import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiTestSupport
import NeoAnkiVocabularyKit
import Testing
@testable import NeoAnkiMobile

/// `Platforms/iOS/NeoAnkiIOSApp.swift` is in no SwiftPM target. It only
/// supplies `MobileAppAdapters.iOS` and hands them to `MobileAppComposition`,
/// so these tests cover the composition itself with stand-in adapters, and
/// pin the shell's production adapter set and the absence of test hooks by
/// reading its source.
@MainActor
struct MobileAppCompositionTests {
    private actor StandInSync: SyncService {
        func start() async {}
        func synchronize() async {}
        func stop() async {}
        func status() async -> SyncStatus { .offline }
        func issues() async -> [SyncIssue] { [] }
        func retryIssue(id: UUID) async {}
        func dismissIssue(id: UUID) async {}
        func restoreConflictCopy(forIssueID id: UUID) async throws {}
    }
    private actor StandInNotifier: NotificationSchedulingService {
        func authorizationStatus() async -> NotificationAuthorizationStatus { .denied }
        func requestAuthorization() async throws -> Bool { false }
        func replaceDailyReminder(_ request: DailyReminderRequest?) async throws {}
    }
    private actor StandInWidget: WidgetSnapshotPublishing {
        func publish(_ snapshot: DueWidgetSnapshot) async throws {}
    }
    private actor StandInBadge: AppIconBadgePublishing {
        func publish(_ badge: AppIconBadge) async throws {}
    }
    private actor StandInPacks: VocabularyPackCloudTransport {
        func accountIdentifier() -> String { "stand-in" }
        func catalog() async throws -> VocabularyPackCloudCatalog { .init(packs: []) }
        func publish(_ pack: CloudVocabularyPack, clearingDeletion: Bool) {}
        func missingChunks(_ ids: [String]) -> [String] { [] }
        func deletePack(_ pack: CloudVocabularyPack) {}
        func uploadChunk(id: String, data: Data) {}
        func downloadChunk(id: String, maximumBytes: Int) async throws -> Data { Data() }
    }

    private static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func libraryDirectory() -> URL {
        TestTemporaryDirectory.url.appendingPathComponent("mobile-composition-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(LibraryStorageLayout.standardFolderName, isDirectory: true)
    }

    @Test func compositionOpensTheIOSLayoutAndWiresEverySuppliedAdapter() throws {
        let directory = libraryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let sync = StandInSync(), notifier = StandInNotifier(), widget = StandInWidget()
        let badge = StandInBadge(), packs = StandInPacks(), settings = VolatileMobileSettingsStore()
        var syncLayout: LibraryStorageLayout?
        var openedURL: URL?
        let composition = try MobileAppComposition(libraryDirectory: directory, adapters: MobileAppAdapters(
            openLibrary: { layout in
                openedURL = layout.databaseURL
                return try SQLiteLibraryRepository(databaseURL: layout.databaseURL)
            },
            makeSyncService: { _, layout in syncLayout = layout; return sync },
            makePackCloudTransport: { packs },
            makeNotifier: { notifier },
            makeWidgetPublisher: { widget },
            makeBadgePublisher: { badge },
            makeSettingsStore: { settings }
        ))

        let expected = LibraryStorageLayout.iOS(libraryDirectory: directory)
        #expect(composition.storage == expected)
        #expect(syncLayout == expected)
        #expect(openedURL == expected.databaseURL)
        #expect(FileManager.default.fileExists(atPath: expected.databaseURL.path))
        #expect(composition.vocabularyRootURL == expected.vocabularyPacksDirectory)
        #expect(composition.model.libraryRestorePlan == expected.restorePlan)
        #expect(composition.services.sync as? StandInSync === sync)
        #expect(composition.services.packCloudTransport as? StandInPacks === packs)
        #expect(composition.services.notifier as? StandInNotifier === notifier)
        #expect(composition.services.widgetPublisher as? StandInWidget === widget)
        #expect(composition.services.badgePublisher as? StandInBadge === badge)
        #expect(composition.services.settingsStore as? VolatileMobileSettingsStore === settings)
    }

    @Test func settingsDefaultToTheDeviceLocalStore() throws {
        let directory = libraryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let composition = try MobileAppComposition(libraryDirectory: directory, adapters: MobileAppAdapters(
            openLibrary: { try SQLiteLibraryRepository(databaseURL: $0.databaseURL) },
            makeSyncService: { _, _ in DisabledSyncService() },
            makePackCloudTransport: { nil },
            makeNotifier: { StandInNotifier() },
            makeWidgetPublisher: { StandInWidget() },
            makeBadgePublisher: { StandInBadge() }
        ))
        #expect(composition.services.settingsStore is UserDefaultsMobileSettingsStore)
    }

    @Test func aLibraryThatCannotOpenFailsTheComposition() {
        let directory = libraryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        struct Unavailable: Error {}
        var builtSync = false
        #expect(throws: Unavailable.self) {
            _ = try MobileAppComposition(libraryDirectory: directory, adapters: MobileAppAdapters<SQLiteLibraryRepository>(
                openLibrary: { _ in throw Unavailable() },
                makeSyncService: { _, _ in builtSync = true; return DisabledSyncService() },
                makePackCloudTransport: { nil },
                makeNotifier: { StandInNotifier() },
                makeWidgetPublisher: { StandInWidget() },
                makeBadgePublisher: { StandInBadge() }
            ))
        }
        #expect(!builtSync)
    }

    /// The production adapter set lives in the Xcode shell, which SwiftPM
    /// cannot build. Pin each choice and the absence of launch-time test hooks.
    @Test func productionShellUsesCloudKitSyncAndSystemPublishersWithNoTestHooks() throws {
        let shell = try String(contentsOf: Self.repositoryRoot.appendingPathComponent("Platforms/iOS/NeoAnkiIOSApp.swift"), encoding: .utf8)
        let services = try String(contentsOf: Self.repositoryRoot.appendingPathComponent("Platforms/iOS/IOSPlatformServices.swift"), encoding: .utf8)
        let start = try #require(shell.range(of: "extension MobileAppAdapters where Library == SQLiteLibraryRepository {"))
        let end = try #require(shell.range(of: "@main", range: start.upperBound..<shell.endIndex))
        let adapters = String(shell[start.upperBound..<end.lowerBound])
        for choice in [
            "openLibrary: { try SQLiteLibraryRepository(databaseURL: $0.databaseURL) }",
            "makeSyncService: { LazySyncCoordinator(repository: $0, layout: $1) }",
            "makePackCloudTransport: { CKVocabularyPackCloudTransport() }",
            "makeNotifier: { IOSNotificationScheduler() }",
            "makeWidgetPublisher: { AppGroupWidgetPublisher() }",
            "makeBadgePublisher: { IOSAppIconBadgePublisher() }",
            "makeSettingsStore: { UserDefaultsMobileSettingsStore() }",
        ] {
            #expect(adapters.contains(choice), "Production adapters changed: \(choice)")
        }
        #expect(shell.contains("MobileAppComposition(\n            libraryDirectory: LibraryStorageLayout.standardLibraryDirectory(), adapters: .iOS,\n            studyAnalytics: .shared)"))
        // Each conformance in the shell's services file is a production adapter.
        for adapter in ["NotificationSchedulingService", "AppIconBadgePublishing", "WidgetSnapshotPublishing", "SyncService"] {
            let conformances = services.components(separatedBy: ": \(adapter) {").count - 1
            #expect(conformances == (adapter == "SyncService" ? 0 : 1), "\(adapter) has \(conformances) implementations")
        }
        for source in [shell, services] {
            for hook in ["ProcessInfo.processInfo.arguments", "ProcessInfo.processInfo.environment", "NeoAnkiUITesting",
                         "NEOANKI_TEST", "targetEnvironment(simulator)", "Fixture"] {
                #expect(!source.contains(hook), "Test hook in the iOS shell: \(hook)")
            }
        }
    }

    /// NeoAnkiMobile ships in the App Store build; it carries no launch-argument
    /// or environment-driven fixtures.
    @Test func mobileLibraryHasNoLaunchTimeTestHooks() throws {
        let folder = Self.repositoryRoot.appendingPathComponent("Sources/NeoAnkiIOS", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for hook in ["NeoAnkiUITesting", "NEOANKI_TEST", "ProcessInfo.processInfo.arguments", "UITest"] {
                #expect(!source.contains(hook), "\(file.lastPathComponent) contains \(hook)")
            }
        }
    }
}
