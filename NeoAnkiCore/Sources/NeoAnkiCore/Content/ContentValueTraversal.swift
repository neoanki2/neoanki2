import Foundation

public extension ContentValue {
    /// Every media reference the value owns, in reading order. Media,
    /// image-occlusion, and document values contribute; a document may own
    /// several. Media accounting (reference counts, reservations, export,
    /// and sync) must use this rather than the single `mediaReference`.
    var mediaReferences: [MediaRef] {
        switch self {
        case let .document(document): document.mediaReferences
        default: mediaReference.map { [$0] } ?? []
        }
    }

    /// A copy with every owned media reference rewritten by `transform`.
    func mappingMediaReferences(_ transform: (MediaRef) -> MediaRef) -> ContentValue {
        switch self {
        case let .document(document): .document(document.transformed(media: transform))
        default: mediaReference.map { replacingMediaReference(transform($0)) } ?? self
        }
    }

    /// Every rich-text span the value contains, including list rows and
    /// documents, in reading order.
    var richSpans: [Span] {
        switch self {
        case let .rich(spans): spans
        case let .rows(rows): rows.flatMap(\.values).flatMap(\.value.richSpans)
        case let .document(document): document.spans
        default: []
        }
    }

    /// A copy with every rich-text span (including list rows and documents)
    /// rewritten by `transform`.
    func mappingSpans(_ transform: (Span) -> Span) -> ContentValue {
        switch self {
        case let .rich(spans):
            return .rich(spans.map(transform))
        case let .rows(rows):
            return .rows(rows.map { row in
                ItemListRow(id: row.id, values: row.values.map {
                    FieldValue(fieldID: $0.fieldID, value: $0.value.mappingSpans(transform))
                })
            })
        case let .document(document):
            return .document(document.transformed(spans: transform))
        default:
            return self
        }
    }
}

extension ContentValue {
    /// Documents, on-demand readings, and internal item links need portable
    /// deck format 12; earlier readers cannot represent them.
    var requiresPortableVersion12: Bool {
        if case .document = self { return true }
        return richSpans.contains(where: \.requiresPortableVersion12)
    }
}

extension Span {
    var requiresPortableVersion12: Bool {
        ruby?.visibility == .onDemand || link.flatMap(InternalItemLink.init(url:)) != nil
    }
}
