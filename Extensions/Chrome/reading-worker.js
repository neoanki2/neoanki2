import { allPages, APIError, BROWSER_CAPTURES, bytesOf, captionTracksFor, hasCapabilities, languageName, languageTag,
  makeAPI, postJudgmentBatches, READING_CAPABILITIES, READING_UPDATE, requireCapabilities, undoJudgmentBatches,
  VIDEO_MINING, VIDEO_UPDATE, vocabularySetBody, wellFormed } from './core.js';
import { readState, writeState } from './storage.js';

const recordable = ['known', 'unfamiliar', 'ignored', 'reviewHistory'];
const keyFor = tabId => `reading-mode:${tabId}`;
const deckKeyFor = language => `card-set-deck:${language}`;
// Reading Mode's page scripts, in order: each publishes one global the next ones use.
const PAGE_SCRIPTS = ['reading-model.js', 'reading-text.js', 'reading-panel.js', 'video-page.js',
  'reading-rest.js', 'reading-composer.js', 'reading-page.js'];
function originOf(url) {
  try {
    const parsed = new URL(url);
    return ['http:', 'https:'].includes(parsed.protocol) ? parsed.origin : null;
  } catch { return null; }
}

async function modeFor(tabId) {
  const key = keyFor(tabId);
  return (await chrome.storage.session.get(key))[key];
}

async function inject(tabId, mode) {
  const target = { tabId };
  await chrome.scripting.insertCSS({ target, files: ['reading.css'] });
  await chrome.scripting.executeScript({ target, files: PAGE_SCRIPTS });
  // The page names the language in its badge, in the browser's language.
  await chrome.tabs.sendMessage(tabId, { type: 'neoankiReadingStart', mode: { ...mode, name: languageName(mode.language) } },
    { frameId: 0 });
}

async function stop(tabId) {
  await chrome.storage.session.remove(keyFor(tabId));
  await Promise.allSettled([
    chrome.tabs.sendMessage(tabId, { type: 'neoankiReadingStop' }, { frameId: 0 }),
    chrome.scripting.removeCSS({ target: { tabId }, files: ['reading.css'] }),
  ]);
}

// Page text is made well formed here, at the boundary to the app, and nowhere on the page.
// Units, states, and coverage for blocks of page text (POST /v1/reading/analysis). The app picks
// the packs for dictionary forms, starting with the selected one, and keeps them cached.
async function analysis(message, mode) {
  const blocks = Array.isArray(message.blocks) ? message.blocks : [];
  if (!blocks.length || blocks.length > 10000
      || !blocks.every(block => typeof block?.id === 'string' && typeof block.text === 'string')) {
    throw new Error('Reading Mode sent no text to analyze.');
  }
  const touched = message.restOfPage?.touched;
  const { config } = await readState();
  return makeAPI(config)('/v1/reading/analysis', { method: 'POST', timeout: 60000, body: {
    language: mode.language, ...(config.packId ? { packId: config.packId } : {}),
    blocks: blocks.map(block => ({ id: block.id, text: wellFormed(block.text) })),
    ...(message.restOfPage ? { restOfPage: { touched: Array.isArray(touched) ? touched.filter(value => typeof value === 'string').map(wellFormed) : [] } } : {}),
  } });
}

const termFor = (term, mode) => ({ language: mode.language, expression: wellFormed(String(term?.expression || '')),
  ...(term?.lemma ? { lemma: wellFormed(String(term.lemma)) } : {}) });

// The word panel: the app's meanings, note, lemma, state and status, and the word's sentence in
// its block (POST /v1/reading/lookups).
async function lookup(message, mode) {
  const { config } = await readState();
  const block = message.block;
  const context = block && typeof block.text === 'string' && Number.isInteger(block.start) && Number.isInteger(block.end)
    ? { block: { text: wellFormed(block.text), start: block.start, end: block.end } } : undefined;
  return makeAPI(config)('/v1/reading/lookups', { method: 'POST', body: {
    text: wellFormed(message.expression), language: mode.language, meaningLanguage: mode.meaningLanguage,
    ...(config.packId ? { packId: config.packId } : {}), ...(context ? { context } : {}),
  } });
}

// The decks for a card set, and the one last used for this language, when the composer opens.
async function decks(mode) {
  const { config } = await readState();
  const deckKey = deckKeyFor(mode.language);
  const [values, { [deckKey]: lastDeck = '' }] = await Promise.all([allPages(makeAPI(config), '/v1/decks'),
    chrome.storage.local.get(deckKey)]);
  return { decks: values, lastDeck };
}

// Runs in the page (world MAIN), where the player's own data is: read fresh each time, since the
// page's inline copy is stale after in-site navigation.
function playerCaptions() {
  const response = document.getElementById('movie_player')?.getPlayerResponse?.();
  const details = response?.videoDetails;
  if (!details?.videoId) return null;
  const tracks = response.captions?.playerCaptionsTracklistRenderer?.captionTracks || [];
  return { videoId: String(details.videoId), title: String(details.title || ''), live: Boolean(details.isLive),
    tracks: tracks.map(track => ({ baseUrl: String(track.baseUrl || ''), languageCode: String(track.languageCode || ''),
      kind: track.kind === 'asr' ? 'recognized' : 'captions', vssId: String(track.vssId || ''),
      name: String(track.name?.simpleText ?? (track.name?.runs || []).map(run => run.text).join('')) })) };
}

// Runs in the page (world MAIN): each track's captions as YouTube's json3, '' where none is usable.
// The tracks come ranked (captionTracksFor) and are read together, each read bounded by `readMs`.
// A track ranked above the best body read directly may need the proof YouTube's player adds: it is
// turned on in the player and the player's own request for it, seen within `playerMs`, is read
// again. The first usable one ends the search, since nothing below it is preferred, so a usable
// human body never waits on recognized captions. YouTube clears its resource timings, so the
// requests are observed as they happen; the viewer's caption choice is put back after.
async function captionBodies(videoId, tracks, { readMs = 3000, playerMs = 4000 } = {}) {
  const json3 = value => { const url = new URL(value, location.origin); url.searchParams.set('fmt', 'json3'); return url.href; };
  // A body the app can plan: json3 with timed events (TimedTextParser). Anything else is missing.
  const usable = body => { try { return JSON.parse(body).events.some(event => Number.isFinite(event?.tStartMs)); } catch { return false; } };
  // This function's own requests are in the timings too; only the player's carry its proof.
  const own = new Set();
  const read = async url => {
    own.add(json3(url));
    const deadline = new AbortController();
    const timer = setTimeout(() => deadline.abort(), readMs);
    try {
      const response = await fetch(json3(url), { credentials: 'include', signal: deadline.signal });
      const body = response.ok ? await response.text() : '';
      return usable(body) ? body : '';
    } catch { return ''; } finally { clearTimeout(timer); }
  };
  const bodies = await Promise.all(tracks.map(track => read(track.baseUrl)));
  const best = () => { const index = bodies.findIndex(Boolean); return index < 0 ? tracks.length : index; };
  const player = document.getElementById('movie_player');
  if (best() === 0 || typeof player?.setOption !== 'function') return bodies;
  const requested = [], used = new Set();
  let heard = () => {};
  const observer = new PerformanceObserver(list => {
    for (const entry of list.getEntries()) if (entry.name.includes('/api/timedtext')) requested.push(entry.name);
    heard();
  });
  // The player's request for this track: video, language, kind, and variant, where both sides name
  // one (the `name` URL parameter, or a `vss_id`; unverified against live YouTube), and never one
  // already read for another track.
  const matches = (name, track) => {
    const asked = new URL(name).searchParams, listed = new URL(track.baseUrl, location.origin).searchParams;
    const vssId = asked.get('vss_id') ?? asked.get('vssId');
    return !own.has(json3(name)) && !used.has(name) && asked.get('v') === videoId && asked.get('lang') === track.languageCode
      && (asked.get('kind') === 'asr') === (track.kind === 'recognized')
      && (!asked.get('name') || !listed.get('name') || asked.get('name') === listed.get('name'))
      && (!vssId || !track.vssId || vssId === track.vssId);
  };
  const requestFor = track => new Promise(resolve => {
    const timer = setTimeout(() => done(), playerMs);
    const done = url => { clearTimeout(timer); heard = () => {}; resolve(url); };
    heard = () => { const url = requested.findLast(name => matches(name, track)); if (url) done(url); };
    heard();
  });
  // The player's own tracklist entry, by vssId, where it lists one (unverified against live YouTube).
  const entryFor = track => {
    let listed = [];
    try { listed = player.getOption?.('captions', 'tracklist'); } catch {}
    return (Array.isArray(listed) ? listed : []).find(entry => track.vssId && (entry?.vss_id ?? entry?.vssId) === track.vssId);
  };
  let prior, loaded = true;
  try { prior = player.getOption?.('captions', 'track'); } catch {}
  // Without the player's module list, assume the viewer's captions module stays.
  try { loaded = player.getOptions?.()?.includes?.('captions') ?? true; } catch {}
  observer.observe({ type: 'resource', buffered: true });
  try {
    for (const [index, track] of tracks.entries()) {
      if (index >= best()) break;
      try {
        player.loadModule?.('captions');
        player.setOption('captions', 'track', entryFor(track)
          ?? { languageCode: track.languageCode, ...(track.kind === 'recognized' ? { kind: 'asr' } : {}) });
      } catch { continue; }
      // A track the player never asks for (YouTube hides recognized captions beside human ones) stays empty.
      const url = await requestFor(track);
      if (url) { used.add(url); bodies[index] = await read(url); }
    }
  } finally {
    observer.disconnect();
    try { player.setOption('captions', 'track', prior ?? {}); } catch {}
    if (!loaded) try { player.unloadModule?.('captions'); } catch {}
  }
  return bodies;
}

const notReady = message => Object.assign(new Error(message), { status: 503 });

// The video's subtitle phrases: the page hands over the raw caption tracks in the learning
// language, and NeoAnki2 picks one and plans its phrases (POST /v1/reading/transcripts).
async function captions(tabId, mode) {
  const { config } = await readState();
  await requireCapabilities(config, [VIDEO_MINING], VIDEO_UPDATE);
  const target = { tabId, frameIds: [0] };
  const [{ result: player } = {}] = await chrome.scripting.executeScript({ target, world: 'MAIN', func: playerCaptions });
  if (!player) throw notReady('Waiting for the video player…');
  if (player.live) throw new Error('Subtitles for live streams are not available yet.');
  const chosen = captionTracksFor(player.tracks, mode.language);
  if (!chosen.length) throw new Error(`This video has no captions in ${languageName(mode.language, 'en')}.`);
  const [{ result: bodies = [] } = {}] = await chrome.scripting.executeScript({ target, world: 'MAIN', func: captionBodies,
    args: [player.videoId, chosen.map(({ baseUrl, languageCode, kind, vssId }) => ({ baseUrl, languageCode, kind, vssId }))] });
  const tracks = chosen.map((track, index) => ({ language: track.languageCode, kind: track.kind,
    ...(track.name ? { name: wellFormed(track.name) } : {}), body: wellFormed(bodies[index] || '') })).filter(track => track.body.trim());
  if (!tracks.length) throw notReady('YouTube hasn\'t shared the captions yet. Play the video for a moment.');
  const transcript = await makeAPI(config)('/v1/reading/transcripts', { method: 'POST', timeout: 60000,
    body: { language: mode.language, tracks } });
  return { videoId: player.videoId, title: player.title, ...transcript };
}

// The frame and audio a mined phrase brings, uploaded for NeoAnki2 to convert (WebM audio to
// AAC, the frame to JPEG, cut to the video when the whole tab was captured). Keys derive from
// the set's, so a retry uploads the same reservations. A set is saved without them, with a
// notice, when the app or the connection can't take them.
async function uploadCaptures(api, config, media, key) {
  if (!(await hasCapabilities(config, [BROWSER_CAPTURES]))) return { notice: 'Saved without screenshot and audio: update NeoAnki2 to add them.' };
  const attached = {};
  try {
    for (const [name, kind] of [['screenshot', 'image'], ['audio', 'audio']]) {
      const capture = media?.[name];
      if (!capture?.data || !['image/jpeg', 'image/png', 'audio/webm'].includes(capture.type)) continue;
      const crop = Array.isArray(capture.crop) && capture.crop.length === 4 && capture.crop.every(Number.isFinite)
        ? { 'NeoAnki-Media-Crop': capture.crop.map(value => Math.round(value)).join(',') } : {};
      const reservation = await api('/v1/media', { method: 'POST', key: `${key}:${name}`, timeout: 60000,
        raw: { bytes: bytesOf(capture.data), type: capture.type },
        headers: { 'NeoAnki-Media-Kind': kind, 'NeoAnki-Media-Capture': 'browser', ...crop } });
      attached[name] = { reservationId: reservation.reservationId, sha256: reservation.assetHash, fileExtension: reservation.fileExtension };
    }
  } catch (error) {
    if (!(error instanceof APIError)) throw error;
    return { notice: error.status === 403 ? 'Saved without screenshot and audio: reconnect in Settings to add them.'
      : 'Saved without screenshot and audio: NeoAnki2 couldn\'t use this capture.' };
  }
  return { attached };
}

// The sender's tab as pixels, or null: Chrome captures whichever tab is active in the window, so
// the capture counts only when the sender's tab is active there before and after it and no tab
// was activated in that window meanwhile. Without it the page saves no screenshot, keeping audio.
async function captureTab({ id, windowId }) {
  const showing = async () => { try { const tab = await chrome.tabs.get(id); return Boolean(tab?.active) && tab.windowId === windowId; } catch { return false; } };
  if (!(await showing())) return null;
  let switched = false;
  const watch = info => { if (info.windowId === windowId) switched = true; };
  chrome.tabs.onActivated.addListener(watch);
  try {
    const image = await chrome.tabs.captureVisibleTab(windowId, { format: 'jpeg', quality: 92 });
    return !switched && (await showing()) ? image : null;
  } finally { chrome.tabs.onActivated.removeListener(watch); }
}

async function handle(message, sender) {
  if (!message?.type?.startsWith('neoankiReading')) return null;
  const popup = sender.url === chrome.runtime.getURL('popup.html');
  const tabId = popup ? message.tabId : sender.tab?.id;
  if (!Number.isInteger(tabId) || (!popup && sender.frameId !== 0)) throw new Error('Reading Mode is available in the current tab.');
  const mode = await modeFor(tabId);
  if (popup) {
    if (message.type === 'neoankiReadingStatus') return mode ?? null;
    if (message.type === 'neoankiReadingStop') { await stop(tabId); return null; }
    if (message.type !== 'neoankiReadingStart') throw new Error('Choose Start Reading Mode.');
    const tab = await chrome.tabs.get(tabId);
    const origin = originOf(tab.url);
    if (!origin) throw new Error('Reading Mode works on ordinary web pages.');
    const next = { origin, language: languageTag(message.language), meaningLanguage: languageTag(message.meaningLanguage) };
    if (!next.language || !next.meaningLanguage) throw new Error('Choose the learning and meaning languages.');
    const { config } = await readState();
    await requireCapabilities(config, READING_CAPABILITIES, READING_UPDATE);
    // Fails here, in the popup, when Known Words access is missing; it also warms the app's packs.
    await makeAPI(config)('/v1/reading/analysis', { method: 'POST', body: { language: next.language,
      ...(config.packId ? { packId: config.packId } : {}), blocks: [{ id: 'start', text: '' }] } });
    await chrome.storage.session.set({ [keyFor(tabId)]: next });
    try {
      await inject(tabId, next);
    } catch (error) {
      await stop(tabId);
      throw error;
    }
    return next;
  }
  if (!mode || originOf(sender.url) !== mode.origin) throw new Error('Start Reading Mode from the companion.');
  if (message.type === 'neoankiReadingStop') { await stop(tabId); return null; }
  if (message.type === 'neoankiReadingAnalyze') return analysis(message, mode);
  if (message.type === 'neoankiReadingLookup') return lookup(message, mode);
  if (message.type === 'neoankiReadingDecks') return decks(mode);
  if (message.type === 'neoankiReadingCaptions') return captions(tabId, mode);
  if (message.type === 'neoankiReadingCaptureTab') return captureTab(sender.tab);
  if (message.type === 'neoankiReadingRememberDeck') {
    const { deckID } = message;
    if (deckID !== '' && (typeof deckID !== 'string' || !/^[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}$/i.test(deckID))) {
      throw new Error('Choose a deck from the list.');
    }
    await writeState({ [deckKeyFor(mode.language)]: deckID });
    return null;
  }
  const { config } = await readState();
  const api = makeAPI(config);
  // Reading judgments apply to the word as a whole, never to one meaning: a one-word judgment is
  // a batch of one, so its Undo has the app's previous judgment.
  if (message.type === 'neoankiReadingBatch') {
    if (!(message.entries || []).every(entry => recordable.includes(entry?.judgment))) throw new Error('Unknown vocabulary judgment.');
    const entries = message.entries.map(entry => ({ term: termFor(entry.term, mode), judgment: entry.judgment }));
    return postJudgmentBatches(api, entries, message.key);
  }
  if (message.type === 'neoankiReadingUndoBatches') return undoJudgmentBatches(api, message.batchIds, message.key);
  if (message.type !== 'neoankiReadingCreate') throw new Error('Unknown Reading Mode action.');
  // Sentence mining: one meaning-recall card and one Cloze card for the word, from its sentence,
  // with a video's frame and audio when the phrase was mined from one.
  const body = vocabularySetBody(message.draft, mode, { url: sender.url, title: sender.tab?.title });
  const { attached = {}, notice } = message.media ? await uploadCaptures(api, config, message.media, message.key) : {};
  const receipt = await api('/v1/vocabulary-sets', { method: 'POST', key: message.key, body: { ...body, ...attached } });
  return { ...receipt, ...(notice ? { notice } : {}) };
}

chrome.runtime.onMessage.addListener((message, sender, respond) => {
  if (!message?.type?.startsWith('neoankiReading')) return;
  handle(message, sender).then(value => respond({ value }), error => respond({ error: error.message, status: error.status }));
  return true;
});

chrome.tabs.onUpdated.addListener((tabId, info, tab) => {
  if (info.status !== 'complete') return;
  void (async () => {
    const mode = await modeFor(tabId);
    if (!mode) return;
    if (originOf(tab.url) !== mode.origin) { await stop(tabId); return; }
    try { await inject(tabId, mode); } catch { await stop(tabId); }
  })();
});
chrome.tabs.onRemoved.addListener(tabId => { void chrome.storage.session.remove(keyFor(tabId)); });
// Earlier versions kept a copy of the known words per language (the app now analyzes the page),
// stored popup drafts and Card Creator state (both retired; Reading Mode is the companion), and
// the last languages chosen in the popup (NeoAnki2's language pairs decide them now).
const OBSOLETE_KEYS = ['draft', 'lastDeck', 'creatorDefaults', 'creatorPinned', 'creatorMappings', 'readingLanguages'];
const OBSOLETE_PREFIXES = ['known-words-snapshot:', 'creator-pending:'];
chrome.runtime.onInstalled.addListener(() => void chrome.storage.local.get(null).then(values => {
  const stale = Object.keys(values).filter(key => OBSOLETE_KEYS.includes(key) || OBSOLETE_PREFIXES.some(prefix => key.startsWith(prefix)));
  return stale.length ? chrome.storage.local.remove(stale) : undefined;
}).catch(() => {}));
