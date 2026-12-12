import AVFoundation
import XCTest
@testable import NeoAnkiTimedMedia

final class BrowserAudioTests: XCTestCase {
    private func fixtureData(_ name: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name)"))
    }

    /// `chrome-tone.webm` is two seconds of a 440 Hz tone recorded by headless Chromium's
    /// MediaRecorder (`audio/webm;codecs=opus`, unknown segment size, 100 ms timeslices).
    func testDemuxesChromeRecordings() throws {
        let track = try WebMOpus.demux(try fixtureData("chrome-tone.webm"))
        XCTAssertEqual(track.channels, 2)
        // Chrome writes no pre-skip and 60 ms packets (three 20 ms CELT frames).
        XCTAssertEqual(track.preSkip, 0)
        XCTAssertEqual(track.packets.count, 31)
        XCTAssertEqual(WebMOpusTrack.samples(in: track.packets[0]), 2_880)
        XCTAssertEqual(Double(track.sampleCount) / 48_000, 2, accuracy: 0.15)
    }

    func testConvertsChromeRecordingsToPlayableAAC() throws {
        let m4a = try BrowserAudio.m4a(fromWebM: try fixtureData("chrome-tone.webm"))
        // About 64 kbps of speech, without AVAudioFile's 60 KB of padding.
        XCTAssertLessThan(m4a.count, 20_000)
        // An MPEG-4 file whose ftyp brand is M4A.
        XCTAssertEqual(String(decoding: m4a[4 ..< 8], as: UTF8.self), "ftyp")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("browser-audio-\(UUID().uuidString).m4a")
        try m4a.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.fileFormat.channelCount, 1)
        XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, 2, accuracy: 0.15)
        // The tone survives: the decoded signal is far from silence.
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        let rms = sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count))
        XCTAssertGreaterThan(rms, 0.05)
    }

    func testRejectsWhatIsNotAnOpusRecording() {
        XCTAssertThrowsError(try BrowserAudio.m4a(fromWebM: Data("not webm".utf8))) {
            XCTAssertEqual($0 as? BrowserAudioError, .unreadable(.notWebM))
        }
        XCTAssertThrowsError(try WebMOpus.demux(Data([0x1A, 0x45, 0xDF, 0xA3, 0x80]))) {
            XCTAssertEqual($0 as? WebMError, .noOpusTrack)
        }
    }

    func testATruncatedRecordingKeepsItsWholeBlocks() throws {
        let data = try fixtureData("chrome-tone.webm")
        let track = try WebMOpus.demux(data.prefix(data.count - 37))
        XCTAssertEqual(track.packets.count, 30)
    }

    func testPacketSampleCounts() {
        XCTAssertEqual(WebMOpusTrack.samples(in: Data([0xFC])), 960) // CELT 20 ms, one frame
        XCTAssertEqual(WebMOpusTrack.samples(in: Data([0xFD])), 1_920) // two frames
        XCTAssertEqual(WebMOpusTrack.samples(in: Data([0xFF, 0x03])), 2_880) // three frames
        XCTAssertEqual(WebMOpusTrack.samples(in: Data([0x08])), 960) // SILK 20 ms
        XCTAssertEqual(WebMOpusTrack.samples(in: Data()), 0)
    }
}
