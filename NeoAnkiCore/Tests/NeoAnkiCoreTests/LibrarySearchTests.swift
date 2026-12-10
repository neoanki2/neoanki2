import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

@Suite struct LibrarySearchQueryTests {
    @Test func parsesFieldsPhrasesAndNegation() {
        let query = LibrarySearchQuery(parsing: #"  bonjour "good morning" tag:french -tag:hard type:"Basic (reversed)" deck:"Languages::French" is:due -is:suspended -"false friend" "#)
        #expect(query.clauses == [
            .init(.text("bonjour")),
            .init(.text("good morning")),
            .init(.tag("french")),
            .init(.tag("hard"), isNegated: true),
            .init(.itemType("Basic (reversed)")),
            .init(.deck("Languages::French")),
            .init(.state(.due)),
            .init(.state(.suspended), isNegated: true),
            .init(.text("false friend"), isNegated: true),
        ])
        #expect(query.textClauses.count == 3)
        #expect(query.filterClauses.count == 6)
    }

    @Test func unknownKeysAndStatesStayText() {
        let query = LibrarySearchQuery(parsing: "10:30 is:later http://example.com/a TAG:Verb - lone")
        #expect(query.clauses == [
            .init(.text("10:30")),
            .init(.text("is:later")),
            .init(.text("http://example.com/a")),
            .init(.tag("Verb")),
            .init(.text("lone")),
        ])
    }

    @Test func serializationRoundTrips() {
        let source = #"word "two words" -tag:x type:"Basic (reversed)" deck:Spanish is:new "tag:literal""#
        let query = LibrarySearchQuery(parsing: source)
        #expect(LibrarySearchQuery(parsing: query.text) == query)
        #expect(query.text == #"word "two words" -tag:x type:"Basic (reversed)" deck:Spanish is:new "tag:literal""#)
    }

    @Test func addingReplacesTheSameTermAndRemovingDropsIt() {
        var query = LibrarySearchQuery(parsing: "hello tag:Verb")
        query = query.adding(.init(.tag("verb"), isNegated: true))
        #expect(query.text == "hello -tag:verb")
        query = query.adding(.init(.state(.new)))
        #expect(query.text == "hello -tag:verb is:new")
        query = query.removing(.init(.tag("verb"), isNegated: true))
        #expect(query.text == "hello is:new")
        #expect(LibrarySearchQuery(parsing: "").isEmpty)
    }

    @Test func normalizationFoldsCaseDiacriticsWidthAndSpace() {
        #expect(LibrarySearchNormalization.normalize("  Ça\n  VA   Ｂｉｅｎ ") == "ca va bien")
    }
}

@Suite struct LibrarySearchMatcherTests {
    private let deckA = UUID()
    private let deckB = UUID()

    private func row(_ title: String, subtitle: String = "", type: String = "Basic", deck: UUID? = nil,
                     tags: [String] = [], phase: Phase? = .new, due: Date? = .distantPast,
                     suspended: Int = 0) -> SavedItemSummary {
        SavedItemSummary(id: UUID(), itemTypeID: UUID(), itemTypeName: type, title: title, subtitle: subtitle,
                         cardCount: 1, deckID: deck, createdAt: .distantPast,
                         schedule: ItemScheduleSummary(dueAt: due, phase: phase, lapses: 0, suspendedCardCount: suspended),
                         tags: tags)
    }

    @Test func structuredClausesFilterRowsAndTextFallsBackToVisibleColumns() {
        let rows = [
            row("Gato", subtitle: "Cat", deck: deckA, tags: ["lang::spanish::nouns"]),
            row("Perro", subtitle: "Dog", type: "Vocabulary", deck: deckB, tags: ["lang::spanish"]),
            row("Chat", subtitle: "Cat", deck: nil, tags: ["language"], suspended: 1),
        ]
        func titles(_ text: String, _ resolution: LibrarySearchResolution = .unresolved) -> [String] {
            ItemBrowsing.filter(rows, query: LibrarySearchQuery(parsing: text), resolution: resolution).map(\.title)
        }
        #expect(titles("tag:lang") == ["Gato", "Perro"])
        #expect(titles("tag:LANG::Spanish::Nouns") == ["Gato"])
        #expect(titles("-tag:lang") == ["Chat"])
        #expect(titles("type:vocabulary") == ["Perro"])
        #expect(titles("cat -chat") == ["Gato"])
        #expect(titles("is:suspended") == ["Chat"])
        #expect(titles("deck:Spanish") == [])
        let resolved = LibrarySearchResolution(deckIDs: ["spanish": [deckA]])
        #expect(titles("deck:Spanish", resolved) == ["Gato"])
        #expect(titles("-deck:Spanish", resolved) == ["Perro", "Chat"])
    }

    @Test func resolvedTextAndStatesReplaceRowApproximations() {
        let rows = [row("One"), row("Two"), row("Three")]
        let resolution = LibrarySearchResolution(textMatches: [rows[1].id, rows[2].id],
                                                 stateMatches: [.learning: [rows[2].id]])
        let matched = ItemBrowsing.filter(rows, query: LibrarySearchQuery(parsing: "anything is:learning"),
                                          resolution: resolution)
        #expect(matched.map(\.title) == ["Three"])
    }
}

@Suite struct ItemSearchIndexEntryTests {
    private let basic = BuiltInItemTypes.basic

    private func item(_ front: ContentValue, _ back: ContentValue = .text("Back"), type: UUID = BuiltInItemTypes.basicID) -> Item {
        Item(itemTypeID: type, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: front),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: back),
        ])
    }

    @Test func fingerprintIgnoresCaseDiacriticsSpacingAndFieldOrder() {
        let original = item(.text("Café  au lait"), .text("Coffee"))
        var reordered = item(.text("cafe au LAIT"), .text(" coffee "))
        reordered.fields.reverse()
        #expect(ItemSearchIndexEntry.fingerprint(of: original) == ItemSearchIndexEntry.fingerprint(of: reordered))
        #expect(ItemSearchIndexEntry.fingerprint(of: original) != ItemSearchIndexEntry.fingerprint(of: item(.text("Café au lait"), .text("Tea"))))
        #expect(ItemSearchIndexEntry.fingerprint(of: original)
            != ItemSearchIndexEntry.fingerprint(of: item(.text("Café au lait"), .text("Coffee"), type: UUID())))
        #expect(ItemSearchIndexEntry.fingerprint(of: item(.empty, .text(" "))) == nil)
    }

    @Test func mediaComparesByAssetNotDescription() {
        let first = MediaRef(kind: .image, assetHash: String(repeating: "a", count: 64), fileExtension: "png", altText: "Map")
        let second = MediaRef(kind: .image, assetHash: String(repeating: "b", count: 64), fileExtension: "png", altText: "Map")
        #expect(ItemSearchIndexEntry.fingerprint(of: item(.media(first))) != ItemSearchIndexEntry.fingerprint(of: item(.media(second))))
        let entry = ItemSearchIndexEntry(item: item(.media(first)), itemType: basic)
        #expect(entry.searchText.contains("map"))
    }

    @Test func searchTextCoversEveryFieldAndFirstFieldKeyUsesThePrompt() {
        let entry = ItemSearchIndexEntry(item: item(.text("Ünïcode Front"), .cloze("Paris is the capital", blanks: [.init(group: 1, start: 0, length: 5)])), itemType: basic)
        #expect(entry.searchText == "basic\nunicode front\nparis is the capital")
        #expect(entry.firstFieldKey == "unicode front")
        #expect(ItemSearchIndexEntry(item: item(.empty), itemType: basic).firstFieldKey == nil)
    }
}

private struct SearchFixture {
    let directory: URL
    let store: ItemStore

    init() async throws {
        directory = TestTemporaryDirectory.url.appendingPathComponent("library-search-\(UUID())")
        store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
        try await store.bootstrap()
    }
    func cleanup() { try? FileManager.default.removeItem(at: directory) }

    @discardableResult
    func add(_ front: String, _ back: String = "Answer", tags: [String] = [], deckID: UUID? = nil) async throws -> Item {
        let item = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text(front)),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text(back)),
        ], tags: tags, deckID: deckID)
        _ = try await store.createItem(item)
        return item
    }

    func search(_ text: String, asOf now: Date = .now) async throws -> [String] {
        let query = LibrarySearchQuery(parsing: text)
        let rows = try await store.listItems()
        let resolution = try await store.resolveSearch(query, asOf: now)
        return ItemBrowsing.filter(rows, query: query, resolution: resolution, asOf: now).map(\.title)
    }
}

@Suite struct LibrarySearchStoreTests {
    @Test func textSearchReadsEveryFieldThroughTheIndex() async throws {
        let f = try await SearchFixture()
        defer { f.cleanup() }
        try await f.add("Capital of France", "Pàris")
        try await f.add("Capital of Japan", "Tokyo")
        #expect(try await f.search("paris") == ["Capital of France"])
        #expect(try await f.search("capital -tokyo") == ["Capital of France"])
        #expect(try await f.search(#""of japan""#) == ["Capital of Japan"])
        #expect(try await f.search("basic").count == 2)
    }

    @Test func indexFollowsEditsDeletesAndTypeChanges() async throws {
        let f = try await SearchFixture()
        defer { f.cleanup() }
        var item = try await f.add("Original", "First")
        item.fields[1] = .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Revised"))
        _ = try await f.store.updateItem(item)
        #expect(try await f.search("first").isEmpty)
        #expect(try await f.search("revised") == ["Original"])
        _ = try await f.store.deleteItem(id: item.id)
        #expect(try await f.search("original").isEmpty)
    }

    @Test func deckClausesIncludeSubdecksAndPaths() async throws {
        let f = try await SearchFixture()
        defer { f.cleanup() }
        let parent = try await f.store.createDeck(Deck(name: "Languages"))
        let child = try await f.store.createDeck(Deck(name: "Français", parentID: parent.id))
        try await f.add("Parent item", deckID: parent.id)
        try await f.add("Child item", deckID: child.id)
        try await f.add("Loose item")
        #expect(try await f.search("deck:languages") == ["Parent item", "Child item"])
        #expect(try await f.search(#"deck:"Languages::Francais""#) == ["Child item"])
        #expect(try await f.search("-deck:francais") == ["Parent item", "Loose item"])
    }

    @Test func stateClausesUseEveryCard() async throws {
        let f = try await SearchFixture()
        defer { f.cleanup() }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let fresh = try await f.add("Fresh")
        let learning = try await f.add("Learning")
        let suspended = try await f.add("Suspended")
        let cards = try await f.store.cards()
        let learningCard = try #require(cards.first { $0.itemID == learning.id })
        _ = try await f.store.submitReview(cardID: learningCard.id, rating: .again, now: start)
        _ = try await f.store.setItemsSuspended([suspended.id], isSuspended: true)
        let later = start.addingTimeInterval(86_400 * 30)
        #expect(try await f.search("is:new", asOf: later) == ["Fresh"])
        #expect(try await f.search("is:learning", asOf: later) == ["Learning"])
        #expect(try await f.search("is:due", asOf: later) == ["Learning"])
        #expect(try await f.search("is:suspended", asOf: later) == ["Suspended"])
        #expect(try await f.search("-is:suspended -is:new", asOf: later) == ["Learning"])
        _ = fresh
    }

    @Test func duplicatesUseIndexedFingerprintsAndFirstFieldKeys() async throws {
        let f = try await SearchFixture()
        defer { f.cleanup() }
        let original = try await f.add("Bonjour", "Hello")
        let same = try await f.add("bonjour ", "HELLO")
        let samePrompt = try await f.add("BONJOUR", "Good day")
        try await f.add("Salut", "Hi")

        #expect(try await f.store.duplicateItemIDs(of: original.id)
            == [same.id].sorted { $0.uuidString.lowercased() < $1.uuidString.lowercased() })

        let draft = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Bonjóur")),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Hello")),
        ])
        let matches = try await f.store.possibleDuplicates(of: draft)
        #expect(Set(matches.map(\.id)) == [original.id, same.id, samePrompt.id])
        #expect(matches.prefix(2).allSatisfy { $0.hasSameContent })
        #expect(matches.last?.id == samePrompt.id)
        #expect(matches.last?.hasSameContent == false)
        // An edited item never reports itself.
        #expect(try await f.store.possibleDuplicates(of: original).map(\.id).contains(original.id) == false)
    }

    @Test func importCanSkipRowsThatAlreadyExist() async throws {
        let f = try await SearchFixture()
        defer { f.cleanup() }
        let existing = try await f.add("Bonjour", "Hello")
        let file = Data(#"{"itemType":"Basic","rows":[{"Front":"bonjour","Back":"hello"},{"Front":"Merci","Back":"Thanks"}]}"#.utf8)

        let skipped = try await f.store.importItemOutcome(from: file, adapter: JSONImportAdapter(),
                                                    context: ImportContext(skipsExistingItems: true),
                                                    collectingRowIssues: true)
        #expect(skipped.imported.map(\.title) == ["Merci"])
        #expect(skipped.skippedRows == [ImportSkippedRow(row: 1, existingItemID: existing.id)])

        let again = try await f.store.importItemOutcome(from: file, adapter: JSONImportAdapter(),
                                                  context: ImportContext(skipsExistingItems: true))
        #expect(again.imported.isEmpty)
        #expect(again.skippedRows.map(\.row) == [1, 2])

        let unskipped = try await f.store.importItemSummaries(from: file, adapter: JSONImportAdapter())
        #expect(unskipped.count == 2)
        #expect(try await f.store.listItems().count == 4)
    }

    @Test func upgradeBackfillsTheIndexForExistingItems() async throws {
        let f = try await SearchFixture()
        defer { f.cleanup() }
        try await f.add("Legacy", "Content")
        try await f.store.database.execute("DROP TABLE item_search_index;")
        try await f.store.database.execute("UPDATE schema_version SET version = 39;")
        let reopened = try ItemStore(databaseURL: f.directory.appendingPathComponent("library.sqlite"))
        try await reopened.bootstrap()
        let query = LibrarySearchQuery(parsing: "content")
        let resolution = try await reopened.resolveSearch(query)
        #expect(resolution.textMatches?.count == 1)
    }
}
