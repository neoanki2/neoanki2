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
    /// The whole track's text: its atoms joined as phrases join them, so every phrase is
    /// `text[textStart..<textEnd]` in UTF-16 offsets.
    public var text: String
    public var phrases: [TimedPhrase]
    /// The planner's atoms, kept to time any stretch of `text`.
    var timing: [PhrasePlanner.Atom]
    var sounds: [TimedTextCue]
    var options: PhrasePlanner.Options

    /// The atoms that time `text`, in order and without overlap.
    public var atoms: [TimedAtom] {
        timing.map {
            TimedAtom(textStart: $0.textStart, textEnd: $0.textEnd, start: PhrasePlanner.rounded($0.start),
                      end: PhrasePlanner.rounded($0.end), recognized: $0.recognized, speakerChange: $0.speakerChange)
        }
    }

    /// The timing of `text[textStart..<textEnd]` (UTF-16 offsets): from the first to the last
    /// atom it overlaps, with the playback window the planner would give a phrase of exactly
    /// those atoms. A stretch that starts or ends inside an atom takes that whole atom and is
    /// coarse. Nil when it overlaps no atom.
    public func span(textStart: Int, textEnd: Int) -> TimedSpan? {
        guard textStart < textEnd else { return nil }
        // The first atom ending after the start, and the first starting at or after the end.
        let first = Self.partition(timing) { $0.textEnd > textStart }
        let end = Self.partition(timing) { $0.textStart >= textEnd }
        guard first < end else { return nil }
        let planner = PhrasePlanner(language: language, options: options)
        let english = TimedTextLanguage.primary(language) == "en"
        let window = planner.playbackWindow(
            first, end, atoms: timing,
            opening: planner.boundary(at: first, in: timing, english: english),
            closing: planner.boundary(at: end, in: timing, english: english), sounds: sounds
        )
        let coarse = textStart > timing[first].textStart || textEnd < timing[end - 1].textEnd
        return TimedSpan(textStart: textStart, textEnd: textEnd,
                         start: PhrasePlanner.rounded(timing[first].start), end: PhrasePlanner.rounded(timing[end - 1].end),
                         playbackStart: window.start, playbackEnd: window.end, coarse: coarse)
    }

    /// The first index whose atom satisfies `predicate`, which holds for a suffix of `atoms`.
    private static func partition(_ atoms: [PhrasePlanner.Atom], _ predicate: (PhrasePlanner.Atom) -> Bool) -> Int {
        var low = 0, high = atoms.count
        while low < high {
            let middle = (low + high) / 2
            if predicate(atoms[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }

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
            let layout = PhrasePlanner(language: track.language, options: options).layout(cues, sounds: read.sounds)
            guard !layout.phrases.isEmpty else { continue }
            let kind = track.kind ?? (cues.allSatisfy(\.recognized) ? .recognized : .captions)
            return TimedTranscript(trackIndex: index, language: track.language, kind: kind, text: layout.text,
                                   phrases: layout.phrases, timing: layout.atoms, sounds: read.sounds, options: options)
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
