import AVFoundation
import Foundation

public enum BrowserAudioError: Error, Equatable, Sendable {
    case unreadable(WebMError)
    case decoder
    case encoder
    case empty
    case tooLong
}

/// Audio a browser recorded (WebM with Opus, from `MediaRecorder`), converted to the AAC `.m4a`
/// the library stores, plays on every Apple device, and syncs. Recordings are a short phrase.
public enum BrowserAudio {
    /// The longest recording converted: a phrase plus its margins.
    public static let maximumSeconds = 30.0
    /// AAC for speech: mono at 64 kbps keeps a sentence well under 100 KB.
    static let bitRate = 64_000
    static let sampleRate = 48_000.0

    public static func m4a(fromWebM data: Data) throws(BrowserAudioError) -> Data {
        let track: WebMOpusTrack
        do { track = try WebMOpus.demux(data) } catch { throw .unreadable(error) }
        guard !track.packets.isEmpty else { throw .empty }
        guard Double(track.sampleCount) / sampleRate <= maximumSeconds + 1 else { throw .tooLong }
        let samples = try decode(track)
        guard !samples.isEmpty else { throw .empty }
        return try encode(samples)
    }

    /// Decoded mono samples at 48 kHz, with the encoder's pre-skip removed.
    static func decode(_ track: WebMOpusTrack) throws(BrowserAudioError) -> [Float] {
        let channels = AVAudioChannelCount(min(2, track.channels))
        // Chrome writes 60 ms packets (three 20 ms frames); each packet's own count is given below.
        let framesPerPacket = UInt32(WebMOpusTrack.samples(in: track.packets[0]))
        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: framesPerPacket, mBytesPerFrame: 0, mChannelsPerFrame: channels, mBitsPerChannel: 0, mReserved: 0
        )
        guard let opus = AVAudioFormat(streamDescription: &description),
              let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: channels, interleaved: false),
              let converter = AVAudioConverter(from: opus, to: pcm) else { throw .decoder }
        var mono: [Float] = []
        mono.reserveCapacity(track.sampleCount)
        var next = 0
        let largest = track.packets.map(\.count).max() ?? 0
        while next < track.packets.count {
            let packet = track.packets[next]
            let frames = AVAudioFrameCount(max(120, WebMOpusTrack.samples(in: packet)))
            guard let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: frames) else { throw .decoder }
            var supplied = false
            var failure: NSError?
            let status = converter.convert(to: output, error: &failure) { _, inputStatus in
                guard !supplied else { inputStatus.pointee = .noDataNow; return nil }
                supplied = true
                let input = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: max(largest, 1))
                packet.withUnsafeBytes { raw in
                    input.data.copyMemory(from: raw.baseAddress!, byteCount: packet.count)
                }
                input.byteLength = UInt32(packet.count)
                input.packetCount = 1
                input.packetDescriptions?.pointee = AudioStreamPacketDescription(
                    mStartOffset: 0, mVariableFramesInPacket: UInt32(WebMOpusTrack.samples(in: packet)),
                    mDataByteSize: UInt32(packet.count)
                )
                inputStatus.pointee = .haveData
                return input
            }
            guard status != .error, failure == nil else { throw .decoder }
            next += 1
            guard let data = output.floatChannelData else { continue }
            let count = Int(output.frameLength)
            for frame in 0 ..< count {
                var sum: Float = 0
                for channel in 0 ..< Int(channels) { sum += data[channel][frame] }
                mono.append(sum / Float(channels))
            }
        }
        return Array(mono.dropFirst(min(track.preSkip, mono.count)))
    }

    static func encode(_ samples: [Float]) throws(BrowserAudioError) -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("neoanki-capture-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitRate,
        ]
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count))
            else { throw BrowserAudioError.encoder }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { source in
                buffer.floatChannelData![0].update(from: source.baseAddress!, count: samples.count)
            }
            try file.write(from: buffer)
        } catch {
            throw .encoder
        }
        do { return try MPEG4.removingPadding(Data(contentsOf: url)) } catch { throw .encoder }
    }
}

/// MPEG-4 files from `AVAudioFile` reserve about 60 KB of `free` padding between the movie
/// header and the samples, four times a sentence's audio. Removing it moves the samples, so
/// the chunk offsets that point at them move too.
enum MPEG4 {
    struct Malformed: Error {}

    private static let containers: Set<String> = ["moov", "trak", "mdia", "minf", "stbl"]

    static func removingPadding(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        let atoms = try topLevel(bytes)
        guard let mdat = atoms.first(where: { $0.type == "mdat" }) else { return data }
        let removedBefore = atoms.filter { $0.type == "free" && $0.start < mdat.start }.reduce(0) { $0 + $1.size }
        var output = [UInt8]()
        output.reserveCapacity(bytes.count)
        for atom in atoms where atom.type != "free" {
            var chunk = Array(bytes[atom.start ..< atom.start + atom.size])
            if atom.type == "moov", removedBefore > 0 { try shiftOffsets(&chunk, range: 8 ..< chunk.count, by: removedBefore) }
            output += chunk
        }
        return Data(output)
    }

    private static func topLevel(_ bytes: [UInt8]) throws -> [(type: String, start: Int, size: Int)] {
        var atoms: [(String, Int, Int)] = []
        var offset = 0
        while offset + 8 <= bytes.count {
            let size = Int(read32(bytes, offset))
            guard size >= 8, offset + size <= bytes.count else { throw Malformed() }
            atoms.append((String(decoding: bytes[offset + 4 ..< offset + 8], as: UTF8.self), offset, size))
            offset += size
        }
        guard offset == bytes.count else { throw Malformed() }
        return atoms
    }

    private static func shiftOffsets(_ bytes: inout [UInt8], range: Range<Int>, by amount: Int) throws {
        var offset = range.lowerBound
        while offset + 8 <= range.upperBound {
            let size = Int(read32(bytes, offset))
            guard size >= 8, offset + size <= range.upperBound else { throw Malformed() }
            let type = String(decoding: bytes[offset + 4 ..< offset + 8], as: UTF8.self)
            if containers.contains(type) {
                try shiftOffsets(&bytes, range: offset + 8 ..< offset + size, by: amount)
            } else if type == "stco" || type == "co64" {
                let wide = type == "co64"
                let count = Int(read32(bytes, offset + 12))
                let width = wide ? 8 : 4
                guard offset + 16 + count * width <= offset + size else { throw Malformed() }
                for index in 0 ..< count {
                    let at = offset + 16 + index * width
                    if wide {
                        let value = UInt64(read32(bytes, at)) << 32 | UInt64(read32(bytes, at + 4))
                        guard value >= UInt64(amount) else { throw Malformed() }
                        write32(&bytes, at, UInt32((value - UInt64(amount)) >> 32))
                        write32(&bytes, at + 4, UInt32(truncatingIfNeeded: value - UInt64(amount)))
                    } else {
                        let value = read32(bytes, at)
                        guard value >= UInt32(amount) else { throw Malformed() }
                        write32(&bytes, at, value - UInt32(amount))
                    }
                }
            }
            offset += size
        }
    }

    private static func read32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        bytes[offset ..< offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func write32(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        for index in 0 ..< 4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (24 - 8 * UInt32(index))) }
    }
}
