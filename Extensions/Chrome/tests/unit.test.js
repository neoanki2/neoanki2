import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { readFileSync } from 'node:fs';
import { allPages, apiBase, BATCH_LIMIT, bytesOf, captionTracksFor, SCOPES, capabilities, choosePair, hasCapabilities, languageName, makeAPI, popupState, postJudgmentBatches, READING_ANALYSIS, READING_CAPABILITIES, READING_UPDATE, requireCapabilities, revokeClient, safeSource, undoJudgmentBatches, vocabularySetBody, wellFormed } from '../core.js';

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

test('a sentence mined from a video\'s subtitle line is sourced from the video at the second it is said', () => {
  const mode = { language: 'es', meaningLanguage: 'en' };
  const page = { url: 'https://www.youtube.com/watch?v=a%26b&t=40s', title: 'Una clase - YouTube' };
  const phrase = { videoId: 'a&b', title: 'T'.repeat(1_200), text: 'Hola, ¿qué tal?', start: 41.9, end: 43, playbackStart: 41.5 };
  const draft = { term: { expression: 'tal' }, meaning: 'such', meaningLanguage: 'en', sentence: 'Hola, ¿qué tal?', occurrence: 0,
    usePageSource: true, quote: { prefix: 'ignored', suffix: 'ignored' }, video: phrase, dictionarySources: [] };
  const body = vocabularySetBody(draft, mode, page);
  assert.deepEqual(body.itemSource, { title: 'T'.repeat(1_000), url: 'https://www.youtube.com/watch?v=a%26b', excerpt: 'Hola, ¿qué tal?',
    locator: { kind: 'timestamp', seconds: 41 } }, 'The canonical video link and the second the phrase starts, within the app\'s limits.');
  assert.equal(body.source, `${page.title}\n${page.url}`);
  assert.equal(body.video, undefined, 'The phrase itself is not sent to the app.');
  assert.equal(vocabularySetBody({ ...draft, usePageSource: false }, mode, page).itemSource, undefined,
    'A dictionary example did not come from the video.');
  assert.equal(vocabularySetBody({ ...draft, video: { ...phrase, start: -0.2 } }, mode, page).itemSource.locator.seconds, 0);
});

test('language names are the browser\'s, falling back to the code', () => {
  assert.equal(languageName('ja', 'en'), 'Japanese');
  assert.equal(languageName('uk', 'de'), 'Ukrainisch');
  assert.equal(languageName('', 'en'), '');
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

// The panel's status comes from the app (ReadingRules.describe, ported from the former
// `describe` with its cases in ReadingModelTests); the page only names a state it shows first.
test('the panel names a state shown before the app reports it again', () => {
  assert.deepEqual(['known', 'learning', 'unfamiliar', 'unassessed', 'ignored', undefined].map(model.label),
    ['Known', 'Learning', 'Not known', 'Unassessed', 'Ignored', 'Unassessed']);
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

test('changes on the page stack, settle once saved, and fall back past failed ones', () => {
  const overlay = model.overlay();
  const unassessed = { state: 'unassessed', cards: false };
  const known = overlay.add('w', unassessed, { judgment: 'known' });
  assert.deepEqual(plain(known), { key: 'w', state: 'known', cards: false, until: null, prior: unassessed },
    'Saving: every report shows the change (until is Infinity, null in JSON).');
  assert.deepEqual(plain(overlay.shown('w', unassessed, 9)), { state: 'known', cards: false });
  assert.deepEqual(plain(overlay.shown('other', unassessed, 9)), unassessed);
  overlay.settle(known, 3);
  assert.deepEqual(plain(overlay.shown('w', { state: 'known', cards: false }, 3)), { state: 'known', cards: false });
  assert.deepEqual(plain(overlay.shown('w', unassessed, 2)), { state: 'known', cards: false }, 'Older reports still show it.');
  // Two more changes; the newest fails, then the one below it: the settled one applies again.
  const ignored = overlay.add('w', { state: 'known', cards: false }, { judgment: 'ignored' });
  const mined = overlay.add('w', { state: 'ignored', cards: false }, { mined: true, spelling: true });
  assert.equal(overlay.revert(ignored), false, 'A change under a newer one leaves what the word shows.');
  assert.equal(overlay.revert(mined), true);
  assert.equal(overlay.get('w'), known);
  assert.equal(overlay.revert(known), true);
  assert.equal(overlay.get('w'), undefined);
  assert.equal(overlay.revert(undefined), false);
  overlay.add('w', unassessed, { judgment: 'known' });
  overlay.clear();
  assert.equal(overlay.get('w'), undefined);
});

test('bulk judgments chunk at 20,000, derive one key a batch from the operation\'s, and undo in reverse', async () => {
  const entries = Array.from({ length: BATCH_LIMIT * 2 + 1 }, (_, index) => ({ term: { language: 'en', expression: `w${index}` }, judgment: 'known' }));
  const calls = [];
  const api = async (path, options) => {
    calls.push({ path, key: options.key, size: options.body?.entries.length });
    return { batchId: `batch-${calls.length}`, recorded: options.body?.entries.length ?? 1, unchanged: 0, changes: [] };
  };
  const receipt = await postJudgmentBatches(api, entries, 'save');
  assert.deepEqual(receipt, { batchIds: ['batch-1', 'batch-2', 'batch-3'], recorded: entries.length, unchanged: 0 });
  assert.deepEqual(calls.map(call => [call.key, call.size]), [['save:0', BATCH_LIMIT], ['save:1', BATCH_LIMIT], ['save:2', 1]]);
  assert.ok(calls.every(call => call.path === '/v1/known-words/judgment-batches'));
  calls.length = 0;
  await postJudgmentBatches(api, entries, 'save');
  assert.deepEqual(calls.map(call => call.key), ['save:0', 'save:1', 'save:2'], 'A retry replays the same batches.');
  calls.length = 0;
  await assert.rejects(postJudgmentBatches(api, entries, undefined), /Missing batch key/);
  await assert.rejects(postJudgmentBatches(api, entries, ['save']), /Missing batch key/);
  assert.equal(calls.length, 0);
  await undoJudgmentBatches(api, ['a/b', 'c'], 'undo');
  assert.deepEqual(calls.map(call => [call.path, call.key]), [
    ['/v1/known-words/judgment-batches/c/undo', 'undo:1'], ['/v1/known-words/judgment-batches/a%2Fb/undo', 'undo:0'],
  ]);
  await assert.rejects(undoJudgmentBatches(api, ['c'], ''), /Missing undo key/);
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
  // By default, the API's limits (APIReadingLimits): 10,000 blocks and 1,000,000 code units.
  const many = Array.from({ length: 10001 }, (_, index) => ({ id: `m${index}`, text: 'x' }));
  assert.deepEqual(plain(model.requests(many).map(list => list.length)), [10000, 1]);
  const long = [{ id: 'a', text: 'x'.repeat(600000) }, { id: 'b', text: 'x'.repeat(400000) }, { id: 'c', text: 'x' }];
  assert.deepEqual(ids(model.requests(long)), [['a', 'b'], ['c']]);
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

test('caption tracks are ranked as the app ranks them: human, untranslated name, exact region, then order', () => {
  const tracks = [
    { baseUrl: '/t?1', languageCode: 'es', kind: 'recognized', name: 'Español (generados automáticamente)', vssId: 'a.es' },
    { baseUrl: '/t?2', languageCode: 'es-419', kind: 'captions', name: 'Español (Latinoamérica)', vssId: '.es-419' },
    { baseUrl: '/t?3', languageCode: 'es', kind: 'captions', name: 'Spanish (translated)', vssId: '.es.tr' },
    { baseUrl: '/t?4', languageCode: 'ES', kind: 'captions', name: 'Español', vssId: '.es' },
    { baseUrl: '/t?5', languageCode: 'es', kind: 'captions', name: 'Español (España)', vssId: '.es.ES' },
  ];
  const chosen = captionTracksFor(tracks, 'es');
  assert.deepEqual(chosen.map(track => track.vssId), ['.es', '.es.ES', '.es-419', '.es.tr'],
    'Exact-language human tracks keep YouTube\'s order; the cap drops the recognized track last.');
  assert.deepEqual(chosen[0], tracks[3], 'Each track keeps its name and vssId, which tell same-language variants apart.');
  assert.deepEqual(captionTracksFor(tracks, 'es-419').map(track => track.vssId), ['.es-419', '.es', '.es.ES', '.es.tr']);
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

test('the toolbar popup offers Start only for a paired companion on a web page with a language to read', () => {
  const web = { id: 4, url: 'https://example.org/novel' };
  const ready = { token: 't', grant: { client: {} }, tab: web, locale: 'en-US' };
  assert.deepEqual(popupState({}), { done: true, status: 'Connect the companion to NeoAnki2 to start reading.', connect: true,
    connectLabel: 'Connect to NeoAnki2' }, 'An unpaired companion offers to connect.');
  assert.deepEqual(popupState({ token: 't', tab: web }), { done: false }, 'Next, the popup checks the grant.');
  const revoked = popupState({ token: 't', tab: web, grant: { error: { status: 401, message: 'Access was revoked or expired. Open Settings and connect again.' } } });
  assert.deepEqual(revoked, { done: true, status: 'Access was revoked or expired. Open Settings and connect again.', kind: 'error', connect: true },
    'Revoked access offers Settings and no Start.');
  assert.equal(popupState({ ...ready, grant: { error: { status: 403, message: 'Denied.' } } }).connect, true);
  const offline = popupState({ ...ready, grant: { error: { message: 'Could not reach NeoAnki2.' } } });
  assert.deepEqual([offline.status, offline.kind, offline.connect, offline.pair], ['Could not reach NeoAnki2.', 'error', false, undefined]);
  for (const tab of [{ id: 5, url: 'chrome-extension://companion/settings.html' }, { id: 6, url: 'chrome://settings' }, { url: 'https://example.org/' }, undefined]) {
    assert.deepEqual(popupState({ ...ready, tab }), { done: true, status: 'Open a web page to read it with NeoAnki2.' }, 'The companion\'s own tab can\'t be read.');
  }
  assert.deepEqual(popupState(ready), { done: false }, 'Next, the popup reads the tab\'s mode, the pairs, and the page\'s languages.');
  const pairs = [{ learningLanguage: 'en', meaningLanguage: 'en' }, { learningLanguage: 'ja', meaningLanguage: 'en' }];
  assert.deepEqual(popupState({ ...ready, pairs, languages: { detected: 'en', declared: 'en' } }),
    { done: true, setup: false, status: '', pair: { language: 'en', meaningLanguage: 'en' } }, 'The page\'s pair starts; setup stays hidden.');
  const on = { origin: 'https://example.org', language: 'ja', meaningLanguage: 'en' };
  assert.deepEqual(popupState({ ...ready, mode: on, pairs, languages: { detected: 'en' } }), { done: true, setup: false, mode: on },
    'A tab already reading offers Stop.');
  assert.deepEqual(popupState({ ...ready, pairs: [pairs[1]], languages: { detected: 'en' } }), { done: true, setup: false, status: '',
    choices: [{ language: 'ja', meaningLanguage: 'en' }], detected: 'en' }, 'An unpaired page offers the pairs instead of Start.');
  assert.deepEqual(popupState({ ...ready, pairs: [], languages: { declared: 'uk' } }), { done: true, setup: true, status: '',
    pair: { language: 'uk', meaningLanguage: 'en' } }, 'Without pairs, the page is read in the browser\'s language and Settings is suggested.');
  assert.deepEqual(popupState({ ...ready, pairs: [], languages: {} }), { done: true, setup: true, status: 'NeoAnki2 couldn\'t tell this page\'s language.' });
});
