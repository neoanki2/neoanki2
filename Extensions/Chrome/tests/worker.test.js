// The worker (reading-worker.js), the companion's only boundary to NeoAnki2, run in Node against
// a fake `chrome` and a fake app behind `fetch`: message routing, per-tab Reading Mode state, the
// page scripts it injects, deck memory, judgment batches, captions, and captured media.
import test from 'node:test';
import assert from 'node:assert/strict';
import { READING_UPDATE, VIDEO_UPDATE } from '../core.js';

const EXTENSION = 'chrome-extension://companion';
const POPUP = `${EXTENSION}/popup.html`;
const DECK = '0f8fad5b-d9cb-469f-a165-70867728950e';
const ALL = ['reading.analysis', 'vocabulary.known-words.batches', 'video.mining', 'media.browser-captures'];

function storageArea() {
  const values = new Map();
  return {
    values,
    async get(keys) {
      if (keys === null) return Object.fromEntries(values);
      return Object.fromEntries([].concat(keys).filter(key => values.has(key)).map(key => [key, structuredClone(values.get(key))]));
    },
    async set(items) { for (const [key, value] of Object.entries(items)) values.set(key, structuredClone(value)); },
    async remove(keys) { for (const key of [].concat(keys)) values.delete(key); },
    async setAccessLevel() {},
  };
}
const event = () => {
  const listeners = [];
  return { listeners, addListener: listener => listeners.push(listener),
    removeListener: listener => { if (listeners.includes(listener)) listeners.splice(listeners.indexOf(listener), 1); } };
};

// The browser: tabs by id, and every call the worker makes into it, in order.
const tabs = new Map();
const browser = [];
let pageScript = async () => [];
let injectionFails = false;
let capturing = () => {};
const local = storageArea(), session = storageArea();
const onMessage = event(), onUpdated = event(), onRemoved = event(), onInstalled = event(), onActivated = event();
globalThis.chrome = {
  runtime: { getURL: path => `${EXTENSION}/${path}`, onMessage, onInstalled },
  storage: { local, session },
  tabs: {
    get: async id => tabs.get(id),
    sendMessage: async (tabId, message, options) => { browser.push(['sendMessage', tabId, message, options]); return true; },
    captureVisibleTab: async (windowId, options) => {
      browser.push(['captureVisibleTab', windowId, options]);
      await capturing();
      return 'data:image/jpeg;base64,AAAA';
    },
    onUpdated, onRemoved, onActivated,
  },
  scripting: {
    insertCSS: async details => { browser.push(['insertCSS', details]); },
    removeCSS: async details => { browser.push(['removeCSS', details]); },
    executeScript: async details => {
      browser.push(['executeScript', details]);
      if (details.files && injectionFails) throw new Error('Cannot access contents of the page.');
      return details.func ? pageScript(details) : [];
    },
  },
};

// The app: capabilities by port, and every API request the worker sends.
const requests = [];
const capabilitiesByPort = new Map();
let batch = 0;
const routes = {
  'GET /v1/meta': ({ port }) => ({ capabilities: capabilitiesByPort.get(port) ?? ALL }),
  'POST /v1/reading/analysis': () => ({ blocks: [], version: 1 }),
  'POST /v1/reading/lookups': () => ({ meanings: [] }),
  'GET /v1/decks': () => ({ data: [{ id: DECK, name: 'Browser vocabulary' }], page: {} }),
  'POST /v1/known-words/judgment-batches': ({ body }) => ({ batchId: `batch-${++batch}`, recorded: body.entries.length, unchanged: 0 }),
  'POST /v1/reading/transcripts': ({ body }) => ({ track: body.tracks[0].kind, phrases: [{ text: 'Hola.', start: 1, end: 2 }] }),
  'POST /v1/media': ({ headers }) => ({ reservationId: `reserved-${headers['NeoAnki-Media-Kind']}`, assetHash: 'hash', fileExtension: 'webm' }),
  'POST /v1/vocabulary-sets': () => ({ itemId: 'item', cardIds: ['a', 'b'] }),
};
const apiFetch = async (url, request) => {
  const parsed = new URL(url);
  const body = typeof request.body === 'string' ? JSON.parse(request.body) : request.body;
  const entry = { port: Number(parsed.port), method: request.method, path: parsed.pathname + parsed.search, headers: request.headers, body };
  requests.push(entry);
  const route = routes[`${request.method} ${parsed.pathname}`] ?? (parsed.pathname.endsWith('/undo') ? () => ({ recorded: 1 }) : undefined);
  const value = route ? route(entry) : undefined;
  return value instanceof Response ? value : value === undefined ? new Response('{}', { status: 404 }) : Response.json(value);
};
globalThis.fetch = apiFetch;

await local.set({ config: { port: 8766, token: 'token', clientId: 'client', packId: 'companion-pack' } });
await import('../reading-worker.js');
const [listener] = onMessage.listeners;

// Sends `message` as the popup (`tabId` in the message) or as a page (`sender`), with the reply.
const send = (message, sender = { url: POPUP }) => new Promise(resolve => {
  assert.equal(listener(message, sender, resolve), true, 'Reading Mode messages are answered asynchronously.');
});
const value = async (...args) => {
  const reply = await send(...args);
  assert.equal(reply.error, undefined, `No error: ${reply.error}`);
  return reply.value;
};
const page = (tabId, url = tabs.get(tabId).url) => ({ url, frameId: 0, tab: { id: tabId, title: tabs.get(tabId).title, windowId: 3 } });
const setConfig = async changes => local.set({ config: { ...(await local.get('config')).config, ...changes } });
const since = (list, start) => list.slice(start);
const settle = () => new Promise(resolve => setTimeout(resolve, 10));
async function start(tabId, url, language = 'en', meaningLanguage = 'en', title = 'A page') {
  tabs.set(tabId, { id: tabId, url, title });
  return value({ type: 'neoankiReadingStart', tabId, language, meaningLanguage });
}

test('the worker answers only Reading Mode messages', () => {
  assert.equal(listener({ type: 'somethingElse' }, { url: POPUP }, () => assert.fail('No reply.')), undefined);
  assert.equal(listener(undefined, { url: POPUP }, () => assert.fail('No reply.')), undefined);
});

test('the popup starts Reading Mode for its tab: warms the app, keeps the mode per tab, and injects the page scripts in order', async () => {
  const sent = requests.length, calls = browser.length;
  const mode = await start(7, 'https://example.org/novel?chapter=1', 'EN_us', 'UK');
  assert.deepEqual(mode, { origin: 'https://example.org', language: 'en-us', meaningLanguage: 'uk' });
  assert.deepEqual((await session.get('reading-mode:7'))['reading-mode:7'], mode);
  const warm = since(requests, sent).find(request => request.path === '/v1/reading/analysis');
  assert.deepEqual(warm.body, { language: 'en-us', packId: 'companion-pack', blocks: [{ id: 'start', text: '' }] },
    'Starting fails in the popup when Known Words access is missing, and warms the packs.');
  assert.equal(warm.headers.Authorization, 'Bearer token');
  assert.deepEqual(since(browser, calls).map(([name, ...rest]) => name === 'sendMessage' ? [name, rest[0], rest[1].type, rest[2]] : [name, rest[0]]), [
    ['insertCSS', { target: { tabId: 7 }, files: ['reading.css'] }],
    ['executeScript', { target: { tabId: 7 }, files: ['reading-model.js', 'reading-text.js', 'reading-panel.js', 'video-page.js',
      'reading-rest.js', 'reading-composer.js', 'reading-page.js'] }],
    ['sendMessage', 7, 'neoankiReadingStart', { frameId: 0 }],
  ], 'Each page script publishes a global the next ones use.');
  assert.equal(browser.at(-1)[2].mode.name, new Intl.DisplayNames([navigator.language], { type: 'language' }).of('en-us'),
    'The badge names the language in the browser\'s language.');
  assert.deepEqual(await value({ type: 'neoankiReadingStatus', tabId: 7 }), mode);
  assert.equal(await value({ type: 'neoankiReadingStatus', tabId: 8 }), null, 'Another tab has its own Reading Mode.');
});

test('Stop, from the popup or the page, forgets the tab\'s mode and removes Reading Mode from the page', async () => {
  for (const fromPage of [false, true]) {
    await start(9, 'https://example.org/stop');
    const calls = browser.length;
    assert.equal(await value({ type: 'neoankiReadingStop', tabId: 9 }, fromPage ? page(9) : undefined), null);
    assert.equal((await session.get('reading-mode:9'))['reading-mode:9'], undefined);
    assert.deepEqual(since(browser, calls).map(([name, ...rest]) => [name, name === 'sendMessage' ? rest[1].type : rest[0]]), [
      ['sendMessage', 'neoankiReadingStop'], ['removeCSS', { target: { tabId: 9 }, files: ['reading.css'] }]]);
    assert.equal(await value({ type: 'neoankiReadingStatus', tabId: 9 }), null);
  }
});

test('the popup refuses what Reading Mode can\'t read, and an app without Reading analysis is told to update', async () => {
  tabs.set(10, { id: 10, url: 'chrome://settings', title: 'Settings' });
  assert.equal((await send({ type: 'neoankiReadingStart', tabId: 10, language: 'en', meaningLanguage: 'en' })).error,
    'Reading Mode works on ordinary web pages.');
  tabs.set(10, { id: 10, url: 'https://example.org/', title: 'Page' });
  assert.equal((await send({ type: 'neoankiReadingStart', tabId: 10, language: 'en', meaningLanguage: ' ' })).error,
    'Choose the learning and meaning languages.');
  assert.equal((await send({ type: 'neoankiReadingAnalyze', tabId: 10 })).error, 'Choose Start Reading Mode.');
  assert.equal((await send({ type: 'neoankiReadingStatus' })).error, 'Reading Mode is available in the current tab.');
  capabilitiesByPort.set(9301, ['vocabulary.known-words.batches']);
  await setConfig({ port: 9301 });
  try {
    assert.equal((await send({ type: 'neoankiReadingStart', tabId: 10, language: 'en', meaningLanguage: 'en' })).error, READING_UPDATE);
    assert.equal(await value({ type: 'neoankiReadingStatus', tabId: 10 }), null, 'Nothing is kept for an app that can\'t read.');
  } finally { await setConfig({ port: 8766 }); }
  // A page the browser won't let the companion into: the mode is not kept.
  injectionFails = true;
  try {
    const calls = browser.length;
    assert.equal((await send({ type: 'neoankiReadingStart', tabId: 10, language: 'en', meaningLanguage: 'en' })).error,
      'Cannot access contents of the page.');
    assert.equal(await value({ type: 'neoankiReadingStatus', tabId: 10 }), null);
    assert.ok(since(browser, calls).some(([name]) => name === 'removeCSS'), 'A failed start stops Reading Mode again.');
  } finally { injectionFails = false; }
});

test('the page is answered only from its tab\'s top frame, on the origin Reading Mode started on', async () => {
  tabs.set(11, { id: 11, url: 'https://example.org/a', title: 'A' });
  assert.equal((await send({ type: 'neoankiReadingAnalyze', blocks: [{ id: 'b', text: 'x' }] }, page(11))).error,
    'Start Reading Mode from the companion.');
  await start(11, 'https://example.org/a');
  assert.equal((await send({ type: 'neoankiReadingAnalyze' }, { ...page(11), frameId: 2 })).error, 'Reading Mode is available in the current tab.');
  assert.equal((await send({ type: 'neoankiReadingAnalyze' }, { url: 'https://example.org/a', frameId: 0 })).error,
    'Reading Mode is available in the current tab.');
  assert.equal((await send({ type: 'neoankiReadingAnalyze' }, page(11, 'https://elsewhere.example/a'))).error,
    'Start Reading Mode from the companion.');
  assert.equal((await send({ type: 'neoankiReadingFly' }, page(11))).error, 'Unknown Reading Mode action.');
});

test('page text goes to the app well formed, with the pack, the mode\'s language, and the words opened on the page', async () => {
  await start(12, 'https://example.org/text', 'en', 'uk');
  const sent = requests.length;
  await value({ type: 'neoankiReadingAnalyze', blocks: [{ id: 'b1', text: 'cats \uD83D dogs' }, { id: 'b2', text: 'ok' }] }, page(12));
  await value({ type: 'neoankiReadingAnalyze', blocks: [{ id: 'b1', text: 'cats' }], restOfPage: { touched: ['bank', 3, 'a\uDC00'] } }, page(12));
  await value({ type: 'neoankiReadingAnalyze', blocks: [{ id: 'b1', text: 'cats' }], restOfPage: {} }, page(12));
  const [first, rest, empty] = since(requests, sent);
  assert.deepEqual(first.body, { language: 'en', packId: 'companion-pack', blocks: [{ id: 'b1', text: 'cats � dogs' }, { id: 'b2', text: 'ok' }] },
    'A lone surrogate becomes U+FFFD, so every offset stays the same.');
  assert.equal(first.headers['Idempotency-Key'], undefined);
  assert.deepEqual(rest.body.restOfPage, { touched: ['bank', 'a�'] });
  assert.deepEqual(empty.body.restOfPage, { touched: [] });
  for (const blocks of [[], undefined, [{ id: 1, text: 'x' }], [{ id: 'b' }], Array.from({ length: 10001 }, (_, index) => ({ id: `b${index}`, text: '' }))]) {
    assert.equal((await send({ type: 'neoankiReadingAnalyze', blocks }, page(12))).error, 'Reading Mode sent no text to analyze.');
  }
});

test('a lookup sends the word with its block, so the app finds its sentence', async () => {
  await start(13, 'https://example.org/lookup', 'en', 'uk');
  const sent = requests.length;
  await value({ type: 'neoankiReadingLookup', expression: 'subtlety', block: { text: 'A subtlety\uD800.', start: 2, end: 10 } }, page(13));
  await value({ type: 'neoankiReadingLookup', expression: 'subtlety', block: { text: 'A subtlety.', start: 2 } }, page(13));
  const [withBlock, without] = since(requests, sent);
  assert.deepEqual(withBlock.body, { text: 'subtlety', language: 'en', meaningLanguage: 'uk', packId: 'companion-pack',
    context: { block: { text: 'A subtlety�.', start: 2, end: 10 } } });
  assert.equal(without.body.context, undefined, 'A block without both offsets is left out.');
});

test('each learning language remembers the deck last picked for its card sets, including Unassigned', async () => {
  await start(14, 'https://example.org/en');
  await start(15, 'https://example.org/uk', 'uk');
  assert.deepEqual(await value({ type: 'neoankiReadingDecks' }, page(14)), { decks: [{ id: DECK, name: 'Browser vocabulary' }], lastDeck: '' });
  assert.equal(await value({ type: 'neoankiReadingRememberDeck', deckID: DECK }, page(14)), null);
  assert.equal((await local.get('card-set-deck:en'))['card-set-deck:en'], DECK);
  assert.equal((await value({ type: 'neoankiReadingDecks' }, page(14))).lastDeck, DECK, 'The next English card set starts in it.');
  assert.equal((await value({ type: 'neoankiReadingDecks' }, page(15))).lastDeck, '', 'A new learning language starts unassigned.');
  await value({ type: 'neoankiReadingRememberDeck', deckID: DECK }, page(15));
  await value({ type: 'neoankiReadingRememberDeck', deckID: '' }, page(15));
  assert.equal((await value({ type: 'neoankiReadingDecks' }, page(15))).lastDeck, '', 'Unassigned is remembered too.');
  assert.equal((await value({ type: 'neoankiReadingDecks' }, page(14))).lastDeck, DECK, 'English keeps its own deck.');
  for (const deckID of ['Browser vocabulary', undefined, 42, `${DECK}x`]) {
    assert.equal((await send({ type: 'neoankiReadingRememberDeck', deckID }, page(14))).error, 'Choose a deck from the list.');
  }
  assert.equal((await local.get('card-set-deck:en'))['card-set-deck:en'], DECK);
});

test('judgments go out as batches whose keys derive from the operation\'s, in the mode\'s language; Undo goes newest first', async () => {
  await start(16, 'https://example.org/judge', 'en');
  const sent = requests.length;
  const receipt = await value({ type: 'neoankiReadingBatch', key: 'rest', entries: [
    { term: { expression: 'pathway', language: 'fr' }, judgment: 'known' },
    { term: { expression: 'evergreen', lemma: 'evergreen\uD800' }, judgment: 'ignored' }] }, page(16));
  assert.equal(receipt.batchIds.length, 1, 'Known and ignored words of one Mark the rest go in one batch, so one Undo restores both.');
  assert.equal(receipt.recorded, 2);
  const [posted] = since(requests, sent);
  assert.equal(posted.headers['Idempotency-Key'], 'rest:0');
  assert.deepEqual(posted.body.entries, [{ term: { language: 'en', expression: 'pathway' }, judgment: 'known' },
    { term: { language: 'en', expression: 'evergreen', lemma: 'evergreen�' }, judgment: 'ignored' }]);
  await value({ type: 'neoankiReadingBatch', key: 'rest', entries: [{ term: { expression: 'pathway' }, judgment: 'known' }] }, page(16));
  assert.equal(requests.at(-1).headers['Idempotency-Key'], 'rest:0', 'A retry replays the same batch.');
  assert.equal((await send({ type: 'neoankiReadingBatch', key: 'k', entries: [{ term: { expression: 'x' }, judgment: 'mastered' }] }, page(16))).error,
    'Unknown vocabulary judgment.');
  assert.equal((await send({ type: 'neoankiReadingBatch', entries: [{ term: { expression: 'x' }, judgment: 'known' }] }, page(16))).error,
    'Missing batch key.');
  const undone = requests.length;
  assert.deepEqual(await value({ type: 'neoankiReadingUndoBatches', batchIds: [...receipt.batchIds, 'later'], key: 'undo' }, page(16)), { recorded: 2 });
  assert.deepEqual(since(requests, undone).map(request => [request.path, request.headers['Idempotency-Key']]), [
    ['/v1/known-words/judgment-batches/later/undo', 'undo:1'], [`/v1/known-words/judgment-batches/${receipt.batchIds[0]}/undo`, 'undo:0']]);
});

test('a mined sentence is saved once per key, sourced from the tab, never from the page\'s own claims', async () => {
  await start(17, 'https://example.org/novel', 'en', 'uk', 'A novel');
  const sent = requests.length;
  const draft = { term: { expression: 'subtlety' }, meaning: 'a fine distinction', sentence: 'The novel revealed a subtlety she had missed.',
    occurrence: 0, deckID: DECK, usePageSource: true, quote: { prefix: '', suffix: ' Then she left.' }, dictionarySources: [] };
  assert.deepEqual(await value({ type: 'neoankiReadingCreate', draft, key: 'set-1' }, page(17)), { itemId: 'item', cardIds: ['a', 'b'] });
  const [saved] = since(requests, sent);
  assert.equal(saved.path, '/v1/vocabulary-sets');
  assert.equal(saved.headers['Idempotency-Key'], 'set-1');
  assert.deepEqual(saved.body.term, { expression: 'subtlety', language: 'en' });
  assert.equal(saved.body.meaningLanguage, 'uk');
  assert.equal(saved.body.source, 'A novel\nhttps://example.org/novel');
  assert.deepEqual(saved.body.itemSource.locator, { kind: 'textQuote', prefix: '', exact: draft.sentence, suffix: ' Then she left.' });
});

test('a video phrase\'s frame and audio upload as raw bytes with keys from the set\'s, and attach to the set', async () => {
  await start(18, 'https://www.youtube.com/watch?v=abc', 'es', 'en', 'Una clase - YouTube');
  const draft = { term: { expression: 'tal' }, meaning: 'such', sentence: 'Hola, ¿qué tal?', usePageSource: true,
    video: { videoId: 'abc', title: 'Una clase', text: 'Hola, ¿qué tal?', start: 41.9 }, dictionarySources: [] };
  const media = { screenshot: { data: btoa('\xff\xd8jpeg'), type: 'image/jpeg', crop: [10.4, 20.6, 640, 360] },
    audio: { data: btoa('\x1aE\xdf\xa3webm'), type: 'audio/webm' } };
  let sent = requests.length;
  await value({ type: 'neoankiReadingCreate', draft, key: 'set-2', media }, page(18));
  const [screenshot, audio, set] = since(requests, sent).filter(request => request.method === 'POST');
  assert.deepEqual([screenshot.path, screenshot.headers['Idempotency-Key'], screenshot.headers['Content-Type'], screenshot.headers['NeoAnki-Media-Kind'],
    screenshot.headers['NeoAnki-Media-Capture'], screenshot.headers['NeoAnki-Media-Crop']],
  ['/v1/media', 'set-2:screenshot', 'image/jpeg', 'image', 'browser', '10,21,640,360']);
  assert.deepEqual([...screenshot.body], [0xff, 0xd8, ...Buffer.from('jpeg')]);
  assert.deepEqual([audio.headers['Idempotency-Key'], audio.headers['Content-Type'], audio.headers['NeoAnki-Media-Kind'], audio.headers['NeoAnki-Media-Crop']],
    ['set-2:audio', 'audio/webm', 'audio', undefined]);
  assert.deepEqual([...audio.body], [0x1a, 0x45, 0xdf, 0xa3, ...Buffer.from('webm')]);
  assert.deepEqual([set.body.screenshot, set.body.audio], [{ reservationId: 'reserved-image', sha256: 'hash', fileExtension: 'webm' },
    { reservationId: 'reserved-audio', sha256: 'hash', fileExtension: 'webm' }]);
  assert.deepEqual(set.body.itemSource, { title: 'Una clase', url: 'https://www.youtube.com/watch?v=abc', excerpt: 'Hola, ¿qué tal?',
    locator: { kind: 'timestamp', seconds: 41 } });
  // Unknown types and bad crops are left out; a refused upload saves the set with a notice.
  sent = requests.length;
  await value({ type: 'neoankiReadingCreate', draft, key: 'set-3', media: { screenshot: { data: 'AA==', type: 'image/gif' },
    audio: { data: 'AA==', type: 'audio/webm', crop: [1, 2, 3] } } }, page(18));
  assert.deepEqual(since(requests, sent).filter(request => request.method === 'POST').map(request => [request.path, request.headers['NeoAnki-Media-Crop']]),
    [['/v1/media', undefined], ['/v1/vocabulary-sets', undefined]]);
  const upload = routes['POST /v1/media'];
  try {
    for (const [status, notice] of [[403, 'Saved without screenshot and audio: reconnect in Settings to add them.'],
      [422, 'Saved without screenshot and audio: NeoAnki2 couldn\'t use this capture.']]) {
      routes['POST /v1/media'] = () => Response.json({ detail: 'No.' }, { status });
      const saved = await value({ type: 'neoankiReadingCreate', draft, key: `set-${status}`, media }, page(18));
      assert.equal(saved.notice, notice);
      assert.equal(requests.at(-1).path, '/v1/vocabulary-sets');
      assert.equal(requests.at(-1).body.screenshot, undefined);
    }
  } finally { routes['POST /v1/media'] = upload; }
  capabilitiesByPort.set(9302, ALL.filter(value => value !== 'media.browser-captures'));
  await setConfig({ port: 9302 });
  try {
    sent = requests.length;
    const saved = await value({ type: 'neoankiReadingCreate', draft, key: 'set-old', media }, page(18));
    assert.equal(saved.notice, 'Saved without screenshot and audio: update NeoAnki2 to add them.');
    assert.ok(!since(requests, sent).some(request => request.path === '/v1/media'));
  } finally { await setConfig({ port: 8766 }); }
});

test('the screenshot fallback captures the tab only while it is the sender\'s, active in its window', async () => {
  await start(31, 'https://www.youtube.com/watch?v=abc', 'es', 'en');
  const tab = Object.assign(tabs.get(31), { active: true, windowId: 3 });
  const capture = () => value({ type: 'neoankiReadingCaptureTab' }, page(31));
  try {
    let calls = browser.length;
    assert.equal(await capture(), 'data:image/jpeg;base64,AAAA');
    assert.deepEqual(since(browser, calls), [['captureVisibleTab', 3, { format: 'jpeg', quality: 92 }]]);
    assert.equal(onActivated.listeners.length, 0, 'The activation watch ends with the capture.');
    tab.active = false;
    calls = browser.length;
    assert.equal(await capture(), null, 'Another tab is showing: no capture at all.');
    assert.deepEqual(since(browser, calls), []);
    tab.active = true;
    // The viewer switches away and back while Chrome captures: the pixels may be the other tab's.
    capturing = () => { for (const listener of [...onActivated.listeners]) listener({ tabId: 32, windowId: 3 }); };
    assert.equal(await capture(), null);
    capturing = () => { for (const listener of [...onActivated.listeners]) listener({ tabId: 40, windowId: 9 }); };
    assert.equal(await capture(), 'data:image/jpeg;base64,AAAA', 'Another window\'s activation changes nothing here.');
    capturing = () => { tab.windowId = 4; };
    assert.equal(await capture(), null, 'A tab dragged to another window mid-capture isn\'t what was captured.');
    assert.equal(onActivated.listeners.length, 0);
  } finally { capturing = () => {}; }
});

// The player's data and caption requests as YouTube serves them: a plain request for a track's
// captions is answered with nothing when `proof` is set (or with `direct`'s body for the track); the
// player's own request carries a proof token, and YouTube clears its resource timings, so the worker
// observes requests as they happen. Bodies are keyed `lang:kind`, plus `:name` for a named variant.
// A `stalls` key never answers until aborted; the player never asks for an `ignores` key, nor for
// recognized captions beside human ones when `requestsAsr` is false. `prior` is the viewer's
// caption choice, whose request the player already made. Waits are the page function's, made short.
function youtubePage({ videoId = 'abc', title = 'Una clase', live = false, tracks, captions = {}, direct = {}, proof = false,
  stalls = [], ignores = [], requestsAsr = true, tracklist = false, prior, loadedModules = [], delay = 20,
  waits = { readMs: 100, playerMs: 300 } } = {}) {
  const observers = new Set(), seen = [], fetched = [], log = [];
  const absolute = path => new URL(path, 'https://www.youtube.com').href;
  const keyOf = url => {
    const params = new URL(url).searchParams;
    return `${params.get('lang')}:${params.get('kind') === 'asr' ? 'asr' : 'human'}${params.get('name') ? `:${params.get('name')}` : ''}`;
  };
  const time = url => { seen.push(url); for (const observer of observers) observer.callback({ getEntries: () => [{ name: url }] }); };
  const pageFetch = async (url, options) => {
    fetched.push([url, options.credentials]);
    time(url);
    const key = keyOf(url), pot = new URL(url).searchParams.get('pot');
    log.push(`fetch ${key}`);
    if (stalls.includes(key)) {
      return new Promise((_, reject) => options.signal?.addEventListener('abort', () => {
        log.push(`abort ${key}`);
        reject(new DOMException('The operation was aborted.', 'AbortError'));
      }));
    }
    const body = !pot && key in direct ? direct[key] : proof && !pot ? '' : captions[key] ?? '';
    return new Response(body);
  };
  const recognized = track => track.kind === 'asr';
  const entryOf = track => ({ languageCode: track.languageCode, kind: track.kind || '', vss_id: track.vssId,
    name: track.name?.simpleText ?? null });
  const trackFor = value => tracks.find(track => value.vss_id ? track.vssId === value.vss_id
    : track.languageCode === value.languageCode && recognized(track) === (value.kind === 'asr'));
  const proofURL = track => `${absolute(track.baseUrl)}&pot=proof`;
  if (prior) seen.push(proofURL(trackFor(prior)));
  const player = {
    getPlayerResponse: () => ({ videoDetails: { videoId, title, isLive: live },
      captions: { playerCaptionsTracklistRenderer: { captionTracks: tracks } } }),
    loaded: new Set(loadedModules),
    loadModule(name) { this.loaded.add(name); },
    unloadModule(name) { this.loaded.delete(name); },
    getOptions() { return [...this.loaded]; },
    current: prior,
    getOption(module, option) {
      if (option === 'track') return this.current;
      if (option === 'tracklist') return tracklist && this.loaded.has('captions') ? tracks.map(entryOf) : [];
    },
    options: [],
    setOption(module, option, value) {
      this.options.push(value);
      this.current = value;
      // The player asks for the track it turned on, with its proof token, after the worker first looks.
      const track = value.languageCode && trackFor(value);
      if (!track || ignores.includes(keyOf(absolute(track.baseUrl)))) return;
      if (recognized(track) && !requestsAsr && tracks.some(other => !recognized(other))) return;
      setTimeout(() => pageFetch(proofURL(track), {}), delay);
    },
  };
  const globals = {
    document: { getElementById: id => id === 'movie_player' ? player : null },
    location: { origin: 'https://www.youtube.com' },
    PerformanceObserver: class {
      constructor(callback) { this.callback = callback; }
      observe({ buffered }) { observers.add(this); if (buffered) for (const name of seen) this.callback({ getEntries: () => [{ name }] }); }
      disconnect() { observers.delete(this); }
    },
    fetch: pageFetch,
  };
  // Runs a worker function in the page's world (MAIN), with the page's globals and short waits.
  const run = async details => {
    assert.equal(details.world, 'MAIN');
    assert.deepEqual(details.target.frameIds, [0]);
    const args = [...(details.args || [])];
    if (args.length) args[2] = { ...args[2], ...waits };
    const saved = Object.fromEntries(Object.keys(globals).map(key => [key, Object.getOwnPropertyDescriptor(globalThis, key)]));
    for (const [key, value] of Object.entries(globals)) Object.defineProperty(globalThis, key, { value, configurable: true, writable: true });
    try { return [{ result: await details.func(...args) }]; }
    finally {
      for (const [key, descriptor] of Object.entries(saved)) {
        if (descriptor) Object.defineProperty(globalThis, key, descriptor); else delete globalThis[key];
      }
    }
  };
  return { run, player, fetched, log };
}
const json3 = text => JSON.stringify({ events: [{ tStartMs: 500, dDurationMs: 2000, segs: [{ utf8: text }] }] });

test('a video\'s captions in the learning language go to the app raw, human captions first', async () => {
  await start(19, 'https://www.youtube.com/watch?v=abc', 'es', 'en');
  const youtube = youtubePage({ tracks: [
    { baseUrl: '/api/timedtext?v=abc&lang=es&kind=asr', languageCode: 'es', kind: 'asr', name: { runs: [{ text: 'Español' }, { text: ' (auto)' }] } },
    { baseUrl: '/api/timedtext?v=abc&lang=en', languageCode: 'en', name: { simpleText: 'English' } },
    { baseUrl: '/api/timedtext?v=abc&lang=es-419', languageCode: 'es-419', name: { simpleText: 'Español (Latinoamérica)' } }],
  captions: { 'es-419:human': json3('Hola.'), 'es:asr': json3('hola') } });
  pageScript = youtube.run;
  const sent = requests.length;
  const transcript = await value({ type: 'neoankiReadingCaptions' }, page(19));
  assert.deepEqual(transcript, { videoId: 'abc', title: 'Una clase', track: 'captions', phrases: [{ text: 'Hola.', start: 1, end: 2 }] });
  const [posted] = since(requests, sent).filter(request => request.path === '/v1/reading/transcripts');
  assert.deepEqual(posted.body, { language: 'es', tracks: [
    { language: 'es-419', kind: 'captions', name: 'Español (Latinoamérica)', body: json3('Hola.') },
    { language: 'es', kind: 'recognized', name: 'Español (auto)', body: json3('hola') }] });
  assert.deepEqual(youtube.fetched, [['https://www.youtube.com/api/timedtext?v=abc&lang=es-419&fmt=json3', 'include'],
    ['https://www.youtube.com/api/timedtext?v=abc&lang=es&kind=asr&fmt=json3', 'include']], 'Captions are read as the page reads them.');
  assert.deepEqual(youtube.player.options, [], 'Captions that come at once leave the player alone.');
});

const transcriptTracks = sent => since(requests, sent).filter(request => request.path === '/v1/reading/transcripts')
  .map(request => request.body.tracks.map(track => [track.kind, track.name ?? '', track.body]))[0];
const englishTracks = [
  { baseUrl: '/api/timedtext?v=abc&lang=en', languageCode: 'en', name: { simpleText: 'English' }, vssId: '.en' },
  { baseUrl: '/api/timedtext?v=abc&lang=en&kind=asr', languageCode: 'en', kind: 'asr', name: { simpleText: 'English (auto)' }, vssId: 'a.en' }];
const englishCaptions = { 'en:human': json3('The novel revealed a subtlety.'), 'en:asr': json3('the novel revealed a subtlety') };

test('captions YouTube shares only with its player come from the player\'s own request, track by track in rank', async () => {
  await start(20, 'https://www.youtube.com/watch?v=abc', 'en', 'en');
  // The player never asks for the human track, so the recognized one is turned on next.
  const youtube = youtubePage({ proof: true, tracks: englishTracks, captions: englishCaptions, ignores: ['en:human'] });
  pageScript = youtube.run;
  const sent = requests.length;
  await value({ type: 'neoankiReadingCaptions' }, page(20));
  assert.deepEqual(transcriptTracks(sent), [['recognized', 'English (auto)', json3('the novel revealed a subtlety')]],
    'The recognized track\'s body comes from the player\'s request for it, not another\'s.');
  assert.deepEqual(youtube.player.options, [{ languageCode: 'en' }, { languageCode: 'en', kind: 'asr' }, {}],
    'The player turns each track on in turn, then the viewer\'s choice (none) back.');
  assert.ok(!youtube.player.loaded.has('captions'), 'The captions module isn\'t left loaded when it wasn\'t before.');
});

test('a usable human body from the player returns at once, without waiting on recognized captions', async () => {
  await start(41, 'https://www.youtube.com/watch?v=abc', 'en', 'en');
  // YouTube doesn't request recognized captions beside human ones: polling for them waits out the cap.
  const youtube = youtubePage({ proof: true, requestsAsr: false, tracks: englishTracks, captions: englishCaptions,
    waits: { readMs: 100, playerMs: 1000 } });
  pageScript = youtube.run;
  const sent = requests.length, began = performance.now();
  await value({ type: 'neoankiReadingCaptions' }, page(41));
  assert.ok(performance.now() - began < 500, `No wait for the optional track (${Math.round(performance.now() - began)} ms).`);
  assert.deepEqual(transcriptTracks(sent), [['captions', 'English', json3('The novel revealed a subtlety.')]]);
  assert.deepEqual(youtube.player.options, [{ languageCode: 'en' }, {}]);
});

test('a usable recognized body read directly still lets the player fetch the missing preferred human track', async () => {
  await start(42, 'https://www.youtube.com/watch?v=abc', 'en', 'en');
  const youtube = youtubePage({ tracks: englishTracks, captions: englishCaptions, direct: { 'en:human': '' } });
  pageScript = youtube.run;
  const sent = requests.length;
  await value({ type: 'neoankiReadingCaptions' }, page(42));
  assert.deepEqual(transcriptTracks(sent), [['captions', 'English', json3('The novel revealed a subtlety.')],
    ['recognized', 'English (auto)', json3('the novel revealed a subtlety')]]);
  assert.deepEqual(youtube.player.options, [{ languageCode: 'en' }, {}], 'Only the track ranked above the usable one is asked for.');
});

test('a malformed or empty body counts as missing, and doesn\'t keep the player from the track', async () => {
  await start(43, 'https://www.youtube.com/watch?v=abc', 'en', 'en');
  const youtube = youtubePage({ tracks: englishTracks, captions: { 'en:human': json3('Proper.') },
    direct: { 'en:human': '{"events": [', 'en:asr': '{"events": []}' } });
  pageScript = youtube.run;
  const sent = requests.length;
  await value({ type: 'neoankiReadingCaptions' }, page(43));
  assert.deepEqual(transcriptTracks(sent), [['captions', 'English', json3('Proper.')]], 'Unusable bodies never reach the app.');
});

test('a stalled caption request is aborted at its deadline, reads run together, and another track wins', { timeout: 5000 }, async () => {
  await start(44, 'https://www.youtube.com/watch?v=abc', 'en', 'en');
  let youtube = youtubePage({ tracks: englishTracks, captions: englishCaptions, stalls: ['en:human'] });
  pageScript = youtube.run;
  const sent = requests.length;
  await value({ type: 'neoankiReadingCaptions' }, page(44));
  assert.deepEqual(transcriptTracks(sent), [['recognized', 'English (auto)', json3('the novel revealed a subtlety')]]);
  youtube = youtubePage({ tracks: englishTracks, stalls: ['en:human', 'en:asr'] });
  youtube.player.setOption = undefined;
  pageScript = youtube.run;
  assert.equal((await send({ type: 'neoankiReadingCaptions' }, page(44))).status, 503);
  assert.deepEqual(youtube.log, ['fetch en:human', 'fetch en:asr', 'abort en:human', 'abort en:asr'], 'Both reads start before either ends.');
});

test('same-language variants are told apart, and the viewer\'s caption choice is put back', async () => {
  await start(45, 'https://www.youtube.com/watch?v=abc', 'en', 'en');
  const variants = [
    { baseUrl: '/api/timedtext?v=abc&lang=en&name=US', languageCode: 'en', name: { simpleText: 'English (US)' }, vssId: '.en.US' },
    { baseUrl: '/api/timedtext?v=abc&lang=en&name=UK', languageCode: 'en', name: { simpleText: 'English (UK)' }, vssId: '.en.UK' }];
  const captions = { 'en:human:US': json3('Color.'), 'en:human:UK': json3('Colour.') };
  const entry = track => ({ languageCode: 'en', kind: '', vss_id: track.vssId, name: track.name.simpleText });
  // The viewer watches with the UK track on: its request is already in the timings.
  let youtube = youtubePage({ proof: true, tracks: variants, captions, tracklist: true, prior: entry(variants[1]), loadedModules: ['captions'] });
  pageScript = youtube.run;
  let sent = requests.length;
  await value({ type: 'neoankiReadingCaptions' }, page(45));
  assert.deepEqual(transcriptTracks(sent), [['captions', 'English (US)', json3('Color.')]], 'The US track gets its own body, not the UK request.');
  assert.deepEqual(youtube.player.options, [entry(variants[0]), entry(variants[1])], 'The player\'s own entry is turned on, then the viewer\'s back.');
  assert.ok(youtube.player.loaded.has('captions'), 'A module the viewer had loaded stays loaded.');
  // The player never asks for the US track: the UK one gets the UK body.
  youtube = youtubePage({ proof: true, tracks: variants, captions, tracklist: true, prior: entry(variants[1]),
    loadedModules: ['captions'], ignores: ['en:human:US'] });
  pageScript = youtube.run;
  sent = requests.length;
  await value({ type: 'neoankiReadingCaptions' }, page(45));
  assert.deepEqual(transcriptTracks(sent), [['captions', 'English (UK)', json3('Colour.')]]);
});

test('a video without usable captions says why, and asks again later while the player isn\'t ready', async () => {
  await start(21, 'https://www.youtube.com/watch?v=abc', 'es', 'en');
  const reply = async () => send({ type: 'neoankiReadingCaptions' }, page(21));
  pageScript = async () => [{ result: null }];
  assert.deepEqual(await reply(), { error: 'Waiting for the video player…', status: 503 });
  pageScript = youtubePage({ live: true, tracks: [] }).run;
  assert.equal((await reply()).error, 'Subtitles for live streams are not available yet.');
  pageScript = youtubePage({ tracks: [{ baseUrl: '/api/timedtext?v=abc&lang=en', languageCode: 'en' }] }).run;
  assert.deepEqual(await reply(), { error: 'This video has no captions in Spanish.', status: undefined });
  // Every track empty and no player to ask: YouTube hasn't shared them yet.
  const youtube = youtubePage({ tracks: [{ baseUrl: '/api/timedtext?v=abc&lang=es', languageCode: 'es' }] });
  youtube.player.setOption = undefined;
  pageScript = youtube.run;
  const sent = requests.length;
  assert.deepEqual(await reply(), { error: 'YouTube hasn\'t shared the captions yet. Play the video for a moment.', status: 503 });
  assert.ok(!since(requests, sent).some(request => request.path === '/v1/reading/transcripts'));
  capabilitiesByPort.set(9303, ALL.filter(value => value !== 'video.mining'));
  await setConfig({ port: 9303 });
  try { assert.equal((await reply()).error, VIDEO_UPDATE); } finally { await setConfig({ port: 8766 }); }
});

test('a tab that navigates keeps Reading Mode on its origin, and loses it elsewhere or when closed', async () => {
  await start(22, 'https://example.org/one');
  const [updated] = onUpdated.listeners;
  let calls = browser.length;
  updated(22, { status: 'loading' }, { url: 'https://example.org/two' });
  await settle();
  assert.equal(browser.length, calls, 'Only a finished load counts.');
  updated(22, { status: 'complete' }, { url: 'https://example.org/two' });
  await settle();
  assert.deepEqual(since(browser, calls).map(([name]) => name), ['insertCSS', 'executeScript', 'sendMessage'], 'The next page reads on.');
  injectionFails = true;
  try {
    updated(22, { status: 'complete' }, { url: 'https://example.org/three' });
    await settle();
  } finally { injectionFails = false; }
  assert.equal(await value({ type: 'neoankiReadingStatus', tabId: 22 }), null, 'A page Reading Mode can\'t enter stops it.');
  await start(22, 'https://example.org/one');
  updated(22, { status: 'complete' }, { url: 'https://elsewhere.example/' });
  await settle();
  assert.equal(await value({ type: 'neoankiReadingStatus', tabId: 22 }), null, 'Another origin stops it.');
  calls = browser.length;
  updated(23, { status: 'complete' }, { url: 'https://example.org/' });
  await settle();
  assert.equal(browser.length, calls, 'A tab without Reading Mode is left alone.');
  await start(24, 'https://example.org/closing');
  onRemoved.listeners[0](24);
  await settle();
  assert.equal(await value({ type: 'neoankiReadingStatus', tabId: 24 }), null);
});

test('an update removes what earlier versions stored, and keeps the connection and deck memory', async () => {
  await local.set({ draft: {}, lastDeck: 'x', readingLanguages: {}, 'known-words-snapshot:en': [], 'creator-pending:1': {}, 'card-set-deck:uk': DECK });
  onInstalled.listeners[0]();
  await settle();
  const kept = Object.keys(await local.get(null)).sort();
  assert.ok(kept.includes('config') && kept.includes('card-set-deck:uk') && kept.includes('card-set-deck:en'));
  assert.ok(!kept.some(key => ['draft', 'lastDeck', 'readingLanguages'].includes(key) || key.startsWith('known-words-snapshot:')
    || key.startsWith('creator-pending:')), kept.join(', '));
});
