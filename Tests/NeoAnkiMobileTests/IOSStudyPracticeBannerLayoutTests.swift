#if canImport(AppKit)
import AppKit
import Foundation
import NeoAnkiFeatures
import NeoAnkiSharedUI
import SwiftUI
import Testing

// The practice confirmation must never move a Type-answer card's prompt,
// answer field, or footer, including with the keyboard up. StudySessionView
// itself is iOS-only and needs an iOS Simulator to host, so this lays out the
// same composition it renders for a Type-answer card (AdaptiveStudyStage, a
// scrolling prompt and answer field, the compact 16/12-point footer, and the
// banner as `.overlay(alignment: .top)`) in an offscreen host on a 390×844
// phone with a 336-point keyboard inset. No window or desktop is involved.

private struct LayoutProbe: NSViewRepresentable {
    let name: String
    /// Nil fills the proposed height, to measure the view it backs.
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
@Suite struct IOSStudyPracticeBannerLayoutTests {
    static let phone = CGSize(width: 390, height: 844)
    static let keyboard: CGFloat = 336

    /// The Type-answer study card as StudySessionView composes it.
    private func studyScreen(feedback: StudyPracticeFeedback?) -> some View {
        AdaptiveStudyStage(layout: .focus, showsFooter: true) {
            ScrollView {
                VStack(spacing: 24) {
                    LayoutProbe(name: "prompt", height: 120)
                    TextField("Type your answer", text: .constant(""), axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 520)
                }
                .frame(maxWidth: 600)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                .padding(.vertical, 24)
            }
        } footer: {
            LayoutProbe(name: "footer", height: 44)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
        .overlay(alignment: .top) {
            StudyPracticeFeedbackBanner(feedback: feedback) { _ in }
                .background(LayoutProbe(name: "banner", height: nil))
        }
        // The keyboard takes the bottom of the screen; the stage keeps the rest.
        .padding(.bottom, Self.keyboard)
        .frame(width: Self.phone.width, height: Self.phone.height)
    }

    private struct Frames: Equatable {
        let prompt: CGRect
        let field: CGRect
        let footer: CGRect
        let banner: CGRect?
    }

    private func layOut(feedback: StudyPracticeFeedback?) throws -> Frames {
        let host = NSHostingView(rootView: studyScreen(feedback: feedback))
        host.frame = CGRect(origin: .zero, size: Self.phone)
        host.layoutSubtreeIfNeeded()
        // Top-left origin regardless of the host's own flipping.
        func frame(_ view: NSView) -> CGRect {
            var rect = host.convert(view.bounds, from: view)
            if !host.isFlipped { rect.origin.y = host.bounds.height - rect.maxY }
            return rect
        }
        func find(_ name: String, in view: NSView) -> NSView? {
            if view.identifier?.rawValue == name { return view }
            return view.subviews.lazy.compactMap { find(name, in: $0) }.first
        }
        func textField(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap(textField).first
        }
        return Frames(prompt: frame(try #require(find("prompt", in: host))),
                      field: frame(try #require(textField(host))),
                      footer: frame(try #require(find("footer", in: host))),
                      banner: find("banner", in: host).map(frame))
    }

    @Test func bannerLeavesPromptFieldAndFooterInPlaceAboveTheKeyboard() throws {
        let feedback = StudyPracticeFeedback(
            reviewLogID: UUID(),
            message: "C major · Right hand · 63 BPM unlocked. Available when the deck has a new-card slot.")
        let without = try layOut(feedback: nil)
        let with = try layOut(feedback: feedback)

        #expect(with.prompt == without.prompt)
        #expect(with.field == without.field)
        #expect(with.footer == without.footer)

        let keyboardTop = Self.phone.height - Self.keyboard
        for frame in [with.prompt, with.field, with.footer] {
            #expect(frame.minY >= 0)
            #expect(frame.maxY <= keyboardTop + 0.5)
            #expect(frame.height > 16)
        }
        // The footer keeps its compact padding: 44-point controls plus 12 above
        // and below, ending at the keyboard rather than growing by its height.
        #expect(abs(with.footer.maxY - (keyboardTop - 12)) <= 1)
        #expect(with.field.maxY <= with.footer.minY)

        // The banner sits in the top of the stage, clear of the answer field.
        let banner = try #require(with.banner)
        #expect(banner.height > 20)
        #expect(banner.minY >= 0 && banner.maxY <= with.field.minY)
        #expect(without.banner.map { $0.height <= 1 } ?? true)
    }
}
#endif
