import Foundation

/// One piece of Japanese text joined without a gap, from word-like segmenter output after
/// `JapaneseWords.unfused`: UTF-16 offsets into the block.
struct JapanesePiece: Equatable {
    var index: Int
    var length: Int
    var text: String
    /// Split out of a segmenter piece: a hiragana character, or a particle after kanji.
    var fused = false
    /// The segmenter piece a hiragana character was split from.
    var origin: (index: Int, length: Int, text: String)?

    var end: Int { index + length }

    static func == (left: Self, right: Self) -> Bool {
        left.index == right.index && left.length == right.length && left.fused == right.fused
            && left.origin?.index == right.origin?.index && left.origin?.length == right.origin?.length
    }
}

/// A word Reading Mode reads in Japanese text: UTF-16 offsets into the block.
struct JapaneseWord: Equatable {
    var index: Int
    var length: Int
    var text: String
}

/// Japanese word joining, ported from the Chrome companion's former JavaScript: the segmenter's pieces (食|べ|ま|した, 云|っ|た)
/// joined back into the dictionary words the pack resolves (食べました, 云った), with particles
/// marking where one word ends and the next begins.
enum JapaneseWords {
    /// Particles that only mark grammar. Reading Mode does not count them as vocabulary, like
    /// numbers; their dictionary matches are unrelated homographs (の → 乃, 幅, 箆, 野).
    static let particles: Set<String> = Set(("は が を に へ で と も の や か ね よ わ ぞ ぜ さ な から まで より ほど だけ しか "
        + "ばかり のみ など とか やら こそ さえ すら でも とも けど けれど けれども のに ので ずつ には では とは にも へは からは までは")
        .split(separator: " ").map(String.init))
    /// Honorific prefixes (お困り, ご主人) and ん, spoken の: grammar like particles, but they join the
    /// word after them when the dictionary lists the whole (お母さん, んだ).
    static let prefixes: Set<String> = ["お", "ご", "ん"]
    /// The copula's dictionary forms, which で begins (で|ある, で|した).
    static let copula: Set<String> = ["だ", "です", "である"]
    /// Sentence-final particles, which close a clause instead of leading into the next word, so a
    /// span may start with one: よ|かった is 良かった.
    static let finalParticles: Set<String> = ["よ", "ね", "わ", "ぞ", "ぜ", "さ", "な"]
    /// Particle pieces that also begin verbs joined to a stem (飛び|か|かって → 飛びかかる).
    static let verbInitials: Set<String> = ["か", "は", "と", "も"]
    /// Longest run of pieces Reading Mode joins into one Japanese word, in pieces and UTF-16 units.
    static let segmentLimit = 12
    static let characterLimit = 12

    private static let kanjiParticleEnds: Set<UInt16> = Set("のにでとはがをもへや".utf16)
    private static let particleKanjiStarts: Set<UInt16> = Set("のにでとはがをも".utf16)
    private static let noWordStartUnits: Set<UInt16> = Set("っッーゃゅょぁぃぅぇぉゎ".utf16)

    /// No word begins with a small kana or ー.
    static func noWordStart(_ text: String) -> Bool {
        text.utf16.first.map(noWordStartUnits.contains) ?? false
    }

    /// The segmenter's kana pieces often straddle words (に|わか|っ|た for に + わかった), so a hiragana
    /// piece is split into its characters, marked `fused`: they rejoin into the piece, or into other
    /// words, as the dictionary allows. A particle fused with kanji (上の, が解, と同時に) is split off.
    static func unfused(_ piece: JapanesePiece) -> [JapanesePiece] {
        let text = piece.text
        if particles.contains(text) { return [piece] }
        let units = Array(text.utf16)
        let scalars = Array(text.unicodeScalars)
        // /^([\p{scx=Han}々]+)([のにでとはがをもへや])$/u
        if scalars.count >= 2, let last = units.last, kanjiParticleEnds.contains(last),
           scalars.dropLast().allSatisfy({ ReadingText.hasHanExtension($0) || $0 == "々" }) {
            let headLength = units.count - 1
            var head = piece
            head.text = String(decoding: units[..<headLength], as: UTF16.self)
            head.length = headLength
            var tail = piece
            tail.text = String(decoding: units[headLength...], as: UTF16.self)
            tail.index = piece.index + headLength
            tail.length = 1
            tail.fused = true
            return [head, tail]
        }
        // /^([のにでとはがをも])(\p{scx=Han}.*)$/u
        if scalars.count >= 2, particleKanjiStarts.contains(units[0]), ReadingText.hasHanExtension(scalars[1]),
           !scalars.dropFirst(2).contains(where: { [0xA, 0xD, 0x2028, 0x2029].contains($0.value) }) {
            var head = piece
            head.text = String(decoding: units[..<1], as: UTF16.self)
            head.length = 1
            var rest = piece
            rest.text = String(decoding: units[1...], as: UTF16.self)
            rest.index = piece.index + 1
            rest.length = units.count - 1
            return [head] + unfused(rest)
        }
        guard scalars.count >= 2, scalars.allSatisfy({ ReadingText.hasHiraganaExtension($0) || $0 == "ー" }) else { return [piece] }
        var offset = 0
        return scalars.map { scalar in
            let length = scalar.utf16.count
            let character = JapanesePiece(index: piece.index + offset, length: length, text: String(scalar), fused: true,
                                          origin: (piece.index, units.count, text))
            offset += length
            return character
        }
    }

    /// Pieces joined without a gap, in order, split by `unfused`.
    static func runs(_ segments: [JapanesePiece]) -> [[JapanesePiece]] {
        var runs: [[JapanesePiece]] = []
        var run: [JapanesePiece] = []
        for segment in segments.flatMap(unfused) {
            if let previous = run.last, previous.end != segment.index {
                runs.append(run)
                run = []
            }
            run.append(segment)
        }
        if !run.isEmpty { runs.append(run) }
        return runs
    }

    /// The text of every run of two or more adjacent pieces that could be one word, which Reading
    /// Mode asks the pack about before joining.
    static func spans(_ segments: [JapanesePiece], block: UTF16Text) -> [String] {
        var seen = Set<String>()
        var spans: [String] = []
        for run in runs(segments) {
            for start in run.indices where !noWordStart(run[start].text) {
                var end = start + 2
                while end <= min(run.count, start + segmentLimit) {
                    let length = run[end - 1].end - run[start].index
                    if length > characterLimit { break }
                    let text = block.slice(run[start].index, run[end - 1].end)
                    if seen.insert(text).inserted { spans.append(text) }
                    end += 1
                }
            }
        }
        return spans
    }

    /// Every text `words` may ask dictionary forms for in these pieces: each piece with letters
    /// other than a one-character particle or prefix (which never have forms),
    /// each run of up to `segmentLimit` pieces and `characterLimit` units, and each segmenter piece
    /// split into characters.
    static func lookupTexts(_ segments: [JapanesePiece], block: UTF16Text, into texts: inout Set<String>) {
        for run in runs(segments) {
            for start in run.indices {
                let single = run[start]
                // A one-character particle or prefix, or a piece without letters, is never a unit the
                // page asks about, nor a span; a longer particle (では, より) is a span elsewhere.
                if ReadingRules.isCountableWord(single.text, language: "ja")
                    || (single.length > 1 && ReadingText.hasLetter(single.text)) { texts.insert(single.text) }
                if let origin = single.origin, origin.index == single.index { texts.insert(origin.text) }
                var end = start + 2
                while end <= min(run.count, start + segmentLimit) {
                    if run[end - 1].end - run[start].index > characterLimit { break }
                    texts.insert(block.slice(run[start].index, run[end - 1].end))
                    end += 1
                }
            }
        }
    }

    /// Joins the pieces of each run into dictionary words. `formsOf(text)` gives the dictionary
    /// forms the pack resolves a span to; `marked(text)` says whether the reader judged the span as
    /// written. Each run is split into the words that leave the fewest characters outside any
    /// word, then into the fewest words (see `seams` and the particle rules for ties).
    static func words(_ segments: [JapanesePiece], block: UTF16Text, formsOf: (String) -> [String],
                      marked: (String) -> Bool) -> [JapaneseWord] {
        withoutActuallyEscaping(formsOf) { formsOf in
            var words: [JapaneseWord] = []
            for run in runs(segments) {
                var joiner = RunJoiner(run: run, block: block, formsOf: formsOf)
                for (start, end) in joiner.cuts(marked: marked) {
                    words.append(JapaneseWord(index: run[start].index, length: run[end - 1].end - run[start].index, text: joiner.text(start, end)))
                }
            }
            return words
        }
    }
}

/// The dynamic programme that joins one run of pieces into words.
private struct RunJoiner {
    let run: [JapanesePiece]
    let block: UTF16Text
    let formsOf: (String) -> [String]
    private var texts: [Int: String] = [:]
    private var forms: [Int: [String]] = [:]

    init(run: [JapanesePiece], block: UTF16Text, formsOf: @escaping (String) -> [String]) {
        self.run = run
        self.block = block
        self.formsOf = formsOf
    }

    private func slot(_ start: Int, _ end: Int) -> Int { start << 16 | (end - start) }

    /// `joined(run, start, end)`.
    mutating func text(_ start: Int, _ end: Int) -> String {
        guard start < end else { return "" }
        let slot = slot(start, end)
        if let text = texts[slot] { return text }
        let text = block.slice(run[start].index, run[end - 1].end)
        texts[slot] = text
        return text
    }

    mutating func length(_ start: Int, _ end: Int) -> Int {
        start < end ? run[end - 1].end - run[start].index : 0
    }

    mutating func forms(_ start: Int, _ end: Int) -> [String] {
        let slot = slot(start, end)
        if let forms = forms[slot] { return forms }
        let value = formsOf(text(start, end))
        forms[slot] = value
        return value
    }

    mutating func isWord(_ start: Int, _ end: Int) -> Bool {
        !forms(start, end).isEmpty && !JapaneseWords.noWordStart(text(start, end))
    }

    func isParticle(_ index: Int) -> Bool { JapaneseWords.particles.contains(run[index].text) }

    /// `japaneseSpanIsWord(run.slice(start, end), forms, formsOf, run[start - 1]?.segment)`.
    mutating func spanIsWord(_ start: Int, _ end: Int, forms spanForms: [String]) -> Bool {
        let particles = JapaneseWords.particles
        // A particle split off a fused piece is not a word boundary of its own.
        func piece(_ index: Int) -> String { run[index].fused ? "" : run[index].text }
        guard !spanForms.isEmpty else { return false }
        // Particles side by side stay particles: のに|と, not 二兎.
        if (start ..< end).allSatisfy({ !run[$0].fused && particles.contains(run[$0].text) }) { return false }
        // A word and the particle after it are two words (ない|と, これ|は); で and だ also end the
        // te- and ta-forms of verbs in ぐ, ぬ, ぶ and む: かい|で is 嗅いで.
        let last = piece(end - 1)
        if particles.contains(last), isWord(start, end - 1),
           !((last == "で" || last == "だ") && spanForms.allSatisfy({ form in form.unicodeScalars.last.map { "ぐぬぶむ".unicodeScalars.contains($0) } ?? false })) {
            return false
        }
        // A particle followed by a word is that particle and that word (に|なって, not 担う), unless
        // the dictionary writes the whole span as a word or it is the copula; after が or を the
        // piece is part of the word; the particle's kana may begin a compound verb (のみ|込み).
        let first = piece(start)
        let previous = start > 0 ? run[start - 1].text : nil
        if first == "を" || (particles.contains(first) && !JapaneseWords.finalParticles.contains(first) && isWord(start + 1, end)
            && !spanForms.contains(where: { $0.jsEquals(text(start, end)) }) && !spanForms.contains(where: JapaneseWords.copula.contains)
            && previous != "が" && previous != "を" && !compound(start, end, forms: spanForms, first: first)) {
            return false
        }
        for index in (start + 1) ..< max(start + 1, end - 1) {
            let value = piece(index)
            // を only ever marks an object.
            if value == "を" { return false }
            // A sentence-final particle never stands between two words: 構|わ|ない is 構わない.
            if !particles.contains(value) || JapaneseWords.finalParticles.contains(value) || !isWord(start, index) || !isWord(index + 1, end) {
                continue
            }
            if JapaneseWords.verbInitials.contains(value), isWord(index, end) { continue }
            if spanForms.contains(where: { $0.jsSlice(1).jsContains(value) }) { return false }
        }
        return true
    }

    private mutating func compound(_ start: Int, _ end: Int, forms spanForms: [String], first: String) -> Bool {
        let lastUnit = first.jsSlice(-1)
        return forms(start + 1, end).contains { rest in
            spanForms.contains { form in
                let head = form.jsSlice(0, -rest.jsLength)
                return form.jsLength > rest.jsLength && form.jsHasSuffix(rest)
                    && (head.unicodeScalars.first.map(ReadingText.isHanScript) ?? false)
                    && head.jsLength > 1 && head.jsHasSuffix(lastUnit)
            }
        }
    }

    /// `seams`: words that begin or end inside a segmenter piece cost more than words that keep
    /// its boundaries; breaking a piece that is a word itself costs most.
    private mutating func seams(_ start: Int, _ end: Int) -> Double {
        let first = run[start], last = run[end - 1]
        func cost(_ origin: (index: Int, length: Int, text: String), after: JapanesePiece) -> Double {
            after.text != "だ" && !formsOf(origin.text).isEmpty ? 0.5 : 0.1
        }
        var total = 0.0
        if let origin = first.origin, first.index != origin.index { total += cost(origin, after: first) }
        if let origin = last.origin, last.end != origin.index + origin.length { total += cost(origin, after: run[end]) }
        return total
    }

    /// `particleStart`: a particle before a word is that particle alone, more so right after a word;
    /// ending with one is as unlikely.
    private func particleStart(_ start: Int, _ end: Int) -> Double {
        guard end - start >= 2 else { return 0 }
        func particle(_ piece: JapanesePiece) -> Bool {
            !piece.fused && JapaneseWords.particles.contains(piece.text) && !JapaneseWords.finalParticles.contains(piece.text)
        }
        let leading: Double = particle(run[start]) ? (start > 0 && !isParticle(start - 1) ? 0.6 : 0.3) : 0
        return leading + (particle(run[end - 1]) ? 0.6 : 0)
    }

    /// `leadingParticle`: a word that starts with a particle's kana yields to the particle when the
    /// kana after it begin a longer word written with a kanji; the copula takes what follows.
    private mutating func leadingParticle(_ start: Int, _ end: Int, forms spanForms: [String]) -> Double {
        guard end - start >= 2 else { return 0 }
        if let unit = run[start].text.utf16.first, unit == "だ".utf16.first || unit == "で".utf16.first,
           spanForms.contains(where: JapaneseWords.copula.contains) {
            return -0.3
        }
        // After a word, a particle and the copula are those two (しまった|から|だ, not 体).
        if start > 0, !isParticle(start - 1) {
            for middle in (start + 1) ..< end {
                let particle = text(start, middle)
                if particle.jsLength > 1, JapaneseWords.particles.contains(particle),
                   forms(middle, end).contains(where: JapaneseWords.copula.contains) {
                    return 1.5
                }
            }
        }
        let first = run[start]
        guard first.fused, JapaneseWords.particles.contains(first.text), !JapaneseWords.finalParticles.contains(first.text) else { return 0 }
        var later = end + 1
        while later <= min(run.count, start + 1 + JapaneseWords.segmentLimit) {
            if length(start + 1, later) > JapaneseWords.characterLimit { break }
            if text(start + 1, later).unicodeScalars.contains(where: ReadingText.isHanScript), !forms(start + 1, later).isEmpty { return 1 }
            later += 1
        }
        return 0
    }

    /// `wholePiece`: the pieces are exactly one segmenter piece split by `unfused`.
    private func wholePiece(_ start: Int, _ end: Int) -> Bool {
        let first = run[start], last = run[end - 1]
        guard let head = first.origin, let tail = last.origin else { return false }
        return head.index == tail.index && first.index == head.index && last.end == head.index + head.length
    }

    /// The cuts of the cheapest reading of the run, as `[start, end)` piece ranges.
    mutating func cuts(marked: (String) -> Bool) -> [(Int, Int)] {
        let count = run.count
        var cost = [Double](repeating: 0, count: count + 1)
        var from = [Int](repeating: 0, count: count + 1)
        for end in stride(from: 1, through: count, by: 1) {
            cost[end] = .infinity
            for start in max(0, end - JapaneseWords.segmentLimit) ..< end {
                let size = end - start
                if size > 1, length(start, end) > JapaneseWords.characterLimit { continue }
                let text = text(start, end)
                let spanForms = forms(start, end)
                if size > 1, !(marked(text) || spanIsWord(start, end, forms: spanForms) || wholePiece(start, end)) { continue }
                let known = JapaneseWords.particles.contains(text) || JapaneseWords.prefixes.contains(text) || !ReadingText.hasLetter(text)
                    || marked(text) || !spanForms.isEmpty
                // Evaluated in the former JavaScript's order, so ties break as its goldens record.
                var value = cost[start] + 1
                value = value + (known ? 0 : 1000 * Double(text.jsLength))
                value = value + seams(start, end)
                value = value + particleStart(start, end)
                // A lone particle is likelier than a word that swallows it (に|わかった, not 庭|かった).
                value = value - (size == 1 && JapaneseWords.particles.contains(text) ? 0.05 : 0)
                value = value + leadingParticle(start, end, forms: spanForms)
                if value <= cost[end] {
                    cost[end] = value
                    from[end] = start
                }
            }
        }
        var cuts: [(Int, Int)] = []
        var end = count
        while end > 0 {
            cuts.append((from[end], end))
            end = from[end]
        }
        return cuts.reversed()
    }
}
