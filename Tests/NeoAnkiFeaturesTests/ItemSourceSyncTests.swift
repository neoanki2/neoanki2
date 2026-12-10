import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
@testable import NeoAnkiCloudSync
import NeoAnkiCore
import Testing

/// Milestone 1 release evidence at the service level: an item created with a
/// source on one device arrives with that source on another, keeps it through
/// an ordinary edit there, and an explicit removal converges back. Time is
/// driven by `SyncContractClock`, so nothing waits on the wall clock.
@MainActor
@Test func itemSourceSyncsSurvivesRemoteEditsAndConvergesWhenRemoved() async throws {
    let root = TestTemporaryDirectory.url.appendingPathComponent("item-source-sync-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let domainTime = Date(timeIntervalSince1970: 1_765_000_000)
    let clock = SyncContractClock(origin: domainTime)
    let cloud = try SyncContractCloud(directory: root.appendingPathComponent("server"))

    struct Device {
        let repository: SQLiteLibraryRepository
        let service: OfflineFirstSyncService
    }
    func makeDevice(_ name: String) throws -> Device {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let repository = try SQLiteLibraryRepository(databaseURL: directory.appendingPathComponent("library.sqlite"))
        let metadata = SyncMetadataStore(directory: directory.appendingPathComponent("sync"))
        let transport = SyncContractTransport(cloud: cloud, deviceID: name, metadata: metadata)
        let service = OfflineFirstSyncService(repository: repository,
            adapter: SQLiteLibrarySyncAdapter(repository: repository), transport: transport, metadataStore: metadata,
            timing: clock.timing(for: name), backupURL: { directory.appendingPathComponent("backup.sqlite") })
        return Device(repository: repository, service: service)
    }

    let mac = try makeDevice("mac")
    let phone = try makeDevice("phone")
    try await mac.repository.bootstrap()
    try await phone.repository.bootstrap()

    let source = ItemSource(
        title: "La fotosíntesis",
        url: URL(string: "https://example.org/es/fotosintesis"),
        excerpt: "Las plantas convierten la luz en energía química.",
        locator: .textQuote(prefix: "En resumen, ", exact: "Las plantas convierten la luz en energía química.", suffix: ""),
        capturedAt: domainTime
    )
    let item = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("convertir")),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("to convert")),
    ], source: source)
    _ = try await mac.repository.createItem(item, asOf: domainTime)

    await mac.service.synchronizeAndWait()
    await phone.service.synchronizeAndWait()
    #expect(try await phone.repository.item(id: item.id)?.item.source == source)

    // The phone edits fields with an editor that does not carry the source.
    let edited = Item(id: item.id, itemTypeID: item.itemTypeID, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("convertir (v.)")),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("to convert")),
    ])
    _ = try await phone.repository.updateItem(edited, asOf: domainTime.addingTimeInterval(60))
    await phone.service.synchronizeAndWait()
    await mac.service.synchronizeAndWait()
    let macCopy = try #require(try await mac.repository.item(id: item.id)?.item)
    #expect(macCopy.fields == edited.fields)
    #expect(macCopy.source == source)

    // Removing the source is explicit and converges back to the phone.
    #expect(try await mac.repository.setItemSource(nil, itemID: item.id, asOf: domainTime.addingTimeInterval(120)))
    await mac.service.synchronizeAndWait()
    await phone.service.synchronizeAndWait()
    #expect(try await phone.repository.item(id: item.id)?.item.source == nil)
    #expect(try await phone.repository.item(id: item.id)?.item.fields == edited.fields)
}
