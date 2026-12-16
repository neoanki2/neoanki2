import NeoAnkiSharedUI
import SwiftUI
import Testing
#if canImport(AppKit)
import AppKit
#endif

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

@Test("The visible strip is the home indicator only when the footer rests on it")
func visibleStripIgnoresAKeyboardBeneathTheFooter() {
    // Footer on the home-indicator safe area (iPhone 34, iPad 20).
    #expect(StudyFooterInsets.visibleStrip(distanceToWindowBottom: 34, windowBottomSafeArea: 34) == 34)
    #expect(StudyFooterInsets.visibleStrip(distanceToWindowBottom: 20, windowBottomSafeArea: 20) == 20)
    // No bottom safe area (Mac, older iPhones, an iPad sheet).
    #expect(StudyFooterInsets.visibleStrip(distanceToWindowBottom: 0, windowBottomSafeArea: 0) == 0)
    // A docked keyboard or a hardware keyboard's shortcut bar covers the strip.
    #expect(StudyFooterInsets.visibleStrip(distanceToWindowBottom: 336, windowBottomSafeArea: 34) == 0)
    #expect(StudyFooterInsets.visibleStrip(distanceToWindowBottom: 69, windowBottomSafeArea: 20) == 0)
}

@Test("Study footer controls are centered in the visible panel, which keeps its compact height")
@MainActor func studyFooterIsCenteredAndCompact() throws {
    // Offscreen hosting only. The bottom safe-area padding stands in for no
    // safe area (0), the iPad (20) and iPhone (34) home indicator, and a
    // software keyboard (336); the footer's material extends through it.
    // Regression: padding derived from the measured bottom inset grew the
    // panel by the keyboard's height and squeezed the prompt out of the stage.
    for safeArea: CGFloat in [0, 20, 34, 336] {
        let strip = StudyFooterInsets.visibleStrip(distanceToWindowBottom: safeArea, windowBottomSafeArea: 34)
        let insets = StudyFooterInsets(padding: 12, visibleStrip: strip)
        let host = NSHostingView(rootView:
            AdaptiveStudyStage(layout: .focus) {
                FooterProbe(name: "stage", height: nil)
            } footer: {
                FooterProbe(name: "controls", height: 44)
                    .padding(.top, insets.top)
                    .padding(.bottom, insets.bottom)
            }
            .safeAreaPadding(.bottom, safeArea)
        )
        host.frame = CGRect(x: 0, y: 0, width: 600, height: 500)
        host.layoutSubtreeIfNeeded()

        let stage = try frame(of: "stage", in: host)
        let controls = try frame(of: "controls", in: host)
        // NSHostingView is flipped: y grows downward to the window's bottom edge.
        #expect(host.isFlipped)
        #expect(controls.height == 44)
        let safeAreaTop = host.bounds.height - safeArea
        // The divider (at most one point) sits between the stage and the panel.
        let gapAbove = controls.minY - stage.maxY
        if strip > 0 {
            // The gap above equals the gap to the screen edge, through the strip.
            let gapBelow = host.bounds.height - controls.maxY
            #expect(abs(gapAbove - gapBelow) <= 1, "above \(gapAbove), below \(gapBelow), safe area \(safeArea)")
        } else {
            // Nothing visible beneath (or a keyboard): an even 12 points.
            let gapBelow = safeAreaTop - controls.maxY
            #expect(gapBelow == 12, "below \(gapBelow), safe area \(safeArea)")
            #expect(gapAbove >= 12 && gapAbove <= 13, "above \(gapAbove), safe area \(safeArea)")
        }
        // The panel's height inside the safe area never grows.
        #expect(abs((safeAreaTop - stage.maxY) - (44 + 24)) <= 1, "safe area \(safeArea)")
    }
}
#endif
