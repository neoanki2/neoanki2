// Reader scenarios over the committed public-domain corpus (tests/corpus) with real dictionary
// answers: dictionary forms and exact lookups recorded from the real pack resolver by
// Tests/NeoAnkiAPITests/ReaderScenarioTests.swift over Open English WordNet, JMdict, and
// Kaikki/Wiktionary extracts. A reader reads a page, sees which words are known, opens words
// for their meanings, marks them, marks the rest, and makes cards. Known words are defined by
// each test. No browser: the extension's pure modules run in Node with Intl.Segmenter.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { lookupSpellings, rankedEntries, readingDefinitions } from '../core.js';
import {
  initialDraft, itemBody, meaningFromEntry, oldestPending, pendingKey, pendingMessage, readingCapture, rememberDefaults,
  rememberedDefaults, resolveChoice, sourceFor, suggestRoles,
} from '../creator-model.js';
import { manifest, occurrences, packManifest, paragraphs, readingModel, recordedForms, text, texts, wordCounts } from './corpus.mjs';

const model = readingModel();
const plain = value => JSON.parse(JSON.stringify(value));
const packs = packManifest().packs;
const packOf = language => packs.find(pack => pack.languages[0] === language).id;
const forms = recordedForms();
const lookups = JSON.parse(readFileSync(new URL('./corpus/packs/lookups.json', import.meta.url), 'utf8'));
// Dictionary forms as Reading Mode receives them: from the pack for the page language.
const formsOf = (language, key) => forms[packOf(language)][key] || [];
// An exact lookup as the panel and the Card Creator see it, best entry first.
const lookUp = (language, word) => rankedEntries(lookups[language][word][packOf(language)], word);
const entry = (language, slug) => texts(language).find(value => value.slug === slug);

// Known Words as the app reports them: each judgment keys its spelling and its dictionary form.
function snapshotOf(language, judgments) {
  const expressions = model.record(), lemmas = model.record();
  for (const { expression, lemma, judgment } of judgments) {
    expressions[model.matchKey(expression, language)] = judgment;
    lemmas[model.matchKey(lemma ?? expression, language)] = judgment;
  }
  return { language, expressions, lemmas };
}
const stateOf = (snapshot, word) => {
  const key = model.matchKey(word, snapshot.language);
  return model.stateFor(snapshot, key, formsOf(snapshot.language, key));
};
// A page as Reading Mode underlines it: every countable word with its state.
function page(snapshot, value, count = Infinity) {
  return paragraphs(value).slice(0, count).flatMap(block => occurrences(block, snapshot.language, model))
    .map(word => ({ ...word, phrase: false, state: model.stateFor(snapshot, word.key, formsOf(snapshot.language, word.key)) }));
}
// The dictionary form a judgment is saved with: the one form the pack agrees on, if any.
const lemmaOf = (language, key) => { const value = formsOf(language, key); return value.length === 1 ? value[0] : undefined; };
// A learner who knows the `count` most frequent dictionary forms of the corpus.
function frequentLearner(language, count) {
  const totals = new Map();
  for (const [key, times] of Object.entries(wordCounts(language))) {
    const lemma = model.matchKey(lemmaOf(language, key) ?? key, language);
    totals.set(lemma, (totals.get(lemma) || 0) + times);
  }
  return [...totals].sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : 1)).slice(0, count)
    .map(([lemma]) => ({ expression: lemma, lemma, judgment: 'known' }));
}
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
  assert.deepEqual(packs.map(pack => pack.provenance.license), ['CC BY 4.0',
    'JMdict CC BY-SA 4.0; Tatoeba sentences CC BY 2.0 FR or CC0 per sentence', 'CC BY-SA 4.0 and GFDL']);
});

test('English: inflections of known words read as known, through the pack and the English rules', () => {
  const learner = snapshotOf('en', ['be', 'say', 'go', 'have', 'animal', 'look', 'good', 'picture', 'man', 'do', 'it', 'scrooge']
    .map(word => ({ expression: word, lemma: word, judgment: 'known' })));
  // Irregular forms come from Open English WordNet: was → be, went → go, men → man.
  for (const word of ['was', 'were', 'is', 'been', 'went', 'had', 'men']) assert.equal(stateOf(learner, word), 'known', word);
  // OEWN lists "said" both as an adjective and as a form of say; knowing say is enough.
  assert.deepEqual(formsOf('en', 'said'), ['said', 'say']);
  assert.equal(stateOf(learner, 'said'), 'known');
  // "am" resolves to the acronym AM and to be.
  assert.deepEqual(formsOf('en', 'am'), ['AM', 'be']);
  assert.equal(stateOf(learner, 'am'), 'known');
  assert.deepEqual(formsOf('en', 'better'), ['better', 'good', 'well']);
  assert.equal(stateOf(learner, 'better'), 'known');
  // OEWN has no regular forms: animals and looked resolve to nothing, the English rules find them.
  for (const word of ['animals', 'looked', 'pictures']) {
    assert.deepEqual(formsOf('en', word), [], word);
    assert.equal(stateOf(learner, word), 'known', word);
  }
  // Contractions and possessives from the texts, straight and curly.
  for (const word of ["don't", 'don’t', "Scrooge's", 'Scrooge’s']) assert.equal(stateOf(learner, word), 'known', word);
  // "its" is a word of its own, not a plural of "it" (which OEWN lists only as the acronym IT).
  assert.deepEqual(plain(model.englishBases('its')), []);
  assert.equal(stateOf(learner, 'its'), 'unassessed');
  // Marking say not known keeps "said" unassessed even though it is also an adjective.
  const doubtful = snapshotOf('en', [{ expression: 'say', judgment: 'unfamiliar' }, { expression: 'be', judgment: 'known' }]);
  assert.equal(stateOf(doubtful, 'said'), 'unassessed');
  assert.equal(stateOf(doubtful, 'Was'), 'known', 'Capitalized sentence-initial words match too.');
});

test('English: a reader marks words on a page, ignores a name, marks the rest, and undoes it', () => {
  const alice = entry('en', 'alice-chapter-1');
  // The name is frequent enough to be among the learner's words; this reader has not judged it yet.
  const judgments = frequentLearner('en', 300).filter(value => value.lemma !== 'alice');
  let snapshot = snapshotOf('en', judgments);
  const before = model.coverage(page(snapshot, alice, 6));
  // 322 words on the first six paragraphs, 56 distinct words new to this reader.
  assert.deepEqual(plain(before), { counted: 322, known: 252, newWords: 56, percent: 78 });
  // Opening words: one known, a name ignored, one not known.
  const opened = ['rabbit', 'alice', 'waistcoat'];
  judgments.push({ expression: 'rabbit', lemma: 'rabbit', judgment: 'known' }, { expression: 'Alice', judgment: 'ignored' },
    { expression: 'waistcoat', lemma: 'waistcoat', judgment: 'unfamiliar' });
  snapshot = snapshotOf('en', judgments);
  const marked = page(snapshot, alice, 6);
  const after = model.coverage(marked);
  // Alice occurs six times and leaves the count; rabbit was already known; waistcoat is no longer new.
  assert.deepEqual(plain(after), { counted: 316, known: 252, newWords: 54, percent: 79 });
  assert.ok(marked.filter(word => word.key === 'rabbit').every(word => word.state === 'known'));
  assert.ok(marked.filter(word => word.key === 'alice').every(word => word.state === 'ignored'));
  // Mark the rest: every other unassessed word, once, lowercase, with its dictionary form.
  const touched = new Set(opened);
  const rest = plain(model.restOfPage(marked, { language: 'en', touched, formsOf: key => formsOf('en', key),
    lemmaOf: key => lemmaOf('en', key) }));
  const keys = rest.map(value => value.key);
  assert.equal(new Set(keys).size, keys.length);
  assert.ok(!keys.some(key => opened.includes(key)), 'Words opened on the page are left out.');
  assert.ok(rest.every(value => value.term.expression === value.term.expression.toLowerCase() || /^[A-Z]/.test(value.term.expression)));
  assert.ok(rest.every(value => value.judgment === 'known'));
  const withRest = snapshotOf('en', [...judgments, ...rest.map(value => ({ ...value.term, judgment: 'known' }))]);
  const done = model.coverage(page(withRest, alice, 6));
  assert.equal(done.newWords, 0);
  const unfamiliar = page(withRest, alice, 6).filter(word => word.state === 'unfamiliar').length;
  assert.equal(done.percent, Math.floor((done.counted - unfamiliar) * 100 / done.counted));
  // Undo restores the earlier states, and with them the coverage.
  assert.deepEqual(model.coverage(page(snapshotOf('en', judgments), alice, 6)), after);
});

test('English: meanings come from the best entry, and regular forms find their base entry', () => {
  const mode = { language: 'en', meaningLanguage: 'en' };
  // "said": the adjective and say; the panel offers both meanings and saves no dictionary form.
  const said = lookUp('en', 'said');
  assert.deepEqual(said.map(value => value.canonicalForm.text.value), ['said', 'say']);
  assert.ok(readingDefinitions(said, mode).some(value => value.meaning === 'express in words'));
  assert.equal(model.lemmaFromEntries(said, 'en'), undefined);
  assert.equal(model.lemmaFromEntries(lookUp('en', 'was'), 'en'), 'be');
  // Exact spellings rank before acronyms and other capitalizations.
  assert.deepEqual(lookUp('en', 'am').map(value => value.canonicalForm.text.value), ['am', 'am', 'be', 'AM', 'AM', 'Am']);
  // OEWN has no "animals"; the Card Creator and the panel look up "animal" instead.
  assert.deepEqual(lookUp('en', 'animals'), []);
  assert.deepEqual(lookupSpellings('Animals', 'en', model.englishBases), ['Animals', 'animal']);
  assert.ok(meaningFromEntry(lookUp('en', 'animal')[0]));
  assert.deepEqual(lookupSpellings('pictures', 'en-GB', model.englishBases).slice(0, 2), ['pictures', 'picture']);
  assert.deepEqual(lookupSpellings("don't", 'en', model.englishBases), ["don't"], 'Contractions keep their spelling.');
  assert.deepEqual(lookupSpellings('лисі', 'uk', model.englishBases), ['лисі'], 'Other languages rely on dictionary forms.');
  // Function words have no OEWN entry at all; numerals are not words.
  for (const word of ['the', 'and', 'of']) assert.deepEqual(formsOf('en', word), []);
  assert.equal(model.isCountableWord('1859'), false);
  // Archaic spellings: "colour" is in OEWN, "shew" and "to-day" are not (to-day splits into to | day).
  assert.ok(lookUp('en', 'colour').length);
  assert.deepEqual(lookUp('en', 'shew'), []);
  assert.deepEqual(occurrences('to-day', 'en', model).map(value => value.text), ['to', 'day']);
});

test('English Card Creator: a sentence from Pride and Prejudice becomes a sourced Basic card', () => {
  const novel = entry('en', 'pride-and-prejudice-chapters-1-2');
  const block = paragraphs(novel)[0];
  const around = sentenceAround('en', block, 'fortune');
  const request = readingCapture({ text: 'fortune', ...around, meaning: '' },
    { title: novel.title, url: novel.sourceURL, language: 'en' });
  assert.equal(request.capture.sentence, block);
  const meaning = meaningFromEntry(lookUp('en', 'fortune')[0]);
  assert.ok(meaning.length > 10, meaning);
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

test('Japanese: Intl.Segmenter splits text into pieces that are mostly, but not always, JMdict words', () => {
  const spellings = new Set();
  for (const value of Object.values(lookups.ja)) for (const entries of Object.values(value)) {
    for (const item of entries) spellings.add(item.canonicalForm.text.value);
  }
  const resolved = Object.entries(wordCounts('ja'));
  const known = resolved.filter(([key]) => formsOf('ja', key).length);
  // About nine in ten distinct segments resolve to a JMdict entry.
  assert.ok(known.length / resolved.length > 0.85, `${known.length} of ${resolved.length}`);
  // Conjugations split into stems and endings that JMdict does not list: 云った → 云 | っ | た.
  const split = occurrences('云った', 'ja', model).map(value => value.text);
  assert.ok(split.length > 1, split.join('|'));
  for (const piece of ['云', 'っ']) assert.deepEqual(formsOf('ja', piece), [], piece);
  // っ is counted as a word that can never be assessed through the dictionary.
  assert.equal(model.isCountableWord('っ'), true);
  // Particles are their own words but resolve to unrelated homographs: の → 乃, 幅, 箆, 野.
  assert.deepEqual(formsOf('ja', 'の'), ['乃', '幅', '箆', '野']);
  // 々 stays with its kanji (時々), and the full-width repetition mark alone is a JMdict entry.
  assert.ok(occurrences('清は時々台所で', 'ja', model).some(value => value.text === '時々'));
  assert.equal(meaningFromEntry(lookUp('ja', '々')[0]), 'kanji repetition mark');
});

test('Japanese: a reader knows dictionary words, and conjugated forms stay unassessed', () => {
  const learner = snapshotOf('ja', ['親譲り', '紳士', '犬', '飛び降りる', '有る', '或る'].map(word => ({ expression: word, judgment: 'known' })));
  assert.equal(stateOf(learner, '親譲り'), 'known');
  // ある resolves to 或る and 有る; the reader must know both for the kana spelling to count.
  assert.deepEqual(formsOf('ja', 'ある'), ['或る', '有る']);
  assert.equal(stateOf(learner, 'ある'), 'known');
  assert.equal(stateOf(snapshotOf('ja', [{ expression: '有る', judgment: 'known' }]), 'ある'), 'unassessed');
  // JMdict has no conjugations: knowing 飛び降りる does not cover 飛び降りて on the page.
  assert.deepEqual(formsOf('ja', '飛び降りて'), []);
  assert.equal(stateOf(learner, '飛び降りて'), 'unassessed');
  const botchan = entry('ja', 'botchan-1');
  const coverage = model.coverage(page(snapshotOf('ja', frequentLearner('ja', 300)), botchan, 5));
  assert.ok(coverage.percent > 50 && coverage.percent < 100, JSON.stringify(coverage));
});

test('Japanese: meanings come from JMdict for headwords, kana spellings, and readings', () => {
  const mode = { language: 'ja', meaningLanguage: 'en' };
  assert.equal(meaningFromEntry(lookUp('ja', '親譲り')[0]), 'inheritance from a parent (property, trait, physique, etc.)');
  assert.ok(readingDefinitions(lookUp('ja', 'あたま'), mode)[0].meaning.startsWith('head'));
  assert.ok(lookUp('ja', '下人').length === 1, 'The compound is in JMdict even though the segmenter splits it.');
  // ない includes the archaic reading of 地震 (earthquake) among its entries.
  assert.ok(lookUp('ja', 'ない').some(value => value.canonicalForm.text.value === '地震'));
  assert.equal(model.lemmaFromEntries(lookUp('ja', 'ある'), 'ja'), undefined, 'Two dictionary forms: no lemma is saved.');
  assert.deepEqual(lookUp('ja', '飛び降りて'), []);
  // Historical kana in たけくらべ has no entry: といふ (modern という).
  assert.deepEqual(lookUp('ja', 'といふ'), []);
});

test('Ukrainian: apostrophes, stress marks, and case forms resolve to the right dictionary form', () => {
  for (const spelling of ["м'яса", 'м’яса', 'мʼяса']) assert.equal(model.matchKey(spelling, 'uk'), "м'яса");
  assert.equal(model.matchKey('кни́жка', 'uk'), 'книжка');
  assert.notEqual(model.matchKey('ґрунт', 'uk'), model.matchKey('грунт', 'uk'), 'ґ and г are different letters.');
  // Exact lookups find stressed forms and every apostrophe variant (NeoAnkiVocabularyKit search).
  for (const spelling of ["м'яса", 'м’яса', 'мʼяса']) {
    assert.deepEqual(lookUp('uk', spelling).map(value => value.canonicalForm.text.value), ["м'ясо", "м'яса"], spelling);
  }
  assert.deepEqual(lookUp('uk', 'кни́жка').map(value => value.canonicalForm.text.value), ['книжка']);
  assert.deepEqual(lookUp('uk', 'псами').map(value => value.canonicalForm.text.value), ['пес']);
  const learner = snapshotOf('uk', ['ліс', 'пес', 'рука', 'гордий', 'лис', "м'ясо"].map(word => ({ expression: word, judgment: 'known' })));
  for (const word of ['лісу', 'псами', 'гордим']) assert.equal(stateOf(learner, word), 'known', word);
  // Wiktionary also lists лісі and руками as entries of their own (an adverbial руками), so
  // knowing ліс and рука leaves them unassessed.
  assert.deepEqual(formsOf('uk', 'лісі'), ['лісі', 'ліс']);
  assert.deepEqual(formsOf('uk', 'руками'), ['руками', 'рука']);
  for (const word of ['Лісі', 'руками']) assert.equal(stateOf(learner, word), 'unassessed', word);
  assert.equal(stateOf(learner, 'м’яса'), 'unassessed', "Wiktionary also lists м'яса as its own entry, so it stays ambiguous.");
  // лиса is the genitive of лис and the feminine of лисий (bald): knowing лис is not enough.
  assert.deepEqual(formsOf('uk', 'лиса'), ['лиса', 'лис', 'лисий']);
  assert.equal(stateOf(learner, 'лиса'), 'unassessed');
  // Wiktionary's pronoun tables list the whole paradigm under each pronoun, and the eight-form
  // limit cuts я from the forms of мене: knowing я never makes мене known.
  assert.deepEqual(formsOf('uk', 'мене'), ['мене', 'Мен', 'ви', 'вона', 'вони', 'воно', 'він', 'його']);
  assert.equal(stateOf(snapshotOf('uk', [{ expression: 'я', judgment: 'known' }]), 'мене'), 'unassessed');
  // 1903 orthography (осїннї for осінні) and 1920s ґ spellings (соціольоґії) have no entry.
  assert.deepEqual(lookUp('uk', 'осїннї'), []);
  assert.deepEqual(lookUp('uk', 'соціольоґії'), []);
});

test('Ukrainian: meanings prefer real glosses over Wiktionary form-of notes', () => {
  const mode = { language: 'uk', meaningLanguage: 'en' };
  const meat = lookUp('uk', 'м’яса');
  assert.equal(meaningFromEntry(meat[0]), 'meat; flesh (especially muscle); cannon fodder');
  assert.deepEqual(readingDefinitions(meat, mode).map(value => value.meaning), ['meat', 'flesh (especially muscle)', 'cannon fodder']);
  const fox = readingDefinitions(lookUp('uk', 'лиса'), mode).map(value => value.meaning);
  assert.deepEqual(fox, ['fox', 'bald, bald-headed, hairless']);
  // A form-of note is still shown when the dictionary has nothing else.
  const onlyForm = [{ canonicalForm: { text: { value: 'лиса' } }, senses: [{ labels: ['form-of'],
    definitions: [{ text: { value: 'genitive singular of лис (lys)', language: 'en' } }] }] }];
  assert.deepEqual(readingDefinitions(onlyForm, mode).map(value => value.meaning), ['genitive singular of лис (lys)']);
  // Every pronoun of the paradigm comes back for мене, the reader must pick a meaning.
  assert.ok(readingDefinitions(lookUp('uk', 'мене'), mode).length > 10);
  // Latin words on a Ukrainian page can match Wiktionary romanizations: "ja" finds я.
  assert.ok(lookUp('uk', 'ja').some(value => value.canonicalForm.text.value === 'я'));
});

test('Ukrainian Card Creator: a fable sentence becomes a card with the page language and a clean meaning', () => {
  const fable = entry('uk', 'farbovanyi-lys');
  const block = paragraphs(fable).find(value => value.includes("м'яса"));
  const around = sentenceAround('uk', block, "м'яса");
  const { capture } = readingCapture({ text: "м'яса", ...around }, { title: fable.title, url: fable.sourceURL, language: 'uk' });
  assert.ok(capture.sentence.includes('затроєного') && capture.sentence.length < block.length);
  const draft = initialDraft(capture, { meaning: meaningFromEntry(lookUp('uk', "м'яса")[0]) });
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

// One assertion per entry of docs/testing/dictionary-quirks.md not covered by a scenario above.
test('dictionary quirk catalogue: each recorded quirk stays as documented', () => {
  const all = language => texts(language).map(text).join('\n');
  const canonical = (language, word) => lookUp(language, word).map(value => value.canonicalForm.text.value);
  const knows = (language, ...words) => snapshotOf(language, words.map(word => ({ expression: word, judgment: 'known' })));
  // English homographs: two OEWN entries for "bank" (noun and verb); a learner's "bank" covers both.
  assert.deepEqual(canonical('en', 'bank'), ['bank', 'bank']);
  assert.deepEqual(canonical('en', 'lead'), ['lead']);
  // Self-only forms: OEWN lists "days" and "taking" as entries of their own, so the pack gives
  // no base; the English rules still reach day and take.
  assert.deepEqual(formsOf('en', 'days'), ['days']);
  assert.deepEqual(formsOf('en', 'taking'), ['taking']);
  assert.equal(stateOf(knows('en', 'day', 'take'), 'days'), 'known');
  assert.equal(stateOf(knows('en', 'day', 'take'), 'taking'), 'known');
  // Capitals: "it" and "i" match acronyms and letters (IT, I = iodine); "Mr" keeps its capital.
  assert.deepEqual(formsOf('en', 'it'), ['IT']);
  assert.equal(meaningFromEntry(lookUp('en', 'i')[0]), 'used of a single unit or thing; not two or more');
  assert.deepEqual(formsOf('en', 'mr'), ['Mr']);
  assert.deepEqual(formsOf('en', 'netherfield'), [], 'Proper nouns from the novels have no entry.');
  // Hyphenated words split; o'clock and contractions stay whole; roman numerals count as words.
  assert.deepEqual(occurrences('door-nail', 'en', model).map(value => value.text), ['door', 'nail']);
  assert.deepEqual(canonical('en', "o'clock"), ["o'clock"]);
  assert.deepEqual(plain(occurrences('CHAPTER XVII. 1843', 'en', model).map(value => value.key)), ['chapter', 'xvii']);
  // British spellings are in OEWN; the texts mix straight (71) and curly (36) apostrophes.
  assert.deepEqual(canonical('en', 'favourable'), ['favourable']);
  assert.deepEqual([(all('en').match(/'/g) || []).length, (all('en').match(/’/g) || []).length], [71, 36]);
  assert.equal(model.matchKey('Scrooge’s', 'en'), 'scrooge’s', 'English keys keep the curly apostrophe; the English rules fold it.');
  // Japanese: kana spellings find kanji headwords, readings return many homographs.
  assert.deepEqual(canonical('ja', 'ぴかぴか'), ['ピカピカ']);
  assert.ok(canonical('ja', '頭').length >= 5);
  assert.deepEqual(canonical('ja', 'ました'), ['真下'], 'A conjugation ending matches an unrelated reading.');
  for (const piece of ['ありま', '云', 'っ']) assert.deepEqual(canonical('ja', piece), [], piece);
  // The extractor removes ruby and editorial notes; the texts have no ゐ, ゑ, ヶ, or full-width digits,
  // so those segmenter cases are pinned on synthetic text.
  assert.ok(!/[《》｜［］]/.test(all('ja')));
  assert.deepEqual(occurrences('ラーメンをちょっとゐる１２３ヶ月', 'ja', model).map(value => value.text), ['ラーメン', 'を', 'ちょっと', 'ゐる', 'ヶ月']);
  // Ukrainian: case forms with one lemma (думи → дума, умру → умерти); в also resolves to у and the letter В.
  assert.deepEqual(formsOf('uk', 'думи'), ['дума']);
  assert.deepEqual(formsOf('uk', 'умру'), ['умерти']);
  assert.deepEqual(formsOf('uk', 'в'), ['В', 'у']);
  assert.equal(stateOf(knows('uk', 'у'), 'в'), 'unassessed', 'The letter В keeps в from reading as known.');
  // The whole pronoun paradigm comes back for я and його; the eight-form cap applies.
  assert.equal(formsOf('uk', 'я').length, 8);
  assert.deepEqual(formsOf('uk', 'його').slice(0, 2), ['його', 'йога']);
  // Latin titles on Ukrainian pages have no entry; "ja" reaches я through a romanization.
  assert.deepEqual(canonical('uk', 'intermezzo'), []);
  assert.ok(canonical('uk', 'ja').includes('я'));
  // Older orthography: ґ (1920s), ї for і (1903), ъ (1876: кровъю); none has an entry.
  assert.ok((all('uk').match(/ґ/g) || []).length >= 10);
  assert.ok(Object.hasOwn(wordCounts('uk'), 'кровъю'));
  assert.deepEqual(formsOf('uk', 'кровъю'), []);
  assert.deepEqual(canonical('uk', 'ґрунт'), []);
  // Definitions are English in this pack; лисиця also finds лис through a listed form.
  assert.deepEqual(canonical('uk', 'лисиця'), ['лисиця', 'лис']);
  assert.ok(readingDefinitions(lookUp('uk', 'лисиця'), { language: 'uk', meaningLanguage: 'en' }).every(value => /^[\x20-\x7e]+$/.test(value.meaning)));
});
