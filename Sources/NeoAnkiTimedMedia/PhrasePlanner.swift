import Foundation

/// Groups caption cues into phrases a learner can hear, read, and mine as one line.
///
/// A port of Deep Shadow's caption phrase planner (its `phrase-planner.ts`), whose costs and
/// margins were tuned on YouTube captions. Cues become timing atoms: each recognized word is one
/// atom, and each human caption is one indivisible atom, because its internal word timing is
/// unknown. The planner finds the cheapest way to cut the whole track between atoms, rewarding
/// cuts at silences, speaker changes, sentence ends, and clause ends, and penalizing phrases far
/// from the target size, orphaned one- or two-word phrases, and cuts after an English function
/// word. Playback windows are wider than the text so that recording or replaying a phrase never
/// clips a word: caption starts are often late, and recognized word ends are only estimates.
public struct PhrasePlanner: Sendable {
    public struct Options: Sendable, Equatable {
        /// The preferred phrase: about one breath of speech.
        public var targetSeconds = 5.5
        public var targetWords = 12.0
        /// Longer phrases are allowed only when one human caption is itself longer.
        public var maximumSeconds = 7.0
        public var maximumWords = 16.0
        /// Deep Shadow raised this from 0.16 s: recognized word ends are character-based
        /// estimates, so shorter gaps are mostly artifacts (11 videos: 4,886 → 3,352 phrases).
        public var silenceSeconds = 0.4
        public var leadPadding = 0.18
        public var tailPadding = 0.12
        /// Audio kept past a cut with no gap at all.
        public var forcedOverlap = 0.12
        /// Extra lead for word-timed phrases, and for coarse human captions, whose starts are
        /// often late. These margins cut clipped word edges from 81 to 6 of 1,220 held-out edges.
        public var alignedLeadSafety = 0.12
        public var coarseLeadSafety = 1.2
        public var endSafety = 0.08
        /// Recognized words start reliably, so a recognized phrase keeps at most this much of a
        /// long pause or instrumental around it (live: 13 s of music after one sung line).
        public var recognizedMarginLimit = 1.0

        public init() {}
    }

    public let language: String
    public let options: Options

    public init(language: String, options: Options = Options()) {
        self.language = language
        self.options = options
    }

    struct Atom: Equatable {
        var text: String
        var start: Double
        var end: Double
        var recognized: Bool
        var speakerChange: Bool
        /// UTF-16 offsets of the atom's text in the whole track's joined text.
        var textStart = 0
        var textEnd = 0
    }

    /// A planned track: its whole joined text, the atoms that time it, and its phrases.
    struct Layout {
        var text: String
        var atoms: [Atom]
        var phrases: [TimedPhrase]
    }

    struct Boundary {
        enum Kind { case edge, silence, speaker, sentence, clause, wordGap, forced }
        var kind: Kind
        var gap: Double
        var sentence = false
        var clause = false
        var speaker = false
        var silence = false
        var previousDangling = false
        var nextDangling = false
        var reward = 0.0
    }

    /// `sounds` are captioned non-speech (`(Laughter)`, `[Music]`): a phrase after one is not
    /// played from the last word before it.
    public func plan(_ cues: [TimedTextCue], sounds: [TimedTextCue] = []) -> [TimedPhrase] {
        layout(cues, sounds: sounds).phrases
    }

    /// The phrases with the track's whole text: each atom and phrase knows its UTF-16 range in
    /// it, so a sentence found anywhere in the text maps back to the atoms that time it.
    func layout(_ cues: [TimedTextCue], sounds: [TimedTextCue] = []) -> Layout {
        var atoms = Self.atoms(cues)
        guard !atoms.isEmpty else { return Layout(text: "", atoms: [], phrases: []) }
        let joined = layoutText(atoms.map(\.text))
        for (index, range) in joined.ranges.enumerated() {
            atoms[index].textStart = range.lowerBound
            atoms[index].textEnd = range.upperBound
        }
        let units = Array(joined.text.utf16)
        let english = TimedTextLanguage.primary(language) == "en"
        var counts = [0.0]
        for atom in atoms { counts.append(counts[counts.count - 1] + wordCount(atom.text)) }
        let boundaries = (0 ... atoms.count).map { boundary(at: $0, in: atoms, english: english) }

        var costs = [Double](repeating: .infinity, count: atoms.count + 1)
        var previous = [Int](repeating: -1, count: atoms.count + 1)
        costs[0] = 0
        // Shortest path over every cut: each phrase is judged against the best complete prefix.
        for end in 1 ... atoms.count {
            var start = end - 1
            while start >= 0 {
                let duration = max(0, atoms[end - 1].end - atoms[start].start)
                let words = counts[end] - counts[start]
                let withinLimits = duration <= options.maximumSeconds && words <= options.maximumWords
                // Only a single atom may exceed the limits, and spans only grow as start moves back.
                if !withinLimits && start < end - 1 { break }
                let candidate = costs[start] + cost(start, end, atoms: atoms, counts: counts, boundaries: boundaries)
                if candidate < costs[end] - 1e-9 || (abs(candidate - costs[end]) <= 1e-9 && start > previous[end]) {
                    costs[end] = candidate
                    previous[end] = start
                }
                start -= 1
            }
        }

        var cuts: [(Int, Int)] = []
        var end = atoms.count
        while end > 0 {
            let start = previous[end]
            cuts.append((start, end))
            end = start
        }
        let phrases = cuts.reversed().map { start, end in
            let first = atoms[start]
            let last = atoms[end - 1]
            let window = playbackWindow(start, end, atoms: atoms, opening: boundaries[start], closing: boundaries[end], sounds: sounds)
            return TimedPhrase(
                id: "\(Int((first.start * 1_000).rounded()))-\(Int((last.end * 1_000).rounded()))",
                text: String(decoding: units[first.textStart ..< last.textEnd], as: UTF16.self),
                textStart: first.textStart, textEnd: last.textEnd,
                start: Self.rounded(first.start), end: Self.rounded(last.end),
                playbackStart: window.start, playbackEnd: window.end,
                speakerChange: first.speakerChange, recognized: atoms[start ..< end].allSatisfy(\.recognized)
            )
        }
        return Layout(text: joined.text, atoms: atoms, phrases: phrases)
    }

    /// The window that plays or records `atoms[start..<end]` without cutting a word, rounded.
    /// `opening` and `closing` are the boundaries at `start` and `end`. Phrases and sentences
    /// share it, so a sentence's audio follows the same lead and padding as a phrase's.
    func playbackWindow(_ start: Int, _ end: Int, atoms: [Atom], opening: Boundary, closing: Boundary,
                        sounds: [TimedTextCue]) -> (start: Double, end: Double) {
        let owned = atoms[start ..< end]
        let first = atoms[start]
        let last = atoms[end - 1]
        let coarse = owned.allSatisfy { !$0.recognized }
        let before = start > 0 ? atoms[start - 1] : nil
        // A captioned sound fills the gap: no word there to protect, so the phrase gets its
        // usual lead and never reaches back past the sound into the speech before it.
        let afterSound = before.map { previous in sounds.contains { $0.end > previous.end && $0.start < first.start } } ?? false
        let baseStart = playbackStart(first.start, boundary: opening, previous: before, afterSound: afterSound)
        let baseEnd = playbackEnd(last, boundary: closing, next: end < atoms.count ? atoms[end] : nil)
        let lead = baseStart - (coarse ? options.coarseLeadSafety : options.alignedLeadSafety)
        let recognized = owned.allSatisfy(\.recognized)
        var playbackStart = max(0, afterSound ? max(before?.end ?? 0, lead) : lead)
        var playbackEnd = baseEnd + options.endSafety
        if recognized {
            playbackStart = max(playbackStart, first.start - options.recognizedMarginLimit)
            playbackEnd = min(playbackEnd, last.end + options.recognizedMarginLimit)
        }
        return (Self.rounded(playbackStart), Self.rounded(playbackEnd))
    }

    /// Milliseconds are as precise as captions get.
    static func rounded(_ seconds: Double) -> Double { (seconds * 1_000).rounded() / 1_000 }

    /// Monotonic atoms: each starts no earlier than the previous one ends.
    static func atoms(_ cues: [TimedTextCue]) -> [Atom] {
        var atoms: [Atom] = []
        var cursor = 0.0
        for cue in cues {
            let text = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let start = max(cursor, cue.start)
            let end = max(cue.end, start + 0.001)
            atoms.append(Atom(text: text, start: start, end: end, recognized: cue.recognized, speakerChange: cue.speakerChange))
            cursor = end
        }
        return atoms
    }

    // MARK: - Words and text

    /// Words in an atom. Unspaced scripts count about three characters per word, so phrase
    /// limits there follow speech length rather than one caption counting as one word.
    func wordCount(_ text: String) -> Double {
        if TimedTextLanguage.runsTogether(language) {
            let letters = text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
            return max(1, (Double(letters) / 3).rounded(.up))
        }
        return Double(max(1, text.split(whereSeparator: \.isWhitespace).count))
    }

    func join(_ texts: [String]) -> String { layoutText(texts).text }

    /// Atom texts joined into one line, with each atom's UTF-16 range in it. Unspaced scripts
    /// run together. Otherwise atoms are joined with a space, and then, in this order, spaces
    /// before `, . ; : ! ? … ] )` and after `( [` are dropped and other runs of spaces become
    /// one (Deep Shadow's `/\s+([,.;:!?…\])])/`, `/([(\[])\s+/`, and `/\s+/` replacements).
    func layoutText(_ texts: [String]) -> (text: String, ranges: [Range<Int>]) {
        if TimedTextLanguage.runsTogether(language) {
            var ranges: [Range<Int>] = []
            var offset = 0
            for text in texts {
                let length = text.utf16.count
                ranges.append(offset ..< offset + length)
                offset += length
            }
            return (texts.joined(), ranges)
        }
        // Each scalar remembers its atom; the separator spaces belong to none.
        var scalars: [(scalar: Unicode.Scalar, atom: Int)] = []
        for (index, text) in texts.enumerated() {
            if index > 0 { scalars.append((Unicode.Scalar(" "), -1)) }
            scalars.append(contentsOf: text.unicodeScalars.map { ($0, index) })
        }
        /// Each maximal run of spaces, as `keep` decides from the scalars around it.
        func runs(_ input: [(scalar: Unicode.Scalar, atom: Int)],
                  _ keep: (_ before: Unicode.Scalar?, _ after: Unicode.Scalar?, _ run: ArraySlice<(scalar: Unicode.Scalar, atom: Int)>)
                      -> [(scalar: Unicode.Scalar, atom: Int)]) -> [(scalar: Unicode.Scalar, atom: Int)] {
            var output: [(scalar: Unicode.Scalar, atom: Int)] = []
            output.reserveCapacity(input.count)
            var index = 0
            while index < input.count {
                guard Self.isRegexSpace(input[index].scalar) else {
                    output.append(input[index])
                    index += 1
                    continue
                }
                var end = index
                while end < input.count, Self.isRegexSpace(input[end].scalar) { end += 1 }
                output.append(contentsOf: keep(output.last?.scalar, end < input.count ? input[end].scalar : nil, input[index ..< end]))
                index = end
            }
            return output
        }
        let closing: Set<Unicode.Scalar> = [",", ".", ";", ":", "!", "?", "…", "]", ")"]
        scalars = runs(scalars) { _, after, run in after.map(closing.contains) == true ? [] : Array(run) }
        scalars = runs(scalars) { before, _, run in before == "(" || before == "[" ? [] : Array(run) }
        scalars = runs(scalars) { _, _, run in [(Unicode.Scalar(" "), run.first!.atom)] }

        var text = String.UnicodeScalarView()
        var ranges = [Range<Int>?](repeating: nil, count: texts.count)
        var offset = 0
        for (scalar, atom) in scalars {
            text.append(scalar)
            let length = UTF16.width(scalar)
            if atom >= 0 { ranges[atom] = (ranges[atom]?.lowerBound ?? offset) ..< offset + length }
            offset += length
        }
        // Atoms are trimmed and not empty, so each keeps at least one scalar; the fallback
        // places an empty one at the end for safety.
        var previousEnd = 0
        let resolved = ranges.map { range -> Range<Int> in
            let resolved = range ?? previousEnd ..< previousEnd
            previousEnd = resolved.upperBound
            return resolved
        }
        return (String(text), resolved)
    }

    /// ICU's regular expression `\s`: `[\t\n\f\r\p{Z}]`.
    static func isRegexSpace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "\t", "\n", "\u{0C}", "\r": return true
        default:
            switch scalar.properties.generalCategory {
            case .spaceSeparator, .lineSeparator, .paragraphSeparator: return true
            default: return false
            }
        }
    }

    static let closers = #"["'”’»)\]」』）】]*"#

    /// Sentence ends, in Latin and CJK punctuation, except English titles and initialisms.
    func isSentenceEnd(_ text: String, english: Bool) -> Bool {
        guard text.range(of: #"[.!?…。！？]"# + Self.closers + "$", options: .regularExpression) != nil else { return false }
        return !(english && Self.endsWithEnglishAbbreviation(text))
    }

    /// `text` ends with an English title or initialism whose period ends no sentence (Dr.,
    /// U.S.), in an English transcript. Sentence segmentation uses it to keep "Dr. Smith" whole.
    public func endsWithAbbreviation(_ text: String) -> Bool {
        TimedTextLanguage.primary(language) == "en" && Self.endsWithEnglishAbbreviation(text)
    }

    static func endsWithEnglishAbbreviation(_ text: String) -> Bool {
        let abbreviation = #"(?i)\b(dr|jr|mr|mrs|ms|prof|sr|st|vs)\."# + Self.closers + "$"
        let initialism = #"(?i)\b([a-z]\.){2,}"# + Self.closers + "$"
        return text.range(of: abbreviation, options: .regularExpression) != nil
            || text.range(of: initialism, options: .regularExpression) != nil
    }

    func isClauseEnd(_ text: String) -> Bool {
        text.range(of: #"[,;:—–、，；：]"# + Self.closers + "$", options: .regularExpression) != nil
    }

    static let englishClauseStarts: Set<String> = [
        "although", "because", "but", "if", "or", "since", "so", "though", "unless", "until", "when", "whenever",
        "whereas", "while",
    ]

    /// English words a phrase should neither end on nor, unless a clause starts, begin with.
    static let englishDanglingWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "because", "but", "by", "for", "from", "if", "in", "is", "just", "not",
        "of", "on", "only", "or", "the", "to", "was", "were", "which", "who", "with",
    ]

    static func normalizedWord(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "'" })
    }

    /// For a multi-word atom, the word that touches the boundary.
    private static func edgeWord(_ text: String, last: Bool) -> String {
        let words = text.split(whereSeparator: \.isWhitespace)
        return normalizedWord(String((last ? words.last : words.first) ?? ""))
    }

    // MARK: - Costs

    func boundary(at index: Int, in atoms: [Atom], english: Bool) -> Boundary {
        guard index > 0, index < atoms.count else { return Boundary(kind: .edge, gap: 0) }
        let previous = atoms[index - 1]
        let next = atoms[index]
        let gap = next.start - previous.end
        var boundary = Boundary(kind: .forced, gap: gap)
        let nextWord = Self.edgeWord(next.text, last: false)
        boundary.sentence = isSentenceEnd(previous.text, english: english)
        boundary.clause = isClauseEnd(previous.text) || (english && Self.englishClauseStarts.contains(nextWord))
        boundary.speaker = next.speakerChange
        boundary.silence = gap >= options.silenceSeconds
        if english {
            boundary.previousDangling = Self.englishDanglingWords.contains(Self.edgeWord(previous.text, last: true))
            boundary.nextDangling = Self.englishDanglingWords.contains(nextWord)
        }
        boundary.kind = boundary.speaker ? .speaker : boundary.silence ? .silence : boundary.sentence ? .sentence
            : boundary.clause ? .clause : gap > 0 ? .wordGap : .forced
        // Independent signals add up; a real silence is the strongest, and syntax breaks ties.
        let gapReward = boundary.silence ? 48 + min(14, gap * 20) : gap > 0 ? min(18, gap / options.silenceSeconds * 18) : 0
        let reward = gapReward + (boundary.speaker ? 46 : 0) + (boundary.sentence ? 38 : 0) + (boundary.clause ? 20 : 0)
        boundary.reward = min(76, reward)
        return boundary
    }

    func cost(_ start: Int, _ end: Int, atoms: [Atom], counts: [Double], boundaries: [Boundary]) -> Double {
        let boundary = boundaries[end]
        let opening = boundaries[start]
        let duration = max(0, atoms[end - 1].end - atoms[start].start)
        let words = counts[end] - counts[start]
        let durationOver = max(0, duration - options.targetSeconds)
        let wordsOver = max(0, words - options.targetWords)
        let complete = end == atoms.count || boundary.sentence || boundary.speaker || boundary.silence
        var cost = 32 + durationOver * durationOver * 7 + wordsOver * wordsOver * 2.5
        // Weak cuts keep phrases near the preferred size; strong ones may keep short utterances.
        if !complete {
            cost += max(0, options.targetSeconds - duration) * 0.65 + max(0, options.targetWords - words) * 0.7
            if words <= 2 { cost += 24 }
        }
        if start > 0, words <= 2, !opening.silence, !opening.speaker, !opening.sentence {
            cost += words <= 1 ? 96 : 64
        }
        if end < atoms.count {
            cost -= boundary.reward
            if boundary.kind == .forced { cost += 30 }
            if boundary.previousDangling { cost += boundary.speaker || boundary.silence ? 8 : 72 }
            if boundary.nextDangling && !boundary.clause { cost += boundary.speaker || boundary.silence ? 3 : 48 }
        }
        return cost
    }

    func playbackStart(_ start: Double, boundary: Boundary, previous: Atom?, afterSound: Bool = false) -> Double {
        guard let previous else { return max(0, start - options.leadPadding) }
        if afterSound { return max(previous.end, start - options.leadPadding) }
        if boundary.gap > 0 {
            // Starting from the previous word's end may add silence but never skips a word
            // that began before its caption appeared.
            if boundary.kind == .silence { return previous.end }
            return max(0, min(previous.end, start - options.leadPadding))
        }
        return boundary.kind == .forced ? max(0, start - options.leadPadding) : start
    }

    func playbackEnd(_ last: Atom, boundary: Boundary, next: Atom?) -> Double {
        guard let next else { return last.end + options.tailPadding }
        if boundary.gap > 0 {
            // Recognized word starts are reliable and their ends are estimates, so the next
            // word's start is the safest right edge.
            if last.recognized && next.recognized { return next.start }
            return min(next.start, last.end + min(options.tailPadding, boundary.gap * 0.45))
        }
        return boundary.kind == .forced ? last.end + options.forcedOverlap : last.end
    }
}
