import Foundation

public enum TimedTextFormat: String, Sendable, CaseIterable, Codable {
    /// YouTube's `fmt=json3` timed text.
    case json3
    /// YouTube's XML timed text: srv1 (`<transcript><text start dur>`) or srv3 (`<timedtext><body><p t d>`).
    case xml
    case webvtt
    case srt
}

public enum TimedTextError: Error, Equatable, Sendable {
    /// The body is not in a caption format this parser reads.
    case unrecognizedFormat
    /// The body claims a format but cannot be read as it.
    case malformed(TimedTextFormat)
}

/// Reads caption bodies into cues sorted by start time, with non-speech cues (`[Music]`,
/// `(Applause)`) and empty cues removed. `read` also returns the non-speech cues as sounds,
/// which tell the planner where no one is speaking.
public enum TimedTextParser {
    /// The longest recording a caption time may point into: 48 hours.
    static let maximumSeconds = 172_800.0

    public static func sniff(_ body: String) -> TimedTextFormat? {
        let head = body.drop(while: { $0 == "\u{FEFF}" || $0.isWhitespace }).prefix(512)
        if head.hasPrefix("WEBVTT") { return .webvtt }
        if head.hasPrefix("{") { return .json3 }
        if head.hasPrefix("<") { return .xml }
        if head.range(of: #"^\d+\s+\d{1,2}:\d{2}:\d{2}[,.]\d{1,3}\s*-->"#, options: .regularExpression) != nil {
            return .srt
        }
        return nil
    }

    public static func parse(_ body: String, format: TimedTextFormat? = nil, language: String) throws -> [TimedTextCue] {
        try read(body, format: format, language: language).cues
    }

    /// Caption dialogue for sentence mining, separated at clear breaks in the speech.
    public static func dialogue(_ body: String, format: TimedTextFormat? = nil, language: String) throws -> String {
        let cues = try parse(body, format: format, language: language)
        let planner = PhrasePlanner(language: language)
        var paragraphs: [String] = []
        var texts: [String] = []
        var previousEnd = 0.0
        for cue in cues {
            if !texts.isEmpty, cue.speakerChange || cue.start - previousEnd >= 2 {
                paragraphs.append(planner.join(texts))
                texts.removeAll(keepingCapacity: true)
                previousEnd = cue.end
            }
            texts.append(cue.text)
            previousEnd = max(previousEnd, cue.end)
        }
        if !texts.isEmpty { paragraphs.append(planner.join(texts)) }
        return paragraphs.joined(separator: "\n\n")
    }

    /// The speech cues, and the captioned sounds (`(Laughter)`, `[Music]`) between them.
    public static func read(_ body: String, format: TimedTextFormat? = nil,
                            language: String) throws -> (cues: [TimedTextCue], sounds: [TimedTextCue]) {
        guard let format = format ?? sniff(body) else { throw TimedTextError.unrecognizedFormat }
        let cues: [TimedTextCue]
        switch format {
        case .json3: cues = try json3(body, language: language)
        case .xml: cues = try xml(body, language: language)
        case .webvtt: cues = try webVTT(body)
        case .srt: cues = try srt(body)
        }
        return split(normalized(cues))
    }

    /// Cues a browser already parsed (`TextTrack.cues`), cleaned like any other track.
    public static func cues(_ cues: [TimedTextCue]) -> [TimedTextCue] {
        read(cues: cues).cues
    }

    /// Browser cues, cleaned and split into speech and captioned sounds.
    public static func read(cues: [TimedTextCue]) -> (cues: [TimedTextCue], sounds: [TimedTextCue]) {
        split(normalized(cues.map { cue in
            var cleaned = cue
            cleaned.text = plainText(cue.text)
            return cleaned
        }))
    }

    private static func split(_ cues: [TimedTextCue]) -> (cues: [TimedTextCue], sounds: [TimedTextCue]) {
        (cues.filter { !isNonSpeech($0.text) }, cues.filter { isNonSpeech($0.text) })
    }

    // MARK: - json3

    private struct JSON3: Decodable {
        struct Event: Decodable {
            let tStartMs: Double?
            let dDurationMs: Double?
            let segs: [Segment]?
        }

        struct Segment: Decodable {
            let utf8: String?
            let tOffsetMs: Double?
            let acAsrConf: Double?
        }

        let events: [Event]?
    }

    /// Recognized words carry only a start; their end is estimated from their length and capped
    /// at the next word's start (Deep Shadow `asrWordDurationMs`).
    static func recognizedWordMilliseconds(_ text: String) -> Double {
        let characters = text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
        return min(750, 160 + Double(characters) * 30)
    }

    static func json3(_ body: String, language: String) throws -> [TimedTextCue] {
        let decoded: JSON3
        do { decoded = try JSONDecoder().decode(JSON3.self, from: Data(body.utf8)) }
        catch { throw TimedTextError.malformed(.json3) }
        let events = (decoded.events ?? []).filter { $0.tStartMs != nil }
        // Each event ends where the next later event starts: rolling recognized captions keep
        // their lines on screen long after the next words begin.
        var cues: [TimedTextCue] = []
        for (index, event) in events.enumerated() {
            let start = event.tStartMs ?? 0
            let segments = event.segs ?? []
            guard !segments.isEmpty else { continue }
            let durationEnd = start + (event.dDurationMs ?? 2_000)
            var later = index + 1
            while later < events.count, (events[later].tStartMs ?? 0) <= start { later += 1 }
            let eventEnd = later < events.count ? min(durationEnd, events[later].tStartMs ?? durationEnd) : durationEnd
            let recognized = segments.contains { $0.acAsrConf != nil || $0.tOffsetMs != nil }
            var groups: [(start: Double, parts: [String])] = []
            for segment in segments {
                let segmentStart = start + (segment.tOffsetMs ?? 0)
                if let last = groups.last, segmentStart <= last.start {
                    groups[groups.count - 1].parts.append(segment.utf8 ?? "")
                } else {
                    groups.append((segmentStart, [segment.utf8 ?? ""]))
                }
            }
            var speakerPending = false
            for (groupIndex, group) in groups.enumerated() {
                var text = join(group.parts, language: language)
                if text.hasPrefix(">>") {
                    speakerPending = true
                    text = String(text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                }
                guard !text.isEmpty else {
                    speakerPending = false
                    continue
                }
                if isNonSpeech(text) {
                    // Kept as a sound with its own times; it opens no speaker turn.
                    let end = groupIndex + 1 < groups.count ? groups[groupIndex + 1].start : eventEnd
                    cues.append(TimedTextCue(start: group.start / 1_000, end: max(group.start + 1, end) / 1_000, text: text))
                    speakerPending = false
                    continue
                }
                let naturalEnd = groupIndex + 1 < groups.count ? groups[groupIndex + 1].start : eventEnd
                let end = recognized ? min(naturalEnd, group.start + recognizedWordMilliseconds(text)) : naturalEnd
                cues.append(TimedTextCue(start: group.start / 1_000, end: max(group.start + 1, end) / 1_000, text: text,
                                         speakerChange: speakerPending, recognized: recognized))
                speakerPending = false
            }
        }
        return cues
    }

    /// Join a caption's parts. Recognized English words arrive as "hello", " world"; parts in a
    /// spaced language that run into each other get a space, and unspaced scripts never do.
    static func join(_ parts: [String], language: String) -> String {
        let runsTogether = TimedTextLanguage.runsTogether(language)
        var joined = ""
        for part in parts {
            if !runsTogether, let last = joined.unicodeScalars.last, let first = part.unicodeScalars.first,
               CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".!?,;:")).contains(last),
               CharacterSet.alphanumerics.contains(first) {
                joined += " "
            }
            joined += part
        }
        return collapse(joined)
    }

    // MARK: - XML (srv1, srv3)

    private final class XMLCues: NSObject, XMLParserDelegate {
        let language: String
        var cues: [TimedTextCue] = []
        var failed = false
        private var current: (start: Double, duration: Double?, milliseconds: Bool)?
        private var words: [(offset: Double?, text: String)] = []
        private var text = ""
        private var inWord = false

        init(language: String) { self.language = language }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            switch name {
            case "text":
                if let start = attributes["start"].flatMap(Double.init) {
                    current = (start, attributes["dur"].flatMap(Double.init), false)
                    text = ""
                    words = []
                }
            case "p":
                if let start = attributes["t"].flatMap(Double.init) {
                    current = (start, attributes["d"].flatMap(Double.init), true)
                    text = ""
                    words = []
                }
            case "s":
                guard current != nil else { return }
                if !text.isEmpty { words.append((nil, text)); text = "" }
                inWord = true
                words.append((attributes["t"].flatMap(Double.init), ""))
            case "br":
                text += "\n"
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard current != nil else { return }
            if inWord, !words.isEmpty { words[words.count - 1].text += string } else { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name == "s" { inWord = false; return }
            guard name == "text" || name == "p", let cue = current else { return }
            current = nil
            if !text.isEmpty { words.append((nil, text)) }
            let scale = cue.milliseconds ? 1_000.0 : 1.0
            let start = cue.start / scale
            let end = cue.duration.map { start + $0 / scale } ?? start + 2
            let timed = words.contains { $0.offset != nil } && words.count > 1
            if timed {
                // srv3 recognized captions: one `<s t>` per word, offsets from the line start.
                var groups: [(start: Double, parts: [String])] = []
                for word in words {
                    let wordStart = start + (word.offset ?? 0) / scale
                    if let last = groups.last, wordStart <= last.start { groups[groups.count - 1].parts.append(word.text) }
                    else { groups.append((wordStart, [word.text])) }
                }
                for (index, group) in groups.enumerated() {
                    let text = TimedTextParser.decodeEntities(TimedTextParser.join(group.parts, language: language))
                    guard !text.isEmpty else { continue }
                    let natural = index + 1 < groups.count ? groups[index + 1].start : end
                    let estimate = group.start + TimedTextParser.recognizedWordMilliseconds(text) / 1_000
                    cues.append(TimedTextCue(start: group.start, end: max(group.start + 0.001, min(natural, estimate)),
                                             text: text, recognized: true))
                }
            } else {
                let joined = TimedTextParser.plainText(words.map(\.text).joined())
                cues.append(TimedTextCue(start: start, end: end, text: joined))
            }
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) { failed = true }
    }

    static func xml(_ body: String, language: String) throws -> [TimedTextCue] {
        let parser = XMLParser(data: Data(body.utf8))
        let delegate = XMLCues(language: language)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), !delegate.failed else { throw TimedTextError.malformed(.xml) }
        // `>>` speaker marks in XML captions start the cue text.
        return delegate.cues.map { cue in
            var marked = cue
            if marked.text.hasPrefix(">>") {
                marked.text = String(marked.text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                marked.speakerChange = true
            }
            return marked
        }
    }

    // MARK: - WebVTT and SRT

    static func webVTT(_ body: String) throws -> [TimedTextCue] {
        let blocks = paragraphs(body)
        guard let header = blocks.first, header.first?.hasPrefix("WEBVTT") == true || header.first?.hasPrefix("\u{FEFF}WEBVTT") == true
        else { throw TimedTextError.malformed(.webvtt) }
        var cues: [TimedTextCue] = []
        for block in blocks.dropFirst() {
            guard let first = block.first, !first.hasPrefix("NOTE"), first != "STYLE", first != "REGION" else { continue }
            guard let timingIndex = block.firstIndex(where: { $0.contains("-->") }), timingIndex <= 1,
                  let (start, end) = timing(block[timingIndex], decimal: ".") else { continue }
            // Lines stay apart until rolled lines are removed; normalizing joins them.
            let text = block[(timingIndex + 1)...].map(plainText).filter { !$0.isEmpty }.joined(separator: "\n")
            cues.append(TimedTextCue(start: start, end: end, text: text))
        }
        return removingRolledLines(cues)
    }

    static func srt(_ body: String) throws -> [TimedTextCue] {
        var cues: [TimedTextCue] = []
        for block in paragraphs(body) {
            guard let timingIndex = block.firstIndex(where: { $0.contains("-->") }), timingIndex <= 1,
                  let (start, end) = timing(block[timingIndex], decimal: ",") ?? timing(block[timingIndex], decimal: ".")
            else { continue }
            cues.append(TimedTextCue(start: start, end: end, text: plainText(block[(timingIndex + 1)...].joined(separator: "\n"))))
        }
        guard !cues.isEmpty || body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TimedTextError.malformed(.srt)
        }
        return cues
    }

    private static func paragraphs(_ body: String) -> [[String]] {
        var blocks: [[String]] = []
        var current: [String] = []
        for line in body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !current.isEmpty { blocks.append(current); current = [] }
            } else {
                current.append(String(line))
            }
        }
        if !current.isEmpty { blocks.append(current) }
        return blocks
    }

    private static func timing(_ line: String, decimal: Character) -> (Double, Double)? {
        let sides = line.components(separatedBy: "-->")
        guard sides.count == 2,
              let start = timestamp(sides[0].trimmingCharacters(in: .whitespaces), decimal: decimal),
              let endToken = sides[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first,
              let end = timestamp(String(endToken), decimal: decimal) else { return nil }
        return (start, end)
    }

    /// `hh:mm:ss.ttt` or `mm:ss.ttt` (WebVTT), `hh:mm:ss,ttt` (SRT).
    static func timestamp(_ text: String, decimal: Character) -> Double? {
        let parts = text.split(separator: ":")
        guard (2 ... 3).contains(parts.count), let last = parts.last else { return nil }
        let secondParts = last.split(separator: decimal)
        guard secondParts.count <= 2, let wholeSeconds = secondParts.first,
              let seconds = Int(wholeSeconds), (0..<60).contains(seconds) else { return nil }
        let fraction = secondParts.count == 2 ? Double("0." + secondParts[1]) : 0
        guard let fraction else { return nil }
        var total = Double(seconds) + fraction
        let units = parts.dropLast().reversed()
        for (index, unit) in units.enumerated() {
            guard let value = Int(unit), value >= 0 else { return nil }
            total += Double(value) * (index == 0 ? 60 : 3_600)
        }
        return total
    }

    /// YouTube's automatic WebVTT repeats the previous line above the new one as it scrolls.
    private static func removingRolledLines(_ cues: [TimedTextCue]) -> [TimedTextCue] {
        var result: [TimedTextCue] = []
        for cue in cues {
            var cleaned = cue
            if let previous = result.last {
                let lines = cue.text.split(separator: "\n").map(String.init)
                let previousLast = previous.text.split(separator: "\n").last.map(String.init)
                if lines.count > 1, lines.first == previousLast { cleaned.text = lines.dropFirst().joined(separator: "\n") }
                if cleaned.text == previous.text, cue.start <= previous.end + 0.05 {
                    result[result.count - 1].end = max(previous.end, cue.end)
                    continue
                }
            }
            result.append(cleaned)
        }
        return result
    }

    // MARK: - Text

    /// Caption markup removed: WebVTT and SRT tags (`<i>`, `<c.yellow>`, `<00:00:01.000>`),
    /// SSA overrides (`{\an8}`), entities, and line breaks.
    static func plainText(_ text: String) -> String {
        var cleaned = text.replacingOccurrences(of: #"<[^<>\n]*>"#, with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"\{\\[^{}\n]*\}"#, with: "", options: .regularExpression)
        return collapse(decodeEntities(cleaned))
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "lrm": "\u{200E}",
                     "rlm": "\u{200F}"]
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "&", let semicolon = text[index...].prefix(12).firstIndex(of: ";") {
                let name = String(text[text.index(after: index) ..< semicolon])
                var replacement: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    replacement = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String($0) }
                } else if name.hasPrefix("#") {
                    replacement = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String($0) }
                } else {
                    replacement = named[name]
                }
                if let replacement {
                    result += replacement
                    index = text.index(after: semicolon)
                    continue
                }
            }
            result.append(text[index])
            index = text.index(after: index)
        }
        return result
    }

    static func collapse(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A cue that only describes sound: `[Music]`, `(Applause)`, `♪♪`.
    static func isNonSpeech(_ text: String) -> Bool {
        if text.range(of: #"^(\[[^\]]+\]|\([^()]+\)|［[^］]+］|（[^（）]+）)$"#, options: .regularExpression) != nil { return true }
        return !text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }

    /// Sorted, cleaned, finite cues inside the longest supported recording, speakers kept.
    /// Sound cues stay, for `split` to set apart.
    private static func normalized(_ cues: [TimedTextCue]) -> [TimedTextCue] {
        cues.compactMap { cue -> TimedTextCue? in
            var cleaned = cue
            cleaned.text = collapse(cue.text)
            if cleaned.text.hasPrefix(">>") {
                cleaned.text = String(cleaned.text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                cleaned.speakerChange = true
            }
            guard cue.start.isFinite, cue.end.isFinite, cue.start >= 0, cue.start <= maximumSeconds,
                  !cleaned.text.isEmpty else { return nil }
            cleaned.end = min(max(cue.end, cue.start + 0.001), maximumSeconds)
            return cleaned
        }
        .enumerated()
        .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }
        .map(\.element)
    }
}
