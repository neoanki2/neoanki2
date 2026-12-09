import Foundation

/// Whether a CloudKit request carries study history the learner expects on
/// their other devices promptly, or bulk library traffic that can wait.
enum CloudRequestClass: String, Codable, Sendable {
    /// Downloads, uploads containing reviews or review undos, and the small
    /// activity zones. Never delayed by the shared budget.
    case priority
    /// Bulk record uploads, confirmation reads, and attachment transfers.
    case bulk
}

/// CloudKit operations counted separately in the local transfer metrics.
enum CloudOperationKind: String, Codable, Sendable, CaseIterable {
    case upload, download, confirmation, mediaLookup, mediaUpload, mediaDownload
    case statistics, learningTime, knownWords
}

/// Tunable limits for the shared request budget. CloudKit does not publish
/// its quotas, so these values pace bulk work well below the throttling seen
/// during the December 2026 investigation while leaving review traffic free.
struct CloudRequestPacingPolicy: Sendable, Equatable {
    /// Requests that may be issued back to back after an idle period.
    var burst: Double
    /// Sustained requests per second shared by every CloudKit worker.
    var requestsPerSecond: Double
    /// Budget bulk work must leave for reviews and undos.
    var priorityReserve: Double
    /// Extra delay applied to bulk work when throttling repeats. Doubles for
    /// each consecutive throttle after the first, up to `bulkBackoffLimit`.
    var bulkBackoffBase: TimeInterval
    var bulkBackoffLimit: TimeInterval
    /// Successful requests that forgive one step of the throttle streak.
    var successesPerRecovery: Int

    static let standard = CloudRequestPacingPolicy(burst: 30, requestsPerSecond: 3, priorityReserve: 10,
        bulkBackoffBase: 15, bulkBackoffLimit: 900, successesPerRecovery: 20)

    /// Keeps CloudKit's own retry deadlines but never paces between them.
    static let unlimited = CloudRequestPacingPolicy(burst: .infinity, requestsPerSecond: .infinity,
        priorityReserve: 0, bulkBackoffBase: 0, bulkBackoffLimit: 0, successesPerRecovery: 1)
}

/// A token bucket shared by all CloudKit workers of one sync service.
///
/// Priority requests always proceed (subject only to CloudKit's own retry
/// deadline) and may overdraw the bucket. Bulk requests proceed only while
/// the bucket stays above the priority reserve, so a large import can never
/// consume the capacity a review or undo needs. Time comes from the caller,
/// which keeps every decision deterministic under an injected clock.
struct CloudRequestPacer: Sendable, Equatable {
    let policy: CloudRequestPacingPolicy
    private(set) var tokens: Double
    private(set) var refilledAt: Date?
    /// Consecutive throttles not yet forgiven by successful requests.
    private(set) var throttleStreak = 0
    /// Bulk work stays idle until this time after repeated throttling.
    private(set) var bulkHoldUntil: Date?
    private var successesSinceThrottle = 0

    init(policy: CloudRequestPacingPolicy) {
        self.policy = policy
        tokens = policy.burst
    }

    /// Restores throttling state saved before the app was interrupted.
    mutating func restore(throttleStreak: Int, bulkHoldUntil: Date?) {
        self.throttleStreak = max(0, throttleStreak)
        self.bulkHoldUntil = bulkHoldUntil
    }

    private mutating func refill(at now: Date) {
        guard policy.requestsPerSecond.isFinite else { tokens = policy.burst; refilledAt = now; return }
        if let refilledAt, now > refilledAt {
            tokens = min(policy.burst, tokens + now.timeIntervalSince(refilledAt) * policy.requestsPerSecond)
        }
        if refilledAt.map({ now > $0 }) ?? true { refilledAt = now }
    }

    /// Spends `cost` requests if the class allows it now. Returns `nil` when
    /// granted, or the earliest time the same bulk request could be granted.
    mutating func admit(_ cost: Int, _ requestClass: CloudRequestClass, at now: Date) -> Date? {
        refill(at: now)
        let cost = Double(max(cost, 0))
        if requestClass == .priority {
            // Overdraw is bounded so bulk work is never parked indefinitely.
            tokens = max(-policy.burst, tokens - cost)
            return nil
        }
        if let hold = bulkHoldUntil, hold > now { return hold }
        bulkHoldUntil = nil
        let required = policy.priorityReserve + cost
        guard tokens < required else {
            tokens -= cost
            return nil
        }
        guard policy.requestsPerSecond.isFinite, policy.requestsPerSecond > 0 else { return nil }
        // Round up to whole milliseconds so a wake-up never arrives early.
        let wait = ((required - tokens) / policy.requestsPerSecond * 1_000).rounded(.up) / 1_000
        return now.addingTimeInterval(wait)
    }

    /// Records a CloudKit throttle whose service-provided deadline is
    /// `serverDeadline`. Returns the later deadline for bulk work.
    @discardableResult
    mutating func recordThrottle(at now: Date, serverDeadline: Date) -> Date {
        throttleStreak += 1
        successesSinceThrottle = 0
        refill(at: now)
        tokens = min(tokens, 0)
        let extra = Self.bulkBackoff(streak: throttleStreak, policy: policy)
        let hold = serverDeadline.addingTimeInterval(extra)
        bulkHoldUntil = max(bulkHoldUntil ?? hold, hold)
        return bulkHoldUntil ?? hold
    }

    mutating func recordSuccess(_ requests: Int) {
        guard throttleStreak > 0, requests > 0 else { return }
        successesSinceThrottle += requests
        while throttleStreak > 0, successesSinceThrottle >= policy.successesPerRecovery {
            successesSinceThrottle -= policy.successesPerRecovery
            throttleStreak -= 1
        }
    }

    /// The first throttle honors CloudKit's deadline alone; each repeat adds a
    /// doubling delay so bulk retries spread out while reviews keep going.
    static func bulkBackoff(streak: Int, policy: CloudRequestPacingPolicy) -> TimeInterval {
        guard streak > 1, policy.bulkBackoffBase > 0 else { return 0 }
        let exponent = Double(min(streak - 2, 30))
        return min(policy.bulkBackoffBase * pow(2, exponent), policy.bulkBackoffLimit)
    }

    /// Delay used when CloudKit throttles without a retry deadline. Repeats
    /// double the wait from five seconds up to one minute.
    static func defaultRetryDelay(streak: Int) -> TimeInterval {
        min(5 * pow(2, Double(min(max(streak - 1, 0), 10))), 60)
    }
}
