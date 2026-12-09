import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI

/// Sync-backed attachment recovery available to any media surface.
public struct MediaRecoveryActions: Sendable {
    public var availability: @Sendable (Set<String>) async -> [String: SyncMediaAvailability]
    public var request: @Sendable (Set<String>) async -> SyncMediaRequestReport

    public init(
        availability: @escaping @Sendable (Set<String>) async -> [String: SyncMediaAvailability],
        request: @escaping @Sendable (Set<String>) async -> SyncMediaRequestReport
    ) {
        self.availability = availability
        self.request = request
    }

    public static let unavailable = MediaRecoveryActions(
        availability: { hashes in Dictionary(uniqueKeysWithValues: hashes.map { ($0, .syncUnavailable) }) },
        request: { SyncMediaRequestReport(unavailable: $0) }
    )
}

private struct MediaRecoveryKey: EnvironmentKey {
    static let defaultValue = MediaRecoveryActions.unavailable
}

public extension EnvironmentValues {
    var mediaRecovery: MediaRecoveryActions {
        get { self[MediaRecoveryKey.self] }
        set { self[MediaRecoveryKey.self] = newValue }
    }
}

/// Wording for an attachment that is not on this device.
public enum MissingMediaWording {
    public static func title(_ state: SyncMediaAvailability?, kind: MediaKind) -> String {
        let noun = noun(kind)
        return switch state {
        case .pendingDownload: "Downloading \(noun) from iCloud…"
        case .pendingUpload: "\(noun.capitalizedFirst) is waiting to upload"
        case .notQueued: "\(noun.capitalizedFirst) not downloaded yet"
        case .notInCloud: "\(noun.capitalizedFirst) isn’t in iCloud yet"
        case .syncUnavailable, nil: "\(noun.capitalizedFirst) missing on this device"
        }
    }

    public static func detail(_ state: SyncMediaAvailability?) -> String {
        switch state {
        case .pendingDownload: "It appears here automatically when the download finishes."
        case .pendingUpload: "This device is still sending the file to iCloud."
        case .notQueued: "Download it from iCloud to show it here."
        case .notInCloud: "Open the device that added it and choose Sync Now, then try again."
        case .syncUnavailable, nil: "Turn on iCloud sync to download it, or choose the file again in Edit Item."
        }
    }

    public static func actionTitle(_ state: SyncMediaAvailability?) -> String? {
        switch state {
        case .pendingDownload: "Retry Download"
        case .notQueued: "Download from iCloud"
        case .notInCloud: "Try Again"
        case .pendingUpload, .syncUnavailable, nil: nil
        }
    }

    public static func kindLabel(_ kind: MediaKind) -> String { noun(kind).capitalizedFirst }

    private static func noun(_ kind: MediaKind) -> String {
        switch kind {
        case .image: "image"
        case .gif: "GIF"
        case .audio: "audio"
        case .video: "video"
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Replaces "Media unavailable" while a file is absent. The surrounding view
/// keeps waiting for the file and swaps itself in once it is installed.
public struct MissingMediaPlaceholder: View {
    public enum Style: Sendable { case regular, compact }

    let reference: MediaRef
    let style: Style
    @Environment(\.mediaRecovery) private var recovery
    @State private var state: SyncMediaAvailability?
    @State private var isRequesting = false
    @State private var message: String?

    public init(reference: MediaRef, style: Style = .regular) {
        self.reference = reference
        self.style = style
    }

    public var body: some View {
        VStack(spacing: style == .compact ? 4 : 8) {
            HStack(spacing: 6) {
                if state == .pendingDownload || isRequesting {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: state == .notInCloud ? "icloud.slash" : "photo.badge.exclamationmark")
                        .foregroundStyle(.secondary)
                }
                Text(MissingMediaWording.title(state, kind: reference.kind))
                    .font(style == .compact ? .caption : .callout)
                    .foregroundStyle(.secondary)
            }
            if style == .regular {
                Text(message ?? MissingMediaWording.detail(state))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let action = MissingMediaWording.actionTitle(state) {
                Button(action) { Task { await requestFile() } }
                    .controlSize(style == .compact ? .small : .regular)
                    .disabled(isRequesting)
                    .accessibilityIdentifier("missing-media-request")
            }
        }
        .frame(maxWidth: .infinity, minHeight: style == .compact ? 44 : 80)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("missing-media-placeholder")
        .task(id: reference.assetHash) {
            message = nil
            state = await recovery.availability([reference.assetHash])[reference.assetHash]
        }
    }

    private func requestFile() async {
        guard !isRequesting else { return }
        isRequesting = true
        defer { isRequesting = false }
        let report = await recovery.request([reference.assetHash])
        state = report.availability(for: reference.assetHash) ?? state
        message = report.failureMessage
    }
}

/// Library-wide "Check Missing Media" screen shared by Mac and iOS settings.
public struct MissingMediaCheckView: View {
    @Bindable var model: MissingMediaCheckModel

    public init(model: MissingMediaCheckModel) {
        self.model = model
    }

    public var body: some View {
        List {
            Section {
                Text("Find attachments that cards use but this device doesn’t have, and ask iCloud for them again. Items and schedules are never changed.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button(model.phase == .idle ? "Check Library" : "Check Again", systemImage: "magnifyingglass") {
                    Task { await model.check() }
                }
                .disabled(isChecking)
                .accessibilityIdentifier("missing-media-check")
            }
            switch model.phase {
            case .idle:
                EmptyView()
            case let .checking(count):
                Section { ProgressView("Checked \(count.formatted()) items…") }
            case let .failed(message):
                Section { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            case .finished:
                results
            }
        }
        .navigationTitle("Missing Media")
    }

    @ViewBuilder
    private var results: some View {
        if model.entries.isEmpty {
            Section {
                Label(model.checkedFileCount == 0 ? "No items use attachments."
                      : "All \(model.checkedFileCount.formatted()) attachments are on this device.",
                      systemImage: "checkmark.circle")
                    .accessibilityIdentifier("missing-media-none")
            }
        } else {
            Section {
                Text(model.entries.count == 1 ? "1 attachment is missing."
                     : "\(model.entries.count.formatted()) attachments are missing.")
                    .font(.headline)
                if !model.requestableHashes.isEmpty {
                    Button("Download All from iCloud", systemImage: "icloud.and.arrow.down") {
                        Task { await model.requestAll() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isRequesting)
                    .accessibilityIdentifier("missing-media-request-all")
                }
                if let message = model.requestMessage, !message.isEmpty {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("Affected Items") {
                ForEach(model.entries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.itemTitle).font(.body)
                        Text("\(MissingMediaWording.kindLabel(entry.kind)) · \(MissingMediaWording.title(entry.availability, kind: entry.kind))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if entry.isRequestable {
                            Button(MissingMediaWording.actionTitle(entry.availability) ?? "Download") {
                                Task { await model.requestFile(hash: entry.assetHash) }
                            }
                            .controlSize(.small)
                            .disabled(model.isRequesting)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var isChecking: Bool {
        if case .checking = model.phase { return true }
        return false
    }
}
