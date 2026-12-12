import Foundation

/// Finding a word or phrase in an example sentence the way a learner reads it.
extension VocabularySet {
    /// Separates the parts of a form written apart in a sentence: "took … off".
    public static let partSeparator = " … "

    /// Characters that end the clause a phrase must stay within.
    static let clauseBoundaries: Set<Character> = [".", "!", "?", ";", "…", "。", "！", "？", "\n", "\r"]
    /// The most words that may separate two parts of a phrase ("take the old coat off").
    static let maximumSeparatingWords = 5
    /// The longest passage one phrase may span.
    static let maximumPhraseLength = 120

    /// Where a word or phrase appears in a sentence, as one range per part the sentence writes apart.
    ///
    /// The expression is first found as written, ignoring case, apostrophe and space variants, and
    /// the stress marks Ukrainian, Russian, and Belarusian dictionaries add. When it is not there, a
    /// phrase's words are found in order within one clause, so other words may separate them:
    /// "take off" in "take it off". " … " marks such a separation explicitly, and placeholders such
    /// as *sth*, *one's*, *jdn*, or a bracketed "[object]" stand for words of the sentence.
    ///
    /// `dictionaryForms` gives the dictionary forms a word of either text belongs to ("took" →
    /// "take"), which lets an inflected form match. Without it, words must match as written.
    /// Placements are in sentence order and do not overlap.
    public static func placements(of expression: String, in sentence: String, language: String,
                                  dictionaryForms: (String) -> [String] = { _ in [] }) -> [[Range<String.Index>]] {
        let text = FoldedText(sentence, language: language)
        let segments = Self.segments(of: expression)
        guard !segments.isEmpty else { return [] }
        if segments.count == 1 {
            let whole = text.occurrences(of: segments[0])
            if !whole.isEmpty { return whole.map { [$0] } }
        } else {
            let explicit = text.sequences(segments.map { text.occurrences(of: $0) })
            if !explicit.isEmpty { return explicit }
        }
        guard !text.runsTogether else { return [] }
        let words = Self.patternWords(in: segments, language: text.primaryLanguage)
        guard !words.isEmpty else { return [] }
        let tokens = text.wordTokens()
        let candidates = words.map { word -> [Range<String.Index>] in
            let exact = text.occurrences(of: word)
            let inflected = tokens.filter { token in
                !exact.contains { $0.overlaps(token) }
                    && text.equivalent(String(sentence[token]), word, dictionaryForms: dictionaryForms)
            }
            return (exact + inflected).sorted { $0.lowerBound < $1.lowerBound }
        }
        return text.sequences(candidates)
    }

    /// The text of a placement as `sentenceForm` records it: its parts joined by `partSeparator`.
    public static func form(of placement: [Range<String.Index>], in sentence: String) -> String {
        placement.map { String(sentence[$0]) }.joined(separator: partSeparator)
    }

    /// The parts an expression names explicitly with "…", "...", or "~".
    static func segments(of expression: String) -> [String] {
        var value = expression
        for marker in ["...", "…", "~"] { value = value.replacingOccurrences(of: marker, with: "\u{1F}") }
        return value.split(separator: "\u{1F}").map {
            $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }.filter { !$0.isEmpty }
    }

    /// The words to look for when the expression is not written as such: without brackets,
    /// placeholders, and the particles dictionaries put in front of a headword.
    static func patternWords(in segments: [String], language: String) -> [String] {
        let placeholders = Self.placeholders[language, default: []]
        let bracketed = try? NSRegularExpression(pattern: "\\[[^\\]]*\\]|\\{[^}]*\\}|\\([^)]*\\)")
        var words: [String] = []
        for segment in segments {
            let range = NSRange(segment.startIndex..., in: segment)
            let open = bracketed?.stringByReplacingMatches(in: segment, range: range, withTemplate: " ") ?? segment
            for raw in open.split(whereSeparator: \.isWhitespace) {
                let word = String(raw).trimmingCharacters(in: .punctuationCharacters.subtracting(["'", "’", "-"]))
                guard !word.isEmpty else { continue }
                let isPlaceholder = [String(raw), word].contains { candidate in
                    let alternatives = candidate.lowercased().replacingOccurrences(of: "’", with: "'").split(separator: "/")
                    return !alternatives.isEmpty && alternatives.allSatisfy { placeholders.contains(String($0)) }
                }
                if !isPlaceholder { words.append(word) }
            }
        }
        // Dictionaries cite verbs with a particle that sentences do not repeat: "to take off".
        if words.count > 1, let first = words.first?.lowercased(),
           Self.leadingParticles[language, default: []].contains(first) {
            words.removeFirst()
        }
        // A French reflexive verb is cited with its pronoun elided: "s'asseoir" is used as "je m'assieds".
        if language == "fr", let first = words.first, first.count > 2,
           ["s'", "s’"].contains(where: { first.lowercased().hasPrefix($0) }) {
            words[0] = String(first.dropFirst(2))
        }
        return words
    }

    /// Words dictionaries use for the parts of a phrase a sentence fills in.
    static let placeholders: [String: Set<String>] = [
        "en": ["sth", "sth.", "smth", "smth.", "sb", "sb.", "smb", "smb.", "something", "someone", "somebody",
               "one's", "oneself"],
        "de": ["etw", "etw.", "jdn", "jdn.", "jdm", "jdm.", "jds", "jds.", "jmd", "jmdn", "jmdm", "jemanden",
               "jemandem", "jemandes", "etwas", "sich"],
        "fr": ["qqch", "qqch.", "qqn", "qqn.", "quelqu'un", "se"],
        "es": ["algo", "alguien", "algn", "alg."],
        "it": ["qcs", "qcs.", "qcn", "qcn.", "qualcosa", "qualcuno"],
        "pt": ["algo", "alguém", "alg."],
        "nl": ["iets", "iemand", "iem.", "zich"],
        "uk": ["щось", "когось", "кого-небудь", "що-небудь", "кому-небудь", "чогось", "комусь", "собі", "себе"],
        "ru": ["что-л.", "кого-л.", "кому-л.", "что-либо", "кого-либо", "кому-либо", "чего-либо", "себя", "себе"],
    ]

    static let leadingParticles: [String: Set<String>] = ["en": ["to"]]

    /// A sentence with a case-, apostrophe-, space-, and stress-folded key for each character, so
    /// matches map back to the sentence's own indices.
    struct FoldedText {
        let text: String
        let indices: [String.Index]
        let keys: [String]
        let primaryLanguage: String
        let runsTogether: Bool
        let locale: Locale

        init(_ text: String, language: String) {
            self.text = text
            primaryLanguage = String(VocabularyTerm.languageCode(language).split(separator: "-").first ?? "")
            locale = Locale(identifier: language)
            runsTogether = ["ja", "zh", "th", "lo", "km", "my"].contains(primaryLanguage)
            var indices: [String.Index] = []
            var keys: [String] = []
            var index = text.startIndex
            while index < text.endIndex {
                indices.append(index)
                keys.append(Self.key(text[index], language: primaryLanguage, locale: locale))
                index = text.index(after: index)
            }
            self.indices = indices
            self.keys = keys
        }

        static func key(_ character: Character, language: String, locale: Locale) -> String {
            caseKeepingKey(character, language: language).lowercased(with: locale)
        }

        /// The character with apostrophe, hyphen, and space variants unified and, where dictionaries
        /// mark stress, without the mark. `language` is a primary language code or a full one.
        static func caseKeepingKey(_ character: Character, language: String) -> String {
            if character.isWhitespace { return " " }
            switch character {
            case "\u{2019}", "\u{2018}", "\u{02BC}", "\u{2032}": return "'"
            case "\u{2010}", "\u{2011}": return "-"
            default: break
            }
            var value = String(character)
            let primary = String(VocabularyTerm.languageCode(language).split(separator: "-").first ?? "")
            if VocabularyTerm.stressMarkedLanguages.contains(primary) {
                let scalars = value.decomposedStringWithCanonicalMapping.unicodeScalars
                    .filter { $0.value != 0x301 && $0.value != 0x300 }
                value = String(String.UnicodeScalarView(scalars))
            }
            return value.precomposedStringWithCanonicalMapping
        }

        func keys(of needle: String) -> [String] {
            var result: [String] = []
            for character in needle.split(whereSeparator: \.isWhitespace).joined(separator: " ") {
                result.append(Self.key(character, language: primaryLanguage, locale: locale))
            }
            return result
        }

        func key(of word: String) -> String { keys(of: word).joined() }

        func range(_ start: Int, _ end: Int) -> Range<String.Index> {
            indices[start]..<(end < indices.count ? indices[end] : text.endIndex)
        }

        static func isWordCharacter(_ character: Character) -> Bool { character.isLetter || character.isNumber }

        /// Whole-word occurrences of `needle`, or any occurrence in scripts written without spaces.
        func occurrences(of needle: String) -> [Range<String.Index>] {
            let pattern = keys(of: needle)
            guard !pattern.isEmpty, pattern.count <= keys.count else { return [] }
            var result: [Range<String.Index>] = []
            var start = 0
            while start + pattern.count <= keys.count {
                guard keys[start..<(start + pattern.count)].elementsEqual(pattern) else { start += 1; continue }
                let end = start + pattern.count
                let left = start == 0 || !Self.isWordCharacter(text[indices[start - 1]])
                let right = end == indices.count || !Self.isWordCharacter(text[indices[end]])
                if runsTogether || (left && right) {
                    result.append(range(start, end))
                    start = end
                } else {
                    start += 1
                }
            }
            return result
        }

        /// Runs of letters and digits.
        func wordTokens() -> [Range<String.Index>] {
            var result: [Range<String.Index>] = []
            var start: Int?
            for offset in 0...indices.count {
                let isWord = offset < indices.count && Self.isWordCharacter(text[indices[offset]])
                if isWord, start == nil { start = offset }
                if !isWord, let first = start {
                    result.append(range(first, offset))
                    start = nil
                }
            }
            return result
        }

        func equivalent(_ token: String, _ word: String, dictionaryForms: (String) -> [String]) -> Bool {
            let tokenKey = key(of: token), wordKey = key(of: word)
            if tokenKey == wordKey { return true }
            let tokenForms = Set(dictionaryForms(token).map(key(of:)))
            let wordForms = Set(dictionaryForms(word).map(key(of:)))
            return tokenForms.contains(wordKey) || wordForms.contains(tokenKey) || !tokenForms.isDisjoint(with: wordForms)
        }

        /// Whether `start..<end` may separate two parts of one phrase.
        func mayContinue(from start: String.Index, to end: String.Index, phraseStart: String.Index) -> Bool {
            let gap = text[start..<end]
            guard !gap.contains(where: { VocabularySet.clauseBoundaries.contains($0) }),
                  text.distance(from: phraseStart, to: end) <= VocabularySet.maximumPhraseLength else { return false }
            var words = 0, inWord = false
            for character in gap {
                let isWord = Self.isWordCharacter(character)
                if isWord && !inWord { words += 1 }
                inWord = isWord
            }
            return words <= VocabularySet.maximumSeparatingWords
        }

        /// Each way to find the parts in order within one clause, taking the nearest next part, as
        /// ranges with parts that only whitespace separates joined.
        func sequences(_ candidates: [[Range<String.Index>]]) -> [[Range<String.Index>]] {
            guard let first = candidates.first, candidates.allSatisfy({ !$0.isEmpty }) else { return [] }
            var result: [[Range<String.Index>]] = []
            var claimedUpTo = text.startIndex
            for start in first where start.lowerBound >= claimedUpTo {
                var chosen = [start]
                for part in candidates.dropFirst() {
                    let previous = chosen.last!.upperBound
                    guard let next = part.first(where: { $0.lowerBound >= previous }),
                          mayContinue(from: previous, to: next.lowerBound, phraseStart: start.lowerBound) else { break }
                    chosen.append(next)
                }
                guard chosen.count == candidates.count else { continue }
                result.append(joined(chosen))
                claimedUpTo = chosen.last!.upperBound
            }
            return result
        }

        func joined(_ ranges: [Range<String.Index>]) -> [Range<String.Index>] {
            var result: [Range<String.Index>] = []
            for range in ranges {
                if let last = result.last, text[last.upperBound..<range.lowerBound].allSatisfy(\.isWhitespace) {
                    result[result.count - 1] = last.lowerBound..<range.upperBound
                } else {
                    result.append(range)
                }
            }
            return result
        }
    }
}
