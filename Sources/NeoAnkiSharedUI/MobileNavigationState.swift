import NeoAnkiApplication
import NeoAnkiFeatures
import Observation
import SwiftUI

/// How the iPhone and iPad shell presents its top-level sections.
public enum MobileShellLayout: Equatable, Sendable {
    /// A tab bar, used on iPhone and in compact iPad widths.
    case tabBar
    /// A sidebar beside the content, used in regular iPad widths.
    case sidebar

    public init(isPad: Bool, isRegularWidth: Bool) {
        self = isPad && isRegularWidth ? .sidebar : .tabBar
    }
}

/// Top-level selection and one navigation stack per section. Each section
/// keeps its own stack while another is selected, and a size-class or
/// orientation change only switches between tab bar and sidebar: the same
/// stacks stay mounted, so neither change pops a pushed screen.
@MainActor @Observable
public final class MobileNavigationState {
    private let library: LibraryFeatureModel
    private var paths: [AppSection: NavigationPath] = [:]
    public private(set) var layout: MobileShellLayout = .tabBar

    public init(library: LibraryFeatureModel) {
        self.library = library
    }

    /// The selected section. The library model owns it so deep links and
    /// "View Session Statistics" can select a section too.
    public var selection: AppSection {
        get { library.section }
        set { library.section = newValue }
    }

    public func path(for section: AppSection) -> NavigationPath {
        paths[section] ?? NavigationPath()
    }

    public func setPath(_ path: NavigationPath, for section: AppSection) {
        paths[section] = path
    }

    public func binding(for section: AppSection) -> Binding<NavigationPath> {
        Binding(get: { self.path(for: section) }, set: { self.setPath($0, for: section) })
    }

    /// Size-class and orientation changes arrive here as explicit input.
    public func updateLayout(isPad: Bool, isRegularWidth: Bool) {
        let layout = MobileShellLayout(isPad: isPad, isRegularWidth: isRegularWidth)
        if self.layout != layout { self.layout = layout }
    }
}
