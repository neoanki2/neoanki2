// Golden Reading Mode analysis from the extension's JavaScript, for the Swift port's parity tests
// (Tests/NeoAnkiReadingTests/ReadingParityTests.swift, docs/testing/reading-parity.md).
// Runs reading-model.js and the segmentation reading-page.js applies (Intl.Segmenter words,
// Japanese joining, hyphenated compounds, tracked phrases, states, coverage, "mark the rest",
// and the sentence context of a selection) over the corpus, with the dictionary forms recorded
// from the fixture packs (packs/dictionary-forms.json) and fixed Known Words snapshots.
//   node tests/reading-golden.mjs           write Tests/NeoAnkiReadingTests/Fixtures/js-golden-*.json
//   node tests/reading-golden.mjs --check   fail when the committed goldens differ
import { readFileSync, writeFileSync } from 'node:fs';
import { packManifest, paragraphs, readingModel, recordedForms, texts } from './corpus.mjs';

const model = readingModel();
const fixtures = new URL('../../../Tests/NeoAnkiReadingTests/Fixtures/', import.meta.url);
const packs = packManifest().packs;
const forms = recordedForms();
const packOf = language => packs.find(pack => pack.languages[0] === language).id;
const kinds = { word: 'w', compound: 'c', phrase: 'p' };

function analyzer(language) {
  const word = new Intl.Segmenter(language, { granularity: 'word' });
  const sentence = new Intl.Segmenter(language, { granularity: 'sentence' });
  const japanese = model.primaryLanguage(language) === 'ja';
  const keyOf = text => model.matchKey(text, language);
  // Every key the pack has answered: the steady state of reading-page.js once all are asked.
  const formsOf = key => forms[packOf(language)][key] || [];
  const spellingsOf = key => [...new Set([key, ...model.compoundSpellings(key, language).map(keyOf)])];
  const compoundForms = key => spellingsOf(key).map(formsOf).find(value => value.length) || [];
  const wordCount = text => Array.from(word.segment(text)).filter(value => value.isWordLike).length;

  // reading-page.js wordsOf: Japanese pieces joined into dictionary words; elsewhere hyphenated
  // compounds the dictionary knows joined into one word.
  function tokensOf(text, snapshot) {
    const pieces = Array.from(word.segment(text)).filter(value => value.isWordLike);
    if (japanese) {
      return model.japaneseWords(pieces, value => formsOf(keyOf(value)), value => Object.hasOwn(snapshot.expressions, keyOf(value)));
    }
    return model.joinCompounds(pieces, text, value => compoundForms(keyOf(value)).length > 0);
  }

  // reading-page.js segment(): units, their dictionary forms (a joined compound takes those of its
  // first spelling the pack knows), state, and the lemma a judgment would save (lemmaFor).
  function unitsOf(text, snapshot, phrases) {
    const tokens = tokensOf(text, snapshot);
    const compound = new Set(tokens.filter(token => token.compound).map(token => token.index));
    const counted = model.readingUnits(tokens, text, { phrases: phrases.phrases, limit: phrases.limit, language, keyOf });
    const countable = new Set(counted.filter(unit => !unit.phrase).map(unit => unit.start));
    const units = counted.map(unit => ({ ...unit, kind: unit.phrase ? 'phrase' : compound.has(unit.start) ? 'compound' : 'word', countable: true }));
    // Tokens Reading Mode does not underline (numbers, Japanese particles), outside any phrase.
    const covered = (start, end) => counted.some(unit => unit.phrase && unit.start <= start && end <= unit.end);
    for (const token of tokens) {
      const end = token.index + token.segment.length;
      if (countable.has(token.index) || covered(token.index, end)) continue;
      units.push({ start: token.index, end, text: token.segment, key: keyOf(token.segment), phrase: false, kind: 'word', countable: false });
    }
    units.sort((left, right) => left.start - right.start || left.end - right.end);
    return units.map(unit => {
      const resolved = unit.kind === 'compound' ? compoundForms(unit.key) : formsOf(unit.key);
      return { ...unit, forms: resolved, state: model.stateFor(snapshot, unit.key, resolved), judgmentLemma: lemmaFor(unit.key, resolved) };
    });
  }

  function lemmaFor(key, resolved) {
    const lemma = resolved?.length === 1 || (japanese && resolved?.length) ? resolved[0] : undefined;
    return lemma !== undefined && keyOf(lemma) === key && lemma !== lemma.toLowerCase() ? undefined : lemma;
  }

  return { keyOf, wordCount, unitsOf, lemmaFor, segmenters: { word, sentence }, formsOf, compoundForms };
}

const record = map => Object.fromEntries(Object.entries(map).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)));

// Known Words as the app reports them: each judgment keys its spelling and its dictionary form.
function snapshotOf(language, judgments) {
  const expressions = model.record(), lemmas = model.record();
  for (const { expression, lemma, judgment } of judgments) {
    expressions[model.matchKey(expression, language)] = judgment;
    lemmas[model.matchKey(lemma ?? expression, language)] = judgment;
  }
  return { language, expressions: record(expressions), lemmas: record(lemmas) };
}

// A learner who knows the corpus's most frequent dictionary forms, marks some next ones not known,
// learning, or ignored, and tracks a few phrases seen on the pages.
function learnerOf(language, tools) {
  const plain = { language, expressions: {}, lemmas: {} };
  const none = { phrases: new Set(), limit: 1 };
  const totals = new Map();
  const phrases = [];
  let seen = 0;
  for (const entry of texts(language)) {
    for (const block of paragraphs(entry)) {
      const units = tools.unitsOf(block, plain, none).filter(unit => unit.countable);
      for (const [index, unit] of units.entries()) {
        const value = tools.lemmaFor(unit.key, unit.forms) ?? unit.key;
        const lemma = model.matchKey(value, language);
        totals.set(lemma, (totals.get(lemma) || 0) + 1);
        // Every 211th word with the one or two after it, when they follow it directly or after one space.
        const gap = language === 'ja' ? '' : ' ';
        if (++seen % 211 === 0) {
          const size = 2 + (seen % 2);
          const run = units.slice(index, index + size);
          if (run.length === size && run.every((part, at) => !at || block.slice(run[at - 1].end, part.start) === gap)) {
            phrases.push(block.slice(run[0].start, run[size - 1].end));
          }
        }
      }
    }
  }
  const ranked = [...totals].sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : 1)).map(([lemma]) => lemma);
  const judgments = ranked.slice(0, 300).map(lemma => ({ expression: lemma, lemma, judgment: 'known' }));
  for (const [offset, judgment] of [[300, 'unfamiliar'], [310, 'learning'], [320, 'ignored']]) {
    for (const lemma of ranked.slice(offset, offset + 10)) judgments.push({ expression: lemma, lemma, judgment });
  }
  for (const [index, phrase] of phrases.entries()) judgments.push({ expression: phrase, judgment: index % 3 ? 'known' : 'learning' });
  return snapshotOf(language, judgments);
}

const compactUnit = unit => [unit.start, unit.end, kinds[unit.kind], unit.state, unit.countable ? 1 : 0, unit.forms, unit.judgmentLemma ?? null];

function golden(language) {
  const tools = analyzer(language);
  const snapshots = { plain: { language, expressions: {}, lemmas: {} }, learner: learnerOf(language, tools) };
  const result = { language, generator: 'Extensions/Chrome/tests/reading-golden.mjs', icu: process.versions.icu,
    unit: '[start, end, kind (w word, c compound, p phrase), state, countable, forms, judgmentLemma]',
    snapshots, texts: [] };
  for (const entry of texts(language)) {
    const blocks = paragraphs(entry);
    // Each block's word-like segments as Intl.Segmenter gives them: flat [index, length, ...].
    const pieces = block => Array.from(tools.segmenters.word.segment(block)).filter(value => value.isWordLike)
      .flatMap(value => [value.index, value.segment.length]);
    const text = { slug: entry.slug, blocks: blocks.map(block => ({ length: block.length, pieces: pieces(block), units: {} })),
      coverage: {}, rest: {}, contexts: [] };
    for (const [name, snapshot] of Object.entries(snapshots)) {
      const phrases = model.phraseSet(Object.keys(snapshot.expressions), language, tools.wordCount);
      const all = [];
      for (const [index, block] of blocks.entries()) {
        const units = tools.unitsOf(block, snapshot, phrases);
        text.blocks[index].units[name] = units.map(compactUnit);
        all.push(...units.filter(unit => unit.countable));
      }
      text.coverage[name] = model.coverage(all);
      // Words opened on the page: every 50th.
      const touched = new Set(all.filter((_, index) => index % 50 === 0).map(unit => unit.key));
      const formsByKey = new Map(all.map(unit => [unit.key, unit.forms]));
      text.rest[name] = { touched: [...touched], entries: model.restOfPage(all, { language, touched,
        formsOf: key => formsByKey.get(key), lemmaOf: key => tools.lemmaFor(key, formsByKey.get(key)) }) };
    }
    // The sentence context of a selection: every 23rd word alone, and with the word after it.
    let count = 0;
    for (const [index, block] of blocks.entries()) {
      const units = text.blocks[index].units.plain.filter(unit => unit[4]);
      for (const [at, unit] of units.entries()) {
        if (count++ % 23) continue;
        for (const end of [unit[1], units[at + 1]?.[1]].filter(value => value !== undefined)) {
          const expression = block.slice(unit[0], end).trim();
          text.contexts.push({ block: index, start: unit[0], end, ...model.sentenceContext(block, unit[0], end, expression, language, tools.segmenters) });
        }
      }
    }
    result.texts.push(text);
  }
  return result;
}

let stale = false;
for (const language of ['en', 'ja', 'uk']) {
  const url = new URL(`js-golden-${language}.json`, fixtures);
  const value = JSON.stringify(golden(language)) + '\n';
  if (process.argv[2] === '--check') {
    let committed = '';
    try { committed = readFileSync(url, 'utf8'); } catch { /* missing */ }
    if (committed !== value) { stale = true; console.error(`${url.pathname} is out of date; run node tests/reading-golden.mjs`); }
  } else {
    writeFileSync(url, value);
    console.log(`${language}: ${Buffer.byteLength(value)} bytes`);
  }
}
if (stale) process.exit(1);
