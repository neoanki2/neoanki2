import Foundation
import NeoAnkiCore

/// Blank authoring shared by the Mac cloze editor and the iOS cloze selection
/// editor. Offsets count grapheme clusters, as stored in `ClozeSpan`.
public enum ClozeBlankBuilder {
    public static func canMarkBlank(in text: String) -> Bool { !text.isEmpty }

    /// Mark Blank: the selection becomes a blank in `group`, or in a new group
    /// when none is chosen. With nothing selected it blanks the last word.
    /// Returns nil when there is nothing to mark; throws when the new blank
    /// would make the cloze invalid.
    public static func markingSelection(
        in text: String,
        selectionStart: Int?,
        selectionLength: Int,
        group: Int?,
        blanks: [ClozeSpan]
    ) throws -> [ClozeSpan]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let start: Int
        let length: Int
        if let selectionStart, selectionLength > 0 {
            start = selectionStart
            length = selectionLength
        } else {
            let words = trimmed.split(separator: " ", omittingEmptySubsequences: true)
            guard let lastWord = words.last else { return nil }
            let word = String(lastWord)
            guard let range = text.range(of: word, options: .backwards) else { return nil }
            start = text.distance(from: text.startIndex, to: range.lowerBound)
            length = word.count
        }
        guard let blank = blank(
            text: text,
            selectionStart: start,
            selectionLength: length,
            group: group ?? nextGroup(after: blanks)
        ) else {
            return nil
        }
        let candidate = blanks + [blank]
        try ClozeValidation.validate(text: text, blanks: candidate)
        return candidate
    }

    /// One more than the highest group in use; wraps to 1 instead of
    /// overflowing.
    public static func nextGroup(after blanks: [ClozeSpan]) -> Int {
        let maximum = blanks.map(\.group).max() ?? 0
        let (next, overflowed) = maximum.addingReportingOverflow(1)
        return overflowed ? 1 : max(1, next)
    }

    public static func blank(
        text: String,
        selectionStart: Int,
        selectionLength: Int,
        group: Int
    ) -> ClozeSpan? {
        guard selectionStart >= 0, selectionLength > 0 else { return nil }
        guard let start = text.index(
            text.startIndex,
            offsetBy: selectionStart,
            limitedBy: text.endIndex
        ), let end = text.index(
            start,
            offsetBy: selectionLength,
            limitedBy: text.endIndex
        ), start < end else {
            return nil
        }
        return ClozeSpan(
            group: group,
            start: text.distance(from: text.startIndex, to: start),
            length: text.distance(from: start, to: end)
        )
    }

    /// Converts a UTF-16 selection (as UIKit and AppKit report it) to the
    /// grapheme-cluster offsets blanks store. Nil when the range is empty,
    /// out of bounds, or splits a character such as an emoji or a combining
    /// sequence.
    public static func characterSelection(
        in text: String,
        utf16Location: Int,
        utf16Length: Int
    ) -> (start: Int, length: Int)? {
        guard utf16Location >= 0, utf16Length > 0,
              let utf16Start = text.utf16.index(text.utf16.startIndex, offsetBy: utf16Location, limitedBy: text.utf16.endIndex),
              let utf16End = text.utf16.index(utf16Start, offsetBy: utf16Length, limitedBy: text.utf16.endIndex),
              let start = String.Index(utf16Start, within: text),
              let end = String.Index(utf16End, within: text)
        else { return nil }
        let length = text.distance(from: start, to: end)
        guard length > 0 else { return nil }
        return (text.distance(from: text.startIndex, to: start), length)
    }

    /// Explains blanks an edit dropped because it crossed their boundaries;
    /// nil when none were dropped.
    public static func removedBlanksMessage(count: Int) -> String? {
        switch count {
        case ...0: nil
        case 1: "One blank was removed because the edit crossed its boundary. Mark it again if needed."
        default: "\(count) blanks were removed because the edit crossed their boundaries. Mark them again if needed."
        }
    }
}
