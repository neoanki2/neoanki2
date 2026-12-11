import Foundation
import NeoAnkiVocabularyKit
import Testing

/// Opt-in: answers the exact searches and dictionary forms Scripts/record-reading-lookup-goldens.mjs
/// is missing, from the corpus packs, as the local API answers them. The script runs it with
/// `NEOANKI_RECORD_LOOKUP_QUERIES=<cache directory>`, which holds `missing.json` and `answers.json`.
@Test func recordLookupQueries() async throws {
    guard let directory = ProcessInfo.processInfo.environment["NEOANKI_RECORD_LOOKUP_QUERIES"] else { return }
    let root = URL(fileURLWithPath: directory, isDirectory: true)
    let answersURL = root.appendingPathComponent("answers.json")
    struct Missing: Decodable {
        struct Search: Decodable { let pack: String; let query: String; let language: String?; let limit: Int }
        struct Forms: Decodable { let pack: String; let language: String; let word: String }
        let search: [Search]
        let forms: [Forms]
    }
    let missing = try JSONDecoder().decode(Missing.self, from: Data(contentsOf: root.appendingPathComponent("missing.json")))
    var answers = (try? JSONSerialization.jsonObject(with: Data(contentsOf: answersURL)) as? [String: [String: Any]])
        ?? ["search": [:], "forms": [:]]
    let packs = Dictionary(uniqueKeysWithValues: try await LookupCorpus.packs().map { ($0.id, $0.pack) })
    let encoder = JSONEncoder()
    var search = answers["search"] ?? [:]
    for query in missing.search {
        let pack = try #require(packs[query.pack])
        let entries = try await pack.search(query: query.query, mode: .exact, limit: query.limit, language: query.language)
        let key = [query.pack, query.language ?? "", String(query.limit), query.query].joined(separator: "\u{1F}")
        search[key] = try JSONSerialization.jsonObject(with: encoder.encode(entries))
    }
    var forms = answers["forms"] ?? [:]
    for group in Dictionary(grouping: missing.forms, by: { [$0.pack, $0.language] }) {
        let pack = try #require(packs[group.key[0]])
        let words = group.value.map(\.word)
        var resolved: [String: [String]] = [:]
        for start in stride(from: 0, to: words.count, by: VocabularyPack.maximumResolvedWords) {
            let chunk = Array(words[start ..< min(words.count, start + VocabularyPack.maximumResolvedWords)])
            resolved.merge(try await pack.resolveDictionaryForms(of: chunk, language: group.key[1])) { first, _ in first }
        }
        for word in words { forms[[group.key[0], group.key[1], word].joined(separator: "\u{1F}")] = resolved[word] ?? [] }
    }
    answers["search"] = search
    answers["forms"] = forms
    try JSONSerialization.data(withJSONObject: answers, options: [.sortedKeys]).write(to: answersURL)
}
