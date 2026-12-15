// media.write: a sentence mined from a video carries its frame and audio.
export const SCOPES = ['library.read', 'items.write', 'vocabulary.read', 'media.write'];
export const READING_SCOPES = ['known-words.read', 'known-words.write'];

export function apiBase(port = 8766) {
  if (!/^\d+$/.test(String(port)) || Number(port) < 1024 || Number(port) > 65535) {
    throw new Error('Enter a port from 1024 through 65535.');
  }
  return `http://127.0.0.1:${Number(port)}`;
}

export class APIError extends Error {
  constructor(status, problem = {}) {
    const message = status === 401 ? 'Access was revoked or expired. Open Settings and connect again.'
      : status === 403 ? 'Access was denied. Check the approved client permissions in NeoAnki2.'
      : problem.detail || problem.title || `NeoAnki2 returned an error (${status}).`;
    super(message);
    this.status = status;
    this.code = problem.code;
  }
}

// `raw` `{ bytes, type }` sends bytes instead of JSON, with `headers` such as a media upload's.
export function makeAPI(config, fetcher = fetch) {
  const base = apiBase(config.port);
  return async (path, { method = 'GET', body, raw, headers: extra = {}, key, ifMatch, timeout = 15000, signal } = {}) => {
    if (!path.startsWith('/v1/')) throw new Error('Invalid API path.');
    const headers = {};
    // Privileged Chrome extension GETs omit Origin unless explicitly supplied.
    // Send it on every method so reads match the origin-bound pairing grant too.
    const origin = globalThis.location?.origin;
    if (origin?.startsWith('chrome-extension://')) headers.Origin = origin;
    if (config.token) headers.Authorization = `Bearer ${config.token}`;
    if (body !== undefined) headers['Content-Type'] = 'application/json';
    if (raw) headers['Content-Type'] = raw.type;
    Object.assign(headers, extra);
    if (key) headers['Idempotency-Key'] = key;
    if (ifMatch) headers['If-Match'] = ifMatch;
    let response;
    try {
      response = await fetcher(base + path, {
        method, headers, mode: 'cors', credentials: 'omit', redirect: 'error',
        signal: signal ? AbortSignal.any([signal, AbortSignal.timeout(timeout)]) : AbortSignal.timeout(timeout),
        ...(body !== undefined ? { body: JSON.stringify(body) } : raw ? { body: raw.bytes } : {}),
      });
    } catch (error) {
      if (signal?.aborted) throw error;
      throw new Error('Could not reach NeoAnki2. Keep the app running, enable Local API, and check the port in Settings.');
    }
    if (!response.ok) {
      const problem = await response.json().catch(() => ({}));
      throw new APIError(response.status, problem);
    }
    if (response.status === 204) return null;
    return response.json();
  };
}

// What the running app supports, from `GET /v1/meta`, cached per port for the life of this
// worker or page. A failed or insufficient check is not kept, so updating the app takes effect.
// Reading Mode needs the app's Reading analysis (`reading.analysis`); there is no fallback in
// the companion.
export const READING_ANALYSIS = 'reading.analysis';
export const READING_CAPABILITIES = [READING_ANALYSIS, 'vocabulary.known-words.batches'];
export const READING_UPDATE = 'Update NeoAnki2 to use Reading Mode.';
// Video mining: the app plans subtitles (`video.mining`) and converts captured media
// (`media.browser-captures`).
export const VIDEO_MINING = 'video.mining';
export const BROWSER_CAPTURES = 'media.browser-captures';
export const VIDEO_UPDATE = 'Update NeoAnki2 to mine sentences from videos.';
// Settings asks for Known Words access (Reading Mode's judgments) only from an app that has it.
export const KNOWN_WORDS = 'vocabulary.known-words';
// The learner's language pairs (`GET /v1/language-pairs`), which pick Reading Mode's languages.
export const LANGUAGE_PAIRS = 'vocabulary.language-pairs';

// A language's name, such as "Japanese" for `ja`, in `locale` (the browser's language unless
// given); the code itself when Chrome has no name for it.
export function languageName(code, locale = globalThis.navigator?.language || 'en') {
  try { return new Intl.DisplayNames([locale], { type: 'language' }).of(code) || code; } catch { return code; }
}

// The caption tracks of a video to send to the app: those in the learning language, matching the
// primary language subtag (`pt` for `pt-BR`), at most four, ranked as the app ranks them
// (TimedTranscript's rank): human captions, then a name without "translat", then the exact
// regional language, then YouTube's order. The cap never drops a preferred track, and the page
// reads and asks the player for them in this order. Each keeps its name and vssId, which tell
// same-language variants apart.
export function captionTracksFor(tracks, language) {
  const primary = value => languageTag(value).split('-')[0];
  const wanted = languageTag(language);
  const rank = track => [track.kind === 'recognized', /translat/i.test(String(track.name || '')),
    languageTag(track.languageCode) !== wanted].map(Number);
  return (Array.isArray(tracks) ? tracks : [])
    .filter(track => typeof track?.baseUrl === 'string' && track.baseUrl && primary(track.languageCode) === primary(wanted))
    .map(track => ({ track, rank: rank(track) }))
    // Stable: equal ranks keep YouTube's order.
    .sort((left, right) => left.rank.reduce((order, value, index) => order || value - right.rank[index], 0))
    .map(({ track }) => track)
    .slice(0, 4);
}

// Base64 from a page message, as bytes to upload.
export function bytesOf(base64) {
  const text = atob(String(base64 || ''));
  const bytes = new Uint8Array(text.length);
  for (let index = 0; index < text.length; index++) bytes[index] = text.charCodeAt(index);
  return bytes;
}

// Page text may hold a lone UTF-16 surrogate (a split emoji), which the app's JSON parser rejects.
// U+FFFD replaces it; the length, and so every offset, stays the same.
export const wellFormed = value => typeof value === 'string' ? value.toWellFormed() : '';
const capabilityCache = new Map();
export async function capabilities(config, fetcher = fetch) {
  const port = Number(config.port);
  if (!capabilityCache.has(port)) {
    capabilityCache.set(port, makeAPI({ port }, fetcher)('/v1/meta').then(meta => new Set(meta?.capabilities || [])));
  }
  try { return await capabilityCache.get(port); }
  catch (error) { capabilityCache.delete(port); throw error; }
}

export async function hasCapabilities(config, needed, fetcher = fetch) {
  const available = await capabilities(config, fetcher);
  if (needed.every(capability => available.has(capability))) return true;
  capabilityCache.delete(Number(config.port));
  return false;
}

export async function requireCapabilities(config, needed, message, fetcher = fetch) {
  if (!(await hasCapabilities(config, needed, fetcher))) throw new Error(message);
}

export async function revokeClient(api) {
  const client = await api('/v1/clients/current');
  await api('/v1/clients/current', { method: 'DELETE', ifMatch: `"revision-${client.revision}"` });
}

export async function allPages(api, path) {
  const values = [];
  let cursor;
  const visited = new Set();
  do {
    const page = await api(`${path}${path.includes('?') ? '&' : '?'}limit=200${cursor ? `&cursor=${encodeURIComponent(cursor)}` : ''}`);
    values.push(...page.data);
    cursor = page.page?.nextCursor;
    if (cursor && visited.has(cursor)) throw new Error('NeoAnki2 returned a repeated page. Reopen the extension to try again.');
    visited.add(cursor);
  } while (cursor);
  return values;
}

// Bulk judgments go out in batches of at most 20,000 entries. One key names the whole operation;
// each batch's Idempotency-Key derives from it (`key:0`, `key:1`, …). Keep the key with the
// entries so a retry replays the same batches instead of adding new ones.
export const BATCH_LIMIT = 20000;

export async function postJudgmentBatches(api, entries, key) {
  if (typeof key !== 'string' || !key) throw new Error('Missing batch key.');
  const receipts = [];
  for (let index = 0; index * BATCH_LIMIT < entries.length; index++) {
    receipts.push(await api('/v1/known-words/judgment-batches', { method: 'POST', key: `${key}:${index}`, timeout: 60000,
      body: { entries: entries.slice(index * BATCH_LIMIT, (index + 1) * BATCH_LIMIT) } }));
  }
  return { batchIds: receipts.map(receipt => receipt.batchId ?? receipt.batchID),
    recorded: receipts.reduce((sum, receipt) => sum + (receipt.recorded || 0), 0),
    unchanged: receipts.reduce((sum, receipt) => sum + (receipt.unchanged || 0), 0) };
}

// Undoes batches newest first, each with an Idempotency-Key derived from `key` as above.
export async function undoJudgmentBatches(api, batchIds, key) {
  if (typeof key !== 'string' || !key) throw new Error('Missing undo key.');
  let recorded = 0;
  for (let index = batchIds.length - 1; index >= 0; index--) {
    const receipt = await api(`/v1/known-words/judgment-batches/${encodeURIComponent(batchIds[index])}/undo`,
      { method: 'POST', key: `${key}:${index}`, timeout: 60000 });
    recorded += receipt?.recorded || 0;
  }
  return { recorded };
}

export function safeSource(source) {
  try {
    const url = new URL(source.url);
    if (!['http:', 'https:'].includes(url.protocol)) return null;
    return { title: source.title || url.hostname, url: url.href };
  } catch { return null; }
}

// The item source NeoAnki2 keeps with a mined sentence (ADR 0011). From a page: the page, the
// sentence, and the text around it, so the quote can be found again. From a video (`video`
// `{ videoId, title, start, text, sentence? }`, the subtitle phrase): the video's canonical link,
// and the transcript sentence the word is in (`sentence` `{ text, start }`), else the phrase, with
// the second its text starts. Limits are the app's; a link longer than the app keeps is left out
// rather than refused.
const SOURCE_LIMITS = { title: 1_000, url: 2_048, excerpt: 10_000, context: 256 };
export function itemSourceOf(page, sentence, { prefix = '', suffix = '' } = {}, video) {
  const title = value => String(value || '').slice(0, SOURCE_LIMITS.title) || undefined;
  if (video) {
    const said = video.sentence || video;
    return {
      title: title(video.title), url: `https://www.youtube.com/watch?v=${encodeURIComponent(video.videoId)}`,
      excerpt: String(said.text || '').slice(0, SOURCE_LIMITS.excerpt),
      locator: { kind: 'timestamp', seconds: Math.max(0, Math.floor(Number(said.start) || 0)) },
    };
  }
  if (!page || page.url.length > SOURCE_LIMITS.url || !sentence) return null;
  const exact = String(sentence).slice(0, SOURCE_LIMITS.excerpt);
  return {
    title: title(page.title), url: page.url, excerpt: exact,
    locator: { kind: 'textQuote', prefix: String(prefix).slice(-SOURCE_LIMITS.context), exact,
      suffix: String(suffix).slice(0, SOURCE_LIMITS.context) },
  };
}

// The `POST /v1/vocabulary-sets` body for a sentence mined in Reading Mode: one meaning-recall
// card and one Cloze card. The term's language comes from the tab's Reading Mode, and the page
// (`{ url, title }`, from the tab, never from the page) is a source only while its own sentence
// is used: as text on the card and as the item's source, with the text around the sentence
// (`draft.quote`, whose `exact` is the page's own wording when the card's differs only in case,
// spacing, or punctuation), or the subtitle phrase it came from on a video (`draft.video`). Dictionary
// examples name their sources.
export function vocabularySetBody(draft, mode, page) {
  const pageSource = draft.usePageSource !== false ? safeSource(page || {}) : null;
  const source = [pageSource?.title, pageSource?.url, ...(draft.dictionarySources || [])].filter(Boolean).join('\n');
  const itemSource = pageSource ? itemSourceOf(pageSource, draft.quote?.exact || draft.sentence, draft.quote, draft.video) : null;
  return {
    term: { ...draft.term, language: mode.language }, meaning: draft.meaning,
    meaningLanguage: draft.meaningLanguage || mode.meaningLanguage, sentence: draft.sentence,
    occurrence: draft.occurrence ?? 0,
    ...(draft.productionSentence && draft.productionForm ? { productionSentence: draft.productionSentence, productionForm: draft.productionForm } : {}),
    ...(draft.deckID ? { deckID: draft.deckID } : {}),
    ...(source ? { source } : {}),
    ...(itemSource ? { itemSource } : {}),
  };
}

// Reading Mode's languages for a page, from the learner's language pairs (NeoAnki2 Settings →
// Languages, `GET /v1/language-pairs`) and the page's languages: `detected` as Chrome reads the
// text, then `declared` by the page's `lang`. The first that has a pair wins, matching `pt-BR`
// to a `pt` pair. Without pairs, the page's language is read with meanings in `fallbackMeaning`
// (the browser's language). Returns `{ pair }`, or `{ choices, detected }` when the page has no
// pair, so the reader picks one; `choices` is empty when nothing is known at all.
export const languageTag = value => String(value || '').trim().toLowerCase().replaceAll('_', '-');
export function choosePair(pairs, { detected = '', declared = '' } = {}, fallbackMeaning = 'en') {
  const candidates = [detected, declared].map(languageTag).filter(tag => tag && tag !== 'und');
  const usable = (Array.isArray(pairs) ? pairs : []).map(value => ({
    language: languageTag(value?.learningLanguage), meaningLanguage: languageTag(value?.meaningLanguage),
  })).filter(value => value.language && value.meaningLanguage);
  if (!usable.length) {
    return candidates.length ? { pair: { language: candidates[0], meaningLanguage: languageTag(fallbackMeaning).split('-')[0] || 'en' } }
      : { choices: [], detected: '' };
  }
  for (const tag of candidates) {
    const exact = usable.find(value => value.language === tag);
    const primary = usable.find(value => value.language === tag.split('-')[0]);
    if (exact || primary) return { pair: exact || primary };
  }
  return { choices: usable, detected: candidates[0] || '' };
}

// What the toolbar popup shows, from what it has read so far: the saved `token`, then the
// client's `grant` (`{ error }` when NeoAnki2 refused it or couldn't be reached), the active
// `tab`, and then the tab's Reading Mode (`mode`, null when off), the learner's `pairs`, and the
// page's `languages` (`choosePair`). `done` is false while the popup must still read the next of
// these. Otherwise: the `status` line and its `kind`, whether to offer Settings (`connect`, with
// its `connectLabel`), the `setup` hint for a learner without pairs, and the `pair` to start, or
// the pairs to choose from (`choices`, `detected`). Start is offered only with a `mode` or `pair`.
export function popupState({ token, grant, tab, mode, pairs, languages, locale = 'en' }) {
  if (!token) return { done: true, status: 'Connect the companion to NeoAnki2 to start reading.', connect: true, connectLabel: 'Connect to NeoAnki2' };
  if (!grant) return { done: false };
  if (grant.error) return { done: true, status: grant.error.message, kind: 'error', connect: grant.error.status === 401 || grant.error.status === 403 };
  if (!tab?.id || !/^https?:/.test(tab.url || '')) return { done: true, status: 'Open a web page to read it with NeoAnki2.' };
  if (pairs === undefined) return { done: false };
  const setup = !pairs.length;
  if (mode) return { done: true, setup, mode };
  const choice = choosePair(pairs, languages, locale);
  if (choice.pair) return { done: true, setup, status: '', pair: choice.pair };
  if (choice.choices.length) return { done: true, setup, status: '', choices: choice.choices, detected: choice.detected };
  return { done: true, setup, status: 'NeoAnki2 couldn\'t tell this page\'s language.' };
}
