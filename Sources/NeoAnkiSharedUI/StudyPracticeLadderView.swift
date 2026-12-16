import NeoAnkiFeatures
import SwiftUI

/// One track of an item's progression: its current stage first, then every
/// stage with a text state. Collapsible so a 36-track grid stays scannable.
public struct StudyPracticeTrackDisclosure: View {
    private let track: StudyPracticeLadder.Track
    @State private var isExpanded: Bool

    public init(track: StudyPracticeLadder.Track, initiallyExpanded: Bool) {
        self.track = track
        _isExpanded = State(initialValue: initiallyExpanded)
    }

    public var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(track.stages) { stage in
                    StudyPracticeStageRow(stage: stage)
                }
                if let completion = track.completion {
                    Text(completion)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 4)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(track.label)
                    .font(.subheadline.weight(.semibold))
                Text(track.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        .accessibilityIdentifier("practiceTrack")
    }
}

private struct StudyPracticeStageRow: View {
    let stage: StudyPracticeLadder.Stage

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(stage.label).monospacedDigit().frame(minWidth: 64, alignment: .leading)
                Text(stage.state).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(stage.label).monospacedDigit()
                Text(stage.state).foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

/// The **Progression** section of an item's detail: per Card Setup, each
/// track with its stages. Used inline on Mac; iOS lists the tracks as rows.
public struct StudyPracticeLadderView: View {
    private let ladder: StudyPracticeLadder

    public init(ladder: StudyPracticeLadder) {
        self.ladder = ladder
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Progression")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(ladder.setups) { setup in
                if ladder.setups.count > 1 {
                    Text(setup.name)
                        .font(.subheadline.weight(.medium))
                }
                ForEach(setup.tracks) { track in
                    StudyPracticeTrackDisclosure(track: track, initiallyExpanded: ladder.expandsTracksInitially)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("itemPracticeLadder")
    }
}
