import Foundation

/// One row to import into an existing item type.
public struct ImportRow: Sendable, Equatable {
    public var fieldValues: [String: String]
    public var structuredFields: [String: StructuredFieldValue]
    public var tags: [String]
    /// 1-based position in the source: the JSON `rows` index, or the CSV
    /// record number counting the header as row 1 (as a spreadsheet shows it).
    public var sourceRow: Int?

    public init(
        fieldValues: [String: String] = [:],
        structuredFields: [String: StructuredFieldValue] = [:],
        tags: [String] = [],
        sourceRow: Int? = nil
    ) {
        self.fieldValues = fieldValues
        self.structuredFields = structuredFields
        self.tags = tags
        self.sourceRow = sourceRow
    }
}

/// Parsed import payload targeting an item type by name.
public struct ImportPayload: Sendable, Equatable {
    public var itemTypeName: String
    public var rows: [ImportRow]
    /// Rows that could not be read at all. Only populated by
    /// `parseCollectingRowIssues`; `parse` rejects such files outright.
    public var rowIssues: [ImportRowIssue]

    public init(itemTypeName: String, rows: [ImportRow], rowIssues: [ImportRowIssue] = []) {
        self.itemTypeName = itemTypeName
        self.rows = rows
        self.rowIssues = rowIssues
    }
}

/// One reason a source row cannot be imported.
public struct ImportRowIssue: Sendable, Equatable, Hashable, Codable {
    public let row: Int
    public let field: String?
    public let reason: String

    public init(row: Int, field: String? = nil, reason: String) {
        self.row = row
        self.field = field
        self.reason = reason
    }
}

/// Every row-level problem found in one validation pass. Nothing is imported
/// when this is thrown; the library is unchanged.
public struct ImportValidationFailure: Error, Sendable, Equatable, LocalizedError {
    /// Bounded so a badly mismatched file cannot produce an unbounded report.
    public static let reportedIssueLimit = 200

    /// Issues ordered by row, capped at `reportedIssueLimit`.
    public let issues: [ImportRowIssue]
    public let totalIssueCount: Int
    public let affectedRowCount: Int
    public let rowCount: Int

    public init(issues: [ImportRowIssue], rowCount: Int) {
        let ordered = issues.sorted {
            $0.row != $1.row ? $0.row < $1.row : ($0.field ?? "") < ($1.field ?? "")
        }
        self.issues = Array(ordered.prefix(Self.reportedIssueLimit))
        totalIssueCount = ordered.count
        affectedRowCount = Set(ordered.map(\.row)).count
        self.rowCount = rowCount
    }

    public var summary: String {
        let rows = affectedRowCount == 1 ? "1 row" : "\(affectedRowCount.formatted()) rows"
        return "\(rows) can’t be imported. Nothing was imported; fix the listed rows and try again."
    }

    public var errorDescription: String? {
        guard let first = issues.first else { return summary }
        let field = first.field.map { ", \($0)" } ?? ""
        return "\(summary) Row \(first.row)\(field): \(first.reason)"
    }
}

public enum ImportError: Error, Sendable, Equatable, LocalizedError {
    case invalidFormat(String)
    case unknownField(String)
    case emptyPayload
    case itemTypeNotFound(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidFormat(message):
            return "Invalid import format: \(message)"
        case let .unknownField(name):
            return "Unknown field: \(name)"
        case .emptyPayload:
            return "Import contains no rows."
        case let .itemTypeNotFound(name):
            return "Item type not found: \(name)"
        }
    }
}

public struct ImportContext: Sendable {
    public var baseDirectory: URL?
    /// Leaves out rows whose normalized content already exists as an item of
    /// the same type, and reports them. Off by default: an import adds every
    /// row unless the learner asks otherwise.
    public var skipsExistingItems: Bool

    public init(baseDirectory: URL? = nil, skipsExistingItems: Bool = false) {
        self.baseDirectory = baseDirectory
        self.skipsExistingItems = skipsExistingItems
    }
}

/// Parses native NeoAnki import data (JSON or CSV) into rows for `ItemStore`.
public protocol ImportAdapter: Sendable {
    /// Whether the source format can represent cloze and media objects.
    var supportsStructuredFields: Bool { get }
    func parse(_ data: Data) throws -> ImportPayload
    /// Like `parse`, but unreadable rows become `rowIssues` instead of
    /// failing the file. File-level problems still throw.
    func parseCollectingRowIssues(_ data: Data) throws -> ImportPayload
}

public extension ImportAdapter {
    var supportsStructuredFields: Bool { true }
    func parseCollectingRowIssues(_ data: Data) throws -> ImportPayload { try parse(data) }
}

/// Native JSON import format:
/// `{ "itemType": "Basic", "rows": [ { "Front": "Q", "Back": "A", "tags": ["x"] } ] }`
public struct JSONImportAdapter: ImportAdapter {
    private struct Payload: Decodable {
        var itemType: String
        var rows: [LenientRow]

        /// Captures one row's decoding failure so other rows still decode.
        struct LenientRow: Decodable {
            let row: Row?
            let issue: (field: String?, reason: String)?

            init(from decoder: Decoder) throws {
                do {
                    row = try Row(from: decoder)
                    issue = nil
                } catch let error as DecodingError {
                    row = nil
                    issue = Self.describe(error)
                }
            }

            private static func describe(_ error: DecodingError) -> (field: String?, reason: String) {
                switch error {
                case let .dataCorrupted(context):
                    return (context.codingPath.last?.stringValue, context.debugDescription)
                case let .typeMismatch(_, context), let .valueNotFound(_, context):
                    if let key = context.codingPath.last?.stringValue {
                        return (key, key == "tags" ? "Tags must be a list of strings." : "Field values must be strings or supported structured values.")
                    }
                    return (nil, "Each row must be a JSON object.")
                case let .keyNotFound(key, _):
                    return (key.stringValue, "A required value is missing.")
                @unknown default:
                    return (nil, "The row could not be read.")
                }
            }
        }

        struct Row: Decodable {
            let values: [String: String]
            let structured: [String: StructuredFieldValue]
            let tags: [String]

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: DynamicKey.self)
                var values: [String: String] = [:]
                var structured: [String: StructuredFieldValue] = [:]
                var tags: [String] = []

                for key in container.allKeys {
                    if key.stringValue == "tags" {
                        tags = try container.decodeIfPresent([String].self, forKey: key) ?? []
                    } else if let string = try? container.decode(String.self, forKey: key) {
                        values[key.stringValue] = string
                    } else if let structuredValue = try? container.decode(StructuredFieldValue.self, forKey: key) {
                        structured[key.stringValue] = structuredValue
                    } else {
                        throw DecodingError.dataCorruptedError(
                            forKey: key,
                            in: container,
                            debugDescription: "Field values must be strings or supported structured values."
                        )
                    }
                }

                self.values = values
                self.structured = structured
                self.tags = tags
            }
        }
    }

    private struct DynamicKey: CodingKey {
        var stringValue: String
        var intValue: Int?

        init?(stringValue: String) {
            self.stringValue = stringValue
            intValue = nil
        }

        init?(intValue: Int) {
            nil
        }
    }

    public init() {}

    public func parse(_ data: Data) throws -> ImportPayload {
        let payload = try parseCollectingRowIssues(data)
        guard payload.rowIssues.isEmpty else {
            throw ImportError.invalidFormat("The JSON structure is invalid.")
        }
        return payload
    }

    public func parseCollectingRowIssues(_ data: Data) throws -> ImportPayload {
        let decoder = JSONDecoder()
        let payload: Payload
        do {
            payload = try decoder.decode(Payload.self, from: data)
        } catch {
            throw ImportError.invalidFormat("The JSON structure is invalid.")
        }

        guard !payload.rows.isEmpty else {
            throw ImportError.emptyPayload
        }

        var rows: [ImportRow] = []
        var issues: [ImportRowIssue] = []
        rows.reserveCapacity(payload.rows.count)
        for (index, entry) in payload.rows.enumerated() {
            if let row = entry.row {
                rows.append(ImportRow(fieldValues: row.values, structuredFields: row.structured,
                                      tags: row.tags, sourceRow: index + 1))
            } else if let issue = entry.issue {
                issues.append(ImportRowIssue(row: index + 1, field: issue.field, reason: issue.reason))
            }
        }
        return ImportPayload(itemTypeName: payload.itemType, rows: rows, rowIssues: issues)
    }
}

/// CSV with a header row. Optional `tags` column contains comma-separated tags.
public struct CSVImportAdapter: ImportAdapter {
    public var itemTypeName: String
    public var supportsStructuredFields: Bool { false }

    public init(itemTypeName: String) {
        self.itemTypeName = itemTypeName
    }

    public func parse(_ data: Data) throws -> ImportPayload {
        try parsePayload(data, collectingRowIssues: false)
    }

    public func parseCollectingRowIssues(_ data: Data) throws -> ImportPayload {
        try parsePayload(data, collectingRowIssues: true)
    }

    private func parsePayload(_ data: Data, collectingRowIssues: Bool) throws -> ImportPayload {
        try ImportLimits.validatePayloadSize(data)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ImportError.invalidFormat("Expected UTF-8 text.")
        }

        let records = try parseRecords(text)
        guard records.count >= 2 else {
            throw ImportError.emptyPayload
        }

        let headers = records[0].map { $0.trimmingCharacters(in: .whitespaces) }
        guard !headers.isEmpty, headers.allSatisfy({ !$0.isEmpty }) else {
            throw ImportError.invalidFormat("Missing CSV header.")
        }
        guard Set(headers).count == headers.count else {
            throw ImportError.invalidFormat("CSV header names must be unique.")
        }

        var rows: [ImportRow] = []
        var issues: [ImportRowIssue] = []
        rows.reserveCapacity(records.count - 1)

        for (offset, values) in records.dropFirst().enumerated() {
            // Row 1 is the header, matching a spreadsheet's row numbers.
            let sourceRow = offset + 2
            guard values.count == headers.count else {
                guard collectingRowIssues else {
                    throw ImportError.invalidFormat("Every CSV row must have \(headers.count) fields.")
                }
                issues.append(ImportRowIssue(row: sourceRow,
                    reason: "Every CSV row must have \(headers.count) fields; this row has \(values.count)."))
                continue
            }

            var fieldValues: [String: String] = [:]
            var tags: [String] = []

            for (index, header) in headers.enumerated() {
                guard index < values.count else { break }
                if header == "tags" {
                    tags = values[index]
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                } else {
                    fieldValues[header] = values[index]
                }
            }

            rows.append(ImportRow(fieldValues: fieldValues, tags: tags, sourceRow: sourceRow))
        }

        guard !rows.isEmpty || !issues.isEmpty else {
            throw ImportError.emptyPayload
        }

        return ImportPayload(itemTypeName: itemTypeName, rows: rows, rowIssues: issues)
    }

    private enum CSVState {
        case fieldStart
        case unquoted
        case quoted
        case afterQuote
    }

    private func parseRecords(_ text: String) throws -> [[String]] {
        var records: [[String]] = []
        var record: [String] = []
        var field = ""
        var fieldBytes = 0
        var state = CSVState.fieldStart
        var index = text.startIndex

        func appendField() throws {
            guard record.count < ImportLimits.maxFieldsPerRow else {
                throw ImportError.invalidFormat(
                    "CSV rows may contain at most \(ImportLimits.maxFieldsPerRow) fields."
                )
            }
            record.append(field)
            field = ""
            fieldBytes = 0
        }

        func appendRecord() throws {
            try appendField()
            if !record.allSatisfy(\.isEmpty) {
                guard records.count < ImportLimits.maxRows + 1 else {
                    throw ImportError.invalidFormat("Import exceeds \(ImportLimits.maxRows) row limit.")
                }
                records.append(record)
            }
            record = []
        }

        func append(_ character: Character) throws {
            fieldBytes += String(character).utf8.count
            guard fieldBytes <= ImportLimits.maxFieldStringBytes else {
                throw ImportError.invalidFormat("A CSV field exceeds maximum length.")
            }
            field.append(character)
        }

        while index < text.endIndex {
            let character = text[index]

            switch state {
            case .fieldStart:
                if character == "\"" {
                    state = .quoted
                } else if character == "," {
                    try appendField()
                } else if character.isNewline {
                    try appendRecord()
                } else {
                    try append(character)
                    state = .unquoted
                }
            case .unquoted:
                if character == "," {
                    try appendField()
                    state = .fieldStart
                } else if character.isNewline {
                    try appendRecord()
                    state = .fieldStart
                } else if character == "\"" {
                    throw ImportError.invalidFormat("Quotes must enclose an entire CSV field.")
                } else {
                    try append(character)
                }
            case .quoted:
                if character == "\"" {
                    state = .afterQuote
                } else if character.isNewline {
                    try append("\n")
                } else {
                    try append(character)
                }
            case .afterQuote:
                if character == "\"" {
                    try append("\"")
                    state = .quoted
                } else if character == "," {
                    try appendField()
                    state = .fieldStart
                } else if character.isNewline {
                    try appendRecord()
                    state = .fieldStart
                } else {
                    throw ImportError.invalidFormat("Unexpected text after a closing CSV quote.")
                }
            }

            index = text.index(after: index)
        }

        guard state != .quoted else {
            throw ImportError.invalidFormat("A quoted CSV field is not closed.")
        }
        if state != .fieldStart || !field.isEmpty || !record.isEmpty {
            try appendRecord()
        }
        return records
    }
}
