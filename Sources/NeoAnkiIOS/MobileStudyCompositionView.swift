#if os(iOS)
import NeoAnkiCore
import NeoAnkiSharedUI
import SwiftUI

struct MobileStudyCompositionView: View {
    let template: Template
    let item: Item
    let mediaStore: MediaStore?
    let isAnswerRevealed: Bool
    var occlusionGroup: Int? = nil
    let clozeGroup: Int?
    var response: String? = nil
    var evaluation: AnswerEvaluation? = nil
    var inlineAnswer: String? = nil

    private var components: [ResolvedTemplateComponent] {
        VocabularySet.studyComponents(for: template, from: item, clozeGroup: clozeGroup)
    }

    private var effectiveLayout: CardLayoutID {
        StudyStageGeometry.effectiveLayout(for: template, item: item)
    }

    var body: some View {
        StudyAnswerReview(
            layout: effectiveLayout,
            components: components,
            isAnswerRevealed: isAnswerRevealed,
            response: response,
            evaluation: evaluation,
            inlineAnswer: inlineAnswer,
            mobileReading: true
        ) { component, hole in
            let content = MobileContentValueView(
                value: component.value,
                mediaStore: mediaStore,
                mediaBehavior: component.presentation.media,
                revealMode: component.presentation.reveal,
                isAnswerRevealed: isAnswerRevealed,
                isStudyContent: true,
                occlusionGroup: occlusionGroup,
                clozeGroup: clozeGroup,
                textStyle: hole == .question ? .title2 : hole == .instruction ? .caption1 : .body
            )
            if template.fitStudyArea && !isAnswerRevealed
                && hole == .question && component.purpose == .question,
               case .text = component.value {
                StudyAreaFittedPrompt { content }
            } else {
                content
            }
        }
        .modifier(MobileStudyContentSizing(
            fitsPrompt: template.fitStudyArea && !isAnswerRevealed
        ))
        .frame(maxWidth: 600)
    }
}

private struct MobileStudyContentSizing: ViewModifier {
    let fitsPrompt: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if fitsPrompt {
            content
        } else {
            content.cardWireframeIntrinsicSizing(referenceHeight: 240)
        }
    }
}
#endif
