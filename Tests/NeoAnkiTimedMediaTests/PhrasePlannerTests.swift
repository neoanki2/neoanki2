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

    // From a live TED talk (iG9CE55wbtY): a phrase after captioned laughter was played from the
    // last word before the laughter, 5 s early, so its mined audio began in the previous sentence.
    func testCaptionedSoundsBoundTheNextPhrasesLead() throws {
        let body = #"""
        {"events":[{"tStartMs":79120,"dDurationMs":3960,"segs":[{"utf8":"If you're at a dinner party,\nand you say you work in education --"}]},
        {"tStartMs":83100,"dDurationMs":2750,"segs":[{"utf8":"actually, you're not often\nat dinner parties, frankly."}]},
        {"tStartMs":85870,"dDurationMs":3800,"segs":[{"utf8":"(Laughter)"}]},
        {"tStartMs":89690,"dDurationMs":2430,"segs":[{"utf8":"If you work in education,\nyou're not asked."}]}]}
        """#
        let read = try TimedTextParser.read(body, language: "en")
        XCTAssertEqual(read.sounds.map(\.text), ["(Laughter)"])
        XCTAssertEqual(read.sounds[0].start, 85.87, accuracy: 1e-9)
        XCTAssertEqual(read.sounds[0].end, 89.67, accuracy: 1e-9)
        XCTAssertFalse(read.cues.contains { $0.text == "(Laughter)" })
        let planner = PhrasePlanner(language: "en")
        let afterLaughter = try XCTUnwrap(planner.plan(read.cues, sounds: read.sounds).last)
        XCTAssertEqual(afterLaughter.text, "If you work in education, you're not asked.")
        // Its own lead (0.18 s padding + 1.2 s for coarse captions), inside the laughter.
        XCTAssertEqual(afterLaughter.playbackStart, 88.31, accuracy: 1e-9)
        // Silence that no caption describes keeps the conservative start at the last word.
        let afterSilence = try XCTUnwrap(planner.plan(read.cues).last)
        XCTAssertEqual(afterSilence.playbackStart, 84.65, accuracy: 1e-9)
        // A short sound never lets the lead reach into the speech before it.
        let brief = [TimedTextCue(start: 0, end: 2, text: "Thank you."), TimedTextCue(start: 2.6, end: 4, text: "Next point.")]
        let next = try XCTUnwrap(planner.plan(brief, sounds: [TimedTextCue(start: 2, end: 2.5, text: "(Applause)")]).last)
        XCTAssertEqual(next.playbackStart, 2, accuracy: 1e-9)
    }

    // From a live music video (60ItHLz5WEA): recognized lines a long instrumental apart were
    // played up to the next line, so one sung line made a 16 s clip.
    func testRecognizedPhrasesKeepOnlyASecondOfALongPause() throws {
        let words = ["Where", "are", "you", "now?"].enumerated().map { index, text in
            TimedTextCue(start: 31.76 + Double(index) * 0.3, end: 31.76 + Double(index) * 0.3 + 0.28, text: text, recognized: true)
        }
        let phrases = PhrasePlanner(language: "en").plan(words + [
            TimedTextCue(start: 46.4, end: 46.8, text: "Heat.", recognized: true),
        ])
        XCTAssertEqual(phrases.map(\.text), ["Where are you now?", "Heat."])
        XCTAssertEqual(phrases[0].playbackEnd, phrases[0].end + 1, accuracy: 1e-9)
        XCTAssertEqual(phrases[1].playbackStart, 45.4, accuracy: 1e-9)
        // Close neighbours still meet at the next word's start, as before.
        let close = PhrasePlanner(language: "en").plan(words + [TimedTextCue(start: 33.6, end: 33.9, text: "Heat.", recognized: true)])
        XCTAssertEqual(close.first?.playbackEnd ?? 0, 33.68, accuracy: 1e-9)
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
