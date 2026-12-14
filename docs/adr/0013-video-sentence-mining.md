---
title: "ADR 0013: Video sentence mining"
description: Mining sentences from videos plans subtitle phrases, converts the captured frame and audio, and saves sets with media and a moment in the app; the Chrome companion only reads the page and the player.
audience: developer
---

# ADR 0013: Video sentence mining

- Status: Accepted
- Date: 2026-12-12
- Context: [ADR 0011]({{ '/adr/0011-item-source-provenance/' | relative_url }}),
  [ADR 0012]({{ '/adr/0012-reading-analysis-in-the-app/' | relative_url }}),
  [Chrome companion]({{ '/user/chrome-companion/' | relative_url }})

## Context

Milestone 2 brings sentence mining to videos. A learner watching a YouTube video
should get subtitles they can read word by word with Reading Mode's underlines
and panel. Mine sentence on a subtitle should save the set with the video's frame,
the sentence's audio, and the moment it was said.

The subtitle and media work has to happen somewhere. Caption formats need parsing,
phrases need grouping into sentences of a size that can be studied, audio needs
transcoding into something every Apple device plays, and frames need resizing.
ADR 0012 already moved Reading Mode's language work into the app so that iOS and
the Mac could share it. Video mining follows the same rule.

## Decision

1. **Subtitles are planned in the app.** `Sources/NeoAnkiTimedMedia` parses
   YouTube json3 and srv1/srv3 XML, WebVTT, SRT, or cues a browser already
   parsed. It picks the track for the learning language and groups cues into
   phrases. `POST /v1/reading/transcripts` (capability `video.mining`) returns
   each phrase's text and the wider window to play or record it.
   - The phrase planner follows the Deep Shadow prototype. It finds the
     lowest-cost cuts at silences, speaker changes, and sentence and clause
     ends. The targets are 5.5 seconds and 12 words, and the limits are
     7 seconds and 16 words.
   - Human captions are never split.
   - A captioned sound (`(Laughter)`, `[Music]`) is not speech. The phrase
     after it gets its usual lead and never starts back at the last word
     before the sound. A recognized phrase keeps at most a second of a long
     pause or instrumental on each side, because recognized word starts are
     reliable. Both came from the live canary: a TED sentence after laughter
     began 5 seconds early, and one sung line made a 16-second clip.
2. **Captures are converted in the app.** `POST /v1/media` with
   `NeoAnki-Media-Capture: browser` (capability `media.browser-captures`)
   converts what a page captured:
   - **Audio:** Chrome's `MediaRecorder` WebM with Opus goes through a small
     Matroska demuxer and CoreAudio's Opus decoder. It is stored as mono AAC
     `.m4a` of at most 30 seconds, without the encoder's padding atom.
   - **Frames:** a PNG or JPEG frame is stored as a JPEG of at most 1280
     pixels. When the browser could only capture the whole tab, the app first
     cuts it to `NeoAnki-Media-Crop`.
3. **Sets carry media as fields.** List columns hold only text, and the media
   reference counts, sync, and garbage collection read top-level fields only.
   So the Vocabulary Set gains two optional fields, `Screenshot` and
   `Sentence audio`. It also gets media versions of its two setups:
   - Both setups use the `mediaAside` layout, with the screenshot in the media
     region.
   - The recognition card plays the audio on tap.
   - The cloze card plays it only with the answer, because the audio would say
     the missing word.
   - A set without media collapses the layout to the old focus layout, so it
     looks the same as before.
   - A set with media keeps its one example. Add Word offers no match and
     appending is refused, so one sentence's audio never plays on another
     sentence's card.
4. **The upgrade is lazy and in place.** The first set saved with media
   replaces the two setups and adds the fields to the library's Vocabulary
   Set. The template and field identities stay the same, so no card or review
   changes. Review prompt fingerprints are built from content only, and they
   accept either setup. Portable imports merge a definition from either side
   of the upgrade into the media one. Libraries that never mine a video keep
   the original definition.
5. **Sources are structured.** `POST /v1/vocabulary-sets` accepts an
   `itemSource` (ADR 0011), `screenshot`, and `audio`.
   - A video's source is its canonical link with a `timestamp`. Item detail
     opens YouTube links at that moment (`t=…s`) and direct media files with
     `#t=…`.
   - Reading Mode now sends a `textQuote` source with the text around the
     sentence.
   - Media need the `media.write` scope. A retry with the same key and body
     returns the same set.
6. **The extension stays thin.** It reads the player's caption tracks, the
   video element, and the page. It draws the phrase, records the cue's audio,
   grabs the frame, and sends raw bytes. It parses, ranks, transcodes, and
   resizes nothing.

## Consequences

- **Older apps.** An app from before this change finds the upgraded Vocabulary
  Set's setups changed. Until it is updated, it reports "The Vocabulary Set card
  setup was edited" when adding a set and records no prompt fingerprint for
  reviews. Every platform shares the change and ships it in the same release.
- **Concurrent first sets.** If one device saves its first set before it sees
  another device's upgrade, its original definition can win the sync. The media
  stays in the sets, and the next set saved with media upgrades the definition
  again.
- **YouTube's live behavior.** Plain caption requests come back empty without
  the player's proof token, so the player's own request is the usual path, not a
  fallback. An opt-in canary (`Extensions/Chrome/tests/live-youtube.mjs`) runs
  the whole flow on the live site. It is not a gate.
  *Note (2026-12-14):* the canary was removed. The YouTube behavior it found
  (proof-token captions only with the player's own request, separate
  recognized-track requests) is now reproduced by the fake player in
  `Extensions/Chrome/tests/worker.test.js`; the live site is checked by hand
  when a change touches it.
- **Opus decoding.** It relies on CoreAudio's decoder being driven from
  demuxed packets with per-packet frame counts. A committed Chrome recording
  (`Tests/NeoAnkiTimedMediaTests/Fixtures/chrome-tone.webm`) tests this.

## Future improvements

- **Aligning human captions with recognized words.** Human captions could be
  split at the recognized track's word times, as Deep Shadow did. They are
  kept whole for now.
- **Media per example.** Media in list rows would let a set with media take
  more examples.
- **A native player.** The Mac and iOS apps could play local files, with
  SRT/WebVTT import and a searchable transcript, using `NeoAnkiTimedMedia`
  directly.
- **The end of a moment.** The timestamp locator has no end time. Adjustable
  clip boundaries and frame crops in the composer would need one.
