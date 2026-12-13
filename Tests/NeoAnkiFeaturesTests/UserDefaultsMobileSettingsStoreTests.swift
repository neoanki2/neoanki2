import Foundation
import NeoAnkiApplication
import NeoAnkiFeatures
import Testing

private func withDefaults(_ body: (String, UserDefaults) async throws -> Void) async throws {
    let suite = "neoanki-mobile-settings-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    try await body(suite, defaults)
}

@Test func mobileSettingsKeysAreStable() {
    // Existing devices store their choices under these keys.
    #expect(UserDefaultsMobileSettingsStore.Key.syncEnabled == "cloud-sync-enabled-v1")
    #expect(UserDefaultsMobileSettingsStore.Key.reminderSettings == "reminder-settings-v1")
    #expect(UserDefaultsMobileSettingsStore.Key.all == ["cloud-sync-enabled-v1", "reminder-settings-v1"])
}

@Test func mobileSettingsSurviveANewStoreAndReadSynchronously() async throws {
    try await withDefaults { suite, defaults in
        let first = UserDefaultsMobileSettingsStore(suiteName: suite)
        #expect(await first.loadSyncEnabled() == false)
        #expect(await first.loadReminderSettings() == ReminderSettings())
        let reminder = ReminderSettings(isEnabled: true, hour: 7, minute: 45, scope: .deck(UUID()))
        await first.saveSyncEnabled(true)
        await first.saveReminderSettings(reminder)

        let second = UserDefaultsMobileSettingsStore(suiteName: suite)
        #expect(await second.loadSyncEnabled())
        #expect(await second.loadReminderSettings() == reminder)
        #expect(UserDefaultsMobileSettingsStore.syncEnabled(in: defaults))
        #expect(defaults.bool(forKey: "cloud-sync-enabled-v1"))
    }
}

@Test func unreadableReminderFallsBackToDefaultsAndResetClearsEveryKey() async throws {
    try await withDefaults { suite, defaults in
        defaults.set(Data("not json".utf8), forKey: "reminder-settings-v1")
        defaults.set(true, forKey: "cloud-sync-enabled-v1")
        defaults.set(true, forKey: "unrelated")
        let store = UserDefaultsMobileSettingsStore(suiteName: suite)
        #expect(await store.loadReminderSettings() == ReminderSettings())

        UserDefaultsMobileSettingsStore.reset(defaults)
        #expect(defaults.object(forKey: "cloud-sync-enabled-v1") == nil)
        #expect(defaults.object(forKey: "reminder-settings-v1") == nil)
        #expect(defaults.bool(forKey: "unrelated"))
        #expect(await store.loadSyncEnabled() == false)
    }
}
