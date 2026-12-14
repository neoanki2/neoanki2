import Foundation
import NeoAnkiReading
import NeoAnkiVocabularyKit

/// The reading corpus's fixture packs (Extensions/Chrome/tests/corpus/packs): real Open English
/// WordNet, JMdict, and Kaikki/Wiktionary entries for the corpus words, compiled once per test
/// process into `.neovocab` packs the lookup reads in place. Expanded from the compact fixture
/// lines as `ReadingCorpus.entries` in Tests/NeoAnkiAPITests/ReaderScenarioSupport.swift does.
enum LookupCorpus {
    static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let packsDirectory = repository.appendingPathComponent("Extensions/Chrome/tests/corpus/packs", isDirectory: true)
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures", isDirectory: true)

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
        let formProvenance: PackProvenance?
        var language: String { languages[0] }
    }

    static func manifest() throws -> [Pack] {
        struct Manifest: Decodable { let packs: [Pack] }
        return try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: packsDirectory.appendingPathComponent("manifest.json"))).packs
    }

    private struct Line: Decodable {
        struct Form: Decodable {
            let t: String
            let k: String?
            let l: String?
            let p: Provenance?
            let record: String?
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

    /// The opened packs by id, in manifest order.
    static func packs() async throws -> [(id: String, pack: VocabularyPack)] {
        try await Compiled.shared.packs()
    }

    /// The packs as Reading Mode dictionaries, asking for at most `exactLimit` exact entries.
    static func dictionaries(exactLimit: Int = 500) async throws -> [any ReadingDictionary] {
        try await packs().map { VocabularyPackReadingDictionary(pack: $0.pack, exactLimit: exactLimit) }
    }

    private actor Compiled {
        static let shared = Compiled()
        private var task: Task<[(id: String, pack: VocabularyPack)], Error>?

        func packs() async throws -> [(id: String, pack: VocabularyPack)] {
            if let task { return try await task.value }
            let task = Task<[(id: String, pack: VocabularyPack)], Error> {
                let root = FileManager.default.temporaryDirectory
                    .appendingPathComponent("neoanki-reading-lookup-packs-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let encoder = JSONEncoder()
                var opened: [(id: String, pack: VocabularyPack)] = []
                for pack in try LookupCorpus.manifest() {
                    var bytes = Data()
                    for entry in try LookupCorpus.entries(pack) {
                        bytes.append(try encoder.encode(entry))
                        bytes.append(0x0A)
                    }
                    let jsonl = root.appendingPathComponent("\(pack.id).jsonl")
                    try bytes.write(to: jsonl)
                    let package = root.appendingPathComponent("\(pack.id).neovocab", isDirectory: true)
                    _ = try VocabularyPackCompiler.compile(
                        jsonlURL: jsonl, to: package,
                        descriptor: VocabularyPackDescriptor(
                            id: pack.id, title: pack.title, languages: pack.languages,
                            targetLanguage: pack.targetLanguage, hostLanguage: pack.hostLanguage,
                            capabilities: Set(pack.capabilities.compactMap(VocabularyCapability.init(rawValue:))),
                            provenance: pack.provenance.provenance
                        )
                    )
                    try FileManager.default.removeItem(at: jsonl)
                    opened.append((pack.id, try await VocabularyPack.open(at: package)))
                }
                return opened
            }
            self.task = task
            return try await task.value
        }
    }
}
