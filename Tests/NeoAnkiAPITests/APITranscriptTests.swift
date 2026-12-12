import Foundation
@testable import NeoAnkiAPI
import Testing

// POST /v1/reading/transcripts: the caption tracks a video page offers, planned into phrases by
// NeoAnkiTimedMedia (Tests/NeoAnkiTimedMediaTests covers the parsing and planning rules).

private func captionFixture(_ name: String) throws -> String {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("NeoAnkiTimedMediaTests/Fixtures/\(name)")
    return try String(contentsOf: url, encoding: .utf8)
}

private struct TranscriptClient {
    let api: NeoAnkiAPIService
    let token: String

    static func start() async throws -> TranscriptClient {
        let api = try await makeAPI()
        // Any paired client may plan a transcript: it reads nothing from the library.
        return TranscriptClient(api: api, token: try await pair(api, scopes: ["library.read"]))
    }

    func post(_ json: Any, token: String? = nil) async throws -> (status: Int, body: [String: Any], headers: [String: String]) {
        let headers = ["Host": "127.0.0.1:8766", "Content-Type": "application/json",
                       "Authorization": "Bearer \(token ?? self.token)"]
        let response = await api.handle(APIRequest(method: .post, path: "/v1/reading/transcripts", headers: headers,
                                                   body: try JSONSerialization.data(withJSONObject: json)))
        return (response.status, (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] ?? [:], response.headers)
    }
}

@Test func transcriptsPlanPhrasesFromTheBestTrackInTheLearningLanguage() async throws {
    let client = try await TranscriptClient.start()
    let answer = try await client.post([
        "language": "es",
        "tracks": [
            ["language": "en", "kind": "captions", "body": try captionFixture("english.srv1.xml")],
            ["language": "es", "kind": "recognized", "format": "json3", "body": try captionFixture("english-recognized.json3")],
            ["language": "es", "kind": "captions", "name": "Spanish", "body": try captionFixture("spanish-captions.json3")],
        ],
    ])
    #expect(answer.status == 200)
    #expect(answer.headers["X-NeoAnki-Change-Cursor"] == nil)
    let track = try #require(answer.body["track"] as? [String: Any])
    #expect(track["index"] as? Int == 2 && track["kind"] as? String == "captions" && track["language"] as? String == "es")
    let phrases = try #require(answer.body["phrases"] as? [[String: Any]])
    #expect(phrases.map { $0["text"] as? String } == [
        "Mañana vamos a la playa con mis primos.", "¿Quieres venir con nosotros?", "Claro, ¡me encanta el mar!",
    ])
    let first = try #require(phrases.first)
    #expect(Set(first.keys) == ["id", "text", "start", "end", "playbackStart", "playbackEnd", "speakerChange", "recognized"])
    #expect(first["id"] as? String == "1000-5500" && first["start"] as? Double == 1 && first["end"] as? Double == 5.5)
}

@Test func transcriptsAcceptCuesTheBrowserParsed() async throws {
    let client = try await TranscriptClient.start()
    let answer = try await client.post([
        "language": "uk",
        "tracks": [["language": "uk", "cues": [
            ["start": 1, "end": 2.5, "text": "<i>Добрий</i> день."],
            ["start": 3, "end": 4, "text": "[музика]"],
        ]]],
    ])
    #expect(answer.status == 200)
    #expect((answer.body["phrases"] as? [[String: Any]])?.map { $0["text"] as? String } == ["Добрий день."])
}

@Test func transcriptsReportMissingAndUnreadableCaptions() async throws {
    let client = try await TranscriptClient.start()
    let missing = try await client.post(["language": "es", "tracks": [["language": "en", "body": try captionFixture("lecture.srt")]]])
    #expect(missing.status == 422 && missing.body["code"] as? String == "no_captions_in_language")
    #expect(missing.body["detail"] as? String == "None of the caption tracks is in Spanish.")
    let unreadable = try await client.post(["language": "es", "tracks": [
        ["language": "es", "body": "{broken"], ["language": "es", "body": "{\"events\":[]}"],
    ]])
    #expect(unreadable.status == 422 && unreadable.body["code"] as? String == "unreadable_captions")
}

@Test func transcriptsValidateTheirInput() async throws {
    let client = try await TranscriptClient.start()
    let track = ["language": "es", "body": "WEBVTT\n"]
    let invalid: [([String: Any], String?)] = [
        (["language": "", "tracks": [track]], "/language"),
        (["language": "es", "tracks": []], "/tracks"),
        (["language": "es", "tracks": Array(repeating: track, count: 9)], "/tracks"),
        (["language": "es", "tracks": [["language": "es"]]], "/tracks/0"),
        (["language": "es", "tracks": [["language": "es", "body": "x", "cues": []]]], "/tracks/0"),
        (["language": "es", "tracks": [["language": "", "body": "x"]]], "/tracks/0/language"),
        (["language": "es", "tracks": [["language": "es", "cues": [["start": 2, "end": 1, "text": "x"]]]]], "/tracks/0/cues/0"),
        (["language": "es", "tracks": [["language": "es", "format": "ttml", "body": "x"]]], nil),
        (["language": "es", "tracks": [track], "extra": 1], "/extra"),
    ]
    for (body, pointer) in invalid {
        let answer = try await client.post(body)
        #expect(answer.status == 400 || answer.status == 422, "\(body)")
        if let pointer {
            #expect((answer.body["errors"] as? [[String: Any]])?.first?["pointer"] as? String == pointer, "\(body): \(answer.body)")
        }
    }
    let unpaired = try await client.post(["language": "es", "tracks": [track]], token: "not-a-token")
    #expect(unpaired.status == 401)
}

@Test func transcriptsAcceptLongVideosAndRefuseLargerBodies() async throws {
    let client = try await TranscriptClient.start()
    // Two hours of recognized words: far beyond the 5 MB JSON limit of other endpoints.
    let events = (0 ..< 24_000).map { index in
        "{\"tStartMs\":\(index * 300),\"dDurationMs\":280,\"segs\":[{\"utf8\":\" word\(index)\",\"acAsrConf\":0}]}"
    }
    let body = "{\"events\":[\(events.joined(separator: ","))]}"
    let padded = body + String(repeating: " ", count: max(0, 5_200_000 - body.utf8.count))
    let long = try await client.post(["language": "en", "tracks": [["language": "en", "kind": "recognized", "body": padded]]])
    #expect(long.status == 200)
    #expect(((long.body["phrases"] as? [Any])?.count ?? 0) > 100)
    let huge = String(repeating: " ", count: APITranscriptLimits.maximumBodyBytes)
    let refused = try await client.post(["language": "en", "tracks": [["language": "en", "body": huge]]])
    #expect(refused.status == 413)
}

@Test func transcriptsAreAdvertisedAndDocumented() async throws {
    let client = try await TranscriptClient.start()
    let meta = await client.api.handle(request(.get, "/v1/meta"))
    #expect((try jsonObject(meta)["capabilities"] as? [String])?.contains("video.mining") == true)
    let endpoint = try #require(APIOpenAPI.endpoint(for: "/v1/reading/transcripts", method: .post))
    #expect(endpoint.handler == .planReadingTranscript && endpoint.requiredScope == "any")
}
