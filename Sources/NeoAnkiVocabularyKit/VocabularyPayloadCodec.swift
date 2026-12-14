import Foundation
import zlib

// The entry payloads of pack format 2. docs/OFFLINE_VOCABULARY.md ("Format 2 entry payloads")
// specifies the bytes; keep the two in step.
//
// A payload is the entry's JSON, as the compiler encodes it, transcoded without loss into a tagged
// binary tree whose object keys and common strings refer to the pack's `strings` table and whose
// provenance objects refer to its `sources` table, then compressed with raw DEFLATE against the
// pack's preset dictionary. Reading rebuilds the JSON and decodes it as format 1 does, so fields a
// later version adds survive in the payload and are ignored by models that do not know them.
enum VocabularyPayloadCodec {
    // The limits of a pack's shared tables. The compiler stays within them and a reader rejects
    // more, so a crafted pack cannot make an opened pack hold more than about 8 MB of them.
    static let maximumDictionaryBytes = 32_768
    static let maximumStrings = 65_536
    static let maximumStringBytes = 96
    static let maximumSources = 4_096
    static let maximumSourceFieldsBytes = 2_048
    static let maximumSourceURLPrefixBytes = 1_024
    /// The JSON-escaped bytes of every string and source together, as a reader holds them.
    static let maximumTableBytes = 8_000_000
    static let maximumDepth = 64

    // Compile-time choices. They only affect size, never what a reader accepts.
    static let internedStringDocuments = 8
    static let sourceDocuments = 8

    /// The bytes a string takes as a quoted JSON string.
    static func quotedBytes(_ text: String) -> Int {
        var quoted: [UInt8] = []
        PayloadText.appendQuoted(Array(text.utf8), to: &quoted)
        return quoted.count
    }

    enum Tag {
        static let null: UInt8 = 0
        static let falseValue: UInt8 = 1
        static let trueValue: UInt8 = 2
        static let integer: UInt8 = 3
        static let number: UInt8 = 4
        static let string: UInt8 = 5
        static let stringReference: UInt8 = 6
        static let array: UInt8 = 7
        static let object: UInt8 = 8
        static let provenance: UInt8 = 9
    }

    static func invalid(_ reason: String) -> VocabularyPackError {
        .invalidPackage("Entry payload \(reason).")
    }
}

// MARK: - JSON tree (compile side)

/// A JSON value as the compiler's encoder wrote it. Numbers keep their text, so the rebuilt JSON
/// carries exactly the digits format 1 stored.
indirect enum PayloadJSON {
    case null
    case bool(Bool)
    case number(String)
    case string(String)
    case array([PayloadJSON])
    case object([(key: String, value: PayloadJSON)])

    static func parse(_ data: Data) throws -> PayloadJSON {
        var parser = Parser(bytes: [UInt8](data))
        parser.skipWhitespace()
        let value = try parser.value(depth: 0)
        parser.skipWhitespace()
        guard parser.index == parser.bytes.count else { throw VocabularyPayloadCodec.invalid("JSON has trailing bytes") }
        return value
    }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0

        mutating func skipWhitespace() {
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
        }

        mutating func value(depth: Int) throws -> PayloadJSON {
            guard depth < 512, index < bytes.count else { throw VocabularyPayloadCodec.invalid("JSON is malformed") }
            switch bytes[index] {
            case UInt8(ascii: "{"):
                index += 1
                var members: [(key: String, value: PayloadJSON)] = []
                skipWhitespace()
                if index < bytes.count, bytes[index] == UInt8(ascii: "}") { index += 1; return .object(members) }
                while true {
                    skipWhitespace()
                    let key = try string()
                    skipWhitespace()
                    try expect(UInt8(ascii: ":"))
                    skipWhitespace()
                    members.append((key, try value(depth: depth + 1)))
                    skipWhitespace()
                    if try separator(closing: UInt8(ascii: "}")) { return .object(members) }
                }
            case UInt8(ascii: "["):
                index += 1
                var elements: [PayloadJSON] = []
                skipWhitespace()
                if index < bytes.count, bytes[index] == UInt8(ascii: "]") { index += 1; return .array(elements) }
                while true {
                    skipWhitespace()
                    elements.append(try value(depth: depth + 1))
                    skipWhitespace()
                    if try separator(closing: UInt8(ascii: "]")) { return .array(elements) }
                }
            case UInt8(ascii: "\""):
                return .string(try string())
            case UInt8(ascii: "t"):
                try literal("true"); return .bool(true)
            case UInt8(ascii: "f"):
                try literal("false"); return .bool(false)
            case UInt8(ascii: "n"):
                try literal("null"); return .null
            default:
                let start = index
                while index < bytes.count, Self.isNumberByte(bytes[index]) { index += 1 }
                guard index > start else { throw VocabularyPayloadCodec.invalid("JSON is malformed") }
                return .number(String(decoding: bytes[start ..< index], as: UTF8.self))
            }
        }

        static func isNumberByte(_ byte: UInt8) -> Bool {
            (0x30 ... 0x39).contains(byte) || [UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "."),
                                                UInt8(ascii: "e"), UInt8(ascii: "E")].contains(byte)
        }

        mutating func separator(closing: UInt8) throws -> Bool {
            guard index < bytes.count else { throw VocabularyPayloadCodec.invalid("JSON is malformed") }
            let byte = bytes[index]
            index += 1
            if byte == closing { return true }
            guard byte == UInt8(ascii: ",") else { throw VocabularyPayloadCodec.invalid("JSON is malformed") }
            return false
        }

        mutating func expect(_ byte: UInt8) throws {
            guard index < bytes.count, bytes[index] == byte else { throw VocabularyPayloadCodec.invalid("JSON is malformed") }
            index += 1
        }

        mutating func literal(_ text: String) throws {
            for byte in text.utf8 { try expect(byte) }
        }

        mutating func string() throws -> String {
            try expect(UInt8(ascii: "\""))
            var result: [UInt8] = []
            while true {
                guard index < bytes.count else { throw VocabularyPayloadCodec.invalid("JSON is malformed") }
                let byte = bytes[index]
                index += 1
                switch byte {
                case UInt8(ascii: "\""):
                    return String(decoding: result, as: UTF8.self)
                case UInt8(ascii: "\\"):
                    guard index < bytes.count else { throw VocabularyPayloadCodec.invalid("JSON is malformed") }
                    let escape = bytes[index]
                    index += 1
                    switch escape {
                    case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): result.append(escape)
                    case UInt8(ascii: "b"): result.append(0x08)
                    case UInt8(ascii: "f"): result.append(0x0C)
                    case UInt8(ascii: "n"): result.append(0x0A)
                    case UInt8(ascii: "r"): result.append(0x0D)
                    case UInt8(ascii: "t"): result.append(0x09)
                    case UInt8(ascii: "u"):
                        var scalar = try hex4()
                        if (0xD800 ... 0xDBFF).contains(scalar) {
                            try literal("\\u")
                            let low = try hex4()
                            guard (0xDC00 ... 0xDFFF).contains(low) else { throw VocabularyPayloadCodec.invalid("JSON is malformed") }
                            scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                        }
                        guard let value = Unicode.Scalar(scalar) else { throw VocabularyPayloadCodec.invalid("JSON is malformed") }
                        result.append(contentsOf: Array(String(Character(value)).utf8))
                    default:
                        throw VocabularyPayloadCodec.invalid("JSON is malformed")
                    }
                default:
                    result.append(byte)
                }
            }
        }

        mutating func hex4() throws -> UInt32 {
            guard index + 4 <= bytes.count else { throw VocabularyPayloadCodec.invalid("JSON is malformed") }
            var value: UInt32 = 0
            for byte in bytes[index ..< index + 4] {
                let digit: UInt8
                switch byte {
                case 0x30 ... 0x39: digit = byte - 0x30
                case 0x41 ... 0x46: digit = byte - 0x41 + 10
                case 0x61 ... 0x66: digit = byte - 0x61 + 10
                default: throw VocabularyPayloadCodec.invalid("JSON is malformed")
                }
                value = value << 4 | UInt32(digit)
            }
            index += 4
            return value
        }
    }
}

// MARK: - Pack-wide tables (compile side)

/// A provenance object that refers to a `sources` row: every member is a string and one is
/// `sourceID`. The row holds the members other than `recordID` and `sourceURL`, and the URL
/// prefix all of its objects share; each payload keeps its `recordID` and the URL's remainder.
struct PayloadProvenance {
    let fields: String
    let hasURL: Bool
    let recordID: String?
    let sourceURL: String?

    var signature: String { fields + (hasURL ? "\u{0}u" : "\u{0}") }

    init?(_ value: PayloadJSON) {
        guard case let .object(members) = value, members.contains(where: { $0.key == "sourceID" }) else { return nil }
        var shared: [UInt8] = [UInt8(ascii: "{")]
        var recordID: String?
        var sourceURL: String?
        var keys = Set<String>()
        for member in members {
            guard case let .string(text) = member.value, keys.insert(member.key).inserted else { return nil }
            switch member.key {
            case "recordID": recordID = text
            case "sourceURL": sourceURL = text
            default:
                if shared.count > 1 { shared.append(UInt8(ascii: ",")) }
                PayloadText.appendQuoted(Array(member.key.utf8), to: &shared)
                shared.append(UInt8(ascii: ":"))
                PayloadText.appendQuoted(Array(text.utf8), to: &shared)
            }
        }
        shared.append(UInt8(ascii: "}"))
        fields = String(decoding: shared, as: UTF8.self)
        hasURL = sourceURL != nil
        self.recordID = recordID
        self.sourceURL = sourceURL
    }
}

/// Counts, over the whole pack, how many entries use each key, short string, and source.
struct PayloadStatistics {
    private struct Source { var documents: Int; var fields: String; var urlPrefix: [UInt8]? }
    private var keys: [String: Int] = [:]
    private var strings: [String: Int] = [:]
    private var sources: [String: Source] = [:]
    private var stringFloor = 0
    private var sourceFloor = 0

    mutating func add(_ value: PayloadJSON) {
        var entryStrings = Set<String>()
        var entryKeys = Set<String>()
        var entrySources = Set<String>()
        collect(value, strings: &entryStrings, keys: &entryKeys, sources: &entrySources)
        for key in entryKeys { keys[key, default: 0] += 1 }
        for string in entryStrings { strings[string, default: stringFloor] += 1 }
        for source in entrySources { sources[source]?.documents += 1 }
        // Bounded memory: forget rare candidates, as lossy counting does.
        if strings.count > 2_000_000 {
            stringFloor += 1
            strings = strings.filter { $0.value > stringFloor }
        }
        if sources.count > 200_000 {
            sourceFloor += 1
            sources = sources.filter { $0.value.documents > sourceFloor }
        }
    }

    private mutating func collect(
        _ value: PayloadJSON, strings: inout Set<String>, keys: inout Set<String>, sources: inout Set<String>
    ) {
        switch value {
        case let .string(text):
            if text.utf8.count <= VocabularyPayloadCodec.maximumStringBytes { strings.insert(text) }
        case let .array(elements):
            for element in elements { collect(element, strings: &strings, keys: &keys, sources: &sources) }
        case let .object(members):
            for member in members {
                keys.insert(member.key)
                if member.key == "provenance", let provenance = PayloadProvenance(member.value) {
                    let signature = provenance.signature
                    if sources.insert(signature).inserted, self.sources[signature] == nil {
                        self.sources[signature] = Source(documents: sourceFloor, fields: provenance.fields,
                                                         urlPrefix: provenance.sourceURL.map { Array($0.utf8) })
                    }
                    if let url = provenance.sourceURL, let prefix = self.sources[signature]?.urlPrefix {
                        self.sources[signature]?.urlPrefix = Self.commonPrefix(prefix, Array(url.utf8))
                    }
                }
                collect(member.value, strings: &strings, keys: &keys, sources: &sources)
            }
        default:
            break
        }
    }

    /// The longest common prefix that ends on a character boundary.
    private static func commonPrefix(_ first: [UInt8], _ second: [UInt8]) -> [UInt8] {
        var count = 0
        while count < first.count, count < second.count, first[count] == second[count] { count += 1 }
        while count < first.count, count > 0, first[count] & 0xC0 == 0x80 { count -= 1 }
        return Array(first[..<count])
    }

    func tables() -> PayloadTables {
        typealias Codec = VocabularyPayloadCodec
        // Keys first, then strings and sources that enough entries share, the most used first so
        // their references are the shortest varints, within the table limits a reader accepts.
        // Anything left out is written inline.
        func ranked(_ counts: [String: Int]) -> [(String, Int)] {
            counts.sorted { $0.value == $1.value ? Array($0.key.utf8).lexicographicallyPrecedes(Array($1.key.utf8)) : $0.value > $1.value }
                .map { ($0.key, $0.value) }
        }
        var budget = Codec.maximumTableBytes
        var interned: [(String, Int)] = []
        let candidates = ranked(keys.filter { $0.key.utf8.count <= Codec.maximumStringBytes })
            + ranked(strings.filter { $0.value >= Codec.internedStringDocuments && keys[$0.key] == nil })
        for (string, count) in candidates where string.utf8.count <= Codec.maximumStringBytes {
            guard interned.count < Codec.maximumStrings else { break }
            let cost = Codec.quotedBytes(string)
            guard cost <= budget else { continue }
            budget -= cost
            interned.append((string, count))
        }
        interned.sort { $0.1 == $1.1 ? Array($0.0.utf8).lexicographicallyPrecedes(Array($1.0.utf8)) : $0.1 > $1.1 }
        var shared: [(signature: String, fields: String, urlPrefix: String?)] = []
        let rankedSources = sources
            .filter { $0.value.documents >= Codec.sourceDocuments }
            .sorted { $0.value.documents == $1.value.documents
                ? Array($0.key.utf8).lexicographicallyPrecedes(Array($1.key.utf8)) : $0.value.documents > $1.value.documents }
        for (signature, source) in rankedSources {
            guard shared.count < Codec.maximumSources else { break }
            let prefix = source.urlPrefix.map { String(decoding: $0, as: UTF8.self) }
            let cost = source.fields.utf8.count + (prefix.map(Codec.quotedBytes) ?? 0)
            guard source.fields.utf8.count <= Codec.maximumSourceFieldsBytes,
                  prefix?.utf8.count ?? 0 <= Codec.maximumSourceURLPrefixBytes, cost <= budget else { continue }
            budget -= cost
            shared.append((signature, source.fields, prefix))
        }
        return PayloadTables(strings: interned.map(\.0), sources: shared)
    }
}

struct PayloadTables {
    let strings: [String]
    let sources: [(signature: String, fields: String, urlPrefix: String?)]
    let stringIndex: [String: Int]
    let sourceIndex: [String: Int]

    init(strings: [String], sources: [(signature: String, fields: String, urlPrefix: String?)]) {
        self.strings = strings
        self.sources = sources
        stringIndex = Dictionary(uniqueKeysWithValues: strings.enumerated().map { ($1, $0) })
        sourceIndex = Dictionary(uniqueKeysWithValues: sources.enumerated().map { ($1.signature, $0) })
    }
}

// MARK: - Binary encoding (compile side)

struct PayloadEncoder {
    let tables: PayloadTables

    func encode(_ value: PayloadJSON) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(1_024)
        write(value, to: &output)
        return output
    }

    private func write(_ value: PayloadJSON, to output: inout [UInt8]) {
        typealias Tag = VocabularyPayloadCodec.Tag
        switch value {
        case .null: output.append(Tag.null)
        case let .bool(flag): output.append(flag ? Tag.trueValue : Tag.falseValue)
        case let .number(text):
            if let integer = Self.integer(text) {
                output.append(Tag.integer)
                PayloadVarint.append(UInt64(bitPattern: (integer << 1) ^ (integer >> 63)), to: &output)
            } else {
                output.append(Tag.number)
                PayloadVarint.appendBytes(Array(text.utf8), to: &output)
            }
        case let .string(text): writeString(text, to: &output)
        case let .array(elements):
            output.append(Tag.array)
            PayloadVarint.append(UInt64(elements.count), to: &output)
            for element in elements { write(element, to: &output) }
        case let .object(members):
            output.append(Tag.object)
            PayloadVarint.append(UInt64(members.count), to: &output)
            for member in members {
                if let index = tables.stringIndex[member.key] {
                    PayloadVarint.append(UInt64(index) + 1, to: &output)
                } else {
                    output.append(0)
                    PayloadVarint.appendBytes(Array(member.key.utf8), to: &output)
                }
                if member.key == "provenance", writeProvenance(member.value, to: &output) { continue }
                write(member.value, to: &output)
            }
        }
    }

    private func writeString(_ text: String, to output: inout [UInt8]) {
        if let index = tables.stringIndex[text] {
            output.append(VocabularyPayloadCodec.Tag.stringReference)
            PayloadVarint.append(UInt64(index), to: &output)
        } else {
            output.append(VocabularyPayloadCodec.Tag.string)
            PayloadVarint.appendBytes(Array(text.utf8), to: &output)
        }
    }

    private func writeProvenance(_ value: PayloadJSON, to output: inout [UInt8]) -> Bool {
        guard let provenance = PayloadProvenance(value),
              let index = tables.sourceIndex[provenance.signature] else { return false }
        var suffix: [UInt8] = []
        if let url = provenance.sourceURL {
            let prefix = Array((tables.sources[index].urlPrefix ?? "").utf8)
            let bytes = Array(url.utf8)
            guard bytes.starts(with: prefix) else { return false }
            suffix = Array(bytes[prefix.count...])
        }
        output.append(VocabularyPayloadCodec.Tag.provenance)
        PayloadVarint.append(UInt64(index), to: &output)
        if let recordID = provenance.recordID { writeString(recordID, to: &output) } else { output.append(VocabularyPayloadCodec.Tag.null) }
        if provenance.hasURL { PayloadVarint.appendBytes(suffix, to: &output) }
        return true
    }

    /// A JSON integer that round-trips through Int64 as the same text.
    static func integer(_ text: String) -> Int64? {
        let bytes = Array(text.utf8)
        let digits = bytes.first == UInt8(ascii: "-") ? bytes.dropFirst() : bytes[...]
        guard !digits.isEmpty, digits.count <= 18, digits.allSatisfy({ (0x30 ... 0x39).contains($0) }),
              digits.first != 0x30 || digits.count == 1, text != "-0" else { return nil }
        return Int64(text)
    }
}

enum PayloadVarint {
    static func append(_ value: UInt64, to output: inout [UInt8]) {
        var value = value
        while value >= 0x80 {
            output.append(UInt8(truncatingIfNeeded: value) | 0x80)
            value >>= 7
        }
        output.append(UInt8(value))
    }

    static func appendBytes(_ bytes: [UInt8], to output: inout [UInt8]) {
        append(UInt64(bytes.count), to: &output)
        output.append(contentsOf: bytes)
    }
}

// MARK: - JSON text

enum PayloadText {
    /// Appends `bytes` (UTF-8) as a JSON string, escaping what JSON requires.
    static func appendQuoted(_ bytes: some Collection<UInt8>, to output: inout [UInt8]) {
        output.append(UInt8(ascii: "\""))
        appendEscaped(bytes, to: &output)
        output.append(UInt8(ascii: "\""))
    }

    static func appendEscaped(_ bytes: some Collection<UInt8>, to output: inout [UInt8]) {
        // Most text needs no escaping and is copied whole.
        if !bytes.contains(where: { $0 < 0x20 || $0 == UInt8(ascii: "\"") || $0 == UInt8(ascii: "\\") }) {
            output.append(contentsOf: bytes)
            return
        }
        let hex = Array("0123456789abcdef".utf8)
        for byte in bytes {
            switch byte {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"):
                output.append(UInt8(ascii: "\\"))
                output.append(byte)
            case 0x00 ..< 0x20:
                output.append(contentsOf: Array("\\u00".utf8))
                output.append(hex[Int(byte >> 4)])
                output.append(hex[Int(byte & 0x0F)])
            default:
                output.append(byte)
            }
        }
    }

    /// Whether `bytes` are well-formed UTF-8 without surrogates or overlong forms.
    static func isValidUTF8(_ bytes: UnsafeRawBufferPointer) -> Bool {
        var index = 0
        let count = bytes.count
        while index < count {
            let lead = bytes[index]
            if lead < 0x80 { index += 1; continue }
            let length: Int
            let minimum: UInt32
            var scalar: UInt32
            switch lead {
            case 0xC2 ... 0xDF: length = 2; minimum = 0x80; scalar = UInt32(lead & 0x1F)
            case 0xE0 ... 0xEF: length = 3; minimum = 0x800; scalar = UInt32(lead & 0x0F)
            case 0xF0 ... 0xF4: length = 4; minimum = 0x10000; scalar = UInt32(lead & 0x07)
            default: return false
            }
            guard index + length <= count else { return false }
            for offset in 1 ..< length {
                let byte = bytes[index + offset]
                guard byte & 0xC0 == 0x80 else { return false }
                scalar = scalar << 6 | UInt32(byte & 0x3F)
            }
            guard scalar >= minimum, scalar <= 0x10FFFF, !(0xD800 ... 0xDFFF).contains(scalar) else { return false }
            index += length
        }
        return true
    }
}

// MARK: - Reading

/// A pack's `strings`, `sources`, and preset dictionary, loaded once per opened database.
final class PayloadDecoder: @unchecked Sendable {
    /// Each interned string as a quoted JSON string.
    let strings: [[UInt8]]
    /// Each source's members as JSON object members without braces, and its escaped URL prefix.
    let sources: [(members: [UInt8], urlPrefix: [UInt8]?)]
    let dictionary: [UInt8]
    /// One inflater per pack, reset for each payload; the lock guards it.
    private let inflater: PayloadCompression.Inflater
    private let inflaterLock = NSLock()

    init(strings: [String], sources: [(fields: String, urlPrefix: String?)], dictionary: [UInt8]) throws {
        typealias Codec = VocabularyPayloadCodec
        guard dictionary.count <= Codec.maximumDictionaryBytes else {
            throw VocabularyPackError.invalidPackage("Payload dictionary is too large.")
        }
        guard strings.count <= Codec.maximumStrings, sources.count <= Codec.maximumSources,
              strings.allSatisfy({ $0.utf8.count <= Codec.maximumStringBytes }),
              sources.allSatisfy({ $0.fields.utf8.count <= Codec.maximumSourceFieldsBytes
                  && $0.urlPrefix?.utf8.count ?? 0 <= Codec.maximumSourceURLPrefixBytes }) else {
            throw VocabularyPackError.invalidPackage("Payload tables exceed the pack format's limits.")
        }
        // Escaping can grow text sixfold; the budget bounds what the tables hold once escaped.
        var budget = Codec.maximumTableBytes
        func spend(_ bytes: Int) throws {
            budget -= bytes
            guard budget >= 0 else { throw VocabularyPackError.invalidPackage("Payload tables exceed the pack format's limits.") }
        }
        self.strings = try strings.map { string in
            var quoted: [UInt8] = []
            PayloadText.appendQuoted(Array(string.utf8), to: &quoted)
            try spend(quoted.count)
            return quoted
        }
        self.sources = try sources.map { source in
            // Rendered here rather than copied, so a crafted row cannot inject JSON.
            guard let fields = try? JSONSerialization.jsonObject(with: Data(source.fields.utf8)) as? [String: String],
                  fields["sourceID"] != nil, fields["recordID"] == nil, fields["sourceURL"] == nil else {
                throw VocabularyPackError.invalidPackage("A payload source is malformed.")
            }
            var members: [UInt8] = []
            for key in fields.keys.sorted() {
                if !members.isEmpty { members.append(UInt8(ascii: ",")) }
                PayloadText.appendQuoted(Array(key.utf8), to: &members)
                members.append(UInt8(ascii: ":"))
                PayloadText.appendQuoted(Array(fields[key]!.utf8), to: &members)
            }
            let prefix = source.urlPrefix.map { prefix in
                var escaped: [UInt8] = []
                PayloadText.appendEscaped(Array(prefix.utf8), to: &escaped)
                return escaped
            }
            try spend(members.count + (prefix?.count ?? 0) + 2)
            return (members, prefix)
        }
        self.dictionary = dictionary
        inflater = try PayloadCompression.Inflater()
    }

    /// The entry JSON of a stored payload. Inflation never exceeds the payload's recorded size,
    /// which must be within `maximumBytes`, and neither may the rebuilt JSON.
    func json(fromPayload payload: UnsafeRawBufferPointer, maximumBytes: Int) throws -> Data {
        let binary = try inflaterLock.withLock {
            try inflater.inflate(payload, dictionary: dictionary, maximumBytes: maximumBytes)
        }
        return try binary.withUnsafeBytes { bytes in
            var reader = PayloadReader(bytes: bytes, decoder: self, maximumBytes: maximumBytes)
            try reader.value(depth: 0)
            guard reader.index == bytes.count else { throw VocabularyPayloadCodec.invalid("has trailing bytes") }
            return Data(reader.output)
        }
    }
}

private struct PayloadReader {
    let bytes: UnsafeRawBufferPointer
    let decoder: PayloadDecoder
    let maximumBytes: Int
    var index = 0
    var output: [UInt8] = []

    init(bytes: UnsafeRawBufferPointer, decoder: PayloadDecoder, maximumBytes: Int) {
        self.bytes = bytes
        self.decoder = decoder
        self.maximumBytes = maximumBytes
        output.reserveCapacity(bytes.count * 4)
    }

    mutating func byte() throws -> UInt8 {
        guard index < bytes.count else { throw VocabularyPayloadCodec.invalid("is truncated") }
        defer { index += 1 }
        return bytes[index]
    }

    mutating func varint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            let next = try byte()
            guard shift < 64, shift < 63 || next <= 1 else { throw VocabularyPayloadCodec.invalid("has an invalid length") }
            result |= UInt64(next & 0x7F) << shift
            if next & 0x80 == 0 { return result }
            shift += 7
        }
    }

    /// A count or length that cannot exceed the bytes left, one per element at least.
    mutating func count() throws -> Int {
        let value = try varint()
        guard value <= UInt64(bytes.count - index) else { throw VocabularyPayloadCodec.invalid("has an invalid length") }
        return Int(value)
    }

    mutating func rawText() throws -> UnsafeRawBufferPointer {
        let length = try count()
        let text = UnsafeRawBufferPointer(rebasing: bytes[index ..< index + length])
        guard PayloadText.isValidUTF8(text) else { throw VocabularyPayloadCodec.invalid("has invalid UTF-8") }
        index += length
        return text
    }

    mutating func append(_ data: some Collection<UInt8>) throws {
        output.append(contentsOf: data)
        guard output.count <= maximumBytes else { throw VocabularyPackError.limitExceeded("entry payload is too large") }
    }

    mutating func append(_ byte: UInt8) throws {
        output.append(byte)
        guard output.count <= maximumBytes else { throw VocabularyPackError.limitExceeded("entry payload is too large") }
    }

    /// Appends an inline string's text, escaped, optionally in quotes.
    mutating func appendText(quoted: Bool) throws {
        let text = try rawText()
        if quoted { output.append(UInt8(ascii: "\"")) }
        PayloadText.appendEscaped(text, to: &output)
        if quoted { output.append(UInt8(ascii: "\"")) }
        guard output.count <= maximumBytes else { throw VocabularyPackError.limitExceeded("entry payload is too large") }
    }

    mutating func interned() throws -> [UInt8] {
        let reference = try varint()
        guard reference < UInt64(decoder.strings.count) else { throw VocabularyPayloadCodec.invalid("refers to a missing string") }
        return decoder.strings[Int(reference)]
    }

    mutating func string(tag: UInt8) throws {
        typealias Tag = VocabularyPayloadCodec.Tag
        switch tag {
        case Tag.string:
            try appendText(quoted: true)
        case Tag.stringReference:
            try append(try interned())
        default:
            throw VocabularyPayloadCodec.invalid("has an unknown tag")
        }
    }

    mutating func value(depth: Int) throws {
        typealias Tag = VocabularyPayloadCodec.Tag
        guard depth < VocabularyPayloadCodec.maximumDepth else { throw VocabularyPayloadCodec.invalid("is nested too deeply") }
        let tag = try byte()
        switch tag {
        case Tag.null: try append("null".utf8)
        case Tag.falseValue: try append("false".utf8)
        case Tag.trueValue: try append("true".utf8)
        case Tag.integer:
            let zigzag = try varint()
            let value = Int64(bitPattern: zigzag >> 1) ^ -Int64(bitPattern: zigzag & 1)
            try append(String(value).utf8)
        case Tag.number:
            let text = try rawText()
            guard !text.isEmpty, text.allSatisfy({ (0x30 ... 0x39).contains($0) || [0x2B, 0x2D, 0x2E, 0x45, 0x65].contains($0) }) else {
                throw VocabularyPayloadCodec.invalid("has an invalid number")
            }
            try append(text)
        case Tag.string, Tag.stringReference:
            try string(tag: tag)
        case Tag.array:
            let elements = try count()
            try append(UInt8(ascii: "["))
            for element in 0 ..< elements {
                if element > 0 { try append(UInt8(ascii: ",")) }
                try value(depth: depth + 1)
            }
            try append(UInt8(ascii: "]"))
        case Tag.object:
            let members = try count()
            try append(UInt8(ascii: "{"))
            for member in 0 ..< members {
                if member > 0 { try append(UInt8(ascii: ",")) }
                let key = try varint()
                if key == 0 {
                    try appendText(quoted: true)
                } else {
                    guard key <= UInt64(decoder.strings.count) else { throw VocabularyPayloadCodec.invalid("refers to a missing string") }
                    try append(decoder.strings[Int(key - 1)])
                }
                try append(UInt8(ascii: ":"))
                try value(depth: depth + 1)
            }
            try append(UInt8(ascii: "}"))
        case Tag.provenance:
            let reference = try varint()
            guard reference < UInt64(decoder.sources.count) else { throw VocabularyPayloadCodec.invalid("refers to a missing source") }
            let source = decoder.sources[Int(reference)]
            try append(UInt8(ascii: "{"))
            try append(source.members)
            let recordTag = try byte()
            if recordTag != Tag.null {
                try append(",\"recordID\":".utf8)
                try string(tag: recordTag)
            }
            if let prefix = source.urlPrefix {
                try append(",\"sourceURL\":\"".utf8)
                try append(prefix)
                try appendText(quoted: false)
                try append(UInt8(ascii: "\""))
            }
            try append(UInt8(ascii: "}"))
        default:
            throw VocabularyPayloadCodec.invalid("has an unknown tag")
        }
    }
}

// MARK: - Compression

/// Raw DEFLATE (RFC 1951) against a pack's preset dictionary. A stored payload is the varint byte
/// count of the binary tree followed by its DEFLATE stream.
enum PayloadCompression {
    final class Deflater {
        private let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
        private let dictionary: [UInt8]

        init(dictionary: [UInt8]) throws {
            self.dictionary = dictionary
            stream.initialize(to: z_stream())
            guard deflateInit2_(stream, 9, Z_DEFLATED, -15, 9, Z_DEFAULT_STRATEGY,
                                zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                stream.deallocate()
                throw VocabularyPackError.databaseFailure("Payload compression is unavailable.")
            }
        }

        deinit {
            deflateEnd(stream)
            stream.deallocate()
        }

        func deflate(_ binary: [UInt8]) throws -> [UInt8] {
            guard deflateReset(stream) == Z_OK else { throw VocabularyPackError.databaseFailure("Payload compression failed.") }
            if !dictionary.isEmpty {
                let status = dictionary.withUnsafeBufferPointer {
                    deflateSetDictionary(stream, $0.baseAddress, UInt32($0.count))
                }
                guard status == Z_OK else { throw VocabularyPackError.databaseFailure("Payload compression failed.") }
            }
            var output: [UInt8] = []
            PayloadVarint.append(UInt64(binary.count), to: &output)
            let header = output.count
            let bound = Int(deflateBound(stream, UInt(binary.count)))
            output += [UInt8](repeating: 0, count: bound)
            var input = binary
            let status = input.withUnsafeMutableBufferPointer { source in
                output.withUnsafeMutableBufferPointer { destination in
                    stream.pointee.next_in = source.baseAddress
                    stream.pointee.avail_in = UInt32(source.count)
                    stream.pointee.next_out = destination.baseAddress! + header
                    stream.pointee.avail_out = UInt32(bound)
                    return zlib.deflate(stream, Z_FINISH)
                }
            }
            guard status == Z_STREAM_END else { throw VocabularyPackError.databaseFailure("Payload compression failed.") }
            output.removeLast(Int(stream.pointee.avail_out))
            return output
        }
    }

    final class Inflater {
        private let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)

        init() throws {
            stream.initialize(to: z_stream())
            guard inflateInit2_(stream, -15, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                stream.deallocate()
                throw VocabularyPackError.databaseFailure("Payload decompression is unavailable.")
            }
        }

        deinit {
            inflateEnd(stream)
            stream.deallocate()
        }

        func inflate(_ payload: UnsafeRawBufferPointer, dictionary: [UInt8], maximumBytes: Int) throws -> [UInt8] {
            guard inflateReset(stream) == Z_OK else { throw VocabularyPayloadCodec.invalid("cannot be decompressed") }
            return try PayloadCompression.inflate(payload, stream: stream, dictionary: dictionary, maximumBytes: maximumBytes)
        }
    }

    private static func inflate(
        _ payload: UnsafeRawBufferPointer, stream: UnsafeMutablePointer<z_stream>, dictionary: [UInt8], maximumBytes: Int
    ) throws -> [UInt8] {
        var index = 0
        var size: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard index < payload.count, shift < 35 else { throw VocabularyPayloadCodec.invalid("has an invalid size") }
            let byte = payload[index]
            index += 1
            size |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
        }
        guard size > 0 else { throw VocabularyPayloadCodec.invalid("has an invalid size") }
        guard size <= UInt64(maximumBytes) else { throw VocabularyPackError.limitExceeded("entry payload is too large") }
        if !dictionary.isEmpty {
            let status = dictionary.withUnsafeBufferPointer { inflateSetDictionary(stream, $0.baseAddress, UInt32($0.count)) }
            guard status == Z_OK else { throw VocabularyPayloadCodec.invalid("cannot use the pack dictionary") }
        }
        // One spare byte tells a stream that inflates past its recorded size from one that fits.
        let capacity = Int(size) + 1
        var output = [UInt8](repeating: 0, count: capacity)
        let status = output.withUnsafeMutableBufferPointer { destination in
            stream.pointee.next_in = UnsafeMutablePointer(mutating: payload.baseAddress!.assumingMemoryBound(to: UInt8.self) + index)
            stream.pointee.avail_in = UInt32(payload.count - index)
            stream.pointee.next_out = destination.baseAddress
            stream.pointee.avail_out = UInt32(capacity)
            return zlib.inflate(stream, Z_FINISH)
        }
        guard status == Z_STREAM_END, stream.pointee.total_out == UInt(size), stream.pointee.avail_in == 0 else {
            throw VocabularyPayloadCodec.invalid("does not decompress to its recorded size")
        }
        output.removeLast()
        return output
    }

    /// A preset dictionary from sample payloads: their most repeated 16-byte runs, the most
    /// repeated last, where DEFLATE reaches them with the shortest distances.
    static func trainDictionary(samples: [[UInt8]]) -> [UInt8] {
        struct Run: Hashable { let first: UInt64; let second: UInt64 }
        var counts: [Run: Int] = [:]
        for sample in samples where sample.count >= 16 {
            sample.withUnsafeBytes { bytes in
                var offset = 0
                while offset + 16 <= bytes.count {
                    let run = Run(first: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self),
                                  second: bytes.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self))
                    counts[run, default: 0] += 1
                    offset += 8
                }
            }
        }
        let chosen = counts.filter { $0.value > 1 }
            .sorted { $0.value == $1.value ? ($0.key.first, $0.key.second) < ($1.key.first, $1.key.second) : $0.value > $1.value }
            .prefix(VocabularyPayloadCodec.maximumDictionaryBytes / 16)
        var dictionary: [UInt8] = []
        for run in chosen.reversed() {
            withUnsafeBytes(of: run.key.first) { dictionary += $0 }
            withUnsafeBytes(of: run.key.second) { dictionary += $0 }
        }
        return dictionary
    }
}
