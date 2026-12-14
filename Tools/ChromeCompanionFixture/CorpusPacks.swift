import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiVocabularyKit

/// The reading corpus's fixture packs (Extensions/Chrome/tests/corpus/packs): real Open English
/// WordNet, JMdict, and Kaikki/Wiktionary entries for the corpus words, for Reading Mode timings
/// on real dictionaries (`--corpus-packs`). Expanded from the compact fixture lines as
/// `LookupCorpus.entries` in Tests/NeoAnkiReadingTests/Lookup/LookupCorpusPacks.swift does.
enum CorpusPacks {
    struct PackProvenance: Decodable {
        let sourceID: String
        let sourceName: String?
        let attribution: String?
        let license: String?
        let sourceURL: String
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
    }

    private struct Line: Decodable {
        struct Form: Decodable {
            let t: String
            let k: String?
            let l: String?
            let record: String?
            let q: Double?
            init(from decoder: Decoder) throws {
                if let text = try? decoder.singleValueContainer().decode(String.self) {
                    t = text; k = "inflected"; l = ""; record = nil; q = nil
                } else {
                    let container = try decoder.container(keyedBy: CodingKeys.self)
                    t = try container.decode(String.self, forKey: .t)
                    k = try container.decodeIfPresent(String.self, forKey: .k)
                    l = try container.decodeIfPresent(String.self, forKey: .l)
                    record = try? container.decodeIfPresent(String.self, forKey: .p)
                    q = try container.decodeIfPresent(Double.self, forKey: .q)
                }
            }
            private enum CodingKeys: String, CodingKey { case t, k, l, p, q }
        }
        struct Example: Decodable { let t: String; let e: String?; let o: Int?; let r: String? }
        struct Sense: Decodable { let d: [String]; let dl: String?; let l: [String]?; let x: [Example]? }
        let id: String
        let w: String
        let k: String?
        let g: [[String]]?
        let f: [Form]?
        let s: [Sense]
        let fr: Double?
    }

    static func install(from directory: URL, root: URL, packs: InstalledVocabularyPackStore) async throws {
        struct Manifest: Decodable { let packs: [Pack] }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        for pack in manifest.packs {
            let language = pack.languages[0]
            var bytes = Data()
            let text = try String(contentsOf: directory.appendingPathComponent(pack.file), encoding: .utf8)
            for raw in text.split(separator: "\n") {
                let line = try decoder.decode(Line.self, from: Data(raw.utf8))
                let entry = LexicalEntry(
                    id: line.id, language: language,
                    canonicalForm: LexicalForm(text: LocalizedText(line.w, language: language), kind: line.k ?? "lemma",
                                               grammaticalFeatures: (line.g ?? []).map { LexicalTrait(name: $0[0], value: $0[1]) }),
                    forms: (line.f ?? []).map { form in
                        LexicalForm(text: LocalizedText(form.t, language: form.l == "" ? language : form.l), kind: form.k,
                                    grammaticalFeatures: form.q.map { [LexicalTrait(name: "frequency", value: String(Int($0)))] } ?? [])
                    },
                    senses: line.s.enumerated().map { index, sense in
                        LexicalSense(
                            id: "\(line.id):\(index + 1)",
                            definitions: sense.d.map { Definition(text: LocalizedText($0, language: sense.dl ?? "en")) },
                            examples: (sense.x ?? []).map { example in
                                UsageExample(text: LocalizedText(example.t, language: language),
                                             target: example.e.map { exact in
                                                 ExampleTarget(exactText: exact, scalarRange: example.o.map {
                                                     UnicodeScalarRange(location: $0, length: exact.unicodeScalars.count)
                                                 })
                                             })
                            },
                            labels: sense.l ?? []
                        )
                    },
                    frequency: line.fr
                )
                bytes.append(try encoder.encode(entry))
                bytes.append(0x0A)
            }
            let jsonl = root.appendingPathComponent("\(pack.id).jsonl")
            try bytes.write(to: jsonl)
            let package = root.appendingPathComponent("\(pack.id).neovocab", isDirectory: true)
            let source = pack.provenance
            try VocabularyPackCompiler.compile(jsonlURL: jsonl, to: package, descriptor: VocabularyPackDescriptor(
                id: pack.id, title: pack.title, languages: pack.languages,
                targetLanguage: pack.targetLanguage, hostLanguage: pack.hostLanguage,
                capabilities: Set(pack.capabilities.compactMap(VocabularyCapability.init(rawValue:))),
                provenance: Provenance(sourceID: source.sourceID, sourceName: source.sourceName, attribution: source.attribution,
                                       license: source.license, sourceURL: source.sourceURL)
            ))
            try await packs.install(from: package)
        }
    }
}
