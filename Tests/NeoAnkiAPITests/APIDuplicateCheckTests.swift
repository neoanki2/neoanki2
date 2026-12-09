import Foundation
@testable import NeoAnkiAPI
import NeoAnkiCore
import Testing

@Test func duplicateChecksReportNormalizedContentMatchesFromTheIndex() async throws {
    let (api, store) = try await makeAPIAndStore()
    func basic(_ front: String, _ back: String) -> Item {
        Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text(front)),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text(back)),
        ])
    }
    let source = basic("Café", "Coffee")
    let same = basic("cafe", "COFFEE")
    _ = try await store.createItem(source)
    _ = try await store.createItem(same)
    _ = try await store.createItem(basic("Café", "Tea"))
    let token = try await pair(api, scopes: ["library.read"])
    let headers = ["Authorization": "Bearer \(token)"]

    let response = await api.handle(request(
        .post, "/v1/items/\(source.id.uuidString.lowercased())/duplicate-checks", headers: headers, body: "{}"
    ))
    #expect(response.status == 200)
    let candidates = try #require(try jsonObject(response)["candidates"] as? [[String: Any]])
    #expect(candidates.map { $0["itemId"] as? String } == [same.id.uuidString.lowercased()])
    #expect(candidates.first?["reasonCodes"] as? [String] == ["same_normalized_content"])

    let missing = await api.handle(request(
        .post, "/v1/items/\(UUID().uuidString.lowercased())/duplicate-checks", headers: headers, body: "{}"
    ))
    #expect(missing.status == 404)
}
