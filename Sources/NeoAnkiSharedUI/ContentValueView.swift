import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiPlatformViews
import NeoAnkiTextEditing
import SwiftUI

public extension ContentTextStyle {
    /// The style for a study card hole. A phone keeps prompts smaller than a
    /// Mac window, where the prompt is the focus of a large study stage.
    static func forStudyHole(_ hole: CardWireframeHole) -> ContentTextStyle {
        #if os(macOS)
        switch hole {
        case .question: .largeTitle
        case .answer: .title1
        case .instruction, .media, .context: .body
        }
        #else
        switch hole {
        case .question: .title2
        case .instruction: .caption
        case .answer, .media, .context: .body
        }
        #endif
    }
}

/// Renders one field value for study, previews, and lessons on every platform.
/// Concealment follows `SharedStudyContentVisibilityPolicy`, so prompts and
/// answers cannot drift between the Mac and iOS shells.
public struct ContentValueView: View {
    @Environment(\.locale) private var locale

    let value: ContentValue
    let presentation: Presentation
    let isAnswerRevealed: Bool
    let mediaStore: MediaStore?
    let isStudyContent: Bool
    let occlusionGroup: Int?
    let clozeGroup: Int?
    let textStyle: ContentTextStyle
    /// Nil keeps the alignment of the surrounding layout.
    let alignment: TextAlignment?
    /// A caption above the content, such as the field name when a card
    /// component's `Presentation.showsLabel` is on.
    let label: String?

    public init(
        value: ContentValue,
        presentation: Presentation = Presentation(),
        isAnswerRevealed: Bool = true,
        mediaStore: MediaStore? = nil,
        isStudyContent: Bool = false,
        occlusionGroup: Int? = nil,
        clozeGroup: Int? = nil,
        textStyle: ContentTextStyle = .body,
        alignment: TextAlignment? = nil,
        label: String? = nil
    ) {
        self.value = value
        self.presentation = presentation
        self.isAnswerRevealed = isAnswerRevealed
        self.mediaStore = mediaStore
        self.isStudyContent = isStudyContent
        self.occlusionGroup = occlusionGroup
        self.clozeGroup = clozeGroup
        self.textStyle = textStyle
        self.alignment = alignment
        self.label = label.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    public var body: some View {
        if let label {
            let combines = ContentValueLabel.combinesWithContent(value)
            VStack(alignment: ContentValueLabel.stackAlignment(for: alignment), spacing: 4) {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(combines ? [] : .isHeader)
                visibleContent
            }
            .accessibilityElement(children: combines ? .combine : .contain)
        } else {
            visibleContent
        }
    }

    @ViewBuilder
    private var visibleContent: some View {
        let decision = SharedStudyContentVisibilityPolicy.decision(
            for: value, revealMode: presentation.reveal, isAnswerRevealed: isAnswerRevealed
        )
        switch decision.rendering {
        case .placeholder:
            ConcealedContentPlaceholder(
                accessibilityLabel: decision.accessibilityLabel ?? "Content concealed until answer"
            )
        case .blurredMedia:
            content
                .blur(radius: 12)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(decision.accessibilityLabel ?? "Blurred media")
        case .content:
            content.routingInternalItemLinks()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch value {
        case let .text(string, language):
            aligned(Text(LanguageMetadata.attributedString(string, language: language)))
        case let .number(number):
            aligned(Text(ContentNumberRendering.string(from: number, locale: locale)))
        case let .rich(spans):
            RichSpansView(spans: spans, textStyle: textStyle, alignment: alignment)
        case let .media(reference):
            ResolvedMediaView(reference: reference, behavior: presentation.media,
                              isAnswerRevealed: isAnswerRevealed, store: mediaStore)
        case let .imageOcclusion(content):
            ImageOcclusionStudyView(
                content: content, mediaStore: mediaStore,
                group: content.displayGroup(cardGroup: occlusionGroup, allowsPreview: !isStudyContent && isAnswerRevealed),
                revealed: isAnswerRevealed
            )
        case let .studyExercise(exercise):
            if isStudyContent, isAnswerRevealed, exercise.isTypedClozeExercise,
               exercise.parts.count == 2, let answer = exercise.answers.first?.first {
                aligned(Text(exercise.parts[0] + answer + exercise.parts[1]))
            } else if isStudyContent, !isAnswerRevealed,
                      let prompt = TypedClozeStudyPresentation.structuredPrompt(exercise) {
                aligned(Text(prompt))
            } else {
                aligned(Text(exercise.stimulus))
            }
        case let .cloze(text, blanks):
            // A cloze prompt always masks its blanks until the answer is shown.
            // The slot's reveal mode is ignored so an `.always` slot can't leak it.
            if isStudyContent, !isAnswerRevealed {
                aligned(Text(TypedClozeStudyPresentation.clozePrompt(from: text, blanks: blanks, group: clozeGroup)))
            } else {
                aligned(Text(SharedStudyClozePresentation.displayText(
                    from: text, blanks: blanks, isAnswerRevealed: isAnswerRevealed, group: clozeGroup
                )))
            }
        case let .document(document):
            // Documents are long-form reading, so they keep body-sized text
            // even in a study hole that enlarges a short prompt.
            RichDocumentView(document: document, mediaStore: mediaStore, isAnswerRevealed: isAnswerRevealed,
                             textStyle: textStyle == .caption ? .caption : .body)
        case let .checkbox(checked):
            aligned(Text(checked ? "Checked" : "Unchecked"))
        case .rows, .empty:
            EmptyView()
        }
    }

    @ViewBuilder
    private func aligned(_ text: Text) -> some View {
        if let alignment {
            text.multilineTextAlignment(alignment)
        } else {
            text
        }
    }
}

/// The caption naming a field above its content.
public enum ContentValueLabel {
    /// The field name for a resolved card component, or nil when the
    /// component doesn't ask for a label or shows literal text.
    public static func fieldName(for component: ResolvedTemplateComponent, in template: Template,
                                 itemType: ItemType?) -> String? {
        guard component.presentation.showsLabel, let itemType,
              let source = template.components.first(where: { $0.id == component.id })?.source,
              case let .field(fieldID) = source
        else { return nil }
        return itemType.sourceField(fieldID)?.name
    }

    /// Short values read as one phrase, such as "Meaning, apple". Media,
    /// documents, and interactive content keep their own elements, with the
    /// label announced as their heading.
    public static func combinesWithContent(_ value: ContentValue) -> Bool {
        switch value {
        case .text, .number, .rich, .cloze, .checkbox, .studyExercise: true
        case .media, .imageOcclusion, .document, .rows, .empty: false
        }
    }

    static func stackAlignment(for alignment: TextAlignment?) -> HorizontalAlignment {
        switch alignment {
        case .center: .center
        case .trailing: .trailing
        case .leading, nil: .leading
        }
    }
}

/// Rich spans at a semantic text style. Ruby needs measured native layout;
/// other runs render as SwiftUI text.
struct RichSpansView: View {
    let spans: [Span]
    let textStyle: ContentTextStyle
    let alignment: TextAlignment?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if spans.contains(where: { $0.ruby != nil }) {
            RubyText(spans, attributed: textStyle.nativeAttributedString(for: spans, dynamicTypeSize: dynamicTypeSize),
                     alignment: alignment ?? .leading)
        } else if let alignment {
            Text(swiftUIAttributed).multilineTextAlignment(alignment)
        } else {
            Text(swiftUIAttributed)
        }
    }

    private var swiftUIAttributed: AttributedString {
        #if os(macOS)
        SpanFormatting.swiftUIAttributedString(from: spans, pointSize: textStyle.pointSize)
        #else
        RichSpanText.attributed(spans)
        #endif
    }
}
