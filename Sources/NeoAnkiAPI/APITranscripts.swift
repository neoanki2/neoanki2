import Foundation
import NeoAnkiReading
import NeoAnkiTimedMedia

// Video sentence mining over the local API: a caption page hands over the raw caption tracks it
// can read (YouTube json3 or XML, WebVTT, SRT, or cues the browser parsed), and the app picks
// the track for the learning language and plans its phrases. The companion only draws them.

enum APITranscriptLimits {
    /// Tracks in one request: a video's captions in the learning language, rarely more than two.
    static let maximumTracks = 8
    /// UTF-8 bytes of a request. Two hours of recognized captions in json3 are about 4 MB.
    static let maximumBodyBytes = 16_000_000
    static let maximumCues = 20_000
    static let maximumCueTextBytes = 4_096
    static let maximumNameBytes = 1_024
    /// A sentence longer than this is a run without sentence punctuation (lyrics, a missing
    /// period) rather than one a card can hold, so it is cut at the planner's phrases.
    static let maximumSentenceSeconds = 30.0
}

struct TranscriptCueInput: Decodable {
    let start: Double
    let end: Double
    let text: String
}

struct TranscriptTrackInput: Decodable {
    let language: String
    let kind: TimedTextTrack.Kind?
    let name: String?
    let format: TimedTextFormat?
    let body: String?
    let cues: [TranscriptCueInput]?
}

struct TranscriptInput: Decodable {
    let language: String
    let tracks: [TranscriptTrackInput]
}

struct APITranscriptTrack: Encodable, Sendable {
    let index: Int
    let language: String
    let kind: TimedTextTrack.Kind
}

struct APITranscriptAtom: Encodable, Sendable {
    let textStart: Int
    let textEnd: Int
    let start: Double
    let end: Double
    let recognized: Bool
}

struct APITranscriptSentence: Encodable, Sendable, Equatable {
    let id: String
    let textStart: Int
    let textEnd: Int
    let text: String
    let start: Double
    let end: Double
    let playbackStart: Double
    let playbackEnd: Double
    let coarse: Bool
}

struct APITranscript: Encodable, Sendable {
    let track: APITranscriptTrack
    let text: String
    let phrases: [TimedPhrase]
    let atoms: [APITranscriptAtom]
    let sentences: [APITranscriptSentence]

    init(_ transcript: TimedTranscript) {
        track = APITranscriptTrack(index: transcript.trackIndex, language: transcript.language, kind: transcript.kind)
        text = transcript.text
        phrases = transcript.phrases
        let atoms = transcript.atoms
        self.atoms = atoms.map {
            APITranscriptAtom(textStart: $0.textStart, textEnd: $0.textEnd, start: $0.start, end: $0.end, recognized: $0.recognized)
        }
        sentences = Self.sentences(of: transcript, atoms: atoms)
    }

    /// The transcript's sentences, as Reading Mode's segmenter (ICU) finds them in its whole
    /// text with the language's standard abbreviation exceptions (`ss=standard`: Mr. Smith),
    /// and the phrase planner's English titles and initialisms (Dr. Smith, the U.S. Army), each
    /// timed by the atoms it overlaps. A new speaker also starts a sentence. A stretch without
    /// sentence punctuation (unpunctuated recognized captions) that crosses phrases, or any
    /// sentence longer than `maximumSentenceSeconds`, is cut at the phrases, whose cuts already
    /// follow silences and clauses.
    static func sentences(of transcript: TimedTranscript, atoms: [TimedAtom]) -> [APITranscriptSentence] {
        let units = Array(transcript.text.utf16)
        func trimmed(_ start: Int, _ end: Int) -> (Int, Int)? {
            var start = start, end = end
            while start < end, isSpace(units[start]) { start += 1 }
            while end > start, isSpace(units[end - 1]) { end -= 1 }
            return start < end ? (start, end) : nil
        }
        let planner = PhrasePlanner(language: transcript.language)
        var segments: [(Int, Int)] = []
        var open: Int?
        for segment in ReadingSegmenter(language: "\(transcript.language)@ss=standard").sentences(transcript.text) {
            let start = open ?? segment.index
            if let end = trimmed(segment.index, segment.end)?.1,
               planner.endsWithAbbreviation(String(decoding: units[segment.index ..< end], as: UTF16.self)) {
                open = start
                continue
            }
            segments.append((start, segment.end))
            open = nil
        }
        if let open { segments.append((open, units.count)) }
        // Segments, speaker starts, and phrases are all in text order: each is walked once.
        let speakerStarts = atoms.filter(\.speakerChange).map(\.textStart)
        var speaker = 0
        var pieces: [(Int, Int)] = []
        for (segmentStart, segmentEnd) in segments {
            var start = segmentStart
            while speaker < speakerStarts.count, speakerStarts[speaker] <= segmentStart { speaker += 1 }
            while speaker < speakerStarts.count, speakerStarts[speaker] < segmentEnd {
                if let piece = trimmed(start, speakerStarts[speaker]) { pieces.append(piece) }
                start = speakerStarts[speaker]
                speaker += 1
            }
            if let piece = trimmed(start, segmentEnd) { pieces.append(piece) }
        }
        let phrases = transcript.phrases
        var phrase = 0
        var sentences: [APITranscriptSentence] = []
        for (start, end) in pieces {
            guard let span = transcript.span(textStart: start, textEnd: end) else { continue }
            while phrase < phrases.count, phrases[phrase].textEnd <= start { phrase += 1 }
            let crossesPhrases = phrase + 1 < phrases.count && phrases[phrase + 1].textStart < end
            guard crossesPhrases, !isTerminated(units[start ..< end])
                || span.end - span.start > APITranscriptLimits.maximumSentenceSeconds else {
                sentences.append(sentence(span, units))
                continue
            }
            var index = phrase
            while index < phrases.count, phrases[index].textStart < end {
                if let piece = trimmed(max(start, phrases[index].textStart), min(end, phrases[index].textEnd)),
                   let span = transcript.span(textStart: piece.0, textEnd: piece.1) {
                    sentences.append(sentence(span, units))
                }
                index += 1
            }
        }
        return sentences
    }

    private static func sentence(_ span: TimedSpan, _ units: [UInt16]) -> APITranscriptSentence {
        APITranscriptSentence(
            id: "\(span.textStart)-\(span.textEnd)", textStart: span.textStart, textEnd: span.textEnd,
            text: String(decoding: units[span.textStart ..< span.textEnd], as: UTF16.self),
            start: span.start, end: span.end, playbackStart: span.playbackStart, playbackEnd: span.playbackEnd,
            coarse: span.coarse
        )
    }

    private static func isSpace(_ unit: UInt16) -> Bool {
        Unicode.Scalar(unit).map { ReadingSegmenter.trim(String($0)).isEmpty } ?? false
    }

    /// The text ends with sentence punctuation (Unicode Sentence_Terminal: . ! ? … 。 and
    /// their kin), before any closing quotes or brackets.
    private static func isTerminated(_ units: ArraySlice<UInt16>) -> Bool {
        let scalars = String(decoding: units, as: UTF16.self).unicodeScalars
        let last = scalars.reversed().first { scalar in
            !(scalar == "\"" || scalar == "'"
                || [.closePunctuation, .finalPunctuation].contains(scalar.properties.generalCategory))
        }
        return last?.properties.isSentenceTerminal ?? false
    }
}

extension NeoAnkiAPIService {
    func readingTranscript(_ request: APIRequest) async throws -> APIResponse {
        guard request.body.count <= APITranscriptLimits.maximumBodyBytes else {
            throw APIServiceError.problem(
                status: 413, code: "payload_too_large", title: "Payload too large",
                detail: "Transcript requests may not exceed \(APITranscriptLimits.maximumBodyBytes) bytes."
            )
        }
        let input: TranscriptInput
        do {
            input = try APIJSON.decodeStrict(TranscriptInput.self, from: request.body, allowedKeys: ["language", "tracks"])
        } catch let error as APIServiceError {
            throw error
        } catch {
            throw APIServiceError.validation("The request body must be a JSON object with a language and its caption tracks.")
        }
        guard isVocabularyLanguageCode(input.language) else {
            throw APIServiceError.validation("Choose a learning language.", pointer: "/language")
        }
        guard (1 ... APITranscriptLimits.maximumTracks).contains(input.tracks.count) else {
            throw APIServiceError.validation("Send 1 to \(APITranscriptLimits.maximumTracks) caption tracks.", pointer: "/tracks")
        }
        var tracks: [TimedTextTrack] = []
        for (index, track) in input.tracks.enumerated() {
            let pointer = "/tracks/\(index)"
            guard isVocabularyLanguageCode(track.language) else {
                throw APIServiceError.validation("Each track needs its language.", pointer: "\(pointer)/language")
            }
            if let name = track.name, name.utf8.count > APITranscriptLimits.maximumNameBytes {
                throw APIServiceError.validation("A track name may be at most \(APITranscriptLimits.maximumNameBytes) bytes.",
                                                 pointer: "\(pointer)/name")
            }
            let content: TimedTextTrack.Content
            switch (track.body, track.cues) {
            case let (body?, nil):
                content = .body(body, format: track.format)
            case let (nil, cues?):
                guard cues.count <= APITranscriptLimits.maximumCues else {
                    throw APIServiceError.validation("A track may have at most \(APITranscriptLimits.maximumCues) cues.",
                                                     pointer: "\(pointer)/cues")
                }
                if let bad = cues.firstIndex(where: { !$0.start.isFinite || !$0.end.isFinite || $0.start < 0 || $0.end < $0.start
                    || $0.text.utf8.count > APITranscriptLimits.maximumCueTextBytes }) {
                    throw APIServiceError.validation(
                        "Each cue needs a start, an end no earlier than its start, in seconds, and at most \(APITranscriptLimits.maximumCueTextBytes) bytes of text.",
                        pointer: "\(pointer)/cues/\(bad)"
                    )
                }
                content = .cues(cues.map { TimedTextCue(start: $0.start, end: $0.end, text: $0.text) })
            default:
                throw APIServiceError.validation("Send each track's captions as either body or cues.", pointer: pointer)
            }
            tracks.append(TimedTextTrack(language: track.language, kind: track.kind, name: track.name, content: content))
        }
        let language = input.language
        // Planning an hour of captions takes a fraction of a second; it runs off this actor.
        let result = await Task.detached(priority: .userInitiated) {
            Result { () throws(TimedTranscript.Failure) in try TimedTranscript.make(language: language, tracks: tracks) }
        }.value
        switch result {
        case let .success(transcript):
            // Sentence segmentation is linear in the text; it also runs off this actor.
            let body = await Task.detached(priority: .userInitiated) { APITranscript(transcript) }.value
            return try .json(body)
        case .failure(.noTrackInLanguage):
            throw APIServiceError.problem(
                status: 422, code: "no_captions_in_language", title: "No captions in this language",
                detail: "None of the caption tracks is in \(Self.languageName(language))."
            )
        case .failure(.unreadable):
            throw APIServiceError.problem(
                status: 422, code: "unreadable_captions", title: "Captions unreadable",
                detail: "The captions in \(Self.languageName(language)) could not be read or contain no speech."
            )
        }
    }

    static func languageName(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }
}
