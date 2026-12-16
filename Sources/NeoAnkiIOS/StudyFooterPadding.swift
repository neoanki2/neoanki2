import NeoAnkiSharedUI
import SwiftUI

#if os(iOS)
import UIKit

extension View {
    /// Pads the study footer's controls so they sit vertically centered in the
    /// visible panel, including the home-indicator strip its material fills,
    /// while the panel keeps the compact height `padding` gives it.
    func studyFooterVerticalPadding(_ padding: CGFloat) -> some View {
        modifier(StudyFooterVerticalPadding(padding: padding))
    }
}

/// Measures the strip from window geometry, never from SwiftUI safe-area
/// insets: those include a docked keyboard (1.0.388 grew the panel by its
/// height). The window's own safe area excludes the keyboard, and the panel's
/// bottom edge stays put as its padding changes, so this cannot feed back.
private struct StudyFooterVerticalPadding: ViewModifier {
    let padding: CGFloat
    @State private var panelBottom: CGFloat?
    @State private var window: StudyFooterWindowMetrics?

    func body(content: Content) -> some View {
        let strip: CGFloat = if let panelBottom, let window {
            StudyFooterInsets.visibleStrip(
                distanceToWindowBottom: window.height - panelBottom,
                windowBottomSafeArea: window.bottomSafeArea
            )
        } else {
            0
        }
        let insets = StudyFooterInsets(padding: padding, visibleStrip: strip)
        content
            .padding(.top, insets.top)
            .padding(.bottom, insets.bottom)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { panelBottom = $0 }
            .background { StudyFooterWindowProbe { window = $0 } }
    }
}

struct StudyFooterWindowMetrics: Equatable {
    let height: CGFloat
    let bottomSafeArea: CGFloat
}

/// Reports the hosting window's height and bottom safe area (the home
/// indicator; UIKit keeps the keyboard out of a window's safe area).
private struct StudyFooterWindowProbe: UIViewRepresentable {
    let report: (StudyFooterWindowMetrics) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.report = report
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.report = report
        view.reportIfChanged()
    }

    final class ProbeView: UIView {
        var report: ((StudyFooterWindowMetrics) -> Void)?
        private var reported: StudyFooterWindowMetrics?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            reportIfChanged()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            reportIfChanged()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            reportIfChanged()
        }

        func reportIfChanged() {
            guard let window else { return }
            let metrics = StudyFooterWindowMetrics(
                height: window.bounds.height, bottomSafeArea: window.safeAreaInsets.bottom
            )
            guard metrics != reported else { return }
            reported = metrics
            // Not during the SwiftUI update that called this.
            DispatchQueue.main.async { [weak self] in self?.report?(metrics) }
        }
    }
}
#endif
