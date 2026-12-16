import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

private actor RecordingBadgePublisher: AppIconBadgePublishing {
    var badges: [AppIconBadge] = []
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
    func publish(_ badge: AppIconBadge) {
        badges.append(badge)
        let ready = waiters.filter { $0.0 == badge.count }
        waiters.removeAll { $0.0 == badge.count }
        for (_, waiter) in ready { waiter.resume() }
    }
    func waitForCount(_ count: Int) async {
        guard badges.last?.count != count else { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }
}

private actor SuspendedBadgePublisher: AppIconBadgePublishing {
    private var suspendsNextPublication = false
    private var publication: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func suspendNextPublication() { suspendsNextPublication = true }

    func publish(_ badge: AppIconBadge) async {
        guard suspendsNextPublication else { return }
        suspendsNextPublication = false
        await withCheckedContinuation { continuation in
            publication = continuation
            observer?.resume()
            observer = nil
        }
    }

    func waitUntilSuspended() async {
        guard publication == nil else { return }
        await withCheckedContinuation { observer = $0 }
    }

    func resumePublication() {
        publication?.resume()
        publication = nil
    }
}

private actor BadgeOnlyNotificationScheduler: NotificationSchedulingService {
    var requests = 0
    func authorizationStatus() -> NotificationAuthorizationStatus { .authorized }
    func requestAuthorization() -> Bool { requests += 1; return true }
    func replaceDailyReminder(_ request: DailyReminderRequest?) {}
}

@Test @MainActor func mobileBadgeAuthorizationDoesNotSkipReminderAlertPermission() async throws {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-mobile-badge-reminder-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
    let notifier = BadgeOnlyNotificationScheduler()
    let model = LibraryFeatureModel(library: library, notifier: notifier)
    await model.bootstrap()
    await model.awaitDevicePublication()
    try await model.setReminderSettings(ReminderSettings(isEnabled: true))
    #expect(await notifier.requests == 1)
    #expect(model.reminderSettings.isEnabled)
    // Changing an already-enabled reminder does not ask again.
    try await model.setReminderSettings(ReminderSettings(isEnabled: true, hour: 8))
    #expect(await notifier.requests == 1)
}

@Test @MainActor func mobileBadgeTracksBootstrapStudyUndoAndDeletionWithRemindersOff() async throws {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-mobile-badge-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
    let publisher = RecordingBadgePublisher()
    let model = LibraryFeatureModel(library: library, badgePublisher: publisher)
    await model.bootstrap()
    await model.awaitDevicePublication()
    #expect(await publisher.badges.last?.label == nil)
    #expect(await publisher.badges.last?.count == 0)
    #expect(!model.reminderSettings.isEnabled)
    #expect(!model.syncEnabled)

    let type = try #require(model.itemTypes.first { $0.id == BuiltInItemTypes.basicID })
    try await model.createItem(itemType: type, deckID: nil, values: [
        BuiltInItemTypes.frontFieldID: .text("Question"),
        BuiltInItemTypes.backFieldID: .text("Answer"),
    ])
    await model.awaitDevicePublication()
    #expect(await publisher.badges.last?.label == "1")

    // Reopening a populated library must publish its count on first load.
    // The reopened model stays alive, observes every later commit with no
    // active study, and publishes real-time counts that this test never
    // awaits. It records separately: on the shared publisher, its real-time
    // 0 could land after the time-advanced refresh's 1 below.
    let reopenedPublisher = RecordingBadgePublisher()
    let reopened = LibraryFeatureModel(library: library, badgePublisher: reopenedPublisher)
    await reopened.bootstrap()
    await reopened.awaitDevicePublication()
    #expect(await reopenedPublisher.badges.last?.count == 1)
    await model.beginStudy(scope: .allDecks, title: "All Decks")
    let study = try #require(model.activeStudy)
    study.revealAnswer()
    await study.grade(.good)
    #expect(study.error == nil)
    await publisher.waitForCount(0)
    #expect(await publisher.badges.last?.count == 0)
    #expect(await publisher.badges.last?.label == nil)
    await study.undoLastGrade()
    #expect(study.error == nil)
    await publisher.waitForCount(1)
    #expect(await publisher.badges.last?.label == "1")
    await model.endStudy()

    // Advancing time through a refresh brings scheduled cards back to the icon.
    await model.beginStudy(scope: .allDecks, title: "All Decks")
    let nextStudy = try #require(model.activeStudy)
    nextStudy.revealAnswer()
    await nextStudy.grade(.good)
    let cardID = try #require(nextStudy.queue.first?.id)
    let due = try await library.card(id: cardID).memory.due
    await model.awaitReadModels()
    await model.refresh(asOf: due.addingTimeInterval(1))
    await model.awaitDevicePublication()
    #expect(await publisher.badges.last?.label == "1")
    let rows = try await model.loadBrowse(scope: .allDecks)
    try await model.deleteItems(Set(rows.map(\.id)))
    await model.awaitDevicePublication()
    #expect(await publisher.badges.last?.count == 0)
}

@Test @MainActor func mobileBadgeIsLibraryWideAndHonorsDailyNewCardLimits() async throws {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-mobile-badge-scope-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
    let publisher = RecordingBadgePublisher()
    let model = LibraryFeatureModel(library: library, badgePublisher: publisher)
    await model.bootstrap()
    await model.awaitDevicePublication()
    let deck = try await library.createDeck(Deck(name: "Deferred", newCardsPerDay: 0))
    let type = try #require(model.itemTypes.first { $0.id == BuiltInItemTypes.basicID })
    for deckID in [nil, deck.id] {
        try await model.createItem(itemType: type, deckID: deckID, values: [
            BuiltInItemTypes.frontFieldID: .text("Question"),
            BuiltInItemTypes.backFieldID: .text("Answer"),
        ])
    }
    model.selectedScope = .deck(deck.id)
    try await model.reload()
    await model.awaitDevicePublication()
    #expect(model.items.count == 1)
    #expect(model.allDecksSummary.cardCount == 2)
    #expect(model.allDecksSummary.newCardsTomorrowCount == 0)
    #expect(await publisher.badges.last?.label == "1")
    try await model.updateDeck(id: deck.id, name: deck.name, parentID: nil, newCardsPerDay: 1)
    await model.awaitDevicePublication()
    #expect(await publisher.badges.last?.label == "2")
}

@Test @MainActor func studyStartsWhileBackgroundCountPublicationIsSuspended() async throws {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-study-during-refresh-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
    let publisher = SuspendedBadgePublisher()
    let model = LibraryFeatureModel(library: library, badgePublisher: publisher)
    await model.bootstrap()
    await model.awaitDevicePublication()
    let type = try #require(model.itemTypes.first { $0.id == BuiltInItemTypes.basicID })
    try await model.createItem(itemType: type, deckID: nil, values: [
        BuiltInItemTypes.frontFieldID: .text("Question during refresh"),
        BuiltInItemTypes.backFieldID: .text("Answer"),
    ])

    await model.awaitDevicePublication()

    // Hold a real refresh at its publication boundary, without timing sleeps.
    // Its ready study action must not depend on notification service latency.
    await publisher.suspendNextPublication()
    let refresh = Task { await model.refresh() }
    await publisher.waitUntilSuspended()
    // Fast availability publishes independently of the broader Home refresh.
    // Starting study must work even if that broader refresh is still active.
    #expect(model.dueCounts.count(for: .allDecks) == 1)
    await model.beginStudy(scope: .allDecks, title: "All Decks")
    #expect(model.activeStudy?.currentCard != nil)
    #expect(model.activeStudy?.isLoading == false)
    #expect(model.activeStudy?.error == nil)
    #expect(!model.isStartingStudy)
    await publisher.resumePublication()
    await refresh.value
    await model.awaitDevicePublication()
    #expect(!model.isRefreshing)
}
