import Foundation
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

struct APITranscript: Encodable, Sendable {
    let track: APITranscriptTrack
    let phrases: [TimedPhrase]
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
            return try .json(APITranscript(
                track: APITranscriptTrack(index: transcript.trackIndex, language: transcript.language, kind: transcript.kind),
                phrases: transcript.phrases
            ))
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
