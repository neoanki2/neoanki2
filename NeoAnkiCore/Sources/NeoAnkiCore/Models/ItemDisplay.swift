import Foundation

/// Domain-neutral display helpers for items in lists and browsers.
public enum ItemDisplay {
    public static func title(for item: Item, in itemType: ItemType) -> String {
        plainText(from: item, fieldAt: 0, in: itemType)
    }

    public static func subtitle(for item: Item, in itemType: ItemType) -> String {
        plainText(from: item, fieldAt: 1, in: itemType)
    }

    public static func plainText(
        from value: ContentValue,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        switch value {
        case let .text(string, _):
            return string
        case let .rich(spans):
            return spans.map(\.text).joined()
        case let .number(number):
            return ContentNumberRendering.string(from: number, locale: locale)
        case let .media(ref):
            return ref.altText ?? mediaKindLabel(ref.kind)
        case let .imageOcclusion(content):
            return content.image.altText ?? "Image Occlusion"
        case let .cloze(text, blanks):
            return ClozeValidation.displayText(from: text, blanks: blanks, revealed: false)
        case let .studyExercise(exercise):
            return exercise.stimulus.isEmpty ? exercise.options.map(\.label).joined(separator: " / ") : exercise.stimulus
        case let .checkbox(checked):
            return checked ? "Checked" : "Unchecked"
        case let .document(document):
            return document.plainText
        case .rows, .empty:
            return ""
        }
    }

    private static func mediaKindLabel(_ kind: MediaKind) -> String {
        switch kind {
        case .audio: "Audio"
        case .image: "Image"
        case .gif: "GIF"
        case .video: "Video"
        }
    }

    private static func plainText(from item: Item, fieldAt index: Int, in itemType: ItemType) -> String {
        guard itemType.fields.indices.contains(index) else { return "" }
        let field = itemType.fields[index]
        guard let value = item.value(for: field.id) else { return "" }
        return plainText(from: value)
    }
}

public extension FieldDef {
    var supportsTextInput: Bool {
        switch type {
        case .text, .richText, .number, .cloze, .studyExercise:
            return true
        case .audio, .image, .gif, .video, .imageOcclusion, .checkbox, .document:
            return false
        }
    }

    var supportsMediaInput: Bool {
        type.mediaKind != nil
    }

    var isTextLike: Bool {
        switch type {
        case .text, .richText, .cloze:
            true
        default:
            false
        }
    }

    func contentValue(from text: String) -> ContentValue {
        contentValue(from: text.isEmpty ? [] : [Span(text)])
    }

    func contentValue(from spans: [Span]) -> ContentValue {
        let merged = Self.mergeAdjacent(spans)
        let plain = merged.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)

        switch type {
        case .text:
            if plain.isEmpty { return .empty }
            if merged.allSatisfy({ !$0.hasFormatting }) {
                let languages = Set(merged.map(\.language))
                if languages.count <= 1 { return .text(plain, lang: merged.first?.language) }
            }
            return .rich(merged)
        case .richText:
            return plain.isEmpty ? .empty : .rich(merged)
        case .number:
            guard let number = Double(plain) else { return .empty }
            return .number(number)
        case .studyExercise:
            return (try? StudyExercise(editorText: plain)).map(ContentValue.studyExercise) ?? .empty
        case .cloze:
            return plain.isEmpty ? .empty : .cloze(plain, blanks: [])
        case .document:
            return plain.isEmpty ? .empty : .document(RichDocument(blocks: [.paragraph(merged.map(DocumentInline.span))]))
        case .audio, .image, .gif, .video, .imageOcclusion, .checkbox:
            return .empty
        }
    }

    func contentValue(from media: MediaRef?) -> ContentValue {
        guard let media else { return .empty }
        guard type.mediaKind == media.kind else { return .empty }
        return .media(media)
    }

    func contentValue(fromClozeText text: String, blanks: [ClozeSpan]) -> ContentValue {
        guard type == .cloze else { return .empty }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || blanks.isEmpty { return .empty }
        return .cloze(text, blanks: blanks)
    }

    private static func mergeAdjacent(_ spans: [Span]) -> [Span] {
        spans.reduce(into: [Span]()) { result, span in
            guard !span.text.isEmpty else { return }
            if let last = result.last, last.canMerge(with: span) {
                result[result.count - 1].text += span.text
            } else {
                result.append(span)
            }
        }
    }
}
