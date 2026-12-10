import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

@testable import NeoAnki2

// Headless counterparts of UITests/NeoAnki2UITests/NavigationGatingUITests.swift,
// the import gating checks of ImportExportUITests.swift, and the bootstrap
// failure check of LibraryUITests.swift. The window's decisions are made by
// ContentLayoutPolicy (whether the library sidebar exists and collapses),
// LibraryCommandAvailability (which File menu items are enabled), and
// AppLaunchPresentation (what a failed start shows); these tests drive the
// session routes the journeys visit and assert those decisions. They cannot
// show that AppKit renders the sidebar, menu, or error view as decided.

@MainActor
private func addBasicItem(_ journey: ImportLaunchJourneyLibrary, front: String, back: String) async {
    #expect(await journey.items.addItem(fieldSpans: [
        BuiltInItemTypes.frontFieldID: [Span(front)],
        BuiltInItemTypes.backFieldID: [Span(back)],
    ]))
    await journey.items.awaitReadModels()
    await journey.decks.load()
}

/// NavigationGatingUITests.testSidebarHiddenDuringStudy: Study owns the
/// window, so the sidebar cannot be opened; grading the card finishes the
/// session and ending it brings the library sidebar back.
@Test @MainActor func sidebarCannotOpenDuringStudyAndReturnsAfterTheSession() async throws {
    let journey = try await ImportLaunchJourneyLibrary()
    await addBasicItem(journey, front: "Sidebar Study Q", back: "Sidebar Study A")
    #expect(ContentLayoutPolicy.usesLibrarySplitView(for: journey.session.route))

    journey.session.route = .study(journey.decks.studyScope.filter)
    #expect(!ContentLayoutPolicy.usesLibrarySplitView(for: journey.session.route),
            "No split view exists, so Show Sidebar has nothing to open")
    let study = StudyModel(library: journey.library)
    await study.startSession(scope: journey.decks.studyScope)
    #expect(study.currentCard != nil)
    study.revealAnswer()
    await study.grade(.good)
    #expect(study.isFinished)

    journey.session.route = .scopeHome
    #expect(ContentLayoutPolicy.usesLibrarySplitView(for: journey.session.route))
    #expect(!ContentLayoutPolicy.collapsesSidebar(for: journey.session.route))
}

/// NavigationGatingUITests.testSidebarHiddenDuringAddItem: Add Item collapses
/// the sidebar but keeps the split view, so Show Sidebar reveals it again
/// (with its New Deck toolbar button); Cancel returns to the library.
@Test @MainActor func addItemCollapsesTheSidebarWithoutRemovingIt() async throws {
    let journey = try await ImportLaunchJourneyLibrary()
    #expect(journey.commands.canAddItem)

    journey.session.route = .addItem
    #expect(ContentLayoutPolicy.collapsesSidebar(for: journey.session.route))
    #expect(ContentLayoutPolicy.usesLibrarySplitView(for: journey.session.route),
            "The collapsed sidebar can still be shown")
    #expect(!journey.commands.canAddItem, "Add Item is already open")

    journey.session.route = .scopeHome
    #expect(!ContentLayoutPolicy.collapsesSidebar(for: journey.session.route))
    #expect(journey.commands.canAddItem)
}

/// NavigationGatingUITests.testSidebarHiddenDuringTemplates: Item Types owns
/// the window without a library sidebar and lists the library's item types.
@Test @MainActor func itemTypesOwnTheWindowWithoutALibrarySidebar() async throws {
    let journey = try await ImportLaunchJourneyLibrary()
    #expect(journey.commands.canOpenTemplates)

    journey.session.route = .itemTypes
    #expect(ContentLayoutPolicy.collapsesSidebar(for: journey.session.route))
    #expect(!ContentLayoutPolicy.usesLibrarySplitView(for: journey.session.route),
            "The sidebar cannot be opened while Item Types owns the window")
    #expect(!journey.commands.canOpenTemplates)
    let itemTypes = try #require(LibraryFeatureFactory(library: journey.library).makeItemTypesModel())
    await itemTypes.load()
    #expect(itemTypes.itemTypes.contains { $0.name == "Basic" }, "The item types list has content")

    journey.session.route = .scopeHome
    #expect(ContentLayoutPolicy.usesLibrarySplitView(for: journey.session.route))
}

/// ImportExportUITests.testImportDisabledDuringStudy: File > Import… is
/// disabled during study and enabled again after the session ends.
@Test @MainActor func importIsDisabledDuringStudy() async throws {
    let journey = try await ImportLaunchJourneyLibrary()
    await addBasicItem(journey, front: "Study Gate Q", back: "Study Gate A")
    #expect(journey.commands.canImport)

    journey.session.route = .study(journey.decks.studyScope.filter)
    #expect(!journey.commands.canImport)
    #expect(!journey.commands.canImportPortableDeck)

    journey.session.route = .scopeHome
    #expect(journey.commands.canImport)
}

/// ImportExportUITests.testImportDisabledDuringTemplates: File > Import… is
/// disabled while Item Types is open.
@Test @MainActor func importIsDisabledWhileItemTypesAreOpen() async throws {
    let journey = try await ImportLaunchJourneyLibrary()
    journey.session.route = .itemTypes
    #expect(!journey.commands.canImport)
    journey.session.route = .scopeHome
    #expect(journey.commands.canImport)
}

/// NavigationGatingUITests.testStudyButtonShowsDueBadge: the Due Deck
/// scenario's deck shows its items, reports its due cards, and offers an
/// enabled Study button.
@Test @MainActor func dueDeckOffersStudyWithItsDueCount() async throws {
    let journey = try await ImportLaunchJourneyLibrary(scenario: "deck-with-due-items")
    let deck = try #require(journey.decks.summaries.first { $0.name == "Due Deck" })
    #expect(deck.dueCount == 3, "The sidebar row's due badge")

    journey.decks.selectedScope = .deck(deck.id)
    await journey.items.load(scope: journey.decks.studyScope)
    #expect(journey.items.items.map(\.title).contains("Due 1"))
    #expect(journey.decks.scopeDueCount == 3)
    // ScopeHomeView shows its enabled studyButton exactly when the scope has due cards.
    #expect(journey.items.scopeSummary.hasDueCards)
    #expect(journey.items.scopeSummary.dueNow == 3)
}

private actor TransferGate {
    private var entered = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var release: CheckedContinuation<Void, Never>?

    func hold() async {
        await withCheckedContinuation { continuation in
            release = continuation
            entered = true
            waiters.forEach { $0.resume() }
            waiters.removeAll()
        }
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() { release?.resume(); release = nil }
}

/// NavigationGatingUITests.testTransferBusyDisablesImport: while a deck
/// transfer is running (or the fixture holds it busy), Import Deck… is
/// disabled and the toolbar shows the transfer indicator.
@Test @MainActor func transferBusyDisablesDeckImportAndShowsTheIndicator() async throws {
    let journey = try await ImportLaunchJourneyLibrary()
    var state = journey.commands.state
    #expect(LibraryCommandAvailability(state).canImportPortableDeck)
    #expect(!LibraryCommandAvailability(state).showsPortableTransferBusy)

    // NEOANKI_TEST_PORTABLE_BUSY=1, as the UI check launches the app.
    state.forcesPortableTransferBusy = true
    #expect(!LibraryCommandAvailability(state).canImportPortableDeck)
    #expect(LibraryCommandAvailability(state).showsPortableTransferBusy)

    // An actual transfer in flight has the same effect.
    let gate = TransferGate()
    let transfer = PortableDeckTransferModel(
        importOperation: { _, _ in throw PortableDeckError.invalidPackage("Unused") },
        exportOperation: { _, _ in await gate.hold() }
    )
    let export = Task { await transfer.exportDeck(id: UUID(), to: journey.root.appendingPathComponent("busy.neodeck")) }
    await gate.waitUntilEntered()
    state.forcesPortableTransferBusy = false
    state.isPortableTransferBusy = transfer.isBusy
    #expect(!LibraryCommandAvailability(state).canImportPortableDeck)
    #expect(LibraryCommandAvailability(state).showsPortableTransferBusy)
    #expect(!LibraryCommandAvailability(state).canManageLibraryBackup)

    await gate.open()
    #expect(await export.value)
    state.isPortableTransferBusy = transfer.isBusy
    #expect(LibraryCommandAvailability(state).canImportPortableDeck)
    #expect(!LibraryCommandAvailability(state).showsPortableTransferBusy)
}

/// NavigationGatingUITests.testBootstrapFailureShowsSafeErrorState and
/// LibraryUITests.testBootstrapFailureShowsSafeErrorState: a failed start
/// shows "Could Not Start" with a plain explanation and no library (so no Add
/// Item toolbar button).
@Test @MainActor func bootstrapFailureShowsASafeErrorInsteadOfTheLibrary() async throws {
    #expect(AppLaunchPresentation(libraryReady: false, bootstrapError: nil) == .starting)
    #expect(AppLaunchPresentation(libraryReady: true, bootstrapError: nil).showsLibrary)

    // The UI check's launch: NEOANKI_TEST_BOOTSTRAP_FAILURE=1.
    let forced = try #require(AppLaunchPresentation.forcedFailure(
        isTesting: true, environment: ["NEOANKI_TEST_BOOTSTRAP_FAILURE": "1"], arguments: []))
    let presentation = AppLaunchPresentation(libraryReady: false, bootstrapError: forced)
    #expect(presentation == .failed(message: "NeoAnki2 couldn’t open the test library."))
    #expect(!presentation.showsLibrary)
    #expect(AppLaunchPresentation.failureTitle == "Could Not Start")
    #expect(AppLaunchPresentation.failureIdentifier == "bootstrapError")
    #expect(AppLaunchPresentation.forcedFailure(isTesting: true, environment: [:], arguments: []) == nil)
    #expect(AppLaunchPresentation.forcedFailure(
        isTesting: false, environment: ["NEOANKI_TEST_BOOTSTRAP_FAILURE": "1"], arguments: []) == nil,
        "Ordinary launches ignore the test environment")
    #expect(AppLaunchPresentation.forcedFailure(
        isTesting: false, environment: [:], arguments: ["-NeoAnkiBootstrapFailure"]) != nil)

    // An actual failure to open the library is explained without internals.
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki2-bootstrap-failure-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appendingPathComponent("test.sqlite")
    try Data(repeating: 0x5A, count: 4_096).write(to: database)
    var failure: (any Error)?
    do {
        let library = try SQLiteLibraryRepository(databaseURL: database)
        try await library.bootstrap()
    } catch {
        failure = error
    }
    let error = try #require(failure, "A damaged database must not open")
    let failed = AppLaunchPresentation(libraryReady: false, bootstrapError: UserFacingError.message(from: error))
    guard case let .failed(message) = failed else {
        Issue.record("Expected a failed start, got \(failed)")
        return
    }
    #expect(!failed.showsLibrary)
    #expect(!message.isEmpty)
    #expect(!message.localizedCaseInsensitiveContains("sqlite"), "No storage internals in the explanation")
}
