import CryptoKit
import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import SQLite3
import Testing

@testable import NeoAnki2

/// MacStoreProductionReviewJourneyTests.testFreshInstallCreateStudyAndPersistence,
/// headless.
///
/// Walks the review journey through the models the window drives over a real
/// SQLite library that is closed and reopened for each relaunch: a fresh
/// library is empty; a new Basic card is studied, revealed, and graded Easy
/// until the session is done; the card survives the relaunch. Then the image
/// and spoken-response decks are studied, exported (also over an existing
/// file), and the saved response survives another relaunch.
///
/// Not covered headlessly: the signed sandboxed Store build, native open/save
/// panels and file grants, real microphone capture and its consent prompt
/// (a recorded file stands in for the capture), and the Settings window. The
/// UI journey imports its image and voice decks as an authored `.neoanki`
/// bundle, a format the product deliberately no longer imports; this test
/// imports the same decks as a `.neodeck` file through the Import Deck
/// transfer instead. The Local API steps are covered by
/// APIControlModelTests (off until opted in), NeoAnkiAPIServiceTests (health
/// is public, /v1/decks requires authorization), and APIHTTPServerTests (the
/// loopback listener serves and stops).
@Test @MainActor func freshInstallCreateStudyPersistAndTransferJourney() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("neoanki2-store-review-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let databaseURL = root.appendingPathComponent("Library/library.sqlite")
    try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)

    // First launch of a fresh container: the library is empty.
    var launch = try await StoreReviewLaunch(databaseURL: databaseURL)
    #expect(launch.items.items.isEmpty)
    #expect(launch.decks.libraryItemCount == 0, "emptyLibraryState")

    // Add a Basic card, study it, reveal, grade Easy.
    let question = "What does spaced repetition improve?"
    #expect(await launch.items.addItem(fieldSpans: [
        BuiltInItemTypes.frontFieldID: [Span(question)],
        BuiltInItemTypes.backFieldID: [Span("Long-term recall.")],
    ]))
    await launch.items.load()
    #expect(launch.items.items.map(\.title) == [question])
    let study = StudyModel(library: launch.library)
    await study.startSession()
    let card = try #require(study.currentCard, "The new card must be available to study")
    study.performPrimaryAction()
    #expect(study.isAnswerRevealed)
    #expect(answerText(of: card).contains("Long-term recall."))
    await study.grade(.easy)
    #expect(study.isFinished, "studySessionDone")

    // Relaunch: the card persisted.
    launch = try await StoreReviewLaunch(databaseURL: databaseURL)
    #expect(launch.items.items.map(\.title) == [question])

    // Import Deck: the review's image and voice decks arrive as a portable
    // deck written by another library, through the File > Import Deck path.
    let image = try Data(contentsOf: ImportLaunchJourneyLibrary.repositoryFixtures.appendingPathComponent("media/cover.png"))
    let reviewDeck = try await writeStoreReviewDeck(in: root.appendingPathComponent("Authoring"), image: image)
    let importer = PortableDeckTransferModel(library: launch.library)
    let imported = try #require(await importer.importDeck(from: reviewDeck))
    #expect(importer.notice?.title == "Deck Imported")
    #expect(imported.itemCount == 2)
    await launch.decks.load()
    func deckID(_ name: String) throws -> UUID {
        try #require(launch.decks.summaries.first { $0.name == name }).id
    }
    let decks = (root: try deckID("Store Import"), images: try deckID("Images"), voice: try deckID("Voice"))
    #expect(imported.deckIDs.first == decks.root)

    // Study Images: the revealed answer is the imported image with its description.
    let imageStudy = StudyModel(library: launch.library)
    await imageStudy.startSession(scope: .deck(decks.images, name: "Images"))
    let imageCard = try #require(imageStudy.currentCard)
    imageStudy.performPrimaryAction()
    #expect(imageStudy.isAnswerRevealed)
    let shown = try #require(answerMedia(of: imageCard))
    #expect(shown.altText == "Store review cover")
    let mediaStore = try #require(await launch.library.mediaStore())
    #expect(try Data(contentsOf: try await mediaStore.resolve(shown)) == image)
    await imageStudy.grade(.easy)
    #expect(imageStudy.isFinished)

    // Export Store Import to a new file, then over an existing one.
    launch.decks.selectedScope = .deck(decks.root)
    let exported = root.appendingPathComponent("roundtrip.neodeck")
    let transfer = PortableDeckTransferModel(library: launch.library)
    #expect(await transfer.exportDeck(id: decks.root, to: exported))
    #expect(transfer.notice?.title == "Deck Exported")
    try expectStoreExport(at: exported, image: image)
    try Data("Controlled old export for replacement acceptance".utf8).write(to: exported)
    #expect(await transfer.exportDeck(id: decks.root, to: exported))
    #expect(try Data(contentsOf: exported).starts(with: Data("SQLite format 3\0".utf8)),
            "Replacement publishes a complete SQLite deck instead of leaving the old document")
    try expectStoreExport(at: exported, image: image)

    // Study Voice: save a spoken response.
    let voiceStudy = StudyModel(library: launch.library)
    await voiceStudy.startSession(scope: .deck(decks.voice, name: "Voice"))
    let voiceCard = try #require(voiceStudy.currentCard)
    #expect(voiceCard.template.interaction == .audioSubmission)
    let recording = root.appendingPathComponent("response.m4a")
    try Data([0x00, 0x00, 0x00, 0x18] + Array("ftypM4A ".utf8) + Array(repeating: 0, count: 64)).write(to: recording)
    #expect(await voiceStudy.completeAudioSubmission(StudyResponseDraft(
        cardID: voiceCard.id, fileURL: recording, durationMilliseconds: 3_000, capturedAt: .now)))
    #expect(voiceStudy.isFinished)

    // Relaunch: the saved response is listed and plays from library storage.
    launch = try await StoreReviewLaunch(databaseURL: databaseURL)
    let saved = LibraryFeatureFactory(library: launch.library).makeSavedResponses()
    await saved.load()
    let response = try #require(saved.responses.first)
    #expect(response.sourceTitle.contains("Describe what you learned today"))
    #expect(try await saved.audioData(for: response).isEmpty == false)
    #expect(launch.items.items.contains { $0.title == question })
}

/// One app launch: the library opened from its file and the window's models.
@MainActor
private struct StoreReviewLaunch {
    let library: SQLiteLibraryRepository
    let items: ItemsModel
    let decks: DecksModel

    init(databaseURL: URL) async throws {
        library = try SQLiteLibraryRepository(databaseURL: databaseURL)
        try await library.bootstrap()
        items = ItemsModel(library: library, mediaStore: await library.mediaStore())
        decks = DecksModel(library: library)
        await decks.load()
        await items.load()
    }
}

private func answerValues(of card: DueCard) -> [ContentValue] {
    card.template.answer.slots.compactMap { slot in
        guard case let .field(id) = slot.source else { return nil }
        return card.studyItem.value(for: id)
    }
}

private func answerText(of card: DueCard) -> String {
    answerValues(of: card).map { ItemDisplay.plainText(from: $0) }.joined(separator: " ")
}

private func answerMedia(of card: DueCard) -> MediaRef? {
    answerValues(of: card).lazy.compactMap { value -> MediaRef? in
        if case let .media(reference) = value { return reference }
        return nil
    }.first
}

/// Exports `Store Review.neodeck` with the records of the review's deck: a
/// Store Import deck whose Images and Voice subdecks hold an image card and a
/// spoken-response card.
@MainActor
private func writeStoreReviewDeck(in directory: URL, image: Data) async throws -> URL {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let library = try SQLiteLibraryRepository(databaseURL: directory.appendingPathComponent("authoring.sqlite"))
    try await library.bootstrap()
    let prompt = FieldDef(name: "Prompt", type: .text, isRequired: true)
    let picture = FieldDef(name: "Image", type: .image, isRequired: true)
    let imageType = try await library.createItemType(ItemType(name: "Store Image", fields: [prompt, picture], templates: [
        Template(name: "Image", prompt: Side(slots: [Slot(source: .field(prompt.id))]),
                 answer: Side(slots: [Slot(source: .field(picture.id))]), interaction: .reveal,
                 skill: Skill(input: .text, output: .text, operation: .recall)),
    ]))
    let voicePrompt = FieldDef(name: "Prompt", type: .text, isRequired: true)
    let voiceType = try await library.createItemType(ItemType(name: "Store Voice", fields: [voicePrompt], templates: [
        Template(name: "Private Response", prompt: Side(slots: [Slot(source: .field(voicePrompt.id))]),
                 answer: Side(slots: []), interaction: .audioSubmission,
                 skill: Skill(input: .text, output: .audio, operation: .reproduce)),
    ]))
    let root = try await library.createDeck(Deck(name: "Store Import"))
    let images = try await library.createDeck(Deck(name: "Images", parentID: root.id))
    let voice = try await library.createDeck(Deck(name: "Voice", parentID: root.id))
    let cover = try await library.reserveMedia(data: image, kind: .image, altText: "Store review cover", asOf: .now)
    _ = try await library.createItem(Item(itemTypeID: imageType.id, fields: [
        FieldValue(fieldID: prompt.id, value: .text("Sandbox image question")),
        FieldValue(fieldID: picture.id, value: .media(cover.reference)),
    ], deckID: images.id), asOf: .now)
    _ = try await library.createItem(Item(itemTypeID: voiceType.id, fields: [
        FieldValue(fieldID: voicePrompt.id, value: .text("Describe what you learned today")),
    ], deckID: voice.id), asOf: .now)
    let package = directory.appendingPathComponent("Store Review.neodeck")
    try await library.exportPortableDeck(id: root.id, to: package)
    return package
}

/// The export holds both items and the selected image's exact bytes.
private func expectStoreExport(at url: URL, image: Data) throws {
    var database: OpaquePointer?
    guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
        sqlite3_close(database)
        Issue.record("The export is not a readable SQLite deck")
        return
    }
    defer { sqlite3_close(database) }
    func strings(_ sql: String) -> [String] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var values: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            values.append(sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? "")
        }
        return values
    }
    #expect(strings("SELECT count(*) FROM items") == ["2"])
    let expected = SHA256.hash(data: image).map { String(format: "%02x", $0) }.joined()
    #expect(strings("SELECT lower(hex(digest)) FROM media_assets").contains(expected),
            "Export must retain the selected image bytes")
}
