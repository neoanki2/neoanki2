import Foundation
import NeoAnkiApplication

public enum ContextGenerationSettings {
    public static let workersAIEnabledKey = "workersAIContextGenerationEnabled"

    public static var workersAIEndpoint: URL? {
        endpoint(from: Bundle.main.object(forInfoDictionaryKey: "NeoAnkiWorkersAIURL") as? String)
    }

    static func endpoint(from value: String?) -> URL? {
        guard let value,
              let components = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil, components.path == "/v1/examples" else { return nil }
        return components.url
    }
}

public struct PreferredContextGenerator: ContextGenerating {
    private let onDevice: any ContextGenerating
    private let workersAI: (any ContextGenerating)?
    private let isEnabled: @Sendable () -> Bool

    public init() {
        self.init(
            onDevice: AppleContextGenerator(),
            workersAI: ContextGenerationSettings.workersAIEndpoint.map(WorkersAIContextGenerator.init(endpoint:)),
            isEnabled: { UserDefaults.standard.bool(forKey: ContextGenerationSettings.workersAIEnabledKey) }
        )
    }

    init(onDevice: any ContextGenerating, workersAI: (any ContextGenerating)?, isEnabled: @escaping @Sendable () -> Bool) {
        self.onDevice = onDevice
        self.workersAI = workersAI
        self.isEnabled = isEnabled
    }

    private var selected: any ContextGenerating {
        if isEnabled(), let workersAI { return workersAI }
        return onDevice
    }

    public func availability(language: String) async -> ContextCapability {
        await selected.availability(language: language)
    }

    public func examples(for target: ContextTarget, count: Int, excluding: [String], simpler: Bool) async throws -> [ContextExample] {
        try await selected.examples(for: target, count: count, excluding: excluding, simpler: simpler)
    }
}

struct WorkersAIContextGenerator: ContextGenerating {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    private static let maximumBodyBytes = 12_288
    private static let maximumResponseBytes = 16_384
    private let endpoint: URL
    private let transport: Transport

    init(endpoint: URL) {
        self.init(endpoint: endpoint, transport: Self.send)
    }

    init(endpoint: URL, transport: @escaping Transport) {
        self.endpoint = endpoint
        self.transport = transport
    }

    func availability(language: String) async -> ContextCapability { .available }

    func examples(for target: ContextTarget, count: Int, excluding: [String], simpler: Bool) async throws -> [ContextExample] {
        var provenance = ContextProvenance(origin: .generated, sourceName: "Cloudflare Workers AI")
        provenance.promptVersion = 1
        return try await ContextGeneratedCollector.examples(for: target, count: count, excluding: excluding, provenance: provenance) { request in
            let input = ContextGenerationInput(
                expression: String(target.expression.prefix(200)),
                meaning: String(target.meaning.prefix(800)),
                language: ContextGeneratedValidation.languageCode(request.languageHint) ?? "und",
                count: request.count,
                simpler: simpler,
                excluding: request.excluding.suffix(4).map { String($0.prefix(500)) },
                correctingInvalidOutput: request.isCorrection
            )
            return try await generate(input)
        }
    }

    private func generate(_ input: ContextGenerationInput) async throws -> ContextGeneratedBatch {
        let body = try JSONEncoder().encode(input)
        guard body.count <= Self.maximumBodyBytes else {
            throw ContextAuthoringError.message("Shorten the word or meaning and try again.")
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        let (data, status): (Data, Int)
        do {
            (data, status) = try await transport(request)
        } catch {
            try Task.checkCancellation()
            throw ContextAuthoringError.message("Couldn’t reach Cloudflare Workers AI. Check your connection and try again.")
        }
        try Task.checkCancellation()
        if status == 429 {
            throw ContextAuthoringError.message("Cloudflare Workers AI reached its request limit. Try again later.")
        }
        guard status == 200 else {
            throw ContextAuthoringError.message("Cloudflare Workers AI couldn’t create this example. Try again or enter a sentence.")
        }
        guard let result = try? JSONDecoder().decode(Response.self, from: data),
              let language = ContextGeneratedValidation.languageCode(result.language) else {
            throw ContextAuthoringError.message("Cloudflare Workers AI returned an unreadable example.")
        }
        return ContextGeneratedBatch(language: language, candidates: result.examples)
    }

    private struct Response: Decodable {
        let language: String
        let examples: [ContextGeneratedCandidate]
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 25
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private static func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard response.statusCode == 200 else { return (Data(), response.statusCode) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumResponseBytes else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return (data, response.statusCode)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
