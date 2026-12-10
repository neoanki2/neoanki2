import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

// The attachment check pages through every item record. Pages used to sort
// all items (fields included) and fetch each item's cards with its own query,
// which took about ten seconds on a 17,000-item library.

@Test func itemRecordPagesListEveryItemOnceWithItsCards() async throws {
    let url = TestTemporaryDirectory.url.appendingPathComponent("record-pages-\(UUID())/library.sqlite")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let store = try ItemStore(databaseURL: url)
    try await store.bootstrap()
    let basic = try await store.defaultItemType()
    let start = Date(timeIntervalSince1970: 1_900_000_000)
    var created: [UUID] = []
    for index in 0..<23 {
        let item = Item(itemTypeID: basic.id, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Front \(index)")),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Back \(index)")),
        ])
        // Equal timestamps exercise the identifier tie-break.
        _ = try await store.createItem(item, now: start.addingTimeInterval(Double(index / 2)))
        created.append(item.id)
    }
    var paged: [LibraryItemRecord] = []
    var offset = 0
    while true {
        let page = try await store.itemRecordsPage(offset: offset, limit: 5)
        paged += page
        offset += page.count
        if page.count < 5 { break }
    }
    #expect(paged.count == created.count)
    #expect(Set(paged.map(\.item.id)) == Set(created))
    let ordered = try await store.database.fetchItemsPage(offset: 0, limit: 100).map(\.item.id)
    #expect(paged.map(\.item.id) == ordered)
    for record in paged {
        let cards = try await store.database.fetchCards(for: record.item.id)
        #expect(!record.cardIDs.isEmpty)
        #expect(record.cardIDs == cards.map(\.id).sorted { $0.uuidString < $1.uuidString })
    }
    let usesIndex = try await store.database.itemsPageUsesCreationOrderIndex()
    #expect(usesIndex)
}
