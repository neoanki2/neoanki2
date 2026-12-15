// Mine sentence's composer (reading-composer.js): when it draws, which deck it saves to, when the
// video plays on, and how the corner follows a card set saved in the background. The composer is
// a classic content script; it is loaded the way Chrome loads it, after the model and the panel
// helpers, with a small fake DOM and a fake page (reading-page.js's `page`).
import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { readFileSync } from 'node:fs';

const source = file => readFileSync(new URL(`../${file}`, import.meta.url), 'utf8');
const settle = () => new Promise(resolve => setTimeout(resolve, 1));
const DECK = '0f8fad5b-d9cb-469f-a165-70867728950e';

class Element {
  constructor(tag) {
    Object.assign(this, { tagName: tag.toUpperCase(), children: [], parentElement: null, attributes: {}, listeners: {}, hidden: false,
      disabled: false, checked: false, text: '', ownValue: '' });
  }
  get textContent() { return this.text + this.children.map(child => child.textContent).join(''); }
  set textContent(value) { this.text = String(value); this.children = []; }
  setAttribute(key, value) {
    this.attributes[key] = String(value);
    if (key === 'hidden' || key === 'disabled') this[key] = true;
    if (key === 'type') this.type = value;
  }
  append(...items) {
    for (const item of items) {
      if (typeof item === 'string') { this.text += item; continue; }
      item.parentElement = this;
      this.children.push(item);
    }
  }
  replaceChildren(...items) { this.children = []; this.append(...items); }
  addEventListener(type, listener) { (this.listeners[type] ??= []).push(listener); }
  dispatch(type, fields = {}) {
    const event = { type, target: this, preventDefault() {}, ...fields };
    for (const listener of this.listeners[type] || []) listener(event);
  }
  focus() {}
  descendants() { return this.children.flatMap(child => [child, ...child.descendants()]); }
  get elements() { return this.descendants().filter(child => ['INPUT', 'SELECT', 'TEXTAREA', 'BUTTON'].includes(child.tagName)); }
  // A <select>: its options, and a value that only an option can have.
  add(option) { this.append(option); if (this.children.length === 1) this.ownValue = option.value; }
  get options() { return this.children.filter(child => child.tagName === 'OPTION'); }
  get value() { return this.tagName === 'SELECT' ? this.ownValue : this.ownValue; }
  set value(value) {
    if (this.tagName !== 'SELECT') { this.ownValue = String(value); return; }
    this.ownValue = this.options.some(option => option.value === value) ? value : '';
  }
  find(predicate) { return this.descendants().find(predicate); }
}
class Option extends Element {
  constructor(text, value) { super('option'); this.text = text; this.value = value; }
  get value() { return this.ownValue; }
  set value(value) { this.ownValue = String(value); }
}

const context = vm.createContext({ URLSearchParams, Option, crypto, setTimeout, clearTimeout,
  document: { createElement: tag => new Element(tag) } });
for (const file of ['reading-model.js', 'reading-panel.js', 'reading-composer.js']) vm.runInContext(source(file), context);
const model = context.NeoAnkiReadingModel;
const { node, button } = context.NeoAnkiReadingPanel;

// A promise the test resolves.
function deferred() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { promise, resolve };
}

const phrase = { videoId: 'fixture', title: 'A lecture on luck', text: 'Serendipity changed her plans.', start: 3.5, end: 6.5, playbackStart: 3.1 };

// The page around one composer: what it sent, announced, and did to the video, in order.
function compose({ decks = { decks: [{ id: DECK, name: 'Browser vocabulary' }], lastDeck: DECK }, canCapture = { capture: true },
  capture = async () => ({ screenshot: { data: 'AAAA', type: 'image/jpeg' }, audio: { data: 'BBBB', type: 'audio/webm' } }),
  enqueue = async () => ({ accepted: true }), video = true, selection = {} } = {}) {
  const log = [];
  const answers = {
    Decks: () => page.decksAnswer ? page.decksAnswer() : typeof decks === 'function' ? decks() : decks,
    CanCapture: () => canCapture,
    EnqueueCreate: enqueue,
    RememberDeck: () => null,
  };
  const page = {
    model, node, button, session: 1, mode: { language: 'en', meaningLanguage: 'en' }, panel: new Element('section'), baselines: new Map(),
    video: { capture: async picked => { log.push(['capture', picked.text, picked.sentence?.text]); return capture(); } },
    send: async (action, data) => { log.push(['send', action, data]); return answers[action](data); },
    announce: (message, undo, options) => log.push(['announce', message, Boolean(options?.lasting), undo ? options?.label : undefined, undo]),
    errorText: error => log.push(['error', error.message]),
    releaseHold: () => log.push(['release']),
    close: () => { log.push(['close']); page.selection = undefined; },
    change: (key, value) => ({ key, value }),
    settle: entry => log.push(['settle', entry?.key]),
    revert: entry => log.push(['revert', entry?.key]),
    judged: key => log.push(['judged', key]),
    current: () => true,
    renderPanel() {}, positionPanel() {},
    chosenGloss: () => ({ meaning: 'Finding something good by chance.' }),
    termOf: picked => ({ expression: picked.expression }),
  };
  page.selection = { expression: 'plans', sentence: phrase.text, occurrence: 0, match: 'plans', key: 'set-key', options: { meanings: [] },
    ...(video ? { phrase } : {}), ...selection };
  const composer = context.NeoAnkiReadingComposer(page);
  const picked = page.selection;
  const form = () => page.panel.find(element => element.tagName === 'FORM');
  const deck = () => page.panel.find(element => element.tagName === 'SELECT');
  const checkbox = () => page.panel.find(element => element.type === 'checkbox');
  const save = () => form().dispatch('submit');
  const sent = action => log.filter(entry => entry[0] === 'send' && entry[1] === action).map(entry => entry[2]);
  return { page, composer, picked, log, form, deck, checkbox, save, sent };
}

test('the composer draws at once, before the decks arrive, and saves to the remembered deck once they do', async () => {
  const decks = deferred();
  const view = compose({ decks: () => decks.promise });
  const shown = view.composer.showComposer();
  assert.ok(view.form(), 'The form is drawn while the decks are on their way.');
  await shown;
  assert.deepEqual([view.deck().disabled, view.deck().options.map(option => option.text)], [true, ['Loading decks…']]);
  view.save();
  await settle();
  assert.equal(view.sent('EnqueueCreate').length, 0, 'Save waits for the decks.');
  decks.resolve({ decks: [{ id: DECK, name: 'Browser vocabulary' }], lastDeck: DECK });
  for (let tries = 0; tries < 50 && !view.sent('EnqueueCreate').length; tries++) await settle();
  assert.equal(view.sent('EnqueueCreate')[0].draft.deckID, DECK);
  // The next word of the page session draws with the decks already loaded, and refreshes them behind.
  const refresh = deferred();
  view.page.decksAnswer = () => refresh.promise;
  view.page.selection = { ...view.picked, composing: false, pending: false, key: 'next-key' };
  await view.composer.showComposer();
  assert.deepEqual([view.deck().value, view.deck().disabled], [DECK, false], 'Drawn at once, in the remembered deck.');
  assert.equal(view.sent('Decks').length, 2);
});

test('a remembered deck deleted in NeoAnki2 falls back to Unassigned with a notice, never saving to the missing deck', async () => {
  let answer = { decks: [{ id: DECK, name: 'Browser vocabulary' }], lastDeck: DECK };
  const view = compose({ decks: () => answer.promise ?? answer });
  await view.composer.showComposer();
  await settle();
  assert.equal(view.deck().value, DECK);
  // The deck goes while the next composer is open: its background refresh says so.
  answer = deferred();
  view.picked.composing = false;
  await view.composer.showComposer();
  assert.equal(view.deck().value, DECK, 'Drawn at once with the decks last loaded.');
  answer.resolve({ decks: [], lastDeck: DECK });
  await settle();
  assert.equal(view.deck().value, '');
  const note = view.page.panel.find(element => element.textContent.startsWith('The deck you used last is gone'));
  assert.ok(note && !note.hidden, 'The composer says the deck is gone.');
  view.save();
  for (let tries = 0; tries < 50 && !view.sent('EnqueueCreate').length; tries++) await settle();
  assert.equal(view.sent('EnqueueCreate')[0].draft.deckID, '', 'Saved unassigned.');
});

test('with Screenshot and audio, the video plays on as soon as the phrase is recorded, while the cards still save', async () => {
  const accepted = deferred();
  const view = compose({ enqueue: () => accepted.promise });
  await view.composer.showComposer();
  view.save();
  for (let tries = 0; tries < 50 && !view.sent('EnqueueCreate').length; tries++) await settle();
  const order = view.log.filter(([kind, action]) => ['capture', 'release'].includes(kind) || action === 'EnqueueCreate').map(([kind, action]) => kind === 'send' ? action : kind);
  assert.deepEqual(order, ['capture', 'release', 'EnqueueCreate'], 'The hold ends with the recording, before the worker has the cards.');
  assert.ok(view.log.some(([kind, message, lasting]) => kind === 'announce' && message === 'Recording the phrase…' && lasting),
    'Recording says so for as long as it lasts.');
  const [message] = view.sent('EnqueueCreate');
  assert.deepEqual(Object.keys(message.media).sort(), ['audio', 'screenshot']);
  assert.equal(message.key, 'set-key');
  assert.ok(!view.log.some(([kind]) => kind === 'close'), 'The composer is open until the worker has the cards.');
  accepted.resolve({ accepted: true });
  await settle();
  assert.ok(view.log.some(([kind]) => kind === 'close'), 'Then it closes; the cards save in the background.');
});

test('without Screenshot and audio, Save lets the video play at once: no recording, no seek', async () => {
  const view = compose();
  await view.composer.showComposer();
  view.checkbox().checked = false;
  view.save();
  assert.deepEqual(view.log.filter(([kind]) => kind === 'release').length, 1, 'Released on Save, before anything is awaited.');
  for (let tries = 0; tries < 50 && !view.sent('EnqueueCreate').length; tries++) await settle();
  assert.ok(!view.log.some(([kind]) => kind === 'capture'));
  assert.equal(view.sent('EnqueueCreate')[0].media, undefined);
});

test('when the app or the grant can\'t take media, the box is off and disabled, saying why, and nothing is recorded', async () => {
  const view = compose({ canCapture: { capture: false, reason: 'Reconnect in Settings to save a screenshot and audio.' } });
  await view.composer.showComposer();
  await settle();
  assert.deepEqual([view.checkbox().checked, view.checkbox().disabled], [false, true]);
  assert.ok(view.page.panel.find(element => element.textContent === 'Reconnect in Settings to save a screenshot and audio.' && !element.hidden));
  view.save();
  for (let tries = 0; tries < 50 && !view.sent('EnqueueCreate').length; tries++) await settle();
  assert.ok(!view.log.some(([kind]) => kind === 'capture'));
  assert.equal(view.checkbox().disabled, true, 'It stays disabled after Save.');
});

test('the corner follows the card set: saving, saved with the word\'s cards, or failed with Retry under the same key', async () => {
  const view = compose();
  await view.composer.showComposer();
  view.save();
  for (let tries = 0; tries < 50 && !view.log.some(([kind]) => kind === 'close'); tries++) await settle();
  view.composer.saveStatus({ key: 'set-key', state: 'saving', message: 'Saving…' });
  assert.deepEqual(view.log.at(-1).slice(0, 3), ['announce', 'Saving…', true], 'Saving lasts as long as it takes.');
  view.composer.saveStatus({ key: 'set-key', state: 'failed', message: 'Couldn\'t save the cards: Could not reach NeoAnki2.', retryable: true });
  assert.deepEqual(view.log.at(-2), ['revert', 'plans'], 'The underline goes back.');
  const [, text, lasting, label, retry] = view.log.at(-1);
  assert.deepEqual([text, lasting, label], ['Couldn\'t save the cards: Could not reach NeoAnki2.', true, 'Retry']);
  const before = view.sent('EnqueueCreate').length;
  retry();
  await settle();
  const sent = view.sent('EnqueueCreate');
  assert.equal(sent.length, before + 1);
  assert.equal(sent.at(-1), sent[0], 'Retry sends the same card set under the same key.');
  view.composer.saveStatus({ key: 'set-key', state: 'saved', message: 'Sentence mined with its screenshot and audio: its cards are in NeoAnki2.' });
  assert.deepEqual(view.log.slice(-3).map(entry => entry.slice(0, 3)), [['judged', 'plans'], ['settle', 'plans'],
    ['announce', 'Sentence mined with its screenshot and audio: its cards are in NeoAnki2.', false]]);
  // A failure Retry can't help is an error in the corner.
  view.composer.saveStatus({ key: 'other', state: 'failed', message: 'Couldn\'t save the cards: No.', retryable: false });
  assert.deepEqual(view.log.at(-1), ['error', 'Couldn\'t save the cards: No.']);
});

test('Retry outlasts the messages after it: once the corner is free, the card set still waiting is offered again', async () => {
  const view = compose();
  await view.composer.showComposer();
  view.save();
  for (let tries = 0; tries < 50 && !view.log.some(([kind]) => kind === 'close'); tries++) await settle();
  view.composer.saveStatus({ key: 'set-key', state: 'failed', message: 'Couldn\'t save the cards: Could not reach NeoAnki2.', retryable: true });
  // Another word is marked known: its message takes the corner, then goes.
  view.page.announce('plans marked as known.');
  view.composer.quiet();
  const [, text, lasting, label, retry] = view.log.at(-1);
  assert.deepEqual([text, lasting, label], ['Couldn\'t save the cards: Could not reach NeoAnki2.', true, 'Retry']);
  retry();
  await settle();
  const count = view.log.length;
  view.composer.quiet();
  assert.equal(view.log.length, count, 'Nothing to offer while it saves again.');
  view.composer.saveStatus({ key: 'set-key', state: 'saved', message: 'Sentence mined: its cards are in NeoAnki2.' });
  view.composer.quiet();
  assert.equal(view.log.at(-1)[1], 'Sentence mined: its cards are in NeoAnki2.', 'Saved: nothing waits.');
  // A failure the page didn't start (the worker resumed it) is offered too, by its key alone.
  view.composer.saveStatus({ key: 'resumed', state: 'failed', message: 'Couldn\'t save the cards: Busy.', retryable: true });
  view.log.at(-1)[4]();
  await settle();
  assert.deepEqual(JSON.parse(JSON.stringify(view.sent('EnqueueCreate').at(-1))), { key: 'resumed' });
});

test('a sentence timed by its whole caption says so, and the sentence the word is in is what is recorded', async () => {
  const text = 'I missed it. Ana waved.';
  const sentence = { id: '13-23', textStart: 13, textEnd: 23, text: 'Ana waved.', start: 2, end: 5, playbackStart: 0.62, playbackEnd: 5.2,
    coarse: true };
  const view = compose({ selection: { expression: 'Ana', sentence: 'Ana waved.', match: 'ana',
    phrase: { ...phrase, text, textStart: 0, textEnd: 23, start: 2, end: 5, playbackStart: 0.62, playbackEnd: 5.2, sentence } } });
  await view.composer.showComposer();
  const hint = view.page.panel.find(element => element.textContent === 'The clip covers the whole caption around this sentence.');
  assert.ok(hint && !hint.hidden, 'The composer says the clip and moment follow the caption.');
  // Nothing recorded, nothing to say about the clip.
  const media = view.page.panel.find(element => element.type === 'checkbox');
  media.checked = false;
  media.dispatch('change');
  assert.equal(hint.hidden, true);
  media.checked = true;
  media.dispatch('change');
  assert.equal(hint.hidden, false);
  const textarea = view.page.panel.find(element => element.tagName === 'TEXTAREA');
  assert.equal(textarea.value, 'Ana waved.');
  // A punctuation edit keeps the sentence the video's.
  textarea.value = 'Ana waved!';
  textarea.dispatch('input');
  view.save();
  for (let tries = 0; tries < 50 && !view.sent('EnqueueCreate').length; tries++) await settle();
  assert.deepEqual(view.log.find(([kind]) => kind === 'capture'), ['capture', text, 'Ana waved.']);
  const { draft } = view.sent('EnqueueCreate')[0];
  assert.deepEqual([draft.sentence, draft.usePageSource, draft.video.sentence.text], ['Ana waved!', true, 'Ana waved.']);
  // A phrase without the app's sentence has nothing to say.
  const plain = compose();
  await plain.composer.showComposer();
  assert.ok(!plain.page.panel.find(element => element.textContent?.startsWith('The clip covers') && !element.hidden));
});
