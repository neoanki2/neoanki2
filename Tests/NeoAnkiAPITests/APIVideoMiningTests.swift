import CoreGraphics
import Foundation
import ImageIO
@testable import NeoAnkiAPI
import NeoAnkiCore
import Testing
import UniformTypeIdentifiers

// A sentence mined from a video: the page uploads the frame and the cue's audio as browser
// captures, then creates the set with both and a timestamp source, as the Chrome companion does.

private func recording() throws -> Data {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("NeoAnkiTimedMediaTests/Fixtures/chrome-tone.webm")
    return try Data(contentsOf: url)
}

private func frame() throws -> Data {
    let context = try #require(CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 0.9, green: 0.4, blue: 0.1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
    let output = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
}

private struct MiningClient {
    let api: NeoAnkiAPIService
    let store: ItemStore
    let token: String

    static func start(scopes: [String] = ["library.read", "items.write", "media.write"]) async throws -> MiningClient {
        let (api, store) = try await makeAPIAndStore()
        return MiningClient(api: api, store: store, token: try await pair(api, scopes: scopes))
    }

    func send(_ method: APIHTTPMethod, _ path: String, headers: [String: String], body: Data) async -> APIResponse {
        var all = headers
        all["Host"] = "127.0.0.1:8766"
        all["Authorization"] = "Bearer \(token)"
        return await api.handle(APIRequest(method: method, path: path, headers: all, body: body))
    }

    /// The fields a set refers to an upload by, as `POST /v1/media` returned them.
    func upload(_ body: Data, kind: String, key: String) async throws -> [String: Any] {
        let response = await send(.post, "/v1/media", headers: [
            "Idempotency-Key": key, "NeoAnki-Media-Kind": kind, "NeoAnki-Media-Capture": "browser",
        ], body: body)
        #expect(response.status == 201)
        let object = try jsonObject(response)
        return ["reservationId": object["reservationId"] as Any, "sha256": object["assetHash"] as Any,
                "fileExtension": object["fileExtension"] as Any]
    }

    func createSet(_ extra: [String: Any], key: String) async throws -> APIResponse {
        var body: [String: Any] = [
            "term": ["language": "es", "expression": "playa"], "meaning": "beach", "meaningLanguage": "en",
            "sentence": "Mañana vamos a la playa con mis primos.", "occurrence": 0,
        ]
        body.merge(extra) { _, new in new }
        return await send(.post, "/v1/vocabulary-sets", headers: ["Content-Type": "application/json", "Idempotency-Key": key],
                          body: try JSONSerialization.data(withJSONObject: body))
    }
}

private var videoSource: [String: Any] { [
    "title": "Un día en la playa", "url": "https://www.youtube.com/watch?v=fixture",
    "excerpt": "Mañana vamos a la playa con mis primos.", "locator": ["kind": "timestamp", "seconds": 83],
] }

@Test func aSetMinedFromAVideoKeepsItsFrameAudioAndMoment() async throws {
    let client = try await MiningClient.start()
    let screenshot = try await client.upload(try frame(), kind: "image", key: "frame")
    let audio = try await client.upload(try recording(), kind: "audio", key: "audio")
    let attachments: [String: Any] = ["itemSource": videoSource, "screenshot": screenshot, "audio": audio]
    let created = try await client.createSet(attachments, key: "mine-playa")
    #expect(created.status == 201)
    // The response was lost: the page sends the same request again and gets the same set.
    let retried = try await client.createSet(attachments, key: "mine-playa")
    #expect(retried.status == 201 && retried.body == created.body)

    let itemID = try #require(try jsonObject(created)["itemId"] as? String)
    let id = try #require(UUID(uuidString: itemID))
    let (item, type) = try #require(try await client.store.fetchItem(id: id))
    #expect(item.source?.url?.absoluteString == "https://www.youtube.com/watch?v=fixture")
    #expect(item.source?.locator == .timestamp(seconds: 83))
    #expect(item.source?.title == "Un día en la playa")
    #expect(item.value(for: VocabularySet.screenshotField.id)?.mediaReference?.assetHash == screenshot["sha256"] as? String)
    #expect(item.value(for: VocabularySet.audioField.id)?.mediaReference?.fileExtension == "m4a")
    #expect(VocabularySet.hasMedia(type))
    #expect(type.templates.allSatisfy { $0.layout == .mediaAside })
    #expect(try await client.store.mediaAsset(hash: try #require(audio["sha256"] as? String))?.refCount == 1)
    #expect(try await client.store.countItems(itemTypeID: VocabularySet.typeID) == 1)
}

@Test func readingModeSetsCarryATextQuoteWithoutMedia() async throws {
    let client = try await MiningClient.start(scopes: ["library.read", "items.write"])
    let created = try await client.createSet(["itemSource": [
        "title": "El mar", "url": "https://example.com/mar",
        "locator": ["kind": "textQuote", "prefix": "Ayer dijo: ", "exact": "Mañana vamos a la playa con mis primos.", "suffix": " Luego"],
    ]], key: "read-playa")
    #expect(created.status == 201)
    let itemID = try #require(try jsonObject(created)["itemId"] as? String)
    let id = try #require(UUID(uuidString: itemID))
    let (item, type) = try #require(try await client.store.fetchItem(id: id))
    #expect(item.source?.locator == .textQuote(prefix: "Ayer dijo: ", exact: "Mañana vamos a la playa con mis primos.", suffix: " Luego"))
    // Without media the library keeps the original Vocabulary Set definition.
    #expect(!VocabularySet.hasMedia(type))
}

@Test func mediaNeedTheMediaScopeAndAMatchingKind() async throws {
    let writer = try await MiningClient.start()
    let audio = try await writer.upload(try recording(), kind: "audio", key: "audio")
    let wrongKind = try await writer.createSet(["screenshot": audio], key: "wrong-kind")
    #expect(wrongKind.status == 422)
    let unknown = try await writer.createSet(["audio": [
        "reservationId": UUID().uuidString.lowercased(), "sha256": String(repeating: "a", count: 64), "fileExtension": "m4a",
    ]], key: "unknown-reservation")
    #expect(unknown.status == 422)
    #expect(try await writer.store.countItems(itemTypeID: VocabularySet.typeID) == 0)

    let textOnly = try await MiningClient.start(scopes: ["library.read", "items.write"])
    let refused = try await textOnly.createSet(["audio": audio], key: "no-scope")
    #expect(refused.status == 403)
    #expect(try jsonObject(refused)["requiredScope"] as? String == "media.write")
}
