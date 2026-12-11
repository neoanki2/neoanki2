// The public-domain reading corpus and its fixture vocabulary packs, for the reader scenario
// tests. Texts come from Scripts/fetch-reading-corpus.py; packs (real dictionary entries
// restricted to the corpus) from Scripts/build-reading-fixture-packs.py.
// `node tests/corpus.mjs --keys` prints the candidate lookup keys the pack builder uses;
// `--words` prints each language's word keys with their counts (packs/corpus-words.json),
// `--spans` the Japanese spans Reading Mode asks about (packs/japanese-spans.json), and
// `--compounds` the spellings Reading Mode asks for hyphenated compounds (packs/compound-spellings.json).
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

// Word occurrences as Reading Mode segments a block: word-like segments with a letter. Japanese
// pieces are joined into dictionary words with `formsOf(key)`, the dictionary forms Reading Mode
// received for a span (none: the segmenter's pieces, as before the pack answers); particles are
// left out. In other languages, a hyphenated compound is one word when `formsOf` gives forms for
// one of its spellings (`compoundForms`), as Reading Mode joins it.
export function occurrences(block, language, model = readingModel(), formsOf = null) {
  const segmenter = new Intl.Segmenter(language, { granularity: 'word' });
  let segments = Array.from(segmenter.segment(block)).filter(segment => segment.isWordLike);
  if (model.primaryLanguage(language) === 'ja') {
    segments = model.japaneseWords(segments, text => formsOf?.(model.matchKey(text, language)));
  } else if (formsOf) {
    segments = model.joinCompounds(segments, block, text => compoundForms(text, language, formsOf, model).length > 0);
  }
  return segments.filter(segment => model.isCountableWord(segment, language))
    .map(segment => ({ text: segment.segment, index: segment.index, key: model.matchKey(segment.segment, language) }));
}

// The Japanese spans Reading Mode asks dictionary forms for: runs of pieces that may be one word.
export function japaneseSpans(model = readingModel()) {
  const segmenter = new Intl.Segmenter('ja', { granularity: 'word' });
  const keys = new Set();
  for (const entry of texts('ja')) {
    for (const block of paragraphs(entry)) {
      const pieces = Array.from(segmenter.segment(block)).filter(segment => segment.isWordLike);
      for (const span of model.japaneseSpans(pieces)) keys.add(model.matchKey(span, 'ja'));
    }
  }
  return [...keys].sort();
}

// The dictionary forms Reading Mode gives a hyphenated compound: those of its first spelling
// with forms (door-nail: doornail), as reading-page.js resolves it; [] keeps its parts apart.
export function compoundForms(text, language, formsOf, model = readingModel()) {
  const key = model.matchKey(text, language);
  const spellings = [...new Set([key, ...model.compoundSpellings(key, language).map(value => model.matchKey(value, language))])];
  return spellings.map(spelling => formsOf(spelling) || []).find(value => value.length) || [];
}

// Each hyphenated compound of the corpus with every spelling Reading Mode asks about for it.
export function compoundSpellings(language, model = readingModel()) {
  const keys = new Set();
  if (model.primaryLanguage(language) === 'ja') return [];
  const segmenter = new Intl.Segmenter(language, { granularity: 'word' });
  for (const entry of texts(language)) {
    for (const block of paragraphs(entry)) {
      const pieces = Array.from(segmenter.segment(block)).filter(segment => segment.isWordLike);
      for (const chain of model.hyphenChains(pieces, block)) {
        const key = model.matchKey(chain.text, language);
        keys.add(key);
        for (const spelling of model.compoundSpellings(key, language)) keys.add(model.matchKey(spelling, language));
      }
    }
  }
  return [...keys].sort();
}

// Fixture packs: the LexicalEntry JSON lines and descriptors the Swift scenario tests compile.
export const packManifest = () => JSON.parse(readFileSync(new URL('packs/manifest.json', here), 'utf8'));
export function packEntries(id) {
  return readFileSync(new URL(`packs/${id}.jsonl`, here), 'utf8').split('\n').filter(Boolean).map(line => JSON.parse(line));
}

// The dictionary forms each corpus word resolves to across the fixture packs, as recorded by
// the Swift scenario tests from the real pack resolver (packs/dictionary-forms.json).
export const recordedForms = () => JSON.parse(readFileSync(new URL('packs/dictionary-forms.json', here), 'utf8'));

// Candidate keys for the pack builder: every word, runs of up to `span` adjacent words
// (multiword expressions), and the Japanese spans Reading Mode asks about.
export function candidateKeys(language, span = language === 'ja' ? 4 : 3) {
  const model = readingModel();
  const keys = new Set(language === 'ja' ? japaneseSpans(model) : compoundSpellings(language, model));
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
// Japanese words are joined with `formsOf` (see `occurrences`); without it they are the
// segmenter's pieces, as in packs/corpus-words.json.
export function wordCounts(language, formsOf = null) {
  const model = readingModel();
  const counts = new Map();
  for (const entry of texts(language)) {
    for (const block of paragraphs(entry)) {
      for (const { key } of occurrences(block, language, model, formsOf)) counts.set(key, (counts.get(key) || 0) + 1);
    }
  }
  return Object.fromEntries([...counts].sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)));
}

if (process.argv[2] === '--words') {
  process.stdout.write(JSON.stringify(Object.fromEntries(['en', 'ja', 'uk'].map(language => [language, wordCounts(language)])), null, 1) + '\n');
}
if (process.argv[2] === '--compounds') {
  process.stdout.write(JSON.stringify(Object.fromEntries(['en', 'uk'].map(language => [language, compoundSpellings(language)])), null, 1) + '\n');
}
if (process.argv[2] === '--spans') process.stdout.write(JSON.stringify(japaneseSpans(), null, 1) + '\n');
if (process.argv[2] === '--keys') {
  process.stdout.write(JSON.stringify(Object.fromEntries(['en', 'ja', 'uk'].map(language => [language, candidateKeys(language)]))));
}
