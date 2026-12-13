import Foundation
import NeoAnkiApplication

/// Device-local iOS preferences in `UserDefaults`: the iCloud sync opt-in and
/// the daily reminder. Each device chooses these independently; they are
/// never synchronized.
public actor UserDefaultsMobileSettingsStore: MobileSettingsStoring {
    /// Persisted on existing devices; renaming one resets that preference.
    public enum Key {
        public static let syncEnabled = "cloud-sync-enabled-v1"
        public static let reminderSettings = "reminder-settings-v1"
        public static let all = [syncEnabled, reminderSettings]
    }

    private let defaults: UserDefaults

    /// `nil` uses the standard defaults. A suite name, rather than a
    /// `UserDefaults` instance, keeps the non-Sendable object inside the actor.
    public init(suiteName: String? = nil) {
        defaults = suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    /// The sync opt-in, readable synchronously during launch before the
    /// library model exists (for example, to register for pushes).
    public nonisolated static func syncEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: Key.syncEnabled)
    }

    /// Clears every preference this store owns.
    public nonisolated static func reset(_ defaults: UserDefaults = .standard) {
        for key in Key.all { defaults.removeObject(forKey: key) }
    }

    public func loadSyncEnabled() async -> Bool { defaults.bool(forKey: Key.syncEnabled) }
    public func saveSyncEnabled(_ enabled: Bool) async { defaults.set(enabled, forKey: Key.syncEnabled) }
    public func loadReminderSettings() async -> ReminderSettings {
        guard let data = defaults.data(forKey: Key.reminderSettings),
              let settings = try? JSONDecoder().decode(ReminderSettings.self, from: data)
        else { return ReminderSettings() }
        return settings
    }
    public func saveReminderSettings(_ settings: ReminderSettings) async {
        defaults.set(try? JSONEncoder().encode(settings), forKey: Key.reminderSettings)
    }
}
