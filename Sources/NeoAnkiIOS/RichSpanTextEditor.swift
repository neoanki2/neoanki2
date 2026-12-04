#if os(iOS)
import NeoAnkiCore
import NeoAnkiSharedUI
import SwiftUI
import UIKit

struct MobileTextEditorHeight: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 96

    func body(content: Content) -> some View { content.frame(minHeight: height) }
}

struct RichSpanTextEditor: UIViewRepresentable {
    @Binding var spans: [Span]
    private static let spanColorKey = NSAttributedString.Key("NeoAnki.span.textColor")
    private static let spanSizeKey = NSAttributedString.Key("NeoAnki.span.textSize")
    private static let codeKey = NSAttributedString.Key("NeoAnki.span.code")

    static func listCell(_ field: FieldDef, spans: Binding<[Span]>) -> AnyView {
        AnyView(VStack(alignment: .leading) {
            Text(field.name)
            RichSpanTextEditor(spans: spans)
                .modifier(MobileTextEditorHeight())
        })
    }

    func makeCoordinator() -> Coordinator { Coordinator(spans: $spans) }
    func makeUIView(context: Context) -> UITextView {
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
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.updateBinding($spans)
        guard !context.coordinator.isPublishing else { return }
        if Self.spans(from: view.attributedText) != spans {
            context.coordinator.isPublishing = true
            defer { context.coordinator.isPublishing = false }
            view.attributedText = Self.attributed(spans)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        @Binding var spans: [Span]
        var isPublishing = false
        init(spans: Binding<[Span]>) { _spans = spans }
        func updateBinding(_ value: Binding<[Span]>) { _spans = value }
        func textViewDidChange(_ textView: UITextView) {
            guard !isPublishing else { return }
            isPublishing = true
            spans = RichSpanTextEditor.spans(from: textView.attributedText)
            isPublishing = false
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            if textView.typingAttributes[RubyEditorRun.key] != nil {
                textView.typingAttributes.removeValue(forKey: RubyEditorRun.key)
            }
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let target = RubyEditorRun.target(in: textView.attributedText, selection: range,
                                                   spans: RichSpanTextEditor.spans) else { return nil }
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
            guard RubyEditorRun.target(in: view.attributedText, selection: target.range,
                                       spans: RichSpanTextEditor.spans) == target else { return }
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

    static func attributed(_ spans: [Span], textStyle: UIFont.TextStyle = .body,
                           traits compatibleTraits: UITraitCollection? = nil) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for span in spans {
            var traits: UIFontDescriptor.SymbolicTraits = []
            if span.styles.contains(.bold) { traits.insert(.traitBold) }
            if span.styles.contains(.italic) { traits.insert(.traitItalic) }
            let base = UIFont.preferredFont(
                forTextStyle: span.textSize == .large ? .title3 : span.textSize == .small ? .footnote : textStyle,
                compatibleWith: compatibleTraits
            )
            let descriptor = span.styles.contains(.code)
                ? base.fontDescriptor.withDesign(.monospaced) ?? base.fontDescriptor
                : base.fontDescriptor
            let font = descriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: 0) } ?? base
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color(span.textColor)]
            // UIKit preserves custom run attributes while editing. Keep the
            // portable semantics instead of trying to infer them from RGB or
            // scaled point sizes when rebuilding persisted spans.
            if let value = span.textColor { attributes[spanColorKey] = value.rawValue }
            if let value = span.textSize { attributes[spanSizeKey] = value.rawValue }
            if let ruby = span.ruby { attributes[RubyEditorRun.key] = RubyEditorRun(base: span.text, annotation: ruby) }
            if let language = span.language { attributes[RubyEditorRun.languageKey] = language }
            if span.styles.contains(.code) {
                attributes[codeKey] = true
                attributes[.backgroundColor] = UIColor.tertiarySystemFill
            }
            if span.styles.contains(.underline) { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if span.styles.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if span.styles.contains(.highlight) { attributes[.backgroundColor] = UIColor.systemYellow.withAlphaComponent(0.3) }
            if span.styles.contains(.superscript) { attributes[.baselineOffset] = 5 }
            if span.styles.contains(.subscriptText) { attributes[.baselineOffset] = -3 }
            if let link = span.link, RichTextValidation.isValidLink(link), let url = URL(string: link) {
                attributes[.link] = url
                if span.textColor == nil { attributes[.foregroundColor] = UIColor.link }
            }
            result.append(NSAttributedString(string: span.text, attributes: attributes))
        }
        return result
    }

    static func spans(from value: NSAttributedString) -> [Span] {
        guard value.length > 0 else { return [] }
        var output: [Span] = []
        value.enumerateAttributes(in: NSRange(location: 0, length: value.length)) { attributes, range, _ in
            let text = (value.string as NSString).substring(with: range)
            var styles: Set<Span.Style> = []
            if let font = attributes[.font] as? UIFont {
                let traits = font.fontDescriptor.symbolicTraits
                if traits.contains(.traitBold) { styles.insert(.bold) }
                if traits.contains(.traitItalic) { styles.insert(.italic) }
            }
            if let value = attributes[.underlineStyle] as? NSNumber, value.intValue != 0 { styles.insert(.underline) }
            if let value = attributes[.strikethroughStyle] as? NSNumber, value.intValue != 0 { styles.insert(.strikethrough) }
            let isCode = (attributes[codeKey] as? NSNumber)?.boolValue == true
            if isCode { styles.insert(.code) }
            else if attributes[.backgroundColor] != nil { styles.insert(.highlight) }
            if let offset = attributes[.baselineOffset] as? NSNumber {
                if offset.doubleValue > 0 { styles.insert(.superscript) }
                if offset.doubleValue < 0 { styles.insert(.subscriptText) }
            }
            let link = (attributes[.link] as? URL)?.absoluteString ?? attributes[.link] as? String
            let textColor = (attributes[spanColorKey] as? String).flatMap(Span.TextColor.init(rawValue:))
            let textSize = (attributes[spanSizeKey] as? String).flatMap(Span.TextSize.init(rawValue:))
            let span = Span(text, styles: styles, textColor: textColor, textSize: textSize, link: link,
                            ruby: (attributes[RubyEditorRun.key] as? RubyEditorRun)?.reading(for: text),
                            language: attributes[RubyEditorRun.languageKey] as? String)
            if let last = output.last, last.canMerge(with: span) {
                output[output.count - 1].text += text
            } else { output.append(span) }
        }
        return output
    }

    private static func color(_ value: Span.TextColor?) -> UIColor {
        switch value {
        case .red: .systemRed; case .orange: .systemOrange; case .yellow: .systemYellow
        case .green: .systemGreen; case .mint: .systemMint; case .teal: .systemTeal
        case .cyan: .systemCyan; case .blue: .systemBlue; case .indigo: .systemIndigo
        case .purple: .systemPurple; case .pink: .systemPink; case .brown: .systemBrown
        case .gray: .systemGray; case nil: .label
        }
    }
}
#endif
