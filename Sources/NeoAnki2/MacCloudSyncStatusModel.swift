import Foundation
import NeoAnkiApplication
import NeoAnkiFeatures
import OSLog

/// Settings observes the service's live status, including automatic retries,
/// through the shared sync status model.
typealias MacCloudSyncStatusModel = SyncStatusFeatureModel

extension SyncStatusFeatureModel {
    private static let macLogger = Logger(subsystem: "com.neoanki2.app", category: "CloudSyncStatus")

    /// The Mac samples the service every `interval` while it is observed, so
    /// Settings follows automatic retries without a manual sync.
    convenience init(interval: Duration = .seconds(1)) {
        self.init(pollingInterval: interval) { latest in
            // Only the status enum is logged, never library records or content.
            Self.macLogger.notice("Cloud sync status: \(String(describing: latest), privacy: .public)")
        }
    }
}
