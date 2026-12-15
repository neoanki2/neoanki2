import NeoAnkiSharedUI
import SwiftUI
import Testing
#if canImport(AppKit)
import AppKit
#endif

@Test("Study footer padding is symmetric without a bottom safe area")
func studyFooterPaddingIsSymmetricWithoutSafeArea() {
    let insets = StudyFooterInsets(padding: 12, bottomSafeArea: 0)
    #expect(insets.top == 12 && insets.bottom == 12)
}

@Test("Study footer controls stay above the home indicator and centered in the panel")
func studyFooterPaddingBalancesTheHomeIndicator() {
    for safeArea: CGFloat in [6, 12, 20, 21, 34] {
        let insets = StudyFooterInsets(padding: 12, bottomSafeArea: safeArea)
        #expect(insets.bottom >= 0)
        // Gap above the controls equals the gap below them to the panel's edge.
        #expect(insets.top == insets.bottom + safeArea)
        #expect(insets.top >= 12)
    }
}

@Test("A keyboard beneath the study footer hides its material, so padding stays symmetric")
func studyFooterPaddingIgnoresKeyboard() {
    let insets = StudyFooterInsets(padding: 12, bottomSafeArea: 336, isCoveredByKeyboard: true)
    #expect(insets.top == 12 && insets.bottom == 12)
}

#if canImport(AppKit)
private struct FooterProbe: NSViewRepresentable {
    let name: String
    let height: CGFloat?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = NSUserInterfaceItemIdentifier(name)
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 300, height: height ?? proposal.height ?? 0)
    }
}

@MainActor
private func frame(of name: String, in host: NSView) throws -> CGRect {
    func find(_ view: NSView) -> NSView? {
        if view.identifier?.rawValue == name { return view }
        return view.subviews.lazy.compactMap(find).first
    }
    let view = try #require(find(host))
    return host.convert(view.bounds, from: view)
}

@Test("Study footer controls are vertically centered in the placed panel, with and without a bottom safe area")
@MainActor func studyFooterControlsAreCenteredInThePlacedPanel() throws {
    // Offscreen hosting only. The bottom safe-area padding stands in for the
    // iPhone home indicator, which the footer's material extends through.
    for safeArea: CGFloat in [0, 34] {
        let host = NSHostingView(rootView:
            AdaptiveStudyStage(layout: .focus) {
                FooterProbe(name: "stage", height: nil)
            } footer: {
                FooterProbe(name: "controls", height: 44)
                    .studyFooterVerticalPadding(12)
            }
            .safeAreaPadding(.bottom, safeArea)
        )
        host.frame = CGRect(x: 0, y: 0, width: 600, height: 500)
        host.layoutSubtreeIfNeeded()

        let stage = try frame(of: "stage", in: host)
        let controls = try frame(of: "controls", in: host)
        // NSHostingView is flipped: y grows downward to the window's bottom edge.
        #expect(host.isFlipped)
        let panelTop = stage.maxY
        let gapAbove = controls.minY - panelTop
        let gapBelow = host.bounds.height - controls.maxY
        #expect(controls.height == 44)
        // The divider (at most one point) sits between the stage and the panel.
        #expect(abs(gapAbove - gapBelow) <= 1.5, "above \(gapAbove), below \(gapBelow), safe area \(safeArea)")
        #expect(gapBelow >= safeArea + 0, "controls must not sit in the bottom safe area")
        #expect(gapAbove >= 12)
    }
}
#endif
