import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiTestSupport
import Testing

@testable import NeoAnki2

// The Mac startup sequence (MacAppBootstrap) driven the way NeoAnki2App drives
// it: open the database, build the window's models from the cold Home
// snapshot, and restore the Local API. A private database and preferences
// domain stand in for a fresh App Store container; reopening the same
// database stands in for quitting and launching again. These tests cannot
// show that AppKit renders the window the models describe.

/// The bootstrap NeoAnki2App composes.
private typealias LaunchBootstrap = MacAppBootstrap<SQLiteLibraryRepository>

@MainActor
private final class LaunchContainer {
    let root: URL
    let databaseURL: URL
    let defaults: UserDefaults
    private let suiteName = "neoanki2-bootstrap-\(UUID().uuidString)"

    init() throws {
        root = TestTemporaryDirectory.url
            .appendingPathComponent("neoanki2-bootstrap-\(UUID().uuidString)", isDirectory: true)
        databaseURL = root
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("test.sqlite")
        defaults = try #require(UserDefaults(suiteName: suiteName))
    }

    deinit {
        UserDefaults().removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    func bootstrap(
        open: @escaping LaunchBootstrap.OpenLibrary = { try SQLiteLibraryRepository(databaseURL: $0) }
    ) -> LaunchBootstrap {
        LaunchBootstrap(databaseURL: databaseURL, openLibrary: open, defaults: defaults, opensImmediately: true)
    }
}

private func readyModels(_ outcome: LaunchBootstrap.Outcome?) throws -> MacLaunchModels<SQLiteLibraryRepository> {
    switch outcome {
    case .ready(let models)?:
        return models
    case .failed(let message)?:
        Issue.record("The library did not start: \(message)")
    case nil:
        Issue.record("The start was skipped")
    }
    throw CancellationError()
}

private func failureMessage(_ outcome: LaunchBootstrap.Outcome?) -> String? {
    if case .failed(let message)? = outcome { return message }
    return nil
}

/// A fresh install opens an empty library on Home with the Local API off.
@Test @MainActor func freshInstallOpensAnEmptyLibraryOnHomeWithTheLocalAPIOff() async throws {
    let container = try LaunchContainer()
    let models = try readyModels(await container.bootstrap().start())

    #expect(AppLaunchPresentation.initialRoute == .scopeHome)
    #expect(AppLaunchPresentation(libraryReady: true, bootstrapError: nil) == .library)
    #expect(FileManager.default.fileExists(atPath: container.databaseURL.path),
            "The library directory and database are created on first launch")
    #expect(models.items.scopeSummary.itemCount == 0, "Home's cold counts describe an empty library")
    #expect(models.decks.allDecksDueCount == 0)
    await models.items.load(scope: models.decks.studyScope)
    #expect(models.items.items.isEmpty)
    #expect(!models.items.itemTypes.isEmpty, "Built-in item types are ready for the first item")

    #expect(!models.api.isEnabled, "The Local API is off until the learner turns it on")
    #expect(!models.api.isRunning)
    #expect(models.api.clients.isEmpty)
    #expect(models.vocabulary.rootURL
        == LibraryStorageLayout.mac(databaseURL: container.databaseURL).vocabularyPacksDirectory)
}

/// Items, reviews, and the Local API choice made in one launch are there in
/// the next: the reopened library's cold Home counts include the new item,
/// its studied card is no longer due, and the API restarts on the saved port.
@Test @MainActor func reopeningKeepsItemsReviewsAndTheLocalAPIChoice() async throws {
    let container = try LaunchContainer()
    let port = try unusedLoopbackPort()
    container.defaults.set(port, forKey: AppPreferences.localAPIPort)

    let first = try readyModels(await container.bootstrap().start())
    #expect(await first.items.addItem(fieldSpans: [
        BuiltInItemTypes.frontFieldID: [Span("What does spaced repetition improve?")],
        BuiltInItemTypes.backFieldID: [Span("Long-term recall.")],
    ]))
    await first.items.awaitReadModels()
    await first.decks.load()
    #expect(first.decks.allDecksDueCount == 1)

    let study = StudyModel(library: first.library)
    await study.startSession(scope: first.decks.studyScope)
    #expect(study.currentCard != nil)
    study.revealAnswer()
    await study.grade(.easy)
    #expect(study.isFinished)

    await first.api.setEnabled(true)
    #expect(first.api.isRunning, "The Local API starts on port \(port)")
    await first.api.setEnabled(false)
    // Quitting leaves the saved choice on; only turning it off saves `false`.
    container.defaults.set(true, forKey: AppPreferences.localAPIEnabled)

    let reopened = try readyModels(await container.bootstrap().start())
    #expect(reopened.items.scopeSummary.itemCount == 1, "Home's first counts come from the saved library")
    #expect(reopened.decks.allDecksDueCount == 0, "The graded card is not due again")
    await reopened.items.load(scope: reopened.decks.studyScope)
    #expect(reopened.items.items.map(\.title) == ["What does spaced repetition improve?"])
    #expect(reopened.api.isEnabled)
    #expect(reopened.api.isRunning, "The Local API restores on its saved port \(port)")
    await reopened.api.setEnabled(false)
    #expect(!reopened.api.isRunning)
}

private final class OpenAttempts: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }

    var total: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private struct StorageUnavailable: Error {}

/// A failed start shows "Could Not Start" with a plain explanation and no
/// library; starting again reopens the database instead of repeating the
/// first attempt's result.
@Test @MainActor func failedStartShowsASafeErrorAndAStartAgainOpensTheLibrary() async throws {
    let container = try LaunchContainer()
    let attempts = OpenAttempts()
    let bootstrap = container.bootstrap { url in
        guard attempts.next() > 1 else { throw StorageUnavailable() }
        return try SQLiteLibraryRepository(databaseURL: url)
    }

    let message = try #require(failureMessage(await bootstrap.start()))
    let presentation = AppLaunchPresentation(libraryReady: false, bootstrapError: message)
    #expect(presentation == .failed(message: message))
    #expect(!presentation.showsLibrary, "No library commands or toolbar while the start has failed")
    #expect(!message.isEmpty)
    #expect(AppLaunchPresentation.failureTitle == "Could Not Start")
    #expect(AppLaunchPresentation.failureIdentifier == "bootstrapError")
    #expect(AppLaunchPresentation(libraryReady: false, bootstrapError: nil) == .starting)

    let models = try readyModels(await bootstrap.start())
    #expect(attempts.total == 2)
    #expect(AppLaunchPresentation(libraryReady: true, bootstrapError: nil).showsLibrary)
    await models.items.load(scope: models.decks.studyScope)
    #expect(models.items.items.isEmpty)
}

/// A damaged database is explained without storage internals.
@Test @MainActor func damagedDatabaseFailsWithoutStorageInternals() async throws {
    let container = try LaunchContainer()
    try FileManager.default.createDirectory(
        at: container.databaseURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data(repeating: 0x5A, count: 4_096).write(to: container.databaseURL)

    let message = try #require(failureMessage(await container.bootstrap().start()),
                               "A damaged database must not open")
    #expect(!message.isEmpty)
    #expect(!message.localizedCaseInsensitiveContains("sqlite"), "No storage internals in the explanation")
    #expect(!AppLaunchPresentation(libraryReady: false, bootstrapError: message).showsLibrary)
}
