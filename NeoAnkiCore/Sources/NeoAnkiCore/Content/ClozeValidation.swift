import Foundation

public enum ClozeValidationError: Error, Sendable, Equatable, LocalizedError {
    case emptyText
    case noBlanks
    case blankOutOfBounds
    case overlappingBlanks
    case emptyBlank

    public var errorDescription: String? {
        switch self {
        case .emptyText:
            return "Cloze text is required."
        case .noBlanks:
            return "Mark at least one blank in the cloze field."
        case .blankOutOfBounds:
            return "A cloze blank extends beyond the text."
        case .overlappingBlanks:
            return "Cloze blanks cannot overlap."
        case .emptyBlank:
            return "Each cloze blank must contain at least one character."
        }
    }
}

public enum ClozeValidation {
    public struct DisplayRun: Equatable, Sendable {
        public let text: String
        public let isBlank: Bool
    }

    public static func isCue(_ text: String?) -> Bool {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !text.allSatisfy { $0 == "." || $0 == "…" || $0 == "[" || $0 == "]" || $0.isWhitespace }
    }

    public static func hasUncuedBlanks(text: String, blanks: [ClozeSpan]) -> Bool {
        guard blanks.contains(where: { !isCue($0.hint) }) else { return false }
        // Earlier correction cards display the marked original in brackets, then
        // store the answer as a single blank on its own final line.
        guard blanks.count == 1, let blank = blanks.first, blank.start > 0, blank.length > 0,
              let separator = text.index(text.startIndex, offsetBy: blank.start - 1, limitedBy: text.endIndex),
              separator < text.endIndex, text[separator].isNewline,
              text.distance(from: text.index(after: separator), to: text.endIndex) == blank.length,
              let opening = text[..<separator].firstIndex(of: "["),
              let closing = text[opening..<separator].firstIndex(of: "]") else { return true }
        let original = String(text[text.index(after: opening)..<closing])
        return original.contains("[") || !isCue(original)
    }

    /// Validate newly authored values separately from decoding and synchronization.
    /// Earlier cards may keep their original, unchanged prompts.
    static func firstUncuedField(
        in fields: [FieldValue],
        preserving previous: [FieldValue] = [],
        vocabularyClozeFieldID: UUID? = nil
    ) -> UUID? {
        for field in fields {
            let old = previous.first { $0.fieldID == field.fieldID }?.value
            guard field.value != old else { continue }
            switch field.value {
            case let .cloze(text, blanks):
                if field.fieldID != vocabularyClozeFieldID, hasUncuedBlanks(text: text, blanks: blanks) {
                    return field.fieldID
                }
            case let .studyExercise(exercise):
                if exercise.hasUncuedTargets { return field.fieldID }
            case let .rows(rows):
                let oldRows: [ItemListRow]
                if case let .rows(values)? = old { oldRows = values } else { oldRows = [] }
                for row in rows {
                    let oldValues = oldRows.first { $0.id == row.id }?.values ?? []
                    if let id = firstUncuedField(
                        in: row.values, preserving: oldValues, vocabularyClozeFieldID: vocabularyClozeFieldID
                    ) { return id }
                }
            default:
                break
            }
        }
        return nil
    }

    public static func validate(text: String, blanks: [ClozeSpan]) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ClozeValidationError.emptyText
        }
        guard !blanks.isEmpty else {
            throw ClozeValidationError.noBlanks
        }

        let count = text.count
        var ranges: [Range<Int>] = []

        for blank in blanks {
            guard blank.length >= 1 else {
                throw ClozeValidationError.emptyBlank
            }
            let start = blank.start
            let (end, overflowed) = start.addingReportingOverflow(blank.length)
            guard start >= 0, !overflowed, end <= count else {
                throw ClozeValidationError.blankOutOfBounds
            }

            let range = start ..< end
            for existing in ranges where existing.overlaps(range) {
                throw ClozeValidationError.overlappingBlanks
            }
            ranges.append(range)
        }
    }

    /// Drops malformed spans so values from damaged or older persistence can
    /// still be displayed without allowing invalid offsets into String.
    public static func sanitize(text: String, blanks: [ClozeSpan]) -> [ClozeSpan] {
        let count = text.count
        var accepted: [ClozeSpan] = []
        var ranges: [Range<Int>] = []

        for blank in blanks.sorted(by: spanOrder) {
            let (end, overflowed) = blank.start.addingReportingOverflow(blank.length)
            guard blank.start >= 0, blank.length > 0, !overflowed, end <= count else {
                continue
            }

            let range = blank.start ..< end
            guard !ranges.contains(where: { $0.overlaps(range) }) else {
                continue
            }
            accepted.append(blank)
            ranges.append(range)
        }

        return accepted
    }

    public static func displayText(
        from text: String,
        blanks: [ClozeSpan],
        revealed: Bool,
        group: Int? = nil
    ) -> String {
        displayRuns(from: text, blanks: blanks, revealed: revealed, group: group).map(\.text).joined()
    }

    /// Marks only generated replacements so clients can style them without
    /// treating literal square brackets in the sentence as blanks.
    public static func displayRuns(
        from text: String,
        blanks: [ClozeSpan],
        revealed: Bool,
        group: Int? = nil
    ) -> [DisplayRun] {
        guard !text.isEmpty else { return [] }
        guard !revealed else { return [DisplayRun(text: text, isBlank: false)] }
        let hiddenBlanks = group.map { selectedGroup in
            blanks.filter { $0.group == selectedGroup }
        } ?? blanks
        var result: [DisplayRun] = []
        var cursor = text.startIndex
        var offset = 0
        for blank in sanitize(text: text, blanks: hiddenBlanks) {
            let start = text.index(cursor, offsetBy: blank.start - offset)
            if cursor < start {
                result.append(DisplayRun(text: String(text[cursor..<start]), isBlank: false))
            }
            result.append(DisplayRun(text: blank.hint.map { "[\($0)]" } ?? "[…]", isBlank: true))
            cursor = text.index(start, offsetBy: blank.length)
            offset = blank.start + blank.length
        }
        if cursor < text.endIndex {
            result.append(DisplayRun(text: String(text[cursor...]), isBlank: false))
        }
        return result
    }

    private static func spanOrder(_ lhs: ClozeSpan, _ rhs: ClozeSpan) -> Bool {
        if lhs.start != rhs.start {
            return lhs.start < rhs.start
        }
        return lhs.length < rhs.length
    }
}
