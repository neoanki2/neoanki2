import Foundation
import NeoAnkiTestSupport
import SQLite3
import Testing
@testable import NeoAnkiCore

// Library attachment formats that portable version 10 could not carry (TIFF,
// HEIC, CAF, AAC, M4V) made a whole-deck export fail. Version 11 carries them.

private func mediaFormatDirectory() throws -> URL {
    let url = TestTemporaryDirectory.url
        .appendingPathComponent("portable-media-format-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func mediaFormatStore(in directory: URL, name: String) async throws -> ItemStore {
    let root = directory.appendingPathComponent(name, isDirectory: true)
    let store = try ItemStore(databaseURL: root.appendingPathComponent("library.sqlite"),
                              mediaStore: try MediaStore(rootDirectory: root))
    try await store.bootstrap()
    return store
}

private func portableUserVersion(of url: URL) throws -> Int32 {
    var handle: OpaquePointer?
    guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle else {
        throw PortableDeckError.ioFailure("open")
    }
    defer { sqlite3_close(handle) }
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, "PRAGMA user_version;", -1, &statement, nil) == SQLITE_OK else {
        throw PortableDeckError.ioFailure("prepare")
    }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { throw PortableDeckError.ioFailure("step") }
    return sqlite3_column_int(statement, 0)
}

private func mediaDeck(
    in directory: URL, name: String, data: Data, kind: MediaKind, fileExtension: String
) async throws -> (ItemStore, Deck, MediaRef) {
    let source = try await mediaFormatStore(in: directory, name: name)
    let deck = try await source.createDeck(Deck(name: "Media \(fileExtension)"))
    let caption = FieldDef(name: "Caption", type: .text, isRequired: true)
    let attachment = FieldDef(name: "Attachment", type: kind == .audio ? .audio : .image, isRequired: true)
    let type = ItemType(
        name: "Attachment \(fileExtension)",
        fields: [caption, attachment],
        templates: [
            Template(
                name: "Attachment",
                prompt: Side(slots: [.init(source: .field(caption.id))]),
                answer: Side(slots: [.init(source: .field(attachment.id))]),
                interaction: .reveal,
                skill: Skill(input: .text, output: kind == .audio ? .audio : .image, operation: .recall)
            ),
        ]
    )
    _ = try await source.createItemType(type)
    let ref = try await source.media!.ingest(data: data, kind: kind, fileExtension: fileExtension)
    _ = try await source.createItem(Item(
        itemTypeID: type.id,
        fields: [
            FieldValue(fieldID: caption.id, value: .text("with \(fileExtension)")),
            FieldValue(fieldID: attachment.id, value: .media(ref)),
        ],
        deckID: deck.id
    ))
    return (source, deck, ref)
}

@Test func portableDeckExportsLibraryOnlyMediaFormatsAsVersionEleven() async throws {
    let directory = try mediaFormatDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let samples: [(String, MediaKind, Data)] = [
        ("tiff", .image, Data([0x49, 0x49, 0x2A, 0x00]) + Data(repeating: 0x11, count: 64)),
        ("heic", .image, Data([0, 0, 0, 0x18]) + Data("ftypheic".utf8) + Data(repeating: 0, count: 64)),
        ("caf", .audio, Data("caff".utf8) + Data(repeating: 0x01, count: 64)),
    ]
    for (fileExtension, kind, data) in samples {
        let (source, deck, ref) = try await mediaDeck(
            in: directory, name: "source-\(fileExtension)", data: data, kind: kind, fileExtension: fileExtension)
        let file = directory.appendingPathComponent("\(fileExtension).neodeck")
        try await PortableDeck.export(deckID: deck.id, from: source, to: file)
        #expect(try portableUserVersion(of: file) == 11)
        let destination = try await mediaFormatStore(in: directory, name: "destination-\(fileExtension)")
        let result = try await PortableDeck.importDeck(from: file, into: destination)
        #expect(result.itemCount == 1)
        let asset = try #require(try await destination.mediaAsset(hash: ref.assetHash))
        #expect(asset.byteSize == data.count)
        #expect(asset.fileExtension == fileExtension)
    }
}

@Test func portableDeckKeepsVersionNineForPreviouslySupportedMedia() async throws {
    let directory = try mediaFormatDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0x41, count: 64)
    let (source, deck, _) = try await mediaDeck(
        in: directory, name: "png-source", data: png, kind: .image, fileExtension: "png")
    let file = directory.appendingPathComponent("png.neodeck")
    try await PortableDeck.export(deckID: deck.id, from: source, to: file)
    #expect(try portableUserVersion(of: file) == 9)
}

/// A file older than version 11 must not carry a version-11 media format.
@Test func portableDeckRejectsVersionElevenMediaInAnOlderVersion() async throws {
    let directory = try mediaFormatDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tiff = Data([0x4D, 0x4D, 0x00, 0x2A]) + Data(repeating: 0x22, count: 64)
    let (source, deck, _) = try await mediaDeck(
        in: directory, name: "tiff-source", data: tiff, kind: .image, fileExtension: "tiff")
    let file = directory.appendingPathComponent("tiff.neodeck")
    try await PortableDeck.export(deckID: deck.id, from: source, to: file)
    var handle: OpaquePointer?
    #expect(sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
    for sql in ["PRAGMA ignore_check_constraints = ON;", "UPDATE manifest SET format_version = 10;",
                "PRAGMA user_version = 10;"] {
        #expect(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
    }
    sqlite3_close(handle)
    let destination = try await mediaFormatStore(in: directory, name: "tiff-destination")
    await #expect(throws: PortableDeckError.invalidPackage("Media metadata is invalid.")) {
        _ = try await PortableDeck.importDeck(from: file, into: destination)
    }
}
