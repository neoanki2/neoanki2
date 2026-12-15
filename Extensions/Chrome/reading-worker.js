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
  await forgetFailed(tabId).catch(() => {});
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

// Sentence mining saves in the background, so the video plays on while it does: the page hands
// over the card set (`neoankiReadingEnqueueCreate`) and is answered at once, and the worker keeps
// it in session storage (`pending-set:KEY`) until NeoAnki2 has it, telling the tab how it went
// (`neoankiReadingSaveStatus`: saving, saved, or failed, with Retry when trying again can help).
// A worker Chrome stopped meanwhile leaves the card set to the next one, which saves it at start.
// The set's Idempotency-Key is the page's; each upload's derives from it (`KEY:screenshot`,
// `KEY:audio`). Once the uploads are settled the request body is stored too, so a retry sends
// the same JSON under the same key: the app replays its first receipt instead of refusing a
// different body (409).
const jobKeyFor = key => `pending-set:${key}`;
const SAVED = 'Sentence mined: its cards are in NeoAnki2.';
const SAVED_WITH_MEDIA = 'Sentence mined with its screenshot and audio: its cards are in NeoAnki2.';
const MEDIA = [['screenshot', 'image', 'a screenshot'], ['audio', 'audio', 'audio']];
// Failed card sets wait for Retry in session storage, which holds 10 MB for the whole extension:
// at most FAILED_KEPT of them, of which only the newest FAILED_WITH_MEDIA keep their captures.
const FAILED_KEPT = 10, FAILED_WITH_MEDIA = 3;
const MEDIA_LOST = 'Saved without screenshot and audio: the companion couldn\'t keep them.';
// Card sets this worker is saving, by key: another enqueue of one of them is ignored. While there
// are any, a cheap extension call every 20 s keeps Chrome from stopping the worker mid-request
// (an idle worker stops after 30 s, even with a fetch under way).
const active = new Set();
const KEEPALIVE_MS = 20000;
let keepalive;
function claim(key) {
  active.add(key);
  keepalive ??= setInterval(() => { void chrome.runtime.getPlatformInfo?.().catch(() => {}); }, KEEPALIVE_MS);
}
function done(key) {
  active.delete(key);
  if (active.size || keepalive === undefined) return;
  clearInterval(keepalive);
  keepalive = undefined;
}

// What a refused upload's notice says, for one capture or both.
const refusal = (status, both) => status === 403 ? `reconnect in Settings to add ${both ? 'them' : 'it'}`
  : both ? 'NeoAnki2 couldn\'t use this capture' : 'NeoAnki2 couldn\'t use it';
function refusedNotice(refused) {
  const names = MEDIA.filter(([name]) => refused[name] !== undefined);
  if (names.length === 2 && refused.screenshot === refused.audio) return `Saved without screenshot and audio: ${refusal(refused.audio, true)}.`;
  return names.map(([name, , label]) => `Saved without ${label}: ${refusal(refused[name], false)}.`).join(' ') || undefined;
}

// Stores the card set; false when session storage is full even without its captures, so it is
// saved from this worker's memory alone and is lost if Chrome stops the worker first.
async function storeJob(job) {
  try { await chrome.storage.session.set({ [jobKeyFor(job.key)]: job }); return true; }
  catch {
    // Too large for session storage: kept without its captures, which this worker still has.
    const { media, ...rest } = job;
    try {
      await chrome.storage.session.set({ [jobKeyFor(job.key)]: { ...rest, ...(media ? { mediaLost: true } : {}) } });
      return true;
    } catch { return false; }
  }
}

const storedJobs = async () => Object.entries(await chrome.storage.session.get(null))
  .filter(([key, job]) => key.startsWith('pending-set:') && job && typeof job === 'object');
const withoutMedia = ({ media, ...job }) => ({ ...job, ...(media ? { mediaLost: true } : {}) });

// Keeps the failed card sets few and small: the oldest beyond FAILED_KEPT go (the page's Retry
// then sends its card set again), and those beyond the newest FAILED_WITH_MEDIA lose their captures.
async function pruneFailed() {
  const failed = (await storedJobs()).filter(([, job]) => job.state === 'failed')
    .sort(([, left], [, right]) => (right.failedAt || 0) - (left.failedAt || 0));
  const gone = failed.slice(FAILED_KEPT).map(([key]) => key);
  if (gone.length) await chrome.storage.session.remove(gone);
  const shrunk = failed.slice(FAILED_WITH_MEDIA, FAILED_KEPT).filter(([, job]) => job.media);
  if (shrunk.length) await chrome.storage.session.set(Object.fromEntries(shrunk.map(([key, job]) => [key, withoutMedia(job)])));
}

// A tab's failed card sets: forgotten when Reading Mode stops or the tab closes, and without
// their captures once the tab shows another page (YouTube's next video is the same page, whose
// Retry must still send the same card set).
async function forgetFailed(tabId, { keepSets = false } = {}) {
  const mine = (await storedJobs()).filter(([, job]) => job.tabId === tabId && job.state === 'failed');
  if (!keepSets) { if (mine.length) await chrome.storage.session.remove(mine.map(([key]) => key)); return; }
  const shrunk = mine.filter(([, job]) => job.media);
  if (shrunk.length) await chrome.storage.session.set(Object.fromEntries(shrunk.map(([key, job]) => [key, withoutMedia(job)])));
}

const tell = (job, status) => chrome.tabs.sendMessage(job.tabId, { type: 'neoankiReadingSaveStatus', key: job.key, ...status },
  { frameId: 0 }).catch(() => {});

// A failure worth retrying: NeoAnki2 unreachable or busy, or access to reconnect in Settings.
const retryable = error => !(error instanceof APIError) || error.status >= 500 || [401, 403, 408, 429].includes(error.status);
let lastFailure = 0;

// Uploads each capture on its own, keeping every one the app took (`job.attached`) and the
// reason for each it refused (`job.refused`, the HTTP status). A connection failure throws after
// both have been tried: the card set waits for Retry with what was uploaded.
async function resolveAttachments(job, api, config) {
  if (!job.media) {
    if (job.mediaLost) job.notice = MEDIA_LOST;
    return;
  }
  if (!(await hasCapabilities(config, [BROWSER_CAPTURES]))) {
    job.notice = 'Saved without screenshot and audio: update NeoAnki2 to add them.';
    return;
  }
  job.attached ??= {};
  job.refused ??= {};
  let unreachable;
  await Promise.all(MEDIA.map(async ([name, kind]) => {
    const capture = job.media[name];
    if (job.attached[name] || job.refused[name] !== undefined) return;
    if (!capture?.data || !['image/jpeg', 'image/png', 'audio/webm'].includes(capture.type)) return;
    const crop = Array.isArray(capture.crop) && capture.crop.length === 4 && capture.crop.every(Number.isFinite)
      ? { 'NeoAnki-Media-Crop': capture.crop.map(value => Math.round(value)).join(',') } : {};
    try {
      const reservation = await api('/v1/media', { method: 'POST', key: `${job.key}:${name}`, timeout: 60000,
        raw: { bytes: bytesOf(capture.data), type: capture.type },
        headers: { 'NeoAnki-Media-Kind': kind, 'NeoAnki-Media-Capture': 'browser', ...crop } });
      job.attached[name] = { reservationId: reservation.reservationId, sha256: reservation.assetHash, fileExtension: reservation.fileExtension };
    } catch (error) {
      // The app refused this capture (a 403 is a grant without media.write): the set goes without
      // it. A busy, unreachable, or signed-out app is tried again on Retry, with the capture.
      if (error instanceof APIError && (error.status === 403 || !retryable(error))) job.refused[name] = error.status;
      else unreachable ??= error;
    }
  }));
  if (unreachable) throw unreachable;
  job.notice = refusedNotice(job.refused);
}

async function runJob(job) {
  try {
    await tell(job, { state: 'saving', message: job.unstored
      ? 'Saving… The companion has no room to keep these cards if it restarts first.' : 'Saving…' });
    const { config } = await readState();
    const api = makeAPI(config);
    if (!job.final) {
      await resolveAttachments(job, api, config);
      job.final = { ...job.body, ...job.attached };
      delete job.media;
      delete job.body;
      if (!job.unstored) job.unstored = !(await storeJob(job));
    }
    await api('/v1/vocabulary-sets', { method: 'POST', key: job.key, body: job.final });
    await chrome.storage.session.remove(jobKeyFor(job.key));
    const withMedia = Boolean(job.final.screenshot || job.final.audio);
    await tell(job, { state: 'saved', message: job.notice || job.problem || (withMedia ? SAVED_WITH_MEDIA : SAVED) });
  } catch (error) {
    job.state = 'failed';
    job.retryable = retryable(error);
    job.message = `Couldn't save the cards: ${error.message}`;
    job.failedAt = lastFailure = Math.max(Date.now(), lastFailure + 1);
    delete job.unstored;
    if (job.retryable) await storeJob(job).then(pruneFailed).catch(() => {});
    else await chrome.storage.session.remove(jobKeyFor(job.key)).catch(() => {});
    await tell(job, { state: 'failed', message: job.message, retryable: job.retryable });
  } finally { done(job.key); }
}

// A card set from the page, or Retry of one that failed (the stored set, whatever the page sends).
async function enqueue(message, mode, sender, tabId) {
  const { key } = message;
  if (typeof key !== 'string' || !/^[\w:.-]{1,200}$/.test(key)) throw new Error('Missing card set key.');
  if (active.has(key)) return { accepted: true };
  claim(key);
  try {
    const stored = (await chrome.storage.session.get(jobKeyFor(key)))[jobKeyFor(key)];
    let job;
    if (stored) job = { ...stored, tabId };
    else {
      if (!message.draft) throw new Error('This card set is no longer waiting to be saved. Mine the sentence again.');
      const media = message.media && typeof message.media === 'object'
        ? Object.fromEntries(MEDIA.filter(([name]) => message.media[name]).map(([name]) => [name, message.media[name]])) : undefined;
      job = { key, tabId, body: vocabularySetBody(message.draft, mode, { url: sender.url, title: sender.tab?.title }),
        ...(media && Object.keys(media).length ? { media } : {}),
        ...(typeof message.problem === 'string' && message.problem ? { problem: message.problem.slice(0, 500) } : {}) };
    }
    job.state = 'saving';
    delete job.message;
    delete job.retryable;
    job.unstored = !(await storeJob(job));
    void runJob(job);
    return { accepted: true };
  } catch (error) {
    done(key);
    throw error;
  }
}

// Whether Mine sentence can bring a screenshot and audio: the app converts browser captures, and
// the grant includes media.write. When that can't be told, saving says what happened.
async function canCapture() {
  const { config } = await readState();
  try {
    if (!(await hasCapabilities(config, [BROWSER_CAPTURES]))) return { capture: false, reason: 'Update NeoAnki2 to save a screenshot and audio.' };
    const client = await makeAPI(config)('/v1/clients/current');
    if (Array.isArray(client?.scopes) && !client.scopes.includes('media.write')) {
      return { capture: false, reason: 'Reconnect in Settings to save a screenshot and audio.' };
    }
  } catch { /* Unknown is not no. */ }
  return { capture: true };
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
  if (message.type === 'neoankiReadingCanCapture') return canCapture();
  if (message.type === 'neoankiReadingEnqueueCreate') return enqueue(message, mode, sender, tabId);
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
  throw new Error('Unknown Reading Mode action.');
}

chrome.runtime.onMessage.addListener((message, sender, respond) => {
  if (!message?.type?.startsWith('neoankiReading')) return;
  handle(message, sender).then(value => respond({ value }), error => respond({ error: error.message, status: error.status }));
  return true;
});

chrome.tabs.onUpdated.addListener((tabId, info, tab) => {
  if (info.url) void forgetFailed(tabId, { keepSets: true }).catch(() => {});
  if (info.status !== 'complete') return;
  void (async () => {
    const mode = await modeFor(tabId);
    if (!mode) return;
    if (originOf(tab.url) !== mode.origin) { await stop(tabId); return; }
    try { await inject(tabId, mode); } catch { await stop(tabId); }
  })();
});
chrome.tabs.onRemoved.addListener(tabId => {
  void chrome.storage.session.remove(keyFor(tabId));
  // A failed card set's Retry was in the closed tab.
  void forgetFailed(tabId).catch(() => {});
});
// Card sets a stopped worker was saving are saved now; failed ones wait for Retry.
void chrome.storage.session.get(null).then(values => {
  for (const [key, job] of Object.entries(values)) {
    if (!key.startsWith('pending-set:') || job?.state === 'failed' || typeof job?.key !== 'string' || active.has(job.key)) continue;
    claim(job.key);
    void runJob(job);
  }
}).catch(() => {});
// Earlier versions kept a copy of the known words per language (the app now analyzes the page),
// stored popup drafts and Card Creator state (both retired; Reading Mode is the companion), and
// the last languages chosen in the popup (NeoAnki2's language pairs decide them now).
const OBSOLETE_KEYS = ['draft', 'lastDeck', 'creatorDefaults', 'creatorPinned', 'creatorMappings', 'readingLanguages'];
const OBSOLETE_PREFIXES = ['known-words-snapshot:', 'creator-pending:'];
chrome.runtime.onInstalled.addListener(() => void chrome.storage.local.get(null).then(values => {
  const stale = Object.keys(values).filter(key => OBSOLETE_KEYS.includes(key) || OBSOLETE_PREFIXES.some(prefix => key.startsWith(prefix)));
  return stale.length ? chrome.storage.local.remove(stale) : undefined;
}).catch(() => {}));
