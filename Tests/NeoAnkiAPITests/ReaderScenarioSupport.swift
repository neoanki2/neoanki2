import Foundation
import NeoAnkiTestSupport
@testable import NeoAnkiAPI
import NeoAnkiCore
import NeoAnkiReading
import NeoAnkiVocabularyKit
import Testing

/// The committed reading corpus and its vocabulary packs: real Open English WordNet, JMdict,
/// and Kaikki/Wiktionary entries for the words in public-domain English, Japanese, and
/// Ukrainian texts. See `Extensions/Chrome/tests/corpus/packs/manifest.json` for sources and
/// licenses. The packs are committed test inputs, built outside this repository.
enum ReadingCorpus {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Extensions/Chrome/tests/corpus", isDirectory: true)
    static let packsDirectory = directory.appendingPathComponent("packs", isDirectory: true)
    static let languages = ["en", "ja", "uk"]

    struct PackProvenance: Decodable {
        let sourceID: String
        let sourceName: String?
        let attribution: String?
        let license: String?
        let sourceURL: String

        var provenance: Provenance {
            Provenance(sourceID: sourceID, sourceName: sourceName, attribution: attribution, license: license, sourceURL: sourceURL)
        }
    }

    struct Pack: Decodable {
        let id: String
        let file: String
        let title: String
        let languages: [String]
        let targetLanguage: String?
        let hostLanguage: String?
        let capabilities: [String]
        let provenance: PackProvenance
        let exampleProvenance: PackProvenance
        /// The source of forms whose `p` is a record ID (English archaic spellings from Wiktionary).
        let formProvenance: PackProvenance?
        var language: String { languages[0] }
    }

    static func packs() throws -> [Pack] {
        struct Manifest: Decodable { let packs: [Pack] }
        return try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: packsDirectory.appendingPathComponent("manifest.json"))).packs
    }

    /// Paragraphs as Reading Mode sees them (corpus.mjs `paragraphs`): text between blank lines, trimmed.
    static func paragraphs(_ text: String) -> [String] {
        var blocks: [String] = []
        var current: [UInt16] = []
        let units = Array(text.utf16)
        var index = 0
        while index < units.count {
            if units[index] == 0x0A, index + 1 < units.count, units[index + 1] == 0x0A {
                blocks.append(String(decoding: current, as: UTF16.self))
                current = []
                while index < units.count, units[index] == 0x0A { index += 1 }
                continue
            }
            current.append(units[index])
            index += 1
        }
        blocks.append(String(decoding: current, as: UTF16.self))
        return blocks.map(ReadingSegmenter.trim).filter { !$0.isEmpty }
    }

    /// Each corpus text of `language`, in manifest order, as Reading Mode's blocks.
    static func texts(_ language: String) throws -> [(slug: String, blocks: [String])] {
        struct Manifest: Decodable {
            struct Text: Decodable { let slug: String; let language: String; let file: String }
            let texts: [Text]
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
        return try manifest.texts.filter { $0.language == language }.map { text in
            (text.slug, paragraphs(try String(contentsOf: directory.appendingPathComponent(text.file), encoding: .utf8)))
        }
    }

    /// The dictionary forms `pack` resolves, as recorded from it (packs/dictionary-forms.json).
    static func recordedForms(pack: String) throws -> [String: [String]] {
        let forms = try JSONDecoder().decode([String: [String: [String]]].self,
                                             from: Data(contentsOf: packsDirectory.appendingPathComponent("dictionary-forms.json")))
        return forms[pack] ?? [:]
    }

    /// Each language's corpus words, as Reading Mode keys them, with how often they occur.
    static func wordCounts() throws -> [String: [String: Int]] {
        try JSONDecoder().decode([String: [String: Int]].self,
                                 from: Data(contentsOf: packsDirectory.appendingPathComponent("corpus-words.json")))
    }

    /// The keys Reading Mode asks a language's pack to resolve: every corpus word; in Japanese,
    /// the runs of segmenter pieces that may join into one word (packs/japanese-spans.json); in
    /// other languages, the spellings of hyphenated compounds (packs/compound-spellings.json).
    static func requestedKeys() throws -> [String: [String]] {
        let spans = try JSONDecoder().decode([String].self,
                                             from: Data(contentsOf: packsDirectory.appendingPathComponent("japanese-spans.json")))
        let compounds = try JSONDecoder().decode([String: [String]].self,
                                                 from: Data(contentsOf: packsDirectory.appendingPathComponent("compound-spellings.json")))
        return try wordCounts().reduce(into: [:]) { result, entry in
            let extra = entry.key == "ja" ? spans : compounds[entry.key] ?? []
            result[entry.key] = Array(Set(entry.value.keys).union(extra)).sorted()
        }
    }

    /// One fixture line, written by `encode()` in the pack builder.
    private struct Line: Decodable {
        struct Form: Decodable {
            let t: String
            let k: String?
            let l: String?
            /// The form's own source: a whole provenance, or a record of the pack's `formProvenance`.
            let p: Provenance?
            let record: String?
            /// A JMdict reading's own BCCWJ count.
            let q: Double?
            init(from decoder: Decoder) throws {
                if let text = try? decoder.singleValueContainer().decode(String.self) {
                    t = text; k = "inflected"; l = ""; p = nil; record = nil; q = nil
                } else {
                    let container = try decoder.container(keyedBy: CodingKeys.self)
                    t = try container.decode(String.self, forKey: .t)
                    k = try container.decodeIfPresent(String.self, forKey: .k)
                    l = try container.decodeIfPresent(String.self, forKey: .l)
                    record = try? container.decodeIfPresent(String.self, forKey: .p)
                    p = record == nil ? try container.decodeIfPresent(Provenance.self, forKey: .p) : nil
                    q = try container.decodeIfPresent(Double.self, forKey: .q)
                }
            }
            private enum CodingKeys: String, CodingKey { case t, k, l, p, q }
        }
        struct Example: Decodable { let t: String; let e: String?; let o: Int?; let r: String?; let a: String?; let lic: String?; let u: String? }
        struct Sense: Decodable { let d: [String]; let dl: String?; let l: [String]?; let x: [Example]? }
        let id: String
        let w: String
        let k: String?
        let g: [[String]]?
        let f: [Form]?
        let ipa: [[String?]]?
        let s: [Sense]
        let r: String?
        let u: String?
        let fr: Double?
    }

    /// The real entries of `pack`, expanded from the compact fixture lines.
    static func entries(_ pack: Pack) throws -> [LexicalEntry] {
        let text = try String(contentsOf: packsDirectory.appendingPathComponent(pack.file), encoding: .utf8)
        let decoder = JSONDecoder()
        let base = pack.exampleProvenance
        return try text.split(separator: "\n").map { raw in
            let line = try decoder.decode(Line.self, from: Data(raw.utf8))
            let senses = line.s.enumerated().map { index, sense in
                LexicalSense(
                    id: "\(line.id):\(index + 1)",
                    definitions: sense.d.map { Definition(text: LocalizedText($0, language: sense.dl ?? "en")) },
                    examples: (sense.x ?? []).map { example in
                        UsageExample(
                            text: LocalizedText(example.t, language: pack.language),
                            target: example.e.map { exact in
                                ExampleTarget(exactText: exact, scalarRange: example.o.map {
                                    UnicodeScalarRange(location: $0, length: exact.unicodeScalars.count)
                                })
                            },
                            provenance: Provenance(
                                sourceID: base.sourceID, sourceName: base.sourceName, recordID: example.r,
                                attribution: example.a ?? base.attribution, license: example.lic ?? base.license,
                                sourceURL: example.u ?? base.sourceURL.replacingOccurrences(of: "{recordID}", with: example.r ?? "")
                            )
                        )
                    },
                    labels: sense.l ?? []
                )
            }
            return LexicalEntry(
                id: line.id, language: pack.language,
                canonicalForm: LexicalForm(
                    text: LocalizedText(line.w, language: pack.language), kind: line.k ?? "lemma",
                    grammaticalFeatures: (line.g ?? []).map { LexicalTrait(name: $0[0], value: $0[1]) }
                ),
                forms: (line.f ?? []).map { form in
                    LexicalForm(text: LocalizedText(form.t, language: form.l == "" ? pack.language : form.l), kind: form.k,
                                grammaticalFeatures: form.q.map { [LexicalTrait(name: "frequency", value: String(Int($0)))] } ?? [],
                                provenance: form.p ?? form.record.flatMap { record in
                                    pack.formProvenance.map { shared in
                                        Provenance(sourceID: shared.sourceID, sourceName: shared.sourceName, recordID: record,
                                                   attribution: shared.attribution, license: shared.license,
                                                   sourceURL: shared.sourceURL.replacingOccurrences(of: "{recordID}", with: record))
                                    }
                                })
                },
                pronunciations: (line.ipa ?? []).map { value in
                    Pronunciation(scheme: "ipa", label: value.count > 1 ? value[1] : nil,
                                  representations: [.text(LocalizedText(value[0] ?? ""))])
                },
                senses: senses,
                frequency: line.fr,
                provenance: Provenance(sourceID: pack.provenance.sourceID, sourceName: pack.provenance.sourceName,
                                       recordID: line.r, attribution: pack.provenance.attribution,
                                       license: pack.provenance.license, sourceURL: line.u ?? pack.provenance.sourceURL)
            )
        }
    }

    /// Compiled packs, built once per test process and copied (an APFS clone) for each test,
    /// because the service may keep caches next to the packs it serves.
    /// `withoutFrequencies` builds the packs as they were before JMdict priority tags became
    /// frequencies, like a pack installed from an older build.
    static func vocabularyRoot(withoutFrequencies: Bool = false) async throws -> URL {
        let template = try await (withoutFrequencies ? CompiledPacks.withoutFrequencies : CompiledPacks.shared).directory()
        let copy = TestTemporaryDirectory.url.appendingPathComponent("reader-scenario-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        let root = copy.appendingPathComponent("Vocabulary Packs", isDirectory: true)
        try FileManager.default.copyItem(at: template, to: root)
        return root
    }

    private actor CompiledPacks {
        static let shared = CompiledPacks(frequencies: true)
        static let withoutFrequencies = CompiledPacks(frequencies: false)
        private let frequencies: Bool
        private var compiled: Task<URL, Error>?
        init(frequencies: Bool) { self.frequencies = frequencies }

        func directory() async throws -> URL {
            if let compiled { return try await compiled.value }
            let frequencies = frequencies
            let task = Task<URL, Error> {
                let parent = TestTemporaryDirectory.url
                    .appendingPathComponent("reader-scenario-packs-\(UUID().uuidString)", isDirectory: true)
                let root = parent.appendingPathComponent("Vocabulary Packs", isDirectory: true)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let encoder = JSONEncoder()
                for pack in try ReadingCorpus.packs() {
                    var bytes = Data()
                    for var entry in try ReadingCorpus.entries(pack) {
                        if !frequencies {
                            entry.frequency = nil
                            for index in entry.forms.indices { entry.forms[index].grammaticalFeatures.removeAll { $0.name == "frequency" } }
                        }
                        bytes.append(try encoder.encode(entry))
                        bytes.append(0x0A)
                    }
                    let jsonl = parent.appendingPathComponent("\(pack.id).jsonl")
                    try bytes.write(to: jsonl)
                    _ = try VocabularyPackCompiler.compile(
                        jsonlURL: jsonl, to: root.appendingPathComponent("\(pack.id).neovocab", isDirectory: true),
                        descriptor: VocabularyPackDescriptor(
                            id: pack.id, title: pack.title, languages: pack.languages,
                            targetLanguage: pack.targetLanguage, hostLanguage: pack.hostLanguage,
                            capabilities: Set(pack.capabilities.compactMap(VocabularyCapability.init(rawValue:))),
                            provenance: pack.provenance.provenance
                        )
                    )
                    try FileManager.default.removeItem(at: jsonl)
                }
                return root
            }
            compiled = task
            return try await task.value
        }
    }
}

/// A reader paired as the Chrome companion, over a fresh library and the corpus packs.
struct Reader {
    static let origin = "chrome-extension://reader-scenario"
    let api: NeoAnkiAPIService
    let store: ItemStore
    let token: String
    var origin: String? = Reader.origin

    static func start(withoutFrequencies: Bool = false) async throws -> Reader {
        let root = try await ReadingCorpus.vocabularyRoot(withoutFrequencies: withoutFrequencies)
        let store = try ItemStore(databaseURL: root.deletingLastPathComponent().appendingPathComponent("library.sqlite"))
        try await store.bootstrap()
        let api = NeoAnkiAPIService(
            store: store, authorization: APIAuthorizationStore(persistence: InMemoryAPICredentialPersistence()),
            pairingApprover: ApproveAllPairings(), applicationVersion: "test", vocabularyRootURL: root
        )
        let token = try await pair(api, scopes: ["library.read", "items.write", "vocabulary.read", "known-words.read", "known-words.write"],
                                   origin: origin)
        return Reader(api: api, store: store, token: token)
    }

    func call(_ method: APIHTTPMethod, _ path: String, query: [String: [String]] = [:], key: String? = nil,
              ifMatch: String? = nil, json: Any? = nil) async throws -> (status: Int, body: Any?, headers: [String: String]) {
        var headers = ["Host": "127.0.0.1:8766", "Authorization": "Bearer \(token)"]
        if let origin { headers["Origin"] = origin }
        if let key { headers["Idempotency-Key"] = key }
        if let ifMatch { headers["If-Match"] = ifMatch }
        var body = Data()
        if let json {
            headers["Content-Type"] = "application/json"
            body = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        }
        let response = await api.handle(APIRequest(method: method, path: path, query: query, headers: headers, body: body))
        let decoded = response.body.isEmpty ? nil : try? JSONSerialization.jsonObject(with: response.body)
        return (response.status, decoded, response.headers)
    }

    /// `POST /v1/vocabulary-packs/{id}/dictionary-forms`, in the companion's 2,000-word chunks.
    func dictionaryForms(pack: String, language: String, words: [String]) async throws -> [String: [String]] {
        var result: [String: [String]] = [:]
        for start in stride(from: 0, to: words.count, by: 2_000) {
            let chunk = Array(words[start ..< min(words.count, start + 2_000)])
            let response = try await call(.post, "/v1/vocabulary-packs/\(pack)/dictionary-forms",
                                          json: ["language": language, "words": chunk])
            #expect(response.status == 200, "dictionary-forms \(pack): \(String(describing: response.body))")
            let data = (response.body as? [String: Any])?["data"] as? [String: [String]] ?? [:]
            result.merge(data) { first, _ in first }
        }
        return result
    }

    /// `GET /v1/vocabulary-packs/{id}/entries?mode=exact`, the exact lookup of an API client.
    func lookUp(_ word: String, pack: String, language: String, limit: Int = 20) async throws -> [[String: Any]] {
        let response = try await call(.get, "/v1/vocabulary-packs/\(pack)/entries",
                                      query: ["query": [word], "mode": ["exact"], "language": [language], "limit": [String(limit)]])
        #expect(response.status == 200, "lookup \(word): \(String(describing: response.body))")
        return (response.body as? [String: Any])?["data"] as? [[String: Any]] ?? []
    }

    func snapshot(_ language: String) async throws -> VocabularySnapshot {
        let response = try await call(.get, "/v1/known-words/snapshot", query: ["language": [language]])
        #expect(response.status == 200)
        return try JSONDecoder().decode(VocabularySnapshot.self, from: JSONSerialization.data(withJSONObject: response.body ?? [:]))
    }

    /// `POST /v1/known-words/judgment-batches`, returning the batch id.
    @discardableResult
    func judge(_ entries: [(expression: String, lemma: String?, judgment: String)], language: String, key: String = UUID().uuidString)
        async throws -> String {
        let body = entries.map { entry -> [String: Any] in
            var term: [String: Any] = ["language": language, "expression": entry.expression]
            if let lemma = entry.lemma { term["lemma"] = lemma }
            return ["term": term, "judgment": entry.judgment]
        }
        let response = try await call(.post, "/v1/known-words/judgment-batches", key: key, json: ["entries": body])
        #expect(response.status == 201)
        return try #require((response.body as? [String: Any])?["batchId"] as? String)
    }

    func undo(batch: String) async throws {
        let response = try await call(.post, "/v1/known-words/judgment-batches/\(batch)/undo", key: UUID().uuidString)
        #expect(response.status == 200)
    }
}
