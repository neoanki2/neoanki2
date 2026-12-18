---
title: Vocabulary
description: Generated NeoAnki local API operations for vocabulary.
audience: api
contract_digest: sha256:fcddb08e6c6748f6a0d0503e8df871a4e40245cb61512c97aa2ede618dd20f9b
parent: Local API reference
permalink: /api/vocabulary/
---

# Vocabulary

[API reference]({{ '/api/' | relative_url }}) · [OpenAPI JSON]({{ '/api/openapi.json' | relative_url }})

## `GET /v1/known-words`

List known words through the loopback-only NeoAnki API. Rows include state, the state of this exact term, and expressionState, the combined state of the spelling across all its meanings, which is the state to show for the word in text. Words with active but unreviewed cards are unfamiliar. Learning requires at least one review on an active card, including Again. Filter by expression to read one spelling; expression requires language and matches as a reader would, ignoring case, spacing, and, for Ukrainian, Russian, and Belarusian, stress marks and apostrophe variants. origin archivedReviews marks a word kept as known after the cards that proved it were deleted.

- **Operation ID:** `listKnownWords`
- **Authorization:** Bearer token with `known-words.read`
- **Success:** `200` with [KnownWordCollection]({{ '/api/schemas/#schema-knownwordcollection' | relative_url }})
- **Request body:** None
- **Success headers:** None
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `language` — query; optional. The language query parameter.
- `expression` — query; optional. Spelling to match as a reader would. Requires language.
- `limit` — query; optional. Maximum number of results to return.
- `cursor` — query; optional. Opaque cursor returned by the preceding page.

### Example request

```bash
curl --request GET \
  'http://127.0.0.1:8766/v1/known-words' \
  --header 'Authorization: Bearer <token>'
```
## `POST /v1/known-words/judgment-batches`

Record vocabulary judgment batch through the loopback-only NeoAnki API. Records 1 to 20,000 judgments in one change. The Idempotency-Key identifies the batch: retrying it returns the first receipt. Judgments that already apply are counted as unchanged and not written again. Use batchId to undo the whole change.

- **Operation ID:** `recordVocabularyJudgmentBatch`
- **Authorization:** Bearer token with `known-words.write`
- **Success:** `201` with [VocabularyJudgmentBatchReceipt]({{ '/api/schemas/#schema-vocabularyjudgmentbatchreceipt' | relative_url }})
- **Request body:** [VocabularyJudgmentBatchInput]({{ '/api/schemas/#schema-vocabularyjudgmentbatchinput' | relative_url }})
- **Success headers:** `X-NeoAnki-Change-Cursor`
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `Idempotency-Key` — header; required. Caller-generated key used to replay a mutation safely.

### Example request

```bash
curl --request POST \
  'http://127.0.0.1:8766/v1/known-words/judgment-batches' \
  --header 'Authorization: Bearer <token>' \
  --header 'Content-Type: application/json' \
  --data '<request-json>'
```
## `POST /v1/known-words/judgment-batches/{id}/undo`

Undo vocabulary judgment batch through the loopback-only NeoAnki API. Restores the judgment each word had before the batch, except for words changed again since, which are counted as unchanged. The receipt describes the undo, whose batchId is new; retrying with the same Idempotency-Key returns the same receipt.

- **Operation ID:** `undoVocabularyJudgmentBatch`
- **Authorization:** Bearer token with `known-words.write`
- **Success:** `200` with [VocabularyJudgmentBatchReceipt]({{ '/api/schemas/#schema-vocabularyjudgmentbatchreceipt' | relative_url }})
- **Request body:** None
- **Success headers:** `X-NeoAnki-Change-Cursor`
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `id` — path; required. Resource identifier.
- `Idempotency-Key` — header; required. Caller-generated key used to replay a mutation safely.

### Example request

```bash
curl --request POST \
  'http://127.0.0.1:8766/v1/known-words/judgment-batches/{id}/undo' \
  --header 'Authorization: Bearer <token>'
```
## `POST /v1/known-words/judgments`

Record vocabulary judgment through the loopback-only NeoAnki API. Judgments are known, unfamiliar, ignored, or reviewHistory. Ignored hides a word, such as a name or brand, from reading highlights and word counts. term.lemma optionally records the dictionary form the spelling belongs to. Other judgment values are rejected.

- **Operation ID:** `recordVocabularyJudgment`
- **Authorization:** Bearer token with `known-words.write`
- **Success:** `200` with [VocabularyJudgmentChange]({{ '/api/schemas/#schema-vocabularyjudgmentchange' | relative_url }})
- **Request body:** [VocabularyJudgmentInput]({{ '/api/schemas/#schema-vocabularyjudgmentinput' | relative_url }})
- **Success headers:** `X-NeoAnki-Change-Cursor`
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `Idempotency-Key` — header; required. Caller-generated key used to replay a mutation safely.

### Example request

```bash
curl --request POST \
  'http://127.0.0.1:8766/v1/known-words/judgments' \
  --header 'Authorization: Bearer <token>' \
  --header 'Content-Type: application/json' \
  --data '<request-json>'
```
## `GET /v1/known-words/snapshot`

Get known words snapshot through the loopback-only NeoAnki API. Returns the combined reading state of every spelling (expressions) and dictionary form (lemmas) in one language, keyed by match key. Pass the version of a snapshot you hold as since; while it is still current the response contains only version, language, and unchanged true. To find the state of a word in text, use expressions for its match key; otherwise resolve its dictionary forms with a vocabulary pack and look each up in lemmas, then expressions. The word is known if every form is known or ignored and at least one is known, ignored if all are ignored, learning if any is learning, and unassessed otherwise.

- **Operation ID:** `getKnownWordsSnapshot`
- **Authorization:** Bearer token with `known-words.read`
- **Success:** `200` with [KnownWordsSnapshot]({{ '/api/schemas/#schema-knownwordssnapshot' | relative_url }})
- **Request body:** None
- **Success headers:** None
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `language` — query; required. The language query parameter.
- `since` — query; optional. Version of a snapshot the caller already holds.

### Example request

```bash
curl --request GET \
  'http://127.0.0.1:8766/v1/known-words/snapshot' \
  --header 'Authorization: Bearer <token>'
```
## `GET /v1/language-pairs`

List language pairs through the loopback-only NeoAnki API. The learner's language pairs from Known Words → Languages, in their order: each learning language (a lowercase BCP 47 tag such as ja or pt-br) with the language its meanings are shown in. A learning language has at most one pair. Chrome Reading Mode uses the pair for the page's language; an empty list means none are set. Advertised as the vocabulary.language-pairs capability.

- **Operation ID:** `listLanguagePairs`
- **Authorization:** Bearer token with `vocabulary.read`
- **Success:** `200` with [LanguagePairCollection]({{ '/api/schemas/#schema-languagepaircollection' | relative_url }})
- **Request body:** None
- **Success headers:** None
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Example request

```bash
curl --request GET \
  'http://127.0.0.1:8766/v1/language-pairs' \
  --header 'Authorization: Bearer <token>'
```
## `POST /v1/reading/analysis`

Analyze reading through the loopback-only NeoAnki API. Reading Mode's analysis of page text, done in the app: each block is split into words as Chrome's Intl.Segmenter splits them (ICU), Japanese pieces join into dictionary words, hyphenated compounds the dictionary knows (door-nail) join into one, and Known Words spellings of several words become phrase units. Every unit has UTF-16 offsets into its block, its match key, its dictionary forms from the installed packs, its Known Words state, and whether it counts as vocabulary; coverage counts the countable units of the request. Dictionary forms come from packId when it covers the language with morphology, otherwise from it and up to two other installed packs with morphology for the language, merged in that order; with no such pack, units have no forms. Blocks are analyzed independently, so a page may be sent in screen-sized batches, visible blocks first; answers are cached per pack revision, so analyzing again after a judgment is cheap. Send at most 10,000 blocks and 1,000,000 UTF-16 code units of text (413 otherwise). With restOfPage, the response also lists what Mark the rest as known records: each distinct unassessed single word, except the touched expressions the reader opened and their words.

- **Operation ID:** `analyzeReading`
- **Authorization:** Bearer token with `known-words.read`
- **Success:** `200` with [ReadingAnalysis]({{ '/api/schemas/#schema-readinganalysis' | relative_url }})
- **Request body:** [ReadingAnalysisInput]({{ '/api/schemas/#schema-readinganalysisinput' | relative_url }})
- **Success headers:** None
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Example request

```bash
curl --request POST \
  'http://127.0.0.1:8766/v1/reading/analysis' \
  --header 'Authorization: Bearer <token>' \
  --header 'Content-Type: application/json' \
  --data '<request-json>'
```
## `POST /v1/reading/lookups`

Look up reading through the loopback-only NeoAnki API. The word panel's answer for an expression on a page: meanings from packId first, then other installed packs for the language, with regular English base forms, compound spellings, and dictionary forms tried in turn; a note for function words and words the dictionary lists only in other capitals, in which case automatic is false and no meaning is preselected; and the dictionary form a judgment saves (judgmentLemma). context.initial, or the sentence context of context.block (start and end are UTF-16 offsets), or context.before tells whether a capitalized word starts its sentence and may be an ordinary word (He). When the client may also read Known Words, state and cards are included with status, the word panel's status: state with its label and, for a known word, detail (Marked by you, Kept from deleted cards, From reviews, or Through its dictionary form); clozeMature, explicit (the spelling as a whole has your judgment, which reviewHistory clears), hasCards and hasReviewedCards for the spelling's own cards, and the judgmentLemma a judgment from the panel saves. Each example's minable tells whether Mine sentence offers it: its form appears once, ignoring case, beside other letters, and it is not the sentence of context.block; context.minable tells whether that sentence leaves letters beside the expression, so it can be mined.

- **Operation ID:** `lookUpReading`
- **Authorization:** Bearer token with `vocabulary.read`
- **Success:** `200` with [ReadingLookup]({{ '/api/schemas/#schema-readinglookup' | relative_url }})
- **Request body:** [ReadingLookupInput]({{ '/api/schemas/#schema-readinglookupinput' | relative_url }})
- **Success headers:** None
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Example request

```bash
curl --request POST \
  'http://127.0.0.1:8766/v1/reading/lookups' \
  --header 'Authorization: Bearer <token>' \
  --header 'Content-Type: application/json' \
  --data '<request-json>'
```
## `POST /v1/reading/transcripts`

Plan reading transcript through the loopback-only NeoAnki API. Video sentence mining's subtitles, planned in the app: send the caption tracks a page offers in its own formats (YouTube json3 or srv1/srv3 XML, WebVTT, SRT, each as body with an optional format, otherwise sniffed; or cues a browser already parsed, in seconds) with their languages and kinds (captions or recognized). The app uses the best track in the learning language: human captions before recognized ones, a track's own language before a machine translation, then the order sent; a track that cannot be read or has no speech yields to the next. Its cues are grouped into phrases at silences, speaker changes, and sentence and clause ends, near 5.5 seconds and 12 words and at most 7 seconds and 16 words unless one human caption is longer; recognized words split where needed, and human captions are never split. start and end bound each phrase's text; playbackStart and playbackEnd are the wider window to play or record it without cutting a word. text is the whole track as the phrases join, and every textStart and textEnd is a UTF-16 offset into it. atoms are the timing units: each recognized word or segment (recognized true) or whole human caption (false). sentences come from segmenting text in the track's language, with standard abbreviations such as Dr. and Mr. kept inside their sentence, and a new speaker starting one; a stretch without sentence punctuation that crosses phrases, or a sentence over 30 seconds, is cut at the phrases. Each sentence is timed by the atoms it overlaps: recognized words give word bounds, and a sentence that shares a human caption takes that caption's bounds with coarse true. Its playbackStart and playbackEnd follow the same lead and padding as a phrase's. Sound descriptions such as [Music] are dropped, and >> marks a new speaker. Send 1 to 8 tracks and at most 16,000,000 bytes (413 otherwise). no_captions_in_language (422) means no track is in the learning language; unreadable_captions (422) means none could be read. Advertised as the video.mining capability.

- **Operation ID:** `planReadingTranscript`
- **Authorization:** Bearer token with `any`
- **Success:** `200` with [ReadingTranscript]({{ '/api/schemas/#schema-readingtranscript' | relative_url }})
- **Request body:** [ReadingTranscriptInput]({{ '/api/schemas/#schema-readingtranscriptinput' | relative_url }})
- **Success headers:** None
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Example request

```bash
curl --request POST \
  'http://127.0.0.1:8766/v1/reading/transcripts' \
  --header 'Authorization: Bearer <token>' \
  --header 'Content-Type: application/json' \
  --data '<request-json>'
```
## `POST /v1/vocabulary-pack-imports`

Create vocabulary pack import through the loopback-only NeoAnki API.

- **Operation ID:** `createVocabularyPackImport`
- **Authorization:** Bearer token with `vocabulary.write`
- **Success:** `201` with [VocabularyPackImport]({{ '/api/schemas/#schema-vocabularypackimport' | relative_url }})
- **Request body:** [CreateVocabularyPackImportInput]({{ '/api/schemas/#schema-createvocabularypackimportinput' | relative_url }})
- **Success headers:** `ETag`, `Location`, `X-NeoAnki-Change-Cursor`
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `Idempotency-Key` — header; optional. Caller-generated key used to replay a mutation safely.

### Example request

```bash
curl --request POST \
  'http://127.0.0.1:8766/v1/vocabulary-pack-imports' \
  --header 'Authorization: Bearer <token>' \
  --header 'Content-Type: application/json' \
  --data '<request-json>'
```
## `DELETE /v1/vocabulary-pack-imports/{id}`

Delete vocabulary pack import through the loopback-only NeoAnki API.

- **Operation ID:** `deleteVocabularyPackImport`
- **Authorization:** Bearer token with `vocabulary.write`
- **Success:** `204` with no response body
- **Request body:** None
- **Success headers:** `X-NeoAnki-Change-Cursor`
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `id` — path; required. Resource identifier.
- `Idempotency-Key` — header; optional. Caller-generated key used to replay a mutation safely.
- `If-Match` — header; required. Current quoted resource revision.

### Example request

```bash
curl --request DELETE \
  'http://127.0.0.1:8766/v1/vocabulary-pack-imports/{id}' \
  --header 'Authorization: Bearer <token>'
```
## `GET /v1/vocabulary-pack-imports/{id}`

Get vocabulary pack import through the loopback-only NeoAnki API.

- **Operation ID:** `getVocabularyPackImport`
- **Authorization:** Bearer token with `vocabulary.write`
- **Success:** `200` with [VocabularyPackImport]({{ '/api/schemas/#schema-vocabularypackimport' | relative_url }})
- **Request body:** None
- **Success headers:** `ETag`
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `id` — path; required. Resource identifier.

### Example request

```bash
curl --request GET \
  'http://127.0.0.1:8766/v1/vocabulary-pack-imports/{id}' \
  --header 'Authorization: Bearer <token>'
```
## `POST /v1/vocabulary-pack-imports/{id}/commits`

Commit vocabulary pack import through the loopback-only NeoAnki API.

- **Operation ID:** `commitVocabularyPackImport`
- **Authorization:** Bearer token with `vocabulary.write`
- **Success:** `200` with [VocabularyPackImport]({{ '/api/schemas/#schema-vocabularypackimport' | relative_url }})
- **Request body:** None
- **Success headers:** `ETag`, `Location`, `X-NeoAnki-Change-Cursor`
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `id` — path; required. Resource identifier.
- `Idempotency-Key` — header; required. Caller-generated key used to replay a mutation safely.
- `If-Match` — header; required. Current quoted resource revision.

### Example request

```bash
curl --request POST \
  'http://127.0.0.1:8766/v1/vocabulary-pack-imports/{id}/commits' \
  --header 'Authorization: Bearer <token>'
```
## `PUT /v1/vocabulary-pack-imports/{id}/files/{fileId}`

Upload vocabulary pack file through the loopback-only NeoAnki API.

- **Operation ID:** `uploadVocabularyPackFile`
- **Authorization:** Bearer token with `vocabulary.write`
- **Success:** `200` with [VocabularyPackImport]({{ '/api/schemas/#schema-vocabularypackimport' | relative_url }})
- **Request body:** [Binary]({{ '/api/schemas/#schema-binary' | relative_url }})
- **Success headers:** `ETag`, `X-NeoAnki-Change-Cursor`
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `id` — path; required. Resource identifier.
- `fileId` — path; required. Staged file identifier.
- `Idempotency-Key` — header; optional. Caller-generated key used to replay a mutation safely.
- `If-Match` — header; required. Current quoted resource revision.

### Example request

```bash
curl --request PUT \
  'http://127.0.0.1:8766/v1/vocabulary-pack-imports/{id}/files/{fileId}' \
  --header 'Authorization: Bearer <token>' \
  --header 'Content-Type: application/json' \
  --data '<request-json>'
```
## `POST /v1/vocabulary-pack-imports/{id}/validations`

Validate vocabulary pack import through the loopback-only NeoAnki API.

- **Operation ID:** `validateVocabularyPackImport`
- **Authorization:** Bearer token with `vocabulary.write`
- **Success:** `200` with [VocabularyPackImport]({{ '/api/schemas/#schema-vocabularypackimport' | relative_url }})
- **Request body:** None
- **Success headers:** `ETag`, `X-NeoAnki-Change-Cursor`
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `id` — path; required. Resource identifier.
- `Idempotency-Key` — header; optional. Caller-generated key used to replay a mutation safely.

### Example request

```bash
curl --request POST \
  'http://127.0.0.1:8766/v1/vocabulary-pack-imports/{id}/validations' \
  --header 'Authorization: Bearer <token>'
```
## `GET /v1/vocabulary-packs`

List vocabulary packs through the loopback-only NeoAnki API.

- **Operation ID:** `listVocabularyPacks`
- **Authorization:** Bearer token with `vocabulary.read`
- **Success:** `200` with [VocabularyPackCollection]({{ '/api/schemas/#schema-vocabularypackcollection' | relative_url }})
- **Request body:** None
- **Success headers:** None
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Example request

```bash
curl --request GET \
  'http://127.0.0.1:8766/v1/vocabulary-packs' \
  --header 'Authorization: Bearer <token>'
```
## `DELETE /v1/vocabulary-packs/{id}`

Delete vocabulary pack through the loopback-only NeoAnki API.

- **Operation ID:** `deleteVocabularyPack`
- **Authorization:** Bearer token with `vocabulary.write`
- **Success:** `204` with no response body
- **Request body:** None
- **Success headers:** `X-NeoAnki-Change-Cursor`
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `id` — path; required. Resource identifier.
- `Idempotency-Key` — header; optional. Caller-generated key used to replay a mutation safely.
- `If-Match` — header; required. Current quoted resource revision.

### Example request

```bash
curl --request DELETE \
  'http://127.0.0.1:8766/v1/vocabulary-packs/{id}' \
  --header 'Authorization: Bearer <token>'
```
## `GET /v1/vocabulary-packs/{id}`

Get vocabulary pack through the loopback-only NeoAnki API.

- **Operation ID:** `getVocabularyPack`
- **Authorization:** Bearer token with `vocabulary.read`
- **Success:** `200` with [VocabularyPack]({{ '/api/schemas/#schema-vocabularypack' | relative_url }})
- **Request body:** None
- **Success headers:** `ETag`
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `id` — path; required. Resource identifier.

### Example request

```bash
curl --request GET \
  'http://127.0.0.1:8766/v1/vocabulary-packs/{id}' \
  --header 'Authorization: Bearer <token>'
```
## `POST /v1/vocabulary-packs/{id}/dictionary-forms`

Resolve dictionary forms through the loopback-only NeoAnki API. Maps up to 2,000 words from text to the dictionary forms the pack lists for them, at most eight each. Matching ignores case and, where dictionaries mark stress, the stress marks that ordinary text omits. Only the pack's entries in the requested language count, through spellings of that language, and only forms in the word's alphabet: a Latin word does not map to a Cyrillic or Greek form, nor the reverse; other scripts are not filtered. A capitalized form (a name, an acronym) is left out when a lowercase form exists, except in German and Luxembourgish; forms whose entry has the word as its headword come first; forms that differ only in case or stress are given once, spelled as the word is when the pack has that spelling, else in lowercase. A Ukrainian word that maps to nothing as written is also tried in its modern spelling when it uses an older one (осїннї → осінні, кровъю → кров'ю, ґенетичної, памятках). In Japanese, forms are ordered best first: a conjugated verb or adjective (食べました, 来た) maps to its dictionary form (食べる, 来る) when an entry with that spelling has the matching part of speech, ahead of expressions written the same way (来た, “here it comes”); homophones are ordered by the pack's frequency when it has one, then by JMdict's usually-kana marks and how much the entry shows the word in use (した → 為る, いた → 居る). A Japanese conjugation ending or auxiliary on its own (ます, れた) is not a word and is omitted from data, as are words the pack does not contain.

- **Operation ID:** `resolveDictionaryForms`
- **Authorization:** Bearer token with `vocabulary.read`
- **Success:** `200` with [DictionaryForms]({{ '/api/schemas/#schema-dictionaryforms' | relative_url }})
- **Request body:** [DictionaryFormsInput]({{ '/api/schemas/#schema-dictionaryformsinput' | relative_url }})
- **Success headers:** `X-NeoAnki-Change-Cursor`
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `id` — path; required. Resource identifier.
- `Idempotency-Key` — header; optional. Caller-generated key used to replay a mutation safely.

### Example request

```bash
curl --request POST \
  'http://127.0.0.1:8766/v1/vocabulary-packs/{id}/dictionary-forms' \
  --header 'Authorization: Bearer <token>' \
  --header 'Content-Type: application/json' \
  --data '<request-json>'
```
## `GET /v1/vocabulary-packs/{id}/entries`

Search vocabulary entries through the loopback-only NeoAnki API.

- **Operation ID:** `searchVocabularyEntries`
- **Authorization:** Bearer token with `vocabulary.read`
- **Success:** `200` with [LexicalEntryCollection]({{ '/api/schemas/#schema-lexicalentrycollection' | relative_url }})
- **Request body:** None
- **Success headers:** None
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `id` — path; required. Resource identifier.
- `query` — query; required. Search text.
- `mode` — query; optional. The mode query parameter.
- `limit` — query; optional. Maximum number of results to return.
- `language` — query; optional. The language query parameter.

### Example request

```bash
curl --request GET \
  'http://127.0.0.1:8766/v1/vocabulary-packs/{id}/entries' \
  --header 'Authorization: Bearer <token>'
```
## `GET /v1/vocabulary-packs/{id}/entries/{entryId}`

Get vocabulary entry through the loopback-only NeoAnki API.

- **Operation ID:** `getVocabularyEntry`
- **Authorization:** Bearer token with `vocabulary.read`
- **Success:** `200` with [LexicalEntry]({{ '/api/schemas/#schema-lexicalentry' | relative_url }})
- **Request body:** None
- **Success headers:** None
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `id` — path; required. Resource identifier.
- `entryId` — path; required. The entryId path parameter.

### Example request

```bash
curl --request GET \
  'http://127.0.0.1:8766/v1/vocabulary-packs/{id}/entries/{entryId}' \
  --header 'Authorization: Bearer <token>'
```
## `GET /v1/vocabulary-packs/{id}/frequency-band`

Get vocabulary frequency band through the loopback-only NeoAnki API. Lists the pack's dictionary forms for a language from most to least frequent. offset and limit (1 to 20,000, default 1,000) select a band; sample instead returns that many evenly spaced words from the band. total counts every ranked form in the language.

- **Operation ID:** `getVocabularyFrequencyBand`
- **Authorization:** Bearer token with `vocabulary.read`
- **Success:** `200` with [VocabularyFrequencyBand]({{ '/api/schemas/#schema-vocabularyfrequencyband' | relative_url }})
- **Request body:** None
- **Success headers:** None
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `id` — path; required. Resource identifier.
- `language` — query; required. The language query parameter.
- `offset` — query; optional. Number of most frequent words to skip.
- `limit` — query; optional. Maximum number of results to return.
- `sample` — query; optional. Number of evenly spaced words to return from the band.

### Example request

```bash
curl --request GET \
  'http://127.0.0.1:8766/v1/vocabulary-packs/{id}/frequency-band' \
  --header 'Authorization: Bearer <token>'
```
## `GET /v1/vocabulary-packs/{id}/media`

Download vocabulary media through the loopback-only NeoAnki API.

- **Operation ID:** `downloadVocabularyMedia`
- **Authorization:** Bearer token with `vocabulary.read`
- **Success:** `200` with [Binary]({{ '/api/schemas/#schema-binary' | relative_url }})
- **Request body:** None
- **Success headers:** `Accept-Ranges`, `Content-Length`, `Digest`
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `id` — path; required. Resource identifier.
- `path` — query; required. The path query parameter.

### Example request

```bash
curl --request GET \
  'http://127.0.0.1:8766/v1/vocabulary-packs/{id}/media' \
  --header 'Authorization: Bearer <token>'
```
## `HEAD /v1/vocabulary-packs/{id}/media`

Head vocabulary media through the loopback-only NeoAnki API.

- **Operation ID:** `headVocabularyMedia`
- **Authorization:** Bearer token with `vocabulary.read`
- **Success:** `200` with no response body
- **Request body:** None
- **Success headers:** `Accept-Ranges`, `Content-Length`, `Digest`
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `id` — path; required. Resource identifier.
- `path` — query; required. The path query parameter.

### Example request

```bash
curl --request HEAD \
  'http://127.0.0.1:8766/v1/vocabulary-packs/{id}/media' \
  --header 'Authorization: Bearer <token>'
```
## `POST /v1/vocabulary-sets`

Create vocabulary set through the loopback-only NeoAnki API. Creates a Vocabulary Set with a recognition card and a cloze card. The sentence must contain the term's expression, matched ignoring case, apostrophe and space variants, and Ukrainian, Russian, and Belarusian stress marks; a phrase's words may be separated by up to five words within one clause (take off in "take it off"). sentenceForm names how the sentence writes the term when it differs: an inflected form ("took") or separated parts joined by " … " ("took … off"). The recognition card bolds and the cloze card blanks each part, and the cloze answer accepts the parts typed with or without the "…"; occurrence chooses among the sentence's uses, counting from zero. The term may be the whole sentence ("ごちそうさまでした。"); its cloze card then asks for all of it from the meaning. The cloze answer must not appear elsewhere in the sentence or in the meaning. itemSource records where the sentence came from (title, http or https url, excerpt, and a textQuote locator for a page or a timestamp in seconds for a video), shown with the item and opened at that moment. screenshot (an image) and audio (the sentence spoken) attach uploads from POST /v1/media by reservationId, sha256, and fileExtension, as the upload returned them, and require media.write. The recognition card shows the screenshot and plays the audio on tap; the cloze card plays the audio only with the answer, which it would say. A set with media keeps its one example. Retrying the same Idempotency-Key and body returns the same set.

- **Operation ID:** `createVocabularySet`
- **Authorization:** Bearer token with `items.write`
- **Success:** `201` with [VocabularySetReceipt]({{ '/api/schemas/#schema-vocabularysetreceipt' | relative_url }})
- **Request body:** [VocabularySetInput]({{ '/api/schemas/#schema-vocabularysetinput' | relative_url }})
- **Success headers:** `X-NeoAnki-Change-Cursor`
- **Errors:** `default` using the [shared problem format]({{ '/api/errors/' | relative_url }})

### Parameters

- `Idempotency-Key` — header; required. Caller-generated key used to replay a mutation safely.

### Example request

```bash
curl --request POST \
  'http://127.0.0.1:8766/v1/vocabulary-sets' \
  --header 'Authorization: Bearer <token>' \
  --header 'Content-Type: application/json' \
  --data '<request-json>'
```

Contract digest: `sha256:fcddb08e6c6748f6a0d0503e8df871a4e40245cb61512c97aa2ede618dd20f9b`.

_Generated from the runtime endpoint registry; do not edit by hand._
