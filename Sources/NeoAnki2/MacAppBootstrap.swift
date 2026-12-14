import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiVocabularyKit

/// The library a Mac launch opens before the window has models: the store,
/// its media, and the counts Home shows first.
struct MacLaunchLibrary<Library: LocalAPILibrary>: Sendable {
    let library: Library
    let mediaStore: MediaStore?
    let snapshot: ColdLibraryHomeSnapshot?
    let vocabularyRootURL: URL
}

/// The library window's models after a successful start.
@MainActor
struct MacLaunchModels<Library: LocalAPILibrary> {
    let library: Library
    let items: ItemBrowserFeatureModel
    let decks: DeckListFeatureModel
    let scheduling: SchedulingModel
    let vocabulary: VocabularyPackLibraryModel
    let api: APIControlModel
}

/// The Mac startup sequence: open the database, read the cold Home snapshot,
/// build the window's models (opening on `AppLaunchPresentation.initialRoute`),
/// and restore the Local API. The composition root supplies the persistence
/// through `openLibrary`, so this sequence sees only application
/// capabilities (`LocalAPILibrary`). The app shell owns
/// one bootstrap; it starts opening the database from `App.init` so the work
/// overlaps scene creation, and the window's first `task` finishes the start.
///
/// A failed start reports a plain explanation and leaves no library. Starting
/// again (a new library window) reopens the database rather than repeating
/// the first attempt's failure.
@MainActor
final class MacAppBootstrap<Library: LocalAPILibrary> {
    typealias OpenLibrary = @Sendable (URL) throws -> Library

    enum Outcome {
        case ready(MacLaunchModels<Library>)
        case failed(message: String)
    }

    private let databaseURL: URL
    private let openLibrary: OpenLibrary
    private let defaults: UserDefaults
    private let vocabularyCloudTransport: @MainActor () -> (any VocabularyPackCloudTransport)?
    private let onDueCountChange: @MainActor (Int) -> Void
    private var prepared: Task<MacLaunchLibrary<Library>, Error>?
    private(set) var isStarting = false

    init(
        databaseURL: URL,
        openLibrary: @escaping OpenLibrary,
        defaults: UserDefaults = .standard,
        vocabularyCloudTransport: @escaping @MainActor () -> (any VocabularyPackCloudTransport)? = { nil },
        onDueCountChange: @escaping @MainActor (Int) -> Void = { _ in },
        opensImmediately: Bool = false
    ) {
        self.databaseURL = databaseURL
        self.openLibrary = openLibrary
        self.defaults = defaults
        self.vocabularyCloudTransport = vocabularyCloudTransport
        self.onDueCountChange = onDueCountChange
        if opensImmediately {
            prepared = Self.prepareInBackground(databaseURL: databaseURL, open: openLibrary)
        }
    }

    /// Finishes the start, or returns nil when another start is in progress.
    /// `present` receives the models as soon as they exist, so the window
    /// shows the library while the Local API restores its saved state.
    func start(present: @MainActor (MacLaunchModels<Library>) -> Void = { _ in }) async -> Outcome? {
        guard !isStarting else { return nil }
        isStarting = true
        defer { isStarting = false }

        // The early open is used once; a later start reopens the database.
        let task = prepared ?? Self.prepareInBackground(databaseURL: databaseURL, open: openLibrary)
        prepared = nil
        let payload: MacLaunchLibrary<Library>
        do {
            payload = try await task.value
        } catch {
            return .failed(message: UserFacingErrorMessages.message(from: error))
        }
        let models = makeModels(from: payload)
        present(models)
        await models.api.restore()
        return .ready(models)
    }

    /// Opens and bootstraps the database at `databaseURL` and reads the
    /// counts Home shows first.
    nonisolated static func prepareLibrary(
        at databaseURL: URL,
        open: OpenLibrary
    ) async throws -> MacLaunchLibrary<Library> {
        AppStartupTrace.mark("bootstrap_begin")
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let library = try open(databaseURL)
        AppStartupTrace.mark("store_opened")
        try await library.bootstrap()
        AppStartupTrace.mark("store_bootstrapped")
        // Counts first; maturity evidence is read after Home appears.
        let snapshot = try? await library.initialHomeSnapshot(scope: .allDecks, asOf: .now)
        AppStartupTrace.mark("snapshot_ready")
        return MacLaunchLibrary(
            library: library,
            mediaStore: await library.mediaStore(),
            snapshot: snapshot,
            vocabularyRootURL: LibraryStorageLayout.mac(databaseURL: databaseURL).vocabularyPacksDirectory
        )
    }

    private nonisolated static func prepareInBackground(
        databaseURL: URL,
        open: @escaping OpenLibrary
    ) -> Task<MacLaunchLibrary<Library>, Error> {
        Task.detached(priority: .userInitiated) {
            try await prepareLibrary(at: databaseURL, open: open)
        }
    }

    private func makeModels(from payload: MacLaunchLibrary<Library>) -> MacLaunchModels<Library> {
        let reads = NativeLibraryReadCoordinator(library: payload.library)
        let items = ItemBrowserFeatureModel(library: payload.library, mediaStore: payload.mediaStore, reads: reads)
        let decks = DeckListFeatureModel(library: payload.library, onDueCountChange: onDueCountChange, reads: reads)
        if let snapshot = payload.snapshot {
            decks.applyColdHomeSnapshot(snapshot)
            items.setCachedScope(.allDecks)
            items.addItemDeckID = decks.defaultDeckIDForNewItem
            items.applyColdHomeSnapshot(snapshot, scope: .allDecks)
            if snapshot.lacksMaturity {
                // Fills in maturity in place, without a loading state.
                Task {
                    await decks.refreshCounts()
                    await items.refreshCounts()
                }
            }
        }
        return MacLaunchModels(
            library: payload.library,
            items: items,
            decks: decks,
            scheduling: SchedulingModel(library: payload.library),
            vocabulary: VocabularyPackLibraryModel(
                rootURL: payload.vocabularyRootURL,
                cloudTransport: vocabularyCloudTransport()
            ),
            api: APIControlModel(
                library: payload.library,
                vocabularyRootURL: payload.vocabularyRootURL,
                defaults: defaults
            )
        )
    }
}
