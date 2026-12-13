import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiWidgetContract
import Testing

// The app and its widget extension are separate processes that can briefly run
// different builds after an update. These goldens pin what they exchange.

private let deckID = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!

@Test func widgetContractIdentifiersAreStable() {
    #expect(DueWidgetContract.appGroupSuiteName == "group.com.neoanki2.shared")
    #expect(DueWidgetContract.snapshotKey == "due-widget-snapshot-v1")
    #expect(DueWidgetContract.widgetKind == "NeoAnkiDueWidget")
}

@Test func widgetSnapshotKeepsItsStoredFormat() throws {
    let snapshot = DueWidgetSnapshot(
        totalDueCount: 4,
        nextDueAt: Date(timeIntervalSinceReferenceDate: 700_000_000),
        decks: [DueWidgetDeckSummary(id: deckID, name: "Spanish", dueCount: 4, nextDueAt: nil)],
        updatedAt: Date(timeIntervalSinceReferenceDate: 700_000_060)
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let json = String(decoding: try encoder.encode(snapshot), as: UTF8.self)
    #expect(json == #"{"decks":[{"dueCount":4,"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Spanish"}],"#
        + #""nextDueAt":700000000,"totalDueCount":4,"updatedAt":700000060}"#)
    // A snapshot written by an earlier build still decodes.
    #expect(DueWidgetContract.decode(Data(json.utf8)) == snapshot)
    #expect(DueWidgetContract.decode(try DueWidgetContract.encode(snapshot)) == snapshot)
    #expect(DueWidgetContract.decode(Data("{}".utf8)) == nil)
}

@Test func widgetReadsTheSnapshotTheAppPublishes() throws {
    let suite = "neoanki-widget-contract-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(DueWidgetContract.loadSnapshot(from: defaults) == nil)
    #expect(DueWidgetContract.loadSnapshot(from: nil) == nil)
    let snapshot = DueWidgetSnapshot(totalDueCount: 1, nextDueAt: nil, decks: [])
    defaults.set(try DueWidgetContract.encode(snapshot), forKey: "due-widget-snapshot-v1")
    #expect(DueWidgetContract.loadSnapshot(from: defaults) == snapshot)
}

@Test func widgetLinksOpenTheirDestinations() {
    #expect(DueWidgetContract.studyAllDecksURL.absoluteString == "neoanki2://study?kind=all")
    #expect(DueWidgetContract.deckURL(deckID).absoluteString
        == "neoanki2://scope?kind=deck&id=6F9619FF-8B86-D011-B42D-00C04FC964FF")
    #expect(AppDeepLink(url: DueWidgetContract.studyAllDecksURL) == .study(.allDecks))
    #expect(AppDeepLink(url: DueWidgetContract.deckURL(deckID)) == .scope(.deck(deckID)))
    #expect(AppDeepLink.study(.allDecks).url == DueWidgetContract.studyAllDecksURL)
    #expect(AppDeepLink.scope(.deck(deckID)).url == DueWidgetContract.deckURL(deckID))
}

@Test(arguments: [
    AppDeepLink.item(deckID),
    .scope(.allDecks), .scope(.unassigned), .scope(.deck(deckID)), .scope(.deck(deckID, includeDescendants: false)),
    .study(.allDecks), .study(.unassigned), .study(.deck(deckID)), .study(.deck(deckID, includeDescendants: false)),
])
func deepLinksRoundTrip(link: AppDeepLink) {
    #expect(AppDeepLink(url: link.url) == link)
}

@Test func deepLinksKeepTheirPublishedForm() {
    // Reminders already scheduled on devices carry these strings.
    let id = deckID.uuidString
    #expect(AppDeepLink.study(.allDecks).url.absoluteString == "neoanki2://study?kind=all")
    #expect(AppDeepLink.study(ReminderScope.deck(deckID).deckScope).url.absoluteString
        == "neoanki2://study?kind=deck&id=\(id)")
    #expect(AppDeepLink.item(deckID).url.absoluteString == "neoanki2://item?id=\(id)")
    #expect(AppDeepLink.scope(.unassigned).url.absoluteString == "neoanki2://scope?kind=unassigned")
    #expect(AppDeepLink.scope(.deck(deckID, includeDescendants: false)).url.absoluteString
        == "neoanki2://scope?kind=deck&id=\(id)&descendants=false")
}
