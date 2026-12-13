import Foundation
import Testing

/// The Swift lookup answers as the Chrome companion's JavaScript did (recorded by
/// Scripts/record-reading-lookup-goldens.mjs, since removed; the goldens are frozen):
/// ranked entries and the word panel's meanings, notes, and lemma, for every lookupSamples word of the reader scenarios (as written and capitalized, inside a
/// sentence and starting one, and with another language's pack selected) and every distinct word
/// of the reading corpus.
///
/// The JavaScript asked the local API for 20 exact entries, which the pack sorts alphabetically
/// before truncating. Asked for 20, the port answers every case identically. Asked for up to 500,
/// as the library does, only words with more than 20 entries differ, and they gain the entries
/// the truncation dropped: the single-kana Japanese words below. Their best entry is unchanged.
private let untruncatedDifferences: Set<String> = [
    "ja き in fixture.jmdict.ja-en", "ja こう in fixture.jmdict.ja-en", "ja し in fixture.jmdict.ja-en",
    "ja そう in fixture.jmdict.ja-en", "ja そう (starts a sentence) in fixture.jmdict.ja-en",
    "ja ひ in fixture.jmdict.ja-en", "ja ふ in fixture.jmdict.ja-en",
]

private func report(_ mismatches: [(name: String, differences: [String])]) -> String {
    mismatches.prefix(20).map { "\($0.name): \($0.differences.joined(separator: "; "))" }.joined(separator: "\n")
}

@Test(arguments: ["js-lookup-samples.json", "js-lookup-corpus.json"])
func lookupMatchesTheJavaScriptWithItsSearchLimit(_ file: String) async throws {
    let golden = try LookupGolden.load(file)
    let mismatches = try await LookupParity.mismatches(golden, exactLimit: 20)
    #expect(mismatches.isEmpty, "\(mismatches.count) of \(golden.cases.count) cases differ:\n\(report(mismatches))")
}

@Test(arguments: ["js-lookup-samples.json", "js-lookup-corpus.json"])
func lookupWithoutTheSearchLimitDiffersOnlyByTheTruncatedEntries(_ file: String) async throws {
    let golden = try LookupGolden.load(file)
    let mismatches = try await LookupParity.mismatches(golden, exactLimit: 500)
    let unexpected = mismatches.filter { !untruncatedDifferences.contains($0.name) }
    #expect(unexpected.isEmpty, "\(unexpected.count) of \(golden.cases.count) cases differ:\n\(report(unexpected))")
    // The documented cases gain entries; their note, whether a meaning is automatic, and their
    // lemma stay the same.
    #expect(mismatches.allSatisfy { mismatch in
        !mismatch.differences.contains { $0.hasPrefix("note") || $0.hasPrefix("automatic") || $0.hasPrefix("lemma") }
    })
    if file == "js-lookup-samples.json" { #expect(mismatches.isEmpty) }
    // At least 99.5% of the corpus cases are identical.
    #expect(Double(golden.cases.count - mismatches.count) >= 0.995 * Double(golden.cases.count))
}
