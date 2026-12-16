import Foundation
@testable import NeoAnkiAPI
import NeoAnkiCore
import Testing

private struct LadderIDs {
    let type = UUID().uuidString.lowercased()
    let prompt = UUID().uuidString.lowercased()
    let key = UUID().uuidString.lowercased()
    let hand = UUID().uuidString.lowercased()
    let tempo = UUID().uuidString.lowercased()
    let keyColumn = UUID().uuidString.lowercased()
    let handColumn = UUID().uuidString.lowercased()
    let tempoColumn = UUID().uuidString.lowercased()
    let template = UUID().uuidString.lowercased()
}

private func ladderTypeInput(_ ids: LadderIDs, cardCreation: String) -> String {
    func list(_ id: String, _ name: String, _ column: String) -> String {
        """
        {"id":"\(id)","name":"\(name)","columns":[{"id":"\(column)","name":"\(name)","type":"text","isRequired":true}]}
        """
    }
    return """
    {"id":"\(ids.type)","name":"Practice Ladder API test",
     "fields":[{"id":"\(ids.prompt)","name":"Exercise","type":"text","isRequired":true}],
     "lists":[\(list(ids.key, "Key", ids.keyColumn)),\(list(ids.hand, "Hand", ids.handColumn)),\(list(ids.tempo, "Tempo", ids.tempoColumn))],
     "templates":[{"id":"\(ids.template)","name":"Play","interaction":"reveal",
        "prompt":[{"source":{"kind":"field","fieldId":"\(ids.prompt)"},"presentation":{"reveal":"always","media":"default"}}],
        "answer":[{"source":{"kind":"field","fieldId":"\(ids.tempoColumn)"},"presentation":{"reveal":"hiddenUntilAnswer","media":"default"}}],
        "skill":{"input":"text","output":"text","operation":"recall"},
        "cardCreation":\(cardCreation)}]}
    """
}

private func firstError(_ response: APIResponse) throws -> [String: Any]? {
    (try jsonObject(response)["errors"] as? [[String: Any]])?.first
}

@Test func itemTypeAPIRoundTripsPracticeProgressionAndIntroductionAllowance() async throws {
    let (api, store) = try await makeAPIAndStore()
    let token = try await pair(api, scopes: ["library.read", "schemas.write"])
    let auth = ["Authorization": "Bearer \(token)", "Idempotency-Key": "practice-ladder"]
    let ids = LadderIDs()
    let creation = """
    {"listIds":["\(ids.key)","\(ids.hand)","\(ids.tempo)"],"startSuspended":false,
     "progression":{"listId":"\(ids.tempo)","sharedProgressListIds":["\(ids.hand)"],
        "cleanAttempt":"Correct notes, even pulse."},
     "newCardsFromOneItem":{"mode":"perStudyDay","perStudyDay":6}}
    """
    let created = await api.handle(request(.post, "/v1/item-types", headers: auth,
                                           body: ladderTypeInput(ids, cardCreation: creation)))
    #expect(created.status == 201, "\(String(decoding: created.body, as: UTF8.self))")
    let templates = try #require(try jsonObject(created)["templates"] as? [[String: Any]])
    let echoed = try #require(templates.first?["cardCreation"] as? [String: Any])
    let progression = try #require(echoed["progression"] as? [String: Any])
    #expect(progression["listId"] as? String == ids.tempo)
    #expect(progression["sharedProgressListIds"] as? [String] == [ids.hand])
    #expect(progression["cleanAttempt"] as? String == "Correct notes, even pulse.")
    let limit = try #require(echoed["newCardsFromOneItem"] as? [String: Any])
    #expect(limit["mode"] as? String == "perStudyDay")
    #expect(limit["perStudyDay"] as? Int == 6)

    let stored = try await store.itemType(id: try #require(UUID(uuidString: ids.type)))
    let domain = try #require(stored.templates.first?.cardCreation)
    #expect(domain.progression == PracticeProgressionSettings(
        listID: try #require(UUID(uuidString: ids.tempo)),
        sharedProgressListIDs: [try #require(UUID(uuidString: ids.hand))],
        cleanAttempt: "Correct notes, even pulse."
    ))
    #expect(domain.newCardsFromOneItem == .perStudyDay(6))
}

@Test func itemTypeAPIOmitsDefaultProgressionMembersAndKeepsDeckLimitOnly() async throws {
    let (api, store) = try await makeAPIAndStore()
    let token = try await pair(api, scopes: ["library.read", "schemas.write"])
    let headers = ["Authorization": "Bearer \(token)"]
    // Omitted members and an explicit one-per-study-day mode keep today's stored shape.
    for (index, limit) in ["", #","newCardsFromOneItem":{"mode":"onePerStudyDay"}"#].enumerated() {
        let ids = LadderIDs()
        let creation = #"{"listIds":["\#(ids.key)","\#(ids.tempo)"],"startSuspended":false\#(limit)}"#
        let created = await api.handle(request(.post, "/v1/item-types",
            headers: headers.merging(["Idempotency-Key": "plain-\(index)"]) { _, new in new },
            body: ladderTypeInput(ids, cardCreation: creation)))
        #expect(created.status == 201, "\(String(decoding: created.body, as: UTF8.self))")
        let templates = try #require(try jsonObject(created)["templates"] as? [[String: Any]])
        let echoed = try #require(templates.first?["cardCreation"] as? [String: Any])
        #expect(Set(echoed.keys) == ["listIds", "startSuspended"])
        let stored = try await store.itemType(id: try #require(UUID(uuidString: ids.type)))
        #expect(stored.templates.first?.cardCreation?.progression == nil)
        #expect(stored.templates.first?.cardCreation?.newCardsFromOneItem == nil)
    }
    let ids = LadderIDs()
    let creation = #"{"listIds":["\#(ids.key)","\#(ids.tempo)"],"startSuspended":false,"progression":{"listId":"\#(ids.tempo)"},"newCardsFromOneItem":{"mode":"deckLimitOnly"}}"#
    let created = await api.handle(request(.post, "/v1/item-types",
        headers: headers.merging(["Idempotency-Key": "deck-only"]) { _, new in new },
        body: ladderTypeInput(ids, cardCreation: creation)))
    #expect(created.status == 201, "\(String(decoding: created.body, as: UTF8.self))")
    let templates = try #require(try jsonObject(created)["templates"] as? [[String: Any]])
    let echoed = try #require(templates.first?["cardCreation"] as? [String: Any])
    #expect(echoed["newCardsFromOneItem"] as? [String: String] == ["mode": "deckLimitOnly"])
    let progression = try #require(echoed["progression"] as? [String: Any])
    #expect(progression["listId"] as? String == ids.tempo)
    #expect(progression["sharedProgressListIds"] as? [String] == [])
    #expect(progression["cleanAttempt"] == nil)
}

@Test func itemTypeAPIRejectsInvalidProgressionWithPointers() async throws {
    let (api, store) = try await makeAPIAndStore()
    let token = try await pair(api, scopes: ["library.read", "schemas.write"])
    let headers = ["Authorization": "Bearer \(token)"]
    let base = "/templates/0/cardCreation"
    let ids = LadderIDs()
    let lists = #""listIds":["\#(ids.key)","\#(ids.hand)"],"startSuspended":false"#
    // Tempo is not selected here, so it cannot be the progression list.
    let cases: [(String, String, String)] = [
        (#"{\#(lists),"progression":{"listId":"\#(ids.tempo)"}}"#, base + "/progression/listId", "invalid"),
        (#"{\#(lists),"progression":{"listId":"\#(ids.hand)","sharedProgressListIds":["\#(ids.hand)"]}}"#,
         base + "/progression/sharedProgressListIds/0", "invalid"),
        (#"{\#(lists),"progression":{"listId":"\#(ids.hand)","sharedProgressListIds":["\#(ids.key)","\#(ids.key)"]}}"#,
         base + "/progression/sharedProgressListIds/1", "invalid"),
        (#"{\#(lists),"progression":{"listId":"\#(ids.hand)","locked":true}}"#, base + "/progression/locked", "unknown_member"),
        (#"{\#(lists),"newCardsFromOneItem":{"mode":"perStudyDay"}}"#, base + "/newCardsFromOneItem/perStudyDay", "invalid"),
        (#"{\#(lists),"newCardsFromOneItem":{"mode":"perStudyDay","perStudyDay":0}}"#,
         base + "/newCardsFromOneItem/perStudyDay", "invalid"),
        (#"{\#(lists),"newCardsFromOneItem":{"mode":"perStudyDay","perStudyDay":1000}}"#,
         base + "/newCardsFromOneItem/perStudyDay", "invalid"),
        (#"{\#(lists),"newCardsFromOneItem":{"mode":"deckLimitOnly","perStudyDay":6}}"#,
         base + "/newCardsFromOneItem/perStudyDay", "invalid"),
        (#"{\#(lists),"newCardsFromOneItem":{"mode":"always"}}"#, base + "/newCardsFromOneItem/mode", "invalid"),
        (#"{\#(lists),"newCardsFromOneItem":{"mode":"deckLimitOnly","cap":2}}"#,
         base + "/newCardsFromOneItem/cap", "unknown_member"),
    ]
    for (index, (creation, pointer, code)) in cases.enumerated() {
        let response = await api.handle(request(.post, "/v1/item-types/validate",
            headers: headers.merging(["Idempotency-Key": "invalid-\(index)"]) { _, new in new },
            body: ladderTypeInput(ids, cardCreation: creation)))
        #expect(response.status == 422, "\(pointer)")
        let error = try firstError(response)
        #expect(error?["pointer"] as? String == pointer)
        #expect(error?["code"] as? String == code, "\(pointer)")
    }
    #expect((try? await store.itemType(id: try #require(UUID(uuidString: ids.type)))) == nil)
}

@Test func openAPIDescribesPracticeProgressionMembers() throws {
    let document = try #require(try JSONSerialization.jsonObject(with: APIOpenAPI.document) as? [String: Any])
    let schemas = try #require((document["components"] as? [String: Any])?["schemas"] as? [String: Any])
    let creation = try #require((schemas["CardCreation"] as? [String: Any])?["properties"] as? [String: Any])
    #expect(creation["progression"] as? [String: String] == ["$ref": "#/components/schemas/PracticeProgression"])
    #expect(creation["newCardsFromOneItem"] as? [String: String] == ["$ref": "#/components/schemas/ItemIntroductionLimit"])
    let progression = try #require(schemas["PracticeProgression"] as? [String: Any])
    #expect(progression["required"] as? [String] == ["listId"])
    let limit = try #require((schemas["ItemIntroductionLimit"] as? [String: Any])?["properties"] as? [String: Any])
    let mode = try #require(limit["mode"] as? [String: Any])
    #expect(mode["enum"] as? [String] == ["onePerStudyDay", "perStudyDay", "deckLimitOnly"])
    #expect((limit["perStudyDay"] as? [String: Any])?["maximum"] as? Int == ItemIntroductionLimit.maximumPerStudyDay)
}
