import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

private func generatedTestStore() async throws -> (store: ItemStore, directory: URL) {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("generated-deck-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    return (store, directory)
}

private func studyDefinition(id: String = "Study", name: String = "Generated Study",
                             fitStudyArea: Bool = false) -> GeneratedDeckDraft.Definition {
    .init(id: id, name: name, fields: [.init(id: "front", name: "Front"), .init(id: "back", name: "Back")],
          templates: [.init(
              name: "Forward", layout: .focus,
              components: [
                  .init(region: .primary, purpose: .question, field: "front"),
                  .init(region: .secondary, purpose: .expectedAnswer, field: "back", reveal: .hiddenUntilAnswer),
              ],
              interaction: .reveal, skill: Skill(input: .text, output: .text, operation: .recall),
              fitStudyArea: fitStudyArea
          )])
}

private func studyDraft(items: [GeneratedDeckDraft.TextItem] = [.init(fields: ["front": "Question", "back": "Answer"])],
                        fitStudyArea: Bool = false) -> GeneratedDeckDraft {
    GeneratedDeckDraft(key: "root", title: "Generated", definition: studyDefinition(fitStudyArea: fitStudyArea),
                       items: items)
}

private func frontValue(_ entry: DueCard) -> ContentValue? {
    entry.itemType.field(named: "Front").flatMap { entry.item.value(for: $0.id) }
}

@Test func generatedDeckCreatesTextContentFreshCardsAndDeclarationOrder() async throws {
    let (store, directory) = try await generatedTestStore()
    defer { try? FileManager.default.removeItem(at: directory) }
    let words = (1 ... 5).map { "Word \($0)" }
    let prepared = try GeneratedDeck.prepare(studyDraft(
        items: words.map { .init(fields: ["front": $0, "back": "Meaning"], tags: ["lesson"]) },
        fitStudyArea: true
    ))
    #expect(prepared.itemCount == words.count)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let result = try await GeneratedDeck.importPrepared(prepared, into: store, parentDeckID: nil, now: now)
    let rootID = try #require(result.deckIDs.first)
    #expect(try await store.deck(id: rootID).name == "Generated")
    #expect(result.createdItemTypeCount == 1)

    let due = try await store.fetchDueCards(scope: .deck(rootID, includeDescendants: true), asOf: now)
    #expect(due.map { frontValue($0) } == words.map { .text($0) })
    #expect(due.allSatisfy { $0.card.memory.phase == .new && $0.item.tags == ["lesson"] })
    #expect(Set(due.map(\.card.memory.due)).count == words.count)
    #expect(due.first?.itemType.templates.first?.fitStudyArea == true)
}

@Test func generatedDeckRepeatedCreationReusesSchemaAndAllocatesFreshDecks() async throws {
    let (store, directory) = try await generatedTestStore()
    defer { try? FileManager.default.removeItem(at: directory) }
    let prepared = try GeneratedDeck.prepare(studyDraft())
    #expect(try GeneratedDeck.prepare(studyDraft()).contentHash == prepared.contentHash)

    let first = try await GeneratedDeck.importPrepared(prepared, into: store, parentDeckID: nil)
    let second = try await GeneratedDeck.importPrepared(prepared, into: store, parentDeckID: nil)
    #expect(second.createdItemTypeCount == 0)
    #expect(second.reusedItemTypeCount == 1)
    #expect(first.deckIDs != second.deckIDs)
    #expect(try await store.listItems().count == 2)
}

@Test func generatedDeckPlacesRootUnderExistingParentOrRejectsAMissingOne() async throws {
    let (store, directory) = try await generatedTestStore()
    defer { try? FileManager.default.removeItem(at: directory) }
    let parent = try await store.createDeck(Deck(name: "Parent"))
    let prepared = try GeneratedDeck.prepare(studyDraft())
    let placed = try await GeneratedDeck.importPrepared(prepared, into: store, parentDeckID: parent.id)
    #expect(try await store.deck(id: #require(placed.deckIDs.first)).parentID == parent.id)

    await #expect(throws: DatabaseError.self) {
        _ = try await GeneratedDeck.importPrepared(prepared, into: store, parentDeckID: UUID())
    }
    #expect(try await store.listDecks().count == 2)
}

@Test func generatedDeckRejectsInvalidDraftsBeforePersistence() throws {
    func code(_ draft: GeneratedDeckDraft, limits: GeneratedDeckLimits = .default) -> String? {
        do { _ = try GeneratedDeck.prepare(draft, limits: limits); return nil }
        catch let error as GeneratedDeckError { return error.code }
        catch { return "unexpected" }
    }
    #expect(code(studyDraft(items: [.init(fields: ["front": "Question", "back": "  "])])) == "GD023")
    #expect(code(studyDraft(items: [.init(fields: ["front": "Q", "back": "A", "extra": "x"])])) == "GD021")
    #expect(code(studyDraft(items: [.init(type: "Missing", fields: ["front": "Q", "back": "A"])])) == "GD020")
    #expect(code(studyDraft(items: [.init(fields: ["front": "Q", "back": "A"], tags: [" "])])) == "GD024")
    #expect(code(GeneratedDeckDraft(key: "root", title: " ", definition: studyDefinition(), items: [])) == "GD004")
    #expect(code(GeneratedDeckDraft(key: "1root", title: "T", definition: studyDefinition(), items: [])) == "GD003")
    #expect(code(GeneratedDeckDraft(key: "root", title: "T", definitions: [studyDefinition(), studyDefinition()],
                                    defaultType: nil, items: [])) == "GD013")
    #expect(code(GeneratedDeckDraft(key: "root", title: "T", definitions: [studyDefinition()],
                                    defaultType: "Missing", items: [])) == "GD014")
    let unknownField = GeneratedDeckDraft.Definition(id: "Study", name: "Study", fields: [.init(id: "front", name: "Front")],
        templates: [.init(name: "Card", layout: .focus,
                          components: [.init(region: .primary, purpose: .question, field: "back")],
                          interaction: .reveal, skill: Skill(input: .text, output: .text, operation: .recall))])
    #expect(code(GeneratedDeckDraft(key: "root", title: "T", definition: unknownField, items: [])) == "GD033")
    #expect(code(studyDraft(), limits: .init(maximumRecordBytes: 10)) == "GD001")
    #expect(code(studyDraft(), limits: .init(maximumTotalBytes: 50)) == "GD002")
    #expect(code(studyDraft(), limits: .init(portable: .init(maximumItems: 0))) == "GD012")
}

@Test func generatedDeckKeepsIncludedTypesContextualAndInheritsPolicies() async throws {
    let (store, directory) = try await generatedTestStore()
    defer { try? FileManager.default.removeItem(at: directory) }
    let draft = GeneratedDeckDraft(
        key: "root", title: "Generated",
        definitions: [studyDefinition(), studyDefinition(id: "Helper", name: "Generated Helper")],
        defaultType: "Study", items: [.init(fields: ["front": "Question", "back": "Answer"])]
    )
    let result = try await GeneratedDeck.importPrepared(GeneratedDeck.prepare(draft), into: store, parentDeckID: nil)
    let rootID = try #require(result.deckIDs.first)
    let child = try await store.createDeck(Deck(name: "Child", parentID: rootID))

    let catalog = try await store.loadItemTypeCatalog()
    #expect(catalog.itemTypes.map(\.name) == ["Basic", "Cloze"])
    let group = try #require(catalog.includedWithDecks.first)
    #expect(group.rootDeck.id == rootID)
    #expect(group.deckPath == "Generated")
    #expect(group.itemTypes.map(\.name) == ["Generated Study", "Generated Helper"])

    let policy = try #require(try await store.effectiveItemTypePolicy(for: child.id))
    #expect(policy.sourceDeckID == rootID)
    #expect(policy.itemTypes.map(\.name) == ["Generated Study", "Generated Helper"])
    #expect(policy.automaticItemTypeID == policy.itemTypes.first?.id)

    let included = try #require(group.itemTypes.first)
    let copy = try await store.duplicateItemType(id: included.id, name: "My Study Type")
    #expect(Set(copy.fields.map(\.id)).isDisjoint(with: included.fields.map(\.id)))
    let afterDuplicate = try await store.loadItemTypeCatalog()
    #expect(afterDuplicate.needsOrganization.contains { $0.id == copy.id })
    #expect(afterDuplicate.includedWithDecks.flatMap(\.itemTypes).contains { $0.id == included.id })
}

@Test func generatedDeckRequiresAChoiceForAmbiguousPolicy() async throws {
    let (store, directory) = try await generatedTestStore()
    defer { try? FileManager.default.removeItem(at: directory) }
    let draft = GeneratedDeckDraft(
        key: "root", title: "Generated",
        definitions: [studyDefinition(), studyDefinition(id: "Second", name: "Second Study")],
        defaultType: nil, items: []
    )
    let result = try await GeneratedDeck.importPrepared(GeneratedDeck.prepare(draft), into: store, parentDeckID: nil)
    let rootID = try #require(result.deckIDs.first)
    let policy = try #require(try await store.effectiveItemTypePolicy(for: rootID))
    #expect(policy.itemTypes.map(\.name) == ["Generated Study", "Second Study"])
    #expect(policy.defaultItemTypeID == nil)
    #expect(policy.automaticItemTypeID == nil)
}

@Test func generatedIncludedTypeUnlocksInPlaceAndReportsSharedContent() async throws {
    let (store, directory) = try await generatedTestStore()
    defer { try? FileManager.default.removeItem(at: directory) }
    let result = try await GeneratedDeck.importPrepared(GeneratedDeck.prepare(studyDraft()), into: store, parentDeckID: nil)
    let rootID = try #require(result.deckIDs.first)
    let included = try #require(try await store.loadItemTypeCatalog().includedWithDecks.first?.itemTypes.first)
    #expect(try await store.itemTypeEditingImpact(id: included.id)
        == ItemTypeEditingImpact(itemCount: 1, deckCount: 1, unassignedItemCount: 0, deckPaths: ["Generated"]))

    let unlocked = try await store.unlockItemType(id: included.id)
    #expect(unlocked.id == included.id)
    let catalog = try await store.loadItemTypeCatalog()
    #expect(!catalog.readOnlyIDs.contains(included.id))
    #expect(try #require(try await store.effectiveItemTypePolicy(for: rootID)).itemTypes.map(\.id) == [included.id])
}

@Test func deletingGeneratedDeckPromotesTypeStillUsedByMovedItem() async throws {
    let (store, directory) = try await generatedTestStore()
    defer { try? FileManager.default.removeItem(at: directory) }
    let survivor = try await store.createDeck(Deck(name: "Survivor"))
    let result = try await GeneratedDeck.importPrepared(GeneratedDeck.prepare(studyDraft()), into: store, parentDeckID: nil)
    let summary = try #require((try await store.listItems()).first)
    let stored = try #require(await store.fetchItem(id: summary.id))
    var moved = stored.item
    moved.deckID = survivor.id
    _ = try await store.updateItem(moved)

    try await store.deleteDeck(id: #require(result.deckIDs.first))

    let catalog = try await store.loadItemTypeCatalog()
    #expect(catalog.needsOrganization.contains { $0.id == stored.itemType.id })
    #expect(catalog.includedWithDecks.isEmpty)
    #expect(try await store.fetchItem(id: summary.id) != nil)
}

@Test func generatedDeckSurvivesPortableRoundTrip() async throws {
    let (source, directory) = try await generatedTestStore()
    defer { try? FileManager.default.removeItem(at: directory) }
    let words = (1 ... 4).map { "Word \($0)" }
    let result = try await GeneratedDeck.importPrepared(GeneratedDeck.prepare(studyDraft(
        items: words.map { .init(fields: ["front": $0, "back": "Meaning"]) }
    )), into: source, parentDeckID: nil)
    let transport = directory.appendingPathComponent("generated.neodeck")
    try await PortableDeck.export(deckID: #require(result.deckIDs.first), from: source, to: transport)

    let target = try ItemStore(databaseURL: directory.appendingPathComponent("target.sqlite"))
    try await target.bootstrap()
    let imported = try await PortableDeck.importDeck(from: transport, into: target)
    let importedID = try #require(imported.deckIDs.first)
    let due = try await target.fetchDueCards(scope: .deck(importedID, includeDescendants: true),
                                             asOf: .now.addingTimeInterval(60))
    #expect(due.map { frontValue($0) } == words.map { .text($0) })
}
