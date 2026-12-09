import NeoAnkiCore
import SwiftUI

/// Row-level import problems from one validation pass, shown by the Mac
/// import sheet and the iPhone/iPad import review. Nothing was imported.
public struct ImportIssueList: View {
    private let failure: ImportValidationFailure

    public init(failure: ImportValidationFailure) {
        self.failure = failure
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: SharedDesignSystem.compactSpacing) {
            Text(failure.summary)
                .font(.callout)
                .accessibilityIdentifier("importIssueSummary")
            ForEach(Array(failure.issues.enumerated()), id: \.offset) { _, issue in
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.location(issue))
                        .font(.caption.weight(.semibold))
                    Text(issue.reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("importRowIssue-\(issue.row)")
            }
            if failure.totalIssueCount > failure.issues.count {
                Text("\((failure.totalIssueCount - failure.issues.count).formatted()) more problems are not shown.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    static func location(_ issue: ImportRowIssue) -> String {
        if let field = issue.field { return "Row \(issue.row) · \(field)" }
        return "Row \(issue.row)"
    }
}
