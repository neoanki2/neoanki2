import Foundation
import NeoAnkiApplication
import Testing
@testable import NeoAnkiFeatures

@Suite struct WorkersAIContextGeneratorTests {
    private let target = ContextTarget(expression: "take off", language: "EN_us", meaning: "remove", packID: "private-pack")
    private let endpoint = URL(string: "https://examples.invalid/v1/examples")!

    @Test func onlyAConfiguredHTTPSGenerationEndpointIsAccepted() {
        #expect(ContextGenerationSettings.endpoint(from: endpoint.absoluteString) == endpoint)
        #expect(ContextGenerationSettings.endpoint(from: "$(NEOANKI_WORKERS_AI_URL)") == nil)
        #expect(ContextGenerationSettings.endpoint(from: "http://examples.invalid/v1/examples") == nil)
        #expect(ContextGenerationSettings.endpoint(from: "https://user:secret@examples.invalid/v1/examples") == nil)
        #expect(ContextGenerationSettings.endpoint(from: "https://examples.invalid/v1/examples?key=value") == nil)
    }

    @Test func selectsTheOnlineGeneratorOnlyWhenConfiguredAndEnabled() async {
        let local = CapabilityStub(reason: "local")
        let online = CapabilityStub(reason: "online")
        let disabled = PreferredContextGenerator(onDevice: local, workersAI: online, isEnabled: { false })
        let enabled = PreferredContextGenerator(onDevice: local, workersAI: online, isEnabled: { true })
        let unconfigured = PreferredContextGenerator(onDevice: local, workersAI: nil, isEnabled: { true })
        #expect(await disabled.availability(language: "en") == .unavailable("local"))
        #expect(await enabled.availability(language: "en") == .unavailable("online"))
        #expect(await unconfigured.availability(language: "en") == .unavailable("local"))
    }

    @Test func validatesOnlineExamplesAndSendsOnlyGenerationInputs() async throws {
        let generator = WorkersAIContextGenerator(endpoint: endpoint) { request in
            #expect(request.url == endpoint)
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            let body = try #require(request.httpBody)
            let parameters = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(Set(parameters.keys) == ["expression", "meaning", "language", "count", "simpler", "excluding", "correctingInvalidOutput"])
            #expect(parameters["expression"] as? String == "take off")
            #expect(parameters["language"] as? String == "en-US")
            return (Data(#"{"language":"en","examples":[{"sentence":"Please take off your coat.","meaning":"remove clothing"}]}"#.utf8), 200)
        }
        let examples = try await generator.examples(for: target, count: 1, excluding: [], simpler: false)
        #expect(examples.count == 1)
        let example = try #require(examples.first)
        #expect(example.provenance.sourceName == "Cloudflare Workers AI")
        #expect(example.sentence == "Please take off your coat.")
        #expect(ContextOccurrences.validated(example.spans, in: example.sentence))
    }

    @Test func handlesRateLimitsWithoutTryingAnAdditionalRequest() async {
        let requests = Requests()
        let generator = WorkersAIContextGenerator(endpoint: endpoint) { _ in
            await requests.record()
            return (Data(), 429)
        }
        await #expect(throws: ContextAuthoringError.self) {
            try await generator.examples(for: target, count: 1, excluding: [], simpler: false)
        }
        #expect(await requests.count == 1)
    }
}

private struct CapabilityStub: ContextGenerating {
    let reason: String
    func availability(language: String) async -> ContextCapability { .unavailable(reason) }
    func examples(for target: ContextTarget, count: Int, excluding: [String], simpler: Bool) async throws -> [ContextExample] { [] }
}

private actor Requests {
    private(set) var count = 0
    func record() { count += 1 }
}
