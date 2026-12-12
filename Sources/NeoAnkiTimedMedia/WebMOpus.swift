import Foundation

/// The Opus audio track of a WebM file, as Chrome's `MediaRecorder` writes it
/// (`audio/webm;codecs=opus`): one EBML segment, often of unknown size, with a track entry and
/// clusters of unlaced SimpleBlocks. Only what that recording needs is read; video tracks,
/// cues, tags, and seek heads are skipped.
public struct WebMOpusTrack: Sendable, Equatable {
    public var channels: Int
    /// Samples at 48 kHz the decoder must discard from the start (OpusHead pre-skip).
    public var preSkip: Int
    /// One Opus packet per block, in file order.
    public var packets: [Data]

    /// 48 kHz samples in a packet, from its TOC byte (RFC 6716 §3.1).
    public static func samples(in packet: Data) -> Int {
        guard let toc = packet.first else { return 0 }
        let config = Int(toc >> 3)
        let frame: Int
        switch config {
        case 0 ... 11: frame = [480, 960, 1_920, 2_880][config % 4]
        case 12 ... 15: frame = [480, 960][config % 2]
        default: frame = [120, 240, 480, 960][config % 4]
        }
        switch toc & 0x3 {
        case 0: return frame
        case 1, 2: return frame * 2
        default:
            guard packet.count > 1 else { return 0 }
            return frame * Int(packet[packet.startIndex + 1] & 0x3F)
        }
    }

    public var sampleCount: Int { packets.reduce(0) { $0 + Self.samples(in: $1) } }
}

public enum WebMError: Error, Equatable, Sendable {
    case notWebM
    case noOpusTrack
    case malformed
    case unsupportedLacing
}

public enum WebMOpus {
    private enum ID {
        static let ebml: UInt32 = 0x1A45_DFA3
        static let segment: UInt32 = 0x1853_8067
        static let tracks: UInt32 = 0x1654_AE6B
        static let trackEntry: UInt32 = 0xAE
        static let trackNumber: UInt32 = 0xD7
        static let codecID: UInt32 = 0x86
        static let codecPrivate: UInt32 = 0x63A2
        static let audio: UInt32 = 0xE1
        static let channels: UInt32 = 0x9F
        static let cluster: UInt32 = 0x1F43_B675
        static let simpleBlock: UInt32 = 0xA3
        static let blockGroup: UInt32 = 0xA0
        static let block: UInt32 = 0xA1
    }

    /// Elements whose children are read; everything else is skipped by its size.
    private static let containers: Set<UInt32> = [ID.segment, ID.tracks, ID.trackEntry, ID.audio, ID.cluster, ID.blockGroup]

    public static func demux(_ data: Data) throws(WebMError) -> WebMOpusTrack {
        let bytes = [UInt8](data)
        var reader = Reader(bytes: bytes)
        guard let first = reader.elementID(), first == ID.ebml, let headerSize = reader.size(), let size = headerSize else {
            throw .notWebM
        }
        reader.offset += Int(size)
        guard reader.offset <= bytes.count else { throw .notWebM }

        var opusTrack: Int?
        var channels = 1
        var preSkip = 0
        var packets: [Data] = []
        // The current track entry, collected until its end.
        var entry: (end: Int, number: Int?, codec: String?, privateData: [UInt8]?, channels: Int?)?

        func finishEntry() {
            guard let current = entry else { return }
            entry = nil
            if opusTrack == nil, current.codec == "A_OPUS", let number = current.number {
                opusTrack = number
                channels = current.channels ?? channels
                if let head = current.privateData, head.count >= 12, head.starts(with: Array("OpusHead".utf8)) {
                    channels = Int(head[9])
                    preSkip = Int(head[10]) | Int(head[11]) << 8
                }
            }
        }

        while reader.offset < bytes.count {
            if let current = entry, reader.offset >= current.end { finishEntry() }
            guard let id = reader.elementID(), let declared = reader.size() else { throw .malformed }
            let start = reader.offset
            // An unknown size (live recordings) runs to the end of the file.
            let end = declared.map { start + Int($0) } ?? bytes.count
            guard end <= bytes.count || declared == nil else {
                // A recording cut short ends inside its last block; keep what is whole.
                if id == ID.simpleBlock || id == ID.block || containers.contains(id) { break }
                throw .malformed
            }
            if containers.contains(id) {
                if id == ID.trackEntry { finishEntry(); entry = (end, nil, nil, nil, nil) }
                continue
            }
            let payload = Array(bytes[start ..< min(end, bytes.count)])
            reader.offset = end
            switch id {
            case ID.trackNumber: entry?.number = Int(Reader.unsigned(payload))
            case ID.codecID: entry?.codec = String(decoding: payload, as: UTF8.self).trimmingCharacters(in: .controlCharacters)
            case ID.codecPrivate: entry?.privateData = payload
            case ID.channels: entry?.channels = Int(Reader.unsigned(payload))
            case ID.simpleBlock, ID.block:
                finishEntry()
                var block = Reader(bytes: payload)
                guard let track = block.vint(), payload.count >= block.offset + 3 else { throw .malformed }
                let flags = payload[block.offset + 2]
                guard flags & 0x06 == 0 else { throw .unsupportedLacing }
                if track == opusTrack.map(UInt64.init) {
                    packets.append(Data(payload[(block.offset + 3)...]))
                }
            default:
                break
            }
        }
        finishEntry()
        guard opusTrack != nil else { throw .noOpusTrack }
        return WebMOpusTrack(channels: max(1, channels), preSkip: preSkip, packets: packets)
    }

    private struct Reader {
        let bytes: [UInt8]
        var offset = 0

        /// An element ID keeps its length marker bits.
        mutating func elementID() -> UInt32? {
            guard offset < bytes.count else { return nil }
            let first = bytes[offset]
            let length = first.leadingZeroBitCount + 1
            guard length <= 4, offset + length <= bytes.count else { return nil }
            var value: UInt32 = 0
            for byte in bytes[offset ..< offset + length] { value = value << 8 | UInt32(byte) }
            offset += length
            return value
        }

        /// A size: nil inside the optional means unknown (all value bits set).
        mutating func size() -> UInt64?? {
            guard offset < bytes.count else { return nil }
            let length = bytes[offset].leadingZeroBitCount + 1
            guard length <= 8, offset + length <= bytes.count else { return nil }
            let value = vint()!
            let unknown = value == (UInt64(1) << (7 * UInt64(length))) - 1
            return .some(unknown ? nil : value)
        }

        /// A variable-length integer with its length marker removed.
        mutating func vint() -> UInt64? {
            guard offset < bytes.count else { return nil }
            let first = bytes[offset]
            let length = first.leadingZeroBitCount + 1
            guard length <= 8, offset + length <= bytes.count else { return nil }
            var value = UInt64(first) & ((1 << (8 - UInt64(length))) - 1)
            for byte in bytes[(offset + 1) ..< (offset + length)] { value = value << 8 | UInt64(byte) }
            offset += length
            return value
        }

        static func unsigned(_ payload: [UInt8]) -> UInt64 {
            payload.prefix(8).reduce(0) { $0 << 8 | UInt64($1) }
        }
    }
}
