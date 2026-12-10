import assert from 'node:assert/strict';
import test from 'node:test';
import {
  effectiveRoles, initialDraft, itemBody, meaningFromEntry, missingRequired, normalizedTags, rememberDefaults,
  rememberedDefaults, resolveChoice, safeURL, sourceFor, suggestRoles, valuesForEdit, valuesFromItem,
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
  state.creatorDefaults.pinned = { deckId: 'inbox', tags: ['web'] };
  assert.deepEqual(rememberedDefaults(state, 'es'), { deckId: 'inbox', itemTypeId: 'context', tags: ['web'] });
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
