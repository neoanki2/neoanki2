import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { readFileSync } from 'node:fs';
import { allPages, apiBase, APIError, applyAutofill, BASIC_ID, BATCH_LIMIT, batchKeys, basicFields, capabilities, DictionaryLookup, emptyDraft, FUNCTION_WORD_NO_MEANING, functionWord, hasCapabilities, hasClosedClassEntry, isUkrainianDefinition, makeAPI, oneClickEntries, onlyOtherCapitalization, writtenLike, PLACEMENT_CAPABILITIES, postJudgmentBatches, rankedEntries, READING_CAPABILITIES, readingDefinitions, readSelection, renderEntry, requireCapabilities, revokeClient, safeSource, saveDraft, undoJudgmentBatches } from '../core.js';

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

test('Ukrainian grammar fragments cannot be suggested as meanings', () => {
  for (const header of ['а, е.', 'а́, е́.', 'а. е.', 'я, є.', '-о́ва, -о́ве:', 'и, ж.', 'ч. і ж.', ').', 'па́ра² 1).']) {
    assert.equal(isUkrainianDefinition(header), false, header);
  }
  for (const gloss of ['Сажа.', 'Так.', 'Який коптить.', 'ж., розм. Молода людина.', 'Див. застрява́ти.']) {
    assert.equal(isUkrainianDefinition(gloss), true, gloss);
  }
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

test('match keys mirror NeoAnkiCore for every shared vector', () => {
  const fixture = JSON.parse(readFileSync(new URL('../../../NeoAnkiCore/Tests/Fixtures/vocabulary-match-keys.json', import.meta.url), 'utf8'));
  assert.ok(fixture.vectors.length > 10);
  for (const vector of fixture.vectors) {
    assert.equal(model.matchKey(vector.input, vector.language), vector.key, `${vector.language}: ${vector.input}`);
  }
  assert.equal(model.matchKey('a\u00a0b\u3000c', 'en'), 'a b c', 'Unicode spaces collapse like Swift');
  assert.equal(model.matchKey('a\ufeffb', 'en'), 'a\ufeffb', 'A zero-width no-break space is not whitespace in Swift');
});

test('snapshot states mirror VocabularySnapshot.state(of:lemmas:)', () => {
  const snapshot = { version: '1', language: 'uk',
    expressions: { 'книжки': 'known', 'київ': 'known', 'мати': 'learning', 'мама': 'unfamiliar', 'нато': 'ignored', 'знову': 'unassessed' },
    lemmas: { 'книжка': 'known', 'мати': 'learning', 'нато': 'ignored', 'бути': 'known' } };
  assert.equal(model.stateFor(snapshot, 'Ки́їв'), 'known', 'The spelling itself wins, after stress marks are removed');
  assert.equal(model.stateFor(snapshot, 'книжку', ['кни́жка']), 'known');
  assert.equal(model.stateFor(snapshot, 'книжкою'), 'unassessed', 'Without dictionary forms only spellings match');
  assert.equal(model.stateFor(snapshot, 'мамі', ['мати', 'мама']), 'learning', 'Any learning form makes the word learning');
  assert.equal(model.stateFor(snapshot, 'буде', ['бути', 'будувати']), 'unassessed', 'Every form must be known or ignored');
  assert.equal(model.stateFor(snapshot, 'нату', ['нато']), 'ignored');
  assert.equal(model.stateFor(snapshot, 'нату', ['нато', 'бути']), 'known');
  assert.equal(model.stateFor(snapshot, 'знову', ['бути']), 'unassessed', 'A listed spelling is never overridden by its forms');
  assert.equal(model.stateFor({ language: 'en', expressions: {}, lemmas: {} }, 'constructor'), 'unassessed');
  assert.equal(model.stateFor({ language: 'en', expressions: {}, lemmas: {} }, 'word', ['toString']), 'unassessed');
});

test('English Reading Mode recognizes inflections of known words', () => {
  const known = 'be have go day fish take tell catch order parent boy run stop city happy big nice agree box go you i we do can will say'.split(' ');
  const snapshot = { language: 'en', expressions: model.record({ glass: 'known', mile: 'learning', grass: 'ignored', ban: 'unfamiliar' }),
    lemmas: model.record(Object.fromEntries(known.map(word => [word, 'known']))) };
  // Irregular forms come from a pack with morphology.
  assert.equal(model.stateFor(snapshot, 'was', ['be']), 'known');
  assert.equal(model.stateFor(snapshot, 'had', ['have']), 'known');
  assert.equal(model.stateFor(snapshot, 'told', ['tell']), 'known');
  // Regular forms follow the English rules, even when a pack lists the word as its own entry.
  for (const [word, forms = []] of [['days', ['days']], ['fished'], ['taking', ['taking']], ['orders'], ['parents'], ["boy's"],
    ['Boy’s'], ["parents'"], ['running'], ['stopped'], ['cities'], ['happier'], ['happiest'], ['bigger'], ['nicest'],
    ['agreed'], ['boxes'], ['goes'], ['Days'], ['glasses']]) {
    assert.equal(model.stateFor(snapshot, word, forms), 'known', word);
  }
  // A form a pack lists under several entries is known when any entry is known.
  assert.equal(model.stateFor(snapshot, 'said', ['said', 'say']), 'known', 'said: the adjective and "say"');
  assert.equal(model.stateFor(snapshot, 'banned', ['ban', 'say']), 'unassessed', 'A not-known entry blocks the others');
  // Contractions follow their first word.
  for (const word of ['You’re', "you're", "I'm", "we've", "don't", "can't", "won't", "you'll", "I'd"]) {
    assert.equal(model.stateFor(snapshot, word), 'known', word);
  }
  assert.equal(model.stateFor(snapshot, "they're"), 'unassessed', 'An unknown first word stays unassessed');
  assert.equal(model.stateFor(snapshot, 'miles'), 'learning', 'A learning base makes the form learning');
  assert.equal(model.stateFor(snapshot, 'grasses'), 'unassessed', 'A rule never makes a word ignored');
  assert.equal(model.stateFor(snapshot, 'bans'), 'unassessed', 'A rule never makes a word not known');
  for (const word of ['glowed', 'lanterns', 'unknowns', 'jumping']) assert.equal(model.stateFor(snapshot, word), 'unassessed', word);
  // Words that only look inflected keep their own state.
  const lookalikes = { language: 'en', expressions: model.record(),
    lemmas: model.record(Object.fromEntries('bu bo ba hi thi new even not hop car the she see bee for let sum numb'.split(' ').map(word => [word, 'known']))) };
  for (const word of ['bus', 'boss', 'bass', 'this', 'his', 'news', 'evening', 'notes', 'noted', 'hoping', 'cares', 'caring',
    'thing', 'shed', 'seed', 'being', 'forest', 'letter', 'summer', 'number']) {
    assert.equal(model.stateFor(lookalikes, word), 'unassessed', word);
  }
  assert.deepEqual(plain(model.englishBases('taking')), ['take'], 'A one-syllable stem gets its silent e back');
  assert.ok(model.englishBases('running').includes('run'));
  assert.ok(model.englishBases('hoping').includes('hope') && !model.englishBases('hoping').includes('hop'));
  // A pack form that is not yet known still lets a rule settle the word, but an unknown base does not.
  assert.equal(model.stateFor(snapshot, 'fishes', ['fishes']), 'known');
  // Other languages keep the strict dictionary-form rule.
  const spanish = { language: 'es', expressions: model.record(), lemmas: model.record({ casa: 'known', día: 'known' }) };
  assert.equal(model.stateFor(spanish, 'casas'), 'unassessed');
  assert.equal(model.stateFor(spanish, 'días', ['día']), 'known');
  const ukrainian = { language: 'uk', expressions: model.record(), lemmas: model.record({ day: 'known' }) };
  assert.equal(model.stateFor(ukrainian, 'days'), 'unassessed');
  // Coverage counts the same states the underlines show.
  const words = ['days', 'fished', 'lanterns', 'was'].map(key => ({ key, state: model.stateFor(snapshot, key, key === 'was' ? ['be'] : []) }));
  assert.deepEqual(plain(model.coverage(words)), { counted: 4, known: 3, newWords: 1, percent: 75 });
});

test('Reading Mode asks packs for the page language for dictionary forms', () => {
  const packs = [
    { id: 'sum.uk', languages: ['uk'], capabilities: ['lexicon', 'morphology'] },
    { id: 'oewn.en.2025', languages: ['en'], capabilities: ['lexicon', 'pronunciation', 'morphology', 'corpus'] },
    { id: 'glossary.en', languages: ['en-GB'], capabilities: ['lexicon'] },
    { id: 'wiktionary.en', languages: ['en', 'es'], capabilities: ['morphology'] },
  ];
  assert.deepEqual(plain(model.formsPacks(packs, 'sum.uk', 'en')), ['oewn.en.2025', 'wiktionary.en'],
    'A selected pack for another language is skipped');
  assert.deepEqual(plain(model.formsPacks(packs, 'sum.uk', 'uk')), ['sum.uk'], 'A selected pack with morphology is enough');
  assert.deepEqual(plain(model.formsPacks(packs, 'glossary.en', 'en_US')), ['glossary.en', 'oewn.en.2025', 'wiktionary.en'],
    'A selected pack without morphology is joined by packs that have it');
  assert.deepEqual(plain(model.formsPacks(packs, '', 'es')), ['wiktionary.en']);
  assert.deepEqual(plain(model.formsPacks(packs, 'sum.uk', 'fr')), []);
  assert.deepEqual(plain(model.formsPacks(packs, 'glossary.en', 'en', 2)), ['glossary.en', 'oewn.en.2025']);
  assert.deepEqual(plain(model.formsPacks(null, 'sum.uk', 'uk')), []);
});

test('words named like Object properties never read inherited values', () => {
  const empty = { language: 'en', expressions: {}, lemmas: {} };
  // A pack reply that lists neither word; plain lookups would return Object.prototype members.
  const reply = JSON.parse('{"cat": ["cat"]}');
  for (const word of ['constructor', '__proto__', 'toString', 'hasOwnProperty']) {
    const forms = model.formsIn(reply, word);
    assert.deepEqual(plain(forms), [], word);
    assert.equal(model.stateFor(empty, word, forms), 'unassessed', word);
    assert.equal(model.stateFor(empty, word, ({})[word]), 'unassessed', `${word} with a non-array candidate`);
  }
  const listed = JSON.parse('{"__proto__": ["__proto__"], "constructor": "nope"}');
  assert.deepEqual(plain(model.formsIn(listed, '__proto__')), ['__proto__']);
  assert.deepEqual(plain(model.formsIn(listed, 'constructor')), [], 'Only arrays are dictionary forms');
  assert.equal(model.formsIn(undefined, 'constructor').length, 0);
  // Snapshot maps from JSON may list these words; a prototype-free copy can also record them.
  const snapshot = { language: 'en', expressions: model.record(JSON.parse('{"__proto__": "known"}')), lemmas: model.record() };
  assert.equal(model.stateFor(snapshot, '__proto__'), 'known');
  snapshot.expressions.constructor = 'ignored';
  assert.equal(model.stateFor(snapshot, 'constructor'), 'ignored');
  snapshot.lemmas.__proto__ = 'learning';
  assert.equal(model.lookup(snapshot.lemmas, '__proto__'), 'learning');
  assert.equal(model.stateFor(snapshot, 'protos', ['__proto__']), 'learning');
  assert.equal(model.lookup({}, 'constructor'), undefined);
});

test('placement words drop stress marks only where match keys do', () => {
  assert.equal(model.withoutStress('кни́жка', 'uk'), 'книжка');
  assert.equal(model.withoutStress('Сло̀во', 'uk-UA'), 'Слово', 'Case stays as in the dictionary');
  assert.equal(model.withoutStress('молоко́', 'ru'), 'молоко');
  assert.equal(model.withoutStress('сло́ва', 'be'), 'слова');
  assert.equal(model.withoutStress('й', 'uk'), 'й', 'Letters built with other marks survive');
  assert.equal(model.withoutStress('ёж', 'ru'), 'ёж');
  assert.equal(model.withoutStress('Cáfé', 'fr'), 'Cáfé', 'Other languages keep their accents');
  assert.equal(model.withoutStress('à', 'it'), 'à');
  assert.equal(model.matchKey(model.withoutStress('Кни́жка', 'uk'), 'uk'), model.matchKey('Кни́жка', 'uk'));
});

test('Greek sigma matches in every position', () => {
  assert.equal(model.matchKey('ΟΔΟΣ', 'el'), model.matchKey('οδος', 'el'));
  assert.equal(model.matchKey('Σοφός', 'el'), 'σοφόσ');
  assert.equal(model.matchKey('ς', 'en'), 'σ', 'Every language maps final sigma');
});

test('numbers and symbols are not countable words', () => {
  assert.equal(model.isCountableWord('книга'), true);
  assert.equal(model.isCountableWord('3D'), true);
  assert.equal(model.isCountableWord('2024'), false);
  assert.equal(model.isCountableWord('1,000'), false);
  assert.equal(model.isCountableWord({ segment: 'word', isWordLike: false }), false);
  const segments = Array.from(new Intl.Segmenter('en', { granularity: 'word' }).segment('In 2024, 12 cats sat.'));
  assert.deepEqual(segments.filter(model.isCountableWord).map(value => value.segment), ['In', 'cats', 'sat']);
});

// Segmenter-like pieces from 'a|b|c' (no gaps), or several runs from 'a|b c|d'.
const pieces = text => {
  const result = [];
  let index = 0;
  for (const [position, run] of text.split(' ').entries()) {
    if (position) index++;
    for (const segment of run.split('|')) { result.push({ segment, index, isWordLike: true }); index += segment.length; }
  }
  return result;
};
const joinedWords = (text, forms, marked = () => false) => plain(model.japaneseWords(pieces(text), key => forms[key], marked)
  .map(value => value.segment));

test('Japanese: segmenter pieces join into the dictionary words the pack resolves', () => {
  const forms = { 食べました: ['食べる'], 云った: ['云う'], 下人: ['下人'], 行かない: ['行く'], 分からない: ['分かる'],
    抜かした: ['抜かす'], 飛びかかって: ['飛びかかる'], かかって: ['掛かる'], よかった: ['良い'], かった: ['買う'], 食べ: ['食べる'],
    私: ['私'], 行く: ['行く'], 腰: ['腰'], 腰を抜かした: ['腰を抜かす'], 事: ['事'], ある: ['有る'], 事がある: ['事がある'],
    なって: ['成る'], になって: ['担う'], して: ['為る'], をして: ['をして'], ないと: ['ないと'], ない: ['無い'], これ: ['此れ'],
    これは: ['これは'], 使った: ['使う'], 可愛がって: ['可愛がる'], 可愛: ['可愛'], って: ['って'], なかなか: ['中々'],
    手: ['手'], 振ったら: ['振る'], 手を振ったら: ['手を振る'], 仲: ['仲'], よく: ['良い'], 仲がよく: ['仲がいい'] };
  // Conjugations and compounds become one word: the fewest pieces left outside any word, then the fewest words.
  assert.deepEqual(joinedWords('食|べ|ま|した', forms), ['食べました']);
  assert.deepEqual(joinedWords('云|っ|た', forms), ['云った']);
  assert.deepEqual(joinedWords('下|人', forms), ['下人']);
  // Pieces that look like particles inside a conjugation stay in it.
  assert.deepEqual(joinedWords('行|か|ない', forms), ['行かない']);
  assert.deepEqual(joinedWords('分|から|ない', forms), ['分からない']);
  assert.deepEqual(joinedWords('抜|か|した', forms), ['抜かした']);
  assert.deepEqual(joinedWords('飛び|か|かって', forms), ['飛びかかって']);
  assert.deepEqual(joinedWords('可愛|が|って', forms), ['可愛がって'], 'って here is an ending, not a word');
  // A sentence-final particle may begin a word; a case particle before a word is its own piece.
  assert.deepEqual(joinedWords('よ|かっ|た', forms), ['よかった']);
  assert.deepEqual(joinedWords('に|なっ|て', forms), ['に', 'なって'], 'not 担う');
  assert.deepEqual(joinedWords('を|して', forms), ['を', 'して']);
  // Phrases are not joined across particles: 私は|行く, 腰を抜かした, 事がある, 手を振ったら, 仲がよく.
  assert.deepEqual(joinedWords('私|は|行く', { ...forms, は行く: ['羽行く'], 私は: ['私は'] }), ['私', 'は', '行く']);
  assert.deepEqual(joinedWords('腰|を|抜|か|した', forms), ['腰', 'を', '抜かした']);
  assert.deepEqual(joinedWords('事|が|ある', forms), ['事', 'が', 'ある']);
  assert.deepEqual(joinedWords('手|を|振っ|たら', forms), ['手', 'を', '振ったら']);
  assert.deepEqual(joinedWords('仲|が|よく', forms), ['仲', 'が', 'よく']);
  // A span ending with a particle is not a word: ない|と, これ|は.
  assert.deepEqual(joinedWords('ない|と', forms), ['ない', 'と']);
  assert.deepEqual(joinedWords('これ|は', forms), ['これ', 'は']);
  // An ending fused with the particle after it is split there, and rejoins when the whole is a word.
  assert.deepEqual(joinedWords('使|っ|たか', forms), ['使った', 'か']);
  assert.deepEqual(joinedWords('なかなか', forms), ['なかなか']);
  // A particle fused with kanji is split off too (上の, 一方で, が解, と同時に) and rejoins a word (確かに).
  const kanji = { 上: ['上'], 一方: ['一方'], 同時: ['同時'], 確か: ['確か'], 確かに: ['確かに'] };
  assert.deepEqual(joinedWords('上の', kanji), ['上', 'の']);
  assert.deepEqual(joinedWords('一方で', kanji), ['一方', 'で']);
  assert.deepEqual(joinedWords('と同時に', kanji), ['と', '同時', 'に']);
  assert.deepEqual(joinedWords('確かに', kanji), ['確かに']);
  assert.deepEqual(joinedWords('もの', { もの: ['物'] }), ['もの'], 'Kana words ending like a particle stay whole.');
  // Runs separated by a gap never join; unknown pieces stay as they are.
  assert.deepEqual(joinedWords('云|っ た', forms), ['云', 'っ', 'た']);
  assert.deepEqual(joinedWords('勘|太郎', {}), ['勘', '太郎']);
  // Before the pack answers, the pieces are shown as the segmenter cut them.
  assert.deepEqual(joinedWords('食|べ|ま|した', {}), ['食', 'べ', 'ま', 'した']);
  // A span the reader marked as written counts as a word even without dictionary forms.
  assert.deepEqual(joinedWords('勘|太郎', {}, text => text === '勘太郎'), ['勘太郎']);
  // Index and text stay aligned with the page for the highlighted ranges.
  assert.deepEqual(plain(model.japaneseWords(pieces('下|人|は|云|っ|た'), key => forms[key])),
    [{ segment: '下人', index: 0, isWordLike: true }, { segment: 'は', index: 2, isWordLike: true }, { segment: '云った', index: 3, isWordLike: true }]);
});

test('Japanese: the spans Reading Mode asks about, and particles left out of vocabulary', () => {
  // No word begins with a small kana, so った is not asked.
  assert.deepEqual(plain(model.japaneseSpans(pieces('云|っ|た は'))), ['云っ', '云った']);
  // Up to twelve pieces and twelve characters (kana pieces split into characters).
  assert.equal(plain(model.japaneseSpans(pieces('a|b|c|d|e|f|g|h|i|j|k|l|m'))).includes('abcdefghijkl'), true);
  assert.equal(plain(model.japaneseSpans(pieces('a|b|c|d|e|f|g|h|i|j|k|l|m'))).includes('abcdefghijklm'), false);
  assert.equal(plain(model.japaneseSpans(pieces('一二三四五六|七八九十一二|三'))).includes('一二三四五六七八九十一二三'), false);
  // Fused endings are asked without their particle.
  assert.ok(plain(model.japaneseSpans(pieces('使|っ|たか'))).includes('使った'));
  for (const particle of ['の', 'は', 'が', 'を', 'に', 'で', 'と', 'も', 'から', 'まで']) {
    assert.equal(model.isCountableWord(particle, 'ja'), false, particle);
    assert.equal(model.isCountableWord({ segment: particle, isWordLike: true }, 'ja-JP'), false, particle);
  }
  assert.equal(model.isCountableWord('の', 'en'), true, 'Only Japanese pages leave particles out.');
  for (const word of ['っ', '食べました', '下人', 'ある']) assert.equal(model.isCountableWord(word, 'ja'), true, word);
});

test('coverage counts known occurrences and leaves ignored words out', () => {
  const result = model.coverage([
    { key: 'the', state: 'known' }, { key: 'the', state: 'known' }, { key: 'cat', state: 'unassessed' },
    { key: 'cat', state: 'unassessed' }, { key: 'sat', state: 'learning' }, { key: 'zorblax', state: 'ignored' },
    { key: 'mat', state: 'unfamiliar' }, { key: 'on', state: 'known' },
  ]);
  assert.deepEqual(plain(result), { counted: 7, known: 3, newWords: 1, percent: 42 });
  assert.equal(model.coverage([]).percent, null);
  assert.equal(model.coverage([{ key: 'x', state: 'ignored' }]).percent, null);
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

test('a lemma is sent only when every exact dictionary entry agrees on one form', () => {
  const form = value => ({ canonicalForm: { text: { value } } });
  assert.equal(model.lemmaFromEntries([form('кни́жка'), form('книжка')], 'uk'), 'кни́жка');
  assert.equal(model.lemmaFromEntries([form('bank'), form('bank')], 'en'), 'bank');
  assert.equal(model.lemmaFromEntries([form('мати'), form('мама')], 'uk'), undefined);
  assert.equal(model.lemmaFromEntries([], 'uk'), undefined);
});

test('placement marks every band up to the first one known below 80%', () => {
  const bands = [{ end: 1000, sample: 20, known: 19 }, { end: 3000, sample: 20, known: 16 }, { end: 5000, sample: 20, known: 15 }, { end: 10000, sample: 20, known: 20 }];
  assert.equal(model.placementTarget(bands), 3000);
  assert.equal(model.placementTarget(bands, 2500), 2500);
  assert.equal(model.placementTarget([{ end: 1000, sample: 20, known: 15 }]), 0);
  assert.equal(model.placementTarget([]), 0);
  assert.deepEqual(plain(model.chunks([1, 2, 3, 4, 5], 2)), [[1, 2], [3, 4], [5]]);
});

test('capability checks ask the app once and explain an outdated app', async () => {
  let calls = 0;
  let advertised = ['vocabulary.known-words'];
  const fetcher = async url => { calls++; assert.match(url, /\/v1\/meta$/); return Response.json({ capabilities: advertised }); };
  const outdated = { port: 9101 };
  await assert.rejects(requireCapabilities(outdated, READING_CAPABILITIES, 'Update NeoAnki2 to use this version of Reading Mode.', fetcher),
    /Update NeoAnki2/);
  advertised = [...PLACEMENT_CAPABILITIES, 'vocabulary.dictionary-forms'];
  await requireCapabilities(outdated, READING_CAPABILITIES, 'unused', fetcher);
  assert.equal(calls, 2, 'An insufficient answer is checked again, so updating the app takes effect');
  assert.equal(await hasCapabilities(outdated, PLACEMENT_CAPABILITIES, fetcher), true);
  assert.equal((await capabilities(outdated, fetcher)).has('vocabulary.dictionary-forms'), true);
  assert.equal(calls, 2, 'A sufficient answer is cached');
  const offline = { port: 9102 };
  await assert.rejects(capabilities(offline, async () => { throw new TypeError('fetch failed'); }), /enable Local API/);
  assert.equal(await hasCapabilities(offline, READING_CAPABILITIES, fetcher), true, 'A failed check is not cached');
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

test('a page opened scrolled down segments and asks about the screen first', () => {
  // Thirty Japanese paragraphs, 40 px tall, in a 120 px viewport scrolled about 60% down:
  // paragraphs 18-21 are on screen. Reading Mode segments blocks nearest first, and asks about the screen's
  // keys first, in batches sent together from the top of the screen down, so it joins paragraph by paragraph.
  const segmenter = new Intl.Segmenter('ja', { granularity: 'word' });
  const text = index => `第${index}章、下人は門の下で雨やみを待っていたが、とうとう踏みつぶされてしまった。`;
  const paragraphs = Array.from({ length: 30 }, (_, index) => ({ index, text: text(index) }));
  const top = 725, height = 120;
  const distance = block => {
    const start = block.index * 40 - top, end = start + 40;
    return end <= 0 ? -end : Math.max(0, start - height);
  };
  const order = plain(model.nearestFirst(paragraphs, distance).map(block => block.index));
  assert.deepEqual(order.slice(0, 6), [18, 19, 20, 21, 17, 22]);
  const blocks = model.nearestFirst(paragraphs, distance).map(block => {
    const pieces = Array.from(segmenter.segment(block.text)).filter(piece => piece.isWordLike);
    return { index: block.index, visible: distance(block) === 0, top: block.index * 40 - top, words: pieces.map(piece => piece.segment),
      spans: [...new Set(model.japaneseSpans(pieces))] };
  });
  const asked = new Set();
  const next = () => {
    const batch = model.formsBatch(blocks, key => !asked.has(key), { screen: 40 });
    for (const key of batch.words) asked.add(key);
    return batch;
  };
  const onScreen = new Set(blocks.filter(block => block.visible).flatMap(block => [...block.words, ...block.spans]));
  const first = next();
  assert.equal(first.screen, true);
  assert.ok(first.words.length > 0 && first.words.every(key => onScreen.has(key)), 'Only the screen is asked first.');
  assert.deepEqual(new Set(first.words), onScreen, 'The first request asks about the whole screen.');
  assert.deepEqual(first.batches.flat(), first.words);
  assert.ok(first.batches.length >= 3 && first.batches.every(batch => batch.length <= 40), 'In several batches.');
  // From the top of the screen down: paragraph 18's keys come first, each block's shorter spans
  // before its longer ones.
  const own = index => blocks.find(block => block.index === index);
  const head = [...own(18).words, ...own(18).spans].filter((key, at, all) => all.indexOf(key) === at);
  assert.deepEqual(new Set(first.words.slice(0, head.length)), new Set(head));
  const long = first.words.indexOf('踏みつぶされてしまった');
  assert.ok(first.words.indexOf('待っていた') < long, 'Shorter spans come before longer ones.');
  const third = next();
  assert.equal(third.screen, false);
  assert.ok(third.words.length > 0 && third.words.every(key => !onScreen.has(key)));
  assert.equal(next().words.length, 0);
});

// Entries as packs return them: canonical spelling, part of speech, usage counts, and senses.
const lexical = (word, pos, { usage, senses = 1, labels = [], gloss = `${word} (${pos})`, language = 'en' } = {}) => ({
  language, canonicalForm: { text: { value: word }, grammaticalFeatures: [{ name: 'partOfSpeech', value: pos },
    ...(usage ? [{ name: 'neoanki.usageCount', value: String(usage) }] : [])] }, forms: [],
  senses: Array.from({ length: senses }, (_, index) => ({ labels, definitions: [{ text: { value: `${gloss} ${index + 1}`, language: 'en' } }] })),
});
const order = (entries, text, options) => rankedEntries(entries, text, options).map(entry =>
  `${entry.canonicalForm.text.value}:${entry.canonicalForm.grammaticalFeatures[0].value}`);

test('rankedEntries: form-of, other capitals, letters, case, then usage and senses', () => {
  const come = [lexical('come', 'noun', { usage: 36 }), lexical('come', 'verb', { usage: 4067, senses: 6 })];
  assert.deepEqual(order(come, 'come'), ['come:verb', 'come:noun']);
  // Older packs without usage counts: the entry with more senses.
  assert.deepEqual(order([lexical('see', 'noun'), lexical('see', 'verb', { senses: 6 })], 'see'), ['see:verb', 'see:noun']);
  // Sentence-initial capitals read as lowercase; inside a sentence and in all caps, the spelling wins.
  const he = [lexical('He', 'noun', { gloss: 'helium' }), lexical('he', 'noun', { labels: ['letter'] })];
  assert.deepEqual(order(he, 'He', { initial: true }), ['he:noun', 'He:noun']);
  assert.deepEqual(order(he, 'He'), ['He:noun', 'he:noun']);
  assert.deepEqual(order(he, 'he'), ['he:noun', 'He:noun']);
  const doing = [lexical('DO', 'noun'), lexical('do', 'noun', { usage: 22 }), lexical('do', 'verb', { usage: 13272 })];
  assert.deepEqual(order(doing, 'Do', { initial: true }), ['do:verb', 'do:noun', 'DO:noun']);
  assert.deepEqual(order(doing, 'DO'), ['DO:noun', 'do:verb', 'do:noun']);
  // A form of a lemma used at least five times more than the word's own entries ranks with the
  // exact spelling, so usage orders it first (fell: fall, not the animal skin); wound and ground
  // (OEWN counts) keep their own entries. Forms are entries whose canonical spelling differs.
  assert.deepEqual(order([lexical('fell', 'noun', { usage: 6 }), lexical('fall', 'verb', { usage: 1132 })], 'fell'), ['fall:verb', 'fell:noun']);
  const wound = [lexical('wind', 'verb', { usage: 133 }), lexical('wound', 'noun', { usage: 39 }), lexical('wound', 'verb', { usage: 54 })];
  assert.deepEqual(order(wound, 'wound'), ['wound:verb', 'wound:noun', 'wind:verb']);
  assert.deepEqual(order([lexical('grind', 'verb', { usage: 28 }), lexical('ground', 'noun', { usage: 881 })], 'ground'), ['ground:noun', 'grind:verb']);
  // An own entry with no usage count yields to any counted lemma (am: be); without counts nothing changes.
  assert.deepEqual(order([lexical('am', 'noun'), lexical('be', 'verb', { usage: 147913 })], 'am'), ['be:verb', 'am:noun']);
  assert.deepEqual(order([lexical('am', 'noun'), lexical('be', 'verb', { senses: 12 })], 'am'), ['am:noun', 'be:verb']);
  // A letter entry comes after a real word with the same spelling (Ukrainian й: "and", then the letter).
  const short = [lexical('й', 'character', { labels: ['letter', 'lowercase'], language: 'uk' }), lexical('й', 'conj', { language: 'uk' })];
  assert.deepEqual(order(short, 'й'), ['й:conj', 'й:character']);
  // Usage and sense counts rank English entries only; other languages keep dictionary order.
  const uk = [lexical('рука', 'noun', { language: 'uk' }), lexical('рука', 'noun', { senses: 5, gloss: 'more', language: 'uk' })];
  assert.equal(rankedEntries(uk, 'рука')[0], uk[0]);
  // Letter senses are hidden when another sense has a meaning; alone they are shown.
  const mode = { language: 'en', meaningLanguage: 'en' };
  const letter = lexical('a', 'noun', { gloss: 'the 1st letter of the Roman alphabet' });
  assert.deepEqual(readingDefinitions([letter, lexical('A', 'noun', { gloss: 'angstrom' })], mode).map(value => value.meaning), ['angstrom 1']);
  assert.deepEqual(readingDefinitions([letter], mode).map(value => value.meaning), ['the 1st letter of the Roman alphabet 1']);
});

test('function words: the committed map, notes, and no automatic meaning below the threshold', async () => {
  const data = JSON.parse(readFileSync(new URL('../../../Tools/VocabularySources/data/english/function-words.json', import.meta.url)));
  assert.equal(FUNCTION_WORD_NO_MEANING, data.thresholds.noMeaningCoverageMax);
  // Classes are the OANC tags, except subordinating conjunctions, which it tags as prepositions.
  const conjunction = /^(if|because|although|though|whether|unless|whereas|lest|whereupon|while|since|until|before|after|as|that)$/;
  for (const [word, value] of Object.entries(data.words)) {
    const { kind, ...rest } = functionWord(word, 'en');
    assert.deepEqual(rest, { word, coverage: value.oewnCoverage, automatic: value.oewnCoverage >= FUNCTION_WORD_NO_MEANING }, word);
    if (conjunction.test(word)) assert.match(kind, /conjunction/, word);
    else assert.equal(kind, value.class, word);
  }
  assert.equal(functionWord('constructor', 'en'), null);
  // Case: The at the start of a sentence is the determiner; THE in capitals is not read as a word.
  assert.equal(functionWord('The', 'en-GB', { initial: true }).kind, 'determiner');
  assert.equal(functionWord('THE', 'en-GB'), null);
  // A pack that lists the function word itself (Wiktionary: "it", pronoun) still gives its meaning.
  const pronoun = [lexical('it', 'pronoun', { gloss: 'The thing being discussed' })];
  assert.ok(hasClosedClassEntry(pronoun));
  assert.equal((await oneClickEntries('it', 'en', null, async () => pronoun)).entries[0], pronoun[0]);
  assert.equal(await oneClickEntries('it', 'en', null, async () => [lexical('IT', 'noun')]), null);
  assert.equal(await oneClickEntries('will', 'en', null, async () => [lexical('will', 'noun')]), null);
  // A sentence-initial capitalized word whose entries share its spelling keeps them (January),
  // unless a base form has lowercase entries; It, with only IT, gets none.
  const january = [lexical('January', 'noun', { gloss: 'the first month' })];
  const only = entries => async spelling => (spelling === 'January' || spelling === 'English' ? entries : []);
  assert.equal((await oneClickEntries('January', 'en', null, only(january), { initial: true })).entries[0], january[0]);
  const english = [lexical('English', 'noun'), lexical('English', 'adjective')];
  assert.equal((await oneClickEntries('English', 'en', null, only(english), { initial: true })).entries.length, 2);
  assert.equal(await oneClickEntries('It', 'en', null, async () => [lexical('IT', 'noun')], { initial: true }), null);
  // A capitalized plural's base is its capitalized lemma: Americans → American, Sundays → Sunday,
  // inside a sentence and at its start; a lowercase americans has no entry of its own.
  const american = [lexical('American', 'noun', { gloss: 'a native of the United States' })];
  const bases = { englishBases: word => word.endsWith('s') ? [word.slice(0, -1).toLowerCase()] : [] };
  const pack = entries => async spelling => (spelling.toLowerCase() === 'american' ? entries : []);
  assert.equal(writtenLike('american', 'Americans'), 'American');
  assert.equal(writtenLike('american', 'americans'), 'american');
  assert.equal(onlyOtherCapitalization(american, writtenLike('american', 'Americans')), false);
  for (const initial of [false, true]) {
    assert.equal((await oneClickEntries('Americans', 'en', bases, pack(american), { initial })).entries[0], american[0], String(initial));
  }
  assert.equal(await oneClickEntries('americans', 'en', bases, pack(american)), null);
  const sunday = [lexical('Sunday', 'noun')];
  assert.equal((await oneClickEntries('Sundays', 'en', bases, async spelling => (spelling.toLowerCase() === 'sunday' ? sunday : [])))
    .entries[0], sunday[0]);
});
