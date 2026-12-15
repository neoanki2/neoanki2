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
  'GET /v1/clients/current': () => ({ scopes: ['library.read', 'items.write', 'vocabulary.read', 'media.write'] }),
};
const apiFetch = async (url, request) => {
  const parsed = new URL(url);
  const body = typeof request.body === 'string' ? JSON.parse(request.body) : request.body;
  const entry = { port: Number(parsed.port), method: request.method, path: parsed.pathname + parsed.search, headers: request.headers, body,
    text: typeof request.body === 'string' ? request.body : undefined };
  requests.push(entry);
  const route = routes[`${request.method} ${parsed.pathname}`] ?? (parsed.pathname.endsWith('/undo') ? () => ({ recorded: 1 }) : undefined);
  const value = route ? await route(entry) : undefined;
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

// The save statuses the worker pushed to a tab's page for the card set `key`.
const statusesFor = key => browser.filter(([name, , message]) => name === 'sendMessage' && message?.type === 'neoankiReadingSaveStatus'
  && message.key === key).map(([, tabId, message, options]) => ({ tabId, frameId: options?.frameId, ...message }));
// The card set's last status once it is no longer saving.
async function finished(key) {
  for (let tries = 0; tries < 500; tries++) {
    const last = statusesFor(key).at(-1);
    if (last && last.state !== 'saving') return last;
    await new Promise(resolve => setTimeout(resolve, 1));
  }
  assert.fail(`${key} is still saving.`);
}
const enqueue = (message, sender) => value({ type: 'neoankiReadingEnqueueCreate', ...message }, sender);
// Sentence mining: the page hands the card set over, and hears how saving it went.
async function mine(message, sender) {
  assert.deepEqual(await enqueue(message, sender), { accepted: true });
  return finished(message.key);
}
const job = async key => (await session.get(`pending-set:${key}`))[`pending-set:${key}`];
// A route answered only when the test says so.
function deferred() {
  let release;
  const promise = new Promise(resolve => { release = resolve; });
  return { promise, release };
}
const videoDraft = { term: { expression: 'tal' }, meaning: 'such', sentence: 'Hola, ¿qué tal?', usePageSource: true,
  video: { videoId: 'abc', title: 'Una clase', text: 'Hola, ¿qué tal?', start: 41.9 }, dictionarySources: [] };
const bothMedia = { screenshot: { data: btoa('\xff\xd8jpeg'), type: 'image/jpeg', crop: [10.4, 20.6, 640, 360] },
  audio: { data: btoa('\x1aE\xdf\xa3webm'), type: 'audio/webm' } };
const posts = start => since(requests, start).filter(request => request.method === 'POST');
// Runs `body` with the app's route `name` replaced by `replace(original)`.
async function withRoute(name, replace, body) {
  const original = routes[name];
  routes[name] = replace(original);
  try { return await body(); } finally { routes[name] = original; }
}

test('a mined sentence is accepted at once, saved once per key in the background, sourced from the tab, never from the page\'s own claims', async () => {
  await start(17, 'https://example.org/novel', 'en', 'uk', 'A novel');
  const sent = requests.length;
  const draft = { term: { expression: 'subtlety' }, meaning: 'a fine distinction', sentence: 'The novel revealed a subtlety she had missed.',
    occurrence: 0, deckID: DECK, usePageSource: true, quote: { prefix: '', suffix: ' Then she left.' }, dictionarySources: [] };
  const held = deferred();
  await withRoute('POST /v1/vocabulary-sets', () => async () => { await held.promise; return { itemId: 'item', cardIds: ['a', 'b'] }; }, async () => {
    assert.deepEqual(await enqueue({ draft, key: 'set-1' }, page(17)), { accepted: true }, 'The page hears back before the card set is saved.');
    assert.ok((await job('set-1')), 'The card set waits in session storage until it is saved.');
    assert.deepEqual(statusesFor('set-1').map(status => status.state), ['saving']);
    held.release();
    assert.deepEqual(await finished('set-1'), { tabId: 17, frameId: 0, type: 'neoankiReadingSaveStatus', key: 'set-1', state: 'saved',
      message: 'Sentence mined: its cards are in NeoAnki2.' });
  });
  assert.equal(await job('set-1'), undefined, 'A saved card set no longer waits.');
  const [saved] = since(requests, sent);
  assert.equal(saved.path, '/v1/vocabulary-sets');
  assert.equal(saved.headers['Idempotency-Key'], 'set-1');
  assert.deepEqual(saved.body.term, { expression: 'subtlety', language: 'en' });
  assert.equal(saved.body.meaningLanguage, 'uk');
  assert.equal(saved.body.source, 'A novel\nhttps://example.org/novel');
  assert.deepEqual(saved.body.itemSource.locator, { kind: 'textQuote', prefix: '', exact: draft.sentence, suffix: ' Then she left.' });
  assert.equal((await send({ type: 'neoankiReadingEnqueueCreate', key: 'never-enqueued' }, page(17))).error,
    'This card set is no longer waiting to be saved. Mine the sentence again.', 'A retry without its card set says so.');
});

test('a video phrase\'s frame and audio upload as raw bytes with keys from the set\'s, and attach to the set', async () => {
  await start(18, 'https://www.youtube.com/watch?v=abc', 'es', 'en', 'Una clase - YouTube');
  let sent = requests.length;
  const status = await mine({ draft: videoDraft, key: 'set-2', media: bothMedia }, page(18));
  assert.equal(status.message, 'Sentence mined with its screenshot and audio: its cards are in NeoAnki2.');
  const [screenshot, audio, set] = posts(sent);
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
  await mine({ draft: videoDraft, key: 'set-3', media: { screenshot: { data: 'AA==', type: 'image/gif' },
    audio: { data: 'AA==', type: 'audio/webm', crop: [1, 2, 3] } } }, page(18));
  assert.deepEqual(posts(sent).map(request => [request.path, request.headers['NeoAnki-Media-Crop']]),
    [['/v1/media', undefined], ['/v1/vocabulary-sets', undefined]]);
  for (const [status, notice] of [[403, 'Saved without screenshot and audio: reconnect in Settings to add them.'],
    [422, 'Saved without screenshot and audio: NeoAnki2 couldn\'t use this capture.']]) {
    await withRoute('POST /v1/media', () => () => Response.json({ detail: 'No.' }, { status }), async () => {
      const saved = await mine({ draft: videoDraft, key: `set-${status}`, media: bothMedia }, page(18));
      assert.deepEqual([saved.state, saved.message], ['saved', notice]);
      assert.equal(requests.at(-1).path, '/v1/vocabulary-sets');
      assert.equal(requests.at(-1).body.screenshot, undefined);
    });
  }
  // The page's own capture problem is the notice when the app took what there was.
  const partial = await mine({ draft: videoDraft, key: 'set-partial', media: { audio: bothMedia.audio },
    problem: 'Saved without a screenshot: this video doesn\'t allow it.' }, page(18));
  assert.equal(partial.message, 'Saved without a screenshot: this video doesn\'t allow it.');
  capabilitiesByPort.set(9302, ALL.filter(value => value !== 'media.browser-captures'));
  await setConfig({ port: 9302 });
  try {
    sent = requests.length;
    const saved = await mine({ draft: videoDraft, key: 'set-old', media: bothMedia }, page(18));
    assert.equal(saved.message, 'Saved without screenshot and audio: update NeoAnki2 to add them.');
    assert.ok(!since(requests, sent).some(request => request.path === '/v1/media'));
  } finally { await setConfig({ port: 8766 }); }
});

test('the frame and the audio upload independently: a refused one doesn\'t cost the other', async () => {
  await start(41, 'https://www.youtube.com/watch?v=abc', 'es', 'en', 'Una clase - YouTube');
  for (const [refused, kept, notice] of [['audio', 'screenshot', 'Saved without audio: NeoAnki2 couldn\'t use it.'],
    ['image', 'audio', 'Saved without a screenshot: NeoAnki2 couldn\'t use it.']]) {
    await withRoute('POST /v1/media', upload => entry => entry.headers['NeoAnki-Media-Kind'] === refused
      ? Response.json({ detail: 'No.' }, { status: 422 }) : upload(entry), async () => {
      const sent = requests.length;
      const saved = await mine({ draft: videoDraft, key: `independent-${refused}`, media: bothMedia }, page(41));
      assert.deepEqual([saved.state, saved.message], ['saved', notice]);
      assert.equal(posts(sent).filter(request => request.path === '/v1/media').length, 2, 'Both were tried.');
      const set = requests.at(-1);
      assert.equal(set.path, '/v1/vocabulary-sets');
      assert.ok(set.body[kept]?.reservationId, `The ${kept} is kept.`);
      assert.equal(set.body[refused === 'image' ? 'screenshot' : 'audio'], undefined);
    });
  }
  // 403 on one of them names Settings.
  await withRoute('POST /v1/media', upload => entry => entry.headers['NeoAnki-Media-Kind'] === 'audio'
    ? Response.json({}, { status: 403 }) : upload(entry), async () => {
    assert.equal((await mine({ draft: videoDraft, key: 'independent-403', media: bothMedia }, page(41))).message,
      'Saved without audio: reconnect in Settings to add it.');
  });
});

test('a connection failure keeps the card set for Retry, which sends the same body under the same key', async () => {
  await start(42, 'https://www.youtube.com/watch?v=abc', 'es', 'en', 'Una clase - YouTube');
  let sent = requests.length;
  const failed = await withRoute('POST /v1/media', upload => entry => {
    if (entry.headers['NeoAnki-Media-Kind'] === 'audio') throw new TypeError('Failed to fetch');
    return upload(entry);
  }, () => mine({ draft: videoDraft, key: 'offline', media: bothMedia }, page(42)));
  assert.equal(failed.state, 'failed');
  assert.equal(failed.retryable, true);
  assert.match(failed.message, /^Couldn't save the cards: Could not reach NeoAnki2/);
  assert.ok(!since(requests, sent).some(request => request.path === '/v1/vocabulary-sets'), 'Nothing is saved without its media.');
  assert.equal((await job('offline')).state, 'failed');
  // Retry: the stored card set, not whatever the page sends now; the frame already uploaded stays.
  sent = requests.length;
  const saved = await mine({ draft: { ...videoDraft, meaning: 'changed' }, key: 'offline', media: bothMedia }, page(42));
  assert.equal(saved.state, 'saved');
  const retried = posts(sent);
  assert.deepEqual(retried.map(request => [request.path, request.headers['Idempotency-Key']]),
    [['/v1/media', 'offline:audio'], ['/v1/vocabulary-sets', 'offline']]);
  assert.equal(retried[1].body.meaning, 'such');
  assert.ok(retried[1].body.screenshot && retried[1].body.audio);
  // A failed create sends byte-identical JSON on Retry.
  sent = requests.length;
  const offline = await withRoute('POST /v1/vocabulary-sets', () => () => { throw new TypeError('Failed to fetch'); },
    () => mine({ draft: videoDraft, key: 'offline-create', media: bothMedia }, page(42)));
  assert.deepEqual([offline.state, offline.retryable], ['failed', true]);
  assert.equal((await mine({ key: 'offline-create' }, page(42))).state, 'saved', 'Retry needs only the key.');
  const creates = since(requests, sent).filter(request => request.path === '/v1/vocabulary-sets');
  assert.equal(creates.length, 2);
  assert.equal(creates[1].text, creates[0].text, 'The same JSON, byte for byte.');
  assert.deepEqual(creates.map(request => request.headers['Idempotency-Key']), ['offline-create', 'offline-create']);
  assert.equal(since(requests, sent).filter(request => request.path === '/v1/media').length, 2, 'Uploaded media isn\'t uploaded again.');
});

test('a key the app already used for another card set fails without Retry, and is not saved twice', async () => {
  await start(43, 'https://example.org/novel', 'en', 'en');
  const draft = { term: { expression: 'subtlety' }, meaning: 'x', sentence: 'A subtlety.', usePageSource: true, dictionarySources: [] };
  const sent = requests.length;
  const failed = await withRoute('POST /v1/vocabulary-sets', () => () => Response.json({ detail: 'This Idempotency-Key was used with a different request.' },
    { status: 409 }), () => mine({ draft, key: 'reused' }, page(43)));
  assert.deepEqual([failed.state, failed.retryable, failed.message], ['failed', false,
    'Couldn\'t save the cards: This Idempotency-Key was used with a different request.']);
  assert.equal(since(requests, sent).length, 1);
  assert.equal(await job('reused'), undefined, 'Nothing is kept for a Retry that can\'t succeed.');
});

test('the same card set enqueued again while it saves is saved once', async () => {
  await start(44, 'https://www.youtube.com/watch?v=abc', 'es', 'en');
  const held = deferred();
  const sent = requests.length;
  await withRoute('POST /v1/vocabulary-sets', () => async () => { await held.promise; return { itemId: 'item', cardIds: ['a', 'b'] }; }, async () => {
    const replies = await Promise.all([1, 2, 3].map(() => enqueue({ draft: videoDraft, key: 'twice', media: bothMedia }, page(44))));
    assert.deepEqual(replies, [{ accepted: true }, { accepted: true }, { accepted: true }]);
    await new Promise(resolve => setTimeout(resolve, 20));
    await enqueue({ draft: videoDraft, key: 'twice', media: bothMedia }, page(44));
    held.release();
    assert.equal((await finished('twice')).state, 'saved');
  });
  assert.deepEqual(posts(sent).map(request => request.path), ['/v1/media', '/v1/media', '/v1/vocabulary-sets']);
});

test('Mine sentence offers a screenshot and audio only when the app and the grant take them', async () => {
  await start(45, 'https://www.youtube.com/watch?v=abc', 'es', 'en');
  assert.deepEqual(await value({ type: 'neoankiReadingCanCapture' }, page(45)), { capture: true });
  await withRoute('GET /v1/clients/current', () => () => ({ scopes: ['library.read', 'items.write', 'vocabulary.read'] }), async () => {
    assert.deepEqual(await value({ type: 'neoankiReadingCanCapture' }, page(45)), { capture: false,
      reason: 'Reconnect in Settings to save a screenshot and audio.' });
  });
  capabilitiesByPort.set(9304, ALL.filter(value => value !== 'media.browser-captures'));
  await setConfig({ port: 9304 });
  try {
    assert.deepEqual(await value({ type: 'neoankiReadingCanCapture' }, page(45)), { capture: false,
      reason: 'Update NeoAnki2 to save a screenshot and audio.' });
  } finally { await setConfig({ port: 8766 }); }
  await withRoute('GET /v1/clients/current', () => () => { throw new TypeError('Failed to fetch'); }, async () => {
    assert.deepEqual(await value({ type: 'neoankiReadingCanCapture' }, page(45)), { capture: true },
      'Unknown is not no: saving says what happened.');
  });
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

test('a busy or signed-out app fails the save for Retry, keeping the media to upload again', async () => {
  await start(47, 'https://www.youtube.com/watch?v=abc', 'es', 'en');
  let sent = requests.length;
  const busy = await withRoute('POST /v1/media', upload => entry => entry.headers['NeoAnki-Media-Kind'] === 'audio'
    ? Response.json({ detail: 'Busy.' }, { status: 503 }) : upload(entry), () => mine({ draft: videoDraft, key: 'busy', media: bothMedia }, page(47)));
  assert.deepEqual([busy.state, busy.retryable], ['failed', true]);
  assert.ok(!since(requests, sent).some(request => request.path === '/v1/vocabulary-sets'), 'Not saved without the audio it may still get.');
  const kept = await job('busy');
  assert.ok(kept.media?.audio && !kept.final, 'The audio waits for Retry.');
  sent = requests.length;
  assert.equal((await mine({ key: 'busy' }, page(47))).message, 'Sentence mined with its screenshot and audio: its cards are in NeoAnki2.');
  assert.deepEqual(posts(sent).map(request => [request.path, request.headers['Idempotency-Key']]),
    [['/v1/media', 'busy:audio'], ['/v1/vocabulary-sets', 'busy']]);
  assert.ok(requests.at(-1).body.audio && requests.at(-1).body.screenshot);
  // A revoked token: nothing is frozen without the media, and Retry after reconnecting attaches them.
  const revoked = await withRoute('POST /v1/media', () => () => Response.json({}, { status: 401 }),
    () => withRoute('POST /v1/vocabulary-sets', () => () => Response.json({}, { status: 401 }),
      () => mine({ draft: videoDraft, key: 'revoked', media: bothMedia }, page(47))));
  assert.deepEqual([revoked.state, revoked.retryable], ['failed', true]);
  const saved = await mine({ key: 'revoked' }, page(47));
  assert.equal(saved.message, 'Sentence mined with its screenshot and audio: its cards are in NeoAnki2.');
  assert.ok(requests.at(-1).body.audio && requests.at(-1).body.screenshot);
});

test('failed card sets stay few and small: the newest keep their media, a navigation drops them, Stop forgets them', async () => {
  await start(48, 'https://www.youtube.com/watch?v=abc', 'es', 'en');
  const failedJobs = async () => Object.entries(await session.get(null)).filter(([key, value]) => key.startsWith('pending-set:')
    && value.state === 'failed' && value.tabId === 48);
  await withRoute('POST /v1/media', () => () => { throw new TypeError('Failed to fetch'); }, async () => {
    for (let index = 0; index < 12; index++) {
      assert.equal((await mine({ draft: videoDraft, key: `evict-${index}`, media: bothMedia }, page(48))).state, 'failed');
    }
  });
  const failed = await failedJobs();
  assert.deepEqual(failed.map(([key]) => key).sort(), [2, 3, 4, 5, 6, 7, 8, 9, 10, 11].map(index => `pending-set:evict-${index}`).sort(),
    'At most ten wait for Retry: the oldest go.');
  assert.deepEqual(failed.filter(([, value]) => value.media).map(([key]) => key).sort(),
    ['pending-set:evict-10', 'pending-set:evict-11', 'pending-set:evict-9'], 'Only the newest three keep their media.');
  // Retry of one whose media went saves it without them, saying so.
  assert.equal((await mine({ key: 'evict-2' }, page(48))).message, 'Saved without screenshot and audio: the companion couldn\'t keep them.');
  onUpdated.listeners[0](48, { url: 'https://www.youtube.com/watch?v=next' }, { url: 'https://www.youtube.com/watch?v=next' });
  await settle();
  assert.ok((await failedJobs()).every(([, value]) => !value.media), 'Another video: the media go, Retry stays.');
  assert.ok((await failedJobs()).length);
  await value({ type: 'neoankiReadingStop' }, page(48));
  assert.deepEqual(await failedJobs(), [], 'Stop forgets them.');
});

test('a card set session storage can\'t hold still saves, from memory', async () => {
  await start(49, 'https://www.youtube.com/watch?v=abc', 'es', 'en');
  const set = session.set;
  try {
    // Full: nothing with media fits.
    session.set = async items => {
      if (Object.values(items).some(item => item?.media)) throw new Error('QUOTA_BYTES quota exceeded');
      return set(items);
    };
    const saved = await mine({ draft: videoDraft, key: 'quota-media', media: bothMedia }, page(49));
    assert.equal(saved.message, 'Sentence mined with its screenshot and audio: its cards are in NeoAnki2.', 'This worker still has the media.');
    // Full: nothing fits at all.
    session.set = async () => { throw new Error('QUOTA_BYTES quota exceeded'); };
    assert.deepEqual(await enqueue({ draft: videoDraft, key: 'quota-none', media: bothMedia }, page(49)), { accepted: true });
    assert.match(statusesFor('quota-none')[0].message, /restart/, 'Saving says it won\'t outlast a restart.');
    assert.equal((await finished('quota-none')).state, 'saved');
  } finally { session.set = set; }
});

test('the worker keeps itself running while card sets save, and no longer', async () => {
  await start(50, 'https://www.youtube.com/watch?v=abc', 'es', 'en');
  const { setInterval: realSet, clearInterval: realClear } = globalThis;
  const intervals = new Map();
  let id = 1000, pings = 0;
  globalThis.setInterval = (callback, ms) => { intervals.set(++id, { callback, ms }); return id; };
  globalThis.clearInterval = timer => { intervals.delete(timer); };
  chrome.runtime.getPlatformInfo = async () => { pings++; return { os: 'mac' }; };
  const held = deferred();
  try {
    await withRoute('POST /v1/vocabulary-sets', () => async () => { await held.promise; return { itemId: 'item', cardIds: ['a', 'b'] }; }, async () => {
      await enqueue({ draft: videoDraft, key: 'alive' }, page(50));
      const timers = [...intervals.values()].filter(timer => timer.ms === 20000);
      assert.equal(timers.length, 1, 'One keepalive, every 20 seconds.');
      timers[0].callback();
      assert.equal(pings, 1, 'A cheap extension call resets the worker\'s idle timer.');
      held.release();
      await finished('alive');
    });
    assert.equal([...intervals.values()].filter(timer => timer.ms === 20000).length, 0, 'It stops with the last card set.');
  } finally { Object.assign(globalThis, { setInterval: realSet, clearInterval: realClear }); delete chrome.runtime.getPlatformInfo; }
});

// Last: it starts a second worker, as Chrome does after stopping an idle one.
test('a card set still saving when the worker stops is saved by the next worker, under the same keys and body', async () => {
  await start(46, 'https://www.youtube.com/watch?v=abc', 'es', 'en');
  let restarted = false;
  // Answered only once the test is over, so the stopped worker's keepalive ends with its card set.
  const stopped = deferred();
  const sent = requests.length;
  const final = { term: { expression: 'tal', language: 'es' }, meaning: 'such', meaningLanguage: 'en', sentence: 'Hola.', occurrence: 0,
    audio: { reservationId: 'kept', sha256: 'hash', fileExtension: 'webm' } };
  await withRoute('POST /v1/media', upload => async entry => {
    // The first worker stops during the audio upload: its request never answers.
    if (entry.headers['NeoAnki-Media-Kind'] === 'audio' && !restarted) await stopped.promise;
    return upload(entry);
  }, async () => {
    await enqueue({ draft: videoDraft, key: 'restart', media: bothMedia }, page(46));
    while (!since(requests, sent).some(request => request.headers['Idempotency-Key'] === 'restart:audio')) await settle();
    assert.equal((await job('restart')).state, 'saving');
    await session.set({
      'pending-set:restart-final': { key: 'restart-final', tabId: 46, state: 'saving', final },
      'pending-set:restart-failed': { key: 'restart-failed', tabId: 46, state: 'failed', retryable: true, final },
    });
    const events = [onMessage, onUpdated, onRemoved, onInstalled];
    const counts = events.map(item => item.listeners.length);
    restarted = true;
    try {
      await import('../reading-worker.js?restarted');
      assert.equal((await finished('restart')).state, 'saved');
      assert.equal((await finished('restart-final')).state, 'saved');
    } finally { events.forEach((item, index) => item.listeners.splice(counts[index])); }
  });
  const after = since(requests, sent).filter(request => request.method === 'POST');
  assert.ok(after.filter(request => request.path === '/v1/media').every(request => /^restart:(screenshot|audio)$/.test(request.headers['Idempotency-Key'])));
  const created = after.filter(request => request.path === '/v1/vocabulary-sets');
  assert.deepEqual(created.map(request => request.headers['Idempotency-Key']).sort(), ['restart', 'restart-final']);
  const resumed = created.find(request => request.headers['Idempotency-Key'] === 'restart');
  assert.ok(resumed.body.screenshot && resumed.body.audio, 'The media the first worker had are uploaded again under their keys.');
  assert.equal(created.find(request => request.headers['Idempotency-Key'] === 'restart-final').text, JSON.stringify(final),
    'A card set whose attachments were resolved is sent as stored.');
  assert.equal(statusesFor('restart-failed').length, 0, 'A failed card set waits for Retry.');
  assert.equal((await job('restart-failed')).state, 'failed');
  stopped.release();
  while (statusesFor('restart').filter(status => status.state === 'saved').length < 2) await settle();
});
