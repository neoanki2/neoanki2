import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

@testable import NeoAnki2

// Headless counterparts of the Mac import journeys in
// UITests/NeoAnki2UITests/ImportExportUITests.swift and the import checks of
// LibraryUITests.swift. Each test walks the journey's steps through the same
// models the window drives (ImportModel, ItemsModel, DecksModel, AppSession,
// LibraryCommandAvailability) over a real SQLite library seeded with the UI
// test's scenario and fixtures. The system file importer is represented by the
// result it delivers (`ImportFilePickerOutcome`); its panel is not shown.

/// A Mac library opened the way the app opens one, with the UI tests'
/// scenario seeder and a private copy of `UITests/Fixtures`.
@MainActor
final class ImportLaunchJourneyLibrary {
    let root: URL
    let fixtures: URL
    let databaseURL: URL
    let library: SQLiteLibraryRepository
    let items: ItemsModel
    let decks: DecksModel
    let session = AppSession()

    /// - Parameter regeneratesPortableDecks: Replaces the copied `.neodeck`
    ///   fixtures with decks of the same content exported by the current
    ///   build. The checked-in files carry item type digests that this build
    ///   rejects ("An item type digest is invalid."), so the UI journeys that
    ///   import them fail before reaching their assertions.
    init(scenario: String? = nil, databaseDirectoryName: String = "Library",
         regeneratesPortableDecks: Bool = false) async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("neoanki2-import-launch-\(UUID().uuidString)", isDirectory: true)
        fixtures = root.appendingPathComponent("Fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // The seeder writes into its fixture directory; a copy keeps the
        // checked-in fixtures untouched.
        try FileManager.default.copyItem(at: Self.repositoryFixtures, to: fixtures)
        if regeneratesPortableDecks {
            try await Self.writePortableDecks(into: fixtures, scratch: root.appendingPathComponent("Sources"))
        }
        let libraryDirectory = root.appendingPathComponent(databaseDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: libraryDirectory, withIntermediateDirectories: true)
        databaseURL = libraryDirectory.appendingPathComponent("test.sqlite")
        library = try SQLiteLibraryRepository(databaseURL: databaseURL)
        try await library.bootstrap()
        try await UITestScenarioSeeder.seed(
            scenario: scenario,
            environment: ["NEOANKI_TEST_FIXTURE_DIR": fixtures.path],
            store: library
        )
        items = ItemsModel(library: library, mediaStore: await library.mediaStore())
        decks = DecksModel(library: library)
        await decks.load()
        await items.load(scope: decks.studyScope)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    static var repositoryFixtures: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("UITests/Fixtures", isDirectory: true)
    }

    func fixture(_ name: String) -> URL { fixtures.appendingPathComponent(name) }

    /// Exports minimal.neodeck, conflict-first.neodeck, and conflict.neodeck
    /// with the same decks, item types, and items as the UI fixtures:
    /// conflict.neodeck is conflict-first.neodeck after its item type was
    /// renamed "Portable Custom Revised" in the source library.
    static func writePortableDecks(into directory: URL, scratch: URL) async throws {
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        func openLibrary(_ name: String) async throws -> SQLiteLibraryRepository {
            let library = try SQLiteLibraryRepository(databaseURL: scratch.appendingPathComponent("\(name).sqlite"))
            try await library.bootstrap()
            return library
        }
        func replace(_ name: String, from library: SQLiteLibraryRepository, deck: Deck) async throws {
            let destination = directory.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: destination)
            try await library.exportPortableDeck(id: deck.id, to: destination)
        }

        let minimal = try await openLibrary("minimal")
        let portableImport = try await minimal.createDeck(Deck(name: "Portable Import"))
        _ = try await minimal.createItem(Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Imported Front")),
            FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Imported Back")),
        ], deckID: portableImport.id))
        try await replace("minimal.neodeck", from: minimal, deck: portableImport)

        let source = try await openLibrary("conflict")
        let prompt = FieldDef(name: "Prompt", type: .text, isRequired: true)
        let answer = FieldDef(name: "Answer", type: .text, isRequired: true)
        var custom = ItemType(name: "Portable Custom", fields: [prompt, answer], templates: [Template(
            name: "Card",
            prompt: Side(slots: [Slot(source: .field(prompt.id))]),
            answer: Side(slots: [Slot(source: .field(answer.id))]),
            interaction: .reveal,
            skill: Skill(input: .text, output: .text, operation: .recall)
        )])
        custom = try await source.createItemType(custom)
        let conflictDeck = try await source.createDeck(Deck(name: "Conflict Deck"))
        _ = try await source.createItem(Item(itemTypeID: custom.id, fields: [
            FieldValue(fieldID: prompt.id, value: .text("Conflict Q")),
            FieldValue(fieldID: answer.id, value: .text("Conflict A")),
        ], deckID: conflictDeck.id))
        try await replace("conflict-first.neodeck", from: source, deck: conflictDeck)
        custom.name = "Portable Custom Revised"
        _ = try await source.updateItemType(custom)
        try await replace("conflict.neodeck", from: source, deck: conflictDeck)
    }

    func write(_ name: String, _ contents: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func makeImportModel(fileInspector: any ImportFileInspecting = SystemImportFileInspector()) -> ImportModel {
        ImportModel(itemsModel: items, library: library, fileInspector: fileInspector)
    }

    /// The File menu state the window publishes for the current session.
    var commands: LibraryCommandAvailability {
        LibraryCommandAvailability(LibraryShellState(
            route: session.route,
            presentation: session.presentation,
            isLoadingItems: items.isLoading,
            isLoadingDecks: decks.isLoading,
            hasItemTypes: !items.itemTypes.isEmpty,
            scopeItemCount: items.scopeSummary.itemCount,
            selectedDeckID: decks.selectedDeckID
        ))
    }

    /// File > Import… followed by a choice in the system file importer, as
    /// `ContentView.handleImportFile` continues it: a selected file opens the
    /// import sheet; a cancelled picker leaves everything as it was.
    func chooseImportFile(_ result: Result<[URL], Error>, into model: ImportModel) async -> ImportFilePickerOutcome {
        let outcome = ImportFilePickerOutcome(result)
        if case let .selected(url) = outcome, await model.selectFile(url) {
            session.show(.importItems)
        }
        return outcome
    }

    /// The import sheet's Import button: the sheet closes, and the decks
    /// reload, only when the import finished.
    @discardableResult
    func confirmImport(_ model: ImportModel) async -> Bool {
        guard await model.importSelected(scope: decks.studyScope), model.finishedImportCount != nil else {
            return false
        }
        session.dismissPresentation(ifMatching: .importItems)
        await decks.load()
        return true
    }

    func titles() async -> [String] {
        await items.load(scope: decks.studyScope)
        return items.items.map(\.title)
    }
}

/// Holds an import's payload read until the test releases it, so the
/// in-progress state can be observed without timing assumptions.
private actor ImportReadGate {
    private var entered = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var release: CheckedContinuation<Void, Never>?

    func hold() async {
        await withCheckedContinuation { continuation in
            release = continuation
            entered = true
            entryWaiters.forEach { $0.resume() }
            entryWaiters.removeAll()
        }
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { entryWaiters.append($0) }
    }

    func open() { release?.resume(); release = nil }
}

private struct GatedImportFileInspector: ImportFileInspecting {
    let gate: ImportReadGate
    let system = SystemImportFileInspector()

    func inspectSelection(at url: URL, format: ImportFileFormat) async throws -> ImportFileInspection {
        try await system.inspectSelection(at: url, format: format)
    }

    func readPayload(at url: URL) async throws -> Data {
        await gate.hold()
        return try await system.readPayload(at: url)
    }
}

// MARK: - ImportExportUITests

/// ImportExportUITests.testImportWithMediaDirectory: the media scenario's JSON
/// file imports and its row appears. A file with relative media paths cannot
/// be imported until its media folder is chosen.
@Test @MainActor func importWithMediaDirectoryImportsTheDeclaredRow() async throws {
    let journey = try await ImportLaunchJourneyLibrary(scenario: "import-with-media")
    let model = journey.makeImportModel()
    let outcome = await journey.chooseImportFile(.success([journey.fixture("import-with-media.json")]), into: model)
    #expect(outcome == .selected(journey.fixture("import-with-media.json")))
    #expect(journey.session.presentation == .importItems)
    if model.requiresMediaDirectory {
        #expect(model.selectMediaDirectory(journey.fixture("media")))
    }
    #expect(model.canImport)
    #expect(await journey.confirmImport(model))
    #expect(journey.session.presentation == nil)
    #expect(await journey.titles().contains("Media Question"))

    // The same journey with a file that names media relative to itself.
    let relative = try journey.write("relative.json", """
    { "itemType": "Basic", "rows": [{ "Front": { "path": "cover.png" }, "Back": "Cover" }] }
    """)
    let relativeModel = journey.makeImportModel()
    _ = await journey.chooseImportFile(.success([relative]), into: relativeModel)
    #expect(relativeModel.requiresMediaDirectory)
    #expect(!relativeModel.canImport, "Import waits for the media folder")
    #expect(relativeModel.selectMediaDirectory(journey.fixture("media")))
    #expect(relativeModel.selectedMediaDirectoryName == "media")
    #expect(relativeModel.canImport)
}

/// ImportExportUITests.testImportFilePickerCancel: File > Import… is enabled
/// on an empty library; cancelling the picker opens no sheet and reports
/// nothing, and the library stays empty.
@Test @MainActor func importFilePickerCancelLeavesTheEmptyLibrary() async throws {
    let journey = try await ImportLaunchJourneyLibrary()
    #expect(journey.commands.canImport)
    let model = journey.makeImportModel()

    let outcome = await journey.chooseImportFile(.failure(CocoaError(.userCancelled)), into: model)

    #expect(outcome == .cancelled)
    #expect(journey.session.presentation == nil)
    #expect(model.selectedURL == nil)
    #expect(await journey.titles().isEmpty)
    #expect(journey.decks.libraryItemCount == 0)
    #expect(journey.commands.canImport, "The library is ready for another import")

    // An empty selection is also a cancellation; a real failure is reported.
    #expect(ImportFilePickerOutcome(.success([])) == .cancelled)
    #expect(ImportFilePickerOutcome(.failure(CocoaError(.fileReadNoPermission)))
        == .failed(title: "Could Not Open File",
                   message: "NeoAnki2 couldn’t open the selected file. Try choosing it again."))
}

/// ImportExportUITests.testImportProgressIndicator: a 200-row CSV shows the
/// importing state (the sheet's `importProgress` row) until it finishes, then
/// its rows are in the library.
@Test @MainActor func importProgressIsShownUntilTheBulkCSVFinishes() async throws {
    let journey = try await ImportLaunchJourneyLibrary()
    var rows = "Front,Back\n"
    for index in 0..<200 { rows += "Bulk \(index),Answer \(index)\n" }
    let file = try journey.write("bulk.csv", rows)
    let gate = ImportReadGate()
    let model = journey.makeImportModel(fileInspector: GatedImportFileInspector(gate: gate))
    _ = await journey.chooseImportFile(.success([file]), into: model)
    #expect(model.canImport)

    let importing = Task { await journey.confirmImport(model) }
    await gate.waitUntilEntered()
    #expect(model.isImporting, "The sheet shows its progress row while importing")
    #expect(!model.canImport)
    model.cancel()
    #expect(model.selectedURL == file, "Cancel is unavailable while importing")
    #expect(journey.session.presentation == .importItems)

    await gate.open()
    #expect(await importing.value)
    #expect(!model.isImporting)
    #expect(model.finishedImportCount == 200)
    let titles = await journey.titles()
    #expect(titles.count == 200)
    #expect(titles.contains("Bulk 0"))
}

/// ImportExportUITests.testCSVImportItemTypePicker: a CSV import offers the
/// item type picker, the type chosen there is the one the row is imported
/// with, and the row appears.
///
/// The UI check also tries to choose the scenario's "Alternate" type, but its
/// pop-up helper falls back silently when the option is missing, and its only
/// assertion is the imported row. The picker lists the destination's authoring
/// choices; the seeded type is not attached to Unassigned, so it is not one of
/// them. This test therefore asserts the picker's choice is honored rather
/// than that "Alternate" is offered.
@Test @MainActor func csvImportUsesTheItemTypeChosenInThePicker() async throws {
    let journey = try await ImportLaunchJourneyLibrary(scenario: "alternate-import-type")
    let file = try journey.write("typed.csv", "Front,Back\nAlt Question,Alt Answer\n")
    let model = journey.makeImportModel()
    _ = await journey.chooseImportFile(.success([file]), into: model)
    await model.configureTypes()

    #expect(model.needsItemTypeSelection, "The sheet shows importItemTypePicker for CSV")
    let chosen = try #require(model.availableItemTypes.first { $0.name == "Basic" })
    model.selectedItemTypeID = chosen.id
    #expect(model.canImport)
    #expect(await journey.confirmImport(model))

    _ = await journey.titles()
    let row = try #require(journey.items.items.first { $0.title == "Alt Question" })
    #expect(row.itemTypeID == chosen.id)
}

/// ImportExportUITests.testImportRowErrorsListedThenFixedFileImports: every
/// problem row is listed in one pass (rows 2 and 3, not row 1), nothing is
/// imported and the sheet stays open; the fixed file then imports in full.
@Test @MainActor func importRowErrorsAreListedThenTheFixedFileImports() async throws {
    let journey = try await ImportLaunchJourneyLibrary()
    let file = try journey.write("rows.json", """
    {
      "itemType": "Basic",
      "rows": [
        { "Front": "Row one", "Back": "One" },
        { "Front": "Row two" },
        { "Front": "Row three", "Back": "Three", "Notes": "Not a field" }
      ]
    }
    """)
    let model = journey.makeImportModel()
    _ = await journey.chooseImportFile(.success([file]), into: model)

    #expect(!(await journey.confirmImport(model)))
    let failure = try #require(model.rowFailure, "importIssueSummary lists the problem rows")
    #expect(failure.issues.map(\.row) == [2, 3])
    #expect(!failure.issues.contains { $0.row == 1 })
    #expect(journey.session.presentation == .importItems, "The sheet stays open")
    #expect(await journey.titles().isEmpty)

    try """
    {
      "itemType": "Basic",
      "rows": [
        { "Front": "Row one", "Back": "One" },
        { "Front": "Row two", "Back": "Two" },
        { "Front": "Row three", "Back": "Three" }
      ]
    }
    """.write(to: file, atomically: true, encoding: .utf8)
    #expect(model.canImport, "The fixed file is retried without choosing it again")
    #expect(await journey.confirmImport(model))
    #expect(journey.session.presentation == nil)
    let titles = await journey.titles()
    #expect(titles.contains("Row one"))
    #expect(titles.contains("Row two"))
    #expect(titles.contains("Row three"))
}

/// ImportExportUITests.testLibraryBackupRestoresEarlierLibrary: back up,
/// change the library, restore; the later item is gone and the backed-up
/// item is back once the window rebuilds its projections.
@Test @MainActor func libraryBackupRestoresTheEarlierLibrary() async throws {
    let journey = try await ImportLaunchJourneyLibrary()
    #expect(await journey.items.addItem(fieldSpans: [
        BuiltInItemTypes.frontFieldID: [Span("Kept by backup")],
        BuiltInItemTypes.backFieldID: [Span("Restored")],
    ]))
    #expect(await journey.titles() == ["Kept by backup"])

    let libraryDirectory = journey.library.libraryDirectory
    var restoredCount = 0
    let factory = LibraryFeatureFactory(library: journey.library)
    let made = factory.makeLibraryBackup(
        plan: .beside(libraryDirectory: libraryDirectory, syncStateNames: MacLibraryBackup.syncStateNames),
        isSyncEnabled: { false },
        onRestored: { _ in
            // ContentView.reloadAfterLibraryRestore
            restoredCount += 1
            journey.session.route = .scopeHome
            await journey.decks.load()
            await journey.items.load(scope: journey.decks.studyScope)
        }
    )
    let backup = try #require(made)
    #expect(journey.commands.canManageLibraryBackup)

    let prepared = try #require(await backup.prepareBackup())
    let saved = journey.root.appendingPathComponent(prepared.lastPathComponent)
    try FileManager.default.moveItem(at: prepared, to: saved)
    backup.finishBackupExport(.success(saved))
    #expect(backup.notice?.title == "Backup Saved")

    #expect(await journey.items.addItem(fieldSpans: [
        BuiltInItemTypes.frontFieldID: [Span("Added after backup")],
        BuiltInItemTypes.backFieldID: [Span("Removed")],
    ]))
    #expect(Set(await journey.titles()) == ["Kept by backup", "Added after backup"])

    await backup.reviewRestore(from: saved)
    #expect(backup.pendingRestore != nil, "Replace Library asks for confirmation first")
    #expect(await backup.confirmRestore())
    #expect(backup.notice?.title == "Library Restored")
    #expect(restoredCount == 1)

    #expect(journey.items.items.map(\.title) == ["Kept by backup"])
    #expect(!journey.items.items.contains { $0.title == "Added after backup" })
}

// MARK: - LibraryUITests import checks

/// LibraryUITests.testJSONImportThroughSystemFilePicker: a JSON file chosen in
/// the system picker opens the import sheet and creates its declared row.
@Test @MainActor func jsonImportThroughTheFilePickerCreatesTheDeclaredRow() async throws {
    let journey = try await ImportLaunchJourneyLibrary()
    let file = try journey.write("items.json", """
    { "itemType": "Basic", "rows": [{ "Front": "Imported Question", "Back": "Imported Answer" }] }
    """)
    let model = journey.makeImportModel()
    #expect(await journey.chooseImportFile(.success([file]), into: model) == .selected(file))
    #expect(journey.session.presentation == .importItems)
    #expect(!model.needsItemTypeSelection, "JSON names its own item type")
    #expect(await journey.confirmImport(model))
    #expect(model.finishedImportCount == 1)
    #expect(journey.session.presentation == nil)
    #expect(await journey.titles() == ["Imported Question"])
}

/// LibraryUITests.testCSVImportSelectsItemTypeAndImportsRows: the CSV sheet
/// shows the item type picker with Import enabled, and imports the row.
@Test @MainActor func csvImportPreselectsAnItemTypeAndImportsItsRows() async throws {
    let journey = try await ImportLaunchJourneyLibrary()
    let file = try journey.write("items.csv", "Front,Back,tags\nCSV Question,CSV Answer,imported\n")
    let model = journey.makeImportModel()
    _ = await journey.chooseImportFile(.success([file]), into: model)
    await model.configureTypes()

    #expect(model.needsItemTypeSelection)
    #expect(model.selectedItemTypeID != nil)
    #expect(model.canImport, "Import is enabled without changing the picker")
    #expect(await journey.confirmImport(model))
    #expect(await journey.titles() == ["CSV Question"])
}

/// LibraryUITests.testImportValidationKeepsSheetOpenAndLibraryUnchanged: an
/// unknown field shows the import error with the sheet still open; Cancel
/// closes it and the library remains empty.
@Test @MainActor func importValidationKeepsTheSheetOpenAndTheLibraryUnchanged() async throws {
    let journey = try await ImportLaunchJourneyLibrary()
    let file = try journey.write("invalid.json", """
    { "itemType": "Basic", "rows": [{ "Front": "Question", "Back": "Answer", "Unknown": "Rejected" }] }
    """)
    let model = journey.makeImportModel()
    _ = await journey.chooseImportFile(.success([file]), into: model)

    #expect(!(await journey.confirmImport(model)))
    #expect(model.errorMessage != nil, "The sheet shows importError")
    #expect(model.finishedImportCount == nil)
    #expect(journey.session.presentation == .importItems)

    model.cancel()
    journey.session.dismissPresentation(ifMatching: .importItems)
    #expect(model.errorMessage == nil)
    #expect(journey.session.presentation == nil)
    #expect(await journey.titles().isEmpty)
    #expect(journey.decks.libraryItemCount == 0)
}
