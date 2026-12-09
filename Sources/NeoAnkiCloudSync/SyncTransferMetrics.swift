import Foundation
import NeoAnkiApplication

/// Aggregate, device-local transfer measurements for troubleshooting.
///
/// Contains counts, durations, and deadlines only: never record identifiers,
/// payloads, deck names, or account details. Stored beside the sync metadata
/// and never uploaded, so it is safe to include in a support request.
struct SyncTransferMetrics: Codable, Sendable, Equatable {
    struct Operation: Codable, Sendable, Equatable {
        /// CloudKit requests issued (each page, batch, or attachment call).
        var requests = 0
        /// Requests CloudKit answered with a throttle or retry deadline.
        var throttles = 0
        /// Bulk attempts postponed by the shared request budget.
        var deferrals = 0
    }

    struct Latency: Codable, Sendable, Equatable {
        var count = 0
        var totalSeconds: Double = 0
        var maximumSeconds: Double = 0
        var lastSeconds: Double?

        mutating func record(_ seconds: Double) {
            let value = max(0, seconds)
            count += 1
            totalSeconds += value
            maximumSeconds = max(maximumSeconds, value)
            lastSeconds = value
        }
    }

    struct BulkTransfer: Codable, Sendable, Equatable {
        var startedAt: Date
        var peakQueueDepth: Int
        var finishedAt: Date?
    }

    var since: Date
    var operations: [String: Operation] = [:]
    /// Time from a review or undo being saved on this device until iCloud
    /// accepted it.
    var reviewDelivery = Latency()
    var currentBulkTransfer: BulkTransfer?
    var lastBulkTransfer: BulkTransfer?
    /// Older unsent card snapshots replaced by a newer snapshot of the same card.
    var supersededCardSnapshots = 0
    var peakQueueDepth = 0
    // Pacing checkpoint. Restored on launch so a restart cannot ignore a
    // CloudKit retry deadline or reset the progressive bulk backoff.
    var cloudRetryUntil: Date?
    var bulkHoldUntil: Date?
    var throttleStreak = 0
    /// When each queued review or undo was saved, by sync key. Bounded; the
    /// keys are opaque record identifiers and are omitted from reports.
    var pendingReviewSince: [String: Date] = [:]

    init(since: Date) { self.since = since }

    /// A queue larger than one upload batch is reported as a bulk transfer.
    static let bulkThreshold = 200
    static let pendingReviewLimit = 5_000

    mutating func recordRequests(_ count: Int, for operation: CloudOperationKind) {
        guard count > 0 else { return }
        operations[operation.rawValue, default: Operation()].requests += count
    }

    mutating func recordThrottle(for operation: CloudOperationKind) {
        operations[operation.rawValue, default: Operation()].throttles += 1
    }

    mutating func recordDeferral(for operation: CloudOperationKind) {
        operations[operation.rawValue, default: Operation()].deferrals += 1
    }

    /// Starts timing when the queue first exceeds one batch, and records the
    /// duration once every queue on this device is empty again.
    mutating func observeQueueDepth(_ depth: Int, at now: Date) {
        peakQueueDepth = max(peakQueueDepth, depth)
        if var current = currentBulkTransfer {
            current.peakQueueDepth = max(current.peakQueueDepth, depth)
            if depth == 0 {
                current.finishedAt = now
                lastBulkTransfer = current
                currentBulkTransfer = nil
            } else {
                currentBulkTransfer = current
            }
        } else if depth > Self.bulkThreshold {
            currentBulkTransfer = BulkTransfer(startedAt: now, peakQueueDepth: depth)
        }
    }

    /// Adds measurements recorded before the saved summary was loaded.
    mutating func absorb(_ other: SyncTransferMetrics) {
        for (name, value) in other.operations {
            operations[name, default: Operation()].requests += value.requests
            operations[name, default: Operation()].throttles += value.throttles
            operations[name, default: Operation()].deferrals += value.deferrals
        }
        if other.reviewDelivery.count > 0 {
            reviewDelivery.count += other.reviewDelivery.count
            reviewDelivery.totalSeconds += other.reviewDelivery.totalSeconds
            reviewDelivery.maximumSeconds = max(reviewDelivery.maximumSeconds, other.reviewDelivery.maximumSeconds)
            reviewDelivery.lastSeconds = other.reviewDelivery.lastSeconds
        }
        supersededCardSnapshots += other.supersededCardSnapshots
        peakQueueDepth = max(peakQueueDepth, other.peakQueueDepth)
        pendingReviewSince.merge(other.pendingReviewSince) { saved, _ in saved }
    }

    mutating func queueReviews(_ keys: [String], at now: Date) {
        for key in keys where pendingReviewSince[key] == nil && pendingReviewSince.count < Self.pendingReviewLimit {
            pendingReviewSince[key] = now
        }
    }

    mutating func deliverReviews(_ keys: [String], at now: Date) {
        for key in keys {
            guard let queued = pendingReviewSince.removeValue(forKey: key) else { continue }
            reviewDelivery.record(now.timeIntervalSince(queued))
        }
    }
}

/// Current queue sizes, read from the durable sync metadata when a report is made.
struct SyncQueueDepth: Sendable, Equatable {
    var uploads = 0
    var reviewUploads = 0
    var incoming = 0
    var awaitingConfirmation = 0
    var mediaUploads = 0
    var mediaDownloads = 0

    var total: Int { uploads + incoming + mediaUploads + mediaDownloads }

    init(uploads: Int = 0, reviewUploads: Int = 0, incoming: Int = 0, awaitingConfirmation: Int = 0,
         mediaUploads: Int = 0, mediaDownloads: Int = 0) {
        self.uploads = uploads
        self.reviewUploads = reviewUploads
        self.incoming = incoming
        self.awaitingConfirmation = awaitingConfirmation
        self.mediaUploads = mediaUploads
        self.mediaDownloads = mediaDownloads
    }

    init(_ metadata: SyncMetadata) {
        let outgoing = metadata.pendingOutbound ?? []
        for record in outgoing {
            if record.isMedia { mediaUploads += 1; continue }
            uploads += 1
            if record.isReviewHistory { reviewUploads += 1 }
        }
        for record in metadata.stagedInbound {
            if record.isMedia { mediaDownloads += 1 } else { incoming += 1 }
        }
        awaitingConfirmation = metadata.inboundNeedingConfirmation?.count ?? 0
    }
}

extension SyncRecordEnvelope {
    /// Reviews and review undos are immutable study history that must reach
    /// other devices ahead of bulk library traffic.
    var isReviewHistory: Bool {
        resourceKind == "review" || resourceKind == "reviewRevert"
    }
}

extension SyncTransferMetrics {
    /// A plain-text summary for **Copy Sync Details**. Aggregate values only.
    func report(status: String, queue: SyncQueueDepth, now: Date) -> String {
        func count(_ value: Int) -> String { value.formatted() }
        func time(_ date: Date) -> String { date.ISO8601Format() }
        func duration(_ seconds: Double) -> String {
            Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds, .milliseconds],
                                                       width: .abbreviated, maximumUnitCount: 2))
        }
        var lines = [
            "NeoAnki2 sync details (this device only; no library content)",
            "Generated: \(time(now))",
            "Status: \(status)",
            "Queue: \(count(queue.uploads)) uploads (\(count(queue.reviewUploads)) reviews or undos), "
                + "\(count(queue.incoming)) incoming, \(count(queue.awaitingConfirmation)) awaiting confirmation",
            "Attachments: \(count(queue.mediaUploads)) to upload, \(count(queue.mediaDownloads)) to download",
            "Largest queue: \(count(max(peakQueueDepth, queue.total)))",
        ]
        if let cloudRetryUntil, cloudRetryUntil > now { lines.append("iCloud retry at: \(time(cloudRetryUntil))") }
        if let bulkHoldUntil, bulkHoldUntil > now { lines.append("Bulk transfers resume at: \(time(bulkHoldUntil))") }
        lines.append("Consecutive throttles: \(throttleStreak)")
        lines.append("Requests since \(time(since)):")
        for operation in CloudOperationKind.allCases {
            guard let value = operations[operation.rawValue] else { continue }
            lines.append("  \(operation.rawValue): \(count(value.requests)) requests, "
                + "\(count(value.throttles)) throttled, \(count(value.deferrals)) deferred")
        }
        if reviewDelivery.count > 0 {
            let average = reviewDelivery.totalSeconds / Double(reviewDelivery.count)
            lines.append("Review delivery: \(count(reviewDelivery.count)) sent, last "
                + "\(duration(reviewDelivery.lastSeconds ?? 0)), average \(duration(average)), "
                + "longest \(duration(reviewDelivery.maximumSeconds))")
        }
        if !pendingReviewSince.isEmpty, let oldest = pendingReviewSince.values.min() {
            lines.append("Oldest unsent review: waiting \(duration(now.timeIntervalSince(oldest)))")
        }
        if let current = currentBulkTransfer {
            lines.append("Bulk transfer in progress: started \(time(current.startedAt)), "
                + "\(duration(now.timeIntervalSince(current.startedAt))) so far, largest queue \(count(current.peakQueueDepth))")
        }
        if let last = lastBulkTransfer, let finished = last.finishedAt {
            lines.append("Last bulk transfer: finished \(time(finished)) after "
                + "\(duration(finished.timeIntervalSince(last.startedAt))), largest queue \(count(last.peakQueueDepth))")
        }
        lines.append("Superseded card snapshots skipped: \(count(supersededCardSnapshots))")
        return lines.joined(separator: "\n")
    }
}
