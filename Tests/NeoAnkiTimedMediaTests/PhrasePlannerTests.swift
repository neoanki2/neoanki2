import XCTest
@testable import NeoAnkiTimedMedia

final class PhrasePlannerTests: XCTestCase {
    func testRecognizedEnglishCutsAtSilenceAndSpeakerChange() throws {
        let cues = try TimedTextParser.parse(try fixture("english-recognized.json3"), language: "en")
        let phrases = PhrasePlanner(language: "en").plan(cues)
        XCTAssertEqual(phrases.map(\.text), [
            "so today we talk about photosynthesis", "plants turn light into sugar", "and that feeds the whole planet",
        ])
        XCTAssertTrue(phrases.allSatisfy(\.recognized))
        XCTAssertEqual(phrases.map(\.speakerChange), [false, false, true])
        for phrase in phrases {
            XCTAssertLessThanOrEqual(phrase.playbackStart, phrase.start)
            XCTAssertGreaterThanOrEqual(phrase.playbackEnd, phrase.end)
        }
        // Between recognized words, playback ends at the next word's start (plus end safety).
        XCTAssertEqual(phrases[0].playbackEnd, 2.98, accuracy: 1e-9)
    }

    func testHumanCaptionsStayWholeAndJoinIntoSentences() throws {
        let cues = try TimedTextParser.parse(try fixture("spanish-captions.json3"), language: "es")
        let phrases = PhrasePlanner(language: "es").plan(cues)
        XCTAssertEqual(phrases.map(\.text), [
            "Mañana vamos a la playa con mis primos.", "¿Quieres venir con nosotros?", "Claro, ¡me encanta el mar!",
        ])
        XCTAssertFalse(phrases.contains(where: \.recognized))
        // Coarse human timing gets the long lead: 1.0 s - 0.18 s padding - 1.2 s, floored at 0.
        XCTAssertEqual(phrases[0].playbackStart, 0)
        XCTAssertEqual(phrases[0].id, "1000-5500")
    }

    func testJapaneseJoinsWithoutSpaces() throws {
        let cues = try TimedTextParser.parse(try fixture("japanese-recognized.json3"), language: "ja")
        let phrases = PhrasePlanner(language: "ja").plan(cues)
        XCTAssertEqual(phrases.map(\.text).joined(), "今日は天気がいいですね散歩に行きましょう")
        XCTAssertFalse(phrases.contains { $0.text.contains(" ") })
    }

    func testUkrainianWebVTT() throws {
        let cues = try TimedTextParser.parse(try fixture("ukrainian.vtt"), language: "uk")
        let phrases = PhrasePlanner(language: "uk").plan(cues)
        XCTAssertEqual(phrases.map(\.text), ["Добрий день, друзі!", "Сьогодні ми говоримо про погоду & клімат."])
    }

    func testLongRunsAreSplitNearTheTargetAndNeverOnAFunctionWord() {
        // 40 evenly spaced recognized words with no punctuation or silences.
        let words = (0 ..< 40).map { "word\($0)" }
        var cues = words.enumerated().map { index, text in
            TimedTextCue(start: Double(index) * 0.35, end: Double(index) * 0.35 + 0.3, text: text, recognized: true)
        }
        cues[11].text = "the"
        let phrases = PhrasePlanner(language: "en").plan(cues)
        XCTAssertGreaterThan(phrases.count, 2)
        for phrase in phrases {
            XCTAssertLessThanOrEqual(phrase.end - phrase.start, 7 + 1e-9)
            XCTAssertLessThanOrEqual(phrase.text.split(separator: " ").count, 16)
            XCTAssertFalse(phrase.text.hasSuffix(" the"))
        }
        XCTAssertEqual(phrases.map(\.text).joined(separator: " ").split(separator: " ").count, 40)
    }

    func testOneLongHumanCaptionIsKeptWhole() {
        let long = TimedTextCue(start: 0, end: 12, text: "A single human caption that goes on far longer than any target phrase would.")
        let phrases = PhrasePlanner(language: "en").plan([long, TimedTextCue(start: 13, end: 14, text: "Next.")])
        XCTAssertEqual(phrases.count, 2)
        XCTAssertEqual(phrases[0].text, long.text)
    }

    func testEnglishTitlesDoNotEndSentences() {
        let planner = PhrasePlanner(language: "en")
        XCTAssertFalse(planner.isSentenceEnd("Mr.", english: true))
        XCTAssertFalse(planner.isSentenceEnd("the U.S.", english: true))
        XCTAssertTrue(planner.isSentenceEnd("done.", english: true))
        XCTAssertTrue(planner.isSentenceEnd("終わり。", english: false))
        XCTAssertTrue(planner.isSentenceEnd("\"Really?\"", english: true))
    }

    func testOverlappingCuesBecomeMonotonic() {
        let phrases = PhrasePlanner(language: "en").plan([
            TimedTextCue(start: 0, end: 3, text: "First speaker talks."),
            TimedTextCue(start: 2, end: 4, text: "Second overlaps."),
        ])
        for (previous, next) in zip(phrases, phrases.dropFirst()) {
            XCTAssertLessThanOrEqual(previous.end, next.start)
        }
    }

    func testEmptyInputHasNoPhrases() {
        XCTAssertEqual(PhrasePlanner(language: "en").plan([]), [])
    }

    func testAnHourOfRecognizedWordsPlansQuickly() {
        let cues = (0 ..< 12_000).map { index in
            TimedTextCue(start: Double(index) * 0.3, end: Double(index) * 0.3 + 0.25, text: "w\(index)", recognized: true)
        }
        let started = Date()
        let phrases = PhrasePlanner(language: "en").plan(cues)
        XCTAssertFalse(phrases.isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }
}
