// Reader scenarios over the committed public-domain corpus (tests/corpus): a reader makes cards
// from corpus sentences, and the Card Creator remembers decks and unfinished saves. The language
// work (segmentation, dictionary forms, Known Words states, meanings) runs in NeoAnki2 and is
// tested with the same corpus in Tests/NeoAnkiReadingTests and Tests/NeoAnkiAPITests. No browser:
// the extension's pure modules run in Node.
import assert from 'node:assert/strict';
import test from 'node:test';
import {
  initialDraft, itemBody, oldestPending, pendingKey, pendingMessage, readingCapture, rememberDefaults,
  rememberedDefaults, resolveChoice, sourceFor, suggestRoles,
} from '../creator-model.js';
import { manifest, packManifest, paragraphs, text, texts } from './corpus.mjs';

const plain = value => JSON.parse(JSON.stringify(value));
const packs = packManifest().packs;
const entry = (language, slug) => texts(language).find(value => value.slug === slug);
// The sentence around a word and 32 characters on each side, as Reading Mode's panel receives them.
const sentenceAround = (language, block, word) => {
  const start = block.indexOf(word);
  assert.ok(start >= 0, `${word} occurs in the corpus`);
  const sentence = Array.from(new Intl.Segmenter(language, { granularity: 'sentence' }).segment(block))
    .find(value => start >= value.index && start < value.index + value.segment.length).segment.trim();
  return { sentence, prefix: block.slice(0, start).replace(/\s+/g, ' ').slice(-32), suffix: block.slice(start + word.length).replace(/\s+/g, ' ').slice(0, 32) };
};

test('the corpus is large, varied, and public domain in each language', () => {
  for (const language of ['en', 'ja', 'uk']) {
    const values = texts(language);
    const bytes = values.reduce((sum, value) => sum + Buffer.byteLength(text(value)), 0);
    assert.ok(values.length >= 5 && bytes >= 40000, `${language}: ${values.length} texts, ${bytes} bytes`);
    assert.ok(values.every(value => value.license.startsWith('Public domain') && value.sourceURL.startsWith('https://')));
    assert.ok(new Set(values.map(value => value.style)).size === values.length);
  }
  assert.equal(manifest.texts.length, 16);
  assert.deepEqual(packs.map(pack => pack.provenance.license), ['Open English WordNet CC BY 4.0; usage counts from the OANC '
    + 'written word list by Lingevo (unrestricted use) and Princeton WordNet 3.1 SemCor counts (WordNet 3.1 license); archaic '
    + 'spellings from English Wiktionary via Kaikki.org, CC BY-SA 4.0 and GFDL',
    'JMdict CC BY-SA 4.0; Tatoeba sentences CC BY 2.0 FR or CC0 per sentence', 'CC BY-SA 4.0 and GFDL']);
});

test('English Card Creator: a sentence from Pride and Prejudice becomes a sourced Basic card', () => {
  const novel = entry('en', 'pride-and-prejudice-chapters-1-2');
  const block = paragraphs(novel)[0];
  const around = sentenceAround('en', block, 'fortune');
  const request = readingCapture({ text: 'fortune', ...around, meaning: '' },
    { title: novel.title, url: novel.sourceURL, language: 'en' });
  assert.equal(request.capture.sentence, block);
  // One-Click's meaning for "fortune", from NeoAnki2 (POST /v1/reading/lookups).
  const meaning = 'an unknown and unpredictable phenomenon that causes an event to result one way rather than another; '
    + 'a large amount of wealth or prosperity; an unknown and unpredictable phenomenon that leads to a favorable outcome';
  const draft = initialDraft(request.capture, { meaning });
  const basic = { id: 'basic', name: 'Basic', fields: [{ id: 'front', name: 'Front', type: 'text', isRequired: true },
    { id: 'back', name: 'Back', type: 'text', isRequired: true }] };
  const mapping = { ...suggestRoles(basic), sentence: 'back' };
  const source = sourceFor(request.capture, new Date('2026-12-10T08:00:00Z'));
  const body = itemBody({ id: 'id', type: basic, mapping, values: draft.values, deckId: '', tags: ['austen'], source, language: 'en' });
  assert.deepEqual(body.fields[0], { fieldId: 'front', value: { type: 'text', text: 'fortune', lang: 'en' } });
  assert.equal(body.fields[1].value.text, `${block}\n\n${meaning}`);
  assert.deepEqual(source.locator, { kind: 'textQuote', prefix: 'gle man in possession of a good ', exact: 'fortune',
    suffix: ' must be in want of a wife.' });
  assert.equal(source.title, novel.title);
  assert.equal(source.url, novel.sourceURL);
});

test('Ukrainian Card Creator: a fable sentence becomes a card with the page language and a clean meaning', () => {
  const fable = entry('uk', 'farbovanyi-lys');
  const block = paragraphs(fable).find(value => value.includes("м'яса"));
  const around = sentenceAround('uk', block, "м'яса");
  const { capture } = readingCapture({ text: "м'яса", ...around }, { title: fable.title, url: fable.sourceURL, language: 'uk' });
  assert.ok(capture.sentence.includes('затроєного') && capture.sentence.length < block.length);
  // One-Click's meaning for м'яса, from NeoAnki2 (POST /v1/reading/lookups).
  const draft = initialDraft(capture, { meaning: 'meat; flesh (especially muscle); cannon fodder' });
  const basic = { id: 'basic', fields: [{ id: 'front', name: 'Front', type: 'text' }, { id: 'back', name: 'Back', type: 'text' }] };
  const body = itemBody({ id: 'id', type: basic, mapping: suggestRoles(basic), values: draft.values, deckId: 'deck', tags: [],
    source: sourceFor(capture), language: 'uk' });
  assert.deepEqual(body.fields.map(field => [field.value.text, field.value.lang]), [["м'яса", 'uk'], ['meat; flesh (especially muscle); cannon fodder', undefined]]);
  assert.equal(body.source.locator.exact, "м'яса");
  assert.ok(body.source.locator.prefix.endsWith('підкидали йому затроєного '));
});

test('Card Creator defaults: each reading language remembers its deck; pins override until reset', () => {
  let state = {};
  for (const [language, deckId] of [['en', 'english'], ['ja', 'japanese'], ['uk-UA', 'ukrainian']]) {
    state = { ...state, creatorDefaults: rememberDefaults(state, language, { deckId, itemTypeId: 'basic' }) };
  }
  const decks = ['english', 'japanese', 'ukrainian', 'pinned'].map(id => ({ id }));
  const types = [{ id: 'basic', fields: [{ id: 'front', type: 'text' }] }];
  assert.equal(resolveChoice(rememberedDefaults(state, 'ja'), decks, types, 'basic').deckId, 'japanese');
  assert.equal(resolveChoice(rememberedDefaults(state, 'uk'), decks, types, 'basic').deckId, 'ukrainian');
  assert.equal(resolveChoice(rememberedDefaults(state, 'es'), decks, types, 'basic').deckId, 'ukrainian', 'A new language starts from the last deck.');
  const pinned = { ...state, creatorPinned: { deckId: 'pinned', tags: ['reading'] } };
  assert.deepEqual(plain(rememberedDefaults(pinned, 'en')).tags, ['reading']);
  assert.equal(resolveChoice(rememberedDefaults(pinned, 'en'), decks, types, 'basic').deckId, 'pinned');
  assert.equal(resolveChoice(rememberedDefaults(pinned, 'en'), decks.filter(deck => deck.id !== 'pinned'), types, 'basic').deckId,
    'english', 'A deleted pin falls back to the remembered deck.');
});

test('Card Creator retry: the oldest unfinished save is offered first, naming its page', () => {
  const rashomon = entry('ja', 'rashomon');
  const stored = {
    [pendingKey('00000000-0000-4000-8000-000000000002')]: { method: 'POST', body: { id: 'b' }, createdAt: '2026-12-10T09:00:00Z',
      title: rashomon.title, origin: 'https://www.aozora.gr.jp' },
    [pendingKey('00000000-0000-4000-8000-000000000001')]: { method: 'POST', body: { id: 'a' }, createdAt: '2026-12-10T08:00:00Z',
      title: entry('uk', 'zapovit').title, origin: 'https://uk.wikisource.org' },
  };
  const oldest = oldestPending(stored);
  assert.equal(oldest.body.id, 'a');
  assert.equal(pendingMessage(oldest), 'A card from “Заповіт (Кобзарь, 1876)” on uk.wikisource.org may not have finished saving. '
    + 'Retry to finish it, or discard it after checking NeoAnki2.');
});
