import Foundation

/// A document that breaks a structural or size rule. `pointer` is a JSON
/// pointer relative to the encoded document (for example
/// `/blocks/2/items/0/1/inlines/0/span/link`), so API callers can locate it.
public struct RichDocumentValidationError: Error, Equatable, Sendable, LocalizedError {
    public let message: String
    public let pointer: String

    public init(_ message: String, pointer: String) {
        self.message = message
        self.pointer = pointer
    }

    public var errorDescription: String? { message }
}

/// Bounds stored documents so every reader (study, editor, sync, export,
/// API) can process them without unbounded recursion or memory.
public enum RichDocumentValidation {
    /// Containers (lists, table cells, callouts, collapsibles) may nest this
    /// deep; top-level blocks are depth 1.
    public static let maximumDepth = 8
    /// Blocks, list items, and table cells together.
    public static let maximumNodes = 5_000
    /// The encoded JSON size. A quarter of CloudKit's 1 MB record limit, so
    /// an item with several documents still syncs, and the same per-text
    /// bound as portable decks.
    public static let maximumEncodedBytes = 262_144
    /// Inline runs in one paragraph, heading, title, caption, or sentence;
    /// the same bound as a rich-text field's spans.
    public static let maximumInlines = 4_096
    public static let maximumTableRows = 500
    public static let maximumTableColumns = 32
    public static let headingLevels = 1...3
    public static let headingNumbers = 1...9_999
    public static let listStarts = 1...1_000_000

    public static func validate(_ document: RichDocument) throws {
        // The walk is bounded by depth and node count, and checks media
        // first, so encoding below cannot fail on an invalid reference.
        var walker = Walker()
        try walker.blocks(document.blocks, pointer: "/blocks", depth: 1)
        let encoded = try JSONEncoder().encode(document)
        guard encoded.count <= maximumEncodedBytes else {
            throw RichDocumentValidationError(
                "A document may be at most \(maximumEncodedBytes) bytes when encoded.", pointer: ""
            )
        }
    }

    public static func isValid(_ document: RichDocument) -> Bool {
        (try? validate(document)) != nil
    }

    /// The rich-text span rules every stored span follows.
    public static func validate(span: Span, pointer: String) throws {
        if let link = span.link, !RichTextValidation.isValidLink(link) {
            throw RichDocumentValidationError("Links must use a safe portable URL.", pointer: pointer + "/link")
        }
        if let ruby = span.ruby, !ruby.isValid(for: span.text) {
            throw RichDocumentValidationError(
                "A reading needs valid single-line base text and reading.", pointer: pointer + "/ruby"
            )
        }
    }

    private struct Walker {
        var nodes = 0

        mutating func count(_ pointer: String) throws {
            nodes += 1
            guard nodes <= maximumNodes else {
                throw RichDocumentValidationError(
                    "A document may contain at most \(maximumNodes) blocks, list items, and table cells.",
                    pointer: pointer
                )
            }
        }

        mutating func blocks(_ blocks: [DocumentBlock], pointer: String, depth: Int) throws {
            guard depth <= maximumDepth else {
                throw RichDocumentValidationError(
                    "Document blocks may nest at most \(maximumDepth) levels deep.", pointer: pointer
                )
            }
            for (index, block) in blocks.enumerated() {
                try self.block(block, pointer: "\(pointer)/\(index)", depth: depth)
            }
        }

        mutating func block(_ block: DocumentBlock, pointer: String, depth: Int) throws {
            try count(pointer)
            switch block {
            case let .paragraph(content, _):
                try inlines(content, pointer: pointer + "/inlines")
            case let .heading(content, level, number):
                guard headingLevels.contains(level) else {
                    throw RichDocumentValidationError("Heading levels are 1 to 3.", pointer: pointer + "/level")
                }
                if let number, !headingNumbers.contains(number) {
                    throw RichDocumentValidationError(
                        "Heading numbers are 1 to \(headingNumbers.upperBound).", pointer: pointer + "/number"
                    )
                }
                try inlines(content, pointer: pointer + "/inlines")
            case let .list(_, start, items):
                guard listStarts.contains(start) else {
                    throw RichDocumentValidationError(
                        "A list starts at 1 to \(listStarts.upperBound).", pointer: pointer + "/start"
                    )
                }
                guard !items.isEmpty else {
                    throw RichDocumentValidationError("A list needs at least one item.", pointer: pointer + "/items")
                }
                for (index, item) in items.enumerated() {
                    let itemPointer = "\(pointer)/items/\(index)"
                    try count(itemPointer)
                    try blocks(item, pointer: itemPointer, depth: depth + 1)
                }
            case let .table(rows):
                try table(rows, pointer: pointer, depth: depth)
            case let .callout(_, title, content):
                if let title { try inlines(title, pointer: pointer + "/title") }
                try blocks(content, pointer: pointer + "/blocks", depth: depth + 1)
            case let .example(sentence, translation, audio):
                try inlines(sentence, pointer: pointer + "/sentence")
                if let translation { try inlines(translation, pointer: pointer + "/translation") }
                if let audio { try media(audio, kinds: [.audio], pointer: pointer + "/audio") }
            case let .media(reference, caption):
                try media(reference, kinds: [.audio, .image, .gif, .video], pointer: pointer + "/media")
                if let caption { try inlines(caption, pointer: pointer + "/caption") }
            case let .collapsible(title, content):
                try inlines(title, pointer: pointer + "/title")
                try blocks(content, pointer: pointer + "/blocks", depth: depth + 1)
            case .divider:
                break
            }
        }

        /// Cells are placed like HTML tables: each takes the next column not
        /// covered by a row span from above. The first row fixes the width;
        /// no cell may extend past it or below the last row.
        mutating func table(_ rows: [DocumentTableRow], pointer: String, depth: Int) throws {
            guard (1...maximumTableRows).contains(rows.count) else {
                throw RichDocumentValidationError(
                    "A table has 1 to \(maximumTableRows) rows.", pointer: pointer + "/rows"
                )
            }
            var covered: [Set<Int>] = Array(repeating: [], count: rows.count)
            var width: Int?
            for (rowIndex, row) in rows.enumerated() {
                let rowPointer = "\(pointer)/rows/\(rowIndex)"
                var column = 0
                for (cellIndex, cell) in row.cells.enumerated() {
                    let cellPointer = "\(rowPointer)/cells/\(cellIndex)"
                    try count(cellPointer)
                    guard cell.columnSpan >= 1, cell.columnSpan <= maximumTableColumns else {
                        throw RichDocumentValidationError(
                            "A cell spans 1 to \(maximumTableColumns) columns.", pointer: cellPointer + "/columnSpan"
                        )
                    }
                    guard cell.rowSpan >= 1, cell.rowSpan <= rows.count - rowIndex else {
                        throw RichDocumentValidationError(
                            "A cell's row span must stay inside the table.", pointer: cellPointer + "/rowSpan"
                        )
                    }
                    while covered[rowIndex].contains(column) { column += 1 }
                    let end = column + cell.columnSpan
                    let limit = width ?? maximumTableColumns
                    guard end <= limit,
                          (column..<end).allSatisfy({ !covered[rowIndex].contains($0) })
                    else {
                        throw RichDocumentValidationError(
                            width == nil
                                ? "A table has at most \(maximumTableColumns) columns."
                                : "A cell's column span must stay inside the table.",
                            pointer: cellPointer + "/columnSpan"
                        )
                    }
                    for coveredRow in rowIndex..<(rowIndex + cell.rowSpan) {
                        covered[coveredRow].formUnion(column..<end)
                    }
                    column = end
                    try blocks(cell.blocks, pointer: cellPointer + "/blocks", depth: depth + 1)
                }
                if width == nil {
                    width = covered[rowIndex].count
                }
                guard !covered[rowIndex].isEmpty else {
                    throw RichDocumentValidationError("A table row needs at least one cell.", pointer: rowPointer + "/cells")
                }
            }
        }

        func inlines(_ inlines: [DocumentInline], pointer: String) throws {
            guard inlines.count <= maximumInlines else {
                throw RichDocumentValidationError(
                    "Text may contain at most \(maximumInlines) runs.", pointer: pointer
                )
            }
            for (index, inline) in inlines.enumerated() {
                switch inline {
                case let .span(span):
                    try validate(span: span, pointer: "\(pointer)/\(index)/span")
                case let .audio(reference):
                    try media(reference, kinds: [.audio], pointer: "\(pointer)/\(index)/audio")
                }
            }
        }

        func media(_ reference: MediaRef, kinds: Set<MediaKind>, pointer: String) throws {
            guard kinds.contains(reference.kind), reference.isValidStoredReference else {
                throw RichDocumentValidationError(
                    kinds == [.audio]
                        ? "Inline and example recordings must be valid stored audio."
                        : "Document media must be a valid stored media reference.",
                    pointer: pointer
                )
            }
        }
    }
}
