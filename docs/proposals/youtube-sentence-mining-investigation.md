---
title: YouTube sentence mining investigation
description: Findings from the YouTube mining flow and a mitigation plan with regression tests and playback targets.
audience: developer
permalink: /proposals/youtube-sentence-mining-investigation/
---

# YouTube sentence mining investigation

Investigation dated December 15, 2026, against `main` at `72f710c2`. The mitigation plan is delivered in three steps. The first binds playback and capture to the selected video, bounds caption startup, analyzes upcoming subtitles, pauses on hover, and starts on the first ranked meaning. The second saves in the background with independent attachments and adds transcript sentences to the API. The third mines the transcript sentence across cues, with its excerpt, timestamp, and clip. The latency targets and live-YouTube behavior remain unmeasured.

The current flow makes watching wait for mining in three places. Each subtitle appears before the app has analyzed its words. **Mine sentence** waits for the deck list. **Save cards** usually rewinds and replays the clip, then keeps the original playback paused through media uploads and card creation. The first delivery should analyze upcoming subtitles, make inspection and the meaning default usable immediately, and give the player back as soon as the save request is accepted. Sentence extraction and media timing should share the same transcript span.

All 61 Chrome unit tests passed. Controlled probes ran the existing JavaScript and Swift with synthetic inputs. They covered delayed analysis, sentence boundaries, capture timing, cancellation, caption-track selection, and partial uploads. Timing figures below are from those controlled probes. Playback on the reported YouTube video and latency on the installed app remain unmeasured. A later code review against the same commit confirmed each finding and narrowed several of them. Those corrections are folded into the text below.

## Findings

### Subtitles can pass without underlines or word hit targets

Each subtitle replaces the previous text node. The page observer schedules collection after 120 ms and sends the current line to the local API. The reply supplies both the underline ranges and the word hit targets. Old replies are discarded when a line is replaced, but their requests still occupy one of four foreground slots, for up to the worker's 60-second timeout when a request hangs. There is no analysis ahead of playback. A plain click on an individual word before its ranges arrive has no hit target. A drag or double-click selection still opens the word. [Subtitle rendering][subtitle-render] · [Analysis scheduler][analysis-scheduler] · [Word hit testing][word-hit]

In the probe, five lines advanced while four analysis replies were held. The first four went unannotated, and the fifth received underlines only after it stayed on screen for its own reply. A separate transport failure kept the latest line from being analyzed until the 30-second retry. Repeated failures can extend the backoff to five minutes. Returning to the tab clears it. Either path explains why waiting on a paused line can bring back the underlines. [Mutation delay][mutation-delay] · [Retry backoff][retry-backoff]

A word the app has actually classified as `unassessed` gets an underline. The panel also uses **Unassessed** when it has no reported state yet. A plain subtitle can be waiting for analysis, while known words, ignored words, and non-countable tokens can legitimately appear without an underline. If the literal word `unassesed` appeared in the subtitle text, the original caption text would help diagnose it. [Underline rules][underlines] · [Panel state][panel-model]

### Sentence extraction receives only the current phrase

The app already finds the sentence containing a selection. On YouTube, it receives only the displayed phrase. The phrase planner targets 5.5 seconds and 12 words and normally caps a phrase at 7 seconds and 16 words. Sentence punctuation influences its cuts. Human caption cues can remain whole even when they contain multiple sentences. The Swift probe split one nine-second sentence into two phrases and kept the two sentences in a single human cue together. [Phrase planner][phrase-planner] · [Lookup context][lookup-context] · [Sentence extraction][sentence-extraction]

Card text and media can disagree in either direction. A phrase break can remove the beginning or end of the card sentence. When the app finds a shorter sentence inside a cue, the draft still uses the whole phrase for the source excerpt, timestamp, screenshot, and audio. For the cue *I missed it. Ana waved.*, the probe saved *Ana waved.* with the two-sentence excerpt and the earlier cue timestamp. Any edit, even of punctuation alone, drops the page and video attribution entirely and resets the target occurrence. The cloze preview blanks the first literal match even when the draft carries a later occurrence, and it can match inside a longer word, such as *an* inside *and*. A caption break can make a mid-sentence word look sentence-initial and change its dictionary ranking. [Draft and preview][draft-preview] · [Video source construction][video-source] · [Capitalization context][capitalization-context]

### Save blocks playback through capture, uploads, and the final write

**Screenshot and audio** starts checked. Saving pauses the player, seeks backward, sets playback to 1×, records through the clip, takes a frame, and restores the previous position. The panel keeps its playback hold, although a click elsewhere on the page or **Stop** can release it while capture or upload is still running. The worker checks media support, uploads the image and audio serially, then creates the vocabulary set. Normal playback resumes when the composer closes after the create response. [Composer save path][composer-save] · [Capture and restore][capture] · [Worker upload and create][upload]

A seven-second playback window took 7.07 seconds of fake-clock time before upload could start, despite the player having no audio track. With the seek completion event withheld, it took 12.07 seconds. The seek timeout continues into capture without confirming success. Animation frames, `play()`, and recorder shutdown have no independent deadline. A background tab can suspend animation-frame callbacks. These paths can extend the interruption or attach media from the wrong moment. [Capture waits][capture-waits] · [MDN on animation frames](https://developer.mozilla.org/en-US/docs/Web/API/Window/requestAnimationFrame) · [MDN on media playback](https://developer.mozilla.org/en-US/docs/Web/API/HTMLMediaElement/play)

- **A failed attachment can discard the other.** An audio HTTP 422 discarded a successful image reservation in the worker probe. An image HTTP 422 skipped the audio attempt. A transport error escaped the text-only fallback. The extension can also capture media before discovering that the app or grant cannot accept it. [Worker upload failure handling][upload]
- **The composer adds a separate wait.** It fetches decks anew for each word before it draws the form. It fetches every page, and the API assembles deck summaries, item counts, and revisions before taking each page. The cost on a large library is a measurement target. The “Recording the phrase…” message disappears after four seconds even when controls are still disabled. [Composer initialization][composer-init] · [Deck pagination][deck-pagination] · [Deck representations][decks-api] · [Status timeout][status-timeout]

### Hover-to-pause is absent, and the hold can outlive its target

The extension opens a word on pointer-up or a keyboard selection. The video holds only after the word opens. An individual word click usually depends on the asynchronous ranges described above, and there is no corresponding hover handler. The guide currently describes click-to-pause. [Word hit testing][word-hit] · [Pause on open][word-open] · [YouTube companion guide](https://neoanki2.github.io/user/chrome-companion/#mine-sentences-from-youtube-videos)

The hold remembers whether it owes a resume. Closing the panel calls `play()` on the video element found at that moment. Navigation reloads subtitles independently of the open panel, and capture takes the current element even if the picked phrase came from the previous video. The probe reproduced an unhandled rejection when a caption response arrived after Stop. When capture finished after Stop, it threw an exception that the composer caught, after the screenshot had already been lost silently. Navigation, ads, and player replacement need lifecycle tests. [Video session and caption loading][caption-load] · [Stop and hold][video-stop] · [Capture and restore][capture]

### The UI shows the ranked meaning and still requires a choice

Lookup returns ordered meanings and an `automatic` flag. For eligible words the panel displays the first gloss. With multiple results, the dropdown stays on “Choose the meaning” and **Mine sentence** stays disabled. Choosing the first result manually enables it. The probe reproduced both states, and the existing unit test asserts the manual selection. [Default gloss][default-gloss] · [Panel eligibility][panel-model] · [Meaning dropdown][meaning-picker] · [Existing expectation][panel-test]

The first gloss is a dictionary default. Usage counts influence English ranking when the pack supplies them. Pack priority, meaning language, and capitalization also affect ordering. The current ranking uses sentence position for capitalization, and a default has no reliable basis for distinguishing *river bank* from *financial bank* in context. Keep automatic selection disabled when the app returns `automatic: false`, such as for low-coverage function words and capitalization-only matches. [Dictionary ranking][ranking] · [Fallback order][dictionary-fallback] · [Automatic eligibility][automatic-eligibility]

### Caption startup and screenshot fallback have separate failure modes

- **Caption acquisition can wait unnecessarily or select the wrong track.** Direct requests are serial and have no explicit timeout. Any nonempty body suppresses the player fallback for all tracks. The probe reproduced a usable automatic track preventing acquisition of a missing preferred human track. When every direct body is empty, the player fallback held a usable human body for four extra seconds waiting for the optional automatic track. That wait applies per track, so four tracks can add about 16 seconds. Track selection uses the primary language and kind, leaving same-language variants ambiguous. The fallback clears the player's caption selection, and the extension hides native captions even while its replacement is unavailable. [Track selection][track-selection] · [Caption acquisition][caption-fetch] · [Native caption visibility][caption-css]
- **The screenshot fallback has a wrong-tab race.** The worker passes the sender's window ID to `captureVisibleTab`. Chrome captures the active tab in that window. If the user switches tabs and Chrome permits the capture, the returned pixels can belong to a different page and be cropped using the YouTube video coordinates. The window is narrow: the extension holds only `activeTab`, and animation frames pause in a hidden tab, so the race runs from measuring the video to the capture call. Capture still needs verified source identity. [Capture call][capture-tab] · [Crop calculation][grab-frame] · [Chrome captureVisibleTab reference](https://developer.chrome.com/docs/extensions/reference/api/tabs#method-captureVisibleTab)

## Mitigation plan and acceptance evidence

### 1. Bind playback and capture to the selected video

Tie caption requests, inspection holds, and capture to the video ID, player element, and session generation. Cancel obsolete work on Stop, navigation, ads, and player replacement. Bound seek, frame, playback, and recorder waits with one capture deadline. Accept tab capture only when its source can be verified throughout the operation. Omit an unverified screenshot and keep the sentence and any valid audio.

**Prove it.** Reproduce the pending caption and capture Stop cases on `72f710c2`. Switch videos, player elements, and tabs during every asynchronous phase on the fix. Assert zero uncaught errors, zero seeks or resumes on a replacement player, and zero attachments from an unverified tab. Exercise manual pause, buffering, failed seek, hidden tab, lost recorder events, and capture ending during an ad.

### 2. Analyze ahead of playback

Analyze bounded batches of current and upcoming phrases after transcript planning. Keep a small cache keyed by transcript and phrase identity, language, pack revision, and Known Words version. Apply cached ranges as the subtitle appears. On a seek, promote the destination and drop obsolete queued work. Keep subtitle text readable during a slow or unavailable API. Represent pending analysis distinctly from an assessed word.

**Prove it.** Play continuously at 1× and 2× with 250 ms and 1 s injected API delays, short cues, a seek, and recovery from an API failure. After warm-up, at least 99% of eligible subtitle transitions should have correct ranges and hit targets on the first visible frame. Assert zero stale drawings and correct refresh after a judgment or pack change. Preserve legitimate plain text for known and ignored words, numbers, and other non-countable tokens.

### 3. Pause on deliberate hover and prepare the composer

Pause after a short hover dwell on an inspectable word. Keep click and keyboard access. Keep the hold while the pointer moves into the panel, release it once, and honor manual pause or seek. Bind the first eligible ranked meaning to the actual selected value and the composer. Fetch deck choices ahead of time or outside the critical path. Keep the remembered deck visible and validate it before saving.

**Prove it.** Test hover on known and unfamiliar words, playback that was already paused, pointer travel into the panel, Escape, click, and keyboard. Target at most 100 ms p95 from completed hover dwell to pause and at most 100 ms p95 to open the warm composer. Cover one, multiple, missing, and manual-only meanings. Change the gloss and verify that the saved meaning, sense, language, examples, and hint follow it. Repeat with a delayed deck response and a deleted remembered deck.

### 4. Resolve the sentence across transcript cues

Retain caption and word offsets when planning the transcript. Map the selected token to a sentence that can cross cues. Keep the display phrase and its playback window usable for navigation. Use the mapped sentence for card text, target occurrence, source excerpt, audio bounds, and screenshot. Use recognized word timing when available and identify coarse human-cue clip boundaries. Offer editable text when punctuation or timing is inconclusive.

**Prove it.** Assert exact expected text, target range, excerpt, and clip bounds for a sentence across three cues and two sentences inside one cue. Include repeated words, abbreviations, speaker changes, rolling ASR, unpunctuated speech, Japanese, and Ukrainian. Check that minor edits retain provenance and a substituted dictionary example keeps its own source. Verify the preview and saved cloze use the same target.

### 5. Let Save return the viewer to the video

Freeze the draft and accept it as a save operation, then release the inspection hold. Move upload, conversion, and commit outside the hold. Keep saving, success, and retry status visible as appropriate. Preserve each successful attachment independently. For a first fast path, save text and timestamp immediately and offer **Record clip** explicitly when real-time replay is needed. If automatic audio is required, qualify a separately consented, bounded capture during playback and use it only when the mapped interval is complete.

**Prove it.** Inject a 15-second delay in upload and in commit. Target at most 150 ms p95 from Save to acknowledgement and release of the extension's hold, with zero automatic seeks in the fast path. Exercise lost responses, repeat clicks, partial media failure, worker restart, and navigation. Verify one set with two cards per accepted operation, truthful failure status, and safe retry with the same frozen request. Verify the recognition card and the cloze answer retain their existing media behavior. [Existing media and replay assertions][media-test]

### 6. Keep caption startup bounded and preserve player settings

Bound acquisition per track. Attempt the player path for a missing preferred track, and avoid holding a usable transcript behind an optional track. Preserve the viewer's native caption preference. Hide native captions when the replacement is ready.

**Prove it.** Test mixed direct and player responses, a stalled request, malformed bodies, two same-language tracks, delayed readiness, ads, and Watch-to-Shorts navigation. Assert a preferred usable track wins without waiting out an optional track's timeout. Verify caption preferences after Stop and after acquisition failure.

## Verification and delivery

Use the same fixtures on the baseline and on the fix. Add regression cases that demonstrate the baseline behavior before updating the implementation. Use controllable dependencies and explicit readiness signals for caption display, analysis, seeking, and media events. Record subtitle appearance to ranges ready, inspection to pause, lookup to meaning ready, **Mine sentence** to editable form, **Save** to playback released, and **Save** to durable receipt. Capture cold and warm runs, a large library, and the first save with media separately. The latency budgets above are proposed targets. The controlled probes establish sequencing and failure modes.

The current headless Chromium smoke test seeks to a single cue, waits for an underline before clicking, types over the meaning, and verifies eventual save success. Extend it to assert continuous playback, hover, the default meaning, sentence boundaries, failure recovery, and playback resumption while a write is still deliberately pending. Keep Swift assertions for parsing, offsets, exact card text, source, and attachment behavior. If the transcript contract grows, update the typed endpoint registry, contract tests, and generated API reference together. [Current Chromium scenario][browser-test] · [Media and replay assertions][media-test] · [Project verification requirements][project-workflow]

For the first delivery, prioritize safe playback ownership, subtitle readiness, hover, default meaning selection, and fast text-and-timestamp saves. Ship sentence mapping and aligned media together, since improving the card text alone can leave it paired with the wrong audio and timestamp.

### Remaining work

- The lookup segments its block without the transcript's abbreviation rules, so a transcript sentence such as *Dr. Smith arrived.* can return the card sentence *Smith arrived.* while the excerpt and clip cover the full sentence. Share one segmentation between lookups and transcripts.
- Measure the latency targets on the installed app and a large library, and confirm caption-variant matching on live YouTube.
- Two overlapping saves share one status line, so the newer status replaces the older one until it clears.

[subtitle-render]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/video-page.js#L49
[analysis-scheduler]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading-page.js#L208
[word-hit]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading-page.js#L314
[mutation-delay]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading-page.js#L286
[retry-backoff]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading-page.js#L266
[underlines]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading-model.js#L14
[panel-model]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading-model.js#L233
[phrase-planner]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Sources/NeoAnkiTimedMedia/PhrasePlanner.swift#L13
[lookup-context]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Sources/NeoAnkiAPI/APIReading.swift#L448
[capitalization-context]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Sources/NeoAnkiAPI/APIReading.swift#L460
[sentence-extraction]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Sources/NeoAnkiReading/Analysis/ReadingContext.swift#L26
[draft-preview]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading-model.js#L272
[video-source]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/core.js#L189
[composer-save]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading-composer.js#L95
[capture]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/video-page.js#L196
[capture-waits]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/video-page.js#L213
[upload]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading-worker.js#L172
[composer-init]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading-composer.js#L9
[deck-pagination]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/core.js#L132
[decks-api]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Sources/NeoAnkiAPI/NeoAnkiAPIService.swift#L4134
[status-timeout]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading-page.js#L344
[word-open]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading-page.js#L401
[caption-load]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/video-page.js#L61
[video-stop]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/video-page.js#L130
[default-gloss]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading-model.js#L202
[meaning-picker]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading-page.js#L531
[panel-test]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/tests/page.test.js#L40
[ranking]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Sources/NeoAnkiVocabularyKit/DictionaryEntryRanking.swift#L35
[dictionary-fallback]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Sources/NeoAnkiReading/Lookup/ReadingLookup.swift#L241
[automatic-eligibility]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Sources/NeoAnkiReading/Lookup/ReadingLookup.swift#L325
[track-selection]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/core.js#L86
[caption-fetch]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading-worker.js#L97
[caption-css]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading.css#L53
[capture-tab]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/reading-worker.js#L229
[grab-frame]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/video-page.js#L167
[browser-test]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Extensions/Chrome/tests/integration.mjs#L240
[media-test]: https://github.com/neoanki2/neoanki2/blob/72f710c2/Tests/NeoAnkiAPITests/APIVideoMiningTests.swift#L75
[project-workflow]: https://github.com/neoanki2/neoanki2/blob/72f710c2/AGENTS.md
