import CNeoAnkiICU
import Foundation

/// One segment of text, as `Intl.Segmenter` yields it: UTF-16 offsets into the segmented text.
public struct ReadingSegment: Equatable, Hashable, Sendable {
    public var index: Int
    public var length: Int
    /// A word-like segment (letters, numbers, kana, ideographs), not spaces or punctuation.
    public var isWordLike: Bool

    public init(index: Int, length: Int, isWordLike: Bool) {
        self.index = index
        self.length = length
        self.isWordLike = isWordLike
    }

    public var end: Int { index + length }
}

/// Word and sentence boundaries from ICU 78.3 built into the app (CNeoAnkiICU), the library
/// Chrome's `Intl.Segmenter` uses. Its dictionary-based Japanese segmentation matches Chrome's
/// piece for piece over the reading corpus; `CFStringTokenizer` and `NLTokenizer` cut Japanese
/// differently (docs/testing/reading-parity.md).
public struct ReadingSegmenter: Sendable {
    public let language: String

    /// The version of the ICU that segments text, such as "78.3".
    public static var icuVersion: String {
        var version = [UInt8](repeating: 0, count: 4)
        neoanki_icu_version(&version)
        return "\(version[0]).\(version[1])"
    }

    public init(language: String) {
        self.language = language
    }

    /// `Intl.Segmenter(language, { granularity: 'word' })`.
    public func words(_ text: String) -> [ReadingSegment] {
        segments(Array(text.utf16), type: Int32(NEOANKI_ICU_WORDS))
    }

    /// The word-like segments only.
    public func wordLike(_ text: String) -> [ReadingSegment] {
        words(text).filter(\.isWordLike)
    }

    /// `Intl.Segmenter(language, { granularity: 'sentence' })`.
    public func sentences(_ text: String) -> [ReadingSegment] {
        segments(Array(text.utf16), type: Int32(NEOANKI_ICU_SENTENCES))
    }

    func words(units: [UInt16]) -> [ReadingSegment] { segments(units, type: Int32(NEOANKI_ICU_WORDS)) }

    /// The number of word-like segments, as reading-page.js `wordCount` counts a phrase's words.
    public func wordCount(_ text: String) -> Int { wordLike(text).count }

    private func segments(_ units: [UInt16], type: Int32) -> [ReadingSegment] {
        guard !units.isEmpty else { return [] }
        let locale = language.replacingOccurrences(of: "-", with: "_")
        var boundaries = [Int32](repeating: 0, count: units.count + 1)
        var statuses = [Int32](repeating: 0, count: units.count + 1)
        var error: Int32 = 0
        let count = units.withUnsafeBufferPointer { text in
            neoanki_icu_breaks(type, locale, text.baseAddress, Int32(text.count), &boundaries, &statuses, Int32(boundaries.count), &error)
        }
        guard count > 1 else { return [ReadingSegment(index: 0, length: units.count, isWordLike: false)] }
        var result: [ReadingSegment] = []
        result.reserveCapacity(Int(count) - 1)
        for index in 0 ..< Int(count) - 1 {
            let start = Int(boundaries[index]), end = Int(boundaries[index + 1])
            let wordLike = type == Int32(NEOANKI_ICU_WORDS) && statuses[index] >= Int32(NEOANKI_ICU_WORD_NONE_LIMIT)
            result.append(ReadingSegment(index: start, length: end - start, isWordLike: wordLike))
        }
        return result
    }
}
