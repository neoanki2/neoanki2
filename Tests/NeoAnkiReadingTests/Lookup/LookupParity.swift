import Foundation
import NeoAnkiReading
import NeoAnkiVocabularyKit

/// What the Chrome companion's JavaScript lookup answered for each case, recorded by
/// Scripts/record-reading-lookup-goldens.mjs (since removed; the goldens are frozen) from the corpus
/// packs (Fixtures/js-lookup-*.json),
/// and the Swift lookup's answers compared with it.
struct LookupGolden: Decodable {
    struct Example: Decodable, Equatable { let sentence: String; let form: String; let source: Int }
    struct Meaning: Decodable, Equatable { let meaning: String; let language: String; let examples: [Example] }
    struct OneClick: Decodable, Equatable { let spelling: String; let entries: [String] }
    struct Expected: Decodable, Equatable {
        let ranked: [String]
        let meanings: [Meaning]
        let note: String?
        let automatic: Bool
        let lemma: String?
        let oneClick: OneClick?
        let oneClickMeaning: String
    }
    struct Case: Decodable {
        let text: String
        let language: String
        let pack: String
        let initial: Bool
        let expected: Expected
        var name: String { "\(language) \(text)\(initial ? " (starts a sentence)" : "") in \(pack)" }
    }

    let meaningLanguage: String
    let sources: [String]
    let cases: [Case]

    static func load(_ name: String) throws -> LookupGolden {
        try JSONDecoder().decode(LookupGolden.self, from: Data(contentsOf: LookupCorpus.fixtures.appendingPathComponent(name)))
    }
}

/// One answer of the Swift lookup in the golden's terms.
struct LookupAnswer: Equatable {
    struct Example: Equatable { let sentence: String; let form: String; let source: String }
    struct Meaning: Equatable { let meaning: String; let language: String; let examples: [Example] }
    let ranked: [String]
    let meanings: [Meaning]
    let note: String?
    let automatic: Bool
    let lemma: String?
    let oneClick: LookupGolden.OneClick?
    let oneClickMeaning: String

    init(expected: LookupGolden.Expected, sources: [String]) {
        ranked = expected.ranked
        meanings = expected.meanings.map { meaning in
            Meaning(meaning: meaning.meaning, language: meaning.language, examples: meaning.examples.map {
                Example(sentence: $0.sentence, form: $0.form, source: sources[$0.source])
            })
        }
        note = expected.note
        automatic = expected.automatic
        lemma = expected.lemma
        oneClick = expected.oneClick
        oneClickMeaning = expected.oneClickMeaning
    }

    init(ranked: [String], result: ReadingLookupResult) {
        self.ranked = ranked
        meanings = result.meanings.map { meaning in
            Meaning(meaning: meaning.meaning, language: meaning.language, examples: meaning.examples.map {
                Example(sentence: $0.sentence, form: $0.form, source: $0.source)
            })
        }
        note = result.note
        automatic = result.automatic
        lemma = result.lemma
        oneClick = result.oneClick.map { LookupGolden.OneClick(spelling: $0.spelling, entries: $0.entryIDs) }
        oneClickMeaning = result.oneClickMeaning ?? ""
    }

    /// The fields that differ from `other`, named.
    func differences(from other: LookupAnswer) -> [String] {
        var fields: [String] = []
        if ranked != other.ranked { fields.append("ranked \(other.ranked) → \(ranked)") }
        if meanings != other.meanings {
            fields.append("meanings \(other.meanings.map(\.meaning)) → \(meanings.map(\.meaning))"
                + (meanings.map(\.meaning) == other.meanings.map(\.meaning) ? " (examples or languages)" : ""))
        }
        if note != other.note { fields.append("note \(other.note ?? "none") → \(note ?? "none")") }
        if automatic != other.automatic { fields.append("automatic \(other.automatic) → \(automatic)") }
        if lemma != other.lemma { fields.append("lemma \(other.lemma ?? "none") → \(lemma ?? "none")") }
        if oneClick != other.oneClick {
            fields.append("One-Click \(other.oneClick.map { "\($0.spelling) \($0.entries)" } ?? "none") → "
                + (oneClick.map { "\($0.spelling) \($0.entries)" } ?? "none"))
        }
        if oneClickMeaning != other.oneClickMeaning { fields.append("One-Click meaning “\(other.oneClickMeaning)” → “\(oneClickMeaning)”") }
        return fields
    }
}

enum LookupParity {
    /// Runs every case of `golden` through the Swift lookup over the corpus packs, asking each
    /// pack for at most `exactLimit` exact entries. Returns the cases whose answers differ, with
    /// what differs.
    static func mismatches(_ golden: LookupGolden, exactLimit: Int) async throws -> [(name: String, differences: [String])] {
        let dictionaries = try await LookupCorpus.dictionaries(exactLimit: exactLimit)
        var mismatches: [(name: String, differences: [String])] = []
        for value in golden.cases {
            let selected = try dictionaries.first { $0.id == value.pack } ?? { throw CocoaError(.fileNoSuchFile) }()
            let lookup = ReadingLookup(selected: selected, installed: dictionaries)
            let own = ReadingEntryRanking.inWordsAlphabet(
                try await selected.exactEntries(for: value.text, language: value.language), for: value.text
            )
            let ranked = ReadingEntryRanking.ranked(own, for: value.text, initial: value.initial).map(\.id)
            let result = await lookup.lookUp(ReadingLookupRequest(
                text: value.text, language: value.language, meaningLanguage: golden.meaningLanguage,
                context: ReadingLookupContext(initial: value.initial)
            ))
            let actual = LookupAnswer(ranked: ranked, result: result)
            let expected = LookupAnswer(expected: value.expected, sources: golden.sources)
            if actual != expected { mismatches.append((value.name, actual.differences(from: expected))) }
        }
        return mismatches
    }
}
