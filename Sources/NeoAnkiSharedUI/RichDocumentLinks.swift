import Foundation
import NeoAnkiCore
import SwiftUI

/// What activating a rendered link does. Item links use the core
/// `InternalItemLink` form, `neoanki://item/<UUID>`.
public enum InternalItemLinkRoute: Equatable, Sendable {
    /// Open the item through the host's `internalItemLinkHandler`.
    case item(UUID)
    /// An app link the host can't open here does nothing, rather than
    /// asking the system to open NeoAnki's own scheme.
    case inert
    /// Any other link keeps the surrounding `openURL` behavior.
    case passThrough

    public static func route(for url: URL, hasHandler: Bool) -> InternalItemLinkRoute {
        guard url.scheme?.lowercased() == InternalItemLink.scheme else { return .passThrough }
        guard hasHandler, let link = InternalItemLink(url: url.absoluteString) else { return .inert }
        return .item(link.itemID)
    }
}

private struct InternalItemLinkHandlerKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (UUID) -> Void)? = nil
}

public extension EnvironmentValues {
    /// Opens an item named by a `neoanki://item/<UUID>` link, for example in
    /// a lesson preview. Nil leaves such links inert.
    var internalItemLinkHandler: (@MainActor @Sendable (UUID) -> Void)? {
        get { self[InternalItemLinkHandlerKey.self] }
        set { self[InternalItemLinkHandlerKey.self] = newValue }
    }
}

/// Routes item links to `internalItemLinkHandler`; other links use the
/// surrounding `openURL` action unchanged.
struct InternalItemLinkRouting: ViewModifier {
    @Environment(\.internalItemLinkHandler) private var handler
    @Environment(\.openURL) private var outer

    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            switch InternalItemLinkRoute.route(for: url, hasHandler: handler != nil) {
            case let .item(id):
                handler?(id)
                return .handled
            case .inert:
                return .handled
            case .passThrough:
                outer(url)
                return .handled
            }
        })
    }
}

extension View {
    func routingInternalItemLinks() -> some View {
        modifier(InternalItemLinkRouting())
    }
}
