import CoreGraphics
import Foundation
import NeoAnkiCore
import NeoAnkiTimedMedia

// Media a browser page captured while mining a video: the cue's audio as `MediaRecorder` wrote it
// (WebM with Opus) and the video's frame (PNG or JPEG, possibly the whole tab). The app makes them
// into what the library stores, so the companion never transcodes or resizes anything.

/// Headers of `POST /v1/media` for browser captures.
enum APIBrowserCapture {
    /// `browser` marks the body as a browser capture to normalize.
    static let header = "neoanki-media-capture"
    /// `x,y,width,height` in the image's pixels: the video's place in a whole-tab capture.
    static let cropHeader = "neoanki-media-crop"

    struct Request: Equatable {
        let crop: CGRect?

        /// The capture headers as they enter the idempotency hash.
        var hashLine: String {
            guard let crop else { return "browser" }
            return "browser crop=\(crop.minX),\(crop.minY),\(crop.width),\(crop.height)"
        }
    }

    static func request(_ request: APIRequest, kind: MediaKind) throws -> Request? {
        guard let value = request.header(header) else {
            guard request.header(cropHeader) == nil else {
                throw APIServiceError.validation("NeoAnki-Media-Crop applies only to NeoAnki-Media-Capture: browser.")
            }
            return nil
        }
        guard value.trimmingCharacters(in: .whitespaces).lowercased() == "browser" else {
            throw APIServiceError.validation("NeoAnki-Media-Capture must be browser.")
        }
        guard kind == .audio || kind == .image else {
            throw APIServiceError.validation("Browser captures are audio or image.")
        }
        var crop: CGRect?
        if let text = request.header(cropHeader) {
            guard kind == .image, let rect = BrowserImage.crop(text) else {
                throw APIServiceError.validation("NeoAnki-Media-Crop must be x,y,width,height in pixels of an image.")
            }
            crop = rect
        }
        return Request(crop: crop)
    }

    /// The stored bytes for a capture: AAC `.m4a` audio, or a JPEG frame.
    static func normalized(_ data: Data, kind: MediaKind, request: Request) async throws -> Data {
        let result: Result<Data, APIServiceError> = await Task.detached(priority: .userInitiated) {
            switch kind {
            case .audio:
                do throws(BrowserAudioError) { return .success(try BrowserAudio.m4a(fromWebM: data)) }
                catch { return .failure(problem(error)) }
            default:
                do throws(BrowserImageError) { return .success(try BrowserImage.jpeg(from: data, crop: request.crop)) }
                catch { return .failure(problem(error)) }
            }
        }.value
        return try result.get()
    }

    private static func problem(_ error: BrowserAudioError) -> APIServiceError {
        switch error {
        case .tooLong:
            .problem(status: 422, code: "recording_too_long", title: "Recording too long",
                     detail: "Browser recordings may be up to \(Int(BrowserAudio.maximumSeconds)) seconds.")
        case .empty:
            .problem(status: 422, code: "unreadable_recording", title: "Unreadable recording",
                     detail: "The recording has no audio.")
        default:
            .problem(status: 422, code: "unreadable_recording", title: "Unreadable recording",
                     detail: "The recording isn't WebM audio with Opus, as Chrome records it.")
        }
    }

    private static func problem(_ error: BrowserImageError) -> APIServiceError {
        switch error {
        case .cropOutside:
            .problem(status: 422, code: "crop_outside_image", title: "Crop outside the image",
                     detail: "NeoAnki-Media-Crop must lie within the captured image.")
        default:
            .problem(status: 422, code: "unreadable_image", title: "Unreadable image",
                     detail: "The capture isn't a PNG or JPEG image.")
        }
    }
}
