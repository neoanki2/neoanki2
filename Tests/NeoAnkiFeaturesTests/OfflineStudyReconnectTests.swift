import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
@testable import NeoAnkiCloudSync
import NeoAnkiCore
import Testing

/// Milestone 0 release journey at the service level: a device studies while
/// iCloud is unreachable, keeps every review locally, and delivers them
/// unchanged to another device once the connection returns. Time is driven by
/// `SyncContractClock`, so retry backoff never waits on the wall clock.
@MainActor
@Test func offlineStudyIsKeptLocallyAndConvergesAfterReconnect() async throws {
    let root = TestTemporaryDirectory.url.appendingPathComponent("offline-study-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let domainTime = Date(timeIntervalSince1970: 1_760_000_000)
    let clock = SyncContractClock(origin: domainTime)
    let cloud = try SyncContractCloud(directory: root.appendingPathComponent("server"))

    struct Device {
        let repository: SQLiteLibraryRepository
        let metadata: SyncMetadataStore
        let transport: SyncContractTransport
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
        return Device(repository: repository, metadata: metadata, transport: transport, service: service)
    }

    let phone = try makeDevice("phone")
    let mac = try makeDevice("mac")
    try await phone.repository.bootstrap()
    try await mac.repository.bootstrap()
    for index in 0..<4 {
        _ = try await phone.repository.createItem(Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Offline prompt \(index)")),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Offline answer \(index)")),
        ]), asOf: domainTime.addingTimeInterval(-60))
    }
    await phone.service.synchronizeAndWait()
    await mac.service.synchronizeAndWait()
    let cards = try await phone.repository.cards().sorted { $0.id.uuidString < $1.id.uuidString }
    #expect(Set(try await mac.repository.cards().map(\.id)) == Set(cards.map(\.id)))
    #expect(try await mac.repository.dueCards(scope: .allDecks, asOf: domainTime).count == cards.count)

    // Connection lost: the phone studies two cards.
    await phone.transport.setOnline(false)
    var reviews: [UUID: SynchronizedReviewRecord] = [:]
    for (offset, card) in cards.prefix(2).enumerated() {
        let review = try await phone.repository.submitReview(cardID: card.id, rating: offset == 0 ? .good : .easy,
            asOf: domainTime, durationMilliseconds: 1_000 + offset)
        reviews[review.reviewLogID] = try await phone.repository.synchronizedReviewRecord(id: review.reviewLogID)
    }
    await phone.service.synchronizeAndWait()
    #expect(await phone.service.status() == .offline)
    #expect(await phone.service.issues().isEmpty, "Being offline is not a problem the learner must resolve")
    let phoneDue = Set(try await phone.repository.dueCards(scope: .allDecks, asOf: domainTime).map(\.id))
    #expect(phoneDue == Set(cards.dropFirst(2).map(\.id)))
    for id in reviews.keys {
        #expect(try await phone.repository.synchronizedReviewRecord(id: id) == reviews[id])
    }
    await mac.service.synchronizeAndWait()
    #expect(try await mac.repository.dueCards(scope: .allDecks, asOf: domainTime).count == cards.count,
            "Offline reviews cannot reach another device before reconnecting")

    // Connection restored: once any backoff deadline passes, the queued work
    // uploads and the other device converges on the same reviews and schedule.
    await phone.transport.setOnline(true)
    clock.advance(by: .seconds(3_600))
    await phone.service.synchronizeAndWait()
    await mac.service.synchronizeAndWait()
    let phoneMetadata = try await phone.metadata.load()
    #expect((phoneMetadata.pendingOutbound ?? []).isEmpty)
    #expect(phoneMetadata.issues.isEmpty)
    #expect(Set(try await mac.repository.dueCards(scope: .allDecks, asOf: domainTime).map(\.id)) == phoneDue)
    for (id, record) in reviews {
        #expect(try await mac.repository.synchronizedReviewRecord(id: id) == record)
    }
    let phoneCards = Dictionary(uniqueKeysWithValues: try await phone.repository.cards().map { ($0.id, $0) })
    let macCards = Dictionary(uniqueKeysWithValues: try await mac.repository.cards().map { ($0.id, $0) })
    #expect(macCards == phoneCards)
    #expect(await phone.service.issues().isEmpty)
    #expect(await mac.service.issues().isEmpty)
}
