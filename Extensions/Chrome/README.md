# NeoAnki2 Companion

A small, local Chrome extension for reading in the language you're learning:
Reading Mode underlines the words you don't know yet, and **Mine sentence** in
the word panel turns a word and its sentence into a meaning card and a Cloze
card in NeoAnki2, with the page as the source. On YouTube, Reading Mode reads
the video's subtitles, and mined sentences keep the frame, the sentence's
audio, and the moment. No build step or runtime packages.

## Install locally

1. Keep this checkout at a stable location; Chrome loads these files directly.
2. In Chrome, enter `chrome://extensions`, enable **Developer mode**, and choose
   **Load unpacked**. Select this `Extensions/Chrome` directory.
3. Pin **NeoAnki2 Companion** from Chrome's Extensions menu.
4. Keep NeoAnki2 running. In **Settings → Local API**, enable the local automation
   API. Its default port is `8766`.
5. Open the extension's **Settings**, choose **Connect**, and approve
   **NeoAnki2 Chrome Companion** in NeoAnki2. Leave the settings tab open until
   it reports that it is connected.
6. Optionally choose a preferred vocabulary pack.

This is an unpacked local extension, not a Chrome Web Store installation. After
updating these files, reload the extension on `chrome://extensions`. Moving the
directory may change its extension identity and require pairing again.

## Read and mine

Set your language pairs once in NeoAnki2 (**Known Words → Languages**, read through
`GET /v1/language-pairs`). Open a web page, click the toolbar icon, and choose
**Start reading**: the popup picks the pair for the page's language, as
`chrome.tabs.detectLanguage` reads the text and then as the page's `lang`
declares it, and lists the pairs only when the page has none. Click an
underlined word for its panel: **I know this**, **Ignore**, **Undo**, or
**Mine sentence**. The badge shows page coverage and offers **Mark the rest as
known** and **Stop**.

## Reading Mode and the app

Reading Mode needs a NeoAnki2 with the `reading.analysis` capability. The app does the language work through its
local API: `/v1/reading/analysis` segments page text and gives each word's
dictionary forms and known-word state, and `/v1/reading/lookups` gives a word's
meanings and its sentence. A mined sentence is saved with `/v1/vocabulary-sets`.
The extension keeps only the page: DOM text blocks and highlights, batching (the
visible screen first, several requests at once, each answer drawn as it
arrives), the panel, and retries. An older app gets "Update NeoAnki2 to use Reading Mode." There is no
JavaScript fallback.

The worker (`reading-worker.js`, an ES module with `core.js`) is the only
boundary to the app: it holds the token, makes page text well formed, derives
each batch's Idempotency-Key, and builds card sets and their sources. The page
side is classic scripts the worker injects in order, each publishing one
global: `reading-model.js` (pure state rules, unit-tested), `reading-text.js`
(text blocks, offsets, mutations), `reading-panel.js` (panel elements and
styles), `video-page.js`, `reading-rest.js` (Mark the rest as known),
`reading-composer.js` (Mine sentence), and `reading-page.js`, which ties them
together. The rules the page scripts follow (coverage, the word panel, Mine
sentence's examples and Cloze preview, Mark the rest, the subtitle line) live
in `reading-model.js` so they can be tested without a browser.

`node tests/reading-speed.mjs` times Reading Mode on a 150,000-character
Japanese page against a release build of the fixture with the corpus's JMdict
extract (`swift build -c release --product neoanki-chrome-fixture` first).

## Videos

On a YouTube watch or Shorts page, `video-page.js` draws a subtitle line over
the player, and Reading Mode reads it instead of the page. The worker reads the
player's caption tracks in the page's own context (`playerCaptions`,
`captionBodies`). The tracks are matched to the learning language by primary
subtag, then sent raw to `/v1/reading/transcripts`. NeoAnki2 parses them, picks
the track, and plans the phrases (`video.mining`).

YouTube answers a plain caption request with nothing: it wants the proof token
its player adds. The worker then turns the track on in the player and reads the
player's own caption request again. It never imitates another client. YouTube
clears its resource timings, so that request is observed as it happens
(`PerformanceObserver`), matched by video, language, and kind, and never
confused with the worker's own requests. YouTube offers no recognized track
beside a human one, so such a track simply stays out of the request. During an
ad the player's captions are the ad's, so the subtitle line waits until it ends.
Keys typed in the panel stay in the panel: YouTube's shortcuts (space, `k`, `m`,
`f`, digits) would otherwise take the text and pause, mute, or seek the video.

The transcript also carries its whole text and its sentences, which can run
over several phrases or share one caption. A word opened on the line is looked
up in the sentence it is in (`lineSentence`, `sentenceBlock`), so the card's
sentence, the word's occurrence, and its sentence start are the sentence's. The
source excerpt and timestamp, the audio, and the frame follow that sentence,
while the line keeps its phrase for ‹ ↺ ›. When a sentence takes a whole
caption's bounds (`coarse`), the composer says the clip covers the caption. A
sentence too long to record (over 28 seconds) is recorded on the phrase on
screen, and the composer says so. An app that sends no sentences leaves the
phrase in their place.

Saving a mined sentence plays it once while the panel holds the video, within
one deadline, then gives playback back. The worker keeps the frozen save in
`chrome.storage.session`, uploads each capture under its own idempotency key,
stores the final `/v1/vocabulary-sets` body, and reports saving, saved, or a
retryable failure to the tab; a retry sends the same body with the same key,
and a restarted worker resumes the job. `MediaRecorder` records the audio of
`video.captureStream()` as WebM with Opus, and a canvas takes the frame. When
the canvas may not read the video, the visible tab is captured instead, with
the video's rectangle as a crop. Both go to `/v1/media` as browser captures
(`media.browser-captures`). The app converts them to `.m4a` and JPEG, and
`/v1/vocabulary-sets` attaches them with a `timestamp` source. The extension
parses, transcodes, and resizes nothing.

`tests/worker.test.js` runs the worker's caption code against a fake player
that behaves as YouTube does where the live site showed it matters:
proof-token captions that arrive only with the player's own request, separate
recognized-track requests, and the worker's own requests in the timings.
`tests/video.test.js` drives `video-page.js` with a fake player: sessions,
holds, Stop, navigation, ads, and every capture wait running out.
`tests/integration.mjs` routes `https://www.youtube.com/` to a fixture page
with a player stub, captions, and `tests/fixtures/lecture.webm`.

## Privacy and access

The companion uses `activeTab`, `scripting`, `storage`, and HTTP access to
`127.0.0.1`. It reads a page only after you start Reading Mode in that tab; it
does not scan browsing history or run on other pages. Pairing requests
`library.read`, `items.write`, `vocabulary.read`, `media.write`,
`known-words.read`, and `known-words.write`. On a video it records audio and a
frame only when you save a sentence, and only for that sentence.

The API token is saved locally in Chrome, outside Chrome sync, with storage
restricted to trusted extension contexts; the page panel never receives it.
Page text and lookups go only to NeoAnki2's loopback API. Saved cards follow
NeoAnki2's sync settings. Disconnect in extension Settings or revoke the client
in NeoAnki2's Local API settings. Disconnect needs NeoAnki2 to be reachable so
access can be revoked.

## Headless development checks

From this directory, with Node.js 22 or newer and the repository's Swift toolchain:

```sh
npm ci
npm test
npx playwright install chromium --no-shell
npm run test:integration
```

Only tests need npm packages. `npm test` runs the unit tests in Node, with no
browser: `unit.test.js` (core.js and the popup), `worker.test.js` (the worker
against a fake `chrome` and a fake app: message routing, per-tab state, page
script order, deck memory, judgment batches and their keys, captions, and
media uploads, and background saves), `page.test.js` (the page scripts' rules
and text offsets), `lookahead.test.js` (subtitle lookahead and the hover pause),
`video.test.js` (the video page script), `composer.test.js` (Mine sentence's
save order, decks, and status), and `reader.test.js` (mining over the
public-domain corpus).

`npm run test:integration` is a smoke test of what only a browser shows. It
builds `neoanki-chrome-fixture`, loads the unmodified extension in headless
Chrome for Testing, pairs from its real origin, and opens the toolbar popup
through the browser's Extensions DevTools protocol. Since Playwright does not
expose that popup as a controllable page, the same production popup document is
driven in a 320-wide headless tab whose `chrome.tabs.query` answers with the
page under test. On a web page it starts Reading Mode, checks an underline,
marks a word known, mines a sentence with the page as its source, and stops; on
the YouTube fixture it checks the subtitle line, underlines on a cue's first
frame, and the hover pause, and mines a sentence that runs over two phrases
with its timestamp source, frame, and audio while playback resumes before the save finishes. It fails on any uncaught extension error.
The tests use a temporary profile, SQLite library, vocabulary pack, and
loopback ports. They never open the installed NeoAnki2 app or the user's Chrome
profile.

The fixture's automatic approval is test-only and requires `--test-fixture` and
an empty `neoanki-chrome-*` directory. It exits when its parent's stdin closes.
Tests clean up the fixture and profile even on failure; popup, word-panel, and
video screenshots remain in the ignored `test-results/` directory. Actual
Chrome loading, pinning, human approval in the installed NeoAnki2 app, and the
live YouTube site remain manual acceptance steps.
