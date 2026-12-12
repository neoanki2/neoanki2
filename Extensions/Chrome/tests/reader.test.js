// Reader scenarios over the committed public-domain corpus (tests/corpus): a reader mines a corpus
// sentence in Reading Mode. The language work (segmentation, dictionary forms, Known Words states,
// meanings, and the sentence around a word) runs in NeoAnki2 and is tested with the same corpus in
// Tests/NeoAnkiReadingTests and Tests/NeoAnkiAPITests. No browser: the extension's pure modules run
// in Node.
import assert from 'node:assert/strict';
import test from 'node:test';
import { vocabularySetBody } from '../core.js';
import { manifest, packManifest, paragraphs, text, texts } from './corpus.mjs';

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

test('English mining: a Pride and Prejudice sentence becomes a card set sourced from its page', () => {
  const novel = entry('en', 'pride-and-prejudice-chapters-1-2');
  const block = paragraphs(novel)[0];
  const { sentence } = sentenceAround('en', block, 'fortune');
  assert.equal(sentence, block);
  // The panel's meaning for "fortune", from NeoAnki2 (POST /v1/reading/lookups).
  const meaning = 'a large amount of wealth or prosperity';
  const body = vocabularySetBody({ term: { expression: 'fortune' }, meaning, meaningLanguage: 'en', sentence,
    occurrence: 0, deckID: 'austen', usePageSource: true }, { language: 'en', meaningLanguage: 'en' },
  { title: novel.title, url: novel.sourceURL });
  assert.deepEqual(body.term, { expression: 'fortune', language: 'en' });
  assert.equal(body.sentence, 'It is a truth universally acknowledged, that a single man in possession of a good fortune must be in want of a wife.');
  assert.equal(body.source, `${novel.title}\n${novel.sourceURL}`);
  assert.equal(body.deckID, 'austen');
});

test('Ukrainian mining: a fable sentence keeps its case form, its dictionary form, and the reader\'s meaning language', () => {
  const fable = entry('uk', 'farbovanyi-lys');
  const block = paragraphs(fable).find(value => value.includes("м'яса"));
  const { sentence } = sentenceAround('uk', block, "м'яса");
  assert.ok(sentence.includes('затроєного') && sentence.length < block.length);
  const body = vocabularySetBody({ term: { expression: "м'яса", lemma: "м'ясо" }, meaning: 'meat', meaningLanguage: '',
    sentence, occurrence: 0, deckID: '', usePageSource: true }, { language: 'uk', meaningLanguage: 'en' },
  { title: fable.title, url: fable.sourceURL });
  assert.deepEqual(body.term, { expression: "м'яса", lemma: "м'ясо", language: 'uk' });
  assert.equal(body.meaningLanguage, 'en', 'An empty meaning language is the one Reading Mode was started with.');
  assert.ok(body.sentence.includes("м'яса"));
  assert.equal(body.deckID, undefined);
});
