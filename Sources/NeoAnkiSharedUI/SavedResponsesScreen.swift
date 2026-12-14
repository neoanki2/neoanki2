import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI

/// Each shell's wording and row layout for the saved spoken responses list.
public struct SavedResponsesPresentation: Equatable, Sendable {
    public enum RowLayout: Equatable, Sendable {
        /// One line: play button, title and date, duration, and an actions menu.
        /// The storage note appears once, in the navigation subtitle.
        case compact
        /// Title, date and duration, the storage note, then full-size buttons.
        case stacked
    }

    public var title: String
    public var loadingTitle: String
    public var failureTitle: String
    public var emptyTitle: String
    public var emptyDescription: String
    /// Where the recordings are kept; never synced.
    public var storageNote: String
    public var deleteConfirmationTitle: String
    public var deleteActionTitle: String
    public var deleteMessage: String
    public var playbackFailureTitle: String
    public var rowLayout: RowLayout
    /// A toolbar Refresh button in addition to pull-to-refresh.
    public var showsRefreshButton: Bool

    public static let mac = SavedResponsesPresentation(
        title: "Recordings",
        loadingTitle: "Loading recordings…",
        failureTitle: "Could Not Load Recordings",
        emptyTitle: "No Recordings Yet",
        emptyDescription: "Spoken responses you save while studying will appear here.",
        storageNote: "Stored only on this Mac",
        deleteConfirmationTitle: "Delete this recording?",
        deleteActionTitle: "Delete Recording",
        deleteMessage: "The recording will be permanently removed. The source card will remain suspended.",
        playbackFailureTitle: "Could Not Play Recording",
        rowLayout: .compact,
        showsRefreshButton: true
    )

    public static let mobile = SavedResponsesPresentation(
        title: "Saved Responses",
        loadingTitle: "Loading saved responses…",
        failureTitle: "Could Not Load Responses",
        emptyTitle: "No Saved Responses",
        emptyDescription: "Audio Submission responses you save while studying will appear here.",
        storageNote: "Saved locally · Not synced",
        deleteConfirmationTitle: "Delete this saved response?",
        deleteActionTitle: "Delete Response",
        deleteMessage: "The recording will be permanently removed. Its card will remain suspended.",
        playbackFailureTitle: "Could Not Play Response",
        rowLayout: .stacked,
        showsRefreshButton: false
    )

    /// The compact layout's navigation subtitle: the count once loaded, then
    /// the storage note.
    public func subtitle(responseCount: Int?) -> String {
        guard let count = responseCount else { return storageNote }
        return "\(count) \(count == 1 ? "recording" : "recordings") · \(storageNote)"
    }

    public static func sourceTitle(_ response: StudyResponse) -> String {
        response.sourceTitle.isEmpty ? "Untitled source" : response.sourceTitle
    }
}

/// Saved spoken responses for both shells: one feature model and player, with
/// each shell's wording and row layout from `SavedResponsesPresentation`.
public struct SavedResponsesScreen: View {
    @State private var model: SavedResponsesFeatureModel
    @State private var player = SavedResponsePlayer()
    @State private var responseToDelete: StudyResponse?
    private let presentation: SavedResponsesPresentation

    public init(model: SavedResponsesFeatureModel, presentation: SavedResponsesPresentation) {
        _model = State(initialValue: model)
        self.presentation = presentation
    }

    public var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(presentation.title)
            #if os(macOS)
            .navigationSubtitle(presentation.rowLayout == .compact ? subtitle : "")
            #else
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                if presentation.showsRefreshButton {
                    ToolbarItem(placement: .automatic) {
                        Button("Refresh", systemImage: "arrow.clockwise") {
                            Task { await model.reload() }
                        }
                        .disabled(model.loadState == .loading)
                        .help("Reload recordings")
                        .accessibilityIdentifier("refreshRecordings")
                    }
                }
            }
            .task { await model.load() }
            .onDisappear { player.stop() }
            .confirmationDialog(
                presentation.deleteConfirmationTitle,
                isPresented: Binding(
                    get: { responseToDelete != nil },
                    set: { if !$0 { responseToDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button(presentation.deleteActionTitle, role: .destructive) {
                    guard let response = responseToDelete else { return }
                    player.stop()
                    Task { await model.delete(response) }
                    responseToDelete = nil
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(presentation.deleteMessage)
            }
            .alert(presentation.playbackFailureTitle, isPresented: Binding(
                get: { player.errorMessage != nil },
                set: { if !$0 { player.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(player.errorMessage ?? "The recording could not be played.")
            }
    }

    @ViewBuilder
    private var content: some View {
        switch model.loadState {
        case .loading:
            ProgressView(presentation.loadingTitle)
        case let .failed(error):
            ContentUnavailableView {
                Label(presentation.failureTitle, systemImage: "exclamationmark.triangle")
            } description: {
                Text(error.message)
            } actions: {
                Button("Try Again") { Task { await model.load() } }
                    .buttonStyle(.borderedProminent)
                    #if os(iOS)
                    .neoAnkiMobilePrimaryActionTint()
                    .controlSize(.large)
                    #endif
            }
        case .ready where model.responses.isEmpty:
            ContentUnavailableView(
                presentation.emptyTitle,
                systemImage: "waveform",
                description: Text(presentation.emptyDescription)
            )
        case .ready:
            List(model.responses) { response in
                switch presentation.rowLayout {
                case .compact: compactRow(response)
                case .stacked: stackedRow(response)
                }
            }
            #if os(macOS)
            .listStyle(.inset)
            #endif
            .refreshable { await model.reload() }
        }
    }

    private var subtitle: String {
        presentation.subtitle(responseCount: model.loadState == .ready ? model.responses.count : nil)
    }

    private func isPlaying(_ response: StudyResponse) -> Bool { player.playingID == response.id }

    private func playbackLabel(_ response: StudyResponse) -> AudioPlaybackLabel {
        AudioPlaybackLabel(isPlaying: isPlaying(response), activeAction: .stop,
                           playTitle: "Play Recording", activeTitle: "Stop Recording")
    }

    private func compactRow(_ response: StudyResponse) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Button {
                play(response)
            } label: {
                playbackLabel(response)
                    .labelStyle(.iconOnly)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isPlaying(response) ? "Stop recording" : "Play recording")
            .accessibilityHint("Plays the spoken response")
            .help(isPlaying(response) ? "Stop" : "Play")

            VStack(alignment: .leading, spacing: 4) {
                Text(SavedResponsesPresentation.sourceTitle(response))
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(response.submittedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text(ResponseDurationText.text(milliseconds: response.durationMilliseconds))
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            if model.deletingIDs.contains(response.id) {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 28, height: 28)
                    .accessibilityLabel("Deleting recording")
            } else {
                Menu {
                    Button(presentation.deleteActionTitle, systemImage: "trash", role: .destructive) {
                        responseToDelete = response
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                #endif
                .fixedSize()
                .accessibilityLabel("More actions for recording")
                .help("More actions")
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }

    private func stackedRow(_ response: StudyResponse) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(SavedResponsesPresentation.sourceTitle(response))
                .font(.headline)
            Text("\(response.submittedAt.formatted(date: .abbreviated, time: .shortened)) · \(ResponseDurationText.text(milliseconds: response.durationMilliseconds))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(presentation.storageNote)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button {
                    play(response)
                } label: {
                    playbackLabel(response)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                Spacer()
                Button(role: .destructive) {
                    responseToDelete = response
                } label: { Label("Delete", systemImage: "trash").frame(minHeight: 44) }
                .buttonStyle(.borderless)
                .disabled(model.deletingIDs.contains(response.id))
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    private func play(_ response: StudyResponse) {
        Task { await player.toggle(id: response.id) { try await model.audioData(for: response) } }
    }
}
