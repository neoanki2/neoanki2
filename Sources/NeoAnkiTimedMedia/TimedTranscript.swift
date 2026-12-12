import Foundation

/// One caption track as a video page offers it: raw text in a caption format, or cues the
/// browser already parsed.
public struct TimedTextTrack: Sendable, Equatable {
    public enum Kind: String, Sendable, Codable {
        /// Captions a person wrote and timed.
        case captions
        /// Captions from automatic speech recognition.
        case recognized
    }

    public enum Content: Sendable, Equatable {
        case body(String, format: TimedTextFormat?)
        case cues([TimedTextCue])
    }

    public var language: String
    public var kind: Kind?
    public var name: String?
    public var content: Content

    public init(language: String, kind: Kind? = nil, name: String? = nil, content: Content) {
        self.language = language
        self.kind = kind
        self.name = name
        self.content = content
    }
}

public struct TimedTranscript: Sendable, Equatable {
    /// The track the phrases came from, as an index into the tracks offered.
    public var trackIndex: Int
    public var language: String
    public var kind: TimedTextTrack.Kind
    public var phrases: [TimedPhrase]

    public enum Failure: Error, Equatable, Sendable {
        /// No offered track is in the learning language.
        case noTrackInLanguage
        /// Tracks in the language exist, but none could be read or none had any speech.
        case unreadable(TimedTextError?)
    }

    /// Phrases from the best track in `language`: human captions before recognized ones, a
    /// track's own language before a machine translation, then the page's order. A track that
    /// cannot be read or has no speech yields to the next one.
    public static func make(language: String, tracks: [TimedTextTrack],
                            options: PhrasePlanner.Options = .init()) throws(Failure) -> TimedTranscript {
        let wanted = TimedTextLanguage.primary(language)
        let candidates = tracks.enumerated()
            .filter { TimedTextLanguage.primary($0.element.language) == wanted }
            .sorted { rank($0.element, at: $0.offset, language: language) < rank($1.element, at: $1.offset, language: language) }
        guard !candidates.isEmpty else { throw .noTrackInLanguage }
        var firstError: TimedTextError?
        for (index, track) in candidates {
            let read: (cues: [TimedTextCue], sounds: [TimedTextCue])
            switch track.content {
            case let .cues(raw):
                read = TimedTextParser.read(cues: raw)
            case let .body(body, format):
                do { read = try TimedTextParser.read(body, format: format, language: track.language) }
                catch let error as TimedTextError { firstError = firstError ?? error; continue }
                catch { continue }
            }
            let cues = read.cues
            let phrases = PhrasePlanner(language: track.language, options: options).plan(cues, sounds: read.sounds)
            guard !phrases.isEmpty else { continue }
            let kind = track.kind ?? (cues.allSatisfy(\.recognized) ? .recognized : .captions)
            return TimedTranscript(trackIndex: index, language: track.language, kind: kind, phrases: phrases)
        }
        throw .unreadable(firstError)
    }

    private static func rank(_ track: TimedTextTrack, at offset: Int, language: String) -> (Int, Int, Int, Int) {
        let recognized = track.kind == .recognized ? 1 : 0
        let translated = track.name?.range(of: "translat", options: .caseInsensitive) != nil ? 1 : 0
        // A track in the exact regional language is preferred to another region's.
        let exact = track.language.lowercased() == language.lowercased() ? 0 : 1
        return (recognized, translated, exact, offset)
    }
}
