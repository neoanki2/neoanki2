import XCTest
@testable import NeoAnkiTimedMedia

final class TimedTranscriptTests: XCTestCase {
    func testPrefersHumanCaptionsInTheLearningLanguage() throws {
        let tracks = [
            TimedTextTrack(language: "en", content: .body(try fixture("english.srv1.xml"), format: nil)),
            TimedTextTrack(language: "es", kind: .recognized, content: .body(try fixture("english-recognized.json3"), format: .json3)),
            TimedTextTrack(language: "es-419", kind: .captions, content: .body(try fixture("spanish-captions.json3"), format: .json3)),
        ]
        let transcript = try TimedTranscript.make(language: "es", tracks: tracks)
        XCTAssertEqual(transcript.trackIndex, 2)
        XCTAssertEqual(transcript.kind, .captions)
        XCTAssertEqual(transcript.phrases.first?.text, "Mañana vamos a la playa con mis primos.")
    }

    func testFallsBackWhenTheBestTrackIsEmptyOrBroken() throws {
        let tracks = [
            TimedTextTrack(language: "es", kind: .captions, content: .body("", format: .json3)),
            TimedTextTrack(language: "es", kind: .captions, content: .body("{\"events\":[]}", format: .json3)),
            TimedTextTrack(language: "es", kind: .recognized, content: .body(try fixture("spanish-captions.json3"), format: nil)),
        ]
        let transcript = try TimedTranscript.make(language: "es", tracks: tracks)
        XCTAssertEqual(transcript.trackIndex, 2)
        XCTAssertEqual(transcript.kind, .recognized)
    }

    func testReportsMissingAndUnreadableTracks() {
        XCTAssertThrowsError(try TimedTranscript.make(language: "es", tracks: [
            TimedTextTrack(language: "en", content: .cues([TimedTextCue(start: 0, end: 1, text: "hi")])),
        ])) { XCTAssertEqual($0 as? TimedTranscript.Failure, .noTrackInLanguage) }
        XCTAssertThrowsError(try TimedTranscript.make(language: "es", tracks: [
            TimedTextTrack(language: "es", content: .body("{broken", format: .json3)),
        ])) { XCTAssertEqual($0 as? TimedTranscript.Failure, .unreadable(.malformed(.json3))) }
    }

    func testBrowserCuesInferTheirKind() throws {
        let transcript = try TimedTranscript.make(language: "uk", tracks: [
            TimedTextTrack(language: "uk", content: .cues([TimedTextCue(start: 0, end: 1.5, text: "Привіт.")])),
        ])
        XCTAssertEqual(transcript.kind, .captions)
        XCTAssertEqual(transcript.phrases.map(\.text), ["Привіт."])
    }

    func testTheTranscriptTextHoldsEveryPhraseAtItsOffsets() throws {
        let transcript = try TimedTranscript.make(language: "es", tracks: [
            TimedTextTrack(language: "es", kind: .captions, content: .body(try fixture("spanish-captions.json3"), format: .json3)),
        ])
        XCTAssertEqual(transcript.text, "Mañana vamos a la playa con mis primos. ¿Quieres venir con nosotros? Claro, ¡me encanta el mar!")
        let units = Array(transcript.text.utf16)
        for phrase in transcript.phrases {
            XCTAssertEqual(String(decoding: units[phrase.textStart ..< phrase.textEnd], as: UTF16.self), phrase.text)
        }
        XCTAssertEqual(transcript.phrases.map(\.textStart), [0, 40, 69])
        XCTAssertEqual(transcript.atoms.map(\.textStart), [0, 24, 40, 69])
        XCTAssertEqual(transcript.atoms.map(\.start), [1, 3.5, 6.2, 11.5])
    }

    func testSpansTakeWordBoundsAndMarkPartlyCoveredCuesCoarse() throws {
        let transcript = try TimedTranscript.make(language: "en", tracks: [
            TimedTextTrack(language: "en", content: .cues([
                TimedTextCue(start: 10, end: 13, text: "I missed it. Ana waved."),
                TimedTextCue(start: 13, end: 14.5, text: "She left."),
            ])),
        ])
        XCTAssertEqual(transcript.text, "I missed it. Ana waved. She left.")
        // Inside the first cue: its bounds and playback window, flagged coarse.
        let first = try XCTUnwrap(transcript.span(textStart: 0, textEnd: 12))
        XCTAssertEqual(first, TimedSpan(textStart: 0, textEnd: 12, start: 10, end: 13, playbackStart: 8.62, playbackEnd: 13.08, coarse: true))
        let second = try XCTUnwrap(transcript.span(textStart: 13, textEnd: 23))
        XCTAssertTrue(second.coarse)
        XCTAssertEqual(second.start, 10)
        // A whole cue is exact; its window is what the planner gives a phrase of that cue.
        let third = try XCTUnwrap(transcript.span(textStart: 24, textEnd: 33))
        XCTAssertEqual(third, TimedSpan(textStart: 24, textEnd: 33, start: 13, end: 14.5, playbackStart: 11.8, playbackEnd: 14.7, coarse: false))
        XCTAssertEqual(transcript.phrases.last.map { [$0.playbackStart, $0.playbackEnd] }, [11.8, 14.7])
        XCTAssertNil(transcript.span(textStart: 33, textEnd: 33))

        let recognized = try TimedTranscript.make(language: "en", tracks: [
            TimedTextTrack(language: "en", kind: .recognized, content: .body(try fixture("english-recognized.json3"), format: .json3)),
        ])
        for phrase in recognized.phrases {
            let span = try XCTUnwrap(recognized.span(textStart: phrase.textStart, textEnd: phrase.textEnd))
            XCTAssertEqual([span.start, span.end, span.playbackStart, span.playbackEnd],
                           [phrase.start, phrase.end, phrase.playbackStart, phrase.playbackEnd])
            XCTAssertFalse(span.coarse)
        }
    }
}
