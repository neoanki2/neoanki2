import Foundation
import NeoAnkiCore

/// One token per native editor range. Adjacent equal readings remain distinct.
/// Both native editors (AppKit and UIKit) store ruby and language on runs
/// with these keys; `SpanAttributes` reads them back into spans.
public final class RubyEditorRun: NSObject {
    public static let key = NSAttributedString.Key("NeoAnki.span.ruby")
    public static let languageKey = NSAttributedString.Key("NeoAnki.span.language")

    public let base: String
    public let annotation: RubyAnnotation

    public init(base: String, annotation: RubyAnnotation) {
        self.base = base
        self.annotation = annotation
    }

    public func reading(for text: String) -> RubyAnnotation? {
        text == base ? annotation : nil
    }

    public struct Target: Equatable, Sendable {
        public let range: NSRange
        public let base: String
        public let annotation: RubyAnnotation?

        public func accepts(_ reading: String) -> Bool {
            RubyAnnotation(reading: reading.trimmingCharacters(in: .whitespaces))
                .isValid(for: base)
        }

        public func apply(_ reading: String?, to storage: NSMutableAttributedString) {
            if let reading {
                let trimmed = reading.trimmingCharacters(in: .whitespaces)
                guard accepts(trimmed) else { return }
                let run = RubyEditorRun(base: base, annotation: RubyAnnotation(reading: trimmed))
                storage.addAttribute(RubyEditorRun.key, value: run, range: range)
            } else {
                storage.removeAttribute(RubyEditorRun.key, range: range)
            }
        }
    }

    public static func target(
        in value: NSAttributedString,
        selection: NSRange,
        spans: (NSAttributedString) -> [Span] = SpanAttributes.spans(from:)
    ) -> Target? {
        guard selection.location <= value.length, selection.length <= value.length - selection.location,
              Range(selection, in: value.string) != nil else { return nil }

        var matches: [Target] = []
        value.enumerateAttribute(key, in: NSRange(location: 0, length: value.length)) { attribute, range, _ in
            guard let run = attribute as? RubyEditorRun,
                  value.attributedSubstring(from: range).string == run.base else { return }
            let overlaps = selection.length == 0
                ? NSLocationInRange(selection.location, range)
                : NSIntersectionRange(selection, range).length > 0
            if overlaps {
                matches.append(Target(range: range, base: run.base, annotation: run.annotation))
            }
        }
        if let match = matches.first {
            return matches.count == 1 && NSUnionRange(selection, match.range) == match.range ? match : nil
        }
        guard selection.length > 0 else { return nil }
        let selected = value.attributedSubstring(from: selection)
        guard spans(selected).count == 1, RubyAnnotation(reading: "a").isValid(for: selected.string) else { return nil }
        return Target(range: selection, base: selected.string, annotation: nil)
    }

    public static func expandedFormattingRange(_ selection: NSRange, in value: NSAttributedString) -> NSRange {
        var result = selection
        value.enumerateAttribute(key, in: NSRange(location: 0, length: value.length)) { attribute, range, _ in
            if attribute != nil && NSIntersectionRange(selection, range).length > 0 {
                result = NSUnionRange(result, range)
            }
        }
        return result
    }

    /// Compare storage without the per-run token identity used by native text systems.
    public static func equivalent(_ left: NSAttributedString, _ right: NSAttributedString) -> Bool {
        guard left.string == right.string else { return false }
        if left.isEqual(to: right) { return true }

        func canonical(_ value: NSAttributedString) -> NSAttributedString {
            let copy = NSMutableAttributedString(attributedString: value)
            value.enumerateAttribute(key, in: NSRange(location: 0, length: value.length)) { attribute, range, _ in
                if let run = attribute as? RubyEditorRun {
                    copy.addAttribute(key, value: run.annotation.reading as NSString, range: range)
                }
            }
            return copy
        }
        return canonical(left).isEqual(to: canonical(right))
    }
}
