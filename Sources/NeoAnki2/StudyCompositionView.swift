import NeoAnkiCore
import NeoAnkiSharedUI
import SwiftUI

struct StudyCompositionView: View {
    let template: Template
    let item: Item
    let isAnswerRevealed: Bool
    let mediaStore: MediaStore?
    var occlusionGroup: Int? = nil
    let clozeGroup: Int?
    var response: String? = nil
    var evaluation: AnswerEvaluation? = nil
    var inlineAnswer: String? = nil
    var responseMode: ResponseMode? = nil
    /// Names fields for components whose presentation shows a label.
    var itemType: ItemType? = nil

    private var components: [ResolvedTemplateComponent] {
        TypedClozeStudyPresentation.components(
            for: template, item: item, clozeGroup: clozeGroup, isAnswerRevealed: isAnswerRevealed
        )
    }

    private var effectiveLayout: CardLayoutID {
        StudyStageGeometry.effectiveLayout(for: template, item: item)
    }

    private var keepsCenteredLayout: Bool {
        effectiveLayout == .focus && (responseMode ?? template.response) == .onYourOwn
    }

    var body: some View {
        StudyCardViewport(
            fitsMedia: fitsVisualPromptInViewport || (template.fitStudyArea && !isAnswerRevealed)
        ) {
            wireframe
        }
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, DesignSystem.Spacing.studyHorizontal)
        .padding(.vertical, DesignSystem.Spacing.lg)
    }

    private var fitsVisualPromptInViewport: Bool {
        let visible = CardWireframeDescriptor.descriptor(for: effectiveLayout)
            .renderedComponents(from: components, answerRevealed: isAnswerRevealed)
        // Occlusion needs its entire coordinate space on screen. An ordinary
        // image can share the scrolling reader with text at its natural size.
        if template.interaction == .imageOcclusion { return true }
        return !visible.isEmpty && visible.allSatisfy { rendered in
            switch rendered.component.value {
            case .imageOcclusion: true
            case let .media(ref): ref.kind != .audio
            default: false
            }
        }
    }

    private var wireframe: some View {
        StudyAnswerReview(
            layout: effectiveLayout,
            components: components,
            isAnswerRevealed: isAnswerRevealed,
            response: response,
            evaluation: evaluation,
            inlineAnswer: inlineAnswer,
            centersAnswer: keepsCenteredLayout
        ) { component, hole in
            let content = ContentValueView(
                value: component.value,
                presentation: component.presentation,
                isAnswerRevealed: isAnswerRevealed,
                mediaStore: mediaStore,
                isStudyContent: true,
                occlusionGroup: occlusionGroup,
                clozeGroup: clozeGroup,
                textStyle: .forStudyHole(hole),
                alignment: isAnswerRevealed && !keepsCenteredLayout
                    && (effectiveLayout == .focus || hole == .answer || hole == .context)
                    ? .leading : .center,
                label: ContentValueLabel.fieldName(for: component, in: template, itemType: itemType)
            )
            if shouldFitPrompt(component, hole: hole), case .text = component.value {
                StudyAreaFittedPrompt { content }
            } else {
                content
            }
        }
    }


    private func shouldFitPrompt(
        _ component: ResolvedTemplateComponent,
        hole: CardWireframeHole
    ) -> Bool {
        template.fitStudyArea && !isAnswerRevealed
            && hole == .question && component.purpose == .question
    }
}

/// An image-only prompt fits in the viewport. A mixed card has to keep its
/// text at full height so the reader can scroll past the available space.
struct StudyCardViewport<Card: View>: View {
    let fitsMedia: Bool
    @ViewBuilder let card: Card

    var body: some View {
        if fitsMedia {
            card
        } else {
            ViewThatFits(in: .vertical) {
                card
                    .cardWireframeIntrinsicSizing()
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    card.cardWireframeIntrinsicSizing()
                }
            }
        }
    }
}
