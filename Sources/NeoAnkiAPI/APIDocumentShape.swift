import Foundation

/// Rejects unknown members anywhere inside a document value, matching the
/// rest of the API's strict request shapes. Types and limits are checked
/// afterwards by decoding and `RichDocumentValidation`.
enum APIDocumentShape {
    private static let spanMembers: Set<String> = ["text", "styles", "textColor", "textSize", "link", "ruby", "language"]
    private static let mediaMembers: Set<String> = ["id", "kind", "assetHash", "fileExtension", "durationMs", "altText"]
    private static let blockMembers: [String: Set<String>] = [
        "paragraph": ["inlines", "alignment"],
        "heading": ["inlines", "level", "number"],
        "list": ["style", "start", "items"],
        "table": ["rows"],
        "callout": ["kind", "title", "blocks"],
        "example": ["sentence", "translation", "audio"],
        "media": ["media", "caption"],
        "collapsible": ["title", "blocks"],
        "divider": [],
    ]

    static func validate(_ value: Any?, pointer: String) throws {
        guard let document = value as? [String: Any] else { return }
        try reject(document, allowed: ["blocks"], pointer: pointer)
        try blocks(document["blocks"], pointer: pointer + "/blocks")
    }

    private static func blocks(_ value: Any?, pointer: String) throws {
        guard let blocks = value as? [Any] else { return }
        for (index, value) in blocks.enumerated() {
            let blockPointer = "\(pointer)/\(index)"
            guard let block = value as? [String: Any] else { continue }
            guard let type = block["type"] as? String, let members = blockMembers[type] else {
                throw APIServiceError.validation("Unknown document block type.", pointer: blockPointer + "/type")
            }
            try reject(block, allowed: members.union(["type"]), pointer: blockPointer)
            for key in ["inlines", "title", "sentence", "translation", "caption"] {
                try inlines(block[key], pointer: blockPointer + "/" + key)
            }
            for key in ["audio", "media"] {
                try media(block[key], pointer: blockPointer + "/" + key)
            }
            try self.blocks(block["blocks"], pointer: blockPointer + "/blocks")
            if let items = block["items"] as? [Any] {
                for (itemIndex, item) in items.enumerated() {
                    try self.blocks(item, pointer: "\(blockPointer)/items/\(itemIndex)")
                }
            }
            if let rows = block["rows"] as? [Any] {
                for (rowIndex, value) in rows.enumerated() {
                    let rowPointer = "\(blockPointer)/rows/\(rowIndex)"
                    guard let row = value as? [String: Any] else { continue }
                    try reject(row, allowed: ["cells"], pointer: rowPointer)
                    for (cellIndex, value) in (row["cells"] as? [Any] ?? []).enumerated() {
                        let cellPointer = "\(rowPointer)/cells/\(cellIndex)"
                        guard let cell = value as? [String: Any] else { continue }
                        try reject(cell, allowed: ["blocks", "isHeader", "rowSpan", "columnSpan", "alignment"],
                                   pointer: cellPointer)
                        try self.blocks(cell["blocks"], pointer: cellPointer + "/blocks")
                    }
                }
            }
        }
    }

    private static func inlines(_ value: Any?, pointer: String) throws {
        guard let inlines = value as? [Any] else { return }
        for (index, value) in inlines.enumerated() {
            let inlinePointer = "\(pointer)/\(index)"
            guard let inline = value as? [String: Any] else { continue }
            try reject(inline, allowed: ["span", "audio"], pointer: inlinePointer)
            guard inline.count == 1 else {
                throw APIServiceError.validation("An inline holds either a span or audio.", pointer: inlinePointer)
            }
            try media(inline["audio"], pointer: inlinePointer + "/audio")
            if let span = inline["span"] as? [String: Any] {
                try reject(span, allowed: spanMembers, pointer: inlinePointer + "/span")
                if let ruby = span["ruby"] as? [String: Any] {
                    try reject(ruby, allowed: ["reading", "visibility"], pointer: inlinePointer + "/span/ruby")
                }
            }
        }
    }

    private static func media(_ value: Any?, pointer: String) throws {
        guard let media = value as? [String: Any] else { return }
        try reject(media, allowed: mediaMembers, pointer: pointer)
    }

    private static func reject(_ object: [String: Any], allowed: Set<String>, pointer: String) throws {
        guard let unknown = Set(object.keys).subtracting(allowed).sorted().first else { return }
        throw APIServiceError.validation("Unknown request member.", pointer: pointer + "/" + unknown,
                                         fieldCode: "unknown_member")
    }
}
