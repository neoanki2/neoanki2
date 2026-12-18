---
title: API schemas
description: Generated request and response schemas for the NeoAnki local API.
audience: api
contract_digest: sha256:fcddb08e6c6748f6a0d0503e8df871a4e40245cb61512c97aa2ede618dd20f9b
parent: Local API reference
permalink: /api/schemas/
---

# API schemas

[API reference]({{ '/api/' | relative_url }}) · [OpenAPI JSON]({{ '/api/openapi.json' | relative_url }})

## Binary {#schema-binary}

Type: **string**.

## BulkItemImpact {#schema-bulkitemimpact}

Type: **object**.

### Properties

- `createdItemCount` — integer; required
- `deletedItemCount` — integer; required
- `replacedItemCount` — integer; required
- `resultingCardCount` — integer; required

## BulkItemOperation {#schema-bulkitemoperation}

Type: **object**.

### Properties

- `action` — string; required
- `item` — CreateItemInput; optional
- `itemId` — string; optional
- `operationId` — string; required

## BulkItemResult {#schema-bulkitemresult}

Type: **object**.

### Properties

- `action` — string; required
- `cardIds` — array of string; required
- `itemId` — string; required
- `operationId` — string; required

## BulkItemsInput {#schema-bulkitemsinput}

Type: **object**.

### Properties

- `atomic` — boolean; required
- `dryRun` — boolean; required
- `operations` — array of BulkItemOperation; required
- `order` — OrderedItemsInput; optional

## BulkItemsResult {#schema-bulkitemsresult}

Type: **object**.

### Properties

- `dryRun` — boolean; required
- `impact` — BulkItemImpact; required
- `results` — array of BulkItemResult; required

## Card {#schema-card}

Type: **object**.

### Properties

- `clozeGroup` — integer or null; optional
- `deckId` — string or null; optional
- `id` — string; required
- `isSuspended` — boolean; required
- `itemId` — string; required
- `maturityStatus` — string; required
- `memory` — Memory; required
- `occlusionGroup` — integer or null; optional
- `revision` — integer; required
- `rowSelections` — array of CardRowSelection; optional
- `skill` — Skill; required
- `templateId` — string; required

## CardCollection {#schema-cardcollection}

Type: **object**.

### Properties

- `data` — array of Card; required
- `page` — PageInfo; required

## CardCreation {#schema-cardcreation}

Type: **object**.

### Properties

- `checkedFieldIds` — array of string; optional
- `listIds` — array of string; required
- `newCardsFromOneItem` — ItemIntroductionLimit; optional
- `progression` — PracticeProgression; optional
- `startSuspended` — boolean; required

## CardRowSelection {#schema-cardrowselection}

Type: **object**.

### Properties

- `listId` — string; required
- `rowId` — string; required

## Change {#schema-change}

Type: **object**.

### Properties

- `cursor` — integer; required
- `occurredAt` — string; required
- `resourceId` — string; required
- `resourceType` — string; required
- `revision` — integer; required
- `sequence` — integer; required
- `tombstone` — boolean; required
- `transactionId` — string; required
- `type` — string; required

## ChangeCollection {#schema-changecollection}

Type: **object**.

### Properties

- `data` — array of Change; required
- `page` — PageInfo; required

## Client {#schema-client}

Type: **object**.

### Properties

- `createdAt` — string; required
- `displayName` — string; required
- `id` — string; required
- `origin` — string or null; optional
- `revision` — integer; required
- `scopes` — array of string; required

## ClozeSpan {#schema-clozespan}

Type: **object**.

### Properties

- `group` — integer; required
- `hint` — string; optional
- `length` — integer; required
- `start` — integer; required

## CommitImportInput {#schema-commitimportinput}

Type: **object**.

### Properties

- `planToken` — string; required

## Condition {#schema-condition}

Type: **object**.

### Properties

- `conditions` — array of Condition; optional
- `fieldId` — string; optional
- `kind` — string; required

## ConfirmInput {#schema-confirminput}

Type: **object**.

### Properties

- `confirm` — boolean; optional

## ContentValue {#schema-contentvalue}

Type: **object or object or object or object or object or object or object or object or object or object or object**.

## CreateDeckDeletionPlanInput {#schema-createdeckdeletionplaninput}

Type: **object**.

### Properties

- `deckId` — string; required
- `policy` — string; required

## CreateDeckInput {#schema-createdeckinput}

Type: **object**.

### Properties

- `id` — string; optional
- `name` — string; required
- `newCardsPerDay` — integer or null; optional
- `parentId` — string or null; optional

## CreateExportInput {#schema-createexportinput}

Type: **object**.

### Properties

- `deckId` — string; required
- `format` — string; required

## CreateImportInput {#schema-createimportinput}

Type: **object**.

### Properties

- `csvItemTypeName` — string; optional
- `files` — array of ImportFileDeclaration; required
- `format` — string; required
- `itemTypeId` — string; optional

## CreateItemInput {#schema-createiteminput}

Type: **object**.

### Properties

- `deckId` — string or null; optional
- `fields` — array of FieldValue; required
- `id` — string; optional
- `itemTypeId` — string; required
- `source` — object; optional
- `tags` — array of string; required

## CreateStudySessionInput {#schema-createstudysessioninput}

Type: **object**.

### Properties

- `scope` — StudyScope; required

## CreateVocabularyPackImportInput {#schema-createvocabularypackimportinput}

Type: **object**.

### Properties

- `files` — array of VocabularyPackImportFileInput; required

## Deck {#schema-deck}

Type: **object**.

### Properties

- `childIds` — array of string; required
- `directItemCount` — integer; required
- `dueCount` — integer; required
- `id` — string; required
- `maturity` — Maturity; required
- `name` — string; required
- `newCardsPerDay` — integer or null; optional
- `parentId` — string or null; optional
- `recursiveItemCount` — integer; required
- `revision` — integer; required

## DeckCollection {#schema-deckcollection}

Type: **object**.

### Properties

- `data` — array of Deck; required
- `page` — PageInfo; required

## DeckDeletionCommitResult {#schema-deckdeletioncommitresult}

Type: **object**.

### Properties

- `committed` — boolean; required
- `impact` — DeckDeletionImpact; required
- `planId` — string; required

## DeckDeletionImpact {#schema-deckdeletionimpact}

Type: **object**.

### Properties

- `cardCount` — integer; required
- `deckCount` — integer; required
- `itemCount` — integer; required
- `mediaReferenceCount` — integer; required
- `reviewLogCount` — integer; required
- `studyResponseCount` — integer; required

## DeckDeletionPlan {#schema-deckdeletionplan}

Type: **object**.

### Properties

- `deckId` — string; required
- `deckRevision` — integer; required
- `dependencyChangeCursor` — integer; required
- `expiresAt` — string; required
- `id` — string; required
- `impact` — DeckDeletionImpact; required
- `policy` — string; required
- `revision` — integer; required

## DeckIdentifierInput {#schema-deckidentifierinput}

Type: **object**.

### Properties

- `deckId` — string; required

## DeckItemTypePolicyInput {#schema-deckitemtypepolicyinput}

Type: **object**.

### Properties

- `defaultItemTypeId` — string or null; optional
- `inherits` — boolean; required
- `itemTypeIds` — array of string; required

## DeckResetCommitResult {#schema-deckresetcommitresult}

Type: **object**.

### Properties

- `committed` — boolean; required
- `impact` — DeckResetImpact; required
- `planId` — string; required

## DeckResetImpact {#schema-deckresetimpact}

Type: **object**.

### Properties

- `cardCount` — integer; required
- `deckCount` — integer; required
- `reviewLogCount` — integer; required

## DeckResetPlan {#schema-deckresetplan}

Type: **object**.

### Properties

- `deckId` — string; required
- `deckRevision` — integer; required
- `dependencyChangeCursor` — integer; required
- `expiresAt` — string; required
- `id` — string; required
- `impact` — DeckResetImpact; required
- `revision` — integer; required

## DictionaryForms {#schema-dictionaryforms}

Type: **object**.

### Properties

- `data` — object; required

## DictionaryFormsInput {#schema-dictionaryformsinput}

Type: **object**.

### Properties

- `language` — string; required
- `words` — array of string; required

## DocumentBlock {#schema-documentblock}

Type: **object or object or object or object or object or object or object or object or object**.

## DocumentInline {#schema-documentinline}

Type: **object or object**.

## DocumentMediaReference {#schema-documentmediareference}

Type: **object**.

### Properties

- `altText` — string; optional
- `assetHash` — string; required
- `durationMs` — integer; optional
- `fileExtension` — string; required
- `id` — string; required
- `kind` — string; required

## DocumentTableCell {#schema-documenttablecell}

Type: **object**.

### Properties

- `alignment` — string; optional
- `blocks` — array of DocumentBlock; required
- `columnSpan` — integer; optional
- `isHeader` — boolean; optional
- `rowSpan` — integer; optional

## DocumentTableRow {#schema-documenttablerow}

Type: **object**.

### Properties

- `cells` — array of DocumentTableCell; required

## DuplicateCandidate {#schema-duplicatecandidate}

Type: **object**.

### Properties

- `itemId` — string; required
- `reasonCodes` — array of string; required

## DuplicateCheckResult {#schema-duplicatecheckresult}

Type: **object**.

### Properties

- `candidates` — array of DuplicateCandidate; required

## DuplicateItemTypeInput {#schema-duplicateitemtypeinput}

Type: **object**.

### Properties

- `name` — string; required

## EmptyObject {#schema-emptyobject}

Type: **object**.

## EventStream {#schema-eventstream}

Type: **string**.

## ExportJob {#schema-exportjob}

Type: **object**.

### Properties

- `byteSize` — integer or null; optional
- `createdAt` — string; required
- `deckId` — string; required
- `format` — string; required
- `id` — string; required
- `revision` — integer; required
- `sha256` — string or null; optional
- `state` — string; required
- `updatedAt` — string; required

## FSRSOptimizationRun {#schema-fsrsoptimizationrun}

Type: **object**.

### Properties

- `candidateParameterSetId` — string or null; optional
- `cohortId` — string or null; optional
- `completedAt` — string; required
- `decision` — string; required
- `distinctCardCount` — integer; required
- `eligibleTargetCount` — integer; required
- `excludedCounts` — object; required
- `failureCount` — integer; required
- `foldCount` — integer; required
- `id` — string; required
- `inputFingerprint` — string; required
- `metrics` — object; required
- `presetId` — string; required
- `reason` — string or null; optional
- `startedAt` — string; required
- `studyDayCount` — integer; required
- `trainingCutoff` — string; required

## FSRSOptimizationRunArray {#schema-fsrsoptimizationrunarray}

Type: **array of FSRSOptimizationRun**.

## FSRSParameterSet {#schema-fsrsparameterset}

Type: **object**.

### Properties

- `cohortId` — string or null; optional
- `createdAt` — string; required
- `fixtureChecksum` — string or null; optional
- `id` — string; required
- `inputFingerprint` — string or null; optional
- `isActive` — boolean; required
- `metrics` — object; required
- `modelVersion` — string; required
- `previousParameterSetId` — string or null; optional
- `scope` — string; required
- `source` — string; required
- `sourceChecksum` — string; required
- `trainingCutoff` — string or null; optional
- `upstreamCommit` — string; required
- `weights` — array of number; required

## FSRSParameterSetArray {#schema-fsrsparametersetarray}

Type: **array of FSRSParameterSet**.

## FieldDefinition {#schema-fielddefinition}

Type: **object**.

### Properties

- `id` — string; required
- `isRequired` — boolean; required
- `name` — string; required
- `type` — string; required

## FieldValue {#schema-fieldvalue}

Type: **object**.

### Properties

- `fieldId` — string; required
- `value` — ContentValue; required

## Health {#schema-health}

Type: **object**.

### Properties

- `status` — string; required

## ImageOcclusionMask {#schema-imageocclusionmask}

Type: **object**.

### Properties

- `answerText` — string; optional
- `group` — integer; required
- `id` — string; required
- `rect` — object; required

## ImpactSummary {#schema-impactsummary}

Type: **object**.

### Properties

- `affectedCardCount` — integer; required
- `affectedItemCount` — integer; required
- `affectedStudyResponseCount` — integer; required

## ImportFile {#schema-importfile}

Type: **object**.

### Properties

- `byteSize` — integer; required
- `id` — string; required
- `relativePath` — string; required
- `sha256` — string; required
- `uploaded` — boolean; required

## ImportFileDeclaration {#schema-importfiledeclaration}

Type: **object**.

### Properties

- `byteSize` — integer; required
- `relativePath` — string; required
- `sha256` — string; required

## ImportJob {#schema-importjob}

Type: **object**.

### Properties

- `createdAt` — string; required
- `files` — array of ImportFile; required
- `format` — string; required
- `id` — string; required
- `planToken` — string or null; optional
- `report` — TransferReport or null; optional
- `revision` — integer; required
- `state` — string; required
- `updatedAt` — string; required

## Item {#schema-item}

Type: **object**.

### Properties

- `cardIds` — array of string; required
- `createdAt` — string; required
- `deckId` — string or null; optional
- `fields` — array of FieldValue; required
- `id` — string; required
- `itemTypeId` — string; required
- `revision` — integer; required
- `source` — ItemSource; optional
- `tags` — array of string; required
- `updatedAt` — string; required

## ItemCollection {#schema-itemcollection}

Type: **object**.

### Properties

- `data` — array of Item; required
- `page` — PageInfo; required

## ItemIntroductionLimit {#schema-itemintroductionlimit}

Type: **object**.

### Properties

- `mode` — string; required
- `perStudyDay` — integer; optional

## ItemSource {#schema-itemsource}

Type: **object**.

### Properties

- `capturedAt` — string; optional
- `excerpt` — string; optional
- `locator` — ItemSourceLocator; optional
- `title` — string; optional
- `url` — string; optional

## ItemSourceLocator {#schema-itemsourcelocator}

Type: **object**.

### Properties

- `exact` — string; optional
- `kind` — string; required
- `page` — integer; optional
- `prefix` — string; optional
- `seconds` — number; optional
- `suffix` — string; optional

## ItemType {#schema-itemtype}

Type: **object**.

### Properties

- `fields` — array of FieldDefinition; required
- `id` — string; required
- `itemCount` — integer; required
- `lists` — array of ListDefinition; optional
- `name` — string; required
- `provenance` — string; required
- `revision` — integer; required
- `templates` — array of TemplateDefinition; required

## ItemTypeAvailabilityInput {#schema-itemtypeavailabilityinput}

Type: **object**.

### Properties

- `availableEverywhere` — boolean; required

## ItemTypeCollection {#schema-itemtypecollection}

Type: **object**.

### Properties

- `data` — array of ItemType; required
- `page` — PageInfo; required

## ItemTypeInput {#schema-itemtypeinput}

Type: **object**.

### Properties

- `availableEverywhere` — boolean; optional
- `deckId` — string or null; optional
- `fields` — array of FieldDefinition; required
- `id` — string; optional
- `lists` — array of ListDefinition; optional
- `name` — string; required
- `templates` — array of TemplateDefinition; required

## ItemTypePolicy {#schema-itemtypepolicy}

Type: **object**.

### Properties

- `defaultItemTypeId` — string or null; required
- `itemTypeIds` — array of string; required
- `sourceDeckId` — string or null; required

## KnownWord {#schema-knownword}

Type: **object**.

### Properties

- `clozeMature` — boolean; required
- `expressionState` — VocabularyReadingState; required
- `hasCards` — boolean; required
- `hasReviewedCards` — boolean; optional
- `judgedAt` — string; optional
- `judgment` — VocabularyJudgment; optional
- `origin` — VocabularyJudgmentOrigin; optional
- `readingMature` — boolean; required
- `state` — VocabularyReadingState; required
- `term` — VocabularyTerm; required

## KnownWordCollection {#schema-knownwordcollection}

Type: **object**.

### Properties

- `data` — array of KnownWord; required
- `page` — PageInfo; required

## KnownWordsSnapshot {#schema-knownwordssnapshot}

Type: **object**.

### Properties

- `expressions` — object; optional
- `expressionsWithCards` — array of string; optional
- `language` — string; required
- `lemmas` — object; optional
- `lemmasWithCards` — array of string; optional
- `unchanged` — boolean; optional
- `version` — string; required

## LanguagePair {#schema-languagepair}

Type: **object**.

### Properties

- `learningLanguage` — string; required
- `meaningLanguage` — string; required

## LanguagePairCollection {#schema-languagepaircollection}

Type: **object**.

### Properties

- `data` — array of LanguagePair; required

## LexicalEntry {#schema-lexicalentry}

Type: **object**.

### Properties

- `canonicalForm` — object; required
- `forms` — array of object; required
- `frequency` — number or null; optional
- `id` — string; required
- `language` — string; required
- `pronunciations` — array of object; required
- `provenance` — VocabularyProvenance or null; optional
- `senses` — array of object; required

## LexicalEntryCollection {#schema-lexicalentrycollection}

Type: **object**.

### Properties

- `data` — array of LexicalEntry; required

## ListDefinition {#schema-listdefinition}

Type: **object**.

### Properties

- `columns` — array of FieldDefinition; required
- `id` — string; required
- `name` — string; required
- `sharedRows` — array of ListRow; optional

## ListRow {#schema-listrow}

Type: **object**.

### Properties

- `id` — string; required
- `values` — array of FieldValue; required

## LocalizedVocabularyText {#schema-localizedvocabularytext}

Type: **object**.

### Properties

- `language` — string or null; optional
- `value` — string; required

## Maturity {#schema-maturity}

Type: **object**.

### Properties

- `activeCardCount` — integer; required
- `maintainingCardCount` — integer; required
- `notStartedCardCount` — integer; required
- `status` — string; required

## MediaMetadata {#schema-mediametadata}

Type: **object**.

### Properties

- `assetHash` — string; required
- `byteSize` — integer; required
- `fileExtension` — string; required
- `kind` — string; required
- `referenceCount` — integer; required

## MediaReservation {#schema-mediareservation}

Type: **object**.

### Properties

- `assetHash` — string; required
- `byteSize` — integer; required
- `fileExtension` — string; required
- `kind` — string; required
- `reservationExpiresAt` — string; required
- `reservationId` — string; required

## Memory {#schema-memory}

Type: **object**.

### Properties

- `difficulty` — number; required
- `dueAt` — string; required
- `lapses` — integer; required
- `lastReviewedAt` — string or null; optional
- `phase` — string; required
- `repetitions` — integer; required
- `stabilityDays` — number; required
- `stepIndex` — integer or null; optional

## Meta {#schema-meta}

Type: **object**.

### Properties

- `apiVersion` — integer; required
- `applicationVersion` — string; required
- `capabilities` — array of string; required
- `pairingAvailable` — boolean; required
- `serverInstanceId` — string; required

## MutationCount {#schema-mutationcount}

Type: **object**.

### Properties

- `updatedItemCount` — integer; required

## OpenAPIDocument {#schema-openapidocument}

Type: **object**.

## OrderedItemSnapshot {#schema-ordereditemsnapshot}

Type: **object**.

### Properties

- `deckId` — string or null; required
- `fields` — array of FieldValue; required
- `id` — string; required
- `itemTypeId` — string; required
- `tags` — array of string; required

## OrderedItemsInput {#schema-ordereditemsinput}

Type: **object**.

### Properties

- `deckId` — string; required
- `expectedItems` — array of OrderedItemSnapshot; required
- `orderedItemIds` — array of string; required

## PageInfo {#schema-pageinfo}

Type: **object**.

### Properties

- `limit` — integer; required
- `nextCursor` — string or null; optional

## PairingInput {#schema-pairinginput}

Type: **object**.

### Properties

- `displayName` — string; required
- `origin` — string or null; optional
- `requestedScopes` — array of string; required

## PairingResult {#schema-pairingresult}

Type: **object**.

### Properties

- `client` — Client; required
- `token` — string; required

## PatchCardInput {#schema-patchcardinput}

Type: **object**.

### Properties

- `isSuspended` — boolean; required

## PracticeProgression {#schema-practiceprogression}

Type: **object**.

### Properties

- `cleanAttempt` — string; optional
- `listId` — string; required
- `sharedProgressListIds` — array of string; optional

## Presentation {#schema-presentation}

Type: **object**.

### Properties

- `media` — string; required
- `reveal` — string; required
- `showsLabel` — boolean; optional

## Problem {#schema-problem}

Type: **object**.

### Properties

- `code` — string; required
- `detail` — string; required
- `errors` — array of ValidationError; optional
- `impact` — ImpactSummary; optional
- `impactToken` — string; optional
- `requestId` — string; required
- `requiredScope` — string; optional
- `status` — integer; required
- `title` — string; required
- `type` — string; required

## RatingPreview {#schema-ratingpreview}

Type: **object**.

### Properties

- `cohortId` — string or null; optional
- `constraintReason` — string or null; optional
- `finalDueAt` — string; required
- `intervalPolicyVersion` — string; required
- `intervalSeconds` — number; required
- `memory` — Memory; required
- `memoryAfter` — Memory; required
- `memoryBefore` — Memory; required
- `modelVersion` — string; required
- `operationalIntervalSeconds` — integer; required
- `parameterSetId` — string or null; optional
- `predictedRetrievability` — number; required
- `presetId` — string or null; optional
- `rating` — string; required
- `rawIntervalDays` — number; required
- `reviewedAt` — string; required
- `timingPolicyVersion` — string; required

## RatingPreviewArray {#schema-ratingpreviewarray}

Type: **array of RatingPreview**.

## ReadingAnalysis {#schema-readinganalysis}

Type: **object**.

### Properties

- `blocks` — array of ReadingBlockAnalysis; required
- `coverage` — ReadingCoverage; required
- `language` — string; required
- `packIds` — array of string; required
- `restOfPage` — array of ReadingRestEntry; optional
- `version` — string; required

## ReadingAnalysisInput {#schema-readinganalysisinput}

Type: **object**.

### Properties

- `blocks` — array of ReadingBlockInput; required
- `language` — string; required
- `packId` — string; optional
- `restOfPage` — object; optional

## ReadingBlockAnalysis {#schema-readingblockanalysis}

Type: **object**.

### Properties

- `id` — string; required
- `units` — array of ReadingUnit; required

## ReadingBlockInput {#schema-readingblockinput}

Type: **object**.

### Properties

- `id` — string; required
- `text` — string; required

## ReadingContext {#schema-readingcontext}

Type: **object**.

### Properties

- `initial` — boolean; required
- `minable` — boolean; optional
- `occurrence` — integer; required
- `prefix` — string; required
- `sentence` — string; required
- `suffix` — string; required

## ReadingCoverage {#schema-readingcoverage}

Type: **object**.

### Properties

- `counted` — integer; required
- `known` — integer; required
- `newWords` — integer; required
- `percent` — integer; optional

## ReadingExample {#schema-readingexample}

Type: **object**.

### Properties

- `form` — string; required
- `minable` — boolean; optional
- `sentence` — string; required
- `source` — string; required
- `translation` — string; optional

## ReadingLookup {#schema-readinglookup}

Type: **object**.

### Properties

- `automatic` — boolean; required
- `cards` — boolean; optional
- `context` — ReadingContext; optional
- `forms` — array of string; required
- `judgmentLemma` — string; optional
- `key` — string; required
- `lemma` — string; optional
- `meanings` — array of ReadingMeaning; required
- `note` — string; optional
- `packIds` — array of string; required
- `state` — VocabularyReadingState; optional
- `status` — ReadingLookupStatus; optional

## ReadingLookupInput {#schema-readinglookupinput}

Type: **object**.

### Properties

- `context` — object; optional
- `language` — string; required
- `meaningLanguage` — string; optional
- `packId` — string; optional
- `text` — string; required

## ReadingLookupStatus {#schema-readinglookupstatus}

Type: **object**.

### Properties

- `clozeMature` — boolean; required
- `detail` — string; optional
- `explicit` — boolean; required
- `hasCards` — boolean; required
- `hasReviewedCards` — boolean; required
- `judgmentLemma` — string; optional
- `label` — string; required
- `state` — VocabularyReadingState; required

## ReadingMeaning {#schema-readingmeaning}

Type: **object**.

### Properties

- `examples` — array of ReadingExample; required
- `language` — string; required
- `meaning` — string; required

## ReadingRestEntry {#schema-readingrestentry}

Type: **object**.

### Properties

- `expression` — string; required
- `judgment` — string; required
- `key` — string; required
- `lemma` — string; optional

## ReadingTranscript {#schema-readingtranscript}

Type: **object**.

### Properties

- `atoms` — array of ReadingTranscriptAtom; required
- `phrases` — array of ReadingTranscriptPhrase; required
- `sentences` — array of ReadingTranscriptSentence; required
- `text` — string; required
- `track` — object; required

## ReadingTranscriptAtom {#schema-readingtranscriptatom}

Type: **object**.

### Properties

- `end` — number; required
- `recognized` — boolean; required
- `start` — number; required
- `textEnd` — integer; required
- `textStart` — integer; required

## ReadingTranscriptCue {#schema-readingtranscriptcue}

Type: **object**.

### Properties

- `end` — number; required
- `start` — number; required
- `text` — string; required

## ReadingTranscriptInput {#schema-readingtranscriptinput}

Type: **object**.

### Properties

- `language` — string; required
- `tracks` — array of ReadingTranscriptTrackInput; required

## ReadingTranscriptPhrase {#schema-readingtranscriptphrase}

Type: **object**.

### Properties

- `end` — number; required
- `id` — string; required
- `playbackEnd` — number; required
- `playbackStart` — number; required
- `recognized` — boolean; required
- `speakerChange` — boolean; required
- `start` — number; required
- `text` — string; required
- `textEnd` — integer; required
- `textStart` — integer; required

## ReadingTranscriptSentence {#schema-readingtranscriptsentence}

Type: **object**.

### Properties

- `coarse` — boolean; required
- `end` — number; required
- `id` — string; required
- `playbackEnd` — number; required
- `playbackStart` — number; required
- `start` — number; required
- `text` — string; required
- `textEnd` — integer; required
- `textStart` — integer; required

## ReadingTranscriptTrackInput {#schema-readingtranscripttrackinput}

Type: **object**.

### Properties

- `body` — string; optional
- `cues` — array of ReadingTranscriptCue; optional
- `format` — string; optional
- `kind` — string; optional
- `language` — string; required
- `name` — string; optional

## ReadingUnit {#schema-readingunit}

Type: **object**.

### Properties

- `cards` — boolean; required
- `countable` — boolean; required
- `end` — integer; required
- `forms` — array of string; required
- `judgmentLemma` — string; optional
- `key` — string; required
- `kind` — string; required
- `lemma` — string; optional
- `start` — integer; required
- `state` — VocabularyReadingState; required
- `text` — string; required

## RenameTagInput {#schema-renametaginput}

Type: **object**.

### Properties

- `from` — string; required
- `to` — string; required

## ReplaceItemInput {#schema-replaceiteminput}

Type: **object**.

### Properties

- `deckId` — string or null; required
- `fields` — array of FieldValue; required
- `id` — string; optional
- `itemTypeId` — string; required
- `source` — object; optional
- `tags` — array of string; required

## RequiredConfirmInput {#schema-requiredconfirminput}

Type: **object**.

### Properties

- `confirm` — boolean; required

## ResolvedComponent {#schema-resolvedcomponent}

Type: **object**.

### Properties

- `id` — string; required
- `presentation` — Presentation; required
- `purpose` — string; required
- `region` — string; required
- `value` — ContentValue; required

## ResolvedSlot {#schema-resolvedslot}

Type: **object**.

### Properties

- `presentation` — Presentation; required
- `value` — ContentValue; required

## ReviewResult {#schema-reviewresult}

Type: **object**.

### Properties

- `changeCursor` — integer; required
- `memory` — Memory; required
- `previousPhase` — string; required
- `resultingPhase` — string; required
- `reviewLogId` — string; required
- `revision` — integer; required

## RichDocument {#schema-richdocument}

Type: **object**.

### Properties

- `blocks` — array of DocumentBlock; required

## RichSpan {#schema-richspan}

Type: **object**.

### Properties

- `language` — string; optional
- `link` — string; optional
- `ruby` — object; optional
- `styles` — array of string; required
- `text` — string; required
- `textColor` — string; optional
- `textSize` — string; optional

## SchedulingExplanation {#schema-schedulingexplanation}

Type: **object**.

### Properties

- `cardId` — string; required
- `cohortId` — string or null; optional
- `desiredRetention` — number; required
- `elapsedModelDays` — number; required
- `elapsedSeconds` — number; required
- `elapsedTimePolicy` — string; required
- `intervalPolicy` — string; required
- `modelIdentifier` — string; required
- `parameterSetId` — string or null; optional
- `presetId` — string or null; optional
- `previousMemory` — Memory; required
- `ratings` — RatingPreviewArray; required
- `reviewedAt` — string; required

## SchedulingHealth {#schema-schedulinghealth}

Type: **object**.

### Properties

- `activeParameterSetId` — string or null; optional
- `activeParameterSource` — string or null; optional
- `automaticOptimizationEnabled` — boolean; required
- `cohortCount` — integer; required
- `desiredRetention` — number; required
- `inheritedCohortCount` — integer; required
- `lastMaintenanceAt` — string or null; optional
- `lastOptimizationCompletedAt` — string or null; optional
- `lastOptimizationDecision` — string or null; optional
- `lastOptimizationReason` — string or null; optional
- `legacyParametersQuarantined` — boolean; required
- `maximumIntervalDays` — integer; required
- `migrationStatus` — string or null; optional
- `modelIdentifier` — string; required
- `optimizerParityVerified` — boolean; required
- `optimizerStatus` — string; required
- `parameterCount` — integer; required
- `parameterSource` — string; required
- `pendingMaintenance` — boolean; required
- `personalizationStatus` — string; required
- `personalizedCohortCount` — integer; required

## Skill {#schema-skill}

Type: **object**.

### Properties

- `input` — string; required
- `operation` — string; required
- `output` — string; required

## SkipStudyCardInput {#schema-skipstudycardinput}

Type: **object**.

### Properties

- `cardId` — string; required

## Slot {#schema-slot}

Type: **object**.

### Properties

- `presentation` — Presentation; required
- `source` — SlotSource; required

## SlotSource {#schema-slotsource}

Type: **object**.

### Properties

- `fieldId` — string; optional
- `kind` — string; required
- `text` — string; optional

## StudyCard {#schema-studycard}

Type: **object**.

### Properties

- `answer` — array of ResolvedSlot; required
- `clozeGroup` — integer or null; optional
- `components` — array of ResolvedComponent; required
- `deckId` — string or null; optional
- `id` — string; required
- `interaction` — string; required
- `itemId` — string; required
- `layout` — string; required
- `memory` — Memory; required
- `occlusionGroup` — integer or null; optional
- `prompt` — array of ResolvedSlot; required
- `promptFormat` — string; optional
- `response` — string; optional
- `revision` — integer; required
- `rowSelections` — array of CardRowSelection; optional
- `templateId` — string; required

## StudyExercise {#schema-studyexercise}

Type: **object**.

### Properties

- `answers` — array of array of string; required
- `correctOptionID` — string; optional
- `mode` — string; required
- `options` — array of StudyExerciseChoice; required
- `parts` — array of string; required
- `prompt` — string; required
- `targets` — array of StudyExerciseTarget; required

## StudyExerciseChoice {#schema-studyexercisechoice}

Type: **object**.

### Properties

- `id` — string; required
- `label` — string; required

## StudyExerciseTarget {#schema-studyexercisetarget}

Type: **object**.

### Properties

- `allowsOmission` — boolean; required
- `choices` — array of string; required
- `hint` — string; optional
- `original` — string; optional

## StudyResponse {#schema-studyresponse}

Type: **object**.

### Properties

- `assetHash` — string; required
- `byteSize` — integer; required
- `capturedAt` — string; required
- `cardId` — string; required
- `contentType` — string; required
- `durationMs` — integer; required
- `fileExtension` — string; required
- `id` — string; required
- `itemId` — string; required
- `revision` — integer; required
- `sourceTitle` — string; required
- `submittedAt` — string; required

## StudyResponseCollection {#schema-studyresponsecollection}

Type: **object**.

### Properties

- `data` — array of StudyResponse; required
- `page` — PageInfo; required

## StudyScope {#schema-studyscope}

Type: **object**.

### Properties

- `deckId` — string; optional
- `includeDescendants` — boolean; optional
- `kind` — string; required

## StudySession {#schema-studysession}

Type: **object**.

### Properties

- `createdAt` — string; required
- `currentCardId` — string or null; optional
- `id` — string; required
- `lastActivityAt` — string; required
- `revision` — integer; required
- `scope` — StudyScope; required
- `state` — string; required

## SubmitReviewInput {#schema-submitreviewinput}

Type: **object**.

### Properties

- `cardId` — string; required
- `durationMs` — integer; required
- `rating` — string; required
- `sessionId` — string; required

## Tag {#schema-tag}

Type: **object**.

### Properties

- `itemCount` — integer; required
- `name` — string; required
- `revision` — integer; required

## TagCollection {#schema-tagcollection}

Type: **object**.

### Properties

- `data` — array of Tag; required
- `page` — PageInfo; required

## TemplateComponent {#schema-templatecomponent}

Type: **object**.

### Properties

- `id` — string; required
- `presentation` — Presentation; required
- `purpose` — string; required
- `region` — string; required
- `source` — SlotSource; required

## TemplateDefinition {#schema-templatedefinition}

Type: **object**.

### Properties

- `answer` — array of Slot; required
- `cardCreation` — CardCreation; optional
- `components` — array of TemplateComponent or null; optional
- `fitStudyArea` — boolean; optional
- `generateWhen` — Condition; optional
- `id` — string; required
- `interaction` — string; required
- `layout` — string or null; optional
- `name` — string; required
- `prompt` — array of Slot; required
- `responseOverride` — string; optional
- `skill` — Skill; required

## TransferReport {#schema-transferreport}

Type: **object**.

### Properties

- `createdItemTypeCount` — integer; required
- `deckCount` — integer; required
- `itemCount` — integer; required
- `reusedItemTypeCount` — integer; required
- `warnings` — array of string; required

## UpdateDeckInput {#schema-updatedeckinput}

Type: **object**.

### Properties

- `name` — string; optional
- `newCardsPerDay` — integer or null; optional
- `parentId` — string or null; optional

## ValidationError {#schema-validationerror}

Type: **object**.

### Properties

- `code` — string; required
- `pointer` — string; required

## VocabularyFrequencyBand {#schema-vocabularyfrequencyband}

Type: **object**.

### Properties

- `total` — integer; required
- `words` — array of string; required

## VocabularyJudgment {#schema-vocabularyjudgment}

Type: **string**.

## VocabularyJudgmentBatchInput {#schema-vocabularyjudgmentbatchinput}

Type: **object**.

### Properties

- `entries` — array of VocabularyJudgmentInput; required

## VocabularyJudgmentBatchReceipt {#schema-vocabularyjudgmentbatchreceipt}

Type: **object**.

### Properties

- `batchId` — string; required
- `changes` — array of VocabularyJudgmentChange; required
- `recorded` — integer; required
- `unchanged` — integer; required

## VocabularyJudgmentChange {#schema-vocabularyjudgmentchange}

Type: **object**.

### Properties

- `batchId` — string; optional
- `changedAt` — string; required
- `id` — string; required
- `judgment` — VocabularyJudgment; required
- `origin` — VocabularyJudgmentOrigin; optional
- `term` — VocabularyTerm; required

## VocabularyJudgmentInput {#schema-vocabularyjudgmentinput}

Type: **object**.

### Properties

- `judgment` — VocabularyJudgment; required
- `term` — VocabularyTerm; required

## VocabularyJudgmentOrigin {#schema-vocabularyjudgmentorigin}

Type: **string**.

## VocabularyPack {#schema-vocabularypack}

Type: **object**.

### Properties

- `capabilities` — array of string; required
- `databaseSha256` — string; required
- `entryCount` — integer; required
- `hostLanguage` — string or null; optional
- `id` — string; required
- `languages` — array of string; required
- `mediaByteCount` — integer; required
- `mediaFileCount` — integer; required
- `provenance` — VocabularyProvenance or null; optional
- `revision` — integer; required
- `summary` — string or null; optional
- `targetLanguage` — string; required
- `title` — string; required

## VocabularyPackCollection {#schema-vocabularypackcollection}

Type: **object**.

### Properties

- `data` — array of VocabularyPack; required

## VocabularyPackImport {#schema-vocabularypackimport}

Type: **object**.

### Properties

- `createdAt` — string; required
- `files` — array of VocabularyPackImportFile; required
- `id` — string; required
- `pack` — VocabularyPack or null; optional
- `revision` — integer; required
- `state` — string; required
- `updatedAt` — string; required

## VocabularyPackImportFile {#schema-vocabularypackimportfile}

Type: **object**.

### Properties

- `byteSize` — integer; required
- `id` — string; required
- `path` — string; required
- `sha256` — string; required
- `uploaded` — boolean; required

## VocabularyPackImportFileInput {#schema-vocabularypackimportfileinput}

Type: **object**.

### Properties

- `byteSize` — integer; required
- `id` — string; required
- `path` — string; required
- `sha256` — string; required

## VocabularyProvenance {#schema-vocabularyprovenance}

Type: **object**.

### Properties

- `attribution` — string or null; optional
- `license` — string or null; optional
- `recordId` — string or null; optional
- `sourceId` — string; required
- `sourceName` — string or null; optional
- `sourceUrl` — string or null; optional

## VocabularyReadingState {#schema-vocabularyreadingstate}

Type: **string**.

## VocabularySetInput {#schema-vocabularysetinput}

Type: **object**.

### Properties

- `acceptedVariants` — array of string; optional
- `audio` — VocabularySetMedia; optional
- `deckID` — string; optional
- `itemSource` — ItemSource; optional
- `meaning` — string; required
- `meaningLanguage` — string; required
- `occurrence` — integer; required
- `productionForm` — string or null; optional
- `productionOccurrence` — integer; optional
- `productionSentence` — string or null; optional
- `screenshot` — VocabularySetMedia; optional
- `sentence` — string; required
- `sentenceForm` — string or null; optional
- `source` — string or null; optional
- `term` — VocabularyTerm; required

## VocabularySetMedia {#schema-vocabularysetmedia}

Type: **object**.

### Properties

- `altText` — string or null; optional
- `durationMs` — integer or null; optional
- `fileExtension` — string; required
- `reservationId` — string; required
- `sha256` — string; required

## VocabularySetReceipt {#schema-vocabularysetreceipt}

Type: **object**.

### Properties

- `cardCount` — integer; required
- `itemId` — string; required

## VocabularyTerm {#schema-vocabularyterm}

Type: **object**.

### Properties

- `expression` — string; required
- `language` — string; required
- `lemma` — string or null; optional
- `sense` — string or null; optional

Contract digest: `sha256:fcddb08e6c6748f6a0d0503e8df871a4e40245cb61512c97aa2ede618dd20f9b`.

_Generated from the runtime schema catalog; do not edit by hand._
