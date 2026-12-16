import NeoAnkiCore
import SwiftUI

/// Scales a single native text prompt to the card stage's current bounds.
/// The stage is supplied by the study shell, so this recomputes on resize and
/// orientation changes while the footer remains outside the fitted region.
public struct StudyAreaFittedPrompt<Content: View>: View {
    @ScaledMetric(relativeTo: .largeTitle) private var referencePointSize = 100.0
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        GeometryReader { bounds in
            content
                .font(.system(size: Self.pointSize(referencePointSize: referencePointSize, bounds: bounds.size)))
                .lineLimit(1)
                .minimumScaleFactor(0.05)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .layoutPriority(1)
    }

    /// The prompt's starting size before single-line scaling: 78% of the
    /// stage's shorter side, adjusted by the user's text size.
    public static func pointSize(referencePointSize: CGFloat, bounds: CGSize) -> CGFloat {
        max(1, referencePointSize * min(bounds.width, bounds.height) * 0.78 / 100)
    }
}

/// Stable geometry for the five code-owned study compositions. Template data
/// chooses a preset and assigns ingredients; it cannot inject arbitrary layout.
public enum StudyStageGeometry {
    /// Media presets describe the template's preferred geometry, but optional
    /// media can be empty on an individual item. In that case, collapse the
    /// unused media region instead of reserving a blank column or hero area.
    public static func effectiveLayout(for template: Template, item: Item) -> CardLayoutID {
        guard template.layout == .mediaAside || template.layout == .mediaHero else {
            return template.layout
        }
        let hasResolvedMedia = SideContent.resolvedComponents(for: template, from: item)
            .contains { $0.region == .media }
        guard !hasResolvedMedia else { return template.layout }

        switch template.interaction {
        case .record, .audioSubmission, .choose, .arrange:
            return .actionStage
        case .reveal, .type, .cloze, .imageOcclusion:
            return .focus
        }
    }

    public static func mediaFraction(for layout: CardLayoutID, width: CGFloat) -> CGFloat {
        switch CardWireframeDescriptor.descriptor(for: layout).geometry {
        case let .mediaAside(compactWidth, compact, regular):
            width < compactWidth ? compact : regular
        case let .mediaHero(fraction):
            fraction
        case .focus, .split, .actionStage:
            0
        }
    }

    public static func usesVerticalSplit(for layout: CardLayoutID, width: CGFloat) -> Bool {
        switch CardWireframeDescriptor.descriptor(for: layout).geometry {
        case let .mediaAside(compactWidth, _, _), let .split(compactWidth):
            width < compactWidth
        case .focus, .mediaHero, .actionStage:
            true
        }
    }

    public static func accessibilityRegions(
        for layout: CardLayoutID,
        answerRevealed: Bool
    ) -> [ComponentRegion] {
        _ = answerRevealed
        return CardWireframeDescriptor.descriptor(for: layout).regionOrder
    }
}

/// The fixed vertical regions inside every active study template. The card
/// composition is the only flexible region; response, status, and evaluation
/// content always keeps its intrinsic height.
public struct StudyStageContent<Composition: View, Response: View>: View {
    private let spacing: CGFloat
    private let composition: Composition
    private let response: Response

    public init(
        spacing: CGFloat,
        @ViewBuilder composition: () -> Composition,
        @ViewBuilder response: () -> Response
    ) {
        self.spacing = spacing
        self.composition = composition()
        self.response = response()
    }

    public var body: some View {
        // A flexible composition must accept the viewport's height instead of
        // contributing its ideal height to the window's minimum content size.
        StudyRegionLayout(spacing: spacing) {
            GeometryReader { viewport in
                composition.frame(width: viewport.size.width, height: viewport.size.height)
                .clipped()
            }

            response
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
        }
    }
}

/// A fixed study surface whose stage receives only the space left after the
/// footer reserves its intrinsic height. Card templates own their internal
/// regions; this shell never scrolls, scales, or repositions their content.
public struct AdaptiveStudyStage<Stage: View, Footer: View>: View {
    private let layout: CardLayoutID
    private let stage: Stage
    private let footer: Footer
    private let showsFooter: Bool

    public init(
        layout: CardLayoutID,
        showsFooter: Bool = true,
        @ViewBuilder stage: () -> Stage,
        @ViewBuilder footer: () -> Footer
    ) {
        self.layout = layout
        self.showsFooter = showsFooter
        self.stage = stage()
        self.footer = footer()
    }

    public var body: some View {
        StudyRegionLayout(spacing: 0) {
            GeometryReader { viewport in
                stage.frame(width: viewport.size.width, height: viewport.size.height)
                    .clipped()
            }

            VStack(spacing: 0) {
                if showsFooter {
                    Divider()
                    footer
                        .fixedSize(horizontal: false, vertical: true)
                        // The footer's panel ends at the safe area; its
                        // material ignores safe-area edges by default, so it
                        // fills the home-indicator strip to the screen edge.
                        // See `StudyFooterInsets` for centering in that panel.
                        .background(.regularMaterial)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("studyFooter")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(layout.displayName) study layout")
    }
}

/// Vertical padding that centers a study footer's controls in its visible panel
/// without making the panel taller.
///
/// The footer's material reaches through the bottom safe area to the screen
/// edge, so on an iPhone the home-indicator strip is part of the visible panel.
/// Equal padding inside the safe area leaves the controls high. Shifting them
/// down by half of the visible strip makes the gap above equal the gap to the
/// screen edge while the panel keeps its compact height. A keyboard covers the
/// strip, so then there is nothing to balance and the padding stays even.
public struct StudyFooterInsets: Equatable, Sendable {
    public let top: CGFloat
    /// Negative when the controls extend into the visible strip.
    public let bottom: CGFloat

    public init(padding: CGFloat, visibleStrip: CGFloat) {
        let shift = max(0, visibleStrip) / 2
        top = padding + shift
        bottom = padding - shift
    }

    /// The height of the strip the footer's material shows below its safe-area
    /// edge. That is the window's bottom safe area when the footer rests on it.
    /// Anything taller beneath the footer (a docked keyboard or its shortcut
    /// bar) covers the strip, so nothing is visible to balance.
    public static func visibleStrip(distanceToWindowBottom distance: CGFloat, windowBottomSafeArea: CGFloat) -> CGFloat {
        guard distance > 0.5, distance <= windowBottomSafeArea + 0.5 else { return 0 }
        return distance
    }
}

/// The first child may consume only the space left by the second child. Using
/// an explicit allocation prevents oversized content from moving controls off
/// the bottom edge or increasing the enclosing window's minimum height.
private struct StudyRegionLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let fixed = subviews[1].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? fixed.width,
                      height: proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? fixed.height + spacing + 10)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let fixed = subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let fixedHeight = min(bounds.height, fixed.height)
        let flexibleHeight = max(0, bounds.height - fixedHeight - spacing)
        subviews[0].place(at: bounds.origin, anchor: .topLeading,
                         proposal: ProposedViewSize(width: bounds.width, height: flexibleHeight))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.maxY - fixedHeight), anchor: .topLeading,
                         proposal: ProposedViewSize(width: bounds.width, height: fixedHeight))
    }
}

public extension CardLayoutID {
    var displayName: String {
        switch self {
        case .focus: "Focus"
        case .split: "Split"
        case .mediaAside: "Media Aside"
        case .mediaHero: "Media Hero"
        case .actionStage: "Action Stage"
        }
    }

    var guidance: String {
        switch self {
        case .focus: "One clear question with a compact reveal."
        case .split: "Comparable question and answer regions."
        case .mediaAside: "Visual media beside supporting study content."
        case .mediaHero: "A single dominant visual with minimal text."
        case .actionStage: "A prompt organized around a learner action."
        }
    }
}
