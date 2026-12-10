// The public-domain reading corpus and its fixture vocabulary packs, for the reader scenario
// tests. Texts come from Scripts/fetch-reading-corpus.py; packs (real dictionary entries
// restricted to the corpus) from Scripts/build-reading-fixture-packs.py.
// `node tests/corpus.mjs --keys` prints the candidate lookup keys the pack builder uses;
// `--words` prints each language's word keys with their counts (packs/corpus-words.json).
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const here = new URL('./corpus/', import.meta.url);

// reading-model.js is a classic script for content scripts; load it the way Chrome does.
export function readingModel() {
  const context = vm.createContext({});
  vm.runInContext(readFileSync(new URL('../reading-model.js', import.meta.url), 'utf8'), context);
  return context.NeoAnkiReadingModel;
}

export const manifest = JSON.parse(readFileSync(new URL('manifest.json', here), 'utf8'));
export const text = entry => readFileSync(new URL(entry.file, here), 'utf8');
export const texts = language => manifest.texts.filter(entry => entry.language === language);
// Paragraphs as Reading Mode sees them: one block of text per paragraph.
export const paragraphs = entry => text(entry).split(/\n\n+/u).map(value => value.trim()).filter(Boolean);

// Word occurrences as Reading Mode segments a block: word-like segments with a letter.
export function occurrences(block, language, model = readingModel()) {
  const segmenter = new Intl.Segmenter(language, { granularity: 'word' });
  return Array.from(segmenter.segment(block)).filter(segment => segment.isWordLike && model.isCountableWord(segment))
    .map(segment => ({ text: segment.segment, index: segment.index, key: model.matchKey(segment.segment, language) }));
}

// Fixture packs: the LexicalEntry JSON lines and descriptors the Swift scenario tests compile.
export const packManifest = () => JSON.parse(readFileSync(new URL('packs/manifest.json', here), 'utf8'));
export function packEntries(id) {
  return readFileSync(new URL(`packs/${id}.jsonl`, here), 'utf8').split('\n').filter(Boolean).map(line => JSON.parse(line));
}

// The dictionary forms each corpus word resolves to across the fixture packs, as recorded by
// the Swift scenario tests from the real pack resolver (packs/dictionary-forms.json).
export const recordedForms = () => JSON.parse(readFileSync(new URL('packs/dictionary-forms.json', here), 'utf8'));

// Candidate keys for the pack builder: every word, and runs of up to `span` adjacent words
// (multiword expressions, and Japanese words a segmenter may split).
export function candidateKeys(language, span = language === 'ja' ? 4 : 3) {
  const model = readingModel();
  const keys = new Set();
  for (const entry of texts(language)) {
    for (const block of paragraphs(entry)) {
      const words = occurrences(block, language, model);
      for (let start = 0; start < words.length; start++) {
        for (let end = start; end < Math.min(words.length, start + span); end++) {
          // Only words joined directly (Japanese) or by one space (multiword expressions).
          const gap = end > start ? block.slice(words[end - 1].index + words[end - 1].text.length, words[end].index) : '';
          if (gap !== (language === 'ja' ? '' : end > start ? ' ' : '')) break;
          const piece = block.slice(words[start].index, words[end].index + words[end].text.length);
          keys.add(model.matchKey(piece, language));
          if (language === 'en') for (const base of model.englishBases(model.matchKey(piece, language))) keys.add(base);
        }
      }
    }
  }
  return [...keys].sort();
}

// Each distinct word key and how often it occurs, as Reading Mode asks packs for dictionary forms.
export function wordCounts(language) {
  const model = readingModel();
  const counts = new Map();
  for (const entry of texts(language)) {
    for (const block of paragraphs(entry)) {
      for (const { key } of occurrences(block, language, model)) counts.set(key, (counts.get(key) || 0) + 1);
    }
  }
  return Object.fromEntries([...counts].sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)));
}

if (process.argv[2] === '--words') {
  process.stdout.write(JSON.stringify(Object.fromEntries(['en', 'ja', 'uk'].map(language => [language, wordCounts(language)])), null, 1) + '\n');
}
if (process.argv[2] === '--keys') {
  process.stdout.write(JSON.stringify(Object.fromEntries(['en', 'ja', 'uk'].map(language => [language, candidateKeys(language)]))));
}
