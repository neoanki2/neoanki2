import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
@testable import NeoAnkiAPI
import Testing
import UniformTypeIdentifiers

// POST /v1/media with NeoAnki-Media-Capture: browser. NeoAnkiTimedMediaTests covers the
// conversions; these cover the contract: headers, stored formats, problems, and retries.

private func chromeRecording() throws -> Data {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("NeoAnkiTimedMediaTests/Fixtures/chrome-tone.webm")
    return try Data(contentsOf: url)
}

private func tabCapture(width: Int, height: Int) throws -> Data {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 0.2, green: 0.6, blue: 0.3, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let output = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
}

private struct CaptureClient {
    let api: NeoAnkiAPIService
    let token: String

    static func start() async throws -> CaptureClient {
        let api = try await makeAPI()
        return CaptureClient(api: api, token: try await pair(api, scopes: ["library.read", "media.write"]))
    }

    func upload(_ body: Data, kind: String, key: String, headers extra: [String: String] = [:]) async -> APIResponse {
        var headers = ["Host": "127.0.0.1:8766", "Authorization": "Bearer \(token)", "Idempotency-Key": key,
                       "NeoAnki-Media-Kind": kind, "NeoAnki-Media-Capture": "browser"]
        headers.merge(extra) { _, new in new }
        return await api.handle(APIRequest(method: .post, path: "/v1/media", headers: headers, body: body))
    }

    func download(_ reservation: APIResponse) async throws -> Data {
        let hash = try #require(try jsonObject(reservation)["assetHash"] as? String)
        let response = await api.handle(APIRequest(method: .get, path: "/v1/media/\(hash)",
                                                   headers: ["Host": "127.0.0.1:8766", "Authorization": "Bearer \(token)"],
                                                   body: Data()))
        #expect(response.status == 200)
        return response.body
    }
}

@Test func browserRecordingsAreStoredAsAAC() async throws {
    let client = try await CaptureClient.start()
    let uploaded = await client.upload(try chromeRecording(), kind: "audio", key: "cue-audio")
    #expect(uploaded.status == 201)
    let reservation = try jsonObject(uploaded)
    #expect(reservation["fileExtension"] as? String == "m4a")
    #expect(reservation["kind"] as? String == "audio")

    let bytes = try await client.download(uploaded)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
    try bytes.write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let audio = try AVAudioFile(forReading: file)
    #expect(audio.processingFormat.channelCount == 1)
    #expect(abs(Double(audio.length) / audio.processingFormat.sampleRate - 1.86) < 0.25)

    let retry = await client.upload(try chromeRecording(), kind: "audio", key: "cue-audio")
    #expect(retry.status == 201 && retry.body == uploaded.body)
}

@Test func browserFramesAreCutToTheVideoAndStoredAsJPEG() async throws {
    let client = try await CaptureClient.start()
    let tab = try tabCapture(width: 2_400, height: 1_600)
    let uploaded = await client.upload(tab, kind: "image", key: "cue-frame", headers: ["NeoAnki-Media-Crop": "100,200,1920,1080"])
    #expect(uploaded.status == 201)
    #expect(try jsonObject(uploaded)["fileExtension"] as? String == "jpg")
    let bytes = try await client.download(uploaded)
    let image = try #require(CGImageSourceCreateWithData(bytes as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
    #expect(image.width == 1_280 && image.height == 720)

    // The crop is part of the request: reusing the key for another crop is a conflict.
    let other = await client.upload(tab, kind: "image", key: "cue-frame", headers: ["NeoAnki-Media-Crop": "0,0,1920,1080"])
    #expect(other.status == 409)
}

@Test func browserCapturesTheAppCannotUseAreRefused() async throws {
    let client = try await CaptureClient.start()
    let notWebM = await client.upload(Data("RIFF....WAVEfmt ".utf8), kind: "audio", key: "a")
    #expect(try notWebM.status == 422 && jsonObject(notWebM)["code"] as? String == "unreadable_recording")
    let outside = await client.upload(try tabCapture(width: 200, height: 100), kind: "image", key: "b",
                                      headers: ["NeoAnki-Media-Crop": "400,0,100,100"])
    #expect(try outside.status == 422 && jsonObject(outside)["code"] as? String == "crop_outside_image")
    let notImage = await client.upload(Data("hello".utf8), kind: "image", key: "c")
    #expect(try notImage.status == 422 && jsonObject(notImage)["code"] as? String == "unreadable_image")
    let video = await client.upload(Data([0, 0, 0, 0x18]), kind: "video", key: "d")
    #expect(video.status == 422)
    let badCrop = await client.upload(try tabCapture(width: 200, height: 100), kind: "image", key: "e",
                                      headers: ["NeoAnki-Media-Crop": "a,b,c,d"])
    #expect(badCrop.status == 422)
    let meta = await client.api.handle(APIRequest(method: .get, path: "/v1/meta", headers: ["Host": "127.0.0.1:8766"], body: Data()))
    #expect(try (jsonObject(meta)["capabilities"] as? [String])?.contains("media.browser-captures") == true)
}
