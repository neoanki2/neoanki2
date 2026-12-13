#if os(iOS)
import UIKit

/// The iPhone/iPad pasteboard for the shared copy actions in Sync settings and Sync Issues.
enum MobilePasteboard {
    @MainActor static func copyText(_ text: String) {
        UIPasteboard.general.string = text
    }
}
#endif
