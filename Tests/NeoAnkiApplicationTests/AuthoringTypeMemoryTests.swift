import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Testing

/// The add flow on Mac and iOS reopens on the type last used for a deck.
@Suite struct AuthoringTypeMemoryTests {
    private let libraryID = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!
    private let deckID = UUID(uuidString: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE")!

    private func choices(_ types: [ItemType], default defaultID: UUID? = nil) -> AuthoringItemTypes {
        AuthoringItemTypes(deckID: deckID, sourceDeckID: deckID, itemTypes: types,
                           defaultItemTypeID: defaultID, usesSharedFallback: false)
    }

    private func isolatedDefaults() throws -> (UserDefaults, String) {
        let suite = "neoanki2-authoring-type-\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suite)), suite)
    }

    @Test func keysAreScopedToLibraryAndDeckWithASharedUnassignedSlot() {
        #expect(AuthoringTypeMemory.key(libraryID: libraryID, deckID: deckID)
            == "authoring.type.11111111-2222-4333-8444-555555555555.AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE")
        #expect(AuthoringTypeMemory.key(libraryID: libraryID, deckID: nil)
            == "authoring.type.11111111-2222-4333-8444-555555555555.unassigned")
    }

    @Test func aRememberedTypeTheDeckStillOffersWins() {
        let offered = choices([BuiltInItemTypes.basic, BuiltInItemTypes.cloze], default: BuiltInItemTypes.basicID)
        #expect(AuthoringTypeMemory.resolve(remembered: BuiltInItemTypes.clozeID, choices: offered) == BuiltInItemTypes.clozeID)
    }

    @Test func aTypeTheDeckNoLongerOffersFallsBackToTheAutomaticType() {
        let withDefault = choices([BuiltInItemTypes.basic, BuiltInItemTypes.cloze], default: BuiltInItemTypes.clozeID)
        #expect(AuthoringTypeMemory.resolve(remembered: UUID(), choices: withDefault) == BuiltInItemTypes.clozeID)
        #expect(AuthoringTypeMemory.resolve(remembered: nil, choices: withDefault) == BuiltInItemTypes.clozeID)

        let single = choices([BuiltInItemTypes.basic])
        #expect(AuthoringTypeMemory.resolve(remembered: BuiltInItemTypes.clozeID, choices: single) == BuiltInItemTypes.basicID)

        let ambiguous = choices([BuiltInItemTypes.basic, BuiltInItemTypes.cloze])
        #expect(AuthoringTypeMemory.resolve(remembered: nil, choices: ambiguous) == nil,
                "an ambiguous deck policy leaves the selection empty")
        #expect(AuthoringTypeMemory.resolve(remembered: nil, choices: choices([])) == nil)
    }

    @Test func rememberingStoresTheTypeUnderTheDeckKey() throws {
        let (defaults, suite) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = AuthoringTypeMemory(defaults: defaults)
        let offered = choices([BuiltInItemTypes.basic, BuiltInItemTypes.cloze])

        #expect(memory.rememberedTypeID(libraryID: libraryID, deckID: deckID) == nil)
        memory.remember(BuiltInItemTypes.clozeID, libraryID: libraryID, deckID: deckID)
        #expect(defaults.string(forKey: AuthoringTypeMemory.key(libraryID: libraryID, deckID: deckID))
            == BuiltInItemTypes.clozeID.uuidString)
        #expect(memory.selection(libraryID: libraryID, deckID: deckID, choices: offered) == BuiltInItemTypes.clozeID)
        #expect(memory.selection(libraryID: libraryID, deckID: nil, choices: offered) == nil,
                "another deck keeps its own memory")
        #expect(memory.selection(libraryID: UUID(), deckID: deckID, choices: offered) == nil,
                "another library keeps its own memory")
    }

    @Test func unreadableStoredValuesAreIgnored() throws {
        let (defaults, suite) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("not-a-uuid", forKey: AuthoringTypeMemory.key(libraryID: libraryID, deckID: nil))
        let memory = AuthoringTypeMemory(defaults: defaults)
        #expect(memory.rememberedTypeID(libraryID: libraryID, deckID: nil) == nil)
        #expect(memory.selection(libraryID: libraryID, deckID: nil, choices: choices([BuiltInItemTypes.basic]))
            == BuiltInItemTypes.basicID)
    }
}
