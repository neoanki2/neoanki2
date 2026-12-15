import Foundation

/// The sentence around a selection in a block, which lookups and Mine sentence use.
public struct ReadingContext: Codable, Equatable, Sendable {
    /// The sentence that contains the selection, trimmed; empty when the selection spans sentences.
    public var sentence: String
    /// How often the selection occurs as whole words earlier in its sentence.
    public var occurrence: Int
    /// Up to 32 UTF-16 units of the block before and after the selection, spaces collapsed, so a
    /// card's source finds the passage again.
    public var prefix: String
    public var suffix: String
    /// The selection starts its sentence, so a capitalized word there may be an ordinary
    /// lowercase word (He, Do, In).
    public var initial: Bool

    public init(sentence: String, occurrence: Int, prefix: String, suffix: String, initial: Bool) {
        self.sentence = sentence
        self.occurrence = occurrence
        self.prefix = prefix
        self.suffix = suffix
        self.initial = initial
    }
}

extension ReadingSegmenter {
    /// The context of `text[start..<end]` (UTF-16 offsets) in a block. `expression` is the selected
    /// text as the page reports it, trimmed. Its sentence is one of `miningSentences(text)`, the
    /// sentences a video transcript is cut into.
    public func context(in text: String, start: Int, end: Int, expression: String) -> ReadingContext {
        context(in: text, start: start, end: end, expression: expression, sentences: miningSentences(text))
    }

    /// The context in a block already cut into `sentences`. ReadingParityTests passes ICU's plain
    /// sentences, which the extension's former JavaScript used, to hold the rest to its goldens.
    func context(in text: String, start: Int, end: Int, expression: String, sentences: [ReadingSegment]) -> ReadingContext {
        let block = UTF16Text(text)
        let sentence = sentences.first { start >= $0.index && end <= $0.end }
        var occurrence = 0
        var initial = false
        var sentenceText = ""
        if let sentence {
            let segment = block.slice(sentence.index, sentence.end)
            sentenceText = Self.trim(segment)
            let before = segment.jsSlice(0, start - sentence.index)
            initial = ReadingRules.startsSentence(before)
            let locale = Locale(identifier: language)
            let prefix = before.lowercased(with: locale)
            let sought = expression.lowercased(with: locale)
            let starts = Set(words(prefix).map(\.index))
            let prefixLength = prefix.jsLength, soughtLength = sought.jsLength
            var match = sought.isEmpty ? nil : prefix.jsIndex(of: sought, from: 0)
            while let found = match {
                if starts.contains(found), found + soughtLength == prefixLength || starts.contains(found + soughtLength) { occurrence += 1 }
                match = prefix.jsIndex(of: sought, from: found + soughtLength)
            }
        }
        let prefix = Self.trimStart(Self.collapse(block.slice(0, start))).jsSlice(-32)
        let suffix = Self.trimEnd(Self.collapse(block.slice(end))).jsSlice(0, 32)
        return ReadingContext(sentence: sentenceText, occurrence: occurrence, prefix: prefix, suffix: suffix, initial: initial)
    }

    /// `value.replace(/\s+/g, ' ')`.
    static func collapse(_ value: String) -> String {
        var result = String.UnicodeScalarView()
        var inSpace = false
        for scalar in value.unicodeScalars {
            if ReadingText.isJavaScriptSpace(scalar) {
                if !inSpace { result.append(" ") }
                inSpace = true
            } else {
                result.append(scalar)
                inSpace = false
            }
        }
        return String(result)
    }

    static func trimStart(_ value: String) -> String {
        String(value.unicodeScalars.drop(while: ReadingText.isJavaScriptSpace))
    }

    static func trimEnd(_ value: String) -> String {
        var scalars = Array(value.unicodeScalars)
        while let last = scalars.last, ReadingText.isJavaScriptSpace(last) { scalars.removeLast() }
        return String(String.UnicodeScalarView(scalars))
    }

    /// `value.trim()`, with JavaScript's whitespace.
    public static func trim(_ value: String) -> String { trimEnd(trimStart(value)) }
}
