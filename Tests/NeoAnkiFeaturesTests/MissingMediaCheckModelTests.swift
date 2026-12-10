import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
@testable import NeoAnkiFeatures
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
        let directory = TestTemporaryDirectory.url.appendingPathComponent("missing-media-\(UUID().uuidString)")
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

    /// The attachment-only scan with a directory listing reports the same
    /// entries, in the same order, as resolving every reference of every item.
    @Test func attachmentScanMatchesResolvingEveryItemRecord() async throws {
        let (repository, directory, _, _) = try await makeLibrary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try #require(await repository.mediaStore())
        let caption = FieldDef(name: "Caption", type: .text, isRequired: true)
        let picture = FieldDef(name: "Picture", type: .image)
        let type = try await repository.createItemType(ItemType(name: "Picture", fields: [caption, picture], templates: [
            Template(name: "Recall", prompt: Side(slots: [.init(source: .field(caption.id))]),
                     answer: Side(slots: [.init(source: .field(picture.id))]),
                     interaction: .reveal, skill: Skill(input: .text, output: .image, operation: .recall)),
        ]))
        var removed = 0
        for index in 0..<25 {
            let ref = try await repository.reserveMedia(data: png + Data([UInt8(index)]), kind: .image,
                altText: nil, reservationID: UUID(), asOf: .now).reference
            _ = try await repository.createItem(Item(itemTypeID: type.id, fields: [
                .init(fieldID: caption.id, value: .text("Picture \(index)")),
                .init(fieldID: picture.id, value: .media(ref)),
            ]), asOf: .now.addingTimeInterval(Double(index)))
            if index % 3 == 0 {
                try FileManager.default.removeItem(at: try await store.resolve(ref))
                removed += 1
            }
        }
        var expected: [MissingMediaEntry] = []
        var references = 0
        for record in try await repository.itemRecordsPage(offset: 0, limit: 1_000) {
            for field in record.item.fields {
                guard let ref = field.value.mediaReference else { continue }
                references += 1
                if (try? await store.resolve(ref)) == nil {
                    expected.append(MissingMediaEntry(itemID: record.item.id,
                        itemTitle: MissingMediaCheckModel.title(for: record.item), kind: ref.kind,
                        assetHash: ref.assetHash, availability: .syncUnavailable))
                }
            }
        }
        let model = MissingMediaCheckModel(library: repository, availability: { _ in [:] },
                                           request: { SyncMediaRequestReport(unavailable: $0) }, pageSize: 4)
        await model.check()
        #expect(model.phase == .finished)
        #expect(model.entries == expected)
        #expect(model.entries.count == removed)
        #expect(model.checkedFileCount == references)
    }
}
