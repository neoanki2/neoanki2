import Foundation
import NeoAnkiCore
@testable import NeoAnkiReading
import Testing

// Parity with the Chrome companion's former JavaScript: its recorder (tests/reading-golden.mjs, since
// removed with the JavaScript; the goldens are frozen) ran
// reading-model.js and reading-page.js's segmentation over the reading corpus with the fixture
// packs' recorded dictionary forms and fixed Known Words snapshots, and recorded each block's
// segments and units, coverage, "mark the rest", and selection contexts
// (Fixtures/js-golden-*.json). The Swift analyzer must give the same answers
// (docs/testing/reading-parity.md lists every difference; there are none today).

enum ReadingCorpus {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    static let corpus = root.appendingPathComponent("Extensions/Chrome/tests/corpus")
    static let fixtures = root.appendingPathComponent("Tests/NeoAnkiReadingTests/Fixtures")

    static func json(_ url: URL) throws -> Any { try JSONSerialization.jsonObject(with: Data(contentsOf: url)) }

    /// Paragraphs as Reading Mode sees them (corpus.mjs `paragraphs`).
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

    static func texts(_ language: String) throws -> [(slug: String, blocks: [String])] {
        let manifest = try json(corpus.appendingPathComponent("manifest.json")) as! [String: Any]
        return try (manifest["texts"] as! [[String: Any]]).filter { $0["language"] as? String == language }.map { entry in
            let text = try String(contentsOf: corpus.appendingPathComponent(entry["file"] as! String), encoding: .utf8)
            return (entry["slug"] as! String, paragraphs(text))
        }
    }

    /// The dictionary forms the fixture pack for `language` resolves, as recorded from the real
    /// pack resolver (packs/dictionary-forms.json).
    static func recordedForms(_ language: String) throws -> [String: [String]] {
        let manifest = try json(corpus.appendingPathComponent("packs/manifest.json")) as! [String: Any]
        let pack = (manifest["packs"] as! [[String: Any]]).first { ($0["languages"] as! [String]).first == language }!["id"] as! String
        let forms = try json(corpus.appendingPathComponent("packs/dictionary-forms.json")) as! [String: [String: [String]]]
        return forms[pack]!
    }

    static func golden(_ language: String) throws -> [String: Any] {
        try json(fixtures.appendingPathComponent("js-golden-\(language).json")) as! [String: Any]
    }

    static func knownWords(_ value: Any, language: String) -> ReadingKnownWords {
        let snapshot = value as! [String: Any]
        let states: (String) -> [String: VocabularyReadingState] = { name in
            (snapshot[name] as! [String: String]).mapValues { VocabularyReadingState(rawValue: $0)! }
        }
        return ReadingKnownWords(language: language, expressions: states("expressions"), lemmas: states("lemmas"))
    }

    static func resolver(_ forms: [String: [String]]) -> ReadingFormsResolver {
        { keys in keys.reduce(into: [:]) { result, key in if let value = forms[key] { result[key] = value } } }
    }
}

/// A unit as the golden files write it: [start, end, kind, state, countable, forms, judgmentLemma].
private func compact(_ unit: ReadingUnit) -> String {
    let kind = ["word": "w", "compound": "c", "phrase": "p"][unit.kind.rawValue]!
    let lemma = unit.judgmentLemma.map { "\"\($0)\"" } ?? "null"
    return "[\(unit.start),\(unit.end),\(kind),\(unit.state.rawValue),\(unit.countable ? 1 : 0),\(unit.forms),\(lemma)]"
}

private func compact(_ value: Any) -> String {
    let unit = value as! [Any]
    let lemma = (unit[6] as? String).map { "\"\($0)\"" } ?? "null"
    return "[\(unit[0]),\(unit[1]),\(unit[2]),\(unit[3]),\(unit[4]),\(unit[5] as! [String]),\(lemma)]"
}

/// Differences between the analyzer and the JavaScript for one language.
struct ParityReport {
    var segments = 0, segmentsSame = 0, blocks = 0, blocksSame = 0
    var units = 0, unitsSame = 0
    /// Contexts whose sentence the mining segmentation keeps whole across a title or initialism
    /// (Mr. Bennet), where the JavaScript's plain ICU sentences ended one.
    var titleJoins = 0
    var differences: [String] = []

    var unitShare: Double { units == 0 ? 1 : Double(unitsSame) / Double(units) }
}

private func parity(_ language: String) async throws -> ParityReport {
    let golden = try ReadingCorpus.golden(language)
    let forms = try ReadingCorpus.recordedForms(language)
    let snapshots = golden["snapshots"] as! [String: Any]
    let goldenTexts = golden["texts"] as! [[String: Any]]
    let texts = try ReadingCorpus.texts(language)
    #expect(texts.map(\.slug) == goldenTexts.map { $0["slug"] as! String })
    var report = ParityReport()
    let segmenter = ReadingSegmenter(language: language)
    for (text, goldenText) in zip(texts, goldenTexts) {
        let goldenBlocks = goldenText["blocks"] as! [[String: Any]]
        #expect(text.blocks.map(\.utf16.count) == goldenBlocks.map { $0["length"] as! Int }, "\(text.slug): blocks")
        // Segmentation: ICU word boundaries, word-like segments only.
        for (index, (block, goldenBlock)) in zip(text.blocks, goldenBlocks).enumerated() {
            let expected = goldenBlock["pieces"] as! [Int]
            let actual = segmenter.wordLike(block).flatMap { [$0.index, $0.length] }
            let pairs: ([Int]) -> Set<[Int]> = { flat in Set(stride(from: 0, to: flat.count, by: 2).map { [flat[$0], flat[$0 + 1]] }) }
            report.segments += expected.count / 2
            report.segmentsSame += pairs(expected).intersection(pairs(actual)).count
            report.blocks += 1
            if expected == actual { report.blocksSame += 1 } else { report.differences.append("\(text.slug)#\(index): segments differ") }
        }
        let blocks = text.blocks.enumerated().map { ReadingBlock(id: "\($0.offset)", text: $0.element) }
        let contexts = goldenText["contexts"] as! [[String: Any]]
        for context in contexts {
            let block = text.blocks[context["block"] as! Int]
            let start = context["start"] as! Int, end = context["end"] as! Int
            let expression = ReadingSegmenter.trim(UTF16Text(block).slice(start, end))
            // The JavaScript cut blocks into ICU's plain sentences: with those, the context matches exactly.
            let actual = segmenter.context(in: block, start: start, end: end, expression: expression,
                                           sentences: segmenter.sentences(block))
            let expected = ReadingContext(sentence: context["sentence"] as! String, occurrence: context["occurrence"] as! Int,
                                          prefix: context["prefix"] as! String, suffix: context["suffix"] as! String,
                                          initial: context["initial"] as! Bool)
            if actual != expected { report.differences.append("\(text.slug)#\(context["block"]!) \(start)..<\(end): context \(actual) ≠ \(expected)") }
            // Lookups use the mining sentences, which only join plain ones after a title or initialism.
            let mined = segmenter.context(in: block, start: start, end: end, expression: expression)
            if mined != actual {
                report.titleJoins += 1
                // A selection across a title ("Mr. Bennet") had no plain sentence and now has one.
                let joined = (actual.sentence.isEmpty || mined.sentence.contains(actual.sentence))
                    && mined.sentence.count > actual.sentence.count
                    && mined.prefix == actual.prefix && mined.suffix == actual.suffix
                if !joined { report.differences.append("\(text.slug)#\(context["block"]!) \(start)..<\(end): mined \(mined) ≠ \(actual)") }
            }
        }
        for name in ["plain", "learner"] {
            let knownWords = ReadingCorpus.knownWords(snapshots[name]!, language: language)
            let analyzer = ReadingAnalyzer(language: language, knownWords: knownWords, resolveForms: ReadingCorpus.resolver(forms))
            let analysis = try await analyzer.analyze(blocks)
            for (index, (block, goldenBlock)) in zip(analysis.blocks, goldenBlocks).enumerated() {
                let expected = ((goldenBlock["units"] as! [String: Any])[name] as! [Any]).map(compact)
                let actual = block.units.map(compact)
                report.units += expected.count
                let produced = Set(actual)
                let same = expected.filter(produced.contains).count
                report.unitsSame += same
                if same != expected.count || actual.count != expected.count {
                    let missing = expected.filter { !produced.contains($0) }, extra = actual.filter { !Set(expected).contains($0) }
                    report.differences.append("\(text.slug)#\(index) \(name): JS \(missing) Swift \(extra)")
                }
            }
            let all = analysis.blocks.flatMap(\.units)
            let coverage = (goldenText["coverage"] as! [String: [String: Any]])[name]!
            let expectedCoverage = ReadingCoverage(counted: coverage["counted"] as! Int, known: coverage["known"] as! Int,
                                                   newWords: coverage["newWords"] as! Int, percent: coverage["percent"] as? Int)
            if analysis.coverage != expectedCoverage {
                report.differences.append("\(text.slug) \(name): coverage \(analysis.coverage) ≠ \(expectedCoverage)")
            }
            // "Mark the rest as known", with every 50th word opened.
            let rest = (goldenText["rest"] as! [String: [String: Any]])[name]!
            let counted = all.filter(\.countable)
            var formsByKey: [String: [String]] = [:]
            for unit in counted { formsByKey[unit.key] = unit.forms }
            let entries = ReadingRules.restOfPage(counted, language: language, touched: Set(rest["touched"] as! [String]),
                                                  formsOf: { formsByKey[$0] ?? [] },
                                                  lemmaOf: { key in
                                                      ReadingAnalyzer.judgmentLemma(ReadingAnalyzer.lemma(of: formsByKey[key] ?? [], japanese: language == "ja"),
                                                                                    key: key, language: language)
                                                  })
            let expectedEntries = (rest["entries"] as! [[String: Any]]).map { entry in
                let term = entry["term"] as! [String: String]
                return ReadingRestEntry(key: entry["key"] as! String, expression: term["expression"]!, lemma: term["lemma"])
            }
            if entries != expectedEntries { report.differences.append("\(text.slug) \(name): mark the rest differs") }
            // Screen-sized batches give the same units as the whole page at once.
            if name == "learner" {
                var batched: [ReadingBlockAnalysis] = []
                for start in stride(from: 0, to: blocks.count, by: 5) {
                    batched += try await analyzer.analyze(Array(blocks[start ..< min(blocks.count, start + 5)])).blocks
                }
                #expect(batched == analysis.blocks, "\(text.slug): batches")
            }
        }
    }
    return report
}

@Test(arguments: ["en", "uk", "ja"])
func readingAnalysisMatchesTheExtensionsJavaScript(language: String) async throws {
    let report = try await parity(language)
    if let path = ProcessInfo.processInfo.environment["NEOANKI_READING_PARITY_REPORT"] {
        let summary = "\(language): segments \(report.segmentsSame)/\(report.segments), blocks \(report.blocksSame)/\(report.blocks), "
            + "units \(report.unitsSame)/\(report.units), title joins \(report.titleJoins)\n" + report.differences.map { "  \($0)\n" }.joined()
        let handle = FileHandle(forWritingAtPath: path) ?? {
            FileManager.default.createFile(atPath: path, contents: nil)
            return FileHandle(forWritingAtPath: path)!
        }()
        handle.seekToEndOfFile()
        handle.write(Data(summary.utf8))
        try handle.close()
    }
    // Segmentation is ICU's in both, so it matches exactly.
    #expect(report.segmentsSame == report.segments && report.blocksSame == report.blocks)
    #expect(report.unitShare >= 0.995, "\(language): \(report.unitsSame) of \(report.units) units")
    // Every known difference is listed in docs/testing/reading-parity.md; today there are none.
    #expect(report.differences.isEmpty, "\(report.differences.prefix(20).joined(separator: "\n"))")
    // Pride and Prejudice's Mr. and Mrs. are joined; Ukrainian and Japanese sentences are ICU's alone.
    #expect(language == "en" ? report.titleJoins > 0 : report.titleJoins == 0, "\(language): \(report.titleJoins) title joins")
    #expect(ReadingSegmenter.icuVersion == "78.3")
}
