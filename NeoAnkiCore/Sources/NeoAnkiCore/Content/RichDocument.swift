import Foundation

/// Structured long-form content such as a course lesson: headings, lists,
/// tables, callouts, examples, media, and collapsible sections. Inline text
/// reuses `Span`, so styling, ruby, links, and languages behave exactly as in
/// rich-text fields. Like the rest of `ContentValue`, it stores semantics, not
/// markup; each platform renders it natively.
public struct RichDocument: Codable, Equatable, Sendable {
    public var blocks: [DocumentBlock]

    public init(blocks: [DocumentBlock] = []) {
        self.blocks = blocks
    }

    public var isEmpty: Bool { blocks.allSatisfy(\.isEmpty) }
}

/// Inline content inside a paragraph, heading, table cell, or example.
public enum DocumentInline: Codable, Equatable, Sendable {
    case span(Span)
    /// A compact play control that stays inside the sentence it belongs to.
    case audio(MediaRef)

    public var text: String {
        switch self {
        case let .span(span): span.text
        case .audio: ""
        }
    }
}

public enum DocumentAlignment: String, Codable, Sendable, CaseIterable {
    case leading
    case center
    case trailing
}

public enum DocumentListStyle: String, Codable, Sendable, CaseIterable {
    case bullet
    case decimal
    case lowerAlpha
    case upperAlpha
}

/// The meaning of a highlighted box. `correct` and `incorrect` mark example
/// sentences a learner must not confuse, so renderers label them explicitly.
public enum DocumentCalloutKind: String, Codable, Sendable, CaseIterable {
    case note
    case tip
    case warning
    case correct
    case incorrect
}

public struct DocumentTableCell: Codable, Equatable, Sendable {
    public var blocks: [DocumentBlock]
    public var isHeader: Bool
    public var rowSpan: Int
    public var columnSpan: Int
    public var alignment: DocumentAlignment

    public init(blocks: [DocumentBlock], isHeader: Bool = false, rowSpan: Int = 1, columnSpan: Int = 1,
                alignment: DocumentAlignment = .leading) {
        self.blocks = blocks
        self.isHeader = isHeader
        self.rowSpan = rowSpan
        self.columnSpan = columnSpan
        self.alignment = alignment
    }

    /// A cell holding one paragraph of inline content.
    public init(_ inlines: [DocumentInline], isHeader: Bool = false, rowSpan: Int = 1, columnSpan: Int = 1,
                alignment: DocumentAlignment = .leading) {
        self.init(blocks: [.paragraph(inlines)], isHeader: isHeader, rowSpan: rowSpan,
                  columnSpan: columnSpan, alignment: alignment)
    }

    private enum CodingKeys: String, CodingKey { case blocks, isHeader, rowSpan, columnSpan, alignment }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        blocks = try container.decode([DocumentBlock].self, forKey: .blocks)
        isHeader = try container.decodeIfPresent(Bool.self, forKey: .isHeader) ?? false
        rowSpan = try container.decodeIfPresent(Int.self, forKey: .rowSpan) ?? 1
        columnSpan = try container.decodeIfPresent(Int.self, forKey: .columnSpan) ?? 1
        alignment = try container.decodeIfPresent(DocumentAlignment.self, forKey: .alignment) ?? .leading
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(blocks, forKey: .blocks)
        if isHeader { try container.encode(true, forKey: .isHeader) }
        if rowSpan != 1 { try container.encode(rowSpan, forKey: .rowSpan) }
        if columnSpan != 1 { try container.encode(columnSpan, forKey: .columnSpan) }
        if alignment != .leading { try container.encode(alignment, forKey: .alignment) }
    }
}

public struct DocumentTableRow: Codable, Equatable, Sendable {
    public var cells: [DocumentTableCell]

    public init(cells: [DocumentTableCell]) {
        self.cells = cells
    }
}

public indirect enum DocumentBlock: Codable, Equatable, Sendable {
    case paragraph([DocumentInline], alignment: DocumentAlignment = .leading)
    /// `level` is 1–3. `number` shows a numbered section marker such as "2".
    case heading([DocumentInline], level: Int, number: Int? = nil)
    /// `start` is the first item's ordinal (1 or more) for ordered styles.
    case list(style: DocumentListStyle, start: Int = 1, items: [[DocumentBlock]])
    case table(rows: [DocumentTableRow])
    case callout(kind: DocumentCalloutKind, title: [DocumentInline]? = nil, blocks: [DocumentBlock])
    /// A sentence with an optional translation and recording.
    case example(sentence: [DocumentInline], translation: [DocumentInline]? = nil, audio: MediaRef? = nil)
    case media(MediaRef, caption: [DocumentInline]? = nil)
    /// Optional content a learner opens on request.
    case collapsible(title: [DocumentInline], blocks: [DocumentBlock])
    case divider

    public var isEmpty: Bool {
        switch self {
        case let .paragraph(inlines, _), let .heading(inlines, _, _):
            DocumentText.isBlank(inlines)
        case let .list(_, _, items):
            items.allSatisfy { $0.allSatisfy(\.isEmpty) }
        case let .table(rows):
            rows.allSatisfy { $0.cells.allSatisfy { $0.blocks.allSatisfy(\.isEmpty) } }
        case let .callout(_, title, blocks):
            DocumentText.isBlank(title ?? []) && blocks.allSatisfy(\.isEmpty)
        case let .example(sentence, translation, audio):
            DocumentText.isBlank(sentence) && DocumentText.isBlank(translation ?? []) && audio == nil
        case .media:
            false
        case let .collapsible(title, blocks):
            DocumentText.isBlank(title) && blocks.allSatisfy(\.isEmpty)
        case .divider:
            true
        }
    }
}

// MARK: - Coding

extension DocumentBlock {
    private enum Kind: String, Codable {
        case paragraph, heading, list, table, callout, example, media, collapsible, divider
    }

    private enum CodingKeys: String, CodingKey {
        case type, inlines, alignment, level, number, style, start, items, rows, kind, title, blocks,
             sentence, translation, audio, media, caption
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .type) {
        case .paragraph:
            self = .paragraph(try container.decode([DocumentInline].self, forKey: .inlines),
                              alignment: try container.decodeIfPresent(DocumentAlignment.self, forKey: .alignment) ?? .leading)
        case .heading:
            self = .heading(try container.decode([DocumentInline].self, forKey: .inlines),
                            level: try container.decode(Int.self, forKey: .level),
                            number: try container.decodeIfPresent(Int.self, forKey: .number))
        case .list:
            self = .list(style: try container.decode(DocumentListStyle.self, forKey: .style),
                         start: try container.decodeIfPresent(Int.self, forKey: .start) ?? 1,
                         items: try container.decode([[DocumentBlock]].self, forKey: .items))
        case .table:
            self = .table(rows: try container.decode([DocumentTableRow].self, forKey: .rows))
        case .callout:
            self = .callout(kind: try container.decode(DocumentCalloutKind.self, forKey: .kind),
                            title: try container.decodeIfPresent([DocumentInline].self, forKey: .title),
                            blocks: try container.decode([DocumentBlock].self, forKey: .blocks))
        case .example:
            self = .example(sentence: try container.decode([DocumentInline].self, forKey: .sentence),
                            translation: try container.decodeIfPresent([DocumentInline].self, forKey: .translation),
                            audio: try container.decodeIfPresent(MediaRef.self, forKey: .audio))
        case .media:
            self = .media(try container.decode(MediaRef.self, forKey: .media),
                          caption: try container.decodeIfPresent([DocumentInline].self, forKey: .caption))
        case .collapsible:
            self = .collapsible(title: try container.decode([DocumentInline].self, forKey: .title),
                                blocks: try container.decode([DocumentBlock].self, forKey: .blocks))
        case .divider:
            self = .divider
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .paragraph(inlines, alignment):
            try container.encode(Kind.paragraph, forKey: .type)
            try container.encode(inlines, forKey: .inlines)
            if alignment != .leading { try container.encode(alignment, forKey: .alignment) }
        case let .heading(inlines, level, number):
            try container.encode(Kind.heading, forKey: .type)
            try container.encode(inlines, forKey: .inlines)
            try container.encode(level, forKey: .level)
            try container.encodeIfPresent(number, forKey: .number)
        case let .list(style, start, items):
            try container.encode(Kind.list, forKey: .type)
            try container.encode(style, forKey: .style)
            if start != 1 { try container.encode(start, forKey: .start) }
            try container.encode(items, forKey: .items)
        case let .table(rows):
            try container.encode(Kind.table, forKey: .type)
            try container.encode(rows, forKey: .rows)
        case let .callout(kind, title, blocks):
            try container.encode(Kind.callout, forKey: .type)
            try container.encode(kind, forKey: .kind)
            try container.encodeIfPresent(title, forKey: .title)
            try container.encode(blocks, forKey: .blocks)
        case let .example(sentence, translation, audio):
            try container.encode(Kind.example, forKey: .type)
            try container.encode(sentence, forKey: .sentence)
            try container.encodeIfPresent(translation, forKey: .translation)
            try container.encodeIfPresent(audio, forKey: .audio)
        case let .media(reference, caption):
            try container.encode(Kind.media, forKey: .type)
            try container.encode(reference, forKey: .media)
            try container.encodeIfPresent(caption, forKey: .caption)
        case let .collapsible(title, blocks):
            try container.encode(Kind.collapsible, forKey: .type)
            try container.encode(title, forKey: .title)
            try container.encode(blocks, forKey: .blocks)
        case .divider:
            try container.encode(Kind.divider, forKey: .type)
        }
    }
}

extension DocumentInline {
    private enum CodingKeys: String, CodingKey { case span, audio }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let audio = try container.decodeIfPresent(MediaRef.self, forKey: .audio) {
            self = .audio(audio)
        } else {
            self = .span(try container.decode(Span.self, forKey: .span))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .span(span): try container.encode(span, forKey: .span)
        case let .audio(reference): try container.encode(reference, forKey: .audio)
        }
    }
}

// MARK: - Traversal and plain text

public enum DocumentText {
    static func isBlank(_ inlines: [DocumentInline]) -> Bool {
        inlines.allSatisfy { inline in
            if case .audio = inline { return false }
            return inline.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    public static func plainText(_ inlines: [DocumentInline]) -> String {
        inlines.map(\.text).joined()
    }
}

public extension RichDocument {
    /// Readable text for search, previews, and accessibility. Blocks are
    /// separated by newlines and table cells by tabs.
    var plainText: String {
        blocks.map(Self.plainText(of:)).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static func plainText(of block: DocumentBlock) -> String {
        switch block {
        case let .paragraph(inlines, _), let .heading(inlines, _, _):
            return DocumentText.plainText(inlines)
        case let .list(_, _, items):
            return items.map { $0.map(plainText(of:)).joined(separator: "\n") }.joined(separator: "\n")
        case let .table(rows):
            return rows.map { row in
                row.cells.map { $0.blocks.map(plainText(of:)).joined(separator: " ") }.joined(separator: "\t")
            }.joined(separator: "\n")
        case let .callout(_, title, blocks):
            return ([DocumentText.plainText(title ?? [])] + blocks.map(plainText(of:)))
                .filter { !$0.isEmpty }.joined(separator: "\n")
        case let .example(sentence, translation, _):
            return [DocumentText.plainText(sentence), DocumentText.plainText(translation ?? [])]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        case let .media(reference, caption):
            return caption.map(DocumentText.plainText) ?? reference.altText ?? ""
        case let .collapsible(title, blocks):
            return ([DocumentText.plainText(title)] + blocks.map(plainText(of:)))
                .filter { !$0.isEmpty }.joined(separator: "\n")
        case .divider:
            return ""
        }
    }

    /// Every media reference, in reading order, for export and media accounting.
    var mediaReferences: [MediaRef] {
        var references: [MediaRef] = []
        func visit(_ inlines: [DocumentInline]?) {
            for case let .audio(reference) in inlines ?? [] { references.append(reference) }
        }
        func visit(_ block: DocumentBlock) {
            switch block {
            case let .paragraph(inlines, _), let .heading(inlines, _, _): visit(inlines)
            case let .list(_, _, items): items.joined().forEach(visit)
            case let .table(rows): rows.flatMap(\.cells).flatMap(\.blocks).forEach(visit)
            case let .callout(_, title, blocks): visit(title); blocks.forEach(visit)
            case let .example(sentence, translation, audio):
                visit(sentence); visit(translation)
                if let audio { references.append(audio) }
            case let .media(reference, caption): references.append(reference); visit(caption)
            case let .collapsible(title, blocks): visit(title); blocks.forEach(visit)
            case .divider: break
            }
        }
        blocks.forEach(visit)
        return references
    }

    /// Every inline span, in reading order.
    var spans: [Span] {
        var result: [Span] = []
        func visit(_ inlines: [DocumentInline]?) {
            for case let .span(span) in inlines ?? [] { result.append(span) }
        }
        func visit(_ block: DocumentBlock) {
            switch block {
            case let .paragraph(inlines, _), let .heading(inlines, _, _): visit(inlines)
            case let .list(_, _, items): items.joined().forEach(visit)
            case let .table(rows): rows.flatMap(\.cells).flatMap(\.blocks).forEach(visit)
            case let .callout(_, title, blocks): visit(title); blocks.forEach(visit)
            case let .example(sentence, translation, _): visit(sentence); visit(translation)
            case let .media(_, caption): visit(caption)
            case let .collapsible(title, blocks): visit(title); blocks.forEach(visit)
            case .divider: break
            }
        }
        blocks.forEach(visit)
        return result
    }
}

// MARK: - Transformation

public extension RichDocument {
    /// A copy with every span and media reference rewritten, in place, by
    /// the given functions. Structure, alignment, and order are unchanged.
    func transformed(
        spans transformSpan: (Span) -> Span = { $0 },
        media transformMedia: (MediaRef) -> MediaRef = { $0 }
    ) -> RichDocument {
        func inlines(_ values: [DocumentInline]) -> [DocumentInline] {
            values.map { inline in
                switch inline {
                case let .span(span): .span(transformSpan(span))
                case let .audio(reference): .audio(transformMedia(reference))
                }
            }
        }
        func block(_ value: DocumentBlock) -> DocumentBlock {
            switch value {
            case let .paragraph(content, alignment):
                return .paragraph(inlines(content), alignment: alignment)
            case let .heading(content, level, number):
                return .heading(inlines(content), level: level, number: number)
            case let .list(style, start, items):
                return .list(style: style, start: start, items: items.map { $0.map(block) })
            case let .table(rows):
                return .table(rows: rows.map { row in
                    DocumentTableRow(cells: row.cells.map { cell in
                        var copy = cell
                        copy.blocks = cell.blocks.map(block)
                        return copy
                    })
                })
            case let .callout(kind, title, blocks):
                return .callout(kind: kind, title: title.map(inlines), blocks: blocks.map(block))
            case let .example(sentence, translation, audio):
                return .example(sentence: inlines(sentence), translation: translation.map(inlines),
                                audio: audio.map(transformMedia))
            case let .media(reference, caption):
                return .media(transformMedia(reference), caption: caption.map(inlines))
            case let .collapsible(title, blocks):
                return .collapsible(title: inlines(title), blocks: blocks.map(block))
            case .divider:
                return .divider
            }
        }
        return RichDocument(blocks: blocks.map(block))
    }
}
