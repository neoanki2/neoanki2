import Foundation
@testable import NeoAnkiAPI
import NeoAnkiCore
import Testing

/// Contract for item source provenance (ADR 0011) and for duplicate checks on
/// a candidate that is not saved yet, both used by the Chrome Card Creator.
private let basicType = BuiltInItemTypes.basicID.uuidString.lowercased()
private let frontField = BuiltInItemTypes.frontFieldID.uuidString.lowercased()
private let backField = BuiltInItemTypes.backFieldID.uuidString.lowercased()

private func itemBody(id: String? = nil, front: String, back: String, source: String? = nil) -> String {
    var members = [
        #""itemTypeId":"\#(basicType)""#,
        #""fields":[{"fieldId":"\#(frontField)","value":{"type":"text","text":"\#(front)"}},{"fieldId":"\#(backField)","value":{"type":"text","text":"\#(back)"}}]"#,
        #""tags":[]"#,
        #""deckId":null"#,
    ]
    if let id { members.insert(#""id":"\#(id)""#, at: 0) }
    if let source { members.append(#""source":\#(source)"#) }
    return "{" + members.joined(separator: ",") + "}"
}

private let passageSource = """
    {"title":"Photosynthesis","url":"https://example.org/biology",
     "excerpt":"Chlorophyll absorbs mostly blue and red light.",
     "locator":{"kind":"textQuote","prefix":"In plants, ","exact":"Chlorophyll absorbs mostly blue and red light.","suffix":" Green is reflected."},
     "capturedAt":"2026-12-10T08:00:00Z"}
    """

@Test func createdItemsReturnAndPersistTheirSource() async throws {
    let (api, store) = try await makeAPIAndStore()
    let token = try await pair(api, scopes: ["library.read", "items.write"])
    let headers = ["Authorization": "Bearer \(token)", "Idempotency-Key": "sourced-create"]
    let id = UUID().uuidString.lowercased()
    let body = itemBody(id: id, front: "Which light?", back: "Blue and red", source: passageSource)

    let created = await api.handle(request(.post, "/v1/items", headers: headers, body: body))
    let replay = await api.handle(request(.post, "/v1/items", headers: headers, body: body))

    #expect(created.status == 201)
    #expect(replay.body == created.body)
    let source = try #require(try jsonObject(created)["source"] as? [String: Any])
    #expect(source["title"] as? String == "Photosynthesis")
    #expect(source["url"] as? String == "https://example.org/biology")
    #expect((source["locator"] as? [String: Any])?["kind"] as? String == "textQuote")
    #expect(source["capturedAt"] as? String == "2026-12-10T08:00:00.000Z")

    let itemUUID = try #require(UUID(uuidString: id))
    let stored = try #require(try await store.fetchItem(id: itemUUID)?.item.source)
    #expect(stored.excerpt == "Chlorophyll absorbs mostly blue and red light.")
    #expect(stored.locator == .textQuote(
        prefix: "In plants, ", exact: "Chlorophyll absorbs mostly blue and red light.", suffix: " Green is reflected."
    ))

    let fetched = await api.handle(request(.get, "/v1/items/\(id)", headers: ["Authorization": "Bearer \(token)"]))
    #expect(try jsonObject(fetched)["source"] as? [String: Any] != nil)
}

@Test func itemsWithoutSourceOmitTheMember() async throws {
    let (api, _) = try await makeAPIAndStore()
    let token = try await pair(api, scopes: ["items.write"])
    let created = await api.handle(request(
        .post, "/v1/items",
        headers: ["Authorization": "Bearer \(token)", "Idempotency-Key": "plain"],
        body: itemBody(front: "Q", back: "A")
    ))
    #expect(created.status == 201)
    #expect(try jsonObject(created)["source"] == nil)
}

@Test func replacingAnItemKeepsOmittedSourcesAndClearsExplicitNull() async throws {
    let (api, _) = try await makeAPIAndStore()
    let token = try await pair(api, scopes: ["library.read", "items.write"])
    let auth = ["Authorization": "Bearer \(token)"]
    let id = UUID().uuidString.lowercased()
    let created = await api.handle(request(
        .post, "/v1/items", headers: auth.merging(["Idempotency-Key": "put-source"]) { _, new in new },
        body: itemBody(id: id, front: "Q", back: "A", source: passageSource)
    ))
    #expect(created.status == 201)

    func put(_ body: String) async throws -> APIResponse {
        let current = await api.handle(request(.get, "/v1/items/\(id)", headers: auth))
        let etag = try #require(current.headers["ETag"])
        return await api.handle(request(
            .put, "/v1/items/\(id)", headers: auth.merging(["If-Match": etag]) { _, new in new }, body: body
        ))
    }

    let kept = try await put(itemBody(front: "Q edited", back: "A"))
    #expect(kept.status == 200)
    #expect((try jsonObject(kept)["source"] as? [String: Any])?["title"] as? String == "Photosynthesis")

    let replaced = try await put(itemBody(front: "Q edited", back: "A", source: #"{"title":"Renamed","locator":{"kind":"page","page":12}}"#))
    #expect(replaced.status == 200)
    let replacedSource = try #require(try jsonObject(replaced)["source"] as? [String: Any])
    #expect(replacedSource["title"] as? String == "Renamed")
    #expect(replacedSource["url"] == nil)
    #expect((replacedSource["locator"] as? [String: Any])?["page"] as? Int == 12)

    let cleared = try await put(itemBody(front: "Q edited", back: "A", source: "null"))
    #expect(cleared.status == 200)
    #expect(try jsonObject(cleared)["source"] == nil)
    let fields = try #require(try jsonObject(cleared)["fields"] as? [[String: Any]])
    #expect((fields.first?["value"] as? [String: Any])?["text"] as? String == "Q edited")
}

@Test func invalidSourcesAreRejectedWithoutCreatingItems() async throws {
    let (api, store) = try await makeAPIAndStore()
    let token = try await pair(api, scopes: ["items.write"])
    let cases: [(source: String, pointer: String)] = [
        (#"{"url":"javascript:alert(1)"}"#, "/source"),
        (#"{"title":"x","typo":true}"#, "/source/typo"),
        (#"{"locator":{"kind":"page","page":1,"exact":"x"}}"#, "/source/locator"),
        (#"{"locator":{"kind":"chapter"}}"#, "/source/locator/kind"),
        (#"{"excerpt":"\#(String(repeating: "a", count: ItemSource.maximumExcerptLength + 1))"}"#, "/source"),
        ("{}", "/source"),
    ]
    for (index, entry) in cases.enumerated() {
        let response = await api.handle(request(
            .post, "/v1/items",
            headers: ["Authorization": "Bearer \(token)", "Idempotency-Key": "invalid-\(index)"],
            body: itemBody(front: "Q", back: "A", source: entry.source)
        ))
        #expect(response.status == 422, "case \(index)")
        let errors = try jsonObject(response)["errors"] as? [[String: Any]]
        #expect(errors?.first?["pointer"] as? String == entry.pointer, "case \(index)")
    }
    #expect(try await store.listItems().isEmpty)
}

@Test func bulkCreateAcceptsSources() async throws {
    let (api, store) = try await makeAPIAndStore()
    let token = try await pair(api, scopes: ["items.write"])
    let id = UUID().uuidString.lowercased()
    let body = """
        {"atomic":true,"dryRun":false,"operations":[{"operationId":"one","action":"create","item":\(itemBody(id: id, front: "Q", back: "A", source: passageSource))}]}
        """
    let response = await api.handle(request(
        .post, "/v1/items/bulk",
        headers: ["Authorization": "Bearer \(token)", "Idempotency-Key": "bulk-source"],
        body: body
    ))
    #expect(response.status == 200)
    let itemUUID = try #require(UUID(uuidString: id))
    #expect(try await store.fetchItem(id: itemUUID)?.item.source?.title == "Photosynthesis")
}

@Test func candidateDuplicateChecksWarnBeforeCreatingAnything() async throws {
    let (api, store) = try await makeAPIAndStore()
    let token = try await pair(api, scopes: ["library.read", "items.write"])
    let auth = ["Authorization": "Bearer \(token)"]
    let existingID = UUID().uuidString.lowercased()
    _ = await api.handle(request(
        .post, "/v1/items", headers: auth.merging(["Idempotency-Key": "existing"]) { _, new in new },
        body: itemBody(id: existingID, front: "Chlorophyll", back: "Absorbs blue and red light")
    ))
    let countBefore = try await store.listItems().count

    func check(_ front: String, _ back: String) async throws -> [[String: Any]] {
        let response = await api.handle(request(
            .post, "/v1/item-duplicate-checks", headers: auth,
            body: itemBody(front: front, back: back, source: passageSource)
        ))
        #expect(response.status == 200)
        return try #require(try jsonObject(response)["candidates"] as? [[String: Any]])
    }

    let exact = try await check("Chlorophyll", "Absorbs blue and red light")
    #expect(exact.first?["itemId"] as? String == existingID)
    #expect(exact.first?["reasonCodes"] as? [String] == ["same_normalized_content"])

    let sameCue = try await check("chlorophyll", "A green pigment")
    #expect(sameCue.first?["reasonCodes"] as? [String] == ["same_first_field"])

    #expect(try await check("Mitochondria", "Powerhouse").isEmpty)
    #expect(try await store.listItems().count == countBefore)
}

@Test func candidateDuplicateChecksRequireLibraryReadAndAKnownType() async throws {
    let (api, _) = try await makeAPIAndStore()
    let writer = try await pair(api, scopes: ["items.write"])
    let denied = await api.handle(request(
        .post, "/v1/item-duplicate-checks", headers: ["Authorization": "Bearer \(writer)"],
        body: itemBody(front: "Q", back: "A")
    ))
    #expect(denied.status == 403)

    let reader = try await pair(api, scopes: ["library.read"])
    let unknownType = itemBody(front: "Q", back: "A")
        .replacingOccurrences(of: basicType, with: UUID().uuidString.lowercased())
    let missing = await api.handle(request(
        .post, "/v1/item-duplicate-checks", headers: ["Authorization": "Bearer \(reader)"],
        body: unknownType
    ))
    #expect(missing.status == 404)
}

@Test func reviewingASourcedItemKeepsItsSource() async throws {
    let (api, _) = try await makeAPIAndStore()
    let token = try await pair(api, scopes: ["library.read", "items.write", "study.review"])
    let auth = ["Authorization": "Bearer \(token)"]
    let id = UUID().uuidString.lowercased()
    let created = await api.handle(request(
        .post, "/v1/items", headers: auth.merging(["Idempotency-Key": "review-source"]) { _, new in new },
        body: itemBody(id: id, front: "Chlorophyll", back: "Absorbs blue and red light", source: passageSource)
    ))
    #expect(created.status == 201)

    let session = await api.handle(request(.post, "/v1/study-sessions", headers: auth, body: #"{"scope":{"kind":"allDecks"}}"#))
    let sessionID = try #require(try jsonObject(session)["id"] as? String)
    let next = await api.handle(request(.post, "/v1/study-sessions/\(sessionID)/next", headers: auth))
    let cardID = try #require(try jsonObject(next)["id"] as? String)
    let reviewed = await api.handle(request(
        .post, "/v1/reviews", headers: auth.merging(["Idempotency-Key": "review-sourced-card"]) { _, new in new },
        body: #"{"sessionId":"\#(sessionID)","cardId":"\#(cardID)","rating":"good","durationMs":900}"#
    ))
    #expect(reviewed.status == 201)

    let fetched = try jsonObject(await api.handle(request(.get, "/v1/items/\(id)", headers: auth)))
    let source = try #require(fetched["source"] as? [String: Any])
    #expect(source["title"] as? String == "Photosynthesis")
    #expect(source["url"] as? String == "https://example.org/biology")
    #expect((source["locator"] as? [String: Any])?["exact"] as? String == "Chlorophyll absorbs mostly blue and red light.")
}
