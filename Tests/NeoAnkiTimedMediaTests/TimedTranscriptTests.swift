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
}
