import Foundation
@testable import NeoAnkiReading
import Testing

// The corpus keys the fixture packs (committed test inputs, built outside this repository)
// restrict the real dictionaries to, as the Chrome companion's tests/corpus.mjs listed them before its
// JavaScript analysis moved into the app: each language's word keys with their counts
// (packs/corpus-words.json), the Japanese spans Reading Mode asks about (packs/japanese-spans.json),
// the spellings it asks for hyphenated compounds (packs/compound-spellings.json), and the
// candidate lookup keys. The committed files must equal what the analysis produces; write them
// again, with the candidate keys, by
// `NEOANKI_READING_CORPUS_KEYS=/path/keys.json swift test --filter readingCorpusKeys`.

private let languages = ["en", "ja", "uk"]

/// JavaScript's default sort: by UTF-16 code units.
private func jsSorted(_ values: some Sequence<String>) -> [String] {
    values.sorted { Array($0.utf16).lexicographicallyPrecedes(Array($1.utf16)) }
}

/// Word occurrences as Reading Mode segments a block before any pack answers: countable units.
private func occurrences(_ block: String, _ language: String) async throws -> [ReadingUnit] {
    let analyzer = ReadingAnalyzer(language: language, knownWords: ReadingKnownWords(language: language),
                                   resolveForms: { _ in [:] })
    return try await analyzer.analyze([ReadingBlock(id: "b", text: block)]).blocks[0].units.filter(\.countable)
}

private func blocks(_ language: String) throws -> [String] { try ReadingCorpus.texts(language).flatMap(\.blocks) }

private func japaneseSpans() throws -> [String] {
    let segmenter = ReadingSegmenter(language: "ja")
    var keys = Set<String>()
    for block in try blocks("ja") {
        let text = UTF16Text(block)
        let pieces = segmenter.wordLike(block).map { JapanesePiece(index: $0.index, length: $0.length, text: text.slice($0.index, $0.end)) }
        for span in JapaneseWords.spans(pieces, block: text) { keys.insert(ReadingText.matchKey(span, language: "ja")) }
    }
    return jsSorted(keys)
}

private func compoundSpellings(_ language: String) throws -> [String] {
    guard ReadingText.primaryLanguage(language) != "ja" else { return [] }
    let segmenter = ReadingSegmenter(language: language)
    var keys = Set<String>()
    for block in try blocks(language) {
        for chain in ReadingCompounds.hyphenChains(segmenter.wordLike(block), block: UTF16Text(block)) {
            let key = ReadingText.matchKey(chain.text, language: language)
            keys.insert(key)
            for spelling in EnglishMorphology.compoundSpellings(key, language: language) {
                keys.insert(ReadingText.matchKey(spelling, language: language))
            }
        }
    }
    return jsSorted(keys)
}

private func wordCounts(_ language: String) async throws -> [String: Int] {
    var counts: [String: Int] = [:]
    for block in try blocks(language) {
        for unit in try await occurrences(block, language) { counts[unit.key, default: 0] += 1 }
    }
    return counts
}

/// Every word, runs of up to `span` adjacent words joined directly (Japanese) or by one space
/// (multiword expressions), English regular base forms, and the spans or compound spellings.
private func candidateKeys(_ language: String) async throws -> [String] {
    let japanese = language == "ja"
    let span = japanese ? 4 : 3
    var keys = Set(japanese ? try japaneseSpans() : try compoundSpellings(language))
    for block in try blocks(language) {
        let text = UTF16Text(block)
        let words = try await occurrences(block, language)
        for start in words.indices {
            for end in start ..< min(words.count, start + span) {
                let gap = end > start ? text.slice(words[end - 1].end, words[end].start) : ""
                if gap != (japanese ? "" : end > start ? " " : "") { break }
                let key = ReadingText.matchKey(text.slice(words[start].start, words[end].end), language: language)
                keys.insert(key)
                if language == "en" { keys.formUnion(EnglishMorphology.bases(key)) }
            }
        }
    }
    return jsSorted(keys)
}

/// `JSON.stringify(value, null, 1)`, for the committed files the builder compares as text.
private func jsJSON(_ value: Any, indent: String = "") -> String {
    func string(_ text: String) -> String {
        var result = "\""
        for unit in text.unicodeScalars {
            switch unit {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case "\u{08}": result += "\\b"
            case "\u{0C}": result += "\\f"
            default: result += unit.value < 0x20 ? String(format: "\\u%04x", unit.value) : String(unit)
            }
        }
        return result + "\""
    }
    let inner = indent + " "
    switch value {
    case let text as String: return string(text)
    case let number as Int: return String(number)
    case let pairs as [(String, Any)]:
        return pairs.isEmpty ? "{}" : "{\n" + pairs.map { inner + string($0.0) + ": " + jsJSON($0.1, indent: inner) }
            .joined(separator: ",\n") + "\n\(indent)}"
    case let list as [Any]:
        return list.isEmpty ? "[]" : "[\n" + list.map { inner + jsJSON($0, indent: inner) }.joined(separator: ",\n") + "\n\(indent)]"
    default: preconditionFailure("Unsupported JSON value \(value)")
    }
}

@Test func readingCorpusKeysMatchTheCommittedPackInputs() async throws {
    let packs = ReadingCorpus.corpus.appendingPathComponent("packs")
    var words: [(String, Any)] = []
    for language in languages {
        let counts = try await wordCounts(language)
        words.append((language, jsSorted(counts.keys).map { ($0, counts[$0]! as Any) }))
    }
    let files: [(name: String, text: String)] = [
        ("corpus-words.json", jsJSON(words) + "\n"),
        ("japanese-spans.json", jsJSON(try japaneseSpans()) + "\n"),
        ("compound-spellings.json", jsJSON(try ["en", "uk"].map { ($0, try compoundSpellings($0) as Any) }) + "\n"),
    ]
    let output = ProcessInfo.processInfo.environment["NEOANKI_READING_CORPUS_KEYS"]
    for file in files {
        let url = packs.appendingPathComponent(file.name)
        if output != nil {
            if (try? String(contentsOf: url, encoding: .utf8)) != file.text { try file.text.write(to: url, atomically: true, encoding: .utf8) }
        } else {
            #expect(try String(contentsOf: url, encoding: .utf8) == file.text, "\(file.name) is out of date")
        }
    }
    guard let output else { return }
    var candidates: [String: [String]] = [:]
    for language in languages { candidates[language] = try await candidateKeys(language) }
    try JSONSerialization.data(withJSONObject: candidates, options: [.sortedKeys]).write(to: URL(fileURLWithPath: output))
}

@Test func candidateKeysCoverTheCorpusWordsTheirRunsAndBases() async throws {
    let english = try await candidateKeys("en")
    let keys = Set(english)
    for key in ["door-nail", "doornail", "door nail", "pineapple", "animals", "animal", "rabbit hole"] {
        #expect(keys.contains(key), "\(key)")
    }
    #expect(english == jsSorted(keys))
    let japanese = Set(try await candidateKeys("ja"))
    #expect(japanese.isSuperset(of: try japaneseSpans()))
}
