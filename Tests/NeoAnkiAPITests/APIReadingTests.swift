import Foundation
import NeoAnkiTestSupport
@testable import NeoAnkiAPI
import NeoAnkiCore
import NeoAnkiReading
import NeoAnkiVocabularyKit
import Testing

// Reading Mode's endpoints over the reading corpus and its fixture packs. Their answers are the
// NeoAnkiReading library's, and so the Chrome companion's JavaScript goldens
// (Tests/NeoAnkiReadingTests/Fixtures and Lookup/Fixtures, docs/testing/reading-parity.md).

private let readingFixtures = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("NeoAnkiReadingTests", isDirectory: true)

private func readingJSON(_ path: String) throws -> Any {
    try JSONSerialization.jsonObject(with: Data(contentsOf: readingFixtures.appendingPathComponent(path)))
}

private let corpusPacks = ["en": "fixture.oewn.en", "ja": "fixture.jmdict.ja-en", "uk": "fixture.kaikki.uk"]

private func blocks(_ texts: [String]) -> [[String: Any]] {
    texts.enumerated().map { ["id": "\($0.offset)", "text": $0.element] }
}

private func decode<T: Decodable>(_ type: T.Type, _ value: Any?) throws -> T {
    try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: try #require(value)))
}

/// A unit as the golden files write it: [start, end, kind, state, countable, forms, judgmentLemma].
private func compact(_ unit: [String: Any]) -> String {
    let kind = ["word": "w", "compound": "c", "phrase": "p"][unit["kind"] as? String ?? ""] ?? "?"
    let lemma = (unit["judgmentLemma"] as? String).map { "\"\($0)\"" } ?? "null"
    let countable = unit["countable"] as? Bool == true ? 1 : 0
    return "[\(unit["start"]!),\(unit["end"]!),\(kind),\(unit["state"]!),\(countable),\(unit["forms"] as? [String] ?? []),\(lemma)]"
}

private func compactGolden(_ value: Any) -> String {
    let unit = value as! [Any]
    let lemma = (unit[6] as? String).map { "\"\($0)\"" } ?? "null"
    return "[\(unit[0]),\(unit[1]),\(unit[2]),\(unit[3]),\(unit[4]),\(unit[5] as! [String]),\(lemma)]"
}

/// A compact unit, without forms and lemma when it is not counted.
private func uncounted(_ unit: String) -> String {
    let parts = unit.split(separator: ",", maxSplits: 5)
    guard parts.count == 6, parts[4] == "0" else { return unit }
    return parts.prefix(5).joined(separator: ",") + "]"
}

/// Every key a response writes is declared by its schema, every required key is present, and
/// nested objects and arrays of schema references follow theirs.
private func expectConforms(_ value: Any, schema name: String, path: String = "") throws {
    let root = try #require(JSONSerialization.jsonObject(with: APIOpenAPI.document) as? [String: Any])
    let schemas = try #require((root["components"] as? [String: Any])?["schemas"] as? [String: Any])
    func check(_ value: Any, _ schema: [String: Any], _ path: String) {
        if let reference = schema["$ref"] as? String {
            let name = String(reference.split(separator: "/").last!)
            guard let resolved = schemas[name] as? [String: Any] else { Issue.record("\(path): no schema \(name)"); return }
            return check(value, resolved, path)
        }
        if schema["type"] as? String == "object", let properties = schema["properties"] as? [String: [String: Any]] {
            guard let object = value as? [String: Any] else { Issue.record("\(path): not an object"); return }
            #expect(Set(object.keys).isSubset(of: Set(properties.keys)), "\(path): \(object.keys.sorted())")
            #expect(Set(schema["required"] as? [String] ?? []).isSubset(of: Set(object.keys)), "\(path): \(object.keys.sorted())")
            for (key, child) in object { if let property = properties[key] { check(child, property, "\(path)/\(key)") } }
        }
        if schema["type"] as? String == "array", let items = schema["items"] as? [String: Any] {
            guard let array = value as? [Any] else { Issue.record("\(path): not an array"); return }
            for (index, element) in array.prefix(50).enumerated() { check(element, items, "\(path)/\(index)") }
        }
    }
    check(value, ["$ref": "#/components/schemas/\(name)"], path.isEmpty ? name : path)
}

// MARK: - Analysis

/// Without Known Words, the endpoint's units, coverage, and "mark the rest" for every corpus
/// text are the JavaScript's, sent whole or in screen-sized batches.
@Test(arguments: ["en", "uk", "ja"])
func readingAnalysisMatchesTheJavaScriptGoldens(language: String) async throws {
    let reader = try await Reader.start()
    let golden = try #require(try readingJSON("Fixtures/js-golden-\(language).json") as? [String: Any])
    let goldenTexts = try #require(golden["texts"] as? [[String: Any]])
    let texts = try ReadingCorpus.texts(language)
    #expect(texts.map(\.slug) == goldenTexts.map { $0["slug"] as? String })
    var units = 0
    for (text, goldenText) in zip(texts, goldenTexts) {
        let goldenBlocks = try #require(goldenText["blocks"] as? [[String: Any]])
        let rest = try #require((goldenText["rest"] as? [String: [String: Any]])?["plain"])
        let touched = try #require(rest["touched"] as? [String])
        let response = try await reader.call(.post, "/v1/reading/analysis", json: [
            "language": language, "packId": corpusPacks[language]!, "blocks": blocks(text.blocks),
            "restOfPage": ["touched": touched],
        ])
        #expect(response.status == 200, "\(text.slug): \(String(describing: response.body))")
        let body = try #require(response.body as? [String: Any])
        #expect(body["packIds"] as? [String] == [corpusPacks[language]!])
        let analysed = try #require(body["blocks"] as? [[String: Any]])
        #expect(analysed.map { $0["id"] as? String } == text.blocks.indices.map { "\($0)" })
        for (index, (block, goldenBlock)) in zip(analysed, goldenBlocks).enumerated() {
            // The recorded forms cover the words Reading Mode counts; a Japanese particle the
            // goldens did not record (など) has the live pack's forms here, so units that are not
            // counted are compared without their forms.
            let expected = ((goldenBlock["units"] as? [String: Any])?["plain"] as? [Any] ?? []).map(compactGolden).map(uncounted)
            let actual = (block["units"] as? [[String: Any]] ?? []).map(compact).map(uncounted)
            units += actual.count
            #expect(actual == expected, "\(text.slug)#\(index): JS \(expected.filter { !actual.contains($0) }) API \(actual.filter { !expected.contains($0) })")
        }
        let coverage = try #require((goldenText["coverage"] as? [String: [String: Any]])?["plain"])
        let actualCoverage = try #require(body["coverage"] as? [String: Any])
        for key in ["counted", "known", "newWords", "percent"] {
            #expect(actualCoverage[key] as? Int == coverage[key] as? Int, "\(text.slug): coverage \(key)")
        }
        // The page's touch() also shields each word of an opened expression; the goldens opened
        // single words, so the entries agree wherever that adds nothing.
        let entries = try decode([ReadingRestEntry].self, body["restOfPage"])
        let expectedEntries = (rest["entries"] as? [[String: Any]] ?? []).map { entry in
            let term = entry["term"] as? [String: String] ?? [:]
            return ReadingRestEntry(key: entry["key"] as? String ?? "", expression: term["expression"] ?? "", lemma: term["lemma"])
        }
        if NeoAnkiAPIService.touchedKeys(touched, language: language) == Set(touched) {
            #expect(entries == expectedEntries, "\(text.slug): mark the rest")
        } else {
            #expect(Set(entries.map(\.key)).isSubset(of: Set(expectedEntries.map(\.key))), "\(text.slug): mark the rest")
        }
        if text.slug == texts.first?.slug { try expectConforms(body, schema: "ReadingAnalysis") }

        // Screen-sized batches, last screen first, give the same units as the whole page.
        var batched: [String: Any] = [:]
        for start in stride(from: 0, to: text.blocks.count, by: 5).reversed() {
            let slice = Array(blocks(text.blocks)[start ..< min(text.blocks.count, start + 5)])
            let part = try await reader.call(.post, "/v1/reading/analysis",
                                             json: ["language": language, "packId": corpusPacks[language]!, "blocks": slice])
            #expect(part.status == 200)
            #expect((part.body as? [String: Any])?["restOfPage"] == nil)
            for block in (part.body as? [String: Any])?["blocks"] as? [[String: Any]] ?? [] {
                batched[block["id"] as? String ?? ""] = block["units"]
            }
        }
        for block in analysed {
            let id = block["id"] as? String ?? ""
            #expect((batched[id] as? [[String: Any]])?.map(compact) == (block["units"] as? [[String: Any]])?.map(compact),
                    "\(text.slug)#\(id): batches")
        }
    }
    #expect(units > 1_000)
}

/// With Known Words the reader judged, the endpoint answers as the library does over the same
/// snapshot and the pack's recorded dictionary forms. Analyzing again after a judgment asks
/// the packs nothing new.
@Test(arguments: ["en", "uk", "ja"])
func readingAnalysisMatchesTheLibraryWithJudgedKnownWords(language: String) async throws {
    let reader = try await Reader.start()
    let golden = try #require(try readingJSON("Fixtures/js-golden-\(language).json") as? [String: Any])
    let learner = try #require((golden["snapshots"] as? [String: Any])?["learner"] as? [String: Any])
    let expressions = try #require(learner["expressions"] as? [String: String])
    let lemmas = try #require(learner["lemmas"] as? [String: String])
    // The learner's words, judged as the panel would (learning has no judgment: not known).
    let judgments = ["known": "known", "learning": "unfamiliar", "unfamiliar": "unfamiliar", "ignored": "ignored"]
    try await reader.judge(expressions.sorted { $0.key < $1.key }.map { key, state in
        (key, lemmas[key] == nil ? nil : key, judgments[state] ?? "known")
    }, language: language)
    let snapshot = try await reader.snapshot(language)
    // The library reads the same pack in place; where the goldens recorded its forms, they agree.
    let pack = try #require(try await reader.api.vocabularyLibrary.readingPacks().first { $0.representation.id == corpusPacks[language]! }?.pack)
    let recorded = try ReadingCorpus.recordedForms(pack: corpusPacks[language]!)
    let library = ReadingAnalyzer(language: language, knownWords: ReadingKnownWords(snapshot), resolveForms: { keys in
        var forms: [String: [String]] = [:]
        for start in stride(from: 0, to: keys.count, by: VocabularyPack.maximumResolvedWords) {
            let chunk = Array(keys[start ..< min(keys.count, start + VocabularyPack.maximumResolvedWords)])
            forms.merge(try await pack.resolveDictionaryForms(of: chunk, language: language)) { first, _ in first }
        }
        for key in Set(keys) { if let value = recorded[key] { #expect(forms[key] == value, "\(key)") } }
        return forms
    })
    for text in try ReadingCorpus.texts(language) {
        let response = try await reader.call(.post, "/v1/reading/analysis", json: [
            "language": language, "packId": corpusPacks[language]!, "blocks": blocks(text.blocks),
        ])
        #expect(response.status == 200)
        let body = try #require(response.body as? [String: Any])
        #expect(body["version"] as? String == snapshot.version)
        let expected = try await library.analyze(text.blocks.enumerated().map { ReadingBlock(id: "\($0.offset)", text: $0.element) })
        #expect(try decode([ReadingBlockAnalysis].self, body["blocks"]) == expected.blocks, "\(text.slug)")
        #expect(try decode(ReadingCoverage.self, body["coverage"]) == expected.coverage, "\(text.slug)")
    }

    // A judgment changes the snapshot; analyzing every text again finds every form cached.
    let cached = await reader.api.readingCaches.cachedFormCount()
    #expect(cached > 0)
    let word = try #require(try ReadingCorpus.wordCounts()[language]?.keys.sorted().first { expressions[$0] == nil })
    try await reader.judge([(word, nil, "known")], language: language)
    let after = try await reader.snapshot(language)
    #expect(after.version != snapshot.version)
    for text in try ReadingCorpus.texts(language) {
        let again = try await reader.call(.post, "/v1/reading/analysis", json: [
            "language": language, "packId": corpusPacks[language]!, "blocks": blocks(text.blocks),
        ])
        #expect((again.body as? [String: Any])?["version"] as? String == after.version)
    }
    #expect(await reader.api.readingCaches.cachedFormCount() == cached)
}

// MARK: - Lookups

/// Every lookupSamples case answers as the JavaScript did: meanings, notes, the lemma, and
/// One-Click's entries and meaning.
@Test func readingLookupsMatchTheJavaScriptGoldens() async throws {
    let reader = try await Reader.start()
    let golden = try #require(try readingJSON("Lookup/Fixtures/js-lookup-samples.json") as? [String: Any])
    let meaningLanguage = try #require(golden["meaningLanguage"] as? String)
    let sources = try #require(golden["sources"] as? [String])
    let cases = try #require(golden["cases"] as? [[String: Any]])
    #expect(cases.count > 800)
    var mismatches: [String] = []
    for value in cases {
        let text = try #require(value["text"] as? String)
        let language = try #require(value["language"] as? String)
        let pack = try #require(value["pack"] as? String)
        let initial = value["initial"] as? Bool ?? false
        let expected = try #require(value["expected"] as? [String: Any])
        let response = try await reader.call(.post, "/v1/reading/lookups", json: [
            "text": text, "language": language, "meaningLanguage": meaningLanguage, "packId": pack,
            "context": ["initial": initial],
        ])
        let name = "\(language) \(text)\(initial ? " (initial)" : "") in \(pack)"
        guard response.status == 200, let body = response.body as? [String: Any] else {
            mismatches.append("\(name): \(response.status)")
            continue
        }
        let meanings = (body["meanings"] as? [[String: Any]] ?? []).map { meaning in
            [meaning["meaning"] as? String ?? "", meaning["language"] as? String ?? "",
             (meaning["examples"] as? [[String: Any]] ?? []).map { "\($0["sentence"]!)|\($0["form"]!)|\($0["source"]!)" }.joined(separator: "\n")]
        }
        let expectedMeanings = (expected["meanings"] as? [[String: Any]] ?? []).map { meaning in
            [meaning["meaning"] as? String ?? "", meaning["language"] as? String ?? "",
             (meaning["examples"] as? [[String: Any]] ?? []).map { "\($0["sentence"]!)|\($0["form"]!)|\(sources[$0["source"] as? Int ?? 0])" }
                .joined(separator: "\n")]
        }
        var differences: [String] = []
        if meanings != expectedMeanings { differences.append("meanings") }
        if body["note"] as? String != expected["note"] as? String { differences.append("note") }
        if body["automatic"] as? Bool != expected["automatic"] as? Bool { differences.append("automatic") }
        if body["lemma"] as? String != expected["lemma"] as? String { differences.append("lemma") }
        let oneClick = body["oneClick"] as? [String: Any], expectedOneClick = expected["oneClick"] as? [String: Any]
        if oneClick?["spelling"] as? String != expectedOneClick?["spelling"] as? String
            || oneClick?["entryIDs"] as? [String] != expectedOneClick?["entries"] as? [String] { differences.append("One-Click") }
        if body["oneClickMeaning"] as? String ?? "" != expected["oneClickMeaning"] as? String ?? "" { differences.append("One-Click meaning") }
        if !differences.isEmpty { mismatches.append("\(name): \(differences.joined(separator: ", "))") }
        if mismatches.isEmpty, value["text"] as? String == "said" { try expectConforms(body, schema: "ReadingLookup") }
    }
    #expect(mismatches.isEmpty, "\(mismatches.count) of \(cases.count) differ:\n\(mismatches.prefix(20).joined(separator: "\n"))")
}

/// A lookup with its block finds the selection's sentence context as the JavaScript did, and
/// uses it to tell whether a capitalized word starts its sentence. The key, forms, judgment
/// lemma, and state are what the page's unit has.
@Test func readingLookupsTakeTheirContextFromTheBlock() async throws {
    let reader = try await Reader.start()
    for language in ["en", "uk", "ja"] {
        let golden = try #require(try readingJSON("Fixtures/js-golden-\(language).json") as? [String: Any])
        let texts = try ReadingCorpus.texts(language)
        for (text, goldenText) in zip(texts, golden["texts"] as? [[String: Any]] ?? []).prefix(2) {
            for context in (goldenText["contexts"] as? [[String: Any]] ?? []).prefix(6) {
                let block = text.blocks[context["block"] as? Int ?? 0]
                let start = context["start"] as? Int ?? 0, end = context["end"] as? Int ?? 0
                let units = Array(block.utf16)
                let expression = ReadingSegmenter.trim(String(decoding: units[start ..< end], as: UTF16.self))
                let response = try await reader.call(.post, "/v1/reading/lookups", json: [
                    "text": expression, "language": language, "meaningLanguage": "en", "packId": corpusPacks[language]!,
                    "context": ["block": ["text": block, "start": start, "end": end]],
                ])
                #expect(response.status == 200)
                let body = try #require(response.body as? [String: Any])
                let actual = try decode(ReadingContext.self, body["context"])
                let expected = ReadingContext(sentence: context["sentence"] as? String ?? "", occurrence: context["occurrence"] as? Int ?? 0,
                                              prefix: context["prefix"] as? String ?? "", suffix: context["suffix"] as? String ?? "",
                                              initial: context["initial"] as? Bool ?? false)
                #expect(actual == expected, "\(text.slug) \(start)..<\(end)")
                #expect(body["key"] as? String == ReadingText.matchKey(expression, language: language))
                #expect(body["state"] as? String == "unassessed")
            }
        }
    }

    // "He" starting its sentence is the pronoun; inside one, the pack's capitalized entries.
    let first = try await reader.call(.post, "/v1/reading/lookups", json: [
        "text": "He", "language": "en", "packId": "fixture.oewn.en",
        "context": ["block": ["text": "He said so.", "start": 0, "end": 2]],
    ])
    let inside = try await reader.call(.post, "/v1/reading/lookups", json: [
        "text": "He", "language": "en", "packId": "fixture.oewn.en", "context": ["before": "and then "],
    ])
    let library = try await libraryLookup(reader, text: "He", language: "en", pack: "fixture.oewn.en", initial: true)
    #expect((first.body as? [String: Any])?["note"] as? String == library.note)
    #expect(((first.body as? [String: Any])?["context"] as? [String: Any])?["initial"] as? Bool == true)
    let insideLibrary = try await libraryLookup(reader, text: "He", language: "en", pack: "fixture.oewn.en", initial: false)
    #expect((inside.body as? [String: Any])?["note"] as? String == insideLibrary.note)
    #expect((inside.body as? [String: Any])?["context"] == nil)

    // The judgment lemma and state follow the unit: "was" is "be", known once "be" is.
    try await reader.judge([("be", "be", "known")], language: "en")
    let was = try await reader.call(.post, "/v1/reading/lookups", json: ["text": "was", "language": "en", "packId": "fixture.oewn.en"])
    let wasBody = try #require(was.body as? [String: Any])
    #expect(wasBody["forms"] as? [String] == ["be"])
    #expect(wasBody["judgmentLemma"] as? String == "be")
    #expect(wasBody["state"] as? String == "known")
    let analysis = try await reader.call(.post, "/v1/reading/analysis",
                                         json: ["language": "en", "packId": "fixture.oewn.en", "blocks": [["id": "a", "text": "It was."]]])
    let unit = ((((analysis.body as? [String: Any])?["blocks"] as? [[String: Any]])?.first?["units"]) as? [[String: Any]])?
        .first { $0["text"] as? String == "was" }
    #expect(unit?["state"] as? String == "known")
    #expect(unit?["judgmentLemma"] as? String == "be")
}

/// The library's answer over the reader's installed packs.
private func libraryLookup(_ reader: Reader, text: String, language: String, pack: String, initial: Bool) async throws
    -> ReadingLookupResult {
    let installed = try await reader.api.vocabularyLibrary.readingPacks().map { VocabularyPackReadingDictionary(pack: $0.pack) }
    let lookup = ReadingLookup(selected: installed.first { $0.id == pack }, installed: installed)
    return await lookup.lookUp(ReadingLookupRequest(text: text, language: language, meaningLanguage: "en",
                                                    context: ReadingLookupContext(initial: initial)))
}

// MARK: - Placement

@Test func readingPlacementPlansTheTopWordsToMark() async throws {
    let root = TestTemporaryDirectory.url.appendingPathComponent("reading-placement-\(UUID().uuidString)/Vocabulary Packs", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    // Stress-marked Ukrainian words, most frequent first.
    let words = ["ха́та", "кни́жка", "ліс", "вода́", "мі́сто", "село́"]
    var bytes = Data()
    for (index, word) in words.enumerated() {
        let entry = LexicalEntry(id: "uk:\(index)", language: "uk", canonicalForm: LexicalForm(text: LocalizedText(word, language: "uk")),
                                 senses: [LexicalSense(id: "s", definitions: [Definition(text: LocalizedText("meaning", language: "en"))])],
                                 frequency: Double(100 - index * 10))
        bytes.append(try JSONEncoder().encode(entry))
        bytes.append(0x0A)
    }
    let jsonl = root.deletingLastPathComponent().appendingPathComponent("uk.jsonl")
    try bytes.write(to: jsonl)
    _ = try VocabularyPackCompiler.compile(jsonlURL: jsonl, to: root.appendingPathComponent("uk.neovocab", isDirectory: true),
                                           descriptor: .init(id: "placement.uk", title: "Placement", languages: ["uk"],
                                                             capabilities: [.lexicon, .frequency]))
    let store = try ItemStore(databaseURL: root.deletingLastPathComponent().appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    let api = NeoAnkiAPIService(store: store, authorization: APIAuthorizationStore(persistence: InMemoryAPICredentialPersistence()),
                                pairingApprover: ApproveAllPairings(), applicationVersion: "test", vocabularyRootURL: root)
    let token = try await pair(api, scopes: ["known-words.read", "known-words.write", "vocabulary.read"])
    let reader = Reader(api: api, store: store, token: token, origin: nil)
    try await reader.judge([("ліс", "ліс", "unfamiliar")], language: "uk")

    func plan(_ bands: [[String: Any]], pack: String = "placement.uk") async throws -> (status: Int, body: [String: Any]) {
        let response = try await reader.call(.post, "/v1/reading/placements", json: ["language": "uk", "packId": pack, "bands": bands])
        return (response.status, response.body as? [String: Any] ?? [:])
    }
    // Known 2 of 2 in the first band, 4 of 5 in the second: both are marked; 1 of 2 in the third stops.
    let planned = try await plan([
        ["end": 2, "sample": 2, "known": 2],
        ["end": 5, "sample": 5, "known": 4, "unknown": ["мі́сто"]],
        ["end": 6, "sample": 2, "known": 1],
    ])
    #expect(planned.status == 200)
    try expectConforms(planned.body, schema: "ReadingPlacement")
    #expect(planned.body["target"] as? Int == 5)
    #expect(planned.body["total"] as? Int == 6)
    let entries = planned.body["entries"] as? [[String: Any]] ?? []
    // ліс has a status and мі́сто was left unticked; the expression drops stress marks, the lemma keeps them.
    #expect(entries.map { ($0["term"] as? [String: Any])?["lemma"] as? String } == ["ха́та", "кни́жка", "вода́"])
    #expect(entries.map { ($0["term"] as? [String: Any])?["expression"] as? String } == ["хата", "книжка", "вода"])
    #expect(entries.allSatisfy { $0["judgment"] as? String == "known" })
    let none = try await plan([["end": 2, "sample": 2, "known": 1]])
    #expect(none.body["target"] as? Int == 0 && (none.body["entries"] as? [Any])?.isEmpty == true)
    #expect(try await plan([["end": 2, "sample": 2, "known": 3]]).status == 422)
    #expect(try await plan([["end": 5, "sample": 2, "known": 2], ["end": 2, "sample": 2, "known": 2]]).status == 422)
    #expect(try await plan([]).status == 422)
    #expect(try await plan([["end": 2, "sample": 2, "known": 2]], pack: "missing").status == 404)
}

// MARK: - Contract

@Test func readingEndpointsEnforceScopesLimitsAndAdvertiseTheirCapability() async throws {
    let reader = try await Reader.start()
    let meta = await reader.api.handle(request(.get, "/v1/meta"))
    #expect((try jsonObject(meta)["capabilities"] as? [String])?.contains("reading.analysis") == true)

    let block = ["language": "en", "blocks": [["id": "a", "text": "The cat sat."]]] as [String: Any]
    func status(_ path: String, _ json: Any, token: String? = nil) async throws -> (Int, [String: Any]) {
        var headers = ["Host": "127.0.0.1:8766", "Authorization": "Bearer \(token ?? reader.token)", "Content-Type": "application/json"]
        if token == nil { headers["Origin"] = Reader.origin }
        let body = try JSONSerialization.data(withJSONObject: json)
        let response = await reader.api.handle(APIRequest(method: .post, path: path, headers: headers, body: body))
        #expect(response.headers["X-NeoAnki-Change-Cursor"] == nil)
        return (response.status, (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] ?? [:])
    }
    let pointer = { (body: [String: Any]) in (body["errors"] as? [[String: Any]])?.first?["pointer"] as? String }

    // Scopes: analysis and placements read Known Words; lookups read the packs, with state only
    // for a client that may also read Known Words.
    let vocabularyOnly = try await pair(reader.api, scopes: ["vocabulary.read"])
    let knownWordsOnly = try await pair(reader.api, scopes: ["known-words.read"])
    let denied = try await status("/v1/reading/analysis", block, token: vocabularyOnly)
    #expect(denied.0 == 403 && denied.1["requiredScope"] as? String == "known-words.read")
    let deniedPlacement = try await status("/v1/reading/placements",
                                           ["language": "en", "packId": "fixture.oewn.en", "bands": [["end": 1, "sample": 1, "known": 1]]],
                                           token: vocabularyOnly)
    #expect(deniedPlacement.0 == 403)
    #expect(try await status("/v1/reading/analysis", block, token: knownWordsOnly).0 == 200)
    let lookup = ["text": "cat", "language": "en", "packId": "fixture.oewn.en"]
    let deniedLookup = try await status("/v1/reading/lookups", lookup, token: knownWordsOnly)
    #expect(deniedLookup.0 == 403 && deniedLookup.1["requiredScope"] as? String == "vocabulary.read")
    let stateless = try await status("/v1/reading/lookups", lookup, token: vocabularyOnly)
    #expect(stateless.0 == 200 && stateless.1["state"] == nil && !(stateless.1["meanings"] as? [Any] ?? []).isEmpty)
    #expect(try await status("/v1/reading/lookups", lookup).1["state"] as? String == "unassessed")

    // Without a selected pack, or with one not installed, forms come from the language's packs with morphology.
    for packID in [nil, "missing.pack"] as [String?] {
        var body = block
        if let packID { body["packId"] = packID }
        let answer = try await status("/v1/reading/analysis", body)
        #expect(answer.0 == 200 && answer.1["packIds"] as? [String] == ["fixture.oewn.en"])
    }
    let swahili = try await status("/v1/reading/analysis", ["language": "sw", "blocks": [["id": "a", "text": "Habari yako"]]])
    #expect(swahili.0 == 200 && (swahili.1["packIds"] as? [String])?.isEmpty == true)
    #expect((swahili.1["coverage"] as? [String: Any])?["counted"] as? Int == 2)

    // Validation.
    let invalid: [(Any, String)] = [
        (["language": "en", "blocks": []] as [String: Any], "/blocks"),
        (["language": "", "blocks": [["id": "a", "text": "x"]]] as [String: Any], "/language"),
        (["language": "en", "blocks": [["id": "a", "text": "x"], ["id": "a", "text": "y"]]] as [String: Any], "/blocks/1/id"),
        (["language": "en", "blocks": [["id": "", "text": "x"]]] as [String: Any], "/blocks/0/id"),
        (["language": "en", "blocks": [["id": "a", "text": "x"]], "limit": 1] as [String: Any], "/limit"),
        (["language": "en", "packId": "", "blocks": [["id": "a", "text": "x"]]] as [String: Any], "/packId"),
    ]
    for (body, expected) in invalid {
        let answer = try await status("/v1/reading/analysis", body)
        #expect(answer.0 == 422 && pointer(answer.1) == expected, "\(expected): \(answer)")
    }
    #expect(try await status("/v1/reading/analysis", ["language": "en"]).0 == 422)
    let invalidLookups: [([String: Any], String)] = [
        (["text": "  ", "language": "en"], "/text"),
        (["text": "cat", "language": "en", "meaningLanguage": ""], "/meaningLanguage"),
        (["text": "cat", "language": "en", "context": ["block": ["text": "cat", "start": 2, "end": 1]]], "/context/block"),
        (["text": "cat", "language": "en", "context": ["block": ["text": "cat", "start": 0, "end": 4]]], "/context/block"),
        (["text": "cat", "language": "en", "sense": "x"], "/sense"),
    ]
    for (body, expected) in invalidLookups {
        let answer = try await status("/v1/reading/lookups", body)
        #expect(answer.0 == 422 && pointer(answer.1) == expected, "\(expected): \(answer)")
    }

    // Limits: blocks, characters, and touched expressions.
    let manyBlocks = (0 ... APIReadingLimits.maximumBlocks).map { ["id": "\($0)", "text": "a"] }
    let tooMany = try await status("/v1/reading/analysis", ["language": "en", "blocks": manyBlocks])
    #expect(tooMany.0 == 413 && tooMany.1["code"] as? String == "payload_too_large")
    let long = String(repeating: "cat ", count: APIReadingLimits.maximumCharacters / 4) + "x"
    #expect(try await status("/v1/reading/analysis", ["language": "en", "blocks": [["id": "a", "text": long]]]).0 == 413)
    let touched = Array(repeating: "cat", count: APIReadingLimits.maximumTouched + 1)
    #expect(try await status("/v1/reading/analysis", block.merging(["restOfPage": ["touched": touched]]) { _, new in new }).0 == 413)
    let bigBlock = String(repeating: "a", count: APIReadingLimits.maximumContextCharacters + 1)
    #expect(try await status("/v1/reading/lookups", ["text": "a", "language": "en", "context": ["block": ["text": bigBlock, "start": 0, "end": 1]]]).0 == 413)
    // The most text one request accepts is analyzed.
    let largest = String(repeating: "cat ", count: APIReadingLimits.maximumCharacters / 4)
    let accepted = try await status("/v1/reading/analysis", ["language": "en", "blocks": [["id": "a", "text": largest]]])
    #expect(accepted.0 == 200 && (accepted.1["coverage"] as? [String: Any])?["counted"] as? Int == APIReadingLimits.maximumCharacters / 4)
}

@Test func readingEndpointsAreRegisteredAsReadOnlyVocabularyOperations() throws {
    let root = try #require(JSONSerialization.jsonObject(with: APIOpenAPI.document) as? [String: Any])
    let paths = try #require(root["paths"] as? [String: [String: Any]])
    for (path, handler, scope, request, response) in [
        ("/v1/reading/analysis", APIEndpointHandler.analyzeReading, "known-words.read", "ReadingAnalysisInput", "ReadingAnalysis"),
        ("/v1/reading/lookups", .lookUpReading, "vocabulary.read", "ReadingLookupInput", "ReadingLookup"),
        ("/v1/reading/placements", .planReadingPlacement, "known-words.read", "ReadingPlacementInput", "ReadingPlacement"),
    ] {
        let operation = try #require(paths[path]?["post"] as? [String: Any], "\(path)")
        #expect(operation["operationId"] as? String == handler.rawValue)
        #expect(operation["x-required-scope"] as? String == scope)
        #expect(operation["tags"] as? [String] == [APIEndpointGroup.vocabulary.rawValue])
        #expect((operation["parameters"] as? [[String: Any]] ?? []).isEmpty, "\(path) takes no idempotency key")
        let endpoint = try #require(APIOpenAPI.endpoint(for: path, method: .post))
        #expect(endpoint.requestSchema == request && endpoint.responseSchema == response)
        #expect(endpoint.successHeaders.isEmpty)
        #expect(handler.additionalDescription?.isEmpty == false)
    }
}
