import Foundation
import NeoAnkiCore

public enum SyncStatus: Sendable, Equatable {
    case offline
    case waitingForCloud(retryAt: Date)
    case syncing
    case current(lastSync: Date?)
    case reconcilingCardUpdates(pendingUploads: Int, pendingIncoming: Int, retryAt: Date?)
    case accountUnavailable
    case needsAttention(issueCount: Int)
}

public enum SyncIssueKind: String, Codable, Sendable {
    case itemConflict
    case deckConflict
    case itemTypeConflict
    case deleteVersusEdit
    case invalidRemoteChange
    case mediaFailure
}

/// Learner-facing cause of an operational failure. Persisted as a string so
/// older and newer releases can read each other's sync metadata.
public enum SyncIssueCause: String, Codable, Sendable, Equatable {
    case storageFull
    case invalidData
    case newerFormat
    case missingDependency
    case unknown
}

public struct SyncIssue: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let kind: SyncIssueKind
    public let resourceID: String
    /// Plain-language summary. Releases before technical details existed stored
    /// raw error text here; `SyncIssuePresentation` recognizes that form.
    public let summary: String
    public let createdAt: Date
    public let conflictCopy: SyncConflictCopy?
    /// Troubleshooting text, such as the underlying error description.
    public let detail: String?
    public let cause: SyncIssueCause?

    public init(
        id: UUID = UUID(),
        kind: SyncIssueKind,
        resourceID: String,
        summary: String,
        createdAt: Date = .now,
        conflictCopy: SyncConflictCopy? = nil,
        detail: String? = nil,
        cause: SyncIssueCause? = nil
    ) {
        self.id = id
        self.kind = kind
        self.resourceID = resourceID
        self.summary = summary
        self.createdAt = createdAt
        self.conflictCopy = conflictCopy
        self.detail = detail
        self.cause = cause
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, resourceID, summary, createdAt, conflictCopy, detail, cause
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decode(SyncIssueKind.self, forKey: .kind)
        resourceID = try container.decode(String.self, forKey: .resourceID)
        summary = try container.decode(String.self, forKey: .summary)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        conflictCopy = try container.decodeIfPresent(SyncConflictCopy.self, forKey: .conflictCopy)
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
        // An unknown future cause must not make the whole metadata unreadable.
        cause = (try? container.decodeIfPresent(String.self, forKey: .cause)).flatMap { SyncIssueCause(rawValue: $0) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(resourceID, forKey: .resourceID)
        try container.encode(summary, forKey: .summary)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(conflictCopy, forKey: .conflictCopy)
        try container.encodeIfPresent(detail, forKey: .detail)
        try container.encodeIfPresent(cause, forKey: .cause)
    }
}

/// Attachment transfers still queued on this device.
public struct SyncMediaProgress: Sendable, Equatable {
    public var pendingDownloads: Int
    public var pendingUploads: Int

    public init(pendingDownloads: Int = 0, pendingUploads: Int = 0) {
        self.pendingDownloads = pendingDownloads
        self.pendingUploads = pendingUploads
    }

    public static let none = SyncMediaProgress()
    public var isEmpty: Bool { pendingDownloads == 0 && pendingUploads == 0 }
}

/// Why a referenced attachment file is not on this device.
public enum SyncMediaAvailability: Sendable, Equatable {
    /// Sync is off or cannot transfer attachments in this build.
    case syncUnavailable
    /// The file is queued in this device's download inbox.
    case pendingDownload
    /// The file is queued for upload from this device.
    case pendingUpload
    /// Sync is on but nothing is queued; it can be requested from iCloud.
    case notQueued
    /// A request found no copy in iCloud.
    case notInCloud
}

/// Result of asking iCloud for specific attachment files again.
public struct SyncMediaRequestReport: Sendable, Equatable {
    /// Hashes now queued for download (including ones that already were).
    public var queued: Set<String>
    /// Hashes with no file in iCloud.
    public var notInCloud: Set<String>
    /// Hashes that could not be checked; see `failureMessage`.
    public var unavailable: Set<String>
    public var failureMessage: String?

    public init(queued: Set<String> = [], notInCloud: Set<String> = [], unavailable: Set<String> = [],
                failureMessage: String? = nil) {
        self.queued = queued
        self.notInCloud = notInCloud
        self.unavailable = unavailable
        self.failureMessage = failureMessage
    }

    public func availability(for hash: String) -> SyncMediaAvailability? {
        if queued.contains(hash) { return .pendingDownload }
        if notInCloud.contains(hash) { return .notInCloud }
        if unavailable.contains(hash) { return failureMessage == nil ? .syncUnavailable : .notQueued }
        return nil
    }
}

public struct SyncConflictCopy: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let resourceKind: String
    public let originalResourceID: String
    public let sourceDeviceID: String
    public let payload: Data
    public let preservedAt: Date
    public let wasTombstone: Bool
    public let acceptedWasTombstone: Bool

    public var isRestorable: Bool {
        !wasTombstone && !payload.isEmpty && ["deck", "item", "itemType"].contains(resourceKind)
    }

    public init(
        id: UUID = UUID(),
        resourceKind: String,
        originalResourceID: String,
        sourceDeviceID: String,
        payload: Data,
        preservedAt: Date = .now,
        wasTombstone: Bool = false,
        acceptedWasTombstone: Bool = false
    ) {
        self.id = id
        self.resourceKind = resourceKind
        self.originalResourceID = originalResourceID
        self.sourceDeviceID = sourceDeviceID
        self.payload = payload
        self.preservedAt = preservedAt
        self.wasTombstone = wasTombstone
        self.acceptedWasTombstone = acceptedWasTombstone
    }

    private enum CodingKeys: String, CodingKey {
        case id, resourceKind, originalResourceID, sourceDeviceID, payload,
             preservedAt, wasTombstone, acceptedWasTombstone
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        resourceKind = try container.decode(String.self, forKey: .resourceKind)
        originalResourceID = try container.decode(String.self, forKey: .originalResourceID)
        sourceDeviceID = try container.decode(String.self, forKey: .sourceDeviceID)
        payload = try container.decode(Data.self, forKey: .payload)
        preservedAt = try container.decode(Date.self, forKey: .preservedAt)
        wasTombstone = try container.decodeIfPresent(Bool.self, forKey: .wasTombstone) ?? false
        acceptedWasTombstone = try container.decodeIfPresent(Bool.self, forKey: .acceptedWasTombstone) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(resourceKind, forKey: .resourceKind)
        try container.encode(originalResourceID, forKey: .originalResourceID)
        try container.encode(sourceDeviceID, forKey: .sourceDeviceID)
        try container.encode(payload, forKey: .payload)
        try container.encode(preservedAt, forKey: .preservedAt)
        try container.encode(wasTombstone, forKey: .wasTombstone)
        try container.encode(acceptedWasTombstone, forKey: .acceptedWasTombstone)
    }
}

public struct SyncRecordEnvelope: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let resourceKind: String
    public let revision: Int
    public let deviceID: String
    public let order: Int64
    public let isTombstone: Bool
    public let payload: Data
    public let asset: SyncAssetDescriptor?
    public let stagedFileURL: URL?

    public init(
        id: String,
        resourceKind: String,
        revision: Int,
        deviceID: String,
        order: Int64,
        isTombstone: Bool,
        payload: Data,
        asset: SyncAssetDescriptor? = nil,
        stagedFileURL: URL? = nil
    ) {
        self.id = id
        self.resourceKind = resourceKind
        self.revision = revision
        self.deviceID = deviceID
        self.order = order
        self.isTombstone = isTombstone
        self.payload = payload
        self.asset = asset
        self.stagedFileURL = stagedFileURL
    }
}

public struct SyncAssetDescriptor: Codable, Sendable, Equatable {
    public let hash: String
    public let byteSize: Int64
    public let signature: String
    public let fileExtension: String
    public let contentType: String

    public init(hash: String, byteSize: Int64, signature: String, fileExtension: String, contentType: String) {
        self.hash = hash
        self.byteSize = byteSize
        self.signature = signature
        self.fileExtension = fileExtension
        self.contentType = contentType
    }
}

public protocol CloudSyncTransport: Sendable {
    func start() async throws
    func stop() async
    func enqueue(_ records: [SyncRecordEnvelope]) async throws
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope]
}

/// Converts typed local changes to transport envelopes and applies validated
/// remote batches with an explicit origin for outbound echo suppression.
public protocol LibrarySyncAdapter: Sendable {
    func encode(
        changes: [LibraryChange],
        deviceID: String
    ) async throws -> [SyncRecordEnvelope]
    func applyRemote(
        _ records: [SyncRecordEnvelope],
        origin: LibraryChangeOrigin
    ) async throws
    func initialMerge(
        remote: [SyncRecordEnvelope],
        deviceID: String
    ) async throws -> [SyncRecordEnvelope]
    func preservedConflictCopies() async -> [SyncConflictCopy]
    func restoreConflictCopy(_ copy: SyncConflictCopy) async throws
}

public extension LibrarySyncAdapter {
    func preservedConflictCopies() async -> [SyncConflictCopy] { [] }
    func restoreConflictCopy(_ copy: SyncConflictCopy) async throws {
        throw UserFacingError(title: "Conflict Can’t Be Restored", message: "This library adapter cannot restore that resource type.")
    }
}

public protocol SyncService: Sendable {
    func libraryChanges() async -> AsyncStream<Void>
    func setForeground(_ foreground: Bool) async
    func receiveRemoteChanges(_ scope: SyncRemoteScope) async -> SyncRemoteResult
    func prioritizeMedia(in scope: DeckScope?) async
    func start() async
    func synchronize() async
    func synchronizeAndWait() async
    func synchronizeInBackground(includeMedia: Bool) async -> Bool
    /// Sends every committed local change as the app leaves the foreground and
    /// returns when none remains unsent. Does not wait for downloads.
    func finishLocalChanges() async -> Bool
    /// Whether a long background task is worth requesting: something is
    /// queued, unsent, unapplied, retrying, or unfinished. `true` when unsure.
    func needsBackgroundProcessing() async -> Bool
    func stop() async
    func status() async -> SyncStatus
    func issues() async -> [SyncIssue]
    func retryIssue(id: UUID) async
    func dismissIssue(id: UUID) async
    func restoreConflictCopy(forIssueID id: UUID) async throws
    func mediaProgress() async -> SyncMediaProgress
    func mediaAvailability(hashes: Set<String>) async -> [String: SyncMediaAvailability]
    func requestMedia(hashes: Set<String>) async -> SyncMediaRequestReport
    /// Aggregate, device-local transfer details for troubleshooting: queue
    /// sizes, request and throttle counts, and delivery times. Contains no
    /// library content or identifiers. `nil` when sync is not active.
    func diagnosticsReport() async -> String?
}

public enum SyncRemoteScope: Sendable {
    case library, statistics, learningTime, knownWords
}

public enum SyncRemoteResult: Sendable {
    case changed, noData, failed
}

public extension SyncService {
    func setForeground(_ foreground: Bool) async {}
    func receiveRemoteChanges(_ scope: SyncRemoteScope) async -> SyncRemoteResult {
        await synchronizeAndWait()
        return .noData
    }
    func prioritizeMedia(in scope: DeckScope?) async {}
    func synchronizeAndWait() async { await synchronize() }
    func synchronizeInBackground(includeMedia: Bool) async -> Bool {
        await synchronizeAndWait()
        return !Task.isCancelled
    }
    func finishLocalChanges() async -> Bool { await synchronizeInBackground(includeMedia: false) }
    func needsBackgroundProcessing() async -> Bool { true }
    func libraryChanges() async -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    func retryIssue(id: UUID) async { _ = id; await synchronize() }
    func dismissIssue(id: UUID) async { _ = id }
    func restoreConflictCopy(forIssueID id: UUID) async throws {
        _ = id
        throw UserFacingError(title: "Conflict Can’t Be Restored", message: "No restorable copy is available.")
    }
    func mediaProgress() async -> SyncMediaProgress { .none }
    func mediaAvailability(hashes: Set<String>) async -> [String: SyncMediaAvailability] {
        Dictionary(uniqueKeysWithValues: hashes.map { ($0, .syncUnavailable) })
    }
    func requestMedia(hashes: Set<String>) async -> SyncMediaRequestReport {
        SyncMediaRequestReport(unavailable: hashes)
    }
    func diagnosticsReport() async -> String? { nil }
}

/// Broadcasts committed inbound changes to each native presentation independently.
/// A slow observer needs only one refresh to read the newest repository state.
public actor SyncLibraryChanges {
    private var observers: [UUID: AsyncStream<Void>.Continuation] = [:]
    public init() {}
    deinit { for observer in observers.values { observer.finish() } }
    public func stream() -> AsyncStream<Void> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.remove(id) } }
        return stream
    }
    public func publish() { for observer in observers.values { observer.yield(()) } }
    private func remove(_ id: UUID) { observers[id] = nil }
}

public actor DisabledSyncService: SyncService {
    public init() {}
    public func start() async {}
    public func synchronize() async {}
    public func stop() async {}
    public func status() async -> SyncStatus { .offline }
    public func issues() async -> [SyncIssue] { [] }
}
