import Foundation
import NeoAnkiTestSupport
import NeoAnkiCore
import NeoAnkiApplication
import NeoAnkiFeatures
import Testing

@testable import NeoAnki2

@MainActor
private final class ScopedAccessSpy: SecurityScopedResourceAccessing {
    private(set) var started: [URL] = []
    private(set) var stopped: [URL] = []

    func startAccessing(_ url: URL) -> Bool {
        started.append(url)
        return true
    }

    func stopAccessing(_ url: URL) {
        stopped.append(url)
    }
}

private final class ProbeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func markInvoked() {
        lock.lock()
        value = true
        lock.unlock()
    }

    var wasInvoked: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

@MainActor
private func makeImportModel() async throws -> (ImportModel, ItemBrowserFeatureModel, URL, ItemStore) {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki2-import-model-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("test.sqlite"))
    try await store.bootstrap()
    let itemsModel = ItemBrowserFeatureModel(store: store, mediaStore: await store.media)
    await itemsModel.load()
    return (ImportModel(itemsModel: itemsModel, library: SQLiteLibraryRepository(store: store)), itemsModel, directory, store)
}

@Test @MainActor func importModelImportsJSONAndRefreshesLibrary() async throws {
    let (model, itemsModel, directory, _) = try await makeImportModel()
    let fileURL = directory.appendingPathComponent("items.json")
    try """
    {
      "itemType": "Basic",
      "rows": [
        { "Front": "Question", "Back": "Answer" }
      ]
    }
    """.write(to: fileURL, atomically: true, encoding: .utf8)

    #expect(await model.selectFile(fileURL))
    let imported = await model.importSelected(scope: .allDecks)

    #expect(imported)
    #expect(model.importedCount == 1)
    #expect(model.errorMessage == nil)
    #expect(itemsModel.items.map(\.title) == ["Question"])
    #expect(itemsModel.dueCount == 1)

    let incrementallyApplied = itemsModel.items
    await itemsModel.load()
    let reloaded = try #require(itemsModel.items.first)
    let incremental = try #require(incrementallyApplied.first)
    #expect(reloaded.id == incremental.id)
    #expect(reloaded.title == incremental.title)
    #expect(reloaded.subtitle == incremental.subtitle)
    #expect(reloaded.cardCount == incremental.cardCount)
    #expect(reloaded.deckID == incremental.deckID)
    #expect(reloaded.createdAt == incremental.createdAt)
    #expect(reloaded.schedule == incremental.schedule)
    #expect(itemsModel.items == incrementallyApplied)
}

@Test @MainActor func importModelFailureLeavesExistingLibraryAndDueCountUnchanged() async throws {
    let (model, itemsModel, directory, store) = try await makeImportModel()
    #expect(await itemsModel.addItem(fieldSpans: [
        BuiltInItemTypes.frontFieldID: [Span("Existing")],
        BuiltInItemTypes.backFieldID: [Span("Card")],
    ]))
    await itemsModel.awaitReadModels()
    let originalItems = itemsModel.items
    let originalDueCount = itemsModel.dueCount
    let fileURL = directory.appendingPathComponent("invalid-items.json")
    try """
    {
      "itemType": "Basic",
      "rows": [
        { "Front": "Question", "Unknown": "Invalid" }
      ]
    }
    """.write(to: fileURL, atomically: true, encoding: .utf8)

    #expect(await model.selectFile(fileURL))
    let imported = await model.importSelected(scope: .allDecks)

    #expect(imported == false)
    #expect(model.importedCount == nil)
    #expect(model.errorMessage != nil)
    #expect(itemsModel.items == originalItems)
    #expect(itemsModel.dueCount == originalDueCount)
    #expect(try await store.listItems().count == 1)
}

@Test @MainActor func importModelRequiresItemTypeAndImportsCSV() async throws {
    let (model, itemsModel, directory, _) = try await makeImportModel()
    let fileURL = directory.appendingPathComponent("items.csv")
    try "Front,Back\nAlpha,Beta\n".write(to: fileURL, atomically: true, encoding: .utf8)

    #expect(await model.selectFile(fileURL))
    #expect(model.needsItemTypeSelection)
    #expect(model.selectedItemTypeID == BuiltInItemTypes.basicID)

    let imported = await model.importSelected(scope: .allDecks)

    #expect(imported)
    #expect(itemsModel.items.first?.title == "Alpha")
    #expect(itemsModel.dueCount == 1)
}

@Test @MainActor func importModelMakesDuplicateBehaviorExplicitInState() async throws {
    let (model, itemsModel, directory, _) = try await makeImportModel()
    let fileURL = directory.appendingPathComponent("duplicates.json")
    try """
    {
      "itemType": "Basic",
      "rows": [
        { "Front": "Same", "Back": "Row" }
      ]
    }
    """.write(to: fileURL, atomically: true, encoding: .utf8)

    #expect(await model.selectFile(fileURL))
    #expect(await model.importSelected(scope: .allDecks))
    #expect(await model.importSelected(scope: .allDecks))

    #expect(model.importedCount == 1)
    #expect(itemsModel.items.count == 2)
    #expect(itemsModel.dueCount == 2)

    let incrementallyApplied = itemsModel.items
    await itemsModel.load()
    #expect(Set(itemsModel.items.map(\.id)) == Set(incrementallyApplied.map(\.id)))
    let reloadedByID = Dictionary(uniqueKeysWithValues: itemsModel.items.map { ($0.id, $0) })
    for incremental in incrementallyApplied {
        let reloaded = try #require(reloadedByID[incremental.id])
        #expect(reloaded.title == incremental.title)
        #expect(reloaded.subtitle == incremental.subtitle)
        #expect(reloaded.cardCount == incremental.cardCount)
        #expect(reloaded.deckID == incremental.deckID)
        #expect(reloaded.createdAt == incremental.createdAt)
        #expect(reloaded.schedule == incremental.schedule)
    }
    #expect(itemsModel.items == incrementallyApplied)
}

@Test @MainActor func importModelKeepsDeckScopedBrowseMembershipStable() async throws {
    let (model, itemsModel, directory, store) = try await makeImportModel()
    let deck = Deck(name: "Selected deck")
    _ = try await store.createDeck(deck)
    let scope = StudyScope.deck(deck.id, name: deck.name)
    await itemsModel.load(scope: scope)
    let fileURL = directory.appendingPathComponent("unassigned.json")
    try """
    {
      "itemType": "Basic",
      "rows": [
        { "Front": "Unassigned", "Back": "Imported" }
      ]
    }
    """.write(to: fileURL, atomically: true, encoding: .utf8)

    #expect(await model.selectFile(fileURL))
    #expect(await model.importSelected(scope: scope))
    #expect(model.importedCount == 1)
    #expect(itemsModel.items.isEmpty)
    #expect(itemsModel.scopeSummary.itemCount == 0)

    await itemsModel.load(scope: scope)
    #expect(itemsModel.items.isEmpty)
    #expect(try await store.listItems().count == 1)
}

@Test @MainActor func importModelPreservesActiveBrowseSort() async throws {
    let (model, itemsModel, directory, _) = try await makeImportModel()
    #expect(await itemsModel.addItem(fieldSpans: [
        BuiltInItemTypes.frontFieldID: [Span("Zulu")],
        BuiltInItemTypes.backFieldID: [Span("Existing")],
    ]))
    itemsModel.tableSort = [KeyPathComparator(\.title, order: .forward)]
    let fileURL = directory.appendingPathComponent("sorted.json")
    try """
    {
      "itemType": "Basic",
      "rows": [
        { "Front": "Alpha", "Back": "Imported" }
      ]
    }
    """.write(to: fileURL, atomically: true, encoding: .utf8)

    #expect(await model.selectFile(fileURL))
    #expect(await model.importSelected(scope: .allDecks))
    #expect(itemsModel.items.map(\.title) == ["Alpha", "Zulu"])

    let incrementallyApplied = itemsModel.items
    await itemsModel.load()
    #expect(itemsModel.items.map(\.id) == incrementallyApplied.map(\.id))
    #expect(itemsModel.items.map(\.title) == incrementallyApplied.map(\.title))
}

@Test @MainActor func importModelHoldsFileAndDirectoryScopesForRelativeMedia() async throws {
    let (_, itemsModel, directory, store) = try await makeImportModel()
    let spy = ScopedAccessSpy()
    let model = ImportModel(itemsModel: itemsModel, library: SQLiteLibraryRepository(store: store), scopedAccess: spy)
    let fileURL = directory.appendingPathComponent("relative.json")
    try """
    {
      "itemType": "Basic",
      "rows": [{ "Front": { "path": "asset.png" }, "Back": "Answer" }]
    }
    """.write(to: fileURL, atomically: true, encoding: .utf8)

    #expect(await model.selectFile(fileURL))
    #expect(model.requiresMediaDirectory)
    #expect(model.canImport == false)
    #expect(model.selectMediaDirectory(directory))
    _ = await model.importSelected(scope: .allDecks)

    #expect(spy.started.filter { $0 == fileURL }.count == 2)
    #expect(spy.started.contains(directory))
    #expect(spy.stopped.filter { $0 == fileURL }.count == 2)
    #expect(spy.stopped.contains(directory))
}

@Test @MainActor func importModelPropagatesBaseDirectoryForMediaPaths() async throws {
    let (model, itemsModel, directory, store) = try await makeImportModel()
    let image = FieldDef(name: "Image", type: .image, isRequired: true)
    let caption = FieldDef(name: "Caption", type: .text, isRequired: true)
    let template = Template(
        name: "Recognize",
        prompt: Side(slots: [Slot(source: .field(image.id))]),
        answer: Side(slots: [Slot(source: .field(caption.id))]),
        interaction: .reveal,
        skill: Skill(input: .image, output: .text, operation: .recognize)
    )
    let itemType = ItemType(
        name: "Image Notes",
        fields: [image, caption],
        templates: [template]
    )
    _ = try await store.createItemType(itemType)
    await itemsModel.load()

    let pngData = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D,
    ] + Array(repeating: UInt8(0), count: 8))
    try pngData.write(to: directory.appendingPathComponent("picture.png"))
    let fileURL = directory.appendingPathComponent("media.json")
    try """
    {
      "itemType": "Image Notes",
      "rows": [
        {
          "Image": { "path": "picture.png" },
          "Caption": "Imported image"
        }
      ]
    }
    """.write(to: fileURL, atomically: true, encoding: .utf8)

    #expect(await model.selectFile(fileURL))
    #expect(model.requiresMediaDirectory)
    #expect(model.canImport == false)
    #expect(model.selectMediaDirectory(directory))
    #expect(await model.importSelected(scope: .allDecks))

    let summary = try #require(itemsModel.items.first(where: { $0.itemTypeID == itemType.id }))
    let imported = try #require(try await store.fetchItem(id: summary.id)?.item)
    guard case let .media(ref)? = imported.value(for: image.id) else {
        Issue.record("Expected imported media value.")
        return
    }
    let mediaStore = try #require(itemsModel.mediaStore)
    let resolved = try await mediaStore.resolve(ref)
    #expect(FileManager.default.fileExists(atPath: resolved.path))
}

@Test @MainActor func importModelRejectsUnsupportedFileExtension() async throws {
    let (model, _, directory, _) = try await makeImportModel()
    let fileURL = directory.appendingPathComponent("items.txt")

    #expect(await model.selectFile(fileURL) == false)
    #expect(model.errorMessage == "Choose a JSON or CSV file.")
    #expect(model.canImport == false)
}

@Test @MainActor func oversizedSelectionRejectsBeforeRelativeMediaProbe() async throws {
    let (_, itemsModel, directory, store) = try await makeImportModel()
    let fileURL = directory.appendingPathComponent("oversized.json")
    try Data(repeating: 0x20, count: ImportLimits.maxPayloadBytes + 1).write(to: fileURL)
    let probe = ProbeFlag()
    let inspector = SystemImportFileInspector { _ in
        probe.markInvoked()
        return true
    }
    let model = ImportModel(itemsModel: itemsModel, library: SQLiteLibraryRepository(store: store), fileInspector: inspector)

    #expect(await model.selectFile(fileURL) == false)
    #expect(probe.wasInvoked == false)
    #expect(model.selectedURL == nil)
    #expect(model.errorMessage?.contains("larger than 5 MB") == true)
}

@Test @MainActor func importModelPlacesRowsAndRefreshesTheDestinationBrowser() async throws {
    let (model, itemsModel, directory, store) = try await makeImportModel()
    let deck = try await store.createDeck(Deck(name: "Destination"))
    let scope = StudyScope.deck(deck.id, name: deck.name)
    await itemsModel.load(scope: scope)
    model.destinationDeckID = deck.id
    let file = directory.appendingPathComponent("destination.json")
    try Data(#"{"itemType":"Basic","rows":[{"Front":"Placed","Back":"Answer"}]}"#.utf8).write(to: file)
    #expect(await model.selectFile(file))
    #expect(await model.importSelected(scope: scope))
    #expect(itemsModel.items.map(\.deckID) == [deck.id])
    #expect(itemsModel.items.map(\.title) == ["Placed"])
    #expect(itemsModel.scopeSummary.itemCount == 1)
}

@Test @MainActor func importModelListsEveryProblemRowThenRetriesTheFixedFile() async throws {
    let (model, itemsModel, directory, store) = try await makeImportModel()
    let fileURL = directory.appendingPathComponent("rows.json")
    try """
    {
      "itemType": "Basic",
      "rows": [
        { "Front": "One", "Back": "1" },
        { "Front": "Two" },
        { "Front": "Three", "Back": "3", "Notes": "Invalid" }
      ]
    }
    """.write(to: fileURL, atomically: true, encoding: .utf8)

    #expect(await model.selectFile(fileURL))
    #expect(await model.importSelected(scope: .allDecks) == false)
    let failure = try #require(model.rowFailure)
    #expect(failure.issues.map(\.row) == [2, 3])
    #expect(failure.issues.map(\.field) == ["Back", "Notes"])
    #expect(model.errorMessage == failure.summary)
    #expect(try await store.listItems().isEmpty)

    try """
    {
      "itemType": "Basic",
      "rows": [
        { "Front": "One", "Back": "1" },
        { "Front": "Two", "Back": "2" },
        { "Front": "Three", "Back": "3" }
      ]
    }
    """.write(to: fileURL, atomically: true, encoding: .utf8)
    #expect(await model.importSelected(scope: .allDecks))
    #expect(model.rowFailure == nil)
    #expect(model.importedCount == 3)
    #expect(Set(itemsModel.items.map(\.title)) == ["One", "Two", "Three"])
}
