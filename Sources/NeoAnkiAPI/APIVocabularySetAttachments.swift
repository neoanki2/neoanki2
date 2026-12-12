import Foundation
import NeoAnkiCore

// What a mined set brings besides its text, read from the same POST /v1/vocabulary-sets body as
// the draft: a structured itemSource (title, link, excerpt, and a text quote or a video moment)
// and the screenshot and audio a page uploaded through POST /v1/media.

/// A reserved upload, as `POST /v1/media` returned it.
struct APIVocabularySetMedia: Decodable {
    let reservationId: String
    let sha256: String
    let fileExtension: String
    let altText: String?
    let durationMs: Int?

    func reference(kind: MediaKind, pointer: String) throws -> MediaRef {
        guard let reservationID = UUID(uuidString: reservationId), reservationID.uuidString.lowercased() == reservationId else {
            throw APIServiceError.validation("Expected a lowercase reservation UUID.", pointer: pointer + "/reservationId")
        }
        guard sha256.count == 64, sha256.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
            throw APIServiceError.validation("Expected the lowercase SHA-256 of the upload.", pointer: pointer + "/sha256")
        }
        guard MediaValidation.allowedExtensions(for: kind).contains(fileExtension) else {
            throw APIServiceError.validation("Attach \(kind == .image ? "an image" : "audio") here.", pointer: pointer + "/fileExtension")
        }
        if let altText, altText.count > 1_000 {
            throw APIServiceError.validation("Alt text may be up to 1,000 characters.", pointer: pointer + "/altText")
        }
        return MediaRef(kind: kind, assetHash: sha256, fileExtension: fileExtension,
                        durationMs: durationMs, altText: altText).attachingReservation(reservationID)
    }
}

private struct APIVocabularySetAttachmentInput: Decodable {
    let itemSource: APIItemSource?
    let screenshot: APIVocabularySetMedia?
    let audio: APIVocabularySetMedia?
}

extension NeoAnkiAPIService {
    func decodeVocabularySetAttachments(_ request: APIRequest) throws -> VocabularySetAttachments {
        let input: APIVocabularySetAttachmentInput
        do { input = try APIJSON.decoder.decode(APIVocabularySetAttachmentInput.self, from: request.body) }
        catch { throw APIServiceError.validation("Review the itemSource, screenshot, and audio fields.") }
        return VocabularySetAttachments(
            source: try input.itemSource?.domain(pointer: "/itemSource"),
            screenshot: try input.screenshot?.reference(kind: .image, pointer: "/screenshot"),
            audio: try input.audio?.reference(kind: .audio, pointer: "/audio")
        )
    }
}
