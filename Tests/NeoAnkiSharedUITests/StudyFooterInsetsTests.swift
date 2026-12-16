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

@Test("Study footer is compact: 12 points above its controls and 12 above the bottom safe area")
@MainActor func studyFooterIsCompactAboveTheBottomSafeArea() throws {
    // Offscreen hosting only. The bottom safe-area padding stands in for the
    // iPhone home indicator (34), its absence (0), and a software keyboard
    // (336); the footer's material extends through it to the screen edge.
    // Regression: padding derived from the measured bottom inset grew the
    // panel by the keyboard's height and squeezed the prompt out of the stage.
    for safeArea: CGFloat in [0, 34, 336] {
        let host = NSHostingView(rootView:
            AdaptiveStudyStage(layout: .focus) {
                FooterProbe(name: "stage", height: nil)
            } footer: {
                FooterProbe(name: "controls", height: 44)
                    .padding(.vertical, 12)
            }
            .safeAreaPadding(.bottom, safeArea)
        )
        host.frame = CGRect(x: 0, y: 0, width: 600, height: 500)
        host.layoutSubtreeIfNeeded()

        let stage = try frame(of: "stage", in: host)
        let controls = try frame(of: "controls", in: host)
        // NSHostingView is flipped: y grows downward to the window's bottom edge.
        #expect(host.isFlipped)
        let safeAreaTop = host.bounds.height - safeArea
        let gapBelow = safeAreaTop - controls.maxY
        #expect(controls.height == 44)
        // Controls end exactly 12 points above the safe area, never inside it.
        #expect(gapBelow == 12, "below \(gapBelow), safe area \(safeArea)")
        // The divider (at most one point) sits between the stage and the panel.
        let gapAbove = controls.minY - stage.maxY
        #expect(gapAbove >= 12 && gapAbove <= 13, "above \(gapAbove), safe area \(safeArea)")
        // The panel's height does not grow with the safe area beneath it.
        #expect(abs((safeAreaTop - stage.maxY) - (44 + 24)) <= 1, "safe area \(safeArea)")
    }
}
#endif
