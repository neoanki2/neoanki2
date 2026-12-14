import Foundation
import NeoAnkiCore
import NeoAnkiPlatformViews

/// Pure layout decisions for `RichDocumentView`: list markers, table grid
/// placement, callout styling, and inline segmentation. Views only map these
/// values to SwiftUI, so both platforms number, merge, and label identically.
public enum RichDocumentLayout {
    // MARK: Lists

    /// The marker shown before item `index` (0-based) of a list.
    /// Ordered styles count from `start`; bullets vary with nesting depth.
    public static func listMarker(style: DocumentListStyle, start: Int, index: Int, depth: Int = 0) -> String {
        let ordinal = max(1, start) + max(0, index)
        switch style {
        case .bullet: return bulletSymbols[max(0, depth) % bulletSymbols.count]
        case .decimal: return "\(ordinal)."
        case .lowerAlpha: return "\(alphabetic(ordinal))."
        case .upperAlpha: return "\(alphabetic(ordinal).uppercased())."
        }
    }

    static let bulletSymbols = ["•", "◦", "▪"]

    /// Bijective base-26 letters, as in CSS `lower-alpha`: 1 → a, 26 → z,
    /// 27 → aa, 702 → zz, 703 → aaa.
    public static func alphabetic(_ ordinal: Int) -> String {
        var value = max(1, ordinal)
        var letters: [Character] = []
        while value > 0 {
            value -= 1
            letters.append(Character(UnicodeScalar(UInt8(97 + value % 26))))
            value /= 26
        }
        return String(letters.reversed())
    }

    // MARK: Headings

    /// The semantic text style for a heading level. Levels outside 1–3 clamp.
    public static func headingStyle(level: Int) -> ContentTextStyle {
        switch min(3, max(1, level)) {
        case 1: .title1
        case 2: .title2
        default: .body
        }
    }

    /// Text placed before a numbered heading's title.
    public static func headingPrefix(number: Int?) -> String? {
        number.map { "\($0). " }
    }

    // MARK: Callouts

    public enum CalloutTint: Equatable, Sendable {
        case blue, teal, orange, green, red
    }

    public struct CalloutStyle: Equatable, Sendable {
        public let systemImage: String
        public let tint: CalloutTint
        /// Spoken before the callout's content, so meaning never relies on color.
        public let accessibilityLabel: String
    }

    public static func calloutStyle(_ kind: DocumentCalloutKind) -> CalloutStyle {
        switch kind {
        case .note: CalloutStyle(systemImage: "info.circle.fill", tint: .blue, accessibilityLabel: "Note")
        case .tip: CalloutStyle(systemImage: "lightbulb.fill", tint: .teal, accessibilityLabel: "Tip")
        case .warning:
            CalloutStyle(systemImage: "exclamationmark.triangle.fill", tint: .orange, accessibilityLabel: "Warning")
        case .correct:
            CalloutStyle(systemImage: "checkmark.circle.fill", tint: .green, accessibilityLabel: "Correct example")
        case .incorrect:
            CalloutStyle(systemImage: "xmark.circle.fill", tint: .red, accessibilityLabel: "Incorrect example")
        }
    }

    // MARK: Inline content

    public enum InlineSegment: Equatable, Sendable {
        case text([Span])
        case audio(MediaRef)
    }

    /// Groups consecutive spans into one text run, so wrapping, ruby, and
    /// links lay out together; audio becomes its own segment.
    public static func inlineSegments(_ inlines: [DocumentInline]) -> [InlineSegment] {
        var segments: [InlineSegment] = []
        for inline in inlines {
            switch inline {
            case let .span(span):
                if case let .text(spans)? = segments.last {
                    segments[segments.count - 1] = .text(spans + [span])
                } else {
                    segments.append(.text([span]))
                }
            case let .audio(reference):
                segments.append(.audio(reference))
            }
        }
        return segments
    }

    /// Spans for secondary text such as translations and captions. Explicit
    /// colors stay; uncolored text uses the contrast-safe semantic gray.
    public static func secondary(_ spans: [Span]) -> [Span] {
        spans.map { span in
            var copy = span
            if copy.textColor == nil, copy.link == nil { copy.textColor = .gray }
            return copy
        }
    }

    /// Bold spans for headings, keeping every other format.
    public static func emphasized(_ spans: [Span]) -> [Span] {
        spans.map { span in
            var copy = span
            copy.styles.insert(.bold)
            return copy
        }
    }

    // MARK: Long documents

    /// Documents with more top-level blocks than this render in a lazy stack,
    /// so a long lesson lays out progressively as it scrolls.
    public static let lazyBlockThreshold = 24

    public static func rendersLazily(blockCount: Int) -> Bool {
        blockCount > lazyBlockThreshold
    }

    /// Nested blocks deeper than this fall back to plain text.
    public static let maximumRenderedDepth = 12

    // MARK: Tables

    /// The narrowest a table column gets before the table scrolls sideways.
    public static let minimumColumnWidth: Double = 140
    /// Bounds a malformed span so one cell can't allocate a huge grid.
    public static let maximumColumnSpan = 64

    public static func scrollingTableWidth(columnCount: Int) -> Double {
        Double(max(1, columnCount)) * minimumColumnWidth
    }

    /// One cell of a laid-out table row, in column order.
    public enum TableSlot: Equatable, Sendable {
        /// A source cell at `rows[row].cells[cell]`, starting in this row.
        case cell(row: Int, cell: Int, columnSpan: Int, rowSpan: Int)
        /// A merged placeholder for a cell spanning down from an earlier row.
        /// `isLast` marks the final row the cell covers.
        case continuation(row: Int, cell: Int, columnSpan: Int, isLast: Bool)
        /// A position no cell covers in a ragged table.
        case empty

        public var columnSpan: Int {
            switch self {
            case let .cell(_, _, span, _), let .continuation(_, _, span, _): span
            case .empty: 1
            }
        }
    }

    public struct TableGrid: Equatable, Sendable {
        public let columnCount: Int
        /// Every row holds slots whose column spans sum to `columnCount`.
        public let rows: [[TableSlot]]
    }

    /// Places cells as HTML tables do: each cell takes the next free column
    /// in its row, and row spans reserve columns in the rows below. SwiftUI
    /// `Grid` has no row spans, so covered positions become placeholders.
    public static func tableGrid(_ rows: [DocumentTableRow]) -> TableGrid {
        struct Origin { let row: Int; let cell: Int; let column: Int; let columnSpan: Int; let lastRow: Int }
        var owner: [[Int: Origin]] = Array(repeating: [:], count: rows.count)
        var columnCount = 0

        for (rowIndex, row) in rows.enumerated() {
            var column = 0
            for (cellIndex, cell) in row.cells.enumerated() {
                while owner[rowIndex][column] != nil { column += 1 }
                let columnSpan = min(maximumColumnSpan, max(1, cell.columnSpan))
                let rowSpan = min(rows.count - rowIndex, max(1, cell.rowSpan))
                // A span may not overlap a cell reserved from above; stop at it.
                var width = 0
                while width < columnSpan, owner[rowIndex][column + width] == nil { width += 1 }
                let origin = Origin(row: rowIndex, cell: cellIndex, column: column, columnSpan: width,
                                    lastRow: rowIndex + rowSpan - 1)
                // Rows below can only be reserved by spans that also reserve
                // this row's columns, so the rectangle below is always free.
                for covered in rowIndex...origin.lastRow {
                    for offset in 0..<width { owner[covered][column + offset] = origin }
                }
                column += width
                columnCount = max(columnCount, column)
            }
            columnCount = max(columnCount, (owner[rowIndex].keys.max() ?? -1) + 1)
        }

        // Every origin owns a full rectangle, so scanning a row meets each
        // span at its first column and can skip its whole width.
        let laidOut = (0..<rows.count).map { rowIndex -> [TableSlot] in
            var slots: [TableSlot] = []
            var column = 0
            while column < columnCount {
                guard let origin = owner[rowIndex][column] else {
                    slots.append(.empty)
                    column += 1
                    continue
                }
                if origin.row == rowIndex {
                    slots.append(.cell(row: origin.row, cell: origin.cell, columnSpan: origin.columnSpan,
                                       rowSpan: origin.lastRow - origin.row + 1))
                } else {
                    slots.append(.continuation(row: origin.row, cell: origin.cell, columnSpan: origin.columnSpan,
                                               isLast: origin.lastRow == rowIndex))
                }
                column += origin.columnSpan
            }
            return slots
        }
        return TableGrid(columnCount: columnCount, rows: laidOut)
    }
}
