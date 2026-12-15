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

    /// The narrowest a column of long content shrinks to, wrapping its text,
    /// before the table scrolls sideways. Shorter content keeps its own width.
    public static let minimumColumnWidth: Double = 100
    /// The width of a column no cell measures, such as an empty ragged column.
    public static let emptyColumnWidth: Double = 16
    /// Bounds a malformed span so one cell can't allocate a huge grid.
    public static let maximumColumnSpan = 64

    /// A measured cell: the columns it covers and its unwrapped content width.
    public struct TableCellExtent: Equatable, Sendable {
        public let column: Int
        public let columnSpan: Int
        public let idealWidth: Double

        public init(column: Int, columnSpan: Int, idealWidth: Double) {
            self.column = column
            self.columnSpan = columnSpan
            self.idealWidth = idealWidth
        }
    }

    /// Column widths in the manner of an HTML auto-layout table. Each column
    /// takes its widest cell's unwrapped width, so short content isn't padded
    /// out. When those don't fit `available`, columns shrink toward their
    /// minimum (`minimumColumnWidth`, or less for narrower content) in
    /// proportion to how much they can give, wrapping their text. Below the
    /// minimums, or with no `available` width, the minimums are returned and
    /// the table scrolls. Spanning cells widen their columns evenly.
    public static func tableColumnWidths(columnCount: Int, cells: [TableCellExtent],
                                         available: Double?) -> [Double] {
        guard columnCount > 0 else { return [] }
        var ideal = Array(repeating: emptyColumnWidth, count: columnCount)
        var minimum = ideal

        func widen(_ widths: inout [Double], _ columns: Range<Int>, to target: Double) {
            let current = columns.reduce(0) { $0 + widths[$1] }
            guard target > current else { return }
            let share = (target - current) / Double(columns.count)
            for column in columns { widths[column] += share }
        }

        // Single-column cells settle their columns before spans add any excess.
        for cell in cells.sorted(by: { $0.columnSpan < $1.columnSpan }) {
            guard cell.idealWidth.isFinite else { continue }
            let start = min(max(0, cell.column), columnCount - 1)
            let columns = start..<min(columnCount, start + max(1, cell.columnSpan))
            let width = max(0, cell.idealWidth)
            widen(&ideal, columns, to: width)
            widen(&minimum, columns, to: min(width, minimumColumnWidth * Double(columns.count)))
        }
        minimum = zip(minimum, ideal).map { min($0, $1) }

        guard let available, available.isFinite else { return minimum }
        let totalIdeal = ideal.reduce(0, +)
        let totalMinimum = minimum.reduce(0, +)
        if totalIdeal <= available { return ideal }
        if totalMinimum >= available { return minimum }
        let ratio = (available - totalMinimum) / (totalIdeal - totalMinimum)
        return zip(minimum, ideal).map { $0 + ($1 - $0) * ratio }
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
    /// in its row, and row spans reserve columns in the rows below. Rows are
    /// laid out independently, so covered positions become placeholders.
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
