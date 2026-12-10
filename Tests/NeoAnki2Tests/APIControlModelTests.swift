import Foundation
import NeoAnkiTestSupport
import Network
import NeoAnkiAPI
import NeoAnkiCore
import Testing
@testable import NeoAnki2

@MainActor
@Test func localAPIDefaultsOffAndReportsTheConfiguredPortConflict() async throws {
    AppPreferences.resetForTesting()
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-api-control-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    let model = APIControlModel(
        store: store,
        vocabularyRootURL: directory.appendingPathComponent(
            "Vocabulary Packs", isDirectory: true
        )
    )
    await model.restore()
    #expect(!model.isEnabled)
    #expect(!model.isRunning)

    let port = try #require(NWEndpoint.Port(rawValue: UInt16.random(in: 30_000 ... 50_000)))
    let occupyingService = NeoAnkiAPIService(
        store: store,
        authorization: APIAuthorizationStore(
            persistence: InMemoryAPICredentialPersistence()
        ),
        applicationVersion: "test",
        authority: "127.0.0.1:\(port.rawValue)"
    )
    let occupyingServer = NeoAnkiLocalAPIServer(
        service: occupyingService,
        configuration: .init(host: "127.0.0.1", port: port)
    )
    try await occupyingServer.start()
    defer { Task { await occupyingServer.stop() } }

    await model.applyPort(Int(port.rawValue))
    await model.setEnabled(true)
    // A busy port never switches the API off: the choice stays saved and the
    // same port is retried, but no other port is tried.
    #expect(model.isEnabled)
    #expect(UserDefaults.standard.bool(forKey: AppPreferences.localAPIEnabled))
    #expect(!model.isRunning)
    #expect(model.port == Int(port.rawValue))
    #expect(model.diagnostic == "Port \(port.rawValue) is unavailable. NeoAnki will keep trying this port and did not try another one.")
    await model.setEnabled(false)
    #expect(!UserDefaults.standard.bool(forKey: AppPreferences.localAPIEnabled))
}

/// A launch that finds the port briefly busy (a previous copy still quitting)
/// keeps the API enabled and starts listening once the port is free.
@MainActor
@Test func localAPIStaysEnabledAndStartsWhenABusyPortFrees() async throws {
    // Its own defaults suite, so tests running in parallel can't change it.
    let suite = "neoanki-api-retry-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki-api-retry-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    let port = try #require(NWEndpoint.Port(rawValue: UInt16.random(in: 50_001 ... 60_000)))
    let occupying = NeoAnkiLocalAPIServer(
        service: NeoAnkiAPIService(
            store: store,
            authorization: APIAuthorizationStore(persistence: InMemoryAPICredentialPersistence()),
            applicationVersion: "test",
            authority: "127.0.0.1:\(port.rawValue)"
        ),
        configuration: .init(host: "127.0.0.1", port: port)
    )
    try await occupying.start()

    // The previous launch had the API on.
    defaults.set(true, forKey: AppPreferences.localAPIEnabled)
    defaults.set(Int(port.rawValue), forKey: AppPreferences.localAPIPort)
    let model = APIControlModel(
        store: store,
        vocabularyRootURL: directory.appendingPathComponent("Vocabulary Packs", isDirectory: true),
        retryDelays: [.milliseconds(50)],
        defaults: defaults
    )
    await model.restore()
    #expect(model.isEnabled)
    #expect(!model.isRunning)
    #expect(defaults.bool(forKey: AppPreferences.localAPIEnabled))

    await occupying.stop()
    let deadline = ContinuousClock.now + .seconds(10)
    while !model.isRunning, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(model.isRunning)
    #expect(model.port == Int(port.rawValue))
    #expect(defaults.bool(forKey: AppPreferences.localAPIEnabled))
    await model.setEnabled(false)
    #expect(!model.isRunning)
    #expect(!defaults.bool(forKey: AppPreferences.localAPIEnabled))
}
