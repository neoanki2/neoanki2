import Foundation
import NeoAnkiApplication
@testable import NeoAnkiCloudSync
import NeoAnkiCore
import Testing

/// Milestone 1 release evidence for the whole chain: an item saved with a source
/// (as Mine sentence saves one) keeps it through review and sync to a second
/// device, and through a review and an ordinary edit there that sync back. Time
/// is driven by `SyncContractClock`, so nothing waits on the wall clock.
@MainActor
@Test func sourcedItemKeepsItsSourceThroughReviewAndSyncInBothDirections() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("item-source-review-sync-\(UUID().uuidString)")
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

    // 1. The Mac saves an item with a full source, as a local API client does.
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

    // 2. The Mac reviews the item's card.
    let macCards = try await mac.repository.cards().filter { $0.itemID == item.id }
    let card = try #require(macCards.first)
    #expect(macCards.count == 1)
    let macReview = try await mac.repository.submitReview(cardID: card.id, rating: .good,
        asOf: domainTime.addingTimeInterval(30), durationMilliseconds: 1_200)
    let macReviewRecord = try await mac.repository.synchronizedReviewRecord(id: macReview.reviewLogID)
    #expect(try await mac.repository.item(id: item.id)?.item.source == source)

    // 3. Mac -> cloud -> phone.
    await mac.service.synchronizeAndWait()
    await phone.service.synchronizeAndWait()

    // 4. The phone has the identical source and the Mac's review.
    let phoneCopy = try #require(try await phone.repository.item(id: item.id)?.item)
    #expect(phoneCopy.source == source)
    #expect(phoneCopy.fields == item.fields)
    #expect(try await phone.repository.synchronizedReviewRecord(id: macReview.reviewLogID) == macReviewRecord)
    let phoneCard = try await phone.repository.card(id: card.id)
    #expect(phoneCard == (try await mac.repository.card(id: card.id)))
    #expect(phoneCard.memory.reps == 1)
    #expect(phoneCard.memory.lastReview == domainTime.addingTimeInterval(30))

    // 5. The phone edits fields with an editor that does not carry the source,
    //    reviews again, and syncs back to the Mac.
    let edited = Item(id: item.id, itemTypeID: item.itemTypeID, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("convertir (v.)")),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("to convert")),
    ])
    _ = try await phone.repository.updateItem(edited, asOf: domainTime.addingTimeInterval(60))
    #expect(try await phone.repository.item(id: item.id)?.item.source == source)
    let secondReviewTime = domainTime.addingTimeInterval(2 * 86_400)
    let phoneReview = try await phone.repository.submitReview(cardID: card.id, rating: .good,
        asOf: secondReviewTime, durationMilliseconds: 900)
    let phoneReviewRecord = try await phone.repository.synchronizedReviewRecord(id: phoneReview.reviewLogID)
    await phone.service.synchronizeAndWait()
    await mac.service.synchronizeAndWait()

    let macCopy = try #require(try await mac.repository.item(id: item.id)?.item)
    #expect(macCopy.source == source)
    #expect(macCopy.fields == edited.fields)
    #expect(try await mac.repository.synchronizedReviewRecord(id: macReview.reviewLogID) == macReviewRecord)
    #expect(try await mac.repository.synchronizedReviewRecord(id: phoneReview.reviewLogID) == phoneReviewRecord)
    let macCardAfter = try await mac.repository.card(id: card.id)
    #expect(macCardAfter == (try await phone.repository.card(id: card.id)))
    #expect(macCardAfter.memory.reps == 2)
    #expect(macCardAfter.memory.lastReview == secondReviewTime)
    #expect(await mac.service.issues().isEmpty)
    #expect(await phone.service.issues().isEmpty)
}
