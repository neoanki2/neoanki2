import Foundation
import NeoAnkiCore
import NeoAnkiTextEditing
import SwiftUI

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// The semantic size of rendered field text. Each platform resolves it to its
/// native text style, so Dynamic Type and the Mac text-size setting apply.
public enum ContentTextStyle: Sendable, Equatable {
    case caption
    case body
    case title2
    case title1
    case largeTitle

    public var font: Font {
        switch self {
        case .caption: .caption
        case .body: .body
        case .title2: .title2
        case .title1: .title
        case .largeTitle: .largeTitle
        }
    }

    #if canImport(AppKit)
    public var pointSize: CGFloat {
        switch self {
        case .caption: NSFont.preferredFont(forTextStyle: .caption1).pointSize
        case .body: AppKitSpanStyle.defaultPointSize
        case .title2: NSFont.preferredFont(forTextStyle: .title2).pointSize
        case .title1: NSFont.preferredFont(forTextStyle: .title1).pointSize
        case .largeTitle: NSFont.preferredFont(forTextStyle: .largeTitle).pointSize
        }
    }
    #else
    public var uiTextStyle: UIFont.TextStyle {
        switch self {
        case .caption: .caption1
        case .body: .body
        case .title2: .title2
        case .title1: .title1
        case .largeTitle: .largeTitle
        }
    }
    #endif

    /// Rich spans as a native attributed string at this style, for layout that
    /// SwiftUI text cannot do, such as ruby. The Mac resolves its own text size;
    /// iOS resolves the same system text role and Dynamic Type size as the
    /// surrounding SwiftUI card.
    @MainActor
    public func nativeAttributedString(for spans: [Span], dynamicTypeSize: DynamicTypeSize) -> NSAttributedString {
        #if canImport(AppKit)
        SpanFormatting.attributedString(from: spans, pointSize: pointSize)
        #else
        RichSpanTextEditor.attributed(
            spans, textStyle: uiTextStyle,
            traits: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        )
        #endif
    }
}
