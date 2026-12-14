#if os(iOS)
import NeoAnkiCore
import SwiftUI
import UIKit

/// The iPhone and iPad text editors' minimum height, scaled with Dynamic Type.
public struct MobileTextEditorHeight: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 96

    public init() {}

    public func body(content: Content) -> some View { content.frame(minHeight: height) }
}

/// The iPhone and iPad rich-text field: a native `UITextView` whose runs carry
/// the explicit span attributes from `SpanAttributes`, with ruby reading
/// editing in the edit menu. The Mac counterpart is `RichTextFieldEditor`.
public struct RichSpanTextEditor: UIViewRepresentable {
    @Binding var spans: [Span]

    public init(spans: Binding<[Span]>) { _spans = spans }

    public static func listCell(_ field: FieldDef, spans: Binding<[Span]>) -> AnyView {
        AnyView(VStack(alignment: .leading) {
            Text(field.name)
            RichSpanTextEditor(spans: spans)
                .modifier(MobileTextEditorHeight())
        })
    }

    public func makeCoordinator() -> Coordinator { Coordinator(spans: $spans) }
    public func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.adjustsFontForContentSizeCategory = true
        view.font = .preferredFont(forTextStyle: .body)
        view.backgroundColor = .secondarySystemGroupedBackground
        view.layer.cornerRadius = 10
        view.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        view.accessibilityLabel = "Rich text"
        view.attributedText = Self.attributed(spans)
        return view
    }
    public func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.updateBinding($spans)
        guard !context.coordinator.isPublishing else { return }
        if Self.spans(from: view.attributedText) != spans {
            context.coordinator.isPublishing = true
            defer { context.coordinator.isPublishing = false }
            view.attributedText = Self.attributed(spans)
        }
    }

    @MainActor
    public final class Coordinator: NSObject, UITextViewDelegate {
        @Binding var spans: [Span]
        var isPublishing = false
        init(spans: Binding<[Span]>) { _spans = spans }
        func updateBinding(_ value: Binding<[Span]>) { _spans = value }
        public func textViewDidChange(_ textView: UITextView) {
            guard !isPublishing else { return }
            isPublishing = true
            spans = RichSpanTextEditor.spans(from: textView.attributedText)
            isPublishing = false
        }

        public func textViewDidChangeSelection(_ textView: UITextView) {
            if textView.typingAttributes[RubyEditorRun.key] != nil {
                textView.typingAttributes.removeValue(forKey: RubyEditorRun.key)
            }
        }

        public func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let target = RubyEditorRun.target(in: textView.attributedText, selection: range) else { return nil }
            let title = target.annotation == nil ? "Add Reading" : "Edit Reading"
            let edit = UIAction(title: title, image: UIImage(systemName: "textformat")) { [weak self, weak textView] _ in
                guard let textView else { return }
                self?.showReadingEditor(title: title, target: target, in: textView)
            }
            var actions = suggestedActions + [edit]
            if target.annotation != nil {
                actions.append(UIAction(title: "Remove Reading", image: UIImage(systemName: "minus.circle")) {
                    [weak self, weak textView] _ in
                    guard let textView else { return }
                    self?.setReading(nil, target: target, in: textView)
                })
            }
            return UIMenu(children: actions)
        }

        private func showReadingEditor(title: String, target: RubyEditorRun.Target, in view: UITextView) {
            var responder: UIResponder? = view
            while let current = responder, !(current is UIViewController) { responder = current.next }
            guard let controller = responder as? UIViewController else { return }
            let alert = UIAlertController(title: title, message: target.base, preferredStyle: .alert)
            alert.addTextField { [weak alert] field in
                field.placeholder = "Reading"
                field.text = target.annotation?.reading
                field.addAction(UIAction { [weak alert, weak field] _ in
                    alert?.actions.first?.isEnabled = target.accepts(field?.text ?? "")
                }, for: .editingChanged)
            }
            let apply = UIAlertAction(title: "Apply", style: .default) { [weak self, weak alert, weak view] _ in
                guard let reading = alert?.textFields?.first?.text, let view else { return }
                self?.setReading(reading, target: target, in: view)
            }
            apply.isEnabled = target.annotation != nil
            alert.addAction(apply)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            controller.present(alert, animated: true)
        }

        private func setReading(_ reading: String?, target: RubyEditorRun.Target, in view: UITextView) {
            guard RubyEditorRun.target(in: view.attributedText, selection: target.range) == target else { return }
            let changed = NSMutableAttributedString(attributedString: view.attributedText)
            target.apply(reading, to: changed)
            replace(changed.attributedSubstring(from: target.range), in: target.range, view: view)
        }

        private func replace(_ value: NSAttributedString, in range: NSRange, view: UITextView) {
            guard range.location <= view.textStorage.length, range.length <= view.textStorage.length - range.location
            else { return }
            let before = view.textStorage.attributedSubstring(from: range)
            view.undoManager?.registerUndo(withTarget: self) { [weak view] target in
                MainActor.assumeIsolated {
                    guard let view else { return }
                    target.replace(before, in: range, view: view)
                }
            }
            view.undoManager?.setActionName("Change Reading")
            view.textStorage.replaceCharacters(in: range, with: value)
            view.typingAttributes.removeValue(forKey: RubyEditorRun.key)
            textViewDidChange(view)
        }
    }

    /// UIKit preserves custom run attributes while editing, so the shared
    /// `SpanAttributes` rules keep each run's semantics explicit instead of
    /// inferring them from RGB values or scaled point sizes.
    public static func attributed(_ spans: [Span], textStyle: UIFont.TextStyle = .body,
                           traits compatibleTraits: UITraitCollection? = nil) -> NSAttributedString {
        SpanAttributes.attributedString(from: spans, style: UIKitSpanStyle(textStyle: textStyle, traits: compatibleTraits))
    }

    public static func spans(from value: NSAttributedString) -> [Span] {
        SpanAttributes.spans(from: value)
    }
}
#endif
