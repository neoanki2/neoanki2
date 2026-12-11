// Reader scenarios over the committed public-domain corpus (tests/corpus) with real dictionary
// answers: dictionary forms and exact lookups recorded from the real pack resolver by
// Tests/NeoAnkiAPITests/ReaderScenarioTests.swift over Open English WordNet, JMdict, and
// Kaikki/Wiktionary extracts. A reader reads a page, sees which words are known, opens words
// for their meanings, marks them, marks the rest, and makes cards. Known words are defined by
// each test. No browser: the extension's pure modules run in Node with Intl.Segmenter.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { functionWord, functionWordNote, functionWordOf, hasClosedClassEntry, inWordsAlphabet, lookupSpellings, oneClickEntries,
  onlyOtherCapitalization, ownCapitalized, rankedEntries, readingDefinitions, withNotes } from '../core.js';
import {
  initialDraft, itemBody, meaningFromEntry, oldestPending, pendingKey, pendingMessage, readingCapture, rememberDefaults,
  rememberedDefaults, resolveChoice, sourceFor, suggestRoles,
} from '../creator-model.js';
import { compoundForms, manifest, occurrences, packManifest, paragraphs, readingModel, recordedForms, text, texts, wordCounts } from './corpus.mjs';

const model = readingModel();
const plain = value => JSON.parse(JSON.stringify(value));
const packs = packManifest().packs;
const packOf = language => packs.find(pack => pack.languages[0] === language).id;
const forms = recordedForms();
const lookups = JSON.parse(readFileSync(new URL('./corpus/packs/lookups.json', import.meta.url), 'utf8'));
// Dictionary forms as Reading Mode receives them: from the pack for the page language.
const formsOf = (language, key) => forms[packOf(language)][key] || [];
// An exact lookup as the panel and the Card Creator see it, best entry first.
// Entries in another alphabet than the word are left out, as Reading Mode and the Card Creator do.
const lookUp = (language, word) => rankedEntries(inWordsAlphabet(lookups[language][word][packOf(language)], word), word);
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
// The words of a block as Reading Mode underlines them; Japanese pieces join with the pack's forms.
const words = (block, language) => occurrences(block, language, model, key => formsOf(language, key));
// A page as Reading Mode underlines it: every countable word with its state.
function page(snapshot, value, count = Infinity) {
  return paragraphs(value).slice(0, count).flatMap(block => words(block, snapshot.language))
    .map(word => ({ ...word, phrase: false, state: model.stateFor(snapshot, word.key, formsOf(snapshot.language, word.key)) }));
}
// The dictionary form a judgment is saved with: the one form the pack agrees on, if any; in
// Japanese, the best of the forms, which the pack lists first.
const lemmaOf = (language, key) => {
  const value = formsOf(language, key);
  return value.length === 1 || (language === 'ja' && value.length) ? value[0] : undefined;
};
// A learner who knows the `count` most frequent dictionary forms of the corpus.
function frequentLearner(language, count) {
  const totals = new Map();
  for (const [key, times] of Object.entries(wordCounts(language, key => formsOf(language, key)))) {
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
  assert.deepEqual(packs.map(pack => pack.provenance.license), ['Open English WordNet CC BY 4.0; usage counts from the OANC '
    + 'written word list by Lingevo (unrestricted use) and Princeton WordNet 3.1 SemCor counts (WordNet 3.1 license); archaic '
    + 'spellings from English Wiktionary via Kaikki.org, CC BY-SA 4.0 and GFDL',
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
  // "am" resolves to its own lowercase entry (the time of day) and to be; the acronym AM is left out.
  assert.deepEqual(formsOf('en', 'am'), ['am', 'be']);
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
  // 318 words on the first six paragraphs, 57 distinct words new to this reader. The pack knows
  // rabbit-hole (as "rabbit hole") and daisy-chain, so each reads as one word: four fewer words.
  assert.deepEqual(plain(before), { counted: 318, known: 244, newWords: 57, percent: 76 });
  // Opening words: one known, a name ignored, one not known.
  const opened = ['rabbit', 'alice', 'waistcoat'];
  judgments.push({ expression: 'rabbit', lemma: 'rabbit', judgment: 'known' }, { expression: 'Alice', judgment: 'ignored' },
    { expression: 'waistcoat', lemma: 'waistcoat', judgment: 'unfamiliar' });
  snapshot = snapshotOf('en', judgments);
  const marked = page(snapshot, alice, 6);
  const after = model.coverage(marked);
  // Alice occurs six times and leaves the count; rabbit was already known; waistcoat is no longer new.
  assert.deepEqual(plain(after), { counted: 312, known: 244, newWords: 55, percent: 78 });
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
  // "said": say and the adjective; say is used far more (OANC), so its meaning comes first. The
  // panel offers both meanings and saves no dictionary form.
  const said = lookUp('en', 'said');
  assert.deepEqual(said.map(value => value.canonicalForm.text.value), ['say', 'said']);
  assert.ok(readingDefinitions(said, mode).some(value => value.meaning === 'express in words'));
  assert.equal(model.lemmaFromEntries(said, 'en'), undefined);
  assert.equal(model.lemmaFromEntries(lookUp('en', 'was'), 'en'), 'be');
  // Lowercase entries rank before acronyms and other capitalizations; be, used far more than the
  // nouns spelled am, comes first.
  assert.deepEqual(lookUp('en', 'am').map(value => value.canonicalForm.text.value), ['be', 'am', 'am', 'AM', 'AM', 'Am']);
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
  // British spellings: "colour" is in OEWN. "shew" is too (verb, form shewn), but no corpus text uses it, so
  // the corpus extract leaves it out. to-day is not in the corpus either; on a page it splits into to | day
  // until the pack answers, then joins as today (see the compound test).
  assert.ok(lookUp('en', 'colour').length);
  assert.deepEqual(lookUp('en', 'shew'), []);
  assert.deepEqual(occurrences('to-day', 'en', model).map(value => value.text), ['to', 'day']);
});

// An exact search as the pack answers it, for the spellings recorded in lookups.json.
// Exact search ignores case: IT and May are recorded as it and may.
const search = language => async spelling => {
  const recorded = lookups[language][spelling] ?? lookups[language][spelling.toLowerCase()];
  assert.ok(recorded, `lookups.json records ${spelling}`);
  return recorded[packOf(language)];
};
// The word panel's meanings and notes as reading-worker.js composes them: the first spelling with
// meanings of its own (the word, then its base forms), then the function-word notes.
function panel(word, { initial = false } = {}) {
  const mode = { language: 'en', meaningLanguage: 'en' };
  const results = lookupSpellings(word, 'en', model).map(spelling => {
    const recorded = lookups.en[spelling] ?? lookups.en[spelling.toLowerCase()];
    const options = spelling === word ? { initial } : {};
    const entries = rankedEntries(recorded?.[packOf('en')] || [], spelling, options);
    return { meanings: readingDefinitions(entries, mode), spelling, closedClass: hasClosedClassEntry(entries),
      ownSpelling: entries.some(value => value.canonicalForm.text.value === spelling),
      ...(onlyOtherCapitalization(entries, spelling, options)
        ? { otherCapitalization: true, ...(ownCapitalized(entries, spelling) ? { ownCapitalized: true } : {}) } : {}) };
  });
  const found = results.find(value => value.meanings.length && !value.otherCapitalization);
  const capitalized = results.find(value => value.meanings.length && value.ownCapitalized && value.spelling === word);
  if (!found && capitalized) {
    const { otherCapitalization, ownCapitalized: own, ...value } = capitalized;
    return withNotes(value, word, 'en', { initial });
  }
  return withNotes(found ?? results.find(value => value.meanings.length) ?? results[0], word, 'en', { initial });
}
const head = entries => entries[0] && [entries[0].canonicalForm.text.value,
  entries[0].canonicalForm.grammaticalFeatures.find(trait => trait.name === 'partOfSpeech')?.value];

test('English: homographs rank by use, capitals by position, and function words get a note', async () => {
  const mode = { language: 'en', meaningLanguage: 'en' };
  // OEWN lists nouns before verbs; usage counts from the OANC word list put the common verb first
  // (come: 4,067 uses as a verb, 36 as the noun "semen").
  for (const word of ['come', 'see', 'have', 'do']) assert.deepEqual(head(lookUp('en', word)), [word, 'verb'], word);
  assert.equal(readingDefinitions(lookUp('en', 'come'), mode)[0].meaning,
    'move toward, travel toward something or somebody or approach something or somebody');
  // A form of a lemma used far more than the word's own entries comes first: am is be (147,913
  // uses), not the noun "am" (no usage count); fell is fall, not the animal skin. wound, ground,
  // and lay keep their own entries, used about as much as their lemma.
  const firstMeaning = word => readingDefinitions(lookUp('en', word), mode)[0].meaning;
  assert.match(firstMeaning('am'), /^have the quality of being/);
  assert.deepEqual(head((await oneClickEntries('am', 'en', model, search('en'))).entries), ['be', 'verb']);
  for (const [word, lemma] of [['am', 'be'], ['are', 'be'], ['fell', 'fall'], ['felt', 'feel'], ['said', 'say'],
    ['found', 'find'], ['saw', 'see'], ['spoke', 'speak'], ['thought', 'think']]) {
    assert.deepEqual(head(lookUp('en', word)), [lemma, 'verb'], word);
    assert.deepEqual(head((await oneClickEntries(word, 'en', model, search('en'))).entries), [lemma, 'verb'], word);
  }
  // lay keeps its own verb (342 uses; lie 554). The fixture has no own entries for wound and
  // ground; tests/unit.test.js covers them with OEWN's counts.
  assert.deepEqual(head(lookUp('en', 'lay')), ['lay', 'verb']);
  // Without usage counts (another pack) the own entry stays first.
  const unranked = lookups.en.am[packOf('en')].map(value => ({ ...value, canonicalForm: { ...value.canonicalForm,
    grammaticalFeatures: value.canonicalForm.grammaticalFeatures.filter(trait => !trait.name.startsWith('neoanki.')) } }));
  assert.equal(head(rankedEntries(unranked, 'am'))[0], 'am');
  // A capitalized word that starts a sentence reads as the lowercase word: Do is the verb, not
  // the degree DO; In is not indium, He is not helium. Inside a sentence, He keeps its spelling.
  const initial = (word, text) => head(rankedEntries(lookups.en[word][packOf('en')], text, { initial: true }));
  assert.deepEqual(initial('do', 'Do'), ['do', 'verb']);
  assert.equal(initial('in', 'In')[0], 'in');
  assert.equal(initial('he', 'He')[0], 'he');
  assert.equal(head(rankedEntries(lookups.en.he[packOf('en')], 'He'))[0], 'He');
  // A lowercase word found only in capitals has no entry of its own: "it" (only the acronym IT)
  // gets no One-Click meaning; "windows" (only the trademark) takes the meaning of window.
  assert.ok(onlyOtherCapitalization(lookUp('en', 'it'), 'it'));
  assert.equal(await oneClickEntries('it', 'en', model, search('en')), null);
  assert.equal(onlyOtherCapitalization(lookUp('en', 'it'), 'IT'), false, 'All caps is its own spelling.');
  assert.deepEqual(head((await oneClickEntries('windows', 'en', model, search('en'))).entries), ['window', 'noun']);
  // Function words: a note, and no automatic meaning where OEWN covers almost none of their use.
  for (const word of ['a', 'he', 'will']) {
    const value = functionWord(word, 'en');
    assert.ok(value && !value.automatic, word);
    assert.match(functionWordNote(value, lookUp('en', word).length > 0), /^Function word \((determiner|pronoun|modal verb)\)\. /);
    assert.equal(await oneClickEntries(word, 'en', model, search('en')), null, word);
  }
  assert.equal(functionWordNote(functionWord('the', 'en'), false),
    'Function word (determiner). The dictionary has no entry for it. You can enter a meaning in the card set.');
  assert.ok(functionWord('like', 'en').automatic, 'like: OEWN covers enough of its use for a meaning.');
  assert.equal(functionWord('come', 'en'), null);
  assert.equal(functionWord('it', 'uk'), null);
  // Function words follow case: IT is information technology and May inside a sentence the month;
  // it, It and May at the start of a sentence, and I anywhere, get the note and no meaning.
  const entriesFor = (word, initial = false) => rankedEntries(lookups.en[word.toLowerCase()][packOf('en')], word, { initial });
  for (const [word, initial] of [['IT', false], ['May', false], ['US', false]]) {
    assert.equal(functionWord(word, 'en', { initial }), null, word);
  }
  assert.match(readingDefinitions(entriesFor('IT'), mode)[0].meaning, /information/);
  assert.deepEqual(head((await oneClickEntries('IT', 'en', model, search('en'))).entries), ['IT', 'noun']);
  assert.equal(readingDefinitions(entriesFor('May'), mode)[0].meaning, 'the month following April and preceding June');
  assert.deepEqual(head((await oneClickEntries('May', 'en', model, search('en'))).entries), ['May', 'noun']);
  for (const [word, initial] of [['it', false], ['It', true], ['May', true], ['I', false], ['I', true]]) {
    assert.equal(functionWord(word, 'en', { initial })?.automatic, false, word);
    assert.equal(await oneClickEntries(word, 'en', model, search('en'), { initial }), null, word);
  }
  // Capitalized inside a sentence, a word the dictionary has no entry spelled so is still one (My).
  assert.equal(functionWord('My', 'en', { ownSpelling: false }).kind, 'determiner');
  assert.equal(functionWord('My', 'en'), null);
  // A base form's function word counts: cannot is looked up as can, the modal verb, so the noun
  // "can" is not offered.
  assert.equal(await oneClickEntries('cannot', 'en', model, search('en')), null);
  const cannot = panel('cannot');
  assert.equal(cannot.automatic, false);
  assert.equal(cannot.note, 'Function word (modal verb). The dictionary\'s entries for “can” cover little of its use.');
  assert.equal(functionWordOf('cannot', 'can', 'en').word, 'can');
  // The panel, like One-Click, starts am with be, offered automatically and without a note.
  const am = panel('am');
  assert.match(am.meanings[0].meaning, /^have the quality of being/);
  assert.equal(am.automatic, undefined);
  assert.equal(am.note, undefined);
  assert.equal(panel('IT').note, undefined);
  assert.equal(panel('May').automatic, undefined);
  for (const [word, initial] of [['it', false], ['It', true], ['May', true], ['I', false]]) {
    const value = panel(word, { initial });
    assert.equal(value.automatic, false, word);
    assert.match(value.note, /^Function word \((pronoun|modal verb)\)\. /, word);
  }
  assert.equal(panel('US').note, undefined);
  // Only cannot and contractions are checked through their base: regular inflections are other
  // words (cans: containers), and likes is not the preposition.
  assert.match(panel('cans').meanings[0].meaning, /^airtight sealed metal container/);
  assert.equal(panel('cans').note, undefined);
  assert.deepEqual(head((await oneClickEntries('cans', 'en', model, search('en'))).entries), ['can', 'noun']);
  assert.equal(panel('likes').note, undefined);
  assert.ok((await oneClickEntries('likes', 'en', model, search('en'))).entries.length);
  // A sentence-initial capitalized word whose entries all share its spelling has its own
  // meaning: Mr, Mrs, Christmas (English and January in tests/unit.test.js). Windows still reads
  // as window.
  for (const word of ['Mr', 'Mrs', 'Christmas']) {
    const value = panel(word, { initial: true });
    assert.ok(value.meanings.length && value.automatic === undefined && value.note === undefined, word);
    // Regular bases such as christma were not recorded; the pack has no entry for them.
    const recordedOrNone = async spelling => (lookups.en[spelling] ?? lookups.en[spelling.toLowerCase()])?.[packOf('en')] ?? [];
    assert.equal(head((await oneClickEntries(word, 'en', model, recordedOrNone, { initial: true })).entries)[0], word, word);
  }
  assert.deepEqual(head((await oneClickEntries('Windows', 'en', model, search('en'), { initial: true })).entries), ['window', 'noun']);
  for (const word of ['It', 'In', 'A', 'May']) {
    assert.equal(panel(word, { initial: true }).automatic, false, word);
    assert.equal(await oneClickEntries(word, 'en', model, search('en'), { initial: true }), null, word);
  }
  // Quoted speech starts a sentence; a quoted word inside one does not.
  assert.ok(model.startsSentence('He said, “'));
  assert.ok(!model.startsSentence('It was in “'));
  // Where the dictionary covers enough of a function word's use (as, up, like) its meaning is
  // shown, and the note says it covers only some uses. Conjunctions are named so.
  for (const word of ['as', 'up', 'like']) {
    assert.ok(readingDefinitions(lookUp('en', word), mode).length, word);
    assert.equal(functionWordNote(functionWord(word, 'en'), true),
      `Function word (${functionWord(word, 'en').kind}). The dictionary's meanings cover only some of its uses.`);
  }
  for (const word of ['if', 'because', 'although', 'whether', 'unless', 'while']) assert.match(functionWord(word, 'en').kind, /conjunction/, word);
  assert.equal(functionWord('that', 'en').kind, 'determiner, pronoun, or conjunction');
  // Letter senses ("the 1st letter of the Roman alphabet") yield to any other meaning.
  assert.ok(!readingDefinitions(lookUp('en', 'a'), mode).some(value => /letter of the/.test(value.meaning)));
  assert.ok(readingDefinitions(lookUp('en', 'he'), mode).every(value => !/letter of the/.test(value.meaning)));
});

test('English: regular rules reach died, women, and cannot; archaic spellings reach their modern word', async () => {
  // died is die, not "dy" (dysprosium): -ied → -y only for longer words (carried → carry).
  assert.ok(!model.englishBases('died').includes('dy'));
  assert.ok(model.englishBases('died').includes('die'));
  assert.ok(model.englishBases('carried').includes('carry'));
  assert.deepEqual(head((await oneClickEntries('died', 'en', model, search('en'))).entries), ['die', 'verb']);
  // OEWN lists few plurals in -men; cannot is can.
  assert.deepEqual(plain(model.englishBases('women')), ['woman']);
  assert.deepEqual(plain(model.englishBases('cannot')), ['can']);
  const learner = snapshotOf('en', ['woman', 'can'].map(word => ({ expression: word, lemma: word, judgment: 'known' })));
  for (const word of ['women', 'cannot']) assert.equal(stateOf(learner, word), 'known', word);
  // Archaic spellings from Wiktionary are variant forms of the OEWN entry: develope → develop.
  assert.deepEqual(formsOf('en', 'develope'), ['develop']);
  const develop = lookUp('en', 'develope')[0];
  const variant = develop.forms.find(form => form.text.value === 'develope');
  assert.equal(variant.kind, 'variant');
  assert.equal(variant.provenance.sourceURL, 'https://en.wiktionary.org/wiki/develope');
});

test('English: a hyphenated compound is one word when the dictionary knows it', async () => {
  const forms = key => formsOf('en', key);
  const units = block => plain(occurrences(block, 'en', model, forms).map(value => value.text));
  // door-nail is in OEWN as doornail; whisk-tailed is not a dictionary word, so it stays two words.
  assert.deepEqual(units('as dead as a door-nail.'), ['as', 'dead', 'as', 'a', 'door-nail']);
  assert.deepEqual(compoundForms('door-nail', 'en', forms, model), ['doornail']);
  assert.deepEqual(units('a whisk-tailed cat'), ['a', 'whisk', 'tailed', 'cat']);
  assert.deepEqual(compoundForms('whisk-tailed', 'en', forms, model), []);
  // After re-, co-, and pre- the closed spelling is another word before a consonant (re-cover is
  // not recover, re-sign not resign); before a vowel the hyphen only parts two vowels.
  assert.ok(!model.compoundSpellings('re-cover', 'en').includes('recover'));
  assert.ok(!model.compoundSpellings('re-sign', 'en').includes('resign'));
  for (const [word, closed] of [['co-operate', 'cooperate'], ['pre-eminent', 'preeminent'], ['re-establish', 'reestablish'],
    ['co-ordinate', 'coordinate'], ['re-enter', 'reenter']]) assert.ok(model.compoundSpellings(word, 'en').includes(closed), word);
  assert.ok(model.compoundSpellings('rabbit-hole', 'en').includes('rabbithole'));
  // Dashes and doubled hyphens separate words.
  assert.deepEqual(units('door--nail door—nail'), ['door', 'nail', 'door', 'nail']);
  // Every corpus compound the pack knows: dated spellings (to-morrow → tomorrow) and closed or
  // spaced spellings (rabbit-hole → rabbit hole), from the corpus texts.
  assert.deepEqual(compoundForms('to-morrow', 'en', forms, model), ['tomorrow']);
  assert.deepEqual(compoundForms('rabbit-hole', 'en', forms, model), ['rabbit hole']);
  assert.deepEqual(compoundForms('pine-apples', 'en', forms, model), ['pineapple']);
  // The panel and One-Click find to-morrow's meanings under tomorrow.
  assert.deepEqual(plain(lookupSpellings('to-morrow', 'en', model)), ['to-morrow', 'to morrow', 'tomorrow']);
  assert.deepEqual(head((await oneClickEntries('to-morrow', 'en', model, search('en'))).entries), ['tomorrow', 'noun']);
  assert.deepEqual(head((await oneClickEntries('door-nail', 'en', model, search('en'))).entries), ['doornail', 'noun']);
  assert.equal(await oneClickEntries('whisk-tailed', 'en', model, search('en')), null);
  // A learner who knows tomorrow knows to-morrow on the page.
  const learner = snapshotOf('en', [{ expression: 'tomorrow', lemma: 'tomorrow', judgment: 'known' }]);
  assert.equal(stateOf(learner, 'to-morrow'), 'known');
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

test('Japanese: segmenter pieces join into the dictionary words the pack resolves', () => {
  const split = text => words(text, 'ja').map(value => value.text).join('|');
  // Intl.Segmenter splits conjugations into stems and endings JMdict does not list: 云った → 云 | っ | た.
  assert.equal(occurrences('云った', 'ja', model).map(value => value.text).join('|'), '云|っ|た');
  for (const piece of ['云', 'っ']) assert.deepEqual(formsOf('ja', piece), [], piece);
  // The pack resolves the joined span to its dictionary form, so Reading Mode underlines one word.
  assert.deepEqual(formsOf('ja', '云った'), ['云う']);
  assert.equal(split('とうとう死んだと云う報知が来た'), 'とうとう|死んだ|云う|報知|来た');
  assert.deepEqual(formsOf('ja', '死んだ'), ['死ぬ']);
  assert.equal(split('二階から飛び降りて一週間ほど腰を抜かした事がある'), '二階|飛び降りて|一週間|腰|抜かした|事|ある');
  assert.deepEqual(formsOf('ja', '抜かした'), ['抜かす']);
  assert.equal(split('親譲りの無鉄砲で小供の時から損ばかりしている'), '親譲り|無鉄砲|小供|時|損|している');
  assert.deepEqual(formsOf('ja', 'している'), ['為る'], 'Auxiliaries fold into the verb: している → する (為る).');
  assert.deepEqual(formsOf('ja', '知れぬ'), ['知れる'], 'Classical negative ぬ stops at the first verb: 知れる, not 知る.');
  // Particles are not vocabulary and never join a neighbour: 私は | 行く, not 私は.
  assert.equal(split('私は行く'), '私|行く');
  for (const particle of ['は', 'が', 'を', 'の', 'に', 'で', 'と', 'も']) assert.equal(model.isCountableWord({ segment: particle }, 'ja'), false, particle);
  assert.equal(model.isCountableWord({ segment: 'の' }, 'en'), true, 'Only Japanese pages leave particles out.');
  // 々 stays with its kanji (時々), and the full-width repetition mark alone is a JMdict entry.
  assert.ok(words('清は時々台所で', 'ja').some(value => value.text === '時々'));
  assert.equal(meaningFromEntry(lookUp('ja', '々')[0]), 'kanji repetition mark');
});

test('Japanese: kana pieces split and rejoin at any character, as the dictionary reads them', () => {
  const split = text => words(text, 'ja').map(value => value.text).join('|');
  // The segmenter fuses kana across words; each hiragana piece may split at any character.
  assert.equal(Array.from(new Intl.Segmenter('ja', { granularity: 'word' }).segment('にわかった'), value => value.segment).join('|'), 'にわか|っ|た');
  assert.equal(split('容易にわかったと'), '容易|わかった');
  assert.equal(formsOf('ja', 'わかった')[0], '分かる');
  assert.equal(split('山のなかだとおもって見くびったんだよ'), '山|なか|だ|おもって|見くびった|んだ');
  assert.equal(split('あまりの'), 'あまり');
  assert.equal(split('早く何か喰べたいんだが'), '早く|何|喰べたい|だが');
  assert.equal(split('斜につき出した甍'), '斜|つき出した|甍', 'に is the particle before つき出した, not に付き.');
  assert.equal(split('蟋蟀が一匹とまっている'), '蟋蟀|一匹|とまっている', 'The pack attests とまっている for 止まる.');
  assert.equal(formsOf('ja', 'とまっている')[0], '止まる');
  assert.equal(split('前途に霧がかかっている'), '前途|霧|かかっている', 'No particle follows が.');
  assert.equal(split('二人は鉄砲をはずし'), '二人|鉄砲|はずし');
  assert.equal(split('無暗に珍重してくれた'), '無暗|珍重して|くれた', 'The auxiliaries てく and れた are not words.');
  // Words the segmenter keeps whole stay whole when they are words: な|もの, not 南無 and のに.
  assert.equal(split('碌なものにはならない'), '碌|もの|ならない');
  assert.equal(split('実に立派なもんです'), '実に|立派|もん|です');
  assert.equal(split('いりたいもんだな'), 'いりたい|もん|だ', 'もんだ is もん and だ, not 揉んだ.');
  assert.deepEqual(formsOf('ja', 'もんだ'), []);
  // Particles side by side stay particles (のに|と, not 二兎); a particle and the copula after a
  // word stay apart (から|だ, not 体).
  assert.equal(split('廃せばいいのにと思った'), '廃せば|いい|思った');
  assert.equal(split('奪ってしまったからだ'), '奪ってしまった|だ');
  // The copula keeps its conjugations: である, であった, だろう, and ろう (蝋) is not left over.
  assert.equal(split('論理の連鎖である'), '論理|連鎖|である');
  assert.equal(split('「そうだろう。'), 'そう|だろう');
  assert.deepEqual(formsOf('ja', 'だ'), ['だ']);
  assert.deepEqual(formsOf('ja', 'です'), ['です']);
});

test('Japanese: the corpus reads as words the dictionary can assess', () => {
  const all = texts('ja').flatMap(paragraphs).flatMap(block => words(block, 'ja'));
  const unassessable = all.filter(value => !formsOf('ja', value.key).length);
  // 4,498 words; 166 have no dictionary form: names (勘太郎), old spellings (來, 當, といふ, 思ひ),
  // and archaic okurigana (詫まって, 吠って). Before joining, 8,759 pieces had 484 such fragments
  // (っ alone 84 times) and 2,539 particles.
  assert.deepEqual([all.length, unassessable.length], [4498, 166]);
  // っ is left once, in the sound word どうっと, which JMdict does not list.
  assert.equal(all.filter(value => value.text === 'っ').length, 1);
  const distinct = new Set(all.map(value => value.key));
  assert.ok([...distinct].filter(key => formsOf('ja', key).length).length / distinct.size > 0.95);
});

test('Japanese: a reader knows dictionary words, and conjugations read as their dictionary form', () => {
  const learner = snapshotOf('ja', ['親譲り', '紳士', '犬', '飛び降りる', '有る', '抜かす', '云う', '為る']
    .map(word => ({ expression: word, judgment: 'known' })));
  assert.equal(stateOf(learner, '親譲り'), 'known');
  // ある is 有る first, then 或る: a reader who knows 有る knows ある, unless they marked 或る not known.
  assert.deepEqual(formsOf('ja', 'ある').slice(0, 2), ['有る', '或る']);
  assert.equal(stateOf(learner, 'ある'), 'known');
  assert.equal(stateOf(snapshotOf('ja', [{ expression: '有る', judgment: 'known' }, { expression: '或る', judgment: 'unfamiliar' }]), 'ある'), 'unassessed');
  assert.equal(stateOf(snapshotOf('ja', [{ expression: '或る', judgment: 'known' }]), 'ある'), 'unassessed', 'Only the best form decides.');
  // Knowing 飛び降りる covers 飛び降りて on the page, and so on for each conjugation.
  assert.deepEqual(formsOf('ja', '飛び降りて'), ['飛び降りる']);
  for (const word of ['飛び降りて', '抜かした', '云った', 'している', 'した', 'あった']) assert.equal(stateOf(learner, word), 'known', word);
  assert.equal(stateOf(snapshotOf('ja', [{ expression: '抜かす', judgment: 'learning' }]), '抜かした'), 'learning');
  assert.equal(stateOf(snapshotOf('ja', [{ expression: '抜かす', judgment: 'unfamiliar' }]), '抜かした'), 'unassessed');
  // An expression written like the conjugation (来た "here it comes") follows the verb.
  for (const [word, verb] of [['来た', '来る'], ['困った', '困る'], ['飛んで', '飛ぶ'], ['出来た', '出来る'], ['構わない', '構う']]) {
    assert.equal(formsOf('ja', word)[0], verb, word);
  }
  // An archaic entry (出ず, the classical 出る) does not stop the conjugation; a verb in がる is that
  // verb; kana homophones go by JMdict's priority tags; a kanji verb is its own headword.
  const rashomon = plain(words('勇気が出ずにいた', 'ja').map(value => value.text));
  assert.deepEqual(rashomon, ['勇気', '出ず', 'いた']);
  for (const [word, form] of [['出ず', '出る'], ['こわがる', '怖がる'], ['だれ', '誰'], ['とうとう', '到頭'], ['つれて', '連れる'],
    ['いと', '意図'], ['触れる', '触れる']]) {
    assert.equal(formsOf('ja', word)[0], form, word);
  }
  assert.equal(stateOf(snapshotOf('ja', [{ expression: '出る', judgment: 'known' }]), '出ず'), 'known');
  assert.equal(stateOf(snapshotOf('ja', [{ expression: '誰', judgment: 'known' }]), 'だれ'), 'known');
  // A judgment is saved with the best dictionary form, kana homophones included.
  assert.equal(lemmaOf('ja', '抜かした'), '抜かす');
  assert.equal(lemmaOf('ja', 'なって'), '成る');
  const botchan = entry('ja', 'botchan-1');
  // A learner who knows the 300 most frequent dictionary forms knows PERCENT% of the first five
  // paragraphs' COUNTED words. Counting segmenter pieces instead gave 60% of 657, because endings
  // such as た, て, and し were frequent "words" every learner knew.
  const coverage = model.coverage(page(snapshotOf('ja', frequentLearner('ja', 300)), botchan, 5));
  assert.deepEqual(plain(coverage), { counted: 435, known: 189, newWords: 221, percent: 43 });
});

test('Japanese: a learner who knows the commonest words sees their kana spellings as known', () => {
  // The audit's learner: 為る, 居る, 有る, 成る, 此の, 其の, 事, 無い, 来る.
  const learner = snapshotOf('ja', ['為る', '居る', '有る', '成る', '此の', '其の', '事', '無い', '来る']
    .map(word => ({ expression: word, judgment: 'known' })));
  const targets = new Set(['する', 'した', 'いる', 'いた', 'ある', 'あった', 'なる', 'なって', 'この', 'その', 'こと', 'ない', 'きた']);
  const seen = texts('ja').flatMap(paragraphs).flatMap(block => words(block, 'ja')).filter(value => targets.has(value.key));
  const known = seen.filter(value => stateOf(learner, value.key) === 'known');
  assert.ok(seen.length > 200, `${seen.length} occurrences`);
  assert.ok(known.length / seen.length >= 0.9, `${known.length} of ${seen.length}`);
  assert.deepEqual([known.length, seen.length], [208, 208]);
});

test('Japanese: meanings come from JMdict for headwords, kana spellings, and readings', () => {
  const mode = { language: 'ja', meaningLanguage: 'en' };
  assert.equal(meaningFromEntry(lookUp('ja', '親譲り')[0]), 'inheritance from a parent (property, trait, physique, etc.)');
  assert.ok(readingDefinitions(lookUp('ja', 'あたま'), mode)[0].meaning.startsWith('head'));
  assert.ok(lookUp('ja', '下人').length === 1, 'The compound is in JMdict even though the segmenter splits it.');
  // ない includes the archaic reading of 地震 (earthquake) among its entries.
  assert.ok(lookUp('ja', 'ない').some(value => value.canonicalForm.text.value === '地震'));
  assert.equal(model.lemmaFromEntries(lookUp('ja', 'ある'), 'ja'), undefined, 'Two dictionary forms: no lemma is saved.');
  // A conjugation has no entry of its own; the panel looks up its dictionary form instead.
  assert.deepEqual(lookUp('ja', '飛び降りて'), []);
  assert.deepEqual(lookUp('ja', '云った'), []);
  assert.equal(meaningFromEntry(lookUp('ja', formsOf('ja', '云った')[0])[0]), 'to say, to utter, to declare; to name, to call');
  // Historical kana in たけくらべ has no entry: といふ (modern という).
  assert.deepEqual(lookUp('ja', 'といふ'), []);
});

test('Ukrainian: apostrophes, stress marks, and case forms resolve to the right dictionary form', () => {
  for (const spelling of ["м'яса", 'м’яса', 'мʼяса']) assert.equal(model.matchKey(spelling, 'uk'), "м'яса");
  assert.equal(model.matchKey('кни́жка', 'uk'), 'книжка');
  assert.notEqual(model.matchKey('ґрунт', 'uk'), model.matchKey('грунт', 'uk'), 'ґ and г are different letters.');
  // Exact lookups find stressed forms and every apostrophe variant (NeoAnkiVocabularyKit search).
  for (const spelling of ["м'яса", 'м’яса', 'мʼяса']) {
    assert.deepEqual(lookUp('uk', spelling).map(value => value.canonicalForm.text.value), ["м'ясо"], spelling);
  }
  assert.deepEqual(lookUp('uk', 'кни́жка').map(value => value.canonicalForm.text.value), ['книжка']);
  assert.deepEqual(lookUp('uk', 'псами').map(value => value.canonicalForm.text.value), ['пес']);
  const learner = snapshotOf('uk', ['ліс', 'пес', 'рука', 'гордий', 'лис', "м'ясо"].map(word => ({ expression: word, judgment: 'known' })));
  for (const word of ['лісу', 'псами', 'гордим']) assert.equal(stateOf(learner, word), 'known', word);
  // Wiktionary stores лісі, руками, and м'яса as entries of their own that only name their
  // lemma; the pack builder merges them into ліс, рука, and м'ясо, so knowing the lemma is enough.
  assert.deepEqual(formsOf('uk', 'лісі'), ['ліс']);
  assert.deepEqual(formsOf('uk', 'руками'), ['рука']);
  assert.deepEqual(formsOf('uk', "м'яса"), ["м'ясо"]);
  for (const word of ['Лісі', 'руками', 'м’яса']) assert.equal(stateOf(learner, word), 'known', word);
  assert.equal(lemmaOf('uk', 'лісі'), 'ліс', 'A judgment of лісі saves ліс.');
  // лиса is the genitive of лис and the feminine of лисий (bald): knowing лис is not enough.
  assert.deepEqual(formsOf('uk', 'лиса'), ['лис', 'лисий']);
  assert.equal(stateOf(learner, 'лиса'), 'unassessed');
  // ся names the archaic сей, but in the corpus it is mostly the detached reflexive particle:
  // forms of a word that is only archaic keep their own entry, so knowing сей is not enough.
  assert.deepEqual(formsOf('uk', 'ся'), ['ся', 'сей']);
  assert.equal(stateOf(snapshotOf('uk', [{ expression: 'сей', judgment: 'known' }]), 'ся'), 'unassessed');
  // Pronouns keep their own paradigm only, and the name Мен (Maine) gives way to the pronoun.
  const me = snapshotOf('uk', [{ expression: 'я', judgment: 'known' }]);
  for (const word of ['мене', 'мені']) {
    assert.deepEqual(formsOf('uk', word), ['я'], word);
    assert.equal(stateOf(me, word), 'known', word);
  }
  // Latin words on a Ukrainian page are not Ukrainian words: no forms, and no я for ja.
  for (const word of ['i', 'ja']) {
    assert.deepEqual(formsOf('uk', word), [], word);
    assert.deepEqual(lookUp('uk', word), [], word);
  }
  assert.ok(lookups.uk.ja[packOf('uk')].length, 'The general search still lists я for ja.');
  // Older spellings resolve through their modern spelling when the pack has no entry as written:
  // 1903 ї for і (осїннї → осінні), 1876 ъ for the apostrophe (кровъю → кров'ю), 1920s ґ and льо.
  assert.deepEqual(formsOf('uk', 'осїннї'), ['осінній']);
  assert.deepEqual(formsOf('uk', 'кровъю'), ['кров']);
  assert.deepEqual(formsOf('uk', 'соціольоґії'), ['соціологія']);
  assert.deepEqual(lookUp('uk', 'осїннї').map(value => value.canonicalForm.text.value), ['осінній']);
  assert.deepEqual(lookUp('uk', 'кровъю').map(value => value.canonicalForm.text.value), ['кров']);
  assert.equal(stateOf(snapshotOf('uk', [{ expression: 'кров', judgment: 'known' }]), 'кровъю'), 'known');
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
  // мене is listed under я only, not under every pronoun of the table: я's meaning comes first.
  assert.equal(readingDefinitions(lookUp('uk', 'мене'), mode)[0].meaning, 'I (first-person singular subject pronoun)');
  // Latin "ja" on a Ukrainian page finds no meaning, though the pack lists it as a spelling of я.
  assert.deepEqual(readingDefinitions(lookUp('uk', 'ja'), mode), []);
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
  // Hyphenated words split until the pack answers; door-nail then joins as doornail (see the
  // compound test). o'clock and contractions stay whole; roman numerals count as words.
  assert.deepEqual(occurrences('door-nail', 'en', model).map(value => value.text), ['door', 'nail']);
  assert.deepEqual(plain(occurrences('door-nail', 'en', model, key => formsOf('en', key)).map(value => value.text)), ['door-nail']);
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
  assert.deepEqual(plain(words('ラーメンをちょっとゐる１２３ヶ月', 'ja').map(value => value.text)), ['ラーメン', 'ちょっと', 'ゐる', 'ヶ月']);
  // Ukrainian: case forms with one lemma (думи → дума, умру → умерти); в is its own entry and a form of у.
  assert.deepEqual(formsOf('uk', 'думи'), ['дума']);
  assert.deepEqual(formsOf('uk', 'умру'), ['умерти']);
  assert.deepEqual(formsOf('uk', 'в'), ['в', 'у'], 'The letter В gives way to the lowercase forms.');
  assert.equal(stateOf(knows('uk', 'у'), 'в'), 'unassessed', 'в has an entry of its own, so knowing у is not enough.');
  // Pronouns list their own paradigm only; його is also the genitive of воно and він.
  assert.deepEqual(formsOf('uk', 'я'), ['я']);
  assert.deepEqual(formsOf('uk', 'його').slice(0, 2), ['його', 'йога']);
  // Latin titles on Ukrainian pages have no entry; "ja" no longer reaches я.
  assert.deepEqual(canonical('uk', 'intermezzo'), []);
  assert.deepEqual(canonical('uk', 'ja'), []);
  // Older orthography: ґ (1920s), ї for і (1903), ъ (1876: кровъю); none has an entry, and they
  // resolve through the modern spelling. A modern ґ word the pack lacks stays without one.
  assert.ok((all('uk').match(/ґ/g) || []).length >= 10);
  assert.ok(Object.hasOwn(wordCounts('uk'), 'кровъю'));
  assert.deepEqual(formsOf('uk', 'кровъю'), ['кров']);
  assert.deepEqual(canonical('uk', 'ґрунт'), []);
  // Definitions are English in this pack; лисиця also finds лис through a listed form.
  assert.deepEqual(canonical('uk', 'лисиця'), ['лисиця', 'лис']);
  assert.ok(readingDefinitions(lookUp('uk', 'лисиця'), { language: 'uk', meaningLanguage: 'en' }).every(value => /^[\x20-\x7e]+$/.test(value.meaning)));
});
