import Foundation
@testable import NeoAnkiAPI
import NeoAnkiCore
import Testing

// Known Words → Languages over the local API: Chrome Reading Mode reads the learner's pairs and
// picks the one for the page's language (Extensions/Chrome/popup.js).

@Test func languagePairsAreListedInTheirOrderForVocabularyReaders() async throws {
    let (api, store) = try await makeAPIAndStore()
    let token = try await pair(api, scopes: ["vocabulary.read"])
    let headers = ["Authorization": "Bearer \(token)"]

    var response = await api.handle(request(.get, "/v1/language-pairs", headers: headers))
    #expect(response.status == 200)
    #expect((try jsonObject(response)["data"] as? [Any])?.isEmpty == true)

    try await store.setLanguagePairs([
        LanguagePair(learningLanguage: "ja", meaningLanguage: "en"),
        LanguagePair(learningLanguage: "pt_BR", meaningLanguage: "UK"),
    ])
    response = await api.handle(request(.get, "/v1/language-pairs", headers: headers))
    let data = try #require(try jsonObject(response)["data"] as? [[String: String]])
    #expect(data == [["learningLanguage": "ja", "meaningLanguage": "en"], ["learningLanguage": "pt-br", "meaningLanguage": "uk"]])

    let meta = try jsonObject(await api.handle(request(.get, "/v1/meta")))
    #expect((meta["capabilities"] as? [String])?.contains("vocabulary.language-pairs") == true)
}

@Test func languagePairsNeedVocabularyReadAndNoBody() async throws {
    let (api, _) = try await makeAPIAndStore()
    let libraryOnly = try await pair(api, scopes: ["library.read"])
    #expect(await api.handle(request(.get, "/v1/language-pairs", headers: ["Authorization": "Bearer \(libraryOnly)"])).status == 403)
    #expect(await api.handle(request(.get, "/v1/language-pairs")).status == 401)
    let reader = try await pair(api, scopes: ["vocabulary.read"])
    let withBody = await api.handle(request(.get, "/v1/language-pairs", headers: ["Authorization": "Bearer \(reader)"], body: "{}"))
    #expect(withBody.status == 422, "A body is rejected as invalid input, as for the other listings.")
}

@Test func languagePairsAreRegisteredAsAReadOnlyVocabularyOperation() throws {
    let root = try #require(JSONSerialization.jsonObject(with: APIOpenAPI.document) as? [String: Any])
    let operation = try #require(((root["paths"] as? [String: Any])?["/v1/language-pairs"] as? [String: Any])?["get"] as? [String: Any])
    #expect(operation["operationId"] as? String == "listLanguagePairs")
    #expect(operation["requestBody"] == nil)
}
