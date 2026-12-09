import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

private actor MediaRequestRecorder {
    private(set) var requested: [Set<String>] = []
    func record(_ hashes: Set<String>) { requested.append(hashes) }
}

@MainActor
struct MissingMediaCheckModelTests {
    private let png = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!

    private func makeLibrary() async throws -> (SQLiteLibraryRepository, URL, MediaRef, Item) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("missing-media-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let repository = try SQLiteLibraryRepository(databaseURL: directory.appendingPathComponent("library.sqlite"))
        try await repository.bootstrap()
        let type = try ItemTypeStudioDraft.newImageOcclusion().candidateItemType()
        _ = try await repository.createItemType(type)
        let image = try await repository.reserveMedia(data: png, kind: .image, altText: "Heart diagram",
                                                      reservationID: UUID(), asOf: .now).reference
        var content = ImageOcclusionContent(image: image)
        content.addMask(rect: .init(x: 0.1, y: 0.1, width: 0.3, height: 0.2))
        let item = Item(itemTypeID: type.id, fields: [.init(fieldID: type.fields[0].id, value: .imageOcclusion(content))])
        _ = try await repository.createItem(item, asOf: .now)
        // Plain items without attachments must not be reported.
        _ = try await repository.createItem(Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Text only")),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
        ]), asOf: .now)
        return (repository, directory, image, item)
    }

    @Test func presentFilesReportNothingMissing() async throws {
        let (repository, directory, _, _) = try await makeLibrary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = MissingMediaCheckModel(library: repository, availability: { _ in [:] },
                                           request: { SyncMediaRequestReport(unavailable: $0) }, pageSize: 1)
        await model.check()
        #expect(model.phase == .finished)
        #expect(model.entries.isEmpty)
        #expect(model.checkedFileCount == 1)
    }

    @Test func missingFileIsListedAndRequestedFromSync() async throws {
        let (repository, directory, image, item) = try await makeLibrary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try #require(await repository.mediaStore())
        try FileManager.default.removeItem(at: try await store.resolve(image))
        let recorder = MediaRequestRecorder()
        let model = MissingMediaCheckModel(library: repository,
            availability: { hashes in Dictionary(uniqueKeysWithValues: hashes.map { ($0, .notQueued) }) },
            request: { hashes in
                await recorder.record(hashes)
                return SyncMediaRequestReport(queued: hashes)
            }, pageSize: 1)
        await model.check()
        #expect(model.phase == .finished)
        #expect(model.entries.count == 1)
        let entry = try #require(model.entries.first)
        #expect(entry.itemID == item.id)
        #expect(entry.itemTitle == "Heart diagram")
        #expect(entry.kind == .image)
        #expect(entry.availability == .notQueued)
        #expect(model.requestableHashes == [image.assetHash])

        await model.requestAll()
        #expect(await recorder.requested == [[image.assetHash]])
        #expect(model.entries.first?.availability == .pendingDownload)
        #expect(model.requestMessage == "1 file is downloading from iCloud.")
        #expect(model.requestableHashes.isEmpty)
    }

    @Test func filesMissingFromICloudExplainTheNextStep() async throws {
        let (repository, directory, image, _) = try await makeLibrary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try #require(await repository.mediaStore())
        try FileManager.default.removeItem(at: try await store.resolve(image))
        let model = MissingMediaCheckModel(library: repository,
            availability: { hashes in Dictionary(uniqueKeysWithValues: hashes.map { ($0, .notQueued) }) },
            request: { SyncMediaRequestReport(notInCloud: $0) })
        await model.check()
        await model.requestFile(hash: image.assetHash)
        #expect(model.entries.first?.availability == .notInCloud)
        #expect(model.requestMessage?.contains("Open the device that added it") == true)
    }
}
