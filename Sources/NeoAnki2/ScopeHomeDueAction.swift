import NeoAnkiCore

/// What the scope home offers under its due headline: the Study button when
/// there is something to study now, otherwise the time the next card returns —
/// never a disabled Study button.
enum ScopeHomeDueAction: Equatable {
    case study
    case nextDue

    init(summary: ScopeSummary, hasStandaloneLesson: Bool) {
        self = summary.hasDueCards || hasStandaloneLesson ? .study : .nextDue
    }

    var accessibilityIdentifier: String {
        switch self {
        case .study: "studyButton"
        case .nextDue: "scopeHomeNextDue"
        }
    }
}
