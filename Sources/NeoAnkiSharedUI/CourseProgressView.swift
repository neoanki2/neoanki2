import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

/// Position in an ordered course and the new material it has introduced.
/// Kept apart from card counts: reading a lesson is not remembering a card.
package struct CourseProgressView: View {
    private let progress: CourseProgress

    package init(progress: CourseProgress) { self.progress = progress }

    package var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Course progress")
                .font(.body.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(Self.positionText(progress))
                .font(.subheadline)
            Text("\(progress.lessonsRead) of \(progress.lessonCount) lessons read · "
                 + "\(progress.introducedCards) of \(progress.courseCards) course cards introduced")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("scopeHomeCourseProgress")
    }

    package static func positionText(_ progress: CourseProgress) -> String {
        guard let next = progress.nextLesson else { return "Every lesson is read." }
        let place = "Unit \(next.unit), lesson \(next.lesson)"
        if progress.isOptional { return "\(place) is suggested next." }
        return progress.isLessonReady ? "\(place) is ready to read." : "\(place) is next, after today's new cards."
    }
}
