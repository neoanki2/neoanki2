import AppKit
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

@testable import NeoAnki2

@Test func dockBadgeShowsPositiveDueCounts() {
    #expect(AppDelegate.badgeLabel(forDueCount: 1) == "1")
    #expect(AppDelegate.badgeLabel(forDueCount: 12_345) == "12345")
}

@Test func dockBadgeIsClearWhenNothingIsDue() {
    #expect(AppDelegate.badgeLabel(forDueCount: 0) == nil)
    #expect(AppDelegate.badgeLabel(forDueCount: -1) == nil)
}

@Test @MainActor func dockBadgePreservesCountAcrossLaunchOrdering() {
    var labels: [String?] = []
    let badge = DockBadgeController { labels.append($0) }
    // Cold bootstrap can finish before AppKit's launch notification.
    badge.update(dueCount: 7)
    badge.reapply()
    #expect(labels == ["7", "7"])

    // Launch can also finish before bootstrap.
    let other = DockBadgeController { labels.append($0) }
    other.reapply()
    other.update(dueCount: 3)
    other.update(dueCount: 0)
    #expect(Array(labels.suffix(3)) == [nil, "3", nil])
}

@Test @MainActor func dockBadgeRequestsPermissionOnlyForDueCardsAndReappliesAfterGrant() async {
    var labels: [String?] = []
    var requests = 0
    let badge = DockBadgeController(apply: { labels.append($0) }, authorize: {
        requests += 1
        return true
    })
    badge.reapply()
    badge.update(dueCount: 0)
    #expect(badge.authorizationTask == nil)
    #expect(requests == 0)

    badge.update(dueCount: 7)
    await badge.authorizationTask?.value
    #expect(requests == 1)
    #expect(Array(labels.suffix(2)) == ["7", "7"])
    badge.reapply()
    badge.update(dueCount: 3)
    #expect(requests == 1)
    #expect(labels.last == .some("3"))
}

@Test @MainActor func dockBadgePermissionCompletionUsesLatestCount() async {
    var labels: [String?] = []
    let (requests, entered) = AsyncStream<CheckedContinuation<Bool, Never>>.makeStream(bufferingPolicy: .bufferingNewest(1))
    defer { entered.finish() }
    let badge = DockBadgeController(apply: { labels.append($0) }, authorize: {
        await withCheckedContinuation { _ = entered.yield($0) }
    })
    badge.update(dueCount: 7)
    let pending = badge.authorizationTask
    // Resume only after the production authorization task reaches its await.
    var request = requests.makeAsyncIterator()
    guard let grant = await request.next() else {
        Issue.record("Authorization entry was cancelled before its request arrived")
        return
    }
    badge.update(dueCount: 3)
    badge.update(dueCount: 0)
    grant.resume(returning: true)
    await pending?.value
    #expect(labels == ["7", "3", nil, nil])
}

@Test @MainActor func dockBadgeRetriesDeniedOrFailedPermissionOnActivationWithoutCountChange() async {
    enum Failure: Error { case unavailable }
    var requests = 0
    var labels: [String?] = []
    let badge = DockBadgeController(apply: { labels.append($0) }, authorize: {
        requests += 1
        switch requests {
        case 1: return false
        case 2: throw Failure.unavailable
        default: return true
        }
    })
    badge.update(dueCount: 7)
    await badge.authorizationTask?.value
    #expect(requests == 1)
    // The count remains seven while the user visits notification settings.
    badge.reapply()
    await badge.authorizationTask?.value
    #expect(requests == 2)
    badge.reapply()
    await badge.authorizationTask?.value
    #expect(requests == 3)
    #expect(labels.last == .some("7"))
    badge.reapply()
    #expect(requests == 3)
}

@Test @MainActor func dockBadgePublishesColdSnapshotAndRefreshWithoutAView() async throws {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-dock-badge-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
    try await library.bootstrap()
    let deck = try await library.createDeck(Deck(name: "Selected"))
    let now = Date.now
    let item = try await library.createItem(Item(
        itemTypeID: BuiltInItemTypes.basicID,
        fields: [
            FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Q")),
            FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("A")),
        ]
    ), asOf: now)
    var labels: [String?] = []
    let badge = DockBadgeController { labels.append($0) }
    let model = DeckListFeatureModel(library: library, onDueCountChange: { badge.update(dueCount: $0) })
    model.selectedScope = .deck(deck.id)
    let snapshot = try await library.coldHomeSnapshot(scope: .deck(deck.id), asOf: now)
    model.applyColdHomeSnapshot(snapshot)
    #expect(labels == ["1"])
    #expect((model.summaries.first { $0.id == deck.id }?.dueCount ?? 0) == 0)

    badge.reapply()
    await model.refreshCounts(asOf: now)
    #expect(labels == ["1", "1"])
    _ = try await library.deleteItem(id: item.id)
    await model.refreshCounts(asOf: now)
    #expect(labels.last == .some(nil))

    // The uncached first-load path also publishes without mounting ContentView.
    _ = try await library.createItem(Item(
        itemTypeID: BuiltInItemTypes.basicID,
        fields: [
            FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("New Q")),
            FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("New A")),
        ]
    ), asOf: now)
    let uncached = DeckListFeatureModel(library: library, onDueCountChange: { badge.update(dueCount: $0) })
    await uncached.load(asOf: now)
    #expect(labels.last == .some("1"))
}

@Test("Window height stays inside the visible screen with bottom clearance")
func windowHeightIsConstrainedToVisibleScreen() {
    let visibleFrame = NSRect(x: 0, y: 0, width: 1_440, height: 900)
    let oversized = NSRect(x: 120, y: -80, width: 960, height: 1_100)

    let constrained = WindowFramePolicy.constrainedFrame(
        oversized,
        in: visibleFrame,
        bottomClearance: 16
    )

    #expect(constrained == NSRect(x: 120, y: 16, width: 960, height: 884))
}

@Test("Window policy preserves a frame that already has bottom clearance")
func windowFrameIsPreservedWhenAlreadyVisible() {
    let visibleFrame = NSRect(x: 0, y: 0, width: 1_440, height: 900)
    let frame = NSRect(x: 120, y: 80, width: 960, height: 640)

    #expect(
        WindowFramePolicy.constrainedFrame(
            frame,
            in: visibleFrame,
            bottomClearance: 16
        ) == frame
    )
}

@Test("Full Screen keeps the complete 1280x800 frame despite the menu-bar visible area")
func fullScreenWindowPreservesActualScreenFrame() {
    let screen = NSRect(x: 0, y: 0, width: 1280, height: 800)
    let visible = NSRect(x: 0, y: 0, width: 1280, height: 770)
    #expect(WindowFramePolicy.constrainedFrame(
        screen, in: visible, bottomClearance: 16, isFullScreen: true
    ) == screen)
    // The previous policy reduced this exact screen to 754 points high.
    #expect(WindowFramePolicy.constrainedFrame(
        screen, in: visible, bottomClearance: 16
    ) == NSRect(x: 0, y: 16, width: 1280, height: 754))
}

@Test("Entry and exit notifications suspend ordinary clamping until AppKit finishes")
func fullScreenTransitionPreservesFramesAndRestoresOrdinaryClearance() {
    let visible = NSRect(x: 0, y: 0, width: 1280, height: 770)
    let screen = NSRect(x: 0, y: 0, width: 1280, height: 800)
    var presentation = WindowFramePolicy.Presentation()
    presentation.observe(NSWindow.willEnterFullScreenNotification)
    #expect(presentation.isTransitioning)
    // The style bit need not have changed when the first transition resize arrives.
    #expect(WindowFramePolicy.constrainedFrame(
        screen, in: visible, bottomClearance: 16, presentation: presentation
    ) == screen)
    presentation.observe(NSWindow.didEnterFullScreenNotification)
    #expect(!presentation.isTransitioning)
    #expect(WindowFramePolicy.constrainedFrame(
        screen, in: visible, bottomClearance: 16, isFullScreen: true, presentation: presentation
    ) == screen)
    presentation.observe(NSWindow.willExitFullScreenNotification)
    #expect(presentation.isTransitioning)
    // Keep the transition frame even if AppKit clears the style bit before animation ends.
    #expect(WindowFramePolicy.constrainedFrame(
        screen, in: visible, bottomClearance: 16, presentation: presentation
    ) == screen)
    presentation.observe(NSWindow.didExitFullScreenNotification)
    #expect(!presentation.isTransitioning)
    #expect(WindowFramePolicy.constrainedFrame(
        screen, in: visible, bottomClearance: 16, presentation: presentation
    ) == NSRect(x: 0, y: 16, width: 1280, height: 754))
    let normal = NSRect(x: 100, y: 80, width: 960, height: 640)
    #expect(WindowFramePolicy.constrainedFrame(
        normal, in: visible, bottomClearance: 16, presentation: presentation
    ) == normal)
}
