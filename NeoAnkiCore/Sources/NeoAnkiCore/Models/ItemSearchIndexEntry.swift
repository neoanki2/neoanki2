import CryptoKit
import Foundation

/// The derived search and duplicate keys for one item.
///
/// - `searchText`: the item type name and every field's readable content,
///   one normalized line per field. Cloze answers, list rows, media
///   descriptions, and exercise options are included, because finding an
///   item you half-remember is the point of searching.
/// - `contentFingerprint`: a SHA-256 digest of the item type and each
///   non-empty field's normalized content, ordered by field identifier. Two
///   items share it exactly when they have the same normalized content. Media
///   compares by stored asset hash, not by description. Nil for an item with
///   no content, so empty drafts never match each other.
/// - `firstFieldKey`: the normalized text of the item type's first field
///   (the browse prompt) when that field holds text, a number, or a cloze.
///   Editors use it to warn about a likely duplicate before the rest of the
///   item is written.
///
/// All keys are locale-independent; they are persisted and compared across
/// devices.
public struct ItemSearchIndexEntry: Sendable, Equatable {
    public let searchText: String
    public let contentFingerprint: String?
    public let firstFieldKey: String?

    public init(item: Item, itemType: ItemType) {
        let normalize = LibrarySearchNormalization.normalize
        var lines = [normalize(itemType.name)]
        let schemaOrder = Dictionary(uniqueKeysWithValues: itemType.fields.enumerated().map { ($1.id, $0) })
        let ordered = item.fields.sorted {
            (schemaOrder[$0.fieldID] ?? Int.max, $0.fieldID.uuidString)
                < (schemaOrder[$1.fieldID] ?? Int.max, $1.fieldID.uuidString)
        }
        for field in ordered {
            let line = normalize(Self.searchableText(field.value))
            if !line.isEmpty { lines.append(line) }
        }
        searchText = lines.joined(separator: "\n")
        contentFingerprint = Self.fingerprint(of: item)
        firstFieldKey = Self.firstFieldKey(of: item, in: itemType)
    }

    /// The fingerprint `ItemSearchIndexEntry(item:itemType:)` stores. Only
    /// the item type identifier and field values contribute.
    public static func fingerprint(of item: Item) -> String? {
        let pairs = item.fields.compactMap { field -> (String, String)? in
            let content = LibrarySearchNormalization.normalize(identityText(field.value))
            return content.isEmpty ? nil : (field.fieldID.uuidString.lowercased(), content)
        }
        .sorted { $0.0 < $1.0 }
        guard !pairs.isEmpty else { return nil }
        var hasher = SHA256()
        hasher.update(data: Data(item.itemTypeID.uuidString.lowercased().utf8))
        for (fieldID, content) in pairs {
            hasher.update(data: Data("\u{1E}\(fieldID)\u{1F}\(content)".utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func firstFieldKey(of item: Item, in itemType: ItemType) -> String? {
        guard let field = itemType.fields.first else { return nil }
        switch field.type {
        case .text, .richText, .number, .cloze: break
        default: return nil
        }
        guard let value = item.value(for: field.id) else { return nil }
        let key = LibrarySearchNormalization.normalize(searchableText(value))
        return key.isEmpty ? nil : key
    }

    private static let stableLocale = Locale(identifier: "en_US_POSIX")

    /// Readable text, as a learner would search for it.
    static func searchableText(_ value: ContentValue) -> String {
        switch value {
        case let .text(string, _):
            return string
        case let .rich(spans):
            return spans.map(\.text).joined()
        case let .number(number):
            return ContentNumberRendering.string(from: number, locale: stableLocale)
        case let .media(ref):
            return ref.altText ?? ""
        case let .imageOcclusion(content):
            return content.image.altText ?? ""
        case let .cloze(text, _):
            return text
        case let .studyExercise(exercise):
            return ([exercise.stimulus] + exercise.options.map(\.label)).joined(separator: " ")
        case .checkbox:
            return ""
        case let .rows(rows):
            return rows.flatMap(\.values).map { searchableText($0.value) }.joined(separator: " ")
        case let .document(document):
            return document.plainText
        case .empty:
            return ""
        }
    }

    /// Content identity for duplicate detection. Unlike searchable text it
    /// distinguishes media by bytes and keeps structured values whole.
    static func identityText(_ value: ContentValue) -> String {
        switch value {
        case let .media(ref):
            return "media:\(ref.kind.rawValue):\(ref.assetHash)"
        case let .imageOcclusion(content):
            return "occlusion:\(content.image.assetHash):" + encoded(content.masks)
        case let .cloze(text, blanks):
            let marks = blanks.sorted { ($0.start, $0.group) < ($1.start, $1.group) }
                .map { "\($0.group)@\($0.start)+\($0.length)" }.joined(separator: ",")
            return marks.isEmpty ? text : text + "\u{1D}" + marks
        case var .studyExercise(exercise):
            for index in exercise.targets.indices {
                exercise.targets[index].hint = nil
            }
            return encoded(exercise)
        case let .checkbox(checked):
            return checked ? "checked" : ""
        case let .rows(rows):
            return rows.map { row in
                row.values.sorted { $0.fieldID.uuidString < $1.fieldID.uuidString }
                    .map { identityText($0.value) }.joined(separator: "\u{1F}")
            }.joined(separator: "\u{1E}")
        case let .document(document):
            // Media is identified by its bytes, as for media fields, not by
            // the per-reference identifier a re-upload or import assigns.
            let unidentified = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
            return "document:" + encoded(document.transformed(media: { reference in
                MediaRef(id: unidentified, kind: reference.kind, assetHash: reference.assetHash,
                         fileExtension: reference.fileExtension, durationMs: reference.durationMs,
                         altText: reference.altText)
            }))
        case .text, .rich, .number, .empty:
            return searchableText(value)
        }
    }

    private static func encoded(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
