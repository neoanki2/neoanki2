import Foundation
import NeoAnkiCore
import NeoAnkiTimedMedia

package enum APIOpenAPI {
    /// The OpenAPI document and the typed endpoints it is rendered from, built together by
    /// `add` so neither is derived from the other.
    private static let contract: (document: Data, endpoints: [APIEndpointDefinition]) = {
        let publicSecurity: [[String: [String]]] = []
        var paths: [String: Any] = [:]
        var endpoints: [APIEndpointDefinition] = []

        func group(for path: String) -> APIEndpointGroup {
            if ["/health", "/v1/meta", "/v1/openapi.json"].contains(path) {
                return .discovery
            }
            if path == "/v1/pairings" || path.hasPrefix("/v1/clients/") {
                return .authentication
            }
            if path.hasPrefix("/v1/deck") { return .decks }
            if path.hasPrefix("/v1/item-types") { return .itemTypes }
            if path.hasPrefix("/v1/items") || path.hasPrefix("/v1/tags")
                || path == "/v1/tag-renames"
            {
                return .items
            }
            if path.hasPrefix("/v1/cards") || path.hasPrefix("/v1/study-sessions")
                || path.hasPrefix("/v1/reviews")
            {
                return .study
            }
            if path.hasPrefix("/v1/scheduling") { return .scheduling }
            if path.hasPrefix("/v1/study-responses") || path.hasPrefix("/v1/media") {
                return .responses
            }
            if path.hasPrefix("/v1/vocabulary") || path.hasPrefix("/v1/known-words") || path.hasPrefix("/v1/reading/")
                || path == "/v1/language-pairs"
            {
                return .vocabulary
            }
            if path.hasPrefix("/v1/imports") || path.hasPrefix("/v1/exports") {
                return .transfers
            }
            return .events
        }

        func summary(for operationID: String) -> String {
            var words = ""
            for character in operationID {
                if character.isUppercase, !words.isEmpty { words.append(" ") }
                words.append(character.lowercased())
            }
            return words.prefix(1).uppercased() + words.dropFirst()
        }

        func parameterDescription(_ name: String, location: String) -> String {
            switch (location, name) {
            case ("path", "id"): "Resource identifier."
            case ("path", "fileId"): "Staged file identifier."
            case ("path", "reviewLogId"): "Review-log identifier."
            case ("path", "sha256"): "Lowercase SHA-256 content digest."
            case ("query", "cursor"): "Opaque cursor returned by the preceding page."
            case ("query", "limit"): "Maximum number of results to return."
            case ("query", "after"): "Return durable changes after this cursor."
            case ("query", "query"): "Search text."
            case ("query", "expression"): "Spelling to match as a reader would. Requires language."
            case ("query", "since"): "Version of a snapshot the caller already holds."
            case ("query", "offset"): "Number of most frequent words to skip."
            case ("query", "sample"): "Number of evenly spaced words to return from the band."
            default: "The \(name) \(location) parameter."
            }
        }

        func add(
            _ path: String,
            _ method: APIHTTPMethod,
            _ handler: APIEndpointHandler,
            authorization: APIEndpointAuthorization = .publicAccess,
            success: Int = 200,
            request: String? = nil,
            response: String? = "Resource",
            requestContentType: String = "application/json",
            responseContentType: String = "application/json",
            query: [String] = [],
            requiredQuery: Set<String> = [],
            successHeaders: [String: Any] = [:]
        ) {
            let operationID = handler.rawValue
            let methodName = method.rawValue.lowercased()
            let scope = authorization.requiredScope
            let isProtectedMutation = authorization.isProtected
                && APIEndpointDefinition.changesLibrary(pathTemplate: path, method: method)
            var operationResponses = responses(
                success: success,
                schema: response,
                contentType: responseContentType
            )
            var responseHeaders = successHeaders
            if isProtectedMutation {
                responseHeaders["X-NeoAnki-Change-Cursor"] = [
                    "description": "Last durable cursor when the operation committed library changes.",
                    "required": false,
                    "schema": ["type": "integer", "minimum": 1],
                ]
            }
            if !responseHeaders.isEmpty,
               var successResponse = operationResponses[String(success)] as? [String: Any]
            {
                successResponse["headers"] = responseHeaders
                operationResponses[String(success)] = successResponse
            }
            let description = "\(summary(for: operationID)) through the loopback-only NeoAnki API."
                + (handler.additionalDescription.map { " " + $0 } ?? "")
            var operation: [String: Any] = [
                "operationId": operationID,
                "summary": summary(for: operationID),
                "description": description,
                "tags": [group(for: path).rawValue],
                "responses": operationResponses,
                "security": scope == nil ? publicSecurity : [["bearerAuth": []]],
                "x-codeSamples": [[
                    "lang": "Shell",
                    "label": "curl",
                    "source": "curl --request \(method.rawValue) http://127.0.0.1:8766\(path)",
                ]],
            ]
            if let scope { operation["x-required-scope"] = scope }
            if let request {
                operation["requestBody"] = [
                    "required": true,
                    "description": "Request payload for \(summary(for: operationID).lowercased()).",
                    "content": [requestContentType: ["schema": reference(request)]],
                ]
            }
            let names = path.split(separator: "{").dropFirst().compactMap {
                $0.split(separator: "}").first.map(String.init)
            }
            var parameters: [[String: Any]] = names.map { name in
                    let schema: [String: Any]
                    switch name {
                    case "id" where path.contains("/vocabulary-packs/"):
                        schema = ["type": "string", "minLength": 1, "maxLength": 65_536]
                    case "entryId":
                        schema = ["type": "string", "minLength": 1, "maxLength": 65_536]
                    case "id", "fileId", "reviewLogId":
                        schema = [
                            "type": "string", "format": "uuid",
                            "pattern": "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$",
                        ]
                    case "sha256":
                        schema = ["type": "string", "pattern": "^[0-9a-f]{64}$"]
                    default:
                        schema = ["type": "string"]
                    }
                    return [
                        "name": name, "in": "path", "required": true,
                        "description": parameterDescription(name, location: "path"),
                        "schema": schema,
                    ] as [String: Any]
                }
            parameters += query.map { name in
                var schema: [String: Any] = ["type": "string"]
                if name == "limit" {
                    schema = [
                        "type": "integer", "minimum": 1,
                        "maximum": path == "/v1/changes" ? 1_000
                            : path.contains("/vocabulary-packs/{id}/entries") ? 500
                            : path.hasSuffix("/frequency-band") ? 20_000 : 200,
                    ]
                }
                if name == "offset" {
                    schema = ["type": "integer", "minimum": 0]
                }
                if name == "sample" {
                    schema = ["type": "integer", "minimum": 1, "maximum": 20_000]
                }
                if name == "mode" {
                    schema = ["type": "string", "enum": ["exact", "prefix"]]
                }
                if ["query", "language", "path", "expression", "since"].contains(name) {
                    schema["minLength"] = 1
                    schema["maxLength"] = 65_536
                }
                if ["includeDescendants", "isSuspended"].contains(name) {
                    schema = ["type": "boolean"]
                }
                return [
                    "name": name, "in": "query",
                    "description": parameterDescription(name, location: "query"),
                    "required": requiredQuery.contains(name), "schema": schema,
                ]
            }
            if isProtectedMutation {
                let required = [
                    "POST /v1/items", "POST /v1/items/bulk", "POST /v1/reviews",
                    "POST /v1/known-words/judgments", "POST /v1/vocabulary-sets",
                    "POST /v1/known-words/judgment-batches",
                    "POST /v1/known-words/judgment-batches/{id}/undo",
                    "POST /v1/media", "POST /v1/cards/{id}/resets",
                    "DELETE /v1/study-responses/{id}",
                    "POST /v1/deck-deletion-plans/{id}/commits",
                    "POST /v1/deck-reset-plans/{id}/commits",
                    "POST /v1/imports/{id}/commits",
                    "POST /v1/vocabulary-pack-imports/{id}/commits",
                ].contains("\(method.rawValue) \(path)")
                parameters.append([
                    "name": "Idempotency-Key", "in": "header", "required": required,
                    "description": "Caller-generated key used to replay a mutation safely.",
                    "schema": ["type": "string", "minLength": 1, "maxLength": 256],
                ])
            }
            let needsIfMatch = scope != nil && (
                [.put, .patch, .delete].contains(method)
                    || path.hasSuffix("/resets")
                    || path.hasSuffix("/commits")
                    || path == "/v1/tag-renames"
                    || path.hasSuffix("/reverts")
            )
            if needsIfMatch {
                parameters.append([
                    "name": "If-Match", "in": "header", "required": true,
                    "description": "Current quoted resource revision.",
                    "schema": ["type": "string", "pattern": "^\\\"revision-[0-9]+\\\"$"],
                ])
            }
            if path == "/v1/item-types/{id}", method == .put {
                parameters.append([
                    "name": "NeoAnki-Impact-Token", "in": "header", "required": false,
                    "description": "Confirmation token returned after inspecting a destructive schema edit.",
                    "schema": ["type": "string"],
                ])
            }
            if path == "/v1/media", method == .post {
                parameters += [
                    ["name": "NeoAnki-Media-Kind", "in": "header", "required": true,
                     "description": "Declared kind of the uploaded media.",
                     "schema": ["type": "string", "enum": ["audio", "image", "gif", "video"]]],
                    ["name": "NeoAnki-Alt-Text", "in": "header", "required": false,
                     "description": "Accessible description stored with the media.",
                     "schema": ["type": "string"]],
                    ["name": "NeoAnki-Media-Capture", "in": "header", "required": false,
                     "description": "browser: the body is a browser capture the app normalizes. Audio is a WebM recording with Opus, stored as AAC .m4a; an image is a PNG or JPEG frame, stored as JPEG no larger than 1280 pixels.",
                     "schema": ["type": "string", "enum": ["browser"]]],
                    ["name": "NeoAnki-Media-Crop", "in": "header", "required": false,
                     "description": "x,y,width,height in pixels from the top left: the part of a browser image capture to keep, such as the video in a whole-tab capture.",
                     "schema": ["type": "string", "pattern": "^[0-9.]+,[0-9.]+,[0-9.]+,[0-9.]+$"]],
                ]
            }
            if path == "/v1/events" {
                parameters.append([
                    "name": "Last-Event-ID", "in": "header", "required": false,
                    "description": "Last durable event cursor received by an SSE client.",
                    "schema": ["type": "integer", "minimum": 0],
                ])
            }
            if !parameters.isEmpty {
                operation["parameters"] = parameters
            }
            var pathItem = paths[path] as? [String: Any] ?? [:]
            pathItem[methodName] = operation
            paths[path] = pathItem
            endpoints.append(APIEndpointDefinition(
                pathTemplate: path,
                method: method,
                handler: handler,
                group: group(for: path),
                summary: summary(for: operationID),
                description: description,
                requiredScope: scope,
                parameters: parameters.map {
                    APIEndpointParameter(
                        name: $0["name"] as? String ?? "",
                        location: $0["in"] as? String ?? "",
                        isRequired: $0["required"] as? Bool ?? false,
                        description: $0["description"] as? String ?? ""
                    )
                },
                acceptsRequestBody: request != nil,
                successStatus: success,
                requestSchema: request,
                responseSchema: response,
                successHeaders: responseHeaders.keys.sorted(),
                errorResponses: operationResponses.keys.filter { $0 != String(success) }.sorted()
            ))
        }

        let vocabularyETagHeader: [String: Any] = [
            "description": "Current immutable pack or import-job revision.",
            "required": true,
            "schema": ["type": "string", "pattern": "^\\\"revision-[0-9]+\\\"$"],
        ]
        let vocabularyLocationHeader: [String: Any] = [
            "description": "Canonical relative URL of the created job or installed pack.",
            "required": true,
            "schema": ["type": "string"],
        ]
        let vocabularyMediaHeaders: [String: Any] = [
            "Content-Length": [
                "description": "Validated media byte count.", "required": true,
                "schema": ["type": "integer", "minimum": 0],
            ],
            "Digest": [
                "description": "Validated vocabulary manifest SHA-256 digest.", "required": true,
                "schema": ["type": "string", "pattern": "^sha-256=[0-9a-f]{64}$"],
            ],
            "Accept-Ranges": [
                "description": "Vocabulary media is not range-addressable.", "required": true,
                "schema": ["type": "string", "const": "none"],
            ],
        ]
        let contractHeaders: [String: Any] = [
            "ETag": [
                "description": "Strong validator derived from the exact OpenAPI bytes.",
                "required": true,
                "schema": ["type": "string"],
            ],
            "X-NeoAnki-Contract-Digest": [
                "description": "SHA-256 digest shared by runtime and published API artifacts.",
                "required": true,
                "schema": ["type": "string", "pattern": "^sha256:[0-9a-f]{64}$"],
            ],
        ]

        add("/health", .get, .health, success: 200, response: "Health")
        add("/v1/meta", .get, .meta, response: "Meta")
        add(
            "/v1/openapi.json", .get, .openapi,
            response: "OpenAPIDocument", successHeaders: contractHeaders
        )
        add("/v1/pairings", .post, .pair, success: 201, request: "PairingInput", response: "PairingResult")
        add("/v1/clients/current", .get, .currentClient, authorization: .authenticated, response: "Client")
        add("/v1/clients/current", .delete, .revokeCurrentClient, authorization: .authenticated, success: 204, response: nil)

        add("/v1/decks", .get, .listDecks, authorization: .scope(.libraryRead), response: "DeckCollection", query: ["cursor", "limit"])
        add("/v1/decks", .post, .createDeck, authorization: .scope(.decksWrite), success: 201, request: "CreateDeckInput", response: "Deck")
        add("/v1/decks/{id}", .get, .getDeck, authorization: .scope(.libraryRead), response: "Deck")
        add("/v1/decks/{id}", .patch, .updateDeck, authorization: .scope(.decksWrite), request: "UpdateDeckInput", response: "Deck")
        add("/v1/deck-deletion-plans", .post, .createDeckDeletionPlan, authorization: .scope(.decksWrite), success: 201, request: "CreateDeckDeletionPlanInput", response: "DeckDeletionPlan")
        add("/v1/deck-deletion-plans/{id}/commits", .post, .commitDeckDeletionPlan, authorization: .scope(.decksWrite), request: "ConfirmInput", response: "DeckDeletionCommitResult")
        add("/v1/deck-reset-plans", .post, .createDeckResetPlan, authorization: .scope(.studyReview), success: 201, request: "DeckIdentifierInput", response: "DeckResetPlan")
        add("/v1/deck-reset-plans/{id}/commits", .post, .commitDeckResetPlan, authorization: .scope(.studyReview), request: "RequiredConfirmInput", response: "DeckResetCommitResult")
        add("/v1/decks/{id}/item-type-policy", .get, .deckItemTypePolicy, authorization: .scope(.libraryRead), response: "ItemTypePolicy")

        add("/v1/decks/{id}/item-type-policy", .put, .setDeckItemTypePolicy, authorization: .scope(.schemasWrite), request: "DeckItemTypePolicyInput", response: "ItemTypePolicy")
        add("/v1/item-types/{id}/availability", .put, .setItemTypeAvailability, authorization: .scope(.schemasWrite), request: "ItemTypeAvailabilityInput", response: "ItemType")
        add("/v1/item-types", .get, .listItemTypes, authorization: .scope(.libraryRead), response: "ItemTypeCollection", query: ["cursor", "limit", "deckId", "scope"])
        add("/v1/item-types", .post, .createItemType, authorization: .scope(.schemasWrite), success: 201, request: "ItemTypeInput", response: "ItemType")
        add("/v1/item-types/validate", .post, .validateItemType, authorization: .scope(.schemasWrite), success: 204, request: "ItemTypeInput", response: nil)
        add("/v1/item-types/{id}", .get, .getItemType, authorization: .scope(.libraryRead), response: "ItemType")
        add("/v1/item-types/{id}", .put, .replaceItemType, authorization: .scope(.schemasWrite), request: "ItemTypeInput", response: "ItemType")
        add("/v1/item-types/{id}", .delete, .deleteItemType, authorization: .scope(.schemasWrite), success: 204, response: nil)
        add("/v1/item-types/{id}/duplicate", .post, .duplicateItemType, authorization: .scope(.schemasWrite), success: 201, request: "DuplicateItemTypeInput", response: "ItemType")

        add("/v1/items", .get, .listItems, authorization: .scope(.libraryRead), response: "ItemCollection", query: ["cursor", "limit", "deckId", "includeDescendants", "itemTypeId", "tag", "text", "schedulePhase", "dueBefore", "createdAfter", "updatedAfter"])
        add("/v1/items", .post, .createItem, authorization: .scope(.itemsWrite), success: 201, request: "CreateItemInput", response: "Item")
        add("/v1/items/validate", .post, .validateItem, authorization: .scope(.itemsWrite), success: 204, request: "CreateItemInput", response: nil)
        add("/v1/items/bulk", .post, .bulkItems, authorization: .scope(.itemsWrite), request: "BulkItemsInput", response: "BulkItemsResult")
        add("/v1/items/{id}", .get, .getItem, authorization: .scope(.libraryRead), response: "Item")
        add("/v1/items/{id}", .put, .replaceItem, authorization: .scope(.itemsWrite), request: "ReplaceItemInput", response: "Item")
        add("/v1/items/{id}", .delete, .deleteItem, authorization: .scope(.itemsWrite), success: 204, response: nil)
        add("/v1/items/{id}/duplicate-checks", .post, .duplicateChecks, authorization: .scope(.libraryRead), request: "EmptyObject", response: "DuplicateCheckResult")
        add("/v1/item-duplicate-checks", .post, .candidateDuplicateChecks, authorization: .scope(.libraryRead), request: "CreateItemInput", response: "DuplicateCheckResult")
        add("/v1/tags", .get, .listTags, authorization: .scope(.libraryRead), response: "TagCollection", query: ["cursor", "limit"])
        add("/v1/tag-renames", .post, .renameTag, authorization: .scope(.itemsWrite), request: "RenameTagInput", response: "MutationCount")
        add("/v1/tags/{encodedTag}", .delete, .removeTag, authorization: .scope(.itemsWrite), success: 204, response: nil)

        add("/v1/cards", .get, .listCards, authorization: .scope(.libraryRead), response: "CardCollection", query: ["cursor", "limit", "itemId", "deckId", "includeDescendants", "templateId", "phase", "isSuspended", "dueBefore"])
        add("/v1/cards/{id}", .get, .getCard, authorization: .scope(.libraryRead), response: "Card")
        add("/v1/cards/{id}", .patch, .patchCard, authorization: .scope(.studyReview), request: "PatchCardInput", response: "Card")
        add("/v1/cards/{id}/content", .get, .cardContent, authorization: .scope(.libraryRead), response: "StudyCard")
        add("/v1/cards/{id}/review-preview", .get, .reviewPreview, authorization: .scope(.libraryRead), response: "RatingPreviewArray")
        add("/v1/cards/{id}/scheduling-explanation", .get, .schedulingExplanation, authorization: .scope(.libraryRead), response: "SchedulingExplanation")
        add("/v1/cards/{id}/resets", .post, .resetCard, authorization: .scope(.studyReview), request: "RequiredConfirmInput", response: "Card")
        add("/v1/scheduling/health", .get, .schedulingHealth, authorization: .scope(.libraryRead), response: "SchedulingHealth")
        add("/v1/scheduling/parameter-sets", .get, .listSchedulingParameterSets, authorization: .scope(.libraryRead), response: "FSRSParameterSetArray")
        add("/v1/scheduling/optimization-runs", .get, .listSchedulingOptimizationRuns, authorization: .scope(.libraryRead), response: "FSRSOptimizationRunArray", query: ["limit"])

        add("/v1/study-sessions", .post, .createStudySession, authorization: .scope(.studyReview), success: 201, request: "CreateStudySessionInput", response: "StudySession")
        add("/v1/study-sessions/{id}", .get, .getStudySession, authorization: .scope(.studyReview), response: "StudySession")
        add("/v1/study-sessions/{id}", .delete, .endStudySession, authorization: .scope(.studyReview), success: 204, response: nil)
        add("/v1/study-sessions/{id}/next", .post, .nextStudyCard, authorization: .scope(.studyReview), response: "StudyCard")
        add("/v1/study-sessions/{id}/skips", .post, .skipStudyCard, authorization: .scope(.studyReview), success: 204, request: "SkipStudyCardInput", response: nil)
        add("/v1/reviews", .post, .submitReview, authorization: .scope(.studyReview), success: 201, request: "SubmitReviewInput", response: "ReviewResult")
        add("/v1/reviews/{reviewLogId}/reverts", .post, .revertReview, authorization: .scope(.studyReview), success: 204, response: nil)

        add("/v1/study-responses", .get, .listStudyResponses, authorization: .scope(.studyResponsesRead), response: "StudyResponseCollection", query: ["cursor", "limit", "cardId", "itemId", "tag", "createdAfter"])
        add("/v1/study-responses/{id}", .get, .getStudyResponse, authorization: .scope(.studyResponsesRead), response: "StudyResponse")
        add("/v1/study-responses/{id}", .delete, .deleteStudyResponse, authorization: .scope(.studyResponsesDelete), success: 204, response: nil)
        add("/v1/study-responses/{id}/content", .get, .downloadStudyResponse, authorization: .scope(.studyResponsesRead), response: "Binary", responseContentType: "audio/mp4")
        add("/v1/study-responses/{id}/content", .head, .headStudyResponse, authorization: .scope(.studyResponsesRead), response: nil, responseContentType: "audio/mp4")

        add("/v1/media", .post, .uploadMedia, authorization: .scope(.mediaWrite), success: 201, request: "Binary", response: "MediaReservation", requestContentType: "application/octet-stream")
        add("/v1/media/{sha256}", .head, .headMedia, authorization: .scope(.libraryRead), response: nil, responseContentType: "application/octet-stream")
        add("/v1/media/{sha256}", .get, .downloadMedia, authorization: .scope(.libraryRead), response: "Binary", responseContentType: "application/octet-stream")
        add("/v1/media/{sha256}/metadata", .get, .mediaMetadata, authorization: .scope(.libraryRead), response: "MediaMetadata")

        add("/v1/known-words", .get, .listKnownWords, authorization: .scope(.knownWordsRead), response: "KnownWordCollection", query: ["language", "expression", "limit", "cursor"])
        add("/v1/known-words/snapshot", .get, .getKnownWordsSnapshot, authorization: .scope(.knownWordsRead), response: "KnownWordsSnapshot", query: ["language", "since"], requiredQuery: ["language"])
        add("/v1/known-words/judgments", .post, .recordVocabularyJudgment, authorization: .scope(.knownWordsWrite), request: "VocabularyJudgmentInput", response: "VocabularyJudgmentChange")
        add("/v1/known-words/judgment-batches", .post, .recordVocabularyJudgmentBatch, authorization: .scope(.knownWordsWrite), success: 201, request: "VocabularyJudgmentBatchInput", response: "VocabularyJudgmentBatchReceipt")
        add("/v1/known-words/judgment-batches/{id}/undo", .post, .undoVocabularyJudgmentBatch, authorization: .scope(.knownWordsWrite), response: "VocabularyJudgmentBatchReceipt")
        add("/v1/vocabulary-sets", .post, .createVocabularySet, authorization: .scope(.itemsWrite), success: 201, request: "VocabularySetInput", response: "VocabularySetReceipt")

        add("/v1/vocabulary-packs", .get, .listVocabularyPacks, authorization: .scope(.vocabularyRead), response: "VocabularyPackCollection")
        add("/v1/language-pairs", .get, .listLanguagePairs, authorization: .scope(.vocabularyRead), response: "LanguagePairCollection")
        add("/v1/vocabulary-packs/{id}", .get, .getVocabularyPack, authorization: .scope(.vocabularyRead), response: "VocabularyPack", successHeaders: ["ETag": vocabularyETagHeader])
        add("/v1/vocabulary-packs/{id}", .delete, .deleteVocabularyPack, authorization: .scope(.vocabularyWrite), success: 204, response: nil)
        add("/v1/vocabulary-packs/{id}/entries", .get, .searchVocabularyEntries, authorization: .scope(.vocabularyRead), response: "LexicalEntryCollection", query: ["query", "mode", "limit", "language"], requiredQuery: ["query"])
        add("/v1/vocabulary-packs/{id}/entries/{entryId}", .get, .getVocabularyEntry, authorization: .scope(.vocabularyRead), response: "LexicalEntry")
        add("/v1/vocabulary-packs/{id}/dictionary-forms", .post, .resolveDictionaryForms, authorization: .scope(.vocabularyRead), request: "DictionaryFormsInput", response: "DictionaryForms")
        add("/v1/vocabulary-packs/{id}/frequency-band", .get, .getVocabularyFrequencyBand, authorization: .scope(.vocabularyRead), response: "VocabularyFrequencyBand", query: ["language", "offset", "limit", "sample"], requiredQuery: ["language"])
        add("/v1/vocabulary-packs/{id}/media", .get, .downloadVocabularyMedia, authorization: .scope(.vocabularyRead), response: "Binary", responseContentType: "application/octet-stream", query: ["path"], requiredQuery: ["path"], successHeaders: vocabularyMediaHeaders)
        add("/v1/vocabulary-packs/{id}/media", .head, .headVocabularyMedia, authorization: .scope(.vocabularyRead), response: nil, responseContentType: "application/octet-stream", query: ["path"], requiredQuery: ["path"], successHeaders: vocabularyMediaHeaders)

        add("/v1/reading/analysis", .post, .analyzeReading, authorization: .scope(.knownWordsRead), request: "ReadingAnalysisInput", response: "ReadingAnalysis")
        add("/v1/reading/lookups", .post, .lookUpReading, authorization: .scope(.vocabularyRead), request: "ReadingLookupInput", response: "ReadingLookup")
        add("/v1/reading/transcripts", .post, .planReadingTranscript, authorization: .authenticated, request: "ReadingTranscriptInput", response: "ReadingTranscript")

        add("/v1/vocabulary-pack-imports", .post, .createVocabularyPackImport, authorization: .scope(.vocabularyWrite), success: 201, request: "CreateVocabularyPackImportInput", response: "VocabularyPackImport", successHeaders: ["ETag": vocabularyETagHeader, "Location": vocabularyLocationHeader])
        add("/v1/vocabulary-pack-imports/{id}", .get, .getVocabularyPackImport, authorization: .scope(.vocabularyWrite), response: "VocabularyPackImport", successHeaders: ["ETag": vocabularyETagHeader])
        add("/v1/vocabulary-pack-imports/{id}", .delete, .deleteVocabularyPackImport, authorization: .scope(.vocabularyWrite), success: 204, response: nil)
        add("/v1/vocabulary-pack-imports/{id}/files/{fileId}", .put, .uploadVocabularyPackFile, authorization: .scope(.vocabularyWrite), request: "Binary", response: "VocabularyPackImport", requestContentType: "application/octet-stream", successHeaders: ["ETag": vocabularyETagHeader])
        add("/v1/vocabulary-pack-imports/{id}/validations", .post, .validateVocabularyPackImport, authorization: .scope(.vocabularyWrite), response: "VocabularyPackImport", successHeaders: ["ETag": vocabularyETagHeader])
        add("/v1/vocabulary-pack-imports/{id}/commits", .post, .commitVocabularyPackImport, authorization: .scope(.vocabularyWrite), response: "VocabularyPackImport", successHeaders: ["ETag": vocabularyETagHeader, "Location": vocabularyLocationHeader])

        add("/v1/imports", .post, .createImport, authorization: .scope(.libraryImport), success: 201, request: "CreateImportInput", response: "ImportJob")
        add("/v1/imports/{id}", .get, .getImport, authorization: .scope(.libraryImport), response: "ImportJob")
        add("/v1/imports/{id}", .delete, .deleteImport, authorization: .scope(.libraryImport), success: 204, response: nil)
        add("/v1/imports/{id}/files/{fileId}", .put, .uploadImportFile, authorization: .scope(.libraryImport), success: 204, request: "Binary", response: nil, requestContentType: "application/octet-stream")
        add("/v1/imports/{id}/validations", .post, .validateImport, authorization: .scope(.libraryImport), response: "ImportJob")
        add("/v1/imports/{id}/commits", .post, .commitImport, authorization: .scope(.libraryImport), request: "CommitImportInput", response: "ImportJob")
        add("/v1/exports", .post, .createExport, authorization: .scope(.libraryExport), success: 201, request: "CreateExportInput", response: "ExportJob")
        add("/v1/exports/{id}", .get, .getExport, authorization: .scope(.libraryExport), response: "ExportJob")
        add("/v1/exports/{id}", .delete, .deleteExport, authorization: .scope(.libraryExport), success: 204, response: nil)
        add("/v1/exports/{id}/content", .get, .exportContent, authorization: .scope(.libraryExport), response: "Binary", responseContentType: "application/vnd.neoanki.portable-deck")

        add("/v1/changes", .get, .changes, authorization: .anyOf([.libraryRead, .studyResponsesRead]), response: "ChangeCollection", query: ["after", "limit"])
        add("/v1/events", .get, .events, authorization: .anyOf([.libraryRead, .studyResponsesRead]), response: "EventStream", responseContentType: "text/event-stream", query: ["after"])

        let document: [String: Any] = [
            "openapi": "3.1.0",
            "info": [
                "title": "NeoAnki Local Automation API",
                "version": "1.0.0",
                "description": "Loopback-only local automation API. It is not a synchronization or remote-access protocol.",
            ],
            "servers": [["url": "http://127.0.0.1:8766"]],
            "security": [["bearerAuth": []]],
            "paths": paths,
            "components": [
                "securitySchemes": [
                    "bearerAuth": ["type": "http", "scheme": "bearer", "bearerFormat": "opaque"],
                ],
                "schemas": schemas,
            ],
        ]
        return (
            try! JSONSerialization.data(withJSONObject: document, options: [.sortedKeys]),
            endpoints.sorted {
                if $0.pathTemplate != $1.pathTemplate { return $0.pathTemplate < $1.pathTemplate }
                return $0.method.rawValue < $1.method.rawValue
            }
        )
    }()

    package static let document = contract.document
    package static let endpoints = contract.endpoints

    package static let contractDigest = "sha256:" + APICrypto.sha256Hex(document)

    /// Resolves a request path and method to the operation the shipped contract
    /// declares. Literal segments sort before `{placeholders}`, so
    /// `/v1/items/validate` wins over `/v1/items/{id}`.
    package static func endpoint(
        for requestPath: String,
        method: APIHTTPMethod
    ) -> APIEndpointDefinition? {
        endpoints.first { $0.method == method && $0.matches(path: requestPath) }
    }

    private static func reference(_ name: String) -> [String: Any] {
        ["$ref": "#/components/schemas/\(name)"]
    }

    private static func responses(
        success: Int,
        schema: String?,
        contentType: String
    ) -> [String: Any] {
        var successResponse: [String: Any] = ["description": "Success"]
        if let schema {
            successResponse["content"] = [contentType: ["schema": reference(schema)]]
        }
        return [
            String(success): successResponse,
            "default": [
                "description": "Problem details",
                "content": ["application/problem+json": ["schema": reference("Problem")]],
            ],
        ]
    }

    private static var schemas: [String: Any] {
        let uuid: [String: Any] = [
            "type": "string", "format": "uuid",
            "pattern": "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$",
        ]
        let nullableUUID: [String: Any] = ["oneOf": [uuid, ["type": "null"]]]
        let timestamp: [String: Any] = ["type": "string", "format": "date-time"]
        let nonnegative: [String: Any] = ["type": "integer", "minimum": 0]
        let revision: [String: Any] = ["type": "integer", "minimum": 1]
        let string = ["type": "string"]
        let sha256: [String: Any] = ["type": "string", "pattern": "^[0-9a-f]{64}$"]
        func object(_ required: [String], _ properties: [String: Any]) -> [String: Any] {
            [
                "type": "object", "additionalProperties": false,
                "required": required, "properties": properties,
            ]
        }
        func array(_ schema: [String: Any], min: Int? = nil, max: Int? = nil) -> [String: Any] {
            var result: [String: Any] = ["type": "array", "items": schema]
            if let min { result["minItems"] = min }
            if let max { result["maxItems"] = max }
            return result
        }
        func collection(_ resource: String) -> [String: Any] {
            object(["data", "page"], [
                "data": array(reference(resource)),
                "page": reference("PageInfo"),
            ])
        }
        let scope = [
            "type": "string",
            "enum": [
                "library.read", "items.write", "decks.write", "schemas.write",
                "study.review", "study.responses.read", "study.responses.delete",
                "media.write", "library.import", "library.export",
                "vocabulary.read", "vocabulary.write", "known-words.read", "known-words.write",
                "settings.write", "ui.control",
            ],
        ] as [String: Any]
        let contentValue: [String: Any] = [
            "oneOf": [
                object(["type"], ["type": ["type": "string", "const": "empty"]]),
                object(["type", "text"], [
                    "type": ["type": "string", "const": "text"],
                    "text": ["type": "string"], "lang": ["type": "string"],
                ]),
                object(["type", "spans"], [
                    "type": ["type": "string", "const": "rich"],
                    "spans": array(reference("RichSpan")),
                ]),
                object(["type", "mediaId", "kind", "sha256", "fileExtension"], [
                    "type": ["type": "string", "const": "media"],
                    "mediaId": uuid,
                    "kind": ["type": "string", "enum": ["audio", "image", "gif", "video"]],
                    "sha256": sha256, "fileExtension": ["type": "string"],
                    "durationMs": nonnegative, "altText": ["type": "string"],
                    "reservationId": uuid,
                ]),
                object(["type", "mediaId", "kind", "sha256", "fileExtension", "occlusionMode", "masks", "nextGroup"], [
                    "type": ["type": "string", "const": "imageOcclusion"],
                    "mediaId": uuid, "kind": ["type": "string", "const": "image"],
                    "sha256": sha256, "fileExtension": ["type": "string"],
                    "altText": ["type": "string"], "reservationId": uuid,
                    "occlusionMode": ["type": "string", "enum": ["hideAllRevealOne", "hideOneRevealOne"]],
                    "masks": array(reference("ImageOcclusionMask"), min: 1), "nextGroup": ["type": "integer", "minimum": 2],
                ]),
                object(["type", "text", "blanks"], [
                    "type": ["type": "string", "const": "cloze"],
                    "text": ["type": "string"], "blanks": array(reference("ClozeSpan"), min: 1),
                ]),
                object(["type", "exercise"], [
                    "type": ["type": "string", "const": "studyExercise"],
                    "exercise": reference("StudyExercise"),
                ]),
                object(["type", "checked"], ["type": ["type": "string", "const": "checkbox"], "checked": ["type": "boolean"]]),
                object(["type", "rows"], ["type": ["type": "string", "const": "rows"], "rows": array(reference("ListRow"))]),
                object(["type", "number"], [
                    "type": ["type": "string", "const": "number"],
                    "number": ["type": "number"],
                ]),
                object(["type", "document"], [
                    "type": ["type": "string", "const": "document"],
                    "document": reference("RichDocument"),
                ]),
            ],
        ]
        let documentInlines = array(reference("DocumentInline"), max: RichDocumentValidation.maximumInlines)
        let documentBlocks = array(reference("DocumentBlock"))
        let documentAlignment: [String: Any] = [
            "type": "string", "enum": DocumentAlignment.allCases.map(\.rawValue), "default": "leading",
        ]
        func documentBlock(_ type: String, _ required: [String], _ properties: [String: Any]) -> [String: Any] {
            object(["type"] + required, properties.merging(["type": ["type": "string", "const": type]]) { _, new in new })
        }
        let documentSchemas: [String: Any] = [
            "RichDocument": [
                "type": "object", "additionalProperties": false, "required": ["blocks"],
                "properties": ["blocks": documentBlocks],
                "description": """
                    Structured long-form content. Limits: blocks nest at most \(RichDocumentValidation.maximumDepth) \
                    levels; at most \(RichDocumentValidation.maximumNodes) blocks, list items, and table cells; \
                    at most \(RichDocumentValidation.maximumEncodedBytes) bytes encoded. Links accept http, https, \
                    mailto, and neoanki://item/<UUID>.
                    """,
            ] as [String: Any],
            "DocumentInline": [
                "oneOf": [
                    object(["span"], ["span": reference("RichSpan")]),
                    object(["audio"], ["audio": reference("DocumentMediaReference")]),
                ],
            ],
            "DocumentMediaReference": object(["id", "kind", "assetHash", "fileExtension"], [
                "id": ["type": "string", "format": "uuid"],
                "kind": ["type": "string", "enum": ["audio", "image", "gif", "video"]],
                "assetHash": sha256, "fileExtension": ["type": "string"],
                "durationMs": nonnegative, "altText": ["type": "string"],
            ]),
            "DocumentTableRow": object(["cells"], ["cells": array(reference("DocumentTableCell"))]),
            "DocumentTableCell": object(["blocks"], [
                "blocks": documentBlocks,
                "isHeader": ["type": "boolean", "default": false],
                "rowSpan": ["type": "integer", "minimum": 1, "default": 1],
                "columnSpan": ["type": "integer", "minimum": 1,
                               "maximum": RichDocumentValidation.maximumTableColumns, "default": 1],
                "alignment": documentAlignment,
            ]),
            "DocumentBlock": [
                "oneOf": [
                    documentBlock("paragraph", ["inlines"], ["inlines": documentInlines, "alignment": documentAlignment]),
                    documentBlock("heading", ["inlines", "level"], [
                        "inlines": documentInlines,
                        "level": ["type": "integer", "minimum": RichDocumentValidation.headingLevels.lowerBound,
                                  "maximum": RichDocumentValidation.headingLevels.upperBound],
                        "number": ["type": "integer", "minimum": RichDocumentValidation.headingNumbers.lowerBound,
                                   "maximum": RichDocumentValidation.headingNumbers.upperBound],
                    ]),
                    documentBlock("list", ["style", "items"], [
                        "style": ["type": "string", "enum": DocumentListStyle.allCases.map(\.rawValue)],
                        "start": ["type": "integer", "minimum": RichDocumentValidation.listStarts.lowerBound,
                                  "maximum": RichDocumentValidation.listStarts.upperBound, "default": 1],
                        "items": array(documentBlocks, min: 1),
                    ]),
                    documentBlock("table", ["rows"], [
                        "rows": array(reference("DocumentTableRow"), min: 1, max: RichDocumentValidation.maximumTableRows),
                    ]),
                    documentBlock("callout", ["kind", "blocks"], [
                        "kind": ["type": "string", "enum": DocumentCalloutKind.allCases.map(\.rawValue)],
                        "title": documentInlines, "blocks": documentBlocks,
                    ]),
                    documentBlock("example", ["sentence"], [
                        "sentence": documentInlines, "translation": documentInlines,
                        "audio": reference("DocumentMediaReference"),
                    ]),
                    documentBlock("media", ["media"], [
                        "media": reference("DocumentMediaReference"), "caption": documentInlines,
                    ]),
                    documentBlock("collapsible", ["title", "blocks"], ["title": documentInlines, "blocks": documentBlocks]),
                    documentBlock("divider", [], [:]),
                ],
            ],
        ]
        let itemInputProperties: [String: Any] = [
            "id": uuid, "itemTypeId": uuid, "deckId": nullableUUID,
            "fields": array(reference("FieldValue")),
            "tags": ["type": "array", "maxItems": 256, "uniqueItems": true,
                     "items": ["type": "string", "minLength": 1, "maxLength": 1024]],
        ]
        let sourcedItemInputProperties = itemInputProperties.merging([
            "source": ["anyOf": [reference("ItemSource"), ["type": "null"]]],
        ]) { _, new in new }
        let itemTypeInputProperties: [String: Any] = [
            "id": uuid, "name": ["type": "string", "minLength": 1],
            "fields": array(reference("FieldDefinition"), min: 1),
            "templates": array(reference("TemplateDefinition"), min: 1),
            "lists": array(reference("ListDefinition")),
        ]

        return [
            "Binary": ["type": "string", "contentMediaType": "application/octet-stream"],
            "OpenAPIDocument": ["type": "object", "additionalProperties": true],
            "EventStream": ["type": "string"],
            "EmptyObject": object([], [:]),
            "PageInfo": object(["limit"], [
                "nextCursor": ["type": ["string", "null"]],
                "limit": ["type": "integer", "minimum": 1, "maximum": 200],
            ]),
            "Health": object(["status"], ["status": ["type": "string", "const": "ok"]]),
            "Meta": object(
                ["apiVersion", "applicationVersion", "serverInstanceId", "pairingAvailable", "capabilities"],
                [
                    "apiVersion": ["type": "integer", "const": 1],
                    "applicationVersion": ["type": "string"], "serverInstanceId": uuid,
                    "pairingAvailable": ["type": "boolean"],
                    "capabilities": array(["type": "string"]),
                ]
            ),
            "PairingInput": object(["displayName", "requestedScopes"], [
                "displayName": ["type": "string", "minLength": 1, "maxLength": 256],
                "requestedScopes": ["type": "array", "items": scope, "minItems": 1,
                                    "uniqueItems": true],
                "origin": ["type": ["string", "null"]],
            ]),
            "PairingResult": object(["client", "token"], [
                "client": reference("Client"), "token": ["type": "string", "minLength": 43],
            ]),
            "Client": object(["id", "displayName", "scopes", "createdAt", "revision"], [
                "id": uuid, "displayName": ["type": "string"],
                "origin": ["type": ["string", "null"]], "scopes": array(scope, min: 1),
                "createdAt": timestamp, "revision": revision,
            ]),
            "VocabularyTerm": object(["language", "expression"], [
                "language": ["type": "string", "minLength": 2], "expression": ["type": "string", "minLength": 1],
                "sense": ["type": ["string", "null"]], "lemma": ["type": ["string", "null"], "maxLength": 250],
            ]),
            "KnownWord": object(["term", "readingMature", "clozeMature", "hasCards", "state", "expressionState"], [
                "term": reference("VocabularyTerm"), "judgment": reference("VocabularyJudgment"),
                "readingMature": ["type": "boolean"], "clozeMature": ["type": "boolean"], "hasCards": ["type": "boolean"],
                "hasReviewedCards": ["type": "boolean"],
                "state": reference("VocabularyReadingState"), "expressionState": reference("VocabularyReadingState"),
                "origin": reference("VocabularyJudgmentOrigin"), "judgedAt": timestamp,
            ]),
            "KnownWordCollection": object(["data", "page"], [
                "data": array(reference("KnownWord")), "page": reference("PageInfo"),
            ]),
            "KnownWordsSnapshot": object(["version", "language"], [
                "version": ["type": "string", "minLength": 1], "language": ["type": "string", "minLength": 2],
                "unchanged": ["type": "boolean", "const": true],
                "expressions": ["type": "object", "additionalProperties": reference("VocabularyReadingState")],
                "lemmas": ["type": "object", "additionalProperties": reference("VocabularyReadingState")],
                "expressionsWithCards": array(["type": "string"]), "lemmasWithCards": array(["type": "string"]),
            ]),
            "VocabularyJudgment": ["type": "string", "enum": ["known", "unfamiliar", "ignored", "reviewHistory"]],
            "VocabularyReadingState": ["type": "string", "enum": ["known", "learning", "unfamiliar", "unassessed", "ignored"]],
            "VocabularyJudgmentOrigin": ["type": "string", "enum": ["archivedReviews"]],
            "VocabularyJudgmentInput": object(["term", "judgment"], [
                "term": reference("VocabularyTerm"), "judgment": reference("VocabularyJudgment"),
            ]),
            "VocabularyJudgmentChange": object(["id", "term", "judgment", "changedAt"], [
                "id": uuid, "term": reference("VocabularyTerm"), "judgment": reference("VocabularyJudgment"), "changedAt": timestamp,
                "batchId": uuid, "origin": reference("VocabularyJudgmentOrigin"),
            ]),
            "VocabularyJudgmentBatchInput": object(["entries"], [
                "entries": array(reference("VocabularyJudgmentInput"), min: 1, max: maximumVocabularyBatchSize),
            ]),
            "VocabularyJudgmentBatchReceipt": object(["batchId", "recorded", "unchanged", "changes"], [
                "batchId": uuid, "recorded": nonnegative, "unchanged": nonnegative,
                "changes": array(reference("VocabularyJudgmentChange"), max: maximumVocabularyBatchSize),
            ]),
            "VocabularySetInput": object(["term", "meaning", "meaningLanguage", "sentence", "occurrence"], [
                "term": reference("VocabularyTerm"), "meaning": ["type": "string"], "meaningLanguage": ["type": "string"],
                "sentence": ["type": "string"], "occurrence": nonnegative, "sentenceForm": ["type": ["string", "null"]],
                "productionSentence": ["type": ["string", "null"]], "productionForm": ["type": ["string", "null"]],
                "productionOccurrence": nonnegative, "acceptedVariants": array(["type": "string"], max: 16),
                "source": ["type": ["string", "null"]], "deckID": uuid,
                "itemSource": reference("ItemSource"),
                "screenshot": reference("VocabularySetMedia"), "audio": reference("VocabularySetMedia"),
            ]),
            "VocabularySetMedia": object(["reservationId", "sha256", "fileExtension"], [
                "reservationId": uuid, "sha256": sha256, "fileExtension": ["type": "string"],
                "altText": ["type": ["string", "null"], "maxLength": 1_000],
                "durationMs": ["type": ["integer", "null"], "minimum": 0],
            ]),
            "VocabularySetReceipt": object(["itemId", "cardCount"], [
                "itemId": uuid, "cardCount": ["type": "integer", "const": 2],
            ]),
            "VocabularyProvenance": object(["sourceId"], [
                "sourceId": ["type": "string"],
                "sourceName": ["type": ["string", "null"]],
                "recordId": ["type": ["string", "null"]],
                "attribution": ["type": ["string", "null"]],
                "license": ["type": ["string", "null"]],
                "sourceUrl": ["type": ["string", "null"]],
            ]),
            "VocabularyPack": object([
                "id", "revision", "title", "languages", "targetLanguage", "capabilities", "entryCount",
                "databaseSha256", "mediaFileCount", "mediaByteCount",
            ], [
                "id": ["type": "string", "minLength": 1, "maxLength": 65_536],
                "revision": ["type": "integer", "const": 1],
                "title": ["type": "string"], "summary": ["type": ["string", "null"]],
                "languages": array(["type": "string"]),
                "targetLanguage": ["type": "string"],
                "hostLanguage": ["type": ["string", "null"]],
                "capabilities": array(["type": "string", "enum": [
                    "lexicon", "pronunciation", "morphology", "corpus", "frequency",
                ]]),
                "provenance": ["oneOf": [reference("VocabularyProvenance"), ["type": "null"]]],
                "entryCount": nonnegative, "databaseSha256": sha256,
                "mediaFileCount": nonnegative, "mediaByteCount": nonnegative,
            ]),
            "VocabularyPackCollection": object(["data"], [
                "data": array(reference("VocabularyPack"), max: 1_000),
            ]),
            "LanguagePair": object(["learningLanguage", "meaningLanguage"], [
                "learningLanguage": ["type": "string", "minLength": 2, "maxLength": 64],
                "meaningLanguage": ["type": "string", "minLength": 2, "maxLength": 64],
            ]),
            "LanguagePairCollection": object(["data"], [
                "data": array(reference("LanguagePair"), max: LanguagePair.maximumCount),
            ]),
            "LocalizedVocabularyText": object(["value"], [
                "value": ["type": "string"], "language": ["type": ["string", "null"]],
            ]),
            "LexicalEntry": [
                "type": "object", "additionalProperties": false,
                "required": ["id", "language", "canonicalForm", "forms", "pronunciations", "senses"],
                "properties": [
                    "id": ["type": "string"], "language": ["type": "string"],
                    "canonicalForm": ["type": "object", "additionalProperties": true],
                    "forms": array(["type": "object", "additionalProperties": true]),
                    "pronunciations": array(["type": "object", "additionalProperties": true]),
                    "senses": array(["type": "object", "additionalProperties": true]),
                    "frequency": ["type": ["number", "null"]],
                    "provenance": ["oneOf": [reference("VocabularyProvenance"), ["type": "null"]]],
                ],
            ],
            "LexicalEntryCollection": object(["data"], [
                "data": array(reference("LexicalEntry"), max: 500),
            ]),
            "DictionaryFormsInput": object(["language", "words"], [
                "language": ["type": "string", "minLength": 2],
                "words": array(["type": "string", "minLength": 1, "maxLength": 256], min: 1, max: 2_000),
            ]),
            "DictionaryForms": object(["data"], [
                "data": ["type": "object", "additionalProperties": array(["type": "string"], min: 1, max: 8)],
            ]),
            "ReadingBlockInput": object(["id", "text"], [
                "id": ["type": "string", "minLength": 1, "maxLength": APIReadingLimits.maximumBlockIDBytes],
                "text": ["type": "string"],
            ]),
            "ReadingAnalysisInput": object(["language", "blocks"], [
                "language": ["type": "string", "minLength": 2],
                "packId": ["type": "string", "minLength": 1, "maxLength": 65_536],
                "blocks": array(reference("ReadingBlockInput"), min: 1, max: APIReadingLimits.maximumBlocks),
                "restOfPage": object([], [
                    "touched": array(["type": "string", "maxLength": APIReadingLimits.maximumExpressionBytes],
                                     max: APIReadingLimits.maximumTouched),
                ]),
            ]),
            "ReadingUnit": object(["start", "end", "text", "key", "kind", "forms", "state", "cards", "countable"], [
                "start": nonnegative, "end": nonnegative, "text": ["type": "string"], "key": ["type": "string"],
                "kind": ["type": "string", "enum": ["word", "compound", "phrase"]],
                "forms": array(["type": "string"]),
                "lemma": ["type": "string"], "judgmentLemma": ["type": "string"],
                "state": reference("VocabularyReadingState"), "cards": ["type": "boolean"], "countable": ["type": "boolean"],
            ]),
            "ReadingBlockAnalysis": object(["id", "units"], [
                "id": ["type": "string"], "units": array(reference("ReadingUnit")),
            ]),
            "ReadingCoverage": object(["counted", "known", "newWords"], [
                "counted": nonnegative, "known": nonnegative, "newWords": nonnegative,
                "percent": ["type": "integer", "minimum": 0, "maximum": 100],
            ]),
            "ReadingRestEntry": object(["key", "expression", "judgment"], [
                "key": ["type": "string"], "expression": ["type": "string"], "lemma": ["type": "string"],
                "judgment": ["type": "string", "const": "known"],
            ]),
            "ReadingAnalysis": object(["language", "version", "packIds", "blocks", "coverage"], [
                "language": ["type": "string"], "version": ["type": "string", "minLength": 1],
                "packIds": array(["type": "string"], max: 3),
                "blocks": array(reference("ReadingBlockAnalysis")),
                "coverage": reference("ReadingCoverage"),
                "restOfPage": array(reference("ReadingRestEntry")),
            ]),
            "ReadingLookupInput": object(["text", "language"], [
                "text": ["type": "string", "minLength": 1, "maxLength": APIReadingLimits.maximumExpressionBytes],
                "language": ["type": "string", "minLength": 2], "meaningLanguage": ["type": "string", "minLength": 2],
                "packId": ["type": "string", "minLength": 1, "maxLength": 65_536],
                "context": object([], [
                    "before": ["type": "string", "maxLength": APIReadingLimits.maximumContextCharacters],
                    "initial": ["type": "boolean"],
                    "block": object(["text", "start", "end"], [
                        "text": ["type": "string", "maxLength": APIReadingLimits.maximumContextCharacters],
                        "start": nonnegative, "end": nonnegative,
                    ]),
                ]),
            ]),
            "ReadingExample": object(["sentence", "form", "source"], [
                "sentence": ["type": "string"], "form": ["type": "string"], "source": ["type": "string"],
                "translation": ["type": "string"], "minable": ["type": "boolean"],
            ]),
            "ReadingMeaning": object(["meaning", "language", "examples"], [
                "meaning": ["type": "string"], "language": ["type": "string"], "examples": array(reference("ReadingExample")),
            ]),
            "ReadingContext": object(["sentence", "occurrence", "prefix", "suffix", "initial"], [
                "sentence": ["type": "string"], "occurrence": nonnegative,
                "prefix": ["type": "string", "maxLength": 32], "suffix": ["type": "string", "maxLength": 32],
                "initial": ["type": "boolean"], "minable": ["type": "boolean"],
            ]),
            "ReadingLookupStatus": object(["state", "label", "clozeMature", "explicit", "hasCards", "hasReviewedCards"], [
                "state": reference("VocabularyReadingState"), "label": ["type": "string"], "detail": ["type": "string"],
                "clozeMature": ["type": "boolean"], "explicit": ["type": "boolean"],
                "hasCards": ["type": "boolean"], "hasReviewedCards": ["type": "boolean"],
                "judgmentLemma": ["type": "string"],
            ]),
            "ReadingLookup": object(["key", "forms", "meanings", "automatic", "packIds"], [
                "key": ["type": "string"], "forms": array(["type": "string"]),
                "lemma": ["type": "string"], "judgmentLemma": ["type": "string"],
                "meanings": array(reference("ReadingMeaning")), "note": ["type": "string"],
                "automatic": ["type": "boolean"],
                "state": reference("VocabularyReadingState"), "cards": ["type": "boolean"],
                "status": reference("ReadingLookupStatus"),
                "context": reference("ReadingContext"),
                "packIds": array(["type": "string"], max: 3),
            ]),
            "ReadingTranscriptCue": object(["start", "end", "text"], [
                "start": ["type": "number", "minimum": 0], "end": ["type": "number", "minimum": 0],
                "text": ["type": "string", "maxLength": APITranscriptLimits.maximumCueTextBytes],
            ]),
            "ReadingTranscriptTrackInput": object(["language"], [
                "language": ["type": "string", "minLength": 2],
                "kind": ["type": "string", "enum": ["captions", "recognized"]],
                "name": ["type": "string", "maxLength": APITranscriptLimits.maximumNameBytes],
                "format": ["type": "string", "enum": TimedTextFormat.allCases.map(\.rawValue)],
                "body": ["type": "string"],
                "cues": array(reference("ReadingTranscriptCue"), max: APITranscriptLimits.maximumCues),
            ]),
            "ReadingTranscriptInput": object(["language", "tracks"], [
                "language": ["type": "string", "minLength": 2],
                "tracks": array(reference("ReadingTranscriptTrackInput"), min: 1, max: APITranscriptLimits.maximumTracks),
            ]),
            "ReadingTranscriptPhrase": object([
                "id", "text", "textStart", "textEnd", "start", "end", "playbackStart", "playbackEnd", "speakerChange", "recognized",
            ], [
                "id": ["type": "string"], "text": ["type": "string"],
                "textStart": nonnegative, "textEnd": nonnegative,
                "start": ["type": "number", "minimum": 0], "end": ["type": "number", "minimum": 0],
                "playbackStart": ["type": "number", "minimum": 0], "playbackEnd": ["type": "number", "minimum": 0],
                "speakerChange": ["type": "boolean"], "recognized": ["type": "boolean"],
            ]),
            "ReadingTranscriptAtom": object(["textStart", "textEnd", "start", "end", "recognized"], [
                "textStart": nonnegative, "textEnd": nonnegative,
                "start": ["type": "number", "minimum": 0], "end": ["type": "number", "minimum": 0],
                "recognized": ["type": "boolean"],
            ]),
            "ReadingTranscriptSentence": object([
                "id", "textStart", "textEnd", "text", "start", "end", "playbackStart", "playbackEnd", "coarse",
            ], [
                "id": ["type": "string"], "textStart": nonnegative, "textEnd": nonnegative, "text": ["type": "string"],
                "start": ["type": "number", "minimum": 0], "end": ["type": "number", "minimum": 0],
                "playbackStart": ["type": "number", "minimum": 0], "playbackEnd": ["type": "number", "minimum": 0],
                "coarse": ["type": "boolean"],
            ]),
            "ReadingTranscript": object(["track", "text", "phrases", "atoms", "sentences"], [
                "track": object(["index", "language", "kind"], [
                    "index": nonnegative, "language": ["type": "string"],
                    "kind": ["type": "string", "enum": ["captions", "recognized"]],
                ]),
                "text": ["type": "string"],
                "phrases": array(reference("ReadingTranscriptPhrase"), min: 1),
                "atoms": array(reference("ReadingTranscriptAtom"), min: 1),
                "sentences": array(reference("ReadingTranscriptSentence"), min: 1),
            ]),
            "VocabularyFrequencyBand": object(["words", "total"], [
                "words": array(["type": "string"], max: 20_000), "total": nonnegative,
            ]),
            "VocabularyPackImportFileInput": object(["id", "path", "byteSize", "sha256"], [
                "id": uuid, "path": ["type": "string", "minLength": 1, "maxLength": 65_536],
                "byteSize": [
                    "type": "integer", "minimum": 0,
                    "maximum": APIVocabularyLibrary.maximumFileBytes,
                ],
                "sha256": sha256,
            ]),
            "CreateVocabularyPackImportInput": object(["files"], [
                "files": array(reference("VocabularyPackImportFileInput"), min: 2, max: 100_002),
            ]),
            "VocabularyPackImportFile": object(["id", "path", "byteSize", "sha256", "uploaded"], [
                "id": uuid, "path": ["type": "string"], "byteSize": nonnegative,
                "sha256": sha256, "uploaded": ["type": "boolean"],
            ]),
            "VocabularyPackImport": object([
                "id", "revision", "state", "files", "createdAt", "updatedAt",
            ], [
                "id": uuid, "revision": revision,
                "state": ["type": "string", "enum": ["awaitingFiles", "ready", "validated", "completed"]],
                "files": array(reference("VocabularyPackImportFile"), min: 2, max: 100_002),
                "pack": ["oneOf": [reference("VocabularyPack"), ["type": "null"]]],
                "createdAt": timestamp, "updatedAt": timestamp,
            ]),
            "CreateDeckInput": object(["name"], [
                "id": uuid, "name": ["type": "string", "minLength": 1],
                "parentId": nullableUUID,
                "newCardsPerDay": ["type": ["integer", "null"], "minimum": 0],
            ]),
            "UpdateDeckInput": object([], [
                "name": ["type": "string", "minLength": 1], "parentId": nullableUUID,
                "newCardsPerDay": ["type": ["integer", "null"], "minimum": 0],
            ]),
            "Deck": object(
                ["id", "revision", "name", "directItemCount",
                 "recursiveItemCount", "dueCount", "maturity", "childIds"],
                [
                    "id": uuid, "revision": revision, "name": ["type": "string"],
                    "parentId": nullableUUID,
                    "newCardsPerDay": ["type": ["integer", "null"], "minimum": 0],
                    "directItemCount": nonnegative, "recursiveItemCount": nonnegative,
                    "dueCount": nonnegative, "maturity": reference("Maturity"),
                    "childIds": array(uuid),
                ]
            ),
            "Maturity": object(
                ["status", "activeCardCount", "maintainingCardCount", "notStartedCardCount"],
                [
                    "status": ["type": "string", "enum": ["noActiveCards", "notStarted", "learning", "maintaining"]],
                    "activeCardCount": nonnegative,
                    "maintainingCardCount": nonnegative,
                    "notStartedCardCount": nonnegative,
                ]
            ),
            "DeckCollection": collection("Deck"),
            "DeckIdentifierInput": object(["deckId"], ["deckId": uuid]),
            "ConfirmInput": object([], ["confirm": ["type": "boolean"]]),
            "RequiredConfirmInput": object(["confirm"], ["confirm": ["type": "boolean"]]),
            "CreateDeckDeletionPlanInput": object(["deckId", "policy"], [
                "deckId": uuid,
                "policy": ["type": "string", "enum": ["rejectIfNonempty", "unassignItems",
                                                             "moveItemsToParent", "deleteSubtreeAndItems"]],
            ]),
            "DeckDeletionImpact": object(
                ["deckCount", "itemCount", "cardCount", "reviewLogCount", "mediaReferenceCount", "studyResponseCount"],
                ["deckCount": nonnegative, "itemCount": nonnegative, "cardCount": nonnegative,
                 "reviewLogCount": nonnegative, "mediaReferenceCount": nonnegative,
                 "studyResponseCount": nonnegative]
            ),
            "DeckResetImpact": object(["deckCount", "cardCount", "reviewLogCount"], [
                "deckCount": nonnegative, "cardCount": nonnegative, "reviewLogCount": nonnegative,
            ]),
            "DeckDeletionPlan": object(
                ["id", "revision", "deckId", "policy", "impact", "deckRevision", "dependencyChangeCursor", "expiresAt"],
                ["id": uuid, "revision": revision, "deckId": uuid,
                 "policy": ["type": "string", "enum": ["rejectIfNonempty", "unassignItems",
                                                            "moveItemsToParent", "deleteSubtreeAndItems"]],
                 "impact": reference("DeckDeletionImpact"), "deckRevision": revision,
                 "dependencyChangeCursor": nonnegative,
                 "expiresAt": timestamp]
            ),
            "DeckResetPlan": object(
                ["id", "revision", "deckId", "impact", "deckRevision", "dependencyChangeCursor", "expiresAt"],
                ["id": uuid, "revision": revision, "deckId": uuid, "impact": reference("DeckResetImpact"),
                 "deckRevision": revision, "dependencyChangeCursor": nonnegative, "expiresAt": timestamp]
            ),
            "DeckDeletionCommitResult": object(["planId", "committed", "impact"], [
                "planId": uuid, "committed": ["type": "boolean"],
                "impact": reference("DeckDeletionImpact"),
            ]),
            "DeckResetCommitResult": object(["planId", "committed", "impact"], [
                "planId": uuid, "committed": ["type": "boolean"],
                "impact": reference("DeckResetImpact"),
            ]),
            "FieldDefinition": object(["id", "name", "type", "isRequired"], [
                "id": uuid, "name": ["type": "string"],
                "type": ["type": "string", "enum": ["text", "richText", "audio", "image",
                                                          "gif", "video", "number", "checkbox", "cloze", "imageOcclusion", "studyExercise", "document"]],
                "isRequired": ["type": "boolean"],
            ]),
            "ListRow": object(["id", "values"], ["id": uuid, "values": array(reference("FieldValue"))]),
            "ListDefinition": object(["id", "name", "columns"], [
                "id": uuid, "name": ["type": "string"], "columns": array(reference("FieldDefinition")),
                "sharedRows": array(reference("ListRow")),
            ]),
            "CardCreation": object(["listIds", "startSuspended"], [
                "listIds": array(uuid), "startSuspended": ["type": "boolean"], "checkedFieldIds": array(uuid),
                "progression": reference("PracticeProgression"),
                "newCardsFromOneItem": reference("ItemIntroductionLimit"),
            ]),
            "PracticeProgression": object(["listId"], [
                "listId": uuid.merging([
                    "description": "One of listIds. Its row order is the forward path of stages that unlock through performance.",
                ]) { _, new in new },
                "sharedProgressListIds": [
                    "type": "array", "items": uuid,
                    "description": "Variation lists whose rows share one track. Other variation lists advance separately.",
                ],
                "cleanAttempt": ["type": "string", "description": "The author's description of a clean attempt."],
            ]),
            "ItemIntroductionLimit": object(["mode"], [
                "mode": [
                    "type": "string", "enum": ["onePerStudyDay", "perStudyDay", "deckLimitOnly"],
                    "description": "Omitting newCardsFromOneItem means onePerStudyDay, which is never echoed.",
                ],
                "perStudyDay": [
                    "type": "integer", "minimum": 1, "maximum": ItemIntroductionLimit.maximumPerStudyDay,
                    "description": "Required for perStudyDay mode only.",
                ],
            ]),
            "Skill": object(["input", "output", "operation"], [
                "input": ["type": "string"], "output": ["type": "string"],
                "operation": ["type": "string"],
            ]),
            "SlotSource": object(["kind"], [
                "kind": ["type": "string", "enum": ["field", "literal"]],
                "fieldId": uuid, "text": ["type": "string"],
            ]),
            "Presentation": object(["reveal", "media"], [
                "reveal": ["type": "string", "enum": ["always", "hiddenUntilAnswer", "blurred"]],
                "media": ["type": "string", "enum": ["default", "autoplay", "playOnTap", "loop"]],
                "showsLabel": ["type": "boolean", "default": false,
                               "description": "Shows the field name as a caption. Omitted when false."],
            ]),
            "Slot": object(["source", "presentation"], [
                "source": reference("SlotSource"), "presentation": reference("Presentation"),
            ]),
            "TemplateComponent": object(["id", "region", "purpose", "source", "presentation"], [
                "id": uuid,
                "region": ["type": "string", "enum": ["primary", "secondary", "media", "supporting", "label"]],
                "purpose": ["type": "string", "enum": ["question", "expectedAnswer", "supporting"]],
                "source": reference("SlotSource"), "presentation": reference("Presentation"),
            ]),
            "Condition": object(["kind"], [
                "kind": ["type": "string", "enum": ["fieldNotEmpty", "fieldEmpty", "all", "any"]],
                "fieldId": uuid, "conditions": array(reference("Condition")),
            ]),
            "TemplateDefinition": object(
                ["id", "name", "prompt", "answer", "interaction", "skill"],
                ["id": uuid, "name": ["type": "string"], "prompt": array(reference("Slot")),
                 "answer": array(reference("Slot")),
                 "layout": ["type": ["string", "null"], "enum": ["focus", "split", "mediaAside", "mediaHero", "actionStage", NSNull()]],
                 "components": ["oneOf": [array(reference("TemplateComponent")), ["type": "null"]]],
                 "fitStudyArea": ["type": "boolean", "default": false],
                 "interaction": ["type": "string", "enum": ["reveal", "type", "choose", "record", "audioSubmission", "cloze", "imageOcclusion", "arrange"]],
                 "skill": reference("Skill"), "generateWhen": reference("Condition"),
                 "cardCreation": reference("CardCreation"),
                 "responseOverride": ["type": "string", "enum": ["onYourOwn", "type", "choose", "arrange", "record", "audioSubmission"]]]
            ),
            "ItemTypeInput": object(["name", "fields", "templates"], itemTypeInputProperties.merging(["deckId": nullableUUID, "availableEverywhere": ["type": "boolean"]]) { _, new in new }),
            "DeckItemTypePolicyInput": object(["inherits", "itemTypeIds"], ["inherits": ["type": "boolean"], "itemTypeIds": array(uuid), "defaultItemTypeId": nullableUUID]),
            "ItemTypeAvailabilityInput": object(["availableEverywhere"], ["availableEverywhere": ["type": "boolean"]]),
            "DuplicateItemTypeInput": object(["name"], ["name": ["type": "string", "minLength": 1]]),
            "ItemType": object(
                ["id", "revision", "name", "fields", "templates", "provenance", "itemCount"],
                itemTypeInputProperties.merging([
                    "revision": revision, "provenance": ["type": "string"], "itemCount": nonnegative,
                ]) { _, new in new }
            ),
            "ItemTypeCollection": collection("ItemType"),
            "ItemTypePolicy": object(["sourceDeckId", "defaultItemTypeId", "itemTypeIds"], [
                "sourceDeckId": nullableUUID, "defaultItemTypeId": nullableUUID,
                "itemTypeIds": array(uuid),
            ]),
            "RichSpan": object(["text", "styles"], [
                "text": ["type": "string"],
                "styles": ["type": "array", "uniqueItems": true,
                           "items": ["type": "string", "enum": ["bold", "italic", "underline",
                               "strikethrough", "highlight", "code", "superscript", "subscript"]]],
                "textColor": ["type": "string"], "textSize": ["type": "string", "enum": ["small", "large"]],
                "link": ["type": "string", "format": "uri"],
                "language": ["type": "string", "description": "Optional BCP-47 language tag for the base text."],
                "ruby": object(["reading"], [
                    "reading": ["type": "string", "minLength": 1, "maxLength": 1024,
                                "description": "Single-line reading for the entire span. At most 1024 UTF-8 bytes."],
                    "visibility": ["type": "string", "enum": ["always", "onDemand"], "default": "always",
                                   "description": "onDemand readings appear when the learner asks. Omitted when always."],
                ]),
            ]),
            "ClozeSpan": object(["group", "start", "length"], [
                "group": ["type": "integer"], "start": nonnegative, "length": nonnegative,
                "hint": ["type": "string", "description": "Inline cue for a newly authored blank. Required unless the prompt shows a marked correction or the Vocabulary Set supplies its meaning. Earlier values can omit this property."],
            ]),
            "ImageOcclusionMask": object(["id", "group", "rect"], [
                "id": uuid, "group": ["type": "integer", "minimum": 1], "answerText": ["type": "string"],
                "rect": object(["x", "y", "width", "height"], [
                    "x": ["type": "number", "minimum": 0, "maximum": 1],
                    "y": ["type": "number", "minimum": 0, "maximum": 1],
                    "width": ["type": "number", "exclusiveMinimum": 0, "maximum": 1],
                    "height": ["type": "number", "exclusiveMinimum": 0, "maximum": 1],
                ]),
            ]),
            "StudyExerciseChoice": object(["id", "label"], ["id": string, "label": string]),
            "StudyExerciseTarget": object(["choices", "allowsOmission"], [
                "original": string, "hint": ["type": "string", "description": "Inline cue required when authoring a gap without marked original text or a word bank."],
                "choices": array(string), "allowsOmission": ["type": "boolean"],
            ]),
            "StudyExercise": object(["mode", "prompt", "parts", "targets", "options", "answers"], [
                "mode": ["type": "string", "enum": ["target", "rewrite", "choose"]],
                "prompt": string, "parts": array(string), "targets": array(reference("StudyExerciseTarget"), max: 16),
                "options": array(reference("StudyExerciseChoice"), max: 8), "answers": array(array(string)),
                "correctOptionID": string,
            ]),
            "ContentValue": contentValue,
            "FieldValue": object(["fieldId", "value"], [
                "fieldId": uuid, "value": reference("ContentValue"),
            ]),
            "ItemSource": object([], [
                "title": ["type": "string", "maxLength": 1_000],
                "url": ["type": "string", "format": "uri", "maxLength": 2_048,
                        "description": "An http or https link."],
                "excerpt": ["type": "string", "maxLength": 10_000],
                "locator": reference("ItemSourceLocator"),
                "capturedAt": timestamp,
            ]),
            "ItemSourceLocator": object(["kind"], [
                "kind": ["type": "string", "enum": ["textQuote", "page", "timestamp"]],
                "prefix": ["type": "string", "maxLength": 256],
                "exact": ["type": "string", "minLength": 1, "maxLength": 10_000],
                "suffix": ["type": "string", "maxLength": 256],
                "page": ["type": "integer", "minimum": 1],
                "seconds": ["type": "number", "minimum": 0],
            ]),
            "CreateItemInput": object(["itemTypeId", "fields", "tags"], sourcedItemInputProperties),
            "ReplaceItemInput": object(["itemTypeId", "deckId", "fields", "tags"], sourcedItemInputProperties),
            "Item": object(
                ["id", "revision", "itemTypeId", "fields", "tags", "createdAt", "updatedAt", "cardIds"],
                itemInputProperties.merging([
                    "source": reference("ItemSource"),
                    "revision": revision, "createdAt": timestamp, "updatedAt": timestamp,
                    "cardIds": array(uuid),
                ]) { _, new in new }
            ),
            "ItemCollection": collection("Item"),
            "BulkItemOperation": object(["operationId", "action"], [
                "operationId": ["type": "string"],
                "action": ["type": "string", "enum": ["create", "replace", "delete"]],
                "item": reference("CreateItemInput"), "itemId": uuid,
            ]),
            "OrderedItemSnapshot": object(["id", "itemTypeId", "deckId", "fields", "tags"], itemInputProperties),
            "OrderedItemsInput": object(["deckId", "expectedItems", "orderedItemIds"], [
                "deckId": uuid,
                "expectedItems": array(reference("OrderedItemSnapshot"), min: 1, max: 100_000),
                "orderedItemIds": array(uuid, min: 1, max: 100_000),
            ]),
            "BulkItemsInput": object(["atomic", "dryRun", "operations"], [
                "atomic": ["type": "boolean", "const": true], "dryRun": ["type": "boolean"],
                "operations": array(reference("BulkItemOperation"), min: 1, max: 500),
                "order": reference("OrderedItemsInput"),
            ]),
            "BulkItemsResult": object(["dryRun", "results", "impact"], [
                "dryRun": ["type": "boolean"], "results": array(reference("BulkItemResult")),
                "impact": reference("BulkItemImpact"),
            ]),
            "BulkItemResult": object(["operationId", "action", "itemId", "cardIds"], [
                "operationId": ["type": "string"], "action": ["type": "string"],
                "itemId": uuid, "cardIds": array(uuid),
            ]),
            "BulkItemImpact": object(
                ["createdItemCount", "replacedItemCount", "deletedItemCount", "resultingCardCount"],
                ["createdItemCount": nonnegative, "replacedItemCount": nonnegative,
                 "deletedItemCount": nonnegative, "resultingCardCount": nonnegative]
            ),
            "DuplicateCheckResult": object(["candidates"], [
                "candidates": array(reference("DuplicateCandidate")),
            ]),
            "DuplicateCandidate": object(["itemId", "reasonCodes"], [
                "itemId": uuid, "reasonCodes": array(["type": "string"]),
            ]),
            "Tag": object(["name", "itemCount", "revision"], [
                "name": ["type": "string"], "itemCount": nonnegative, "revision": revision,
            ]),
            "TagCollection": collection("Tag"),
            "RenameTagInput": object(["from", "to"], ["from": ["type": "string"], "to": ["type": "string"]]),
            "MutationCount": object(["updatedItemCount"], ["updatedItemCount": nonnegative]),
            "Memory": object(
                ["stabilityDays", "difficulty", "dueAt", "repetitions", "lapses", "phase"],
                ["stabilityDays": ["type": "number"], "difficulty": ["type": "number"],
                 "dueAt": timestamp, "lastReviewedAt": ["oneOf": [timestamp, ["type": "null"]]],
                 "repetitions": nonnegative, "lapses": nonnegative, "phase": ["type": "string"],
                 "stepIndex": ["type": ["integer", "null"]]]
            ),
            "CardRowSelection": object(["listId", "rowId"], ["listId": uuid, "rowId": uuid]),
            "Card": object(
                ["id", "revision", "itemId", "templateId", "skill", "isSuspended", "maturityStatus", "memory"],
                ["id": uuid, "revision": revision, "itemId": uuid, "templateId": uuid,
                 "deckId": nullableUUID, "clozeGroup": ["type": ["integer", "null"]], "occlusionGroup": ["type": ["integer", "null"]],
                 "rowSelections": array(reference("CardRowSelection")),
                 "skill": reference("Skill"), "isSuspended": ["type": "boolean"],
                 "maturityStatus": ["type": "string", "enum": ["notStarted", "learning", "maintaining", "inactive"]],
                 "memory": reference("Memory")]
            ),
            "CardCollection": collection("Card"),
            "PatchCardInput": object(["isSuspended"], ["isSuspended": ["type": "boolean"]]),
            "ResolvedSlot": object(["value", "presentation"], [
                "value": reference("ContentValue"), "presentation": reference("Presentation"),
            ]),
            "ResolvedComponent": object(["id", "region", "purpose", "value", "presentation"], [
                "id": uuid, "region": ["type": "string"], "purpose": ["type": "string"],
                "value": reference("ContentValue"), "presentation": reference("Presentation"),
            ]),
            "StudyCard": object(
                ["id", "revision", "itemId", "templateId", "interaction", "layout", "components", "prompt", "answer", "memory"],
                ["id": uuid, "revision": revision, "itemId": uuid, "templateId": uuid,
                 "deckId": nullableUUID, "clozeGroup": ["type": ["integer", "null"]], "occlusionGroup": ["type": ["integer", "null"]],
                 "rowSelections": array(reference("CardRowSelection")),
                 "interaction": ["type": "string"], "layout": ["type": "string"],
                 "promptFormat": ["type": "string", "enum": ["standard", "cloze", "imageOcclusion"]],
                 "response": ["type": "string", "enum": ["onYourOwn", "type", "choose", "arrange", "record", "audioSubmission"]],
                 "components": array(reference("ResolvedComponent")), "prompt": array(reference("ResolvedSlot")),
                 "answer": array(reference("ResolvedSlot")), "memory": reference("Memory")]
            ),
            "RatingPreviewArray": array(reference("RatingPreview")),
            "RatingPreview": object(["rating", "reviewedAt", "intervalSeconds", "rawIntervalDays", "operationalIntervalSeconds", "memoryBefore", "memoryAfter", "memory", "predictedRetrievability", "modelVersion", "timingPolicyVersion", "intervalPolicyVersion", "finalDueAt"], [
                "rating": ["type": "string", "enum": ["again", "hard", "good", "easy"]],
                "reviewedAt": timestamp,
                "intervalSeconds": ["type": "number", "minimum": 0],
                "rawIntervalDays": ["type": "number", "minimum": 0],
                "operationalIntervalSeconds": nonnegative,
                "memoryBefore": reference("Memory"),
                "memoryAfter": reference("Memory"),
                "memory": reference("Memory"),
                "predictedRetrievability": ["type": "number", "minimum": 0, "maximum": 1],
                "presetId": nullableUUID, "cohortId": nullableUUID,
                "parameterSetId": nullableUUID,
                "modelVersion": ["type": "string"],
                "timingPolicyVersion": ["type": "string"],
                "intervalPolicyVersion": ["type": "string"],
                "finalDueAt": timestamp,
                "constraintReason": ["type": ["string", "null"]],
            ]),
            "SchedulingExplanation": object(
                ["cardId", "reviewedAt", "elapsedSeconds", "elapsedModelDays", "previousMemory", "desiredRetention", "modelIdentifier", "elapsedTimePolicy", "intervalPolicy", "ratings"],
                ["cardId": uuid, "reviewedAt": timestamp,
                 "elapsedSeconds": ["type": "number", "minimum": 0],
                 "elapsedModelDays": ["type": "number", "minimum": 0], "previousMemory": reference("Memory"),
                 "desiredRetention": ["type": "number", "minimum": 0, "maximum": 1],
                 "modelIdentifier": ["type": "string"], "elapsedTimePolicy": ["type": "string"],
                 "intervalPolicy": ["type": "string"], "presetId": nullableUUID,
                 "cohortId": nullableUUID,
                 "parameterSetId": nullableUUID, "ratings": reference("RatingPreviewArray")]
            ),
            "SchedulingHealth": object(
                ["modelIdentifier", "desiredRetention", "maximumIntervalDays", "automaticOptimizationEnabled", "parameterCount", "parameterSource", "optimizerParityVerified", "optimizerStatus", "personalizationStatus", "legacyParametersQuarantined", "cohortCount", "personalizedCohortCount", "inheritedCohortCount", "pendingMaintenance"],
                ["modelIdentifier": ["type": "string"],
                 "desiredRetention": ["type": "number", "minimum": 0, "maximum": 1],
                 "maximumIntervalDays": nonnegative, "automaticOptimizationEnabled": ["type": "boolean"],
                 "parameterCount": nonnegative,
                 "parameterSource": ["type": "string", "enum": ["populationDefaults", "personalized"]],
                 "activeParameterSetId": nullableUUID,
                 "activeParameterSource": ["type": ["string", "null"], "enum": ["populationDefault", "optimized", "imported", "legacyQuarantine", NSNull()]],
                 "optimizerParityVerified": ["type": "boolean"],
                 "optimizerStatus": ["type": "string", "enum": ["parityVerificationPending", "notRun", "promoted", "held", "rejected", "notEnoughData", "failed"]],
                 "personalizationStatus": ["type": "string", "enum": ["populationDefaults", "personalized", "unavailablePendingVerification"]],
                 "lastOptimizationDecision": ["type": ["string", "null"]],
                 "lastOptimizationReason": ["type": ["string", "null"]],
                 "lastOptimizationCompletedAt": ["oneOf": [timestamp, ["type": "null"]]],
                 "migrationStatus": ["type": ["string", "null"]],
                 "legacyParametersQuarantined": ["type": "boolean"],
                 "cohortCount": nonnegative, "personalizedCohortCount": nonnegative,
                 "inheritedCohortCount": nonnegative,
                 "pendingMaintenance": ["type": "boolean"],
                 "lastMaintenanceAt": ["oneOf": [timestamp, ["type": "null"]]]]
            ),
            "FSRSParameterSetArray": array(reference("FSRSParameterSet")),
            "FSRSParameterSet": object(
                ["id", "isActive", "weights", "modelVersion", "upstreamCommit", "sourceChecksum", "scope", "source", "metrics", "createdAt"],
                ["id": uuid, "isActive": ["type": "boolean"], "weights": array(["type": "number"]),
                 "modelVersion": ["type": "string"], "upstreamCommit": ["type": "string"],
                 "sourceChecksum": ["type": "string"], "fixtureChecksum": ["type": ["string", "null"]],
                 "scope": ["type": "string"], "cohortId": nullableUUID,
                 "source": ["type": "string", "enum": ["populationDefault", "optimized", "imported", "legacyQuarantine"]],
                 "inputFingerprint": ["type": ["string", "null"]],
                 "trainingCutoff": ["oneOf": [timestamp, ["type": "null"]]],
                 "metrics": ["type": "object", "additionalProperties": ["type": "number"]],
                 "previousParameterSetId": nullableUUID, "createdAt": timestamp]
            ),
            "FSRSOptimizationRunArray": array(reference("FSRSOptimizationRun")),
            "FSRSOptimizationRun": object(
                ["id", "presetId", "startedAt", "completedAt", "trainingCutoff", "inputFingerprint", "eligibleTargetCount", "distinctCardCount", "failureCount", "studyDayCount", "excludedCounts", "foldCount", "metrics", "decision"],
                ["id": uuid, "presetId": uuid, "cohortId": nullableUUID,
                 "startedAt": timestamp, "completedAt": timestamp,
                 "trainingCutoff": timestamp, "inputFingerprint": ["type": "string"],
                 "eligibleTargetCount": nonnegative, "distinctCardCount": nonnegative,
                 "failureCount": nonnegative, "studyDayCount": nonnegative,
                 "excludedCounts": ["type": "object", "additionalProperties": nonnegative],
                 "foldCount": nonnegative,
                 "metrics": ["type": "object", "additionalProperties": ["type": "number"]],
                 "decision": ["type": "string", "enum": ["promoted", "held", "rejected", "notEnoughData", "failed"]],
                 "reason": ["type": ["string", "null"]], "candidateParameterSetId": nullableUUID]
            ),
            "StudyScope": object(["kind"], [
                "kind": ["type": "string", "enum": ["allDecks", "unassigned", "deck"]],
                "deckId": uuid, "includeDescendants": ["type": "boolean"],
            ]),
            "CreateStudySessionInput": object(["scope"], ["scope": reference("StudyScope")]),
            "StudySession": object(
                ["id", "revision", "scope", "state", "createdAt", "lastActivityAt"],
                ["id": uuid, "revision": revision, "scope": reference("StudyScope"),
                 "state": ["type": "string"], "currentCardId": nullableUUID,
                 "createdAt": timestamp, "lastActivityAt": timestamp]
            ),
            "SkipStudyCardInput": object(["cardId"], ["cardId": uuid]),
            "SubmitReviewInput": object(["sessionId", "cardId", "rating", "durationMs"], [
                "sessionId": uuid, "cardId": uuid,
                "rating": ["type": "string", "enum": ["again", "hard", "good", "easy"]],
                "durationMs": [
                    "type": "integer", "minimum": 0,
                    "maximum": ReviewWorkloadTimingPolicy.maximumStoredMilliseconds,
                ],
            ]),
            "ReviewResult": object(
                ["reviewLogId", "revision", "previousPhase", "resultingPhase", "memory", "changeCursor"],
                ["reviewLogId": uuid, "revision": revision, "previousPhase": ["type": "string"],
                 "resultingPhase": ["type": "string"], "memory": reference("Memory"),
                 "changeCursor": nonnegative]
            ),
            "StudyResponse": object(
                ["id", "revision", "cardId", "itemId", "assetHash", "contentType", "fileExtension", "byteSize", "durationMs", "capturedAt", "submittedAt", "sourceTitle"],
                ["id": uuid, "revision": revision, "cardId": uuid, "itemId": uuid,
                 "assetHash": sha256, "contentType": ["type": "string", "const": "audio/mp4"],
                 "fileExtension": ["type": "string", "const": "m4a"], "byteSize": nonnegative,
                 "durationMs": ["type": "integer", "minimum": 1, "maximum": 1_800_000],
                 "capturedAt": timestamp, "submittedAt": timestamp, "sourceTitle": ["type": "string"]]
            ),
            "StudyResponseCollection": collection("StudyResponse"),
            "MediaReservation": object(
                ["assetHash", "kind", "fileExtension", "byteSize", "reservationId", "reservationExpiresAt"],
                ["assetHash": sha256, "kind": ["type": "string", "enum": ["audio", "image", "gif", "video"]],
                 "fileExtension": ["type": "string"], "byteSize": nonnegative,
                 "reservationId": uuid, "reservationExpiresAt": timestamp]
            ),
            "MediaMetadata": object(
                ["assetHash", "kind", "fileExtension", "byteSize", "referenceCount"],
                ["assetHash": sha256, "kind": ["type": "string"], "fileExtension": ["type": "string"],
                 "byteSize": nonnegative, "referenceCount": nonnegative]
            ),
            "ImportFileDeclaration": object(["relativePath", "byteSize", "sha256"], [
                "relativePath": ["type": "string"], "byteSize": nonnegative, "sha256": sha256,
            ]),
            "CreateImportInput": object(["format", "files"], [
                "format": ["type": "string", "enum": APIImportFormat.allCases.map(\.rawValue)],
                "itemTypeId": uuid, "csvItemTypeName": ["type": "string"],
                "files": array(reference("ImportFileDeclaration"), min: 1, max: 1),
            ]),
            "ImportFile": object(["id", "relativePath", "byteSize", "sha256", "uploaded"], [
                "id": uuid, "relativePath": ["type": "string"], "byteSize": nonnegative,
                "sha256": sha256, "uploaded": ["type": "boolean"],
            ]),
            "TransferReport": object(
                ["itemCount", "deckCount", "createdItemTypeCount", "reusedItemTypeCount", "warnings"],
                ["itemCount": nonnegative, "deckCount": nonnegative,
                 "createdItemTypeCount": nonnegative, "reusedItemTypeCount": nonnegative,
                 "warnings": array(["type": "string"])]
            ),
            "ImportJob": object(
                ["id", "revision", "format", "state", "files", "createdAt", "updatedAt"],
                ["id": uuid, "revision": revision, "format": ["type": "string"],
                 "state": ["type": "string"], "files": array(reference("ImportFile")),
                 "report": ["oneOf": [reference("TransferReport"), ["type": "null"]]],
                 "planToken": ["type": ["string", "null"]], "createdAt": timestamp, "updatedAt": timestamp]
            ),
            "CommitImportInput": object(["planToken"], ["planToken": ["type": "string"]]),
            "CreateExportInput": object(["format", "deckId"], [
                "format": ["type": "string", "const": "portableDeck"], "deckId": uuid,
            ]),
            "ExportJob": object(
                ["id", "revision", "format", "deckId", "state", "createdAt", "updatedAt"],
                ["id": uuid, "revision": revision, "format": ["type": "string", "const": "portableDeck"],
                 "deckId": uuid, "state": ["type": "string"],
                 "byteSize": ["type": ["integer", "null"], "minimum": 0],
                 "sha256": ["oneOf": [sha256, ["type": "null"]]],
                 "createdAt": timestamp, "updatedAt": timestamp]
            ),
            "Change": object(
                ["cursor", "transactionId", "sequence", "type", "resourceType", "resourceId", "revision", "tombstone", "occurredAt"],
                ["cursor": nonnegative, "transactionId": uuid, "sequence": nonnegative,
                 "type": ["type": "string"], "resourceType": ["type": "string"],
                 "resourceId": ["type": "string"], "revision": revision,
                 "tombstone": ["type": "boolean"], "occurredAt": timestamp]
            ),
            "ChangeCollection": collection("Change"),
            "ValidationError": object(["pointer", "code"], [
                "pointer": ["type": "string"], "code": ["type": "string"],
            ]),
            "ImpactSummary": object(
                ["affectedItemCount", "affectedCardCount", "affectedStudyResponseCount"],
                ["affectedItemCount": nonnegative, "affectedCardCount": nonnegative,
                 "affectedStudyResponseCount": nonnegative]
            ),
            "Problem": object(
                ["type", "title", "status", "code", "detail", "requestId"],
                ["type": ["type": "string", "format": "uri"], "title": ["type": "string"],
                 "status": ["type": "integer", "minimum": 400, "maximum": 599],
                 "code": ["type": "string"], "detail": ["type": "string"],
                 "requestId": uuid, "errors": array(reference("ValidationError")),
                 "requiredScope": ["type": "string"],
                 "impact": reference("ImpactSummary"),
                 "impactToken": ["type": "string"]]
            ),
        ].merging(documentSchemas) { _, new in new }
    }
}
