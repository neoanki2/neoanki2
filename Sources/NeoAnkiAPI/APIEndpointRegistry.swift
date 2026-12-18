import Foundation

package enum APIEndpointGroup: String, CaseIterable, Sendable {
    case discovery = "Discovery"
    case authentication = "Authentication and clients"
    case decks = "Decks"
    case itemTypes = "Item types"
    case items = "Items and tags"
    case study = "Cards and study"
    case scheduling = "Scheduling"
    case responses = "Responses and media"
    case vocabulary = "Vocabulary"
    case transfers = "Import and export"
    case events = "Changes and events"

    package var slug: String {
        switch self {
        case .discovery: "discovery"
        case .authentication: "authentication"
        case .decks: "decks"
        case .itemTypes: "item-types"
        case .items: "items-and-tags"
        case .study: "cards-and-study"
        case .scheduling: "scheduling"
        case .responses: "responses-and-media"
        case .vocabulary: "vocabulary"
        case .transfers: "import-and-export"
        case .events: "changes-and-events"
        }
    }
}

package enum APIEndpointAuthorization: Sendable, Equatable {
    case publicAccess
    case authenticated
    case scope(APIScope)
    case anyOf([APIScope])

    package var requiredScope: String? {
        switch self {
        case .publicAccess: nil
        case .authenticated: "any"
        case let .scope(scope): scope.rawValue
        case let .anyOf(scopes): scopes.map(\.rawValue).joined(separator: " or ")
        }
    }

    package var isProtected: Bool { self != .publicAccess }
}

/// Exhaustive identifiers for HTTP handlers exposed by version 1.
///
/// `APIOpenAPI` declares each endpoint with its handler, whose raw value is the
/// operation identifier, and `NeoAnkiAPIService` dispatches on it exhaustively.
/// Contract tests also require every case to appear exactly once, making this
/// the compiler-checked inventory for the public HTTP surface.
package enum APIEndpointHandler: String, CaseIterable, Sendable {
    case health, meta, openapi, pair, currentClient, revokeCurrentClient
    case listDecks, createDeck, getDeck, updateDeck
    case createDeckDeletionPlan, commitDeckDeletionPlan
    case createDeckResetPlan, commitDeckResetPlan, deckItemTypePolicy, setDeckItemTypePolicy, setItemTypeAvailability
    case listItemTypes, createItemType, validateItemType, getItemType
    case replaceItemType, deleteItemType, duplicateItemType
    case listItems, createItem, validateItem, bulkItems, getItem, replaceItem, deleteItem
    case duplicateChecks, candidateDuplicateChecks, listTags, renameTag, removeTag
    case listCards, getCard, patchCard, cardContent, reviewPreview, schedulingExplanation, resetCard
    case schedulingHealth, listSchedulingParameterSets, listSchedulingOptimizationRuns
    case createStudySession, getStudySession, endStudySession, nextStudyCard, skipStudyCard
    case submitReview, revertReview
    case listStudyResponses, getStudyResponse, deleteStudyResponse
    case downloadStudyResponse, headStudyResponse
    case uploadMedia, headMedia, downloadMedia, mediaMetadata
    case listKnownWords, getKnownWordsSnapshot, recordVocabularyJudgment, createVocabularySet
    case recordVocabularyJudgmentBatch, undoVocabularyJudgmentBatch
    case listVocabularyPacks, getVocabularyPack, deleteVocabularyPack
    case searchVocabularyEntries, getVocabularyEntry, resolveDictionaryForms, getVocabularyFrequencyBand
    case downloadVocabularyMedia, headVocabularyMedia
    case analyzeReading, lookUpReading, listLanguagePairs, planReadingTranscript
    case createVocabularyPackImport, getVocabularyPackImport, deleteVocabularyPackImport
    case uploadVocabularyPackFile, validateVocabularyPackImport, commitVocabularyPackImport
    case createImport, getImport, deleteImport, uploadImportFile, validateImport, commitImport
    case createExport, getExport, deleteExport, exportContent
    case changes, events

    package var additionalDescription: String? {
        switch self {
        case .createItem, .replaceItem, .validateItem:
            "Each new or edited cloze gap needs a cue. Supply hint for each marked blank. A correction can use marked original text, a target exercise can use a word bank, and Vocabulary Sets use the meaning as the cue. Image occlusion values use type imageOcclusion with a still-image media reference, occlusionMode, masks, and nextGroup. Image descriptions (altText) are optional. Each stable mask group generates a separate recall card. Use type rows for a list defined on the item type. A rich span can have a ruby reading attached to its entire text."
        case .createItemType, .validateItemType, .replaceItemType:
            "Lists declare typed columns and optional shared rows. Templates select lists, checkbox filters, starting suspension, and a response override. Item rows use the list ID as their field ID."
        case .nextStudyCard:
            "Reserves an eligible card using family-aware daily introductions and related-review spacing. Poetry/prose builder cards retain eligibility and scheduling; included parts appear in source order across New/Review phases. Skipped and repair cards return on later passes. Image occlusion cards expose occlusionGroup alongside structured masks; render masks until answer reveal and conceal answerText before reveal."
        case .reviewPreview, .schedulingExplanation:
            "Successful independent-card recalls include deterministic ±15% operational interval variation. rawIntervalDays retains the FSRS estimate; finalDueAt and intervalPolicyVersion describe the committed policy. Again retains immediate repair. Recognized poetry/prose builder cards retain their existing intervals."
        case .cardContent:
            "Image occlusion cards expose occlusionGroup alongside structured masks; render masks until answer reveal and conceal answerText before reveal."
        case .bulkItems:
            "Both dry runs and commits require cues for new or edited cloze gaps. Optional order atomically reconciles one generated deck against complete expected item snapshots. Both dry runs and commits reject stale snapshots; only New-card introduction times are reordered."
        case .uploadMedia:
            "Media bytes must match the declared kind. An M4A or M4B major brand identifies M4A audio even when generic MP4 brands are listed for compatibility. With NeoAnki-Media-Capture: browser (the media.browser-captures capability), the app normalizes what a browser page captured: audio that is a WebM recording with Opus becomes mono AAC .m4a of at most 30 seconds (recording_too_long or unreadable_recording, 422), and a PNG or JPEG image becomes a JPEG no larger than 1280 pixels, first cut to NeoAnki-Media-Crop when given (crop_outside_image or unreadable_image, 422)."
        case .createVocabularySet:
            "Creates a Vocabulary Set with a recognition card and a cloze card. The sentence must contain the term's expression, matched ignoring case, apostrophe and space variants, and Ukrainian, Russian, and Belarusian stress marks; a phrase's words may be separated by up to five words within one clause (take off in \"take it off\"). sentenceForm names how the sentence writes the term when it differs: an inflected form (\"took\") or separated parts joined by \" … \" (\"took … off\"). The recognition card bolds and the cloze card blanks each part, and the cloze answer accepts the parts typed with or without the \"…\"; occurrence chooses among the sentence's uses, counting from zero. The term may be the whole sentence (\"ごちそうさまでした。\"); its cloze card then asks for all of it from the meaning. The cloze answer must not appear elsewhere in the sentence or in the meaning. itemSource records where the sentence came from (title, http or https url, excerpt, and a textQuote locator for a page or a timestamp in seconds for a video), shown with the item and opened at that moment. screenshot (an image) and audio (the sentence spoken) attach uploads from POST /v1/media by reservationId, sha256, and fileExtension, as the upload returned them, and require media.write. The recognition card shows the screenshot and plays the audio on tap; the cloze card plays the audio only with the answer, which it would say. A set with media keeps its one example. Retrying the same Idempotency-Key and body returns the same set."
        case .listKnownWords:
            "Rows include state, the state of this exact term, and expressionState, the combined state of the spelling across all its meanings, which is the state to show for the word in text. Words with active but unreviewed cards are unfamiliar. Learning requires at least one review on an active card, including Again. Filter by expression to read one spelling; expression requires language and matches as a reader would, ignoring case, spacing, and, for Ukrainian, Russian, and Belarusian, stress marks and apostrophe variants. origin archivedReviews marks a word kept as known after the cards that proved it were deleted."
        case .getKnownWordsSnapshot:
            "Returns the combined reading state of every spelling (expressions) and dictionary form (lemmas) in one language, keyed by match key. Pass the version of a snapshot you hold as since; while it is still current the response contains only version, language, and unchanged true. To find the state of a word in text, use expressions for its match key; otherwise resolve its dictionary forms with a vocabulary pack and look each up in lemmas, then expressions. The word is known if every form is known or ignored and at least one is known, ignored if all are ignored, learning if any is learning, and unassessed otherwise."
        case .recordVocabularyJudgment:
            "Judgments are known, unfamiliar, ignored, or reviewHistory. Ignored hides a word, such as a name or brand, from reading highlights and word counts. term.lemma optionally records the dictionary form the spelling belongs to. Other judgment values are rejected."
        case .recordVocabularyJudgmentBatch:
            "Records 1 to 20,000 judgments in one change. The Idempotency-Key identifies the batch: retrying it returns the first receipt. Judgments that already apply are counted as unchanged and not written again. Use batchId to undo the whole change."
        case .undoVocabularyJudgmentBatch:
            "Restores the judgment each word had before the batch, except for words changed again since, which are counted as unchanged. The receipt describes the undo, whose batchId is new; retrying with the same Idempotency-Key returns the same receipt."
        case .resolveDictionaryForms:
            "Maps up to 2,000 words from text to the dictionary forms the pack lists for them, at most eight each. Matching ignores case and, where dictionaries mark stress, the stress marks that ordinary text omits. Only the pack's entries in the requested language count, through spellings of that language, and only forms in the word's alphabet: a Latin word does not map to a Cyrillic or Greek form, nor the reverse; other scripts are not filtered. A capitalized form (a name, an acronym) is left out when a lowercase form exists, except in German and Luxembourgish; forms whose entry has the word as its headword come first; forms that differ only in case or stress are given once, spelled as the word is when the pack has that spelling, else in lowercase. A Ukrainian word that maps to nothing as written is also tried in its modern spelling when it uses an older one (осїннї → осінні, кровъю → кров'ю, ґенетичної, памятках). In Japanese, forms are ordered best first: a conjugated verb or adjective (食べました, 来た) maps to its dictionary form (食べる, 来る) when an entry with that spelling has the matching part of speech, ahead of expressions written the same way (来た, “here it comes”); homophones are ordered by the pack's frequency when it has one, then by JMdict's usually-kana marks and how much the entry shows the word in use (した → 為る, いた → 居る). A Japanese conjugation ending or auxiliary on its own (ます, れた) is not a word and is omitted from data, as are words the pack does not contain."
        case .getVocabularyFrequencyBand:
            "Lists the pack's dictionary forms for a language from most to least frequent. offset and limit (1 to 20,000, default 1,000) select a band; sample instead returns that many evenly spaced words from the band. total counts every ranked form in the language."
        case .analyzeReading:
            "Reading Mode's analysis of page text, done in the app: each block is split into words as Chrome's Intl.Segmenter splits them (ICU), Japanese pieces join into dictionary words, hyphenated compounds the dictionary knows (door-nail) join into one, and Known Words spellings of several words become phrase units. Every unit has UTF-16 offsets into its block, its match key, its dictionary forms from the installed packs, its Known Words state, and whether it counts as vocabulary; coverage counts the countable units of the request. Dictionary forms come from packId when it covers the language with morphology, otherwise from it and up to two other installed packs with morphology for the language, merged in that order; with no such pack, units have no forms. Blocks are analyzed independently, so a page may be sent in screen-sized batches, visible blocks first; answers are cached per pack revision, so analyzing again after a judgment is cheap. Send at most 10,000 blocks and 1,000,000 UTF-16 code units of text (413 otherwise). With restOfPage, the response also lists what Mark the rest as known records: each distinct unassessed single word, except the touched expressions the reader opened and their words."
        case .lookUpReading:
            "The word panel's answer for an expression on a page: meanings from packId first, then other installed packs for the language, with regular English base forms, compound spellings, and dictionary forms tried in turn; a note for function words and words the dictionary lists only in other capitals, in which case automatic is false and no meaning is preselected; and the dictionary form a judgment saves (judgmentLemma). context.initial, or the sentence context of context.block (start and end are UTF-16 offsets), or context.before tells whether a capitalized word starts its sentence and may be an ordinary word (He). When the client may also read Known Words, state and cards are included with status, the word panel's status: state with its label and, for a known word, detail (Marked by you, Kept from deleted cards, From reviews, or Through its dictionary form); clozeMature, explicit (the spelling as a whole has your judgment, which reviewHistory clears), hasCards and hasReviewedCards for the spelling's own cards, and the judgmentLemma a judgment from the panel saves. Each example's minable tells whether Mine sentence offers it: its form appears once, ignoring case, beside other letters, and it is not the sentence of context.block; context.minable tells whether that sentence leaves letters beside the expression, so it can be mined."
        case .listLanguagePairs:
            "The learner's language pairs from Known Words → Languages, in their order: each learning language (a lowercase BCP 47 tag such as ja or pt-br) with the language its meanings are shown in. A learning language has at most one pair. Chrome Reading Mode uses the pair for the page's language; an empty list means none are set. Advertised as the vocabulary.language-pairs capability."
        case .planReadingTranscript:
            "Video sentence mining's subtitles, planned in the app: send the caption tracks a page offers in its own formats (YouTube json3 or srv1/srv3 XML, WebVTT, SRT, each as body with an optional format, otherwise sniffed; or cues a browser already parsed, in seconds) with their languages and kinds (captions or recognized). The app uses the best track in the learning language: human captions before recognized ones, a track's own language before a machine translation, then the order sent; a track that cannot be read or has no speech yields to the next. Its cues are grouped into phrases at silences, speaker changes, and sentence and clause ends, near 5.5 seconds and 12 words and at most 7 seconds and 16 words unless one human caption is longer; recognized words split where needed, and human captions are never split. start and end bound each phrase's text; playbackStart and playbackEnd are the wider window to play or record it without cutting a word. text is the whole track as the phrases join, and every textStart and textEnd is a UTF-16 offset into it. atoms are the timing units: each recognized word or segment (recognized true) or whole human caption (false). sentences come from segmenting text in the track's language, with standard abbreviations such as Dr. and Mr. kept inside their sentence, and a new speaker starting one; a stretch without sentence punctuation that crosses phrases, or a sentence over \(Int(APITranscriptLimits.maximumSentenceSeconds)) seconds, is cut at the phrases. Each sentence is timed by the atoms it overlaps: recognized words give word bounds, and a sentence that shares a human caption takes that caption's bounds with coarse true. Its playbackStart and playbackEnd follow the same lead and padding as a phrase's. Sound descriptions such as [Music] are dropped, and >> marks a new speaker. Send 1 to 8 tracks and at most 16,000,000 bytes (413 otherwise). no_captions_in_language (422) means no track is in the learning language; unreadable_captions (422) means none could be read. Advertised as the video.mining capability."
        default:
            nil
        }
    }
}

package struct APIEndpointParameter: Sendable, Equatable {
    package let name: String
    package let location: String
    package let isRequired: Bool
    package let description: String
}

package struct APIEndpointDefinition: Sendable, Equatable {
    package let pathTemplate: String
    package let method: APIHTTPMethod
    package let handler: APIEndpointHandler
    package let group: APIEndpointGroup
    package let summary: String
    package let description: String
    package let requiredScope: String?
    package let parameters: [APIEndpointParameter]
    package let acceptsRequestBody: Bool
    package let successStatus: Int
    package let requestSchema: String?
    package let responseSchema: String?
    package let successHeaders: [String]
    package let errorResponses: [String]

    package var operationID: String { handler.rawValue }

    package var queryParameters: Set<String> {
        Set(parameters.lazy.filter { $0.location == "query" }.map(\.name))
    }

    /// Whether a protected operation of this shape may change the library: it
    /// runs serialized with other mutations, reports `X-NeoAnki-Change-Cursor`,
    /// and takes an `Idempotency-Key`. Reading Mode's POSTs only read, and can
    /// take a while on a long page.
    package static func changesLibrary(pathTemplate: String, method: APIHTTPMethod) -> Bool {
        [.delete, .patch, .post, .put].contains(method) && !pathTemplate.hasPrefix("/v1/reading/")
    }

    /// See ``changesLibrary(pathTemplate:method:)``; public operations
    /// (pairing) never count.
    package var changesLibrary: Bool {
        requiredScope != nil && Self.changesLibrary(pathTemplate: pathTemplate, method: method)
    }

    /// Bodies that are files or caption tracks rather than JSON. They are exempt
    /// from the 5 MB JSON limit and check their own.
    package var acceptsLargeBody: Bool {
        switch handler {
        case .uploadMedia, .planReadingTranscript, .uploadImportFile, .uploadVocabularyPackFile: true
        default: false
        }
    }

    package func matches(path: String) -> Bool {
        pathParameters(in: path) != nil
    }

    /// The raw (still percent-encoded) path segments named by the template's
    /// `{placeholders}`, or nil when `path` does not have the template's shape.
    package func pathParameters(in path: String) -> [String: String]? {
        let expected = pathTemplate.split(separator: "/", omittingEmptySubsequences: false)
        let actual = path.split(separator: "/", omittingEmptySubsequences: false)
        guard expected.count == actual.count else { return nil }
        var parameters: [String: String] = [:]
        for (component, candidate) in zip(expected, actual) {
            if component.hasPrefix("{"), component.hasSuffix("}") {
                parameters[String(component.dropFirst().dropLast())] = String(candidate)
            } else if component != candidate {
                return nil
            }
        }
        return parameters
    }
}
