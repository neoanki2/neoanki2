// The rules of Reading Mode's page scripts: the badge, the word panel, Mine sentence, Mark the rest,
// the subtitle line, and page text offsets. The scripts are classic scripts for content scripts;
// they are loaded the way Chrome loads them, with fakes for the little DOM they touch.
import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { readFileSync } from 'node:fs';
import { vocabularySetBody } from '../core.js';

const load = (file, globals = {}) => {
  const context = vm.createContext(globals);
  vm.runInContext(readFileSync(new URL(`../${file}`, import.meta.url), 'utf8'), context);
  return context;
};
const model = load('reading-model.js', { URLSearchParams }).NeoAnkiReadingModel;
// Values from the script's realm have other prototypes; compare their JSON.
const plain = value => JSON.parse(JSON.stringify(value));

test('the badge shows the page\'s coverage, and follows a change at once', () => {
  const words = [{ key: 'a', state: 'known' }, { key: 'b', state: 'unassessed' }, { key: 'b', state: 'unassessed' },
    { key: 'c', state: 'ignored' }, { key: 'd', state: 'learning' }];
  assert.deepEqual(plain(model.coverage(words)), { percent: 25, newWords: 1 }, 'Ignored words don\'t count; new words count once.');
  assert.equal(model.badgeText('English', model.coverage(words)), 'Reading · English · 25% known · 1 new');
  assert.equal(model.badgeText('English', model.coverage([])), 'Reading · English', 'No coverage before the first answer.');
  assert.equal(model.badgeText('English', model.coverage([]), true), 'Reading · English · NeoAnki2 is not running — showing words already read');
  // I know this on "b": every occurrence shows known at once, and so does the coverage.
  const after = words.map(word => word.key === 'b' ? { ...word, ...model.anticipate(word, { judgment: 'known' }) } : word);
  assert.equal(model.badgeText('English', model.coverage(after)), 'Reading · English · 75% known · 0 new');
  assert.equal(model.badgeText('日本語', { percent: 3, newWords: 12345 }), `Reading · 日本語 · 3% known · ${(12345).toLocaleString()} new`);
});

test('a plain click opens a word still to learn; known and ignored words open with Option/Alt', () => {
  for (const state of ['unassessed', 'unfamiliar', 'learning', undefined]) assert.equal(model.opensOnClick(state), true);
  for (const state of ['known', 'ignored']) {
    assert.equal(model.opensOnClick(state), false);
    assert.equal(model.opensOnClick(state, true), true);
  }
});

test('the word panel shows its buttons at once and its meanings as they arrive', () => {
  const opening = model.panelView({ state: 'unassessed' });
  assert.deepEqual(plain(opening), { chooser: false, definition: null, definitionLanguage: '', note: '', status: 'Unassessed',
    cloze: false, known: false, mark: 'I know this', ignore: true, changes: false, mine: false },
  'Before the lookup: I know this and Ignore work; Mine sentence waits for the meanings.');
  const bank = { meanings: [{ meaning: 'A financial institution.' }, { meaning: 'Land beside a river.', language: 'en' }] };
  const ranked = model.panelView({ options: bank, choice: model.defaultChoice(bank), state: 'unassessed' });
  assert.deepEqual([ranked.chooser, ranked.mine, ranked.definition], [true, true, 'A financial institution.'],
    'Several meanings: the first ranked one is chosen, and Mine sentence works at once.');
  const chosen = model.panelView({ options: bank, choice: 1, state: 'unassessed' });
  assert.deepEqual([chosen.mine, chosen.definition, chosen.definitionLanguage], [true, 'Land beside a river.', 'en']);
  assert.equal(model.panelView({ options: bank, choice: 1, state: 'unassessed', pending: true }).mine, false);
  const single = model.panelView({ options: { meanings: [{ meaning: 'по́ручні — Невисока огорожа, за яку можна триматися.', language: 'uk' }] } });
  assert.deepEqual([single.chooser, single.mine, single.definition], [false, true, 'по́ручні — Невисока огорожа, за яку можна триматися.'],
    'A single definition shows without a meaning picker.');
  const missing = model.panelView({ options: { meanings: [] } });
  assert.equal(missing.definition, 'No definition found. You can enter one when you mine the sentence.');
  assert.equal(missing.mine, true, 'A word without a definition can still be mined.');
  // Function words offer the dictionary's meanings only by choice, with the app's note.
  const functionWord = model.panelView({ options: { automatic: false, note: 'A function word.', meanings: [{ meaning: 'Used before nouns.' }] } });
  assert.deepEqual([functionWord.chooser, functionWord.definition, functionWord.note, functionWord.mine], [true, 'A function word.', '', true]);
  const noted = model.panelView({ options: { note: 'Also IT.', meanings: [{ meaning: 'A thing.' }] } });
  assert.deepEqual([noted.definition, noted.note], ['A thing.', 'Also IT.']);
  assert.equal(model.chosenGloss({ automatic: false, meanings: [{ meaning: 'x' }] }, 0).meaning, 'x');
  assert.equal(model.chosenGloss(undefined), undefined);
});

test('the ranked first meaning is the default only when the app offers it automatically', () => {
  const meanings = [{ meaning: 'A financial institution.' }, { meaning: 'Land beside a river.' }];
  assert.equal(model.defaultChoice({ meanings }), 0, 'Several meanings: the first.');
  assert.equal(model.defaultChoice({ meanings: meanings.slice(0, 1) }), undefined, 'One meaning shows without a choice.');
  assert.equal(model.defaultChoice({ meanings: [] }), undefined);
  assert.equal(model.defaultChoice(undefined), undefined, 'Before the lookup.');
  assert.equal(model.defaultChoice({ automatic: false, meanings }), undefined, 'Function words offer meanings only by choice.');
});

test('a word the app hasn\'t reported yet is checking, not unassessed', () => {
  assert.equal(model.panelView({}).status, 'Checking…');
  assert.equal(model.panelView({ options: { meanings: [] } }).status, 'Unassessed', 'A finished lookup without a state, or a failed one, stops checking.');
  assert.equal(model.panelView({ state: 'unassessed' }).status, 'Unassessed');
  assert.equal(model.panelView({ status: { state: 'unassessed', label: 'Unassessed' } }).status, 'Unassessed');
  assert.equal(model.panelView({}).mark, 'I know this');
});

test('the panel names the word\'s status as the app explains it while they agree, and offers what fits it', () => {
  const status = { state: 'known', label: 'Known', detail: 'Through its dictionary form', explicit: false, clozeMature: true };
  const known = model.panelView({ options: { meanings: [] }, status, state: 'known' });
  assert.deepEqual([known.status, known.mark, known.known, known.ignore, known.cloze, known.changes],
    ['Known — Through its dictionary form', 'Remove from Known', true, true, true, false]);
  const changed = model.panelView({ options: { meanings: [] }, status, state: 'ignored', undo: { batchIds: ['b'] } });
  assert.deepEqual([changed.status, changed.ignore, changed.changes], ['Ignored', false, true],
    'A change on the page is named before the app reports it; Undo shows.');
  assert.equal(model.panelView({ status: { ...status, explicit: true } }).changes, true, 'Use review history follows a judgment of yours.');
  assert.equal(model.panelView({ status }).mark, 'Remove from Known', 'Without a page state, the app\'s decides.');
});

test('judgments: the state they give, the underline they show at once, and their messages', () => {
  assert.equal(model.stateAfter({ hasReviewedCards: true }, 'unfamiliar'), 'learning', 'Removed from Known, a word with reviews is learning.');
  assert.equal(model.stateAfter({ hasReviewedCards: false }, 'unfamiliar'), 'unfamiliar');
  assert.equal(model.stateAfter(undefined, 'known'), 'known');
  assert.deepEqual(plain(model.judgmentChange({ hasReviewedCards: true, hasCards: true }, 'unfamiliar')), { judgment: 'unfamiliar', learning: true, cards: true });
  assert.deepEqual(plain(model.judgmentChange(undefined, 'ignored')), { judgment: 'ignored', learning: false });
  assert.deepEqual(['known', 'unfamiliar', 'ignored', 'reviewHistory'].map(judgment => model.judgmentMessage(judgment, 'bank')),
    ['bank marked as known.', 'bank removed from Known.', 'bank will be ignored.', 'bank now follows your reviews.']);
  assert.deepEqual(['known', 'unfamiliar'].map(judgment => model.judgmentMessage(judgment, 'bank', true)),
    ['bank wasn\'t marked as known.', 'bank wasn\'t removed from Known.']);
});

const novel = { expression: 'subtlety', sentence: 'The novel revealed a subtlety she had missed.', occurrence: 0,
  prefix: 'Chapter one. ', suffix: ' Then she left.' };
const page = { url: 'http://127.0.0.1:8000/watch?v=fixture', title: 'Vocabulary reading' };

test('Mine sentence starts from the page\'s sentence, previews its Cloze, and keeps the page as its source', () => {
  const choices = model.mineChoices(novel, { meaning: 'a fine distinction' });
  assert.deepEqual(plain(choices), { examples: [], pageSentence: novel.sentence, readingExample: null, sentence: novel.sentence });
  assert.equal(model.clozePreview({ ...choices, expression: novel.expression }), 'Cloze preview: The novel revealed a […] she had missed.');
  assert.equal(model.clozePreview({ sentence: 'Nothing here.', expression: 'subtlety' }), 'Use an example containing the selected word or phrase.');
  assert.equal(model.clozePreview({ sentence: 'Subtlety matters.', expression: 'subtlety' }), 'Cloze preview: […] matters.', 'Matched without case.');
  const mined = model.mineDraft({ picked: novel, term: { expression: 'subtlety' }, sentence: novel.sentence, meaning: 'a fine distinction',
    meaningLanguage: 'en', deckID: 'deck', ...choices, second: null });
  assert.equal(mined.spelling, true);
  assert.deepEqual(plain(mined.draft), { term: { expression: 'subtlety' }, meaning: 'a fine distinction', meaningLanguage: 'en',
    sentence: novel.sentence, occurrence: 0, deckID: 'deck', usePageSource: true, quote: { prefix: 'Chapter one. ', exact: novel.sentence, suffix: ' Then she left.' },
    dictionarySources: [] });
  const body = vocabularySetBody(mined.draft, { language: 'en', meaningLanguage: 'en' }, page);
  assert.deepEqual([body.source, body.itemSource.url, body.itemSource.locator.kind, body.itemSource.locator.exact],
    [`${page.title}\n${page.url}`, page.url, 'textQuote', novel.sentence], 'The card set keeps its source.');
  // Punctuation alone keeps the page as the source, and the quote stays the page's own wording.
  const repunctuated = model.mineDraft({ ...choices, picked: novel, term: { expression: 'subtlety' }, sentence: novel.sentence.replace(/\.$/, '!'),
    meaning: '', meaningLanguage: 'en', deckID: '', second: null }).draft;
  assert.equal(vocabularySetBody(repunctuated, { language: 'en', meaningLanguage: 'en' }, page).itemSource.locator.exact, novel.sentence);
  // An edited sentence is no longer the page's: no source, and the occurrence starts over.
  const edited = model.mineDraft({ ...choices, picked: { ...novel, occurrence: 2 }, term: { expression: 'subtlety' }, sentence: 'A subtlety.',
    meaning: '', meaningLanguage: 'en', deckID: '', second: null }).draft;
  assert.deepEqual([edited.usePageSource, edited.occurrence], [false, 0]);
  assert.equal(model.mineDraft({ ...choices, picked: { ...novel, occurrence: 2 }, term: {}, sentence: novel.sentence }).draft.occurrence, 2);
});

test('the Cloze preview blanks the occurrence the app found, as a whole word', () => {
  assert.equal(model.clozePreview({ sentence: 'The cat saw the cat.', expression: 'cat', occurrence: 1 }), 'Cloze preview: The cat saw the […].');
  assert.equal(model.clozePreview({ sentence: 'The cat saw the cat.', expression: 'cat' }), 'Cloze preview: The […] saw the cat.');
  assert.equal(model.clozePreview({ sentence: 'Salt and an egg.', expression: 'an' }), 'Cloze preview: Salt and […] egg.', 'Not inside "and".');
  assert.equal(model.clozePreview({ sentence: 'Concatenate the cat.', expression: 'cat' }), 'Cloze preview: Concatenate the […].');
  assert.equal(model.clozePreview({ sentence: 'The cat saw the cat.', second: { sentence: 'A cat sat.', form: 'cat' }, expression: 'cat', occurrence: 1 }),
    'Cloze preview: A […] sat.', 'A dictionary example has its own form, once.');
  assert.equal(model.clozePreview({ sentence: '猫が猫を見た。', expression: '猫', occurrence: 1, language: 'ja' }), 'Cloze preview: 猫が[…]を見た。');
  // The composer passes the occurrence of the sentence it shows: the app's, or the same word after a minor edit.
  const picked = { expression: 'cat', sentence: 'The cat saw the cat.', occurrence: 1 };
  assert.deepEqual(['The cat saw the cat.', 'The cat saw the cat!', 'the cat, saw the  cat', 'A cat.'].map(sentence => model.sentenceOccurrence(picked, sentence)),
    [1, 1, 1, 0]);
});

test('Mine sentence saves the ranked first meaning by default and follows a changed choice', () => {
  const options = { meanings: [{ meaning: 'A financial institution.' }, { meaning: 'Land beside a river.' }] };
  const picked = { expression: 'bank', sentence: 'She sat on the bank.', occurrence: 0, options, choice: model.defaultChoice(options) };
  // As the composer does: the chosen meaning is the term's sense.
  const sense = ({ options, choice }) => choice === undefined ? undefined : options.meanings[choice].meaning;
  const draftFor = picked => model.mineDraft({ ...model.mineChoices(picked, model.chosenGloss(picked.options, picked.choice)), picked,
    term: { expression: 'bank', sense: sense(picked) }, sentence: picked.sentence, meaning: model.chosenGloss(picked.options, picked.choice).meaning }).draft;
  const first = draftFor(picked);
  assert.deepEqual([first.term.sense, first.meaning], ['A financial institution.', 'A financial institution.']);
  assert.equal(vocabularySetBody(first, { language: 'en', meaningLanguage: 'en' }, page).term.sense, 'A financial institution.');
  const changed = draftFor({ ...picked, choice: 1 });
  assert.deepEqual([changed.term.sense, changed.meaning], ['Land beside a river.', 'Land beside a river.']);
});

test('a Ukrainian sentence can take a dictionary example for its Cloze card, citing the dictionary beside the page', () => {
  const railing = { expression: 'поруччям', sentence: 'Степан стояв за поруччям на палубі.', occurrence: 0 };
  const example = { sentence: 'Поруччя блищало на сонці.', form: 'Поруччя', source: 'СУМ-11 · (Тестовий автор, 12)' };
  const gloss = { meaning: 'по́ручні — Невисока огорожа, за яку можна триматися.', examples: [example, { sentence: 'Hidden.', minable: false }] };
  const choices = model.mineChoices(railing, gloss);
  assert.equal(choices.examples.length, 1, 'Only examples the app says can be mined are offered.');
  assert.equal(model.clozePreview({ ...choices, expression: railing.expression }), 'Cloze preview: Степан стояв за […] на палубі.');
  assert.equal(model.secondExample(choices, ''), null);
  const second = model.secondExample(choices, '0');
  assert.equal(model.clozePreview({ ...choices, second, expression: railing.expression }), 'Cloze preview: […] блищало на сонці.');
  const { draft, spelling } = model.mineDraft({ picked: railing, term: { expression: 'поруччям', lemma: 'поруччя' }, sentence: railing.sentence,
    meaning: gloss.meaning, meaningLanguage: 'uk', deckID: '', ...choices, second });
  assert.equal(spelling, true);
  assert.deepEqual([draft.productionSentence, draft.productionForm, draft.usePageSource, plain(draft.dictionarySources)],
    [example.sentence, 'Поруччя', true, [example.source]]);
  const body = vocabularySetBody(draft, { language: 'uk', meaningLanguage: 'en' }, page);
  assert.equal(body.source, `${page.title}\n${page.url}\n${example.source}`);
  assert.deepEqual([body.productionSentence, body.productionForm], [example.sentence, 'Поруччя']);
  // The Cloze blank the preview shows is the example's own form, at its own offsets.
  const start = example.sentence.toLowerCase().indexOf(example.form.toLowerCase());
  assert.equal(example.sentence.slice(start, start + example.form.length), 'Поруччя');
  assert.equal(model.clozePreview({ sentence: 'Його огорнула млость.', expression: 'млость' }), 'Cloze preview: Його огорнула […].');
});

test('a page sentence the app can\'t mine gives way to the dictionary\'s, saved under the example\'s form', () => {
  const herd = { expression: 'Череда', sentence: 'чередою.', minable: false, occurrence: 0 };
  const example = { sentence: 'Події тяглися чередою.', form: 'чередою', source: 'СУМ-11 · (Тестовий автор, 19)' };
  const choices = model.mineChoices(herd, { meaning: 'Ряд предметів.', examples: [example] });
  assert.deepEqual([choices.pageSentence, choices.sentence, choices.readingExample.form], ['', example.sentence, 'чередою']);
  assert.equal(model.secondExample(choices, '0'), null, 'Without the page\'s sentence the example is the sentence, not a second one.');
  assert.equal(model.chosenExample(choices.examples, '0').sentence, example.sentence);
  assert.equal(model.clozePreview({ ...choices, expression: herd.expression }), 'Cloze preview: Події тяглися […].');
  const { draft, spelling } = model.mineDraft({ picked: herd, term: { expression: 'Череда' }, sentence: choices.sentence,
    meaning: 'Ряд предметів.', meaningLanguage: 'uk', deckID: '', ...choices, second: null });
  assert.equal(spelling, false, 'Saved under another spelling, the word on the page isn\'t marked not known.');
  assert.deepEqual(plain(draft.term), { expression: 'чередою', lemma: 'Череда' });
  assert.deepEqual([draft.usePageSource, plain(draft.dictionarySources)], [false, [example.source]]);
  const body = vocabularySetBody(draft, { language: 'uk', meaningLanguage: 'en' }, page);
  assert.equal(body.source, example.source, 'A dictionary example cites only the dictionary.');
  assert.equal(body.itemSource, undefined);
  assert.deepEqual(plain(model.mineChoices({ expression: 'x', sentence: 'x.', minable: false }, undefined)),
    { examples: [], pageSentence: '', readingExample: null, sentence: 'x.' });
});

test('a sentence from the subtitle line keeps its phrase, which the worker makes a timestamp source', () => {
  const phrase = { videoId: 'fixture', title: 'A lecture on luck', text: 'Serendipity changed her plans.', start: 3.5, end: 6.5, playbackStart: 3.1 };
  const picked = { expression: 'Serendipity', sentence: phrase.text, occurrence: 0, phrase };
  const choices = model.mineChoices(picked, { meaning: 'Finding something good by chance.' });
  const fromPage = model.mineDraft({ ...choices, picked, term: { expression: 'Serendipity' }, sentence: phrase.text }).draft;
  assert.deepEqual(plain(fromPage.video), phrase);
  const body = vocabularySetBody(fromPage, { language: 'en', meaningLanguage: 'en' }, { url: 'https://www.youtube.com/watch?v=fixture', title: 'Lecture - YouTube' });
  assert.deepEqual(body.itemSource, { title: 'A lecture on luck', url: 'https://www.youtube.com/watch?v=fixture', excerpt: phrase.text,
    locator: { kind: 'timestamp', seconds: 3 } });
  assert.equal(model.mineDraft({ ...choices, picked, term: {}, sentence: 'Edited.' }).draft.video, undefined);
  // A change of case, spacing, or punctuation keeps the sentence the video's, and its target.
  const lightly = model.mineDraft({ ...choices, picked, term: {}, sentence: 'serendipity changed her  plans' }).draft;
  assert.deepEqual([plain(lightly.video), lightly.usePageSource], [phrase, true]);
  const cats = { expression: 'cat', sentence: 'The cat saw the cat.', occurrence: 1, phrase: { ...phrase, text: 'The cat saw the cat.' } };
  const repeated = model.mineDraft({ ...model.mineChoices(cats, undefined), picked: cats, term: {}, sentence: 'The cat saw the cat!' }).draft;
  assert.deepEqual([repeated.occurrence, Boolean(repeated.video), repeated.usePageSource], [1, true, true]);
});

// A transcript as POST /v1/reading/transcripts returns it: the second sentence crosses two phrases,
// and the last human caption holds two sentences, which take its bounds (`coarse`).
const lecture = (() => {
  const text = 'Then she left. The cat saw the dog, and the cat ran off. I missed it. Ana waved.';
  const span = part => { const textStart = text.indexOf(part); return { textStart, textEnd: textStart + part.length }; };
  const phrase = (part, start, end) => ({ id: `${start * 1000}-${end * 1000}`, text: part, ...span(part), start, end,
    playbackStart: start - 0.4, playbackEnd: end + 0.2, speakerChange: false, recognized: false });
  const sentence = (part, start, end, playbackStart, playbackEnd, coarse = false) => {
    const range = span(part);
    return { id: `${range.textStart}-${range.textEnd}`, ...range, text: part, start, end, playbackStart, playbackEnd, coarse };
  };
  return { text,
    phrases: [phrase('Then she left.', 1, 2), phrase('The cat saw the dog,', 3, 5), phrase('and the cat ran off.', 5, 7),
      phrase('I missed it. Ana waved.', 9, 12)],
    sentences: [sentence('Then she left.', 1, 2, 0.6, 2.2), sentence('The cat saw the dog, and the cat ran off.', 3, 7, 2.6, 7.2),
      sentence('I missed it.', 9, 12, 7.8, 12.2, true), sentence('Ana waved.', 9, 12, 7.8, 12.2, true)] };
})();
const onLine = (phrase, word, nth = 0) => {
  let start = -1;
  for (let found = 0; found <= nth; found++) start = phrase.text.indexOf(word, start + 1);
  return { text: phrase.text, start, end: start + word.length };
};
const youtube = { url: 'https://www.youtube.com/watch?v=fixture', title: 'Lecture - YouTube' };

test('a word on the subtitle line is looked up, mined, sourced, and recorded in its whole sentence across phrases', () => {
  const second = lecture.phrases[2];
  const selection = onLine(second, 'cat');
  const sentence = model.lineSentence(lecture, second, selection);
  assert.deepEqual(plain(sentence), lecture.sentences[1], 'The sentence the word is in, though it began on the phrase before.');
  const phrase = { ...second, videoId: 'fixture', title: 'A lecture', sentence };
  const block = model.sentenceBlock(phrase, selection);
  assert.equal(block.text, 'The cat saw the dog, and the cat ran off.', 'The lookup reads the whole sentence.');
  assert.equal(block.text.slice(block.start, block.end), 'cat');
  assert.equal(model.wordMatches(block.text, 'cat', 'en').indexOf(block.start), 1, 'The second cat of the sentence, not the first of the phrase.');
  // The app's context for that block (POST /v1/reading/lookups) is the sentence, at occurrence 1.
  const picked = { expression: 'cat', sentence: block.text, occurrence: 1, phrase };
  const choices = model.mineChoices(picked, undefined);
  assert.equal(model.clozePreview({ ...choices, expression: 'cat', occurrence: 1 }), 'Cloze preview: The cat saw the dog, and the […] ran off.');
  const { draft } = model.mineDraft({ ...choices, picked, term: { expression: 'cat' }, sentence: choices.sentence });
  assert.deepEqual([draft.sentence, draft.occurrence, plain(draft.video.sentence)], [block.text, 1, lecture.sentences[1]]);
  const body = vocabularySetBody(draft, { language: 'en', meaningLanguage: 'en' }, youtube);
  assert.deepEqual(body.itemSource, { title: 'A lecture', url: youtube.url, excerpt: block.text, locator: { kind: 'timestamp', seconds: 3 } },
    'The excerpt is the sentence, and the moment is when it starts.');
  assert.deepEqual(plain(model.captureWindow(draft.video, 60)), { begin: 2.6, end: 7.2, middle: 5 }, 'The clip is the sentence\'s.');
  assert.equal(model.mediaNote(draft.video), '', 'Nothing to say about a sentence timed by its captions.');
  // A punctuation edit keeps the sentence the video's, with its moment and its clip.
  const edited = model.mineDraft({ ...choices, picked, term: {}, sentence: 'The cat saw the dog and the cat ran off!' }).draft;
  assert.deepEqual([edited.occurrence, plain(edited.video?.sentence)], [1, lecture.sentences[1]]);
  // The phrase on screen keeps its own window for ‹ ↺ ›.
  assert.deepEqual([phrase.playbackStart, phrase.playbackEnd], [4.6, 7.2]);
});

test('two sentences in one caption: the word\'s sentence is mined, with the caption\'s clip and a hint saying so', () => {
  const caption = lecture.phrases[3];
  const selection = onLine(caption, 'Ana');
  const sentence = model.lineSentence(lecture, caption, selection);
  assert.deepEqual(plain(sentence), lecture.sentences[3]);
  const phrase = { ...caption, videoId: 'fixture', sentence };
  assert.deepEqual(plain(model.sentenceBlock(phrase, selection)), { text: 'Ana waved.', start: 0, end: 3 },
    'Ana starts its sentence: the app ranks its meanings as a sentence-initial word.');
  assert.equal(model.mediaNote(phrase), 'The clip covers the whole caption around this sentence.');
  assert.deepEqual(plain(model.captureWindow(phrase, 60)), { begin: 7.8, end: 12.2, middle: 10.5 });
  const body = vocabularySetBody(model.mineDraft({ ...model.mineChoices({ expression: 'Ana', sentence: 'Ana waved.', phrase }, undefined),
    picked: { expression: 'Ana', sentence: 'Ana waved.', phrase }, term: {}, sentence: 'Ana waved.' }).draft, { language: 'en' }, youtube);
  assert.deepEqual([body.itemSource.excerpt, body.itemSource.locator.seconds], ['Ana waved.', 9]);
  // The first sentence of the caption, for a word in it.
  assert.equal(model.lineSentence(lecture, caption, onLine(caption, 'missed')).text, 'I missed it.');
  // A selection that took the space before the word stays in the word's sentence.
  const spaced = { ...selection, start: selection.start - 1 };
  assert.equal(caption.text[spaced.start], ' ');
  assert.deepEqual(plain(model.lineSentence(lecture, caption, spaced)), lecture.sentences[3]);
  assert.deepEqual(plain(model.sentenceBlock(phrase, spaced)), { text: 'Ana waved.', start: 0, end: 3 });
});

test('the subtitle line falls back to its phrase without the app\'s sentences, or when a selection crosses them', () => {
  const second = lecture.phrases[2];
  const selection = onLine(second, 'cat');
  // An app from before sentences sends phrases alone.
  assert.equal(model.lineSentence({ phrases: lecture.phrases }, second, selection), null);
  assert.equal(model.lineSentence({ ...lecture, sentences: [] }, second, selection), null);
  assert.equal(model.lineSentence(lecture, { ...second, textStart: undefined }, selection), null);
  assert.equal(model.lineSentence(lecture, second, { ...selection, text: 'Another line.' }), null, 'The line shows another phrase.');
  const misplaced = 'and a dog ran off.';
  assert.equal(model.lineSentence(lecture, { ...second, text: misplaced }, { ...selection, text: misplaced }), null,
    'Offsets that don\'t read the phrase in the transcript.');
  const caption = lecture.phrases[3];
  assert.equal(model.lineSentence(lecture, caption, { text: caption.text, start: 2, end: 15 }), null, 'A selection over two sentences.');
  const phrase = { ...second, videoId: 'fixture', title: 'A lecture' };
  assert.equal(model.sentenceBlock(phrase, selection), null, 'The lookup sends the line as before.');
  assert.deepEqual(plain(model.captureWindow(phrase, 60)), { begin: 4.6, end: 7.2, middle: 6 });
  assert.equal(model.mediaNote(phrase), '');
  const picked = { expression: 'cat', sentence: second.text, occurrence: 0, phrase };
  const { draft } = model.mineDraft({ ...model.mineChoices(picked, undefined), picked, term: {}, sentence: second.text });
  const body = vocabularySetBody(draft, { language: 'en' }, youtube);
  assert.deepEqual([body.itemSource.excerpt, body.itemSource.locator.seconds], [second.text, 5]);
});

test('a sentence too long to record whole is recorded on its phrase, and the composer says so', () => {
  const second = lecture.phrases[2];
  const long = { ...lecture.sentences[1], start: 3, end: 30, playbackStart: 1.8, playbackEnd: 30.2 };
  const phrase = { ...second, videoId: 'fixture', sentence: long };
  assert.deepEqual(plain(model.captureWindow(phrase, 60)), { begin: 4.6, end: 7.2, middle: 6 }, 'The phrase on screen, with the word.');
  assert.equal(model.mediaNote(phrase), 'The sentence is too long to record whole: the clip covers the subtitle line on screen.');
  assert.equal(model.mediaNote({ ...phrase, sentence: { ...long, coarse: true } }),
    'The sentence is too long to record whole: the clip covers the subtitle line on screen.');
  // The moment is still the sentence's start.
  const picked = { expression: 'cat', sentence: long.text, occurrence: 1, phrase };
  const { draft } = model.mineDraft({ ...model.mineChoices(picked, undefined), picked, term: {}, sentence: long.text });
  assert.equal(vocabularySetBody(draft, { language: 'en' }, youtube).itemSource.locator.seconds, 3);
});

test('a card set starts in the deck last picked for its language, while that deck exists', () => {
  const decks = [{ id: 'a', name: 'Browser vocabulary' }, { id: 'b', name: 'Ukrainian vocabulary' }];
  assert.equal(model.defaultDeck(decks, 'b'), 'b');
  assert.equal(model.defaultDeck(decks, ''), '', 'Unassigned stays unassigned.');
  assert.equal(model.defaultDeck(decks, 'deleted'), '');
  assert.equal(model.defaultDeck(undefined, 'b'), '');
});

test('Mark the rest leaves out opened words, lets words be ignored or kept, and saves one batch that one Undo restores', () => {
  const opened = new Set(Array.from({ length: 10002 }, (_, index) => `w${index}`));
  const request = model.restRequest(opened).touched;
  assert.deepEqual([request.length, request[0], request.at(-1)], [10000, 'w2', 'w10001'], 'The app leaves out the newest 10,000 opened words.');
  assert.deepEqual(plain(model.restRequest(new Set(['serendipity', 'bank']))), { touched: ['serendipity', 'bank'] });
  // The app answers each analysis request with its part of the rest; a word in two parts is listed once.
  const entries = model.restEntries([
    [{ key: 'pathway', expression: 'pathway' }, { key: 'lanterns', expression: 'Lanterns', lemma: 'lantern' }],
    undefined,
    [{ key: 'pathway', expression: 'pathway', judgment: 'ignored' }, { key: 'evergreen', expression: 'evergreen' }]]);
  assert.deepEqual(plain(entries), [{ key: 'pathway', term: { expression: 'pathway' }, judgment: 'known' },
    { key: 'lanterns', term: { expression: 'Lanterns', lemma: 'lantern' }, judgment: 'known' },
    { key: 'evergreen', term: { expression: 'evergreen' }, judgment: 'known' }]);
  assert.deepEqual(plain(model.restSummary(entries)), { status: 'Mark 3 words on this page as known?', action: 'Mark as known' });
  assert.deepEqual(plain(model.restToggle(entries[2])), { text: '×', action: 'Ignore', ignored: false });
  model.toggleRest(entries[2]);
  model.toggleRest(entries[0]);
  assert.deepEqual(plain(model.restToggle(entries[0])), { text: '↶', action: 'Keep', ignored: true });
  model.toggleRest(entries[0]);
  assert.deepEqual(plain(model.restSummary(entries)), { status: 'Mark as known: 2. Ignore: 1.', action: 'Apply changes' });
  assert.equal(model.restSummary(entries, { pending: true }).action, 'Saving…');
  assert.equal(model.restSummary(entries, { submitted: true }).action, 'Retry save');
  assert.deepEqual(plain(model.restBatch(entries)), [{ term: { expression: 'pathway' }, judgment: 'known' },
    { term: { expression: 'Lanterns', lemma: 'lantern' }, judgment: 'known' }, { term: { expression: 'evergreen' }, judgment: 'ignored' }],
  'Known and ignored words go in one batch: Undo of its receipt restores both statuses.');
  assert.equal(model.restResult(entries, 3), 'Updated 3 words.');
  assert.equal(model.restResult([{ judgment: 'known' }], 1), 'Marked 1 word as known.');
  assert.equal(model.restSummary([{ judgment: 'known' }]).status, 'Mark 1 word on this page as known?');
});

test('the subtitle line follows the YouTube video on screen: watch pages, Shorts, and in-site navigation', () => {
  const at = href => { const url = new URL(href); return { hostname: url.hostname, pathname: url.pathname, search: url.search }; };
  assert.equal(model.videoIdOf(at('https://www.youtube.com/watch?v=abc_-1&t=40s')), 'abc_-1');
  assert.equal(model.videoIdOf(at('https://m.youtube.com/watch?list=x&v=mobile')), 'mobile');
  assert.equal(model.videoIdOf(at('https://youtube.com/shorts/Short-1?feature=share')), 'Short-1');
  for (const href of ['https://www.youtube.com/', 'https://www.youtube.com/watch', 'https://www.youtube.com/channel/abc',
    'https://music.youtube.com/watch?v=abc', 'https://example.org/watch?v=abc']) assert.equal(model.videoIdOf(at(href)), null, href);
  // YouTube moves between videos with history.pushState: the location is read again each time.
  const location = at('https://www.youtube.com/watch?v=fixture');
  assert.equal(model.videoIdOf(location), 'fixture');
  Object.assign(location, at('https://www.youtube.com/watch?v=second'));
  assert.equal(model.videoIdOf(location), 'second');
  assert.equal(model.youtubeHost('www.youtube.com'), true);
  assert.equal(model.youtubeHost('youtube.com.example.org'), false);
});

test('the word panel pauses a playing video while open and resumes it on close, from where it paused', () => {
  const playing = model.playbackHold();
  assert.equal(playing.hold(false), true, 'A playing video is paused.');
  assert.equal(playing.held, true);
  assert.equal(playing.hold(true), false, 'A second word keeps the first hold.');
  assert.equal(playing.release(), true, 'It plays again on close.');
  assert.equal(playing.release(), false);
  const paused = model.playbackHold();
  assert.equal(paused.hold(true), true);
  assert.equal(paused.release(), false, 'A video paused before stays paused.');
  const moving = model.playbackHold();
  moving.hold(false);
  moving.clear();
  assert.deepEqual([moving.held, moving.release()], [false, false], '‹ ↺ › play on without a hold.');
  // Recording a phrase plays it once and puts the player back: within the app's 30 s and the video.
  assert.deepEqual(plain(model.captureWindow({ playbackStart: 3.1, playbackEnd: 6.9, start: 3.5, end: 6.5 }, 60)), { begin: 3.1, end: 6.9, middle: 5 });
  assert.deepEqual(plain(model.captureWindow({ playbackStart: -0.4, playbackEnd: 50, start: 0, end: 40 }, NaN)), { begin: 0, end: 28, middle: 20 });
  assert.deepEqual(plain(model.captureWindow({ playbackStart: 8, playbackEnd: 12, start: 9, end: 30 }, 10)), { begin: 8, end: 10, middle: 10 });
  assert.equal(model.captureProblem({}, {}), undefined);
  assert.equal(model.captureProblem({}, null), 'Saved without audio: this video doesn\'t allow it.');
  assert.equal(model.captureProblem(null, {}), 'Saved without a screenshot: this video doesn\'t allow it.');
  assert.equal(model.captureProblem(null, null), 'Saved without screenshot and audio: this video doesn\'t allow capture.');
});

// reading-text.js against fake text nodes: only their lengths, node types, and parents matter.
const TEXT = 3, ELEMENT = 1;
class FakeElement {
  constructor(name, { parent, block = false, attributes = {} } = {}) {
    Object.assign(this, { name, parentElement: parent ?? null, block, attributes, nodeType: ELEMENT });
  }
  contains(other) { for (let value = other; value; value = value.parentElement) if (value === this) return true; return false; }
  closest() { for (let value = this; value; value = value.parentElement) if (value.block) return value; return null; }
  matches() { return this.block; }
  getAttribute(name) { return this.attributes[name] ?? null; }
}
const textNode = (length, parent) => ({ length, nodeType: TEXT, parentElement: parent });
const ranges = [];
const text = load('reading-text.js', {
  Node: { TEXT_NODE: TEXT, ELEMENT_NODE: ELEMENT }, innerHeight: 600,
  document: { createRange: () => { const range = {}; ranges.push(range); range.setStart = (node, offset) => { range.start = [node, offset]; };
    range.setEnd = (node, offset) => { range.end = [node, offset]; }; return range; } },
}).NeoAnkiReadingText;

test('block offsets map to text nodes, the boundary between two nodes belonging to the next one unless it ends a range', () => {
  const [a, b, c] = [textNode(5), textNode(3), textNode(4)];
  const group = { text: 'x'.repeat(12), parts: [{ node: a, start: 0 }, { node: b, start: 5 }, { node: c, start: 8 }] };
  const at = (offset, end) => { const [node, inner] = text.point(group, offset, end); return [[a, b, c].indexOf(node), inner]; };
  assert.deepEqual([at(0), at(4), at(5), at(7), at(8), at(11), at(12)], [[0, 0], [0, 4], [1, 0], [1, 2], [2, 0], [2, 3], [2, 4]]);
  assert.deepEqual([at(5, true), at(8, true), at(12, true)], [[0, 5], [1, 3], [2, 4]]);
  assert.deepEqual(at(40), [2, 4], 'An offset past the end stays in the last node.');
  text.makeRange(group, 5, 8);
  assert.deepEqual([ranges.at(-1).start, ranges.at(-1).end], [[b, 0], [b, 3]], 'A word filling one node is ranged inside it.');
  assert.equal(text.groupOffset(group, b, 2), 7);
  assert.equal(text.groupOffset(group, textNode(3), 1), undefined, 'A node outside the block has no offset.');
  assert.equal(text.groupOffset(group, new FakeElement('p'), 0), undefined, 'An element position has no offset.');
});

test('a lookup sends the block around the word, cut to 100,000 code units around it on a very long block', () => {
  assert.deepEqual(plain(text.blockContext({ text: 'A subtlety.' }, 2, 10)), { text: 'A subtlety.', start: 2, end: 10 });
  for (const [start, end] of [[undefined, 3], [3, undefined], [5, 4]]) assert.equal(text.blockContext({ text: 'abcdef' }, start, end), undefined);
  assert.equal(text.blockContext(undefined, 0, 1), undefined);
  const long = 'a'.repeat(150000) + 'WORD' + 'b'.repeat(150000);
  const middle = text.blockContext({ text: long }, 150000, 150004);
  assert.equal(middle.text.length, 100000);
  assert.equal(middle.text.slice(middle.start, middle.end), 'WORD', 'The offsets follow the cut.');
  assert.equal(middle.start, 49998);
  const early = text.blockContext({ text: long }, 10, 14);
  assert.deepEqual([early.start, early.end, early.text.length], [10, 14, 50012], 'Near the start, the window starts at the block.');
  assert.equal(text.blockContext({ text: long }, 0, 200000), undefined, 'A selection longer than the limit sends no context.');
  assert.equal(text.blockContext({ text: 'x'.repeat(100000) }, 0, 1).text.length, 100000, 'A block at the limit is sent whole.');
});

test('a block collected again keeps its words only when it reads exactly as before', () => {
  const [a, b] = [textNode(2), textNode(3)];
  const prior = { text: 'hello', parts: [{ node: a, start: 0 }, { node: b, start: 2 }] };
  assert.equal(text.unchanged(prior, { text: 'hello', parts: [{ node: a, start: 0 }, { node: b, start: 2 }] }), true);
  assert.equal(text.unchanged(prior, { text: 'hello', parts: [{ node: textNode(2), start: 0 }, { node: b, start: 2 }] }), false, 'A replaced node.');
  assert.equal(text.unchanged(prior, { text: 'hellO', parts: prior.parts }), false);
  assert.equal(text.unchanged(undefined, prior), false);
  assert.deepEqual([{ top: 10, bottom: 50 }, { top: -80, bottom: -20 }, { top: 700, bottom: 740 }].map(text.viewportDistance), [0, 20, 100]);
});

test('a mutation marks the blocks it touched, ignoring the companion\'s own UI and attributes that didn\'t change', () => {
  const html = new FakeElement('html');
  const root = new FakeElement('main', { parent: html, block: true });
  const first = new FakeElement('p', { parent: root, block: true, attributes: { class: 'shown' } });
  const span = new FakeElement('span', { parent: first });
  const second = new FakeElement('p', { parent: root, block: true });
  const host = new FakeElement('div', { parent: html, attributes: { hidden: '' } });
  const touch = records => { const dirty = new Set(); const result = text.touch(records, root, host, dirty); return { dirty: [...dirty].map(value => value.name), ...result }; };
  assert.deepEqual(touch([{ type: 'characterData', target: textNode(3, span) }]), { dirty: ['p'], restyled: false, removedBlock: false });
  assert.deepEqual(touch([{ type: 'attributes', target: first, attributeName: 'class', oldValue: 'hidden' }]), { dirty: ['p'], restyled: true, removedBlock: false });
  assert.deepEqual(touch([{ type: 'attributes', target: first, attributeName: 'class', oldValue: 'shown' }]), { dirty: [], restyled: false, removedBlock: false },
    'An attribute set to its own value changes nothing.');
  assert.deepEqual(touch([{ type: 'attributes', target: host, attributeName: 'hidden', oldValue: null }]), { dirty: [], restyled: false, removedBlock: false });
  assert.deepEqual(touch([{ type: 'attributes', target: html, attributeName: 'class', oldValue: 'dark' }]), { dirty: ['main'], restyled: true, removedBlock: false },
    'A change above the root can hide all of it.');
  assert.deepEqual(touch([{ type: 'childList', target: root, addedNodes: [second], removedNodes: [] }]), { dirty: ['p'], restyled: false, removedBlock: false });
  assert.deepEqual(touch([{ type: 'childList', target: first, addedNodes: [textNode(2, first)], removedNodes: [span] }]).dirty, ['p']);
  assert.deepEqual(touch([{ type: 'childList', target: root, addedNodes: [], removedNodes: [new FakeElement('p', { block: true })] }]),
    { dirty: [], restyled: false, removedBlock: true });
  assert.equal(text.within(span, new Set([first]), root), true);
  assert.equal(text.within(second, new Set([first]), root), false);
});
