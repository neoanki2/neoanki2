import XCTest
@testable import NeoAnkiTimedMedia

func fixture(_ name: String, file: StaticString = #filePath) throws -> String {
    let url = URL(fileURLWithPath: "\(file)").deletingLastPathComponent().appendingPathComponent("Fixtures/\(name)")
    return try String(contentsOf: url, encoding: .utf8)
}

final class TimedTextParserTests: XCTestCase {
    func testSniffsEachFormat() throws {
        XCTAssertEqual(TimedTextParser.sniff(try fixture("english-recognized.json3")), .json3)
        XCTAssertEqual(TimedTextParser.sniff(try fixture("english.srv1.xml")), .xml)
        XCTAssertEqual(TimedTextParser.sniff(try fixture("ukrainian.vtt")), .webvtt)
        XCTAssertEqual(TimedTextParser.sniff(try fixture("lecture.srt")), .srt)
        XCTAssertEqual(TimedTextParser.sniff("\u{FEFF}WEBVTT\n"), .webvtt)
        XCTAssertNil(TimedTextParser.sniff("just some words"))
        XCTAssertThrowsError(try TimedTextParser.parse("just some words", language: "en")) {
            XCTAssertEqual($0 as? TimedTextError, .unrecognizedFormat)
        }
    }

    func testRecognizedJSON3SplitsWordsAndEstimatesTheirEnds() throws {
        let cues = try TimedTextParser.parse(try fixture("english-recognized.json3"), language: "en")
        XCTAssertEqual(cues.map(\.text), [
            "so", "today", "we", "talk", "about", "photosynthesis",
            "plants", "turn", "light", "into", "sugar",
            "and", "that", "feeds", "the", "whole", "planet",
        ])
        XCTAssertTrue(cues.allSatisfy(\.recognized))
        // Word starts come from tOffsetMs; an end is the next word's start or a length estimate.
        XCTAssertEqual(cues[1].start, 0.52, accuracy: 1e-9)
        // "so": 160 + 2 × 30 = 220 ms, before the next word starts.
        XCTAssertEqual(cues[0].end, 0.42, accuracy: 1e-9)
        // "photosynthesis": 160 + 14 × 30 = 580 ms, inside the event's end at the next line.
        XCTAssertEqual(cues[5].start, 1.64, accuracy: 1e-9)
        XCTAssertEqual(cues[5].end, 2.22, accuracy: 1e-9)
        // The rolling line is clipped at the next event (the append event at 2.9 s).
        XCTAssertLessThanOrEqual(cues[10].end, 5.2)
        // [Music] is dropped; `>>` marks the next speaker and is removed.
        XCTAssertTrue(cues[11].speakerChange)
        XCTAssertEqual(cues.filter(\.speakerChange).count, 1)
    }

    func testHumanJSON3KeepsWholeCaptionsAndDropsSoundDescriptions() throws {
        let cues = try TimedTextParser.parse(try fixture("spanish-captions.json3"), language: "es")
        XCTAssertEqual(cues.map(\.text), [
            "Mañana vamos a la playa", "con mis primos.", "¿Quieres venir con nosotros?", "Claro, ¡me encanta el mar!",
        ])
        XCTAssertFalse(cues.contains(where: \.recognized))
        XCTAssertEqual(cues[0].start, 1.0)
        XCTAssertEqual(cues[0].end, 3.5)
    }

    func testJapaneseRecognizedWordsAreNotJoinedWithSpaces() throws {
        let cues = try TimedTextParser.parse(try fixture("japanese-recognized.json3"), language: "ja")
        XCTAssertEqual(cues.map(\.text).joined(), "今日は天気がいいですね散歩に行きましょう")
        XCTAssertFalse(cues.contains { $0.text.contains(" ") })
    }

    func testJoinSpacesOnlyBetweenSpacedWords() {
        XCTAssertEqual(TimedTextParser.join(["hello", " world"], language: "en"), "hello world")
        XCTAssertEqual(TimedTextParser.join(["hello", "world"], language: "en"), "hello world")
        XCTAssertEqual(TimedTextParser.join(["don", "'t"], language: "en"), "don't")
        XCTAssertEqual(TimedTextParser.join(["散歩", "に"], language: "ja"), "散歩に")
    }

    func testSrv1DecodesDoubleEscapedEntities() throws {
        let cues = try TimedTextParser.parse(try fixture("english.srv1.xml"), language: "en")
        XCTAssertEqual(cues.map(\.text), [
            "The mitochondria is the", "powerhouse of the cell.", "It's where \"respiration\" happens.",
        ])
        XCTAssertEqual(cues[2].start, 5.6, accuracy: 1e-9)
        XCTAssertEqual(cues[2].end, 8.6, accuracy: 1e-9)
    }

    func testSrv3ReadsTimedWordsAndPlainLines() throws {
        let cues = try TimedTextParser.parse(try fixture("english.srv3.xml"), language: "en")
        XCTAssertEqual(cues.map(\.text), ["hello", "there", "friends", "Welcome back."])
        XCTAssertEqual(cues.map(\.recognized), [true, true, true, false])
        XCTAssertEqual(cues[1].start, 1.4, accuracy: 1e-9)
        XCTAssertEqual(cues[3].start, 4.0, accuracy: 1e-9)
        XCTAssertEqual(cues[3].end, 6.0, accuracy: 1e-9)
    }

    func testWebVTTStripsMarkupSettingsCommentsAndSounds() throws {
        let cues = try TimedTextParser.parse(try fixture("ukrainian.vtt"), language: "uk")
        XCTAssertEqual(cues.map(\.text), ["Добрий день, друзі!", "Сьогодні ми говоримо про погоду & клімат."])
        XCTAssertEqual(cues[0].start, 1.0)
        XCTAssertEqual(cues[1].end, 6.25)
    }

    func testWebVTTMergesYouTubeRolledLines() throws {
        let body = """
        WEBVTT

        00:00:01.000 --> 00:00:02.000
        first words

        00:00:02.000 --> 00:00:03.000
        first words
        next words
        """
        let cues = try TimedTextParser.parse(body, language: "en")
        XCTAssertEqual(cues.map(\.text), ["first words", "next words"])
    }

    func testSRTReadsTagsAndOverrides() throws {
        let cues = try TimedTextParser.parse(try fixture("lecture.srt"), language: "en")
        XCTAssertEqual(cues.map(\.text), ["First line", "Second line, wrapped."])
        XCTAssertEqual(cues[1].start, 3.0)
        XCTAssertEqual(cues[1].end, 5.0)
        // Windows line endings, as most downloaded subtitle files have.
        let windows = try fixture("lecture.srt").replacingOccurrences(of: "\n", with: "\r\n")
        XCTAssertEqual(TimedTextParser.sniff(windows), .srt)
        XCTAssertEqual(try TimedTextParser.parse(windows, language: "en"), cues)
    }

    func testMalformedTimestampDoesNotTrap() {
        XCTAssertNil(TimedTextParser.timestamp("00:00:.", decimal: "."))
        XCTAssertNil(TimedTextParser.timestamp("00:00:-1.000", decimal: "."))
    }

    func testTimestamps() {
        XCTAssertEqual(TimedTextParser.timestamp("01:02:03.250", decimal: "."), 3_723.25)
        XCTAssertEqual(TimedTextParser.timestamp("02:03.5", decimal: "."), 123.5)
        XCTAssertEqual(TimedTextParser.timestamp("00:00:01,000", decimal: ","), 1)
        XCTAssertNil(TimedTextParser.timestamp("00:61.000", decimal: "."))
        XCTAssertNil(TimedTextParser.timestamp("abc", decimal: "."))
    }

    func testMalformedBodiesAreReported() {
        XCTAssertThrowsError(try TimedTextParser.parse("{not json", language: "en")) {
            XCTAssertEqual($0 as? TimedTextError, .malformed(.json3))
        }
        XCTAssertThrowsError(try TimedTextParser.parse("<transcript><text", language: "en")) {
            XCTAssertEqual($0 as? TimedTextError, .malformed(.xml))
        }
    }

    func testBrowserCuesAreCleanedAndSorted() {
        let cues = TimedTextParser.cues([
            TimedTextCue(start: 4, end: 5, text: "<i>second</i>"),
            TimedTextCue(start: 1, end: 2, text: "first"),
            TimedTextCue(start: .nan, end: 2, text: "broken"),
            TimedTextCue(start: 6, end: 7, text: "♪ ♪"),
        ])
        XCTAssertEqual(cues.map(\.text), ["first", "second"])
    }
}
