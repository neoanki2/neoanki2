import Foundation

/// The alphabets that tell apart words spelled with look-alike letters: Latin *ja* is not
/// Cyrillic я, and Latin *i* is not Ukrainian І. Other scripts are not told apart.
///
/// A letter belongs to an alphabet by its Unicode Script property, as JavaScript's
/// `\p{Script=…}` defines it: fullwidth ｊａ and IPA ɔ are Latin; combining marks, Coptic
/// letters, and digits belong to none. Known-word lemma resolution and the Reading word panel
/// share this one definition so they agree on every word.
public enum WordAlphabet: Hashable, Sendable {
    case latin, cyrillic, greek

    private static let scriptPatterns: [(WordAlphabet, NSRegularExpression)] = [
        (.latin, try! NSRegularExpression(pattern: "[\\p{L}&&\\p{Script=Latin}]")),
        (.cyrillic, try! NSRegularExpression(pattern: "[\\p{L}&&\\p{Script=Cyrillic}]")),
        (.greek, try! NSRegularExpression(pattern: "[\\p{L}&&\\p{Script=Greek}]")),
    ]

    /// The Latin, Cyrillic, and Greek alphabets `text` is written in; empty for other scripts.
    public static func alphabets(of text: String) -> Set<WordAlphabet> {
        // Most dictionary text is ASCII, whose only alphabet letters are A–Z and a–z.
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            return text.utf8.contains { ($0 | 0x20) >= 0x61 && ($0 | 0x20) <= 0x7A } ? [.latin] : []
        }
        let range = NSRange(text.startIndex..., in: text)
        return Set(scriptPatterns.filter { $0.1.firstMatch(in: text, range: range) != nil }.map(\.0))
    }

    /// The candidates written in an alphabet of `word`. A candidate in none of the alphabets is
    /// kept, and a word in none of them keeps every candidate.
    public static func filter<Candidate>(
        _ candidates: [Candidate],
        writtenLike word: String,
        text: (Candidate) -> String
    ) -> [Candidate] {
        let written = alphabets(of: word)
        guard !written.isEmpty else { return candidates }
        return candidates.filter { candidate in
            let own = alphabets(of: text(candidate))
            return own.isEmpty || !own.isDisjoint(with: written)
        }
    }
}
