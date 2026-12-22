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

    // ICU can break after an exclamation inside quoted speech and before its attribution.
    private static let quotedSpeechWithAttribution = try! NSRegularExpression(
        pattern: #"(?:“[^“”\r\n]*[!?]”|"[^"\r\n]*[!?]")\h+(?:(?:I|he|she|they|we|you)\h+)?(?:added|answered|asked|cried|exclaimed|murmured|replied|said|shouted|whispered|yelled)\b"#
    )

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

    /// The sentences mining uses: the sentence around a lookup in its block (`context(in:)`, and
    /// so `minable`) and each sentence of a video transcript, so a transcript sentence sent back as
    /// a block is that same sentence. ICU's sentences with the language's standard break
    /// suppressions (`@ss=standard`: "Mr. Smith went home." is one sentence), and a sentence that
    /// ends in an English title or initialism (`ReadingRules.endsWithAbbreviation`: Dr., U.S.)
    /// joined to the next. Quoted questions and exclamations stay with their speech attribution.
    public func miningSentences(_ text: String) -> [ReadingSegment] {
        let units = Array(text.utf16)
        let suppressing = language + (language.contains("@") ? ";" : "@") + "ss=standard"
        let pieces = segments(units, type: Int32(NEOANKI_ICU_SENTENCES), locale: suppressing)
        guard ReadingText.primaryLanguage(language) == "en", pieces.count > 1 else { return pieces }
        let attributions = Self.quotedSpeechWithAttribution.matches(in: text, range: NSRange(0..<units.count))
        var attributionIndex = 0
        var result: [ReadingSegment] = []
        result.reserveCapacity(pieces.count)
        var open: Int?
        for (position, piece) in pieces.enumerated() {
            let start = open ?? piece.index
            var end = piece.end
            while end > piece.index, ReadingText.isJavaScriptSpace(unit: units[end - 1]) { end -= 1 }
            while attributionIndex < attributions.count, NSMaxRange(attributions[attributionIndex].range) <= piece.end {
                attributionIndex += 1
            }
            let splitsQuotedSpeech = attributionIndex < attributions.count
                && attributions[attributionIndex].range.location < piece.end
            if position + 1 < pieces.count, end > piece.index,
               splitsQuotedSpeech || ReadingRules.endsWithAbbreviation(
                   String(decoding: units[piece.index ..< end], as: UTF16.self), language: language) {
                open = start
                continue
            }
            result.append(ReadingSegment(index: start, length: piece.end - start, isWordLike: false))
            open = nil
        }
        return result
    }

    func words(units: [UInt16]) -> [ReadingSegment] { segments(units, type: Int32(NEOANKI_ICU_WORDS)) }

    /// The number of word-like segments: how many words a phrase has.
    public func wordCount(_ text: String) -> Int { wordLike(text).count }

    private func segments(_ units: [UInt16], type: Int32, locale: String? = nil) -> [ReadingSegment] {
        guard !units.isEmpty else { return [] }
        let locale = (locale ?? language).replacingOccurrences(of: "-", with: "_")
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
