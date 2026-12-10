import assert from 'node:assert/strict';
import test from 'node:test';
import {
  effectiveRoles, initialDraft, isUUID, itemBody, meaningFromEntry, missingRequired, normalizedTags, oldestPending,
  PENDING_PREFIX, pendingKey, pendingMessage, pendingSource, pinnedDefaults, rememberDefaults, rememberedDefaults,
  resolveChoice, safeURL, sourceFor, suggestRoles, valuesForEdit, valuesFromItem,
} from '../creator-model.js';

const basic = { id: 'basic', name: 'Basic', fields: [
  { id: 'front', name: 'Front', type: 'text', isRequired: true },
  { id: 'back', name: 'Back', type: 'text', isRequired: true },
] };
const context = { id: 'context', name: 'Word in context', fields: [
  { id: 'audio', name: 'Audio', type: 'audio', isRequired: false },
  { id: 'target', name: 'Target', type: 'text', isRequired: true },
  { id: 'ctx', name: 'Context', type: 'richText', isRequired: false },
  { id: 'meaning', name: 'Meaning', type: 'text', isRequired: false },
  { id: 'usage', name: 'Usage note', type: 'text', isRequired: false },
] };
const capture = {
  text: 'Chlorophyll absorbs mostly blue and red light.',
  sentence: 'Chlorophyll absorbs mostly blue and red light.',
  prefix: 'In the thylakoid membrane of every leaf, ', suffix: ' Green light is reflected, so leaves look green.',
  title: 'Photosynthesis', url: 'https://example.org/biology#light', language: 'en-US',
};

test('field roles come from names, then order, never sharing a field', () => {
  assert.deepEqual(suggestRoles(basic), { selection: 'front', meaning: 'back' });
  assert.deepEqual(suggestRoles(context), { selection: 'target', sentence: 'ctx', meaning: 'meaning', notes: 'usage' });
  const unnamed = { id: 'u', fields: [{ id: 'a', name: 'Alpha', type: 'text' }, { id: 'b', name: 'Beta', type: 'text' }] };
  assert.deepEqual(suggestRoles(unnamed), { selection: 'a', meaning: 'b' });
  assert.deepEqual(suggestRoles({ id: 'm', fields: [{ id: 'img', name: 'Front', type: 'image' }] }), {});
});

test('remembered roles are kept only while their fields still exist', () => {
  assert.deepEqual(effectiveRoles(basic, { selection: 'back', meaning: 'front' }), { selection: 'back', meaning: 'front' });
  assert.deepEqual(effectiveRoles(basic, { selection: 'gone', bogus: 'front' }), { selection: 'front', meaning: 'back' });
  assert.deepEqual(effectiveRoles(context, { selection: 'audio' }), suggestRoles(context), 'Non-text fields cannot take a role.');
});

test('the source keeps the page, excerpt, and a TextQuoteSelector with 32 characters of context', () => {
  const source = sourceFor(capture, new Date('2026-12-10T08:00:00Z'));
  assert.deepEqual(source, {
    title: 'Photosynthesis', url: 'https://example.org/biology#light',
    excerpt: capture.text,
    locator: { kind: 'textQuote', prefix: capture.prefix.slice(-32), exact: capture.text, suffix: capture.suffix.slice(0, 32) },
    capturedAt: '2026-12-10T08:00:00.000Z',
  });
  assert.equal(source.locator.prefix.length, 32);
  assert.equal(sourceFor({ ...capture, url: 'javascript:alert(1)' }).url, undefined);
  assert.equal(sourceFor({ ...capture, text: 'x'.repeat(20000) }).excerpt.length, 10000);
  assert.equal(sourceFor({}), null);
});

test('only http and https links within 2,048 bytes are kept', () => {
  assert.equal(safeURL('https://example.org/a'), 'https://example.org/a');
  assert.equal(safeURL('file:///etc/hosts'), null);
  assert.equal(safeURL('chrome://settings'), null);
  assert.equal(safeURL('https://example.org/' + 'a'.repeat(2100)), null);
});

test('one-click body maps roles onto fields, tags the language, and attaches the source', () => {
  const draft = initialDraft({ ...capture, text: 'luz', sentence: 'La luz del sol llega a la hoja.' }, { meaning: 'light', deckId: 'deck', itemTypeId: 'context', tags: [' science ', 'science', 'es'] });
  const body = itemBody({ id: 'item', type: context, mapping: suggestRoles(context), values: draft.values,
    deckId: draft.deckId, tags: draft.tags, source: { title: 'T' }, language: 'es' });
  assert.deepEqual(body, {
    id: 'item', itemTypeId: 'context', deckId: 'deck', tags: ['science', 'es'],
    fields: [
      { fieldId: 'target', value: { type: 'text', text: 'luz', lang: 'es' } },
      { fieldId: 'ctx', value: { type: 'text', text: 'La luz del sol llega a la hoja.', lang: 'es' } },
      { fieldId: 'meaning', value: { type: 'text', text: 'light' } },
    ],
    source: { title: 'T' },
  });
});

test('a sentence identical to the selection is not repeated, and shared fields join in role order', () => {
  const draft = initialDraft(capture, { meaning: 'Blue and red' });
  assert.equal(draft.values.sentence, '');
  const body = itemBody({ id: 'i', type: basic, mapping: { selection: 'front', sentence: 'front', meaning: 'back' },
    values: { selection: 'Cue', sentence: 'Context sentence.', meaning: 'Answer', notes: '' }, deckId: '', tags: [] });
  assert.equal(body.fields[0].value.text, 'Cue\n\nContext sentence.');
  assert.equal(body.deckId, null);
  assert.equal('source' in body, false);
});

test('required fields left empty block one-click', () => {
  assert.deepEqual(missingRequired(basic, { selection: 'front', meaning: 'back' }, { selection: 'Cue', meaning: '' }), ['Back']);
  assert.deepEqual(missingRequired(basic, { selection: 'front', meaning: 'back' }, { selection: 'Cue', meaning: 'A' }), []);
  assert.deepEqual(missingRequired(basic, { selection: 'front' }, { selection: 'Cue', meaning: 'A' }), ['Back']);
});

test('edit restores each mapped field to its first role', () => {
  const item = { fields: [{ fieldId: 'front', value: { type: 'text', text: 'Cue' } }, { fieldId: 'back', value: { type: 'text', text: 'Answer' } }] };
  assert.deepEqual(valuesFromItem(item, { selection: 'front', meaning: 'back', notes: 'back' }),
    { selection: 'Cue', sentence: '', meaning: 'Answer', notes: '' });
});

test('edit reuses the saved values for shared fields only while the item still matches them', () => {
  const mapping = { selection: 'front', sentence: 'back', meaning: 'back' };
  const values = { selection: 'luz', sentence: 'La luz entra.', meaning: 'light', notes: '' };
  const fields = itemBody({ id: 'i', type: basic, mapping, values, deckId: '', tags: [] }).fields;
  const item = { id: 'i', itemTypeId: 'basic', fields };
  assert.deepEqual(valuesForEdit(item, basic, mapping, { values, itemTypeId: 'basic' }), values);
  const changed = { ...item, fields: [fields[0], { fieldId: 'back', value: { type: 'text', text: 'Edited in NeoAnki2' } }] };
  assert.deepEqual(valuesForEdit(changed, basic, mapping, { values, itemTypeId: 'basic' }),
    { selection: 'luz', sentence: 'Edited in NeoAnki2', meaning: '', notes: '' });
  assert.deepEqual(valuesForEdit(item, basic, mapping, null).sentence, 'La luz entra.\n\nlight');
});

test('defaults are remembered per page language, and pinned defaults win', () => {
  let state = {};
  state.creatorDefaults = rememberDefaults(state, 'es-MX', { deckId: 'spanish', itemTypeId: 'context' });
  state.creatorDefaults = rememberDefaults(state, 'en', { deckId: 'biology', itemTypeId: 'basic' });
  assert.deepEqual(rememberedDefaults(state, 'es'), { deckId: 'spanish', itemTypeId: 'context', tags: [] });
  assert.deepEqual(rememberedDefaults(state, 'en-GB'), { deckId: 'biology', itemTypeId: 'basic', tags: [] });
  assert.deepEqual(rememberedDefaults(state, 'fr'), { deckId: 'biology', itemTypeId: 'basic', tags: [] }, 'Unknown languages use the last choice.');
  state.creatorPinned = { deckId: 'inbox', tags: ['web'] };
  assert.deepEqual(rememberedDefaults(state, 'es'), { deckId: 'inbox', itemTypeId: 'context', tags: ['web'],
    fallback: { deckId: 'spanish', itemTypeId: 'context' } });
});

test('pinned deck, card setup, and tags win over per-language and last choices', () => {
  let state = {};
  state.creatorDefaults = rememberDefaults(state, 'es', { deckId: 'spanish', itemTypeId: 'context' });
  state.creatorDefaults = rememberDefaults(state, 'en', { deckId: 'biology', itemTypeId: 'basic' });
  state.creatorPinned = { deckId: 'inbox', itemTypeId: 'cloze', tags: ['pinned', 'web'] };
  for (const language of ['es', 'en', 'fr', '']) {
    const defaults = rememberedDefaults(state, language);
    assert.equal(defaults.deckId, 'inbox');
    assert.equal(defaults.itemTypeId, 'cloze');
    assert.deepEqual(defaults.tags, ['pinned', 'web']);
  }
  state.creatorPinned = { deckId: '' };
  const unassigned = rememberedDefaults(state, 'es');
  assert.equal(unassigned.deckId, '', 'A pinned Unassigned deck wins over the remembered Spanish deck.');
  assert.equal(unassigned.itemTypeId, 'context', 'An unpinned setup is still remembered.');
  assert.deepEqual(unassigned.tags, []);
  assert.deepEqual(resolveChoice(unassigned, [{ id: 'spanish' }], [basic, context], 'basic'), { deckId: '', itemTypeId: 'context' });
});

test('remembering a choice never touches the pinned defaults, which have their own key', () => {
  const pinned = { deckId: '', itemTypeId: 'basic', tags: ['web'] };
  const state = { creatorPinned: pinned, creatorDefaults: { last: { deckId: 'old', itemTypeId: 'basic' } } };
  const remembered = rememberDefaults(state, 'es', { deckId: 'spanish', itemTypeId: 'context' });
  assert.equal('pinned' in remembered, false, 'Remembered choices hold no pins.');
  assert.deepEqual(state.creatorPinned, { deckId: '', itemTypeId: 'basic', tags: ['web'] });
  assert.deepEqual(remembered.languages.es, { deckId: 'spanish', itemTypeId: 'context' });
  assert.deepEqual(state.creatorDefaults.last, { deckId: 'old', itemTypeId: 'basic' }, 'The stored state is copied, not mutated.');
  const next = { creatorPinned: pinned, creatorDefaults: remembered };
  assert.deepEqual(rememberedDefaults(next, 'es'), { deckId: '', itemTypeId: 'basic', tags: ['web'],
    fallback: { deckId: 'spanish', itemTypeId: 'context' } });
  assert.deepEqual(rememberedDefaults({ creatorDefaults: { pinned: { deckId: 'legacy' }, last: { deckId: 'a', itemTypeId: 'b' } } }, 'en'),
    { deckId: 'a', itemTypeId: 'b', tags: [] }, 'Only creatorPinned holds pins.');
});

test('pinned defaults keep only well-formed values; a missing key means remember', () => {
  assert.deepEqual(pinnedDefaults(undefined), {});
  assert.deepEqual(pinnedDefaults({}), {});
  assert.deepEqual(pinnedDefaults(['x']), {});
  assert.deepEqual(pinnedDefaults({ deckId: '' }), { deckId: '' }, 'A pinned Unassigned deck is kept.');
  assert.deepEqual(pinnedDefaults({ deckId: 'd', itemTypeId: 't', tags: [' a ', 'a', 'b'] }), { deckId: 'd', itemTypeId: 't', tags: ['a', 'b'] });
  assert.deepEqual(pinnedDefaults({ deckId: 7, itemTypeId: '', tags: 'a' }), {});
  assert.deepEqual(pinnedDefaults({ deckId: null, tags: [] }), {});
});

test('pinned values that no longer exist fall back to the remembered choice', () => {
  const state = { creatorDefaults: { languages: { es: { deckId: 'spanish', itemTypeId: 'context' } } },
    creatorPinned: { deckId: 'deleted-deck', itemTypeId: 'deleted-type' } };
  const types = [basic, context];
  assert.deepEqual(resolveChoice(rememberedDefaults(state, 'es'), [{ id: 'spanish' }], types, 'basic'),
    { deckId: 'spanish', itemTypeId: 'context' });
  assert.deepEqual(resolveChoice(rememberedDefaults(state, 'es'), [], [basic], 'basic'), { deckId: '', itemTypeId: 'basic' },
    'Without the remembered values either, Unassigned and Basic are used.');
});

test('remembered choices fall back when a deck or setup was deleted', () => {
  const decks = [{ id: 'biology' }];
  const types = [basic, context, { id: 'images', fields: [{ id: 'i', name: 'Image', type: 'image' }] }];
  assert.deepEqual(resolveChoice({ deckId: 'biology', itemTypeId: 'context' }, decks, types, 'basic'), { deckId: 'biology', itemTypeId: 'context' });
  assert.deepEqual(resolveChoice({ deckId: 'gone', itemTypeId: 'images' }, decks, types, 'basic'), { deckId: '', itemTypeId: 'basic' });
});

test('tags are trimmed, NFC-normalized, and unique', () => {
  assert.deepEqual(normalizedTags(' a, b ,a,,Café '), ['a', 'b', 'Café']);
});

test('dictionary meanings use up to three distinct definitions', () => {
  const entry = { senses: [
    { definitions: [{ text: { value: 'light' } }, { text: { value: 'lamp' } }] },
    { definitions: [{ text: { value: 'light' } }, { text: { value: 'brightness' } }, { text: { value: 'day' } }] },
  ] };
  assert.equal(meaningFromEntry(entry), 'light; lamp; brightness');
  assert.equal(meaningFromEntry(undefined), '');
});

// Reading Mode "Create card": kept apart from the shared import above.
import { readingCapture } from '../creator-model.js';

test('Reading Mode captures take the page from the tab and validate what the page sends', () => {
  const tab = { title: 'Vocabulary reading', url: 'https://example.org/read?x=1', language: 'en' };
  const message = { text: ' serendipitous ', sentence: 'A  serendipitous meeting changed her plans.',
    prefix: 'Long before the story begins, A ', suffix: ' meeting changed her plans. Then she left.', meaning: ' Happening by chance. ' };
  const request = readingCapture({ ...message, title: 'Forged', url: 'https://evil.example/' }, tab);
  assert.deepEqual(request, {
    capture: { title: 'Vocabulary reading', url: 'https://example.org/read?x=1', text: 'serendipitous',
      sentence: 'A serendipitous meeting changed her plans.', prefix: message.prefix.slice(-32),
      suffix: message.suffix.slice(0, 32), language: 'en' },
    meaning: 'Happening by chance.',
  }, 'Page-supplied title and URL are ignored.');
  assert.equal(sourceFor(request.capture).locator.exact, 'serendipitous');
  assert.equal(initialDraft(request.capture, { meaning: request.meaning }).values.meaning, 'Happening by chance.');
  assert.equal(readingCapture({ ...message, sentence: 'Another sentence.' }, tab).capture.sentence, '',
    'A sentence without the word is dropped.');
  assert.equal(readingCapture({ text: 'word' }, { ...tab, url: 'file:///etc/hosts' }).capture.url, '');
  assert.equal(readingCapture({ text: 'word', meaning: 'x'.repeat(40000) }, tab).meaning.length, 30000);
  assert.equal(readingCapture({ text: 'word', sentence: 'word '.repeat(3000) }, tab).capture.sentence, '');
  for (const bad of [null, 'word', { text: '' }, { text: '   ' }, { text: 7 }, { text: 'word', meaning: {} },
    { text: 'word', prefix: ['a'] }, { text: 'x'.repeat(10001) }]) {
    assert.equal(readingCapture(bad, tab), null, JSON.stringify(bad)?.slice(0, 40));
  }
});

test('item and pending ids must be UUIDs', () => {
  assert.equal(isUUID('3f2c1b7e-9a4d-4c3e-8f21-0d5b6a7c8e9f'), true);
  assert.equal(isUUID('3F2C1B7E-9A4D-4C3E-8F21-0D5B6A7C8E9F'), true);
  for (const bad of [undefined, null, 7, '', 'abc', '../decks', '3f2c1b7e-9a4d-4c3e-8f21-0d5b6a7c8e9f/../x',
    ' 3f2c1b7e-9a4d-4c3e-8f21-0d5b6a7c8e9f', '3f2c1b7e9a4d4c3e8f210d5b6a7c8e9f', { toString: () => 'x' }]) {
    assert.equal(isUUID(bad), false, String(bad));
  }
});

test('the oldest unfinished save is offered first, from any tab', () => {
  const a = '00000000-0000-4000-8000-00000000000a';
  const b = '00000000-0000-4000-8000-00000000000b';
  const c = '00000000-0000-4000-8000-00000000000c';
  assert.equal(pendingKey(a), `${PENDING_PREFIX}${a}`);
  const entry = (createdAt, extra = {}) => ({ method: 'POST', key: 'k', body: { id: 'i' }, createdAt, ...extra });
  const stored = {
    config: { token: 'secret' },
    [pendingKey(b)]: entry('2026-12-10T09:00:00.000Z', { title: 'Later' }),
    [pendingKey(a)]: entry('2026-12-10T08:00:00.000Z', { title: 'Earlier' }),
    [pendingKey(c)]: entry('2026-12-10T10:00:00.000Z', { method: 'PUT', revision: 3 }),
    'creator-pending:42': entry('2020-01-01T00:00:00.000Z'),
    [pendingKey('not-a-uuid')]: entry('2020-01-01T00:00:00.000Z'),
    [`${PENDING_PREFIX}00000000-0000-4000-8000-00000000000d`]: { method: 'GET', body: {}, createdAt: '2020-01-01T00:00:00.000Z' },
    'creator-pending:00000000-0000-4000-8000-00000000000e': null,
  };
  assert.deepEqual(oldestPending(stored), { ...stored[pendingKey(a)], id: a }, 'Old per-tab keys and malformed entries are ignored.');
  delete stored[pendingKey(a)];
  assert.equal(oldestPending(stored).id, b);
  assert.equal(oldestPending({}), null);
  assert.equal(oldestPending(undefined), null);
});

test('an unfinished save names the page it came from', () => {
  const entry = { origin: 'https://example.org', title: ' Photosynthesis notes ' };
  assert.deepEqual(pendingSource(entry), { title: 'Photosynthesis notes', host: 'example.org' });
  assert.equal(pendingMessage(entry), 'A card from “Photosynthesis notes” on example.org may not have finished saving. '
    + 'Retry to finish it, or discard it after checking NeoAnki2.');
  assert.match(pendingMessage({ origin: 'http://127.0.0.1:8080' }), /^A card from 127\.0\.0\.1:8080 may not/);
  assert.match(pendingMessage({ title: 'Notes' }), /^A card from “Notes” may not/);
  assert.match(pendingMessage({ origin: 'not a url' }), /^A card from an earlier page may not/);
});
