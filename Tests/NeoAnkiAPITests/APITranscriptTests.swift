import Foundation
@testable import NeoAnkiAPI
import NeoAnkiReading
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
    #expect(Set(first.keys) == ["id", "text", "textStart", "textEnd", "start", "end", "playbackStart", "playbackEnd",
                                "speakerChange", "recognized"])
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
    let description = try #require(endpoint.handler.additionalDescription)
    #expect(description.contains("sentences") && description.contains("coarse") && description.contains("UTF-16"))

    // Every field a transcript response writes is declared, and every required one is written.
    let root = try #require(JSONSerialization.jsonObject(with: APIOpenAPI.document) as? [String: Any])
    let schemas = try #require((root["components"] as? [String: Any])?["schemas"] as? [String: Any])
    func expectDeclared(_ object: [String: Any], _ name: String) throws {
        let schema = try #require(schemas[name] as? [String: Any], "\(name)")
        let properties = try #require(schema["properties"] as? [String: Any], "\(name)")
        #expect(Set(object.keys) == Set(properties.keys), "\(name): \(object.keys.sorted())")
        #expect(Set(schema["required"] as? [String] ?? []) == Set(properties.keys), "\(name)")
    }
    let answer = try await client.post(["language": "en", "tracks": [["language": "en", "cues": [
        ["start": 1, "end": 3, "text": "I missed it. Ana waved."],
    ]]]])
    try expectDeclared(answer.body, "ReadingTranscript")
    try expectDeclared(try #require((answer.body["phrases"] as? [[String: Any]])?.first), "ReadingTranscriptPhrase")
    try expectDeclared(try #require((answer.body["atoms"] as? [[String: Any]])?.first), "ReadingTranscriptAtom")
    try expectDeclared(try #require((answer.body["sentences"] as? [[String: Any]])?.first), "ReadingTranscriptSentence")
}

// MARK: - Whole-transcript text and sentences

private struct ExpectedSentence {
    let text: String
    let range: (Int, Int)
    let start: Double
    let end: Double
    let playback: (Double, Double)
    let coarse: Bool
}

private func close(_ value: Any?, _ expected: Double) -> Bool {
    guard let value = value as? Double else { return false }
    return abs(value - expected) < 1e-9
}

private func utf16Slice(_ text: String, _ start: Int, _ end: Int) -> String {
    String(decoding: Array(text.utf16)[start ..< end], as: UTF16.self)
}

/// Checks the transcript text, every phrase's offsets into it, and the exact sentences.
private func expectSentences(_ body: [String: Any], text expectedText: String, _ expected: [ExpectedSentence],
                             sourceLocation: SourceLocation = #_sourceLocation) throws {
    let text = try #require(body["text"] as? String, sourceLocation: sourceLocation)
    #expect(text == expectedText, sourceLocation: sourceLocation)
    let phrases = try #require(body["phrases"] as? [[String: Any]], sourceLocation: sourceLocation)
    for phrase in phrases {
        let start = try #require(phrase["textStart"] as? Int, sourceLocation: sourceLocation)
        let end = try #require(phrase["textEnd"] as? Int, sourceLocation: sourceLocation)
        #expect(utf16Slice(text, start, end) == phrase["text"] as? String, sourceLocation: sourceLocation)
    }
    let atoms = try #require(body["atoms"] as? [[String: Any]], sourceLocation: sourceLocation)
    #expect(atoms.allSatisfy { Set($0.keys) == ["textStart", "textEnd", "start", "end", "recognized"] }, sourceLocation: sourceLocation)
    let sentences = try #require(body["sentences"] as? [[String: Any]], sourceLocation: sourceLocation)
    #expect(sentences.map { $0["text"] as? String } == expected.map(\.text), sourceLocation: sourceLocation)
    guard sentences.count == expected.count else { return }
    for (sentence, wanted) in zip(sentences, expected) {
        #expect(Set(sentence.keys) == ["id", "textStart", "textEnd", "text", "start", "end", "playbackStart", "playbackEnd", "coarse"],
                sourceLocation: sourceLocation)
        #expect(sentence["textStart"] as? Int == wanted.range.0 && sentence["textEnd"] as? Int == wanted.range.1,
                "\(wanted.text): \(sentence)", sourceLocation: sourceLocation)
        #expect(sentence["id"] as? String == "\(wanted.range.0)-\(wanted.range.1)", sourceLocation: sourceLocation)
        #expect(utf16Slice(text, wanted.range.0, wanted.range.1) == wanted.text, sourceLocation: sourceLocation)
        #expect(close(sentence["start"], wanted.start) && close(sentence["end"], wanted.end), "\(wanted.text): \(sentence)",
                sourceLocation: sourceLocation)
        #expect(close(sentence["playbackStart"], wanted.playback.0) && close(sentence["playbackEnd"], wanted.playback.1),
                "\(wanted.text): \(sentence)", sourceLocation: sourceLocation)
        #expect(sentence["coarse"] as? Bool == wanted.coarse, "\(wanted.text)", sourceLocation: sourceLocation)
    }
}

private func cues(_ items: [(Double, Double, String)]) -> [[String: Any]] {
    items.map { ["start": $0.0, "end": $0.1, "text": $0.2] }
}

@Test func transcriptSentencesSpanThePhrasesTheyCross() async throws {
    let client = try await TranscriptClient.start()
    let answer = try await client.post(["language": "en", "tracks": [["language": "en", "cues": cues([
        (10, 13.5, "When the rain finally stopped this morning,"),
        (13.5, 17, "we walked down to the old river"),
        (17, 20.5, "and watched the fishing boats."),
    ])]]])
    #expect(answer.status == 200)
    // 10.5 seconds of speech: more than one phrase, but one sentence over all three captions.
    #expect(((answer.body["phrases"] as? [Any])?.count ?? 0) >= 2)
    let text = "When the rain finally stopped this morning, we walked down to the old river and watched the fishing boats."
    try expectSentences(answer.body, text: text, [
        ExpectedSentence(text: text, range: (0, 106), start: 10, end: 20.5, playback: (8.62, 20.7), coarse: false),
    ])
    let atoms = try #require(answer.body["atoms"] as? [[String: Any]])
    #expect(atoms.map { $0["textStart"] as? Int } == [0, 44, 76])
    #expect(atoms.allSatisfy { $0["recognized"] as? Bool == false })
}

@Test func transcriptSentencesInsideOneHumanCaptionAreCoarse() async throws {
    let client = try await TranscriptClient.start()
    let answer = try await client.post(["language": "en", "tracks": [["language": "en", "cues": cues([
        (2, 5, "I missed it. Ana waved."),
    ])]]])
    // Both take the caption's bounds and window: its internal timing is unknown.
    try expectSentences(answer.body, text: "I missed it. Ana waved.", [
        ExpectedSentence(text: "I missed it.", range: (0, 12), start: 2, end: 5, playback: (0.62, 5.2), coarse: true),
        ExpectedSentence(text: "Ana waved.", range: (13, 23), start: 2, end: 5, playback: (0.62, 5.2), coarse: true),
    ])
}

@Test func transcriptSentencesKeepTitlesAndSplitAtSpeakerChanges() async throws {
    let client = try await TranscriptClient.start()
    let titled = try await client.post(["language": "en", "tracks": [["language": "en", "cues": cues([
        (3, 6, "Dr. Smith arrived. He sat down."),
    ])]]])
    try expectSentences(titled.body, text: "Dr. Smith arrived. He sat down.", [
        ExpectedSentence(text: "Dr. Smith arrived.", range: (0, 18), start: 3, end: 6, playback: (1.62, 6.2), coarse: true),
        ExpectedSentence(text: "He sat down.", range: (19, 31), start: 3, end: 6, playback: (1.62, 6.2), coarse: true),
    ])
    // Without punctuation, the >> mark alone ends the first speaker's sentence.
    let speakers = try await client.post(["language": "en", "tracks": [["language": "en", "cues": cues([
        (11, 13, "Are you coming"), (13, 14.5, ">> Yes, right now."),
    ])]]])
    try expectSentences(speakers.body, text: "Are you coming Yes, right now.", [
        ExpectedSentence(text: "Are you coming", range: (0, 14), start: 11, end: 13, playback: (9.62, 13.08), coarse: false),
        ExpectedSentence(text: "Yes, right now.", range: (15, 30), start: 13, end: 14.5, playback: (11.8, 14.7), coarse: false),
    ])
}

@Test func transcriptSentencesTakeRecognizedWordBounds() async throws {
    let client = try await TranscriptClient.start()
    // Rolling recognized captions: the first line stays on screen while the next begins.
    let rolling = #"""
    {"wireMagic":"pb3","events":[
    {"tStartMs":0,"dDurationMs":60000,"id":1,"wpWinPosId":1,"wsWinStyleId":1},
    {"tStartMs":1000,"dDurationMs":3000,"wWinId":1,"segs":[{"utf8":"we","acAsrConf":0},{"utf8":" went","tOffsetMs":300,"acAsrConf":0},{"utf8":" home.","tOffsetMs":600,"acAsrConf":0},{"utf8":" Then","tOffsetMs":1000,"acAsrConf":0},{"utf8":" it","tOffsetMs":1300,"acAsrConf":0}]},
    {"tStartMs":2600,"dDurationMs":1400,"wWinId":1,"aAppend":1,"segs":[{"utf8":"\n"}]},
    {"tStartMs":2600,"dDurationMs":3000,"wWinId":1,"segs":[{"utf8":"started","acAsrConf":0},{"utf8":" raining.","tOffsetMs":400,"acAsrConf":0}]}
    ]}
    """#
    let answer = try await client.post(["language": "en", "tracks": [
        ["language": "en", "kind": "recognized", "format": "json3", "body": rolling],
    ]])
    #expect(answer.status == 200)
    // "home." ends at its estimated 1.88 s; playback runs to the next word's start, 2.0 s.
    try expectSentences(answer.body, text: "we went home. Then it started raining.", [
        ExpectedSentence(text: "we went home.", range: (0, 13), start: 1, end: 1.88, playback: (0.7, 2.08), coarse: false),
        ExpectedSentence(text: "Then it started raining.", range: (14, 38), start: 2, end: 3.37, playback: (1.7, 3.57), coarse: false),
    ])
    let atoms = try #require(answer.body["atoms"] as? [[String: Any]])
    #expect(atoms.count == 7 && atoms.allSatisfy { $0["recognized"] as? Bool == true })
}

@Test func unpunctuatedRecognizedSentencesFollowThePhrases() async throws {
    let client = try await TranscriptClient.start()
    let answer = try await client.post(["language": "en", "tracks": [
        ["language": "en", "kind": "recognized", "format": "json3", "body": try captionFixture("english-recognized.json3")],
    ]])
    let phrases = try #require(answer.body["phrases"] as? [[String: Any]])
    let sentences = try #require(answer.body["sentences"] as? [[String: Any]])
    // No sentence punctuation at all: the planner's phrases are the best sentence guess.
    #expect(sentences.map { $0["text"] as? String } == phrases.map { $0["text"] as? String })
    for (sentence, phrase) in zip(sentences, phrases) {
        for key in ["textStart", "textEnd"] { #expect(sentence[key] as? Int == phrase[key] as? Int) }
        for key in ["start", "end", "playbackStart", "playbackEnd"] { #expect(close(sentence[key], phrase[key] as? Double ?? -1), "\(key)") }
        #expect(sentence["coarse"] as? Bool == false)
    }
    #expect(sentences.count == 3)
}

@Test func transcriptSentencesInJapaneseAndUkrainian() async throws {
    let client = try await TranscriptClient.start()
    let japanese = try await client.post(["language": "ja", "tracks": [["language": "ja", "cues": cues([
        (10, 13, "今日は晴れです。散歩に"), (13, 14.5, "行きましょう。"),
    ])]]])
    try expectSentences(japanese.body, text: "今日は晴れです。散歩に行きましょう。", [
        ExpectedSentence(text: "今日は晴れです。", range: (0, 8), start: 10, end: 13, playback: (8.62, 13.2), coarse: true),
        ExpectedSentence(text: "散歩に行きましょう。", range: (8, 18), start: 10, end: 14.5, playback: (8.62, 14.7), coarse: true),
    ])
    let ukrainian = try await client.post(["language": "uk", "tracks": [["language": "uk", "cues": cues([
        (20, 22, "Добрий день, друзі!"), (22.5, 25, "Сьогодні ми говоримо"), (25, 27, "про погоду."),
    ])]]])
    try expectSentences(ukrainian.body, text: "Добрий день, друзі! Сьогодні ми говоримо про погоду.", [
        ExpectedSentence(text: "Добрий день, друзі!", range: (0, 19), start: 20, end: 22, playback: (18.62, 22.2), coarse: false),
        ExpectedSentence(text: "Сьогодні ми говоримо про погоду.", range: (20, 52), start: 22.5, end: 27, playback: (20.8, 27.2), coarse: false),
    ])
}

// MARK: - Transcript sentences are lookup sentences

@Test func eachTranscriptSentenceIsTheLookupSentenceOfItsWords() async throws {
    let client = try await TranscriptClient.start()
    // The Chrome companion sends a transcript sentence as a lookup's block: every word in it must
    // find that same sentence, so the card's sentence matches the excerpt and the clip.
    let requests: [(String, [String: Any])] = [
        ("en", ["language": "en", "cues": cues([
            (10, 13.5, "When the rain finally stopped this morning,"), (13.5, 17, "we walked down to the old river"),
            (17, 20.5, "and watched the fishing boats."),
        ])]),
        ("en", ["language": "en", "cues": cues([(2, 5, "I missed it. Ana waved.")])]),
        ("en", ["language": "en", "cues": cues([(3, 6, "Dr. Smith arrived. He sat down.")])]),
        ("en", ["language": "en", "cues": cues([(1, 4, "Mr. Smith went home."), (4, 7, "The U.S. Army waited. Then it left.")])]),
        ("en", ["language": "en", "cues": cues([(11, 13, "Are you coming"), (13, 14.5, ">> Yes, right now.")])]),
        ("en", ["language": "en", "kind": "captions", "body": try captionFixture("english.srv1.xml")]),
        ("en", ["language": "en", "kind": "captions", "body": try captionFixture("english.srv3.xml")]),
        ("en", ["language": "en", "body": try captionFixture("lecture.srt")]),
        ("en", ["language": "en", "kind": "recognized", "format": "json3", "body": try captionFixture("english-recognized.json3")]),
        ("ja", ["language": "ja", "kind": "recognized", "format": "json3", "body": try captionFixture("japanese-recognized.json3")]),
        ("ja", ["language": "ja", "cues": cues([(10, 13, "今日は晴れです。散歩に"), (13, 14.5, "行きましょう。")])]),
        ("uk", ["language": "uk", "body": try captionFixture("ukrainian.vtt")]),
        ("uk", ["language": "uk", "cues": cues([
            (20, 22, "Добрий день, друзі!"), (22.5, 25, "Сьогодні ми говоримо"), (25, 27, "про погоду."),
        ])]),
        ("es", ["language": "es", "kind": "captions", "format": "json3", "body": try captionFixture("spanish-captions.json3")]),
    ]
    var checked = 0
    for (language, track) in requests {
        let answer = try await client.post(["language": language, "tracks": [track]])
        #expect(answer.status == 200, "\(language): \(answer.body)")
        let sentences = try #require(answer.body["sentences"] as? [[String: Any]])
        #expect(!sentences.isEmpty, "\(language)")
        let segmenter = ReadingSegmenter(language: language)
        for sentence in sentences {
            let text = try #require(sentence["text"] as? String)
            let units = Array(text.utf16)
            for word in segmenter.wordLike(text) {
                let expression = String(decoding: units[word.index ..< word.end], as: UTF16.self)
                let context = segmenter.context(in: text, start: word.index, end: word.end, expression: expression)
                #expect(context.sentence == text, "\(language): \(expression) in \(text)")
                checked += 1
            }
        }
    }
    #expect(checked > 100)
}
