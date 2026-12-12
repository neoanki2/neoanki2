// NeoAnkiTimedMedia: timed text and media for mining cards from recordings and videos.
//
// TimedTextParser reads caption tracks (YouTube json3, srv1 and srv3 XML, WebVTT, SRT, or cues a
// browser already parsed) into cues. PhrasePlanner groups cues and words into natural phrases
// with conservative playback windows. TimedTranscript picks the track for a learning language
// and plans its phrases. Pure and deterministic: no UI, storage or networking.
import Foundation

public enum NeoAnkiTimedMedia {}

/// One caption event with times in seconds from the start of the recording.
public struct TimedTextCue: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String
    /// A new speaker starts with this cue (YouTube marks it with a leading `>>`).
    public var speakerChange: Bool
    /// The cue is one automatically recognized word or fragment, whose start is reliable and
    /// whose end is an estimate. Otherwise it is a human-timed caption, kept whole.
    public var recognized: Bool

    public init(start: Double, end: Double, text: String, speakerChange: Bool = false, recognized: Bool = false) {
        self.start = start
        self.end = end
        self.text = text
        self.speakerChange = speakerChange
        self.recognized = recognized
    }
}

/// A caption phrase to show, look up, and mine. `start` and `end` bound its text exactly;
/// `playbackStart` and `playbackEnd` are the wider window that plays or records it without
/// cutting a word.
public struct TimedPhrase: Equatable, Sendable, Codable {
    public var id: String
    public var text: String
    public var start: Double
    public var end: Double
    public var playbackStart: Double
    public var playbackEnd: Double
    public var speakerChange: Bool
    /// Every word in the phrase came from automatic speech recognition.
    public var recognized: Bool

    public init(id: String, text: String, start: Double, end: Double, playbackStart: Double, playbackEnd: Double,
                speakerChange: Bool, recognized: Bool) {
        self.id = id
        self.text = text
        self.start = start
        self.end = end
        self.playbackStart = playbackStart
        self.playbackEnd = playbackEnd
        self.speakerChange = speakerChange
        self.recognized = recognized
    }
}

enum TimedTextLanguage {
    /// Languages written without spaces between words, joined without spaces and measured by
    /// characters rather than words (the same set as `VocabularySet.occurrences`).
    static func runsTogether(_ language: String) -> Bool {
        ["ja", "zh", "yue", "th", "lo", "km", "my"].contains(primary(language))
    }

    static func primary(_ language: String) -> String {
        String(language.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "")
    }
}
