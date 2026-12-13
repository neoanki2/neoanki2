import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { readFileSync } from 'node:fs';
import { allPages, apiBase, BATCH_LIMIT, bytesOf, captionTracksFor, SCOPES, capabilities, choosePair, hasCapabilities, makeAPI, postJudgmentBatches, READING_ANALYSIS, READING_CAPABILITIES, READING_UPDATE, requireCapabilities, revokeClient, safeSource, undoJudgmentBatches, vocabularySetBody, wellFormed } from '../core.js';

// reading-model.js is a classic script for content scripts; load it the way Chrome does.
const readingModel = () => {
  const context = vm.createContext({});
  vm.runInContext(readFileSync(new URL('../reading-model.js', import.meta.url), 'utf8'), context);
  return context.NeoAnkiReadingModel;
};
const model = readingModel();
// Values from the script's realm have other prototypes; compare their JSON.
const plain = value => JSON.parse(JSON.stringify(value));

const config = { port: 8766, token: 'fixture-token', clientId: 'fixture-client' };

test('port configuration stays on IPv4 loopback', () => {
  assert.equal(apiBase(), 'http://127.0.0.1:8766');
  assert.equal(apiBase('12345'), 'http://127.0.0.1:12345');
  for (const port of [80, 0, 65536, '8766/path', 'localhost', '1e4', 'NaN', '']) assert.throws(() => apiBase(port));
});

test('library reads follow pagination without exceeding the API limit', async () => {
  const calls = [];
  const values = await allPages(async path => {
    calls.push(path);
    return calls.length === 1 ? { data: [1], page: { nextCursor: 'next/?' } } : { data: [2], page: {} };
  }, '/v1/decks');
  assert.deepEqual(values, [1, 2]);
  assert.deepEqual(calls, ['/v1/decks?limit=200', '/v1/decks?limit=200&cursor=next%2F%3F']);
});

test('source URLs accept web pages only', () => {
  assert.equal(safeSource({ url: 'chrome://settings', title: 'Private' }), null);
  assert.equal(safeSource({ url: 'javascript:alert(1)' }), null);
  assert.equal(safeSource({ url: 'file:///private/path' }), null);
  assert.deepEqual(safeSource({ url: 'https://example.org/path', title: '<b>Title</b>' }), { url: 'https://example.org/path', title: '<b>Title</b>' });
});

test('a mined sentence becomes one card set in the Reading Mode language, sourced from its page', () => {
  const mode = { language: 'en', meaningLanguage: 'uk' };
  const page = { url: 'https://example.org/novel', title: 'A novel' };
  const draft = { term: { expression: 'subtlety', lemma: 'subtlety', language: 'fr' }, meaning: 'a fine distinction',
    meaningLanguage: '', sentence: 'The novel revealed a subtlety she had missed.', occurrence: 0, deckID: 'deck',
    productionSentence: undefined, productionForm: 'ignored without a sentence', usePageSource: true, dictionarySources: [] };
  assert.deepEqual(vocabularySetBody(draft, mode, page), {
    term: { expression: 'subtlety', lemma: 'subtlety', language: 'en' }, meaning: 'a fine distinction', meaningLanguage: 'uk',
    sentence: 'The novel revealed a subtlety she had missed.', occurrence: 0, deckID: 'deck', source: 'A novel\nhttps://example.org/novel',
    itemSource: { title: 'A novel', url: 'https://example.org/novel', excerpt: 'The novel revealed a subtlety she had missed.',
      locator: { kind: 'textQuote', prefix: '', exact: 'The novel revealed a subtlety she had missed.', suffix: '' } },
  }, 'The term takes the tab\'s language, and the page is the source of its own sentence.');
  const quoted = vocabularySetBody({ ...draft, quote: { prefix: 'x'.repeat(300) + 'Chapter one. ', suffix: ' Then she left.' } }, mode, page);
  assert.equal(quoted.itemSource.locator.prefix.length, 256, 'The text around a quote is kept to what the app stores.');
  assert.ok(quoted.itemSource.locator.prefix.endsWith('Chapter one. '));
  assert.equal(quoted.itemSource.locator.suffix, ' Then she left.');
  assert.equal(vocabularySetBody(draft, mode, { url: `https://example.org/${'a'.repeat(2_100)}`, title: 'Long' }).itemSource, undefined,
    'A link longer than the app keeps leaves the source out instead of failing the set.');
  const fromDictionary = vocabularySetBody({ ...draft, deckID: '', usePageSource: false, productionSentence: 'Another subtlety.',
    productionForm: 'subtlety', dictionarySources: ['СУМ-11 · (Автор, 12)'] }, mode, page);
  assert.equal(fromDictionary.source, 'СУМ-11 · (Автор, 12)', 'A dictionary example cites only the dictionary.');
  assert.equal(fromDictionary.itemSource, undefined, 'A dictionary example did not come from the page.');
  assert.equal(fromDictionary.deckID, undefined, 'Unassigned sends no deck.');
  assert.deepEqual([fromDictionary.productionSentence, fromDictionary.productionForm], ['Another subtlety.', 'subtlety']);
  assert.equal(vocabularySetBody(draft, mode, { url: 'chrome://settings', title: 'Private' }).source, undefined);
});

test('API client handles offline and revoked access without leaking credentials', async () => {
  await assert.rejects(makeAPI(config, async () => { throw new TypeError('fetch failed'); })('/v1/decks'), /enable Local API/);
  await assert.rejects(makeAPI(config, async () => new Response('{}', { status: 401 }))('/v1/decks'), /connect again/);
  await assert.rejects(makeAPI(config)('https://elsewhere.invalid/'), /Invalid API path/);
  await makeAPI(config, async (url, request) => {
    assert.equal(url, 'http://127.0.0.1:8766/v1/decks');
    assert.equal(request.credentials, 'omit');
    assert.equal(request.redirect, 'error');
    assert.equal(request.headers.Authorization, 'Bearer fixture-token');
    return Response.json({ data: [] });
  })('/v1/decks');
});

test('extension requests explicitly preserve Origin on authenticated GETs', async () => {
  globalThis.location = { origin: 'chrome-extension://fixture-extension' };
  try {
    await makeAPI(config, async (url, request) => {
      assert.equal(request.headers.Origin, 'chrome-extension://fixture-extension');
      return Response.json({});
    })('/v1/clients/current');
  } finally { delete globalThis.location; }
});

test('disconnect reads the current revision before conditional revocation', async () => {
  const calls = [];
  await revokeClient(async (path, options) => {
    calls.push({ path, options });
    return { revision: 4 };
  });
  assert.equal(calls[0].options, undefined);
  assert.deepEqual(calls[1], { path: '/v1/clients/current', options: { method: 'DELETE', ifMatch: '"revision-4"' } });
});

test('panel status explains why a word is known', () => {
  const row = (fields, sense) => ({ term: { language: 'en', expression: 'bank', ...(sense ? { sense } : {}) }, readingMature: false, clozeMature: false, hasCards: false, ...fields });
  let info = model.describe([row({ judgment: 'known', expressionState: 'known' })]);
  assert.deepEqual([info.label, info.detail, info.explicit, info.previous], ['Known', 'Marked by you', true, 'known']);
  info = model.describe([row({ judgment: 'known', origin: 'archivedReviews', expressionState: 'known' })]);
  assert.equal(info.detail, 'Kept from deleted cards');
  info = model.describe([row({ readingMature: true, clozeMature: true, hasCards: true, expressionState: 'known' }, 'river')]);
  assert.deepEqual([info.detail, info.clozeMature, info.explicit, info.previous], ['From reviews', true, false, 'reviewHistory']);
  info = model.describe([row({ judgment: 'known', expressionState: 'known' }, 'river'), row({ hasCards: true, expressionState: 'known' }, 'money')]);
  assert.equal(info.detail, 'Marked by you', 'A known meaning makes the spelling known');
  assert.equal(model.describe([], 'known').detail, 'Through its dictionary form');
  assert.equal(model.describe([row({ judgment: 'unfamiliar', expressionState: 'unfamiliar' })]).label, 'Not known');
  assert.equal(model.describe([row({ judgment: 'ignored', expressionState: 'ignored' })]).explicit, true);
  assert.equal(model.describe([row({ judgment: 'reviewHistory', expressionState: 'unassessed' })]).explicit, false);
  assert.equal(model.describe([], 'learning').label, 'Learning');
  assert.equal(model.describe([]).label, 'Unassessed');
});

test('the page state decides the panel status; the spelling rows give the details', () => {
  // spoke: cards for the noun not yet reviewed; the app reads it as known speak.
  const spoke = [{ term: { language: 'en', expression: 'spoke', sense: 'a bar of a wheel' }, hasCards: true, hasReviewedCards: false,
    readingMature: false, clozeMature: false, expressionState: 'unfamiliar' }];
  let info = model.describe(spoke, 'known');
  assert.deepEqual([info.state, info.label, info.detail, info.explicit], ['known', 'Known', 'Through its dictionary form', false]);
  // Without a page state (an app that can't read Known Words), the spelling's rows decide.
  assert.equal(model.describe(spoke, undefined).label, 'Not known');
  // An explicit judgment the app reports wins on the page and in the panel alike.
  const marked = [{ term: { language: 'en', expression: 'spoke' }, judgment: 'unfamiliar', hasCards: true, expressionState: 'unfamiliar' }];
  info = model.describe(marked, 'unfamiliar');
  assert.deepEqual([info.label, info.explicit, info.previous], ['Not known', true, 'unfamiliar']);
  // Details still come from the rows.
  info = model.describe([{ term: { language: 'en', expression: 'bank' }, judgment: 'known', clozeMature: true, expressionState: 'known' }], 'known');
  assert.deepEqual([info.detail, info.clozeMature], ['Marked by you', true]);
});

test('underlines differ only by color: words with cards, and every other word still to learn', () => {
  const style = (state, cards) => model.underline({ state, ...(cards === undefined ? {} : { cards }) });
  assert.equal(style('unassessed', false), 'new');
  assert.equal(style('unfamiliar', false), 'new', 'Not known without cards looks like unassessed');
  assert.equal(style('unfamiliar', true), 'cards', 'A mined word, not yet reviewed');
  assert.equal(style('learning', true), 'cards');
  assert.equal(style('unassessed', true), 'cards', 'An inflection of a mined word');
  for (const state of ['known', 'ignored']) {
    assert.equal(style(state, true), null);
    assert.equal(style(state, false), null);
  }
  // An app from before `cards`: learning words have cards, others don't.
  assert.equal(style('learning'), 'cards');
  assert.equal(style('unfamiliar'), 'new');
  assert.equal(style('unassessed'), 'new');
});

test('a change shows on the page at once as the app will most likely report it', () => {
  const anticipate = (state, cards, change) => plain(model.anticipate({ state, cards }, change));
  assert.deepEqual(anticipate('unassessed', false, { judgment: 'known' }), { state: 'known', cards: false });
  assert.deepEqual(anticipate('learning', true, { judgment: 'ignored' }), { state: 'ignored', cards: true });
  // Remove from Known: not known, with the spelling's own cards when the panel knows them.
  assert.deepEqual(anticipate('known', true, { judgment: 'unfamiliar', learning: false, cards: false }), { state: 'unfamiliar', cards: false },
    'An inflection of a mined word marked not known has no cards of its own');
  assert.deepEqual(anticipate('known', true, { judgment: 'unfamiliar', learning: false }), { state: 'unfamiliar', cards: true },
    'Without the details, the cards it showed stay');
  assert.deepEqual(anticipate('known', false, { judgment: 'unfamiliar', learning: true }), { state: 'learning', cards: true });
  // Mining gives an underlined word cards; a word under this spelling is then not known, not new.
  assert.deepEqual(anticipate('unassessed', false, { mined: true, spelling: true }), { state: 'unfamiliar', cards: true });
  assert.deepEqual(anticipate('unassessed', false, { mined: true, spelling: false }), { state: 'unassessed', cards: true });
  assert.deepEqual(anticipate('learning', true, { mined: true, spelling: true }), { state: 'learning', cards: true });
  assert.deepEqual(anticipate('known', false, { mined: true, spelling: true }), { state: 'known', cards: false },
    'A known word stays known');
  assert.deepEqual(anticipate('known', false, { restore: { state: 'unassessed', cards: false } }), { state: 'unassessed', cards: false });
  for (const [change, style] of [[{ judgment: 'known' }, null], [{ judgment: 'ignored' }, null], [{ judgment: 'unfamiliar', cards: false }, 'new'],
    [{ mined: true, spelling: true }, 'cards']]) {
    assert.equal(model.underline(model.anticipate({ state: 'unassessed', cards: false }, change)), style);
  }
});

test('a change on the page shows over every report asked before the app saved it', () => {
  const reported = { state: 'unassessed', cards: false };
  const change = { state: 'known', cards: false, until: Infinity };
  assert.deepEqual(plain(model.shown(reported, undefined, 3)), reported);
  // While it is saved, every report is older than the change, even one asked after it was made.
  assert.deepEqual(plain(model.shown(reported, change, 3)), { state: 'known', cards: false });
  // Saved at epoch 4: older replies still show the change; the app's own analysis decides from then on.
  const saved = { ...change, until: 4 };
  assert.deepEqual(plain(model.shown(reported, saved, 3)), { state: 'known', cards: false });
  assert.deepEqual(plain(model.shown({ state: 'learning', cards: true }, saved, 4)), { state: 'learning', cards: true });
});

test('bulk judgments chunk at 20,000, keep their keys, and undo in reverse', async () => {
  const entries = Array.from({ length: BATCH_LIMIT * 2 + 1 }, (_, index) => ({ term: { language: 'en', expression: `w${index}` }, judgment: 'known' }));
  const keys = ['key-0', 'key-1', 'key-2'];
  const calls = [];
  const api = async (path, options) => {
    calls.push({ path, key: options.key, size: options.body?.entries.length });
    return { batchId: `batch-${calls.length}`, recorded: options.body?.entries.length ?? 1, unchanged: 0, changes: [] };
  };
  const receipt = await postJudgmentBatches(api, entries, keys);
  assert.deepEqual(receipt, { batchIds: ['batch-1', 'batch-2', 'batch-3'], recorded: entries.length, unchanged: 0 });
  assert.deepEqual(calls.map(call => [call.key, call.size]), [['key-0', BATCH_LIMIT], ['key-1', BATCH_LIMIT], ['key-2', 1]]);
  assert.ok(calls.every(call => call.path === '/v1/known-words/judgment-batches'));
  await assert.rejects(postJudgmentBatches(api, entries, keys.slice(0, 1)), /Missing batch key/);
  calls.length = 0;
  await undoJudgmentBatches(api, ['a/b', 'c'], ['undo-a', 'undo-c']);
  assert.deepEqual(calls.map(call => [call.path, call.key]), [
    ['/v1/known-words/judgment-batches/c/undo', 'undo-c'], ['/v1/known-words/judgment-batches/a%2Fb/undo', 'undo-a'],
  ]);
});

test('capability checks ask the app once and explain an app without Reading analysis', async () => {
  let calls = 0;
  let advertised = ['vocabulary.known-words', 'vocabulary.known-words.snapshot', 'vocabulary.known-words.batches'];
  const fetcher = async url => { calls++; assert.match(url, /\/v1\/meta$/); return Response.json({ capabilities: advertised }); };
  const outdated = { port: 9101 };
  assert.ok(READING_CAPABILITIES.includes(READING_ANALYSIS));
  await assert.rejects(requireCapabilities(outdated, READING_CAPABILITIES, READING_UPDATE, fetcher),
    /^Error: Update NeoAnki2 to use Reading Mode\.$/);
  advertised = [...READING_CAPABILITIES];
  await requireCapabilities(outdated, READING_CAPABILITIES, 'unused', fetcher);
  assert.equal(calls, 2, 'An insufficient answer is checked again, so updating the app takes effect');
  assert.equal(await hasCapabilities(outdated, READING_CAPABILITIES, fetcher), true);
  assert.equal((await capabilities(outdated, fetcher)).has(READING_ANALYSIS), true);
  assert.equal(calls, 2, 'A sufficient answer is cached');
  const offline = { port: 9102 };
  await assert.rejects(capabilities(offline, async () => { throw new TypeError('fetch failed'); }), /enable Local API/);
  assert.equal(await hasCapabilities(offline, READING_CAPABILITIES, fetcher), true, 'A failed check is not cached');
});

test('a page opened scrolled down sends the screen first, from its top, in small batches', () => {
  // Thirty paragraphs, 40 px tall, in a 120 px viewport scrolled about 60% down: paragraphs
  // 18-21 are on screen. Reading Mode analyzes the screen first, top down, a few paragraphs a
  // request, then the rest of the page nearest first in larger batches.
  const top = 725, height = 120;
  const items = Array.from({ length: 30 }, (_, index) => {
    const start = index * 40 - top, end = start + 40;
    return { block: index, length: 50, top: start, distance: end <= 0 ? -end : Math.max(0, start - height) };
  });
  assert.deepEqual(plain(model.nearestFirst(items, item => item.distance).map(item => item.block)).slice(0, 6), [18, 19, 20, 21, 17, 22]);
  let open = items;
  const next = options => {
    const batch = model.nextBatch(open, options);
    open = open.filter(item => !batch.items.includes(item));
    return { blocks: plain(batch.items.map(item => item.block)), screen: batch.screen };
  };
  assert.deepEqual(next({ screen: 100 }), { blocks: [18, 19], screen: true });
  assert.deepEqual(next({ screen: 100 }), { blocks: [20, 21], screen: true });
  assert.deepEqual(next({ screen: 100, page: 200 }), { blocks: [17, 22, 16, 23], screen: false });
  // A block a judgment affected goes first, even off screen; a batch takes at least one block.
  open = items.map(item => ({ ...item, priority: item.block === 3 }));
  assert.deepEqual(next({ screen: 10 }), { blocks: [3], screen: true });
  assert.deepEqual(next({ screen: 10 }), { blocks: [18], screen: true });
  open = [];
  assert.deepEqual(next(), { blocks: [], screen: false });
});

test('a whole page is split into analysis requests within the API limits', () => {
  const blocks = Array.from({ length: 5 }, (_, index) => ({ id: `b${index}`, text: 'x'.repeat(index + 1) }));
  const ids = requests => plain(requests.map(list => list.map(block => block.id)));
  assert.deepEqual(ids(model.requests(blocks)), [['b0', 'b1', 'b2', 'b3', 'b4']]);
  assert.deepEqual(ids(model.requests(blocks, { blocks: 2, characters: 100 })), [['b0', 'b1'], ['b2', 'b3'], ['b4']]);
  assert.deepEqual(ids(model.requests(blocks, { blocks: 10, characters: 6 })), [['b0', 'b1', 'b2'], ['b3'], ['b4']]);
  assert.deepEqual(plain(model.requestLimits), { blocks: 10000, characters: 1000000 });
});

test('analysis replies asked before a judgment never draw over newer states or the Known Words version', () => {
  // Asked at epoch 0, answered after a judgment (epoch 1): only a block with no words yet draws.
  assert.equal(model.drawable({ sent: 0, rendered: 0, current: 1 }), false);
  assert.equal(model.drawable({ sent: 0, rendered: -1, current: 1 }), true);
  assert.equal(model.drawable({ sent: 1, rendered: 0, current: 1 }), true);
  // A reply never draws over one from a later epoch.
  assert.equal(model.drawable({ sent: 0, rendered: 1, current: 1 }), false);
  const order = model.replyOrder();
  const first = order.next(), second = order.next();
  assert.equal(order.newest(second), true);
  assert.equal(order.newest(first), false, 'The older reply does not set the version back.');
  assert.equal(order.newest(order.next()), true);
});

test('text for the app is well formed with unchanged offsets', () => {
  const text = 'cats \uD83D dogs';
  assert.equal(wellFormed(text), 'cats \uFFFD dogs');
  assert.equal(wellFormed(text).length, text.length);
  assert.equal(wellFormed('🦔 ok'), '🦔 ok');
  assert.equal(wellFormed(undefined), '');
});

test('the page language picks the learner\'s pair, and an unpaired page offers the pairs', () => {
  const pairs = [{ learningLanguage: 'ja', meaningLanguage: 'en' }, { learningLanguage: 'pt', meaningLanguage: 'uk' }];
  assert.deepEqual(choosePair(pairs, { detected: 'ja', declared: 'en' }), { pair: { language: 'ja', meaningLanguage: 'en' } },
    'What Chrome reads in the text wins over a template\'s lang attribute.');
  assert.deepEqual(choosePair(pairs, { detected: 'und', declared: 'pt-BR' }), { pair: { language: 'pt', meaningLanguage: 'uk' } });
  assert.deepEqual(choosePair(pairs, { detected: 'fr' }), { choices: [{ language: 'ja', meaningLanguage: 'en' },
    { language: 'pt', meaningLanguage: 'uk' }], detected: 'fr' });
  assert.deepEqual(choosePair([], { declared: 'uk' }, 'en-US'), { pair: { language: 'uk', meaningLanguage: 'en' } },
    'Without pairs, the page is read with meanings in the browser\'s language.');
  assert.deepEqual(choosePair(undefined, {}), { choices: [], detected: '' });
});

test('the subtitle line shows the phrase being said, and nothing in long silences', () => {
  const phrases = [
    { playbackStart: 0.8, start: 1, end: 3 }, { playbackStart: 3.2, start: 3.4, end: 6 }, { playbackStart: 20, start: 20.2, end: 22 },
  ];
  assert.deepEqual([0, 0.8, 2.9, 3.1, 3.2, 7.4, 7.5, 19.9, 21, 30].map(time => model.phraseAt(phrases, time)),
    [-1, 0, 0, 0, 1, 1, -1, -1, 2, -1]);
  assert.equal(model.phraseAt([], 4), -1);
  assert.equal(model.phraseAt(phrases, 12, Infinity), 1, 'Moving between phrases finds the last one said.');
  // Human captions' long leads overlap the phrase before: it stays until it has been said.
  const human = [{ playbackStart: 75, start: 76.35, end: 77.67 }, { playbackStart: 76.31, start: 77.69, end: 79.1 }];
  assert.deepEqual([76.4, 77.6, 77.68, 78].map(time => model.phraseAt(human, time)), [0, 0, 1, 1]);
});

test('a video sends the app its caption tracks in the learning language, human captions first', () => {
  const tracks = [
    { baseUrl: '/api/timedtext?lang=es&kind=asr', languageCode: 'es', kind: 'recognized' },
    { baseUrl: '/api/timedtext?lang=en', languageCode: 'en', kind: 'captions' },
    { baseUrl: '/api/timedtext?lang=es-419', languageCode: 'es-419', kind: 'captions' },
    { baseUrl: '', languageCode: 'es', kind: 'captions' },
  ];
  assert.deepEqual(captionTracksFor(tracks, 'es').map(track => track.languageCode + ':' + track.kind), ['es-419:captions', 'es:recognized']);
  assert.deepEqual(captionTracksFor(tracks, 'pt-BR'), []);
  assert.deepEqual(captionTracksFor(undefined, 'es'), []);
});

test('captured media upload as raw bytes with their headers, and pairing asks for media.write', async () => {
  assert.ok(SCOPES.includes('media.write'));
  assert.deepEqual([...bytesOf(btoa('\x00\xffab'))], [0, 255, 97, 98]);
  await makeAPI(config, async (url, request) => {
    assert.equal(url, 'http://127.0.0.1:8766/v1/media');
    assert.equal(request.headers['Content-Type'], 'audio/webm');
    assert.equal(request.headers['NeoAnki-Media-Capture'], 'browser');
    assert.equal(request.headers['Idempotency-Key'], 'set:audio');
    assert.deepEqual([...request.body], [1, 2, 3]);
    return Response.json({ reservationId: 'r' }, { status: 201 });
  })('/v1/media', { method: 'POST', key: 'set:audio', raw: { bytes: new Uint8Array([1, 2, 3]), type: 'audio/webm' },
    headers: { 'NeoAnki-Media-Capture': 'browser' } });
});
