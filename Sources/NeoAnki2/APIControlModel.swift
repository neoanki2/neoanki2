import Foundation
import NeoAnkiAPI
import NeoAnkiApplication
import NeoAnkiCore
import Network
import Observation

struct APIPairingPrompt: Identifiable {
    let id = UUID()
    let request: APIPairingRequest
}

private struct AppPairingApprover: APIPairingApprover {
    let handler: @Sendable (APIPairingRequest) async -> Bool
    let cancellationHandler: @Sendable (APIPairingRequest) async -> Void

    func approve(_ request: APIPairingRequest) async -> Bool {
        await handler(request)
    }

    func cancel(_ request: APIPairingRequest) async {
        await cancellationHandler(request)
    }
}

@MainActor
@Observable
final class APIControlModel {
    private let library: any LocalAPILibrary
    private let vocabularyRootURL: URL
    private let authorization: APIAuthorizationStore
    private var server: NeoAnkiLocalAPIServer?
    private var pairingContinuation: CheckedContinuation<Bool, Never>?
    private var retryTask: Task<Void, Never>?
    /// Delays between attempts to bind a busy port: quick at first, so a
    /// previous copy of the app that is still quitting is picked up within
    /// seconds, then a steady slower retry until the port is free.
    private let retryDelays: [Duration]
    private let defaults: UserDefaults

    var isEnabled = false
    var port = 8_766
    private(set) var isRunning = false
    private(set) var isChangingState = false
    private(set) var diagnostic: String?
    private(set) var clients: [APIClientGrant] = []
    var pendingPairing: APIPairingPrompt?

    init(
        library: any LocalAPILibrary,
        vocabularyRootURL: URL,
        retryDelays: [Duration] = Array(repeating: .seconds(2), count: 15) + [.seconds(30)],
        defaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
        self.library = library
        self.retryDelays = retryDelays.isEmpty ? [.seconds(30)] : retryDelays
        self.vocabularyRootURL = vocabularyRootURL
        authorization = APIAuthorizationStore(
            persistence: VerifierFileAPICredentialPersistence(
                fileURL: vocabularyRootURL
                    .deletingLastPathComponent()
                    .appendingPathComponent(".neoanki-api", isDirectory: true)
                    .appendingPathComponent(
                        VerifierFileAPICredentialPersistence.fileName,
                        isDirectory: false
                    )
            )
        )
        port = defaults.object(forKey: AppPreferences.localAPIPort) as? Int
            ?? 8_766
        isEnabled = defaults.bool(forKey: AppPreferences.localAPIEnabled)
    }

    func restore() async {
        await reloadClients()
        if isEnabled { await start() }
    }

    func setEnabled(_ enabled: Bool) async {
        guard !isChangingState else { return }
        if enabled {
            await start()
        } else {
            await stop()
        }
    }

    func applyPort(_ value: Int) async {
        guard !isChangingState, (1_024 ... 65_535).contains(value), value != port else { return }
        let wasEnabled = isEnabled
        if isRunning { await stop(persistDisabled: false) }
        port = value
        defaults.set(value, forKey: AppPreferences.localAPIPort)
        if wasEnabled { await start() }
    }

    func reloadClients() async {
        clients = (try? await authorization.listGrants()) ?? []
    }

    func revoke(_ client: APIClientGrant) async {
        _ = try? await authorization.revoke(clientID: client.id)
        await reloadClients()
    }

    func resolvePairing(approved: Bool) {
        pairingContinuation?.resume(returning: approved)
        pairingContinuation = nil
        pendingPairing = nil
        Task { await reloadClients() }
    }

    private func start() async {
        guard !isChangingState, !isRunning else { return }
        guard (1_024 ... 65_535).contains(port), let endpointPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            diagnostic = "Choose a port from 1024 through 65535."
            return
        }
        isChangingState = true
        diagnostic = nil
        defer { isChangingState = false }
        let approver = AppPairingApprover(
            handler: { [weak self] request in
                guard let self else { return false }
                return await self.requestPairingApproval(request)
            },
            cancellationHandler: { [weak self] request in
                await self?.cancelPairingApproval(request)
            }
        )
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String ?? "development"
        let service = NeoAnkiAPIService(
            library: library,
            authorization: authorization,
            pairingApprover: approver,
            applicationVersion: version,
            authority: "127.0.0.1:\(port)",
            vocabularyRootURL: vocabularyRootURL
        )
        let candidate = NeoAnkiLocalAPIServer(
            service: service,
            configuration: .init(host: "127.0.0.1", port: endpointPort)
        )
        // Turning the API on is the learner's choice and is saved before the
        // first attempt. Only turning it off saves `false`: a busy port at
        // launch (for example, a previous copy still quitting) must not
        // silently switch the API off for every later launch.
        isEnabled = true
        defaults.set(true, forKey: AppPreferences.localAPIEnabled)
        do {
            try await candidate.start()
            server = candidate
            isRunning = true
            retryTask?.cancel()
            retryTask = nil
        } catch {
            await candidate.stop()
            server = nil
            isRunning = false
            diagnostic = "Port \(port) is unavailable. NeoAnki will keep trying this port and did not try another one."
            scheduleRetry()
        }
    }

    /// Retries the same port while the API stays enabled and is not running.
    private func scheduleRetry() {
        guard retryTask == nil else { return }
        let delays = retryDelays
        retryTask = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: delays[min(attempt, delays.count - 1)])
                attempt += 1
                guard let self, !Task.isCancelled else { return }
                guard self.isEnabled, !self.isRunning else { break }
                if self.isChangingState { continue }
                await self.start()
                if self.isRunning { break }
            }
            self?.retryTask = nil
        }
    }

    private func stop(persistDisabled: Bool = true) async {
        guard !isChangingState else { return }
        isChangingState = true
        defer { isChangingState = false }
        retryTask?.cancel()
        retryTask = nil
        await server?.stop()
        server = nil
        isRunning = false
        isEnabled = false
        diagnostic = nil
        resolvePairing(approved: false)
        if persistDisabled {
            defaults.set(false, forKey: AppPreferences.localAPIEnabled)
        }
    }

    private func requestPairingApproval(_ request: APIPairingRequest) async -> Bool {
        guard pairingContinuation == nil else { return false }
        return await withCheckedContinuation { continuation in
            pairingContinuation = continuation
            pendingPairing = APIPairingPrompt(request: request)
        }
    }

    private func cancelPairingApproval(_ request: APIPairingRequest) {
        guard pendingPairing?.request == request else { return }
        resolvePairing(approved: false)
    }
}
