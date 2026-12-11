import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { readFileSync } from 'node:fs';
import { allPages, apiBase, APIError, applyAutofill, BASIC_ID, BATCH_LIMIT, batchKeys, basicFields, capabilities, DictionaryLookup, emptyDraft, hasCapabilities, makeAPI, PLACEMENT_CAPABILITIES, postJudgmentBatches, READING_ANALYSIS, READING_CAPABILITIES, READING_UPDATE, readSelection, renderEntry, requireCapabilities, revokeClient, safeSource, saveDraft, undoJudgmentBatches, wellFormed } from '../core.js';

// reading-model.js is a classic script for content scripts; load it the way Chrome does.
const readingModel = () => {
  const context = vm.createContext({});
  vm.runInContext(readFileSync(new URL('../reading-model.js', import.meta.url), 'utf8'), context);
  return context.NeoAnkiReadingModel;
};
const model = readingModel();
// Values from the script's realm have other prototypes; compare their JSON.
const plain = value => JSON.parse(JSON.stringify(value));

const fields = { itemTypeId: BASIC_ID, frontId: 'front-id', backId: 'back-id' };
const config = { port: 8766, token: 'fixture-token', clientId: 'fixture-client' };
const entry = (word = 'їжак 🦔') => ({
  canonicalForm: { text: { value: word } }, forms: [{ text: { value: word } }, { text: { value: 'hedgehogs' } }],
  pronunciations: [{ representations: [{ text: { _0: { value: 'ˈhɛdʒhɒɡ' } } }, { audio: { _0: { path: 'ignored.mp3' } } }] }],
  senses: [{ definitions: [{ text: { value: 'A hedgehog.' } }, { text: { value: 'A hedgehog.' } }] }],
});
const basic = () => ({ id: BASIC_ID, fields: [
  { id: fields.frontId, name: 'Front', type: 'text', isRequired: true },
  { id: fields.backId, name: 'Back', type: 'text', isRequired: true },
], templates: [{ interaction: 'reveal', prompt: [{ source: { kind: 'field', fieldId: fields.frontId } }],
  answer: [{ source: { kind: 'field', fieldId: fields.backId } }] }] });
const deferred = () => { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; };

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

test('Basic must generate an ordinary front/back reveal card', () => {
  assert.deepEqual(basicFields([basic()]), fields);
  const restored = { ...basic(), id: 'restored-basic', name: 'Basic' };
  assert.equal(basicFields([restored]).itemTypeId, 'restored-basic');
  assert.throws(() => basicFields([]), /Basic/);
  const missingCard = basic(); missingCard.templates = [];
  assert.throws(() => basicFields([missingCard]), /reveal/);
  const conditional = basic(); conditional.templates[0].generateWhen = { kind: 'fieldEmpty', fieldId: fields.frontId };
  assert.throws(() => basicFields([conditional]));
  const extraRequired = basic(); extraRequired.fields.push({ id: 'extra', name: 'Image', type: 'image', isRequired: true });
  assert.throws(() => basicFields([extraRequired]));
});

test('dictionary rendering matches Swift text enum encoding and deduplicates', () => {
  assert.equal(renderEntry(entry()), 'їжак 🦔\nhedgehogs\n\nˈhɛdʒhɒɡ\n\nA hedgehog.');
});

test('autofill preserves manual edits, but can replace its own last suggestion', () => {
  const draft = emptyDraft();
  assert.ok(applyAutofill(draft, 'suggestion'));
  assert.ok(applyAutofill(draft, 'new suggestion'));
  draft.back = 'my translation';
  assert.equal(applyAutofill(draft, 'late suggestion'), false);
  assert.equal(draft.back, 'my translation');
  draft.back = '';
  assert.ok(applyAutofill(draft, 'selected suggestion'));
});

test('one exact dictionary match autofills and encodes Unicode', async () => {
  const completed = deferred(); const paths = [];
  const lookup = new DictionaryLookup(async path => { paths.push(path); return { data: [entry()] }; }, result => {
    if (result.automaticText) completed.resolve(result);
  }, 0);
  lookup.search(' їжак 🦔 ', 'uk/pack');
  const result = await completed.promise;
  assert.equal(result.automaticText, renderEntry(entry()));
  assert.equal(paths.length, 1);
  assert.match(paths[0], /uk%2Fpack\/entries\?query=%D1%97/);
});

test('ambiguous exact matches are suggestions without autofill', async () => {
  const completed = deferred();
  const lookup = new DictionaryLookup(async () => ({ data: [entry('bank'), entry('bank')] }), result => {
    if (result.entries.length) completed.resolve(result);
  }, 0);
  lookup.search('bank', 'pack');
  assert.equal((await completed.promise).automaticText, null);
});

test('prefix fallback suggests matches without automatic selection', async () => {
  const completed = deferred(); const paths = [];
  const lookup = new DictionaryLookup(async path => {
    paths.push(path); return { data: path.endsWith('mode=exact') ? [] : [entry()] };
  }, result => { if (result.entries.length) completed.resolve(result); }, 0);
  lookup.search('їж', 'pack');
  assert.equal((await completed.promise).automaticText, null);
  assert.equal(paths.length, 2);
  assert.match(paths[1], /mode=prefix$/);
});

test('stale dictionary results never replace the new query', async () => {
  const firstStarted = deferred(), firstResponse = deferred(), completed = deferred();
  const published = [];
  const lookup = new DictionaryLookup(async path => {
    if (path.includes('query=first&')) { firstStarted.resolve(); return firstResponse.promise; }
    return { data: [entry('second')] };
  }, result => {
    published.push(result);
    if (result.automaticText?.startsWith('second')) completed.resolve();
  }, 0);
  lookup.search('first', 'pack'); await firstStarted.promise;
  lookup.search('second', 'pack'); await completed.promise;
  firstResponse.resolve({ data: [entry('first')] });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(published.filter(result => result.automaticText).length, 1);
});

test('missing packs and failed lookup leave manual entry available', async () => {
  const published = [];
  const failed = deferred();
  const lookup = new DictionaryLookup(async () => { throw new Error('offline'); }, result => {
    published.push(result); if (result.message.includes('unavailable')) failed.resolve(result);
  }, 0);
  lookup.search('word', '');
  assert.match(published[0].message, /type an answer/);
  lookup.search('word', 'pack');
  assert.match((await failed.promise).message, /type an answer/);
});

test('draft is durable before POST and ambiguous retries reuse the exact identity and body', async () => {
  const draft = { ...emptyDraft('deck-id'), front: 'їжак 🦔', back: 'A hedgehog.', source: { title: 'Page', url: 'https://example.org/watch?v=1' } };
  const calls = [];
  let durable;
  const persist = async () => { durable = structuredClone(draft); };
  const api = async (path, request) => {
    assert.deepEqual(durable.pending.body, request.body);
    calls.push(structuredClone(request));
    if (calls.length === 1) throw new Error('Connection lost after commit');
    return { cardIds: ['card'] };
  };
  await assert.rejects(saveDraft(draft, fields, config, persist, api));
  draft.front = 'would otherwise create a duplicate';
  await saveDraft(draft, fields, config, persist, api);
  assert.deepEqual(calls[0], calls[1]);
  assert.equal(calls[0].body.fields[0].value.text, 'їжак 🦔');
  assert.equal(calls[0].body.deckId, 'deck-id');
  assert.equal(calls[0].body.fields[1].value.text, 'A hedgehog.', 'The page is the item source, not part of the answer.');
  assert.equal(calls[0].body.source.title, 'Page');
  assert.equal(calls[0].body.source.url, 'https://example.org/watch?v=1');
  assert.ok(!Number.isNaN(Date.parse(calls[0].body.source.capturedAt)));
});

test('no POST occurs if storage fails or a pending connection changed', async () => {
  const draft = { ...emptyDraft(), front: 'word', back: 'meaning' };
  let posts = 0;
  const api = async () => { posts++; };
  await assert.rejects(saveDraft(draft, fields, config, async () => { throw new Error('full'); }, api));
  assert.equal(posts, 0);
  await assert.rejects(saveDraft(draft, fields, { ...config, clientId: 'new' }, async () => {}, api), /another connection/);
  assert.equal(posts, 0);
});

test('definite rejection unlocks the draft only after confirming its UUID is absent', async () => {
  const draft = { ...emptyDraft(), front: 'word', back: 'My authored answer' };
  const writes = [];
  const calls = [];
  await assert.rejects(saveDraft(draft, fields, config, async () => writes.push(structuredClone(draft)), async (path, options) => {
    calls.push({ path, method: options?.method });
    throw new APIError(options?.method === 'POST' ? 422 : 404);
  }));
  assert.equal(draft.pending, null);
  assert.equal(draft.back, 'My authored answer');
  assert.equal(writes.at(-1).pending, null);
  assert.match(calls[1].path, /^\/v1\/items\/[0-9a-f-]+$/);
});

test('failed rejection probe retains the immutable pending save', async () => {
  const draft = { ...emptyDraft(), front: 'word', back: 'meaning' };
  await assert.rejects(saveDraft(draft, fields, config, async () => {}, async (path, options) => {
    if (options?.method === 'POST') throw new APIError(422);
    throw new Error('connection lost');
  }));
  assert.ok(draft.pending);
});

test('source URLs accept web pages only', () => {
  assert.equal(safeSource({ url: 'chrome://settings', title: 'Private' }), null);
  assert.equal(safeSource({ url: 'javascript:alert(1)' }), null);
  assert.equal(safeSource({ url: 'file:///private/path' }), null);
  assert.deepEqual(safeSource({ url: 'https://example.org/path', title: '<b>Title</b>' }), { url: 'https://example.org/path', title: '<b>Title</b>' });
});

test('capture handles page selection, text inputs, and excludes password values', () => {
  const capture = element => vm.runInNewContext(`(${readSelection.toString()})()`, {
    document: { activeElement: element, title: 'Test page' },
    window: { getSelection: () => ({ toString: () => ' їжак 🦔 ' }) }, location: { href: 'https://example.org/' },
  });
  assert.equal(capture(null).text, 'їжак 🦔');
  assert.equal(capture({ tagName: 'TEXTAREA', value: 'the chosen word', selectionStart: 4, selectionEnd: 10 }).text, 'chosen');
  assert.equal(capture({ tagName: 'INPUT', type: 'password', value: 'never-capture', selectionStart: 0, selectionEnd: 13 }).text, 'їжак 🦔');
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

test('bulk judgments chunk at 20,000, keep their keys, and undo in reverse', async () => {
  const entries = Array.from({ length: BATCH_LIMIT * 2 + 1 }, (_, index) => ({ term: { language: 'en', expression: `w${index}` }, judgment: 'known' }));
  let counter = 0;
  const keys = batchKeys(entries.length, () => `key-${counter++}`);
  assert.deepEqual(keys, ['key-0', 'key-1', 'key-2']);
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
  assert.ok(READING_CAPABILITIES.includes(READING_ANALYSIS) && PLACEMENT_CAPABILITIES.includes(READING_ANALYSIS));
  await assert.rejects(requireCapabilities(outdated, READING_CAPABILITIES, READING_UPDATE, fetcher),
    /^Error: Update NeoAnki2 to use Reading Mode\.$/);
  advertised = [...PLACEMENT_CAPABILITIES];
  await requireCapabilities(outdated, READING_CAPABILITIES, 'unused', fetcher);
  assert.equal(calls, 2, 'An insufficient answer is checked again, so updating the app takes effect');
  assert.equal(await hasCapabilities(outdated, PLACEMENT_CAPABILITIES, fetcher), true);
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
