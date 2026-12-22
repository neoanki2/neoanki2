import Foundation
import NeoAnkiApplication
import NeoAnkiFeatures
import NeoAnkiVocabularyKit

/// The adapters only the Xcode app target can build: persistence, CloudKit,
/// UserNotifications, and WidgetKit. NeoAnkiMobile never links CloudKit
/// sync, so the shell injects these factories and `MobileAppComposition`
/// decides how they combine. `Library` is the persistence adapter the shell
/// opens; presentation only ever sees it as a `LibraryRepository`.
public struct MobileAppAdapters<Library: LibraryRepository> {
    public var openLibrary: (LibraryStorageLayout) throws -> Library
    public var makeSyncService: (Library, LibraryStorageLayout) -> any SyncService
    public var makePackCloudTransport: () -> (any VocabularyPackCloudTransport)?
    public var makeNotifier: () -> any NotificationSchedulingService
    public var makeWidgetPublisher: () -> any WidgetSnapshotPublishing
    public var makeBadgePublisher: () -> any AppIconBadgePublishing
    public var makeSettingsStore: () -> any MobileSettingsStoring

    public init(
        openLibrary: @escaping (LibraryStorageLayout) throws -> Library,
        makeSyncService: @escaping (Library, LibraryStorageLayout) -> any SyncService,
        makePackCloudTransport: @escaping () -> (any VocabularyPackCloudTransport)?,
        makeNotifier: @escaping () -> any NotificationSchedulingService,
        makeWidgetPublisher: @escaping () -> any WidgetSnapshotPublishing,
        makeBadgePublisher: @escaping () -> any AppIconBadgePublishing,
        makeSettingsStore: @escaping () -> any MobileSettingsStoring = { UserDefaultsMobileSettingsStore() }
    ) {
        self.openLibrary = openLibrary
        self.makeSyncService = makeSyncService
        self.makePackCloudTransport = makePackCloudTransport
        self.makeNotifier = makeNotifier
        self.makeWidgetPublisher = makeWidgetPublisher
        self.makeBadgePublisher = makeBadgePublisher
        self.makeSettingsStore = makeSettingsStore
    }
}

/// The services one composition chose, kept so tests can see the wiring the
/// library model received (the model keeps them private).
public struct MobileAppServices: Sendable {
    public let sync: any SyncService
    public let packCloudTransport: (any VocabularyPackCloudTransport)?
    public let notifier: any NotificationSchedulingService
    public let widgetPublisher: any WidgetSnapshotPublishing
    public let badgePublisher: any AppIconBadgePublishing
    public let settingsStore: any MobileSettingsStoring
}

/// The iOS app's object graph, built once at launch. The Xcode shell is in no
/// SwiftPM target, so everything it would otherwise decide (storage layout,
/// opening the library, which service each model dependency gets, the
/// restore plan) happens here, where `MobileAppCompositionTests` covers it.
@MainActor
public final class MobileAppComposition {
    public let storage: LibraryStorageLayout
    public let services: MobileAppServices
    public let model: LibraryFeatureModel

    public init<Library>(
        libraryDirectory: URL, adapters: MobileAppAdapters<Library>, studyAnalytics: StudyAnalytics? = nil
    ) throws {
        try FileManager.default.createDirectory(at: libraryDirectory, withIntermediateDirectories: true)
        let storage = LibraryStorageLayout.iOS(libraryDirectory: libraryDirectory)
        let library = try adapters.openLibrary(storage)
        let services = MobileAppServices(
            sync: adapters.makeSyncService(library, storage),
            packCloudTransport: adapters.makePackCloudTransport(),
            notifier: adapters.makeNotifier(),
            widgetPublisher: adapters.makeWidgetPublisher(),
            badgePublisher: adapters.makeBadgePublisher(),
            settingsStore: adapters.makeSettingsStore()
        )
        let model = LibraryFeatureModel(
            library: library,
            syncService: services.sync,
            notifier: services.notifier,
            widgetPublisher: services.widgetPublisher,
            badgePublisher: services.badgePublisher,
            settingsStore: services.settingsStore,
            studyAnalytics: studyAnalytics
        )
        model.libraryRestorePlan = storage.restorePlan
        self.storage = storage
        self.services = services
        self.model = model
    }

    /// The vocabulary packs folder the scene reads dictionaries from.
    public var vocabularyRootURL: URL { storage.vocabularyPacksDirectory }
}
