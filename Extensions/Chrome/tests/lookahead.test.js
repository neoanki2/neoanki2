// Video mining's subtitle line ahead of playback: which upcoming phrases Reading Mode analyzes,
// when a cached analysis draws a phrase the moment it appears, and the hover that pauses the video
// on a word. The rules are reading-model.js's pure helpers, with the clock passed in.
import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { readFileSync } from 'node:fs';

const context = vm.createContext({ URLSearchParams });
vm.runInContext(readFileSync(new URL('../reading-model.js', import.meta.url), 'utf8'), context);
const model = context.NeoAnkiReadingModel;
const ids = list => [...list].map(phrase => phrase.id);
// A phrase every 4 s, each said for 3.5 s.
const transcript = (count, length = 40) => Array.from({ length: count }, (_, index) =>
  ({ id: `p${index}`, text: 'x'.repeat(length), start: index * 4, end: index * 4 + 3.5, playbackStart: index * 4 - 0.4, playbackEnd: index * 4 + 3.9 }));

test('lookahead takes the current and upcoming phrases within 30 seconds and 600 characters', () => {
  const phrases = transcript(20);
  assert.deepEqual(ids(model.upcomingPhrases(phrases, 2)), ['p2', 'p3', 'p4', 'p5', 'p6', 'p7', 'p8', 'p9'],
    'From 8 s, phrases starting before 38 s.');
  assert.deepEqual(ids(model.upcomingPhrases(transcript(20, 100), 2)), ['p2', 'p3', 'p4', 'p5', 'p6', 'p7'], 'At most 600 characters.');
  assert.deepEqual(ids(model.upcomingPhrases(transcript(3, 900), 0)), ['p0'], 'A long phrase still goes alone.');
  assert.deepEqual(ids(model.upcomingPhrases(phrases, 18, { seconds: 30 })), ['p18', 'p19'], 'The transcript ends.');
  assert.deepEqual(ids(model.upcomingPhrases(phrases, -1)), [], 'Between phrases, without a time, nothing.');
  assert.deepEqual(ids(model.upcomingPhrases(phrases, -1, { time: 15.8, seconds: 8 })), ['p4', 'p5'], 'Between phrases: from the next one.');
});

test('lookahead asks for each phrase once and skips phrases already cached or on their way', () => {
  const phrases = transcript(6);
  const repeated = [phrases[0], phrases[1], { ...phrases[1] }, phrases[2]];
  assert.deepEqual(ids(model.upcomingPhrases(repeated, 0)), ['p0', 'p1', 'p2'], 'Unique ids.');
  assert.deepEqual(ids(model.upcomingPhrases(phrases, 0, { cached: phrase => phrase.id === 'p1' || phrase.id === 'p3' })),
    ['p0', 'p2', 'p4', 'p5']);
  assert.deepEqual(ids(model.upcomingPhrases(phrases, 0, { cached: new Set(['p0']) })), ['p1', 'p2', 'p3', 'p4', 'p5'], 'Or a set of ids.');
  assert.deepEqual(ids(model.upcomingPhrases(phrases, 0, { cached: () => true })), []);
});

test('a cached analysis draws a phrase as it appears unless Known Words, the packs, or a judgment came after it', () => {
  const entry = { units: [], version: 'v1', packIds: ['en'], epoch: 2 };
  const usable = (changes = {}) => model.cachedUsable({ entry, epoch: 2, version: 'v1', packIds: ['en'], ...changes });
  assert.equal(usable(), 'draw');
  assert.equal(usable({ entry: undefined }), 'miss');
  assert.equal(usable({ epoch: 3 }), 'requeue', 'Asked before a judgment: drawn on the new line, then analyzed again.');
  assert.equal(usable({ version: 'v2' }), 'miss', 'Known Words changed in the app.');
  assert.equal(usable({ packIds: ['en', 'en-extra'] }), 'miss', 'Another pack segments the line.');
  assert.equal(usable({ version: null, packIds: null }), 'draw', 'Before any reply of this session.');
  // The same rule the analysis replies follow (`drawable`): a word-less block takes a reply asked before a judgment.
  assert.equal(model.drawable({ sent: 2, rendered: -1, current: 3 }), true);
  assert.equal(model.lookaheadKey({ videoId: 'v', track: { index: 1 }, phrase: { id: 'p3', text: 'Hi.' }, language: 'en' }), 'v|1|p3|Hi.|en|');
  assert.equal(model.lookaheadKey({ videoId: 'v', track: { index: 1 }, phrase: { id: 'p3', text: 'Hi.' }, language: 'en', packId: 'pack' }), 'v|1|p3|Hi.|en|pack');
});

test('the lookahead cache stays small and is emptied when Known Words or the packs change', () => {
  const cache = model.lookaheadCache(3);
  for (const key of ['a', 'b', 'c']) cache.set(key, { epoch: 0 });
  cache.get('a');
  cache.set('d', { epoch: 0 });
  assert.deepEqual([cache.size, cache.has('a'), cache.has('b')], [3, true, false], 'The least recently used entry goes first.');
  assert.equal(cache.observe({ version: 'v1', packIds: ['en'] }), false, 'The first version starts the cache.');
  assert.equal(cache.observe({ version: 'v1', packIds: ['en'] }), false);
  assert.equal(cache.size, 3);
  assert.equal(cache.observe({ version: 'v2', packIds: ['en'] }), true, 'A review or another device changed Known Words.');
  assert.equal(cache.size, 0);
  cache.set('e', { epoch: 1 });
  assert.equal(cache.observe({ version: 'v2', packIds: ['en', 'extra'] }), true);
  assert.equal(cache.size, 0);
  cache.set('f', { epoch: 1 });
  cache.clear();
  assert.equal(cache.size, 0, 'A judgment empties it too.');
});

test('a seek drops the queued lookahead and plans from the destination', () => {
  const phrases = transcript(60);
  const queued = model.replan([], phrases, 0);
  assert.deepEqual(ids(queued), ['p0', 'p1', 'p2', 'p3', 'p4', 'p5', 'p6', 'p7']);
  assert.deepEqual(ids(model.replan(queued, phrases, 1, { cached: new Set(['p1']) })), ['p2', 'p3', 'p4', 'p5', 'p6', 'p7', 'p8'],
    'The next phrase slides the window on.');
  const after = model.replan(queued, phrases, 40);
  assert.deepEqual(ids(after), ['p40', 'p41', 'p42', 'p43', 'p44', 'p45', 'p46', 'p47']);
  assert.ok(ids(queued).every(id => !ids(after).includes(id)), 'No stale ids stay queued.');
  assert.deepEqual(ids(model.replan(after, phrases, 38)).slice(0, 2), ['p38', 'p39'], 'Back two phrases: from there.');
  assert.deepEqual(ids(model.replan(queued, phrases, -1)), ids(queued), 'Between two phrases the plan stands.');
  assert.deepEqual(ids(model.replan(queued, phrases, -1, { time: 163.8, seconds: 3 })), ['p41'], 'A seek between phrases plans from the next.');
});

const word = (state = 'unassessed') => ({ state });

test('a hover pauses the video after 350 ms on a word to inspect, and lets it play again 300 ms after leaving', () => {
  const short = model.hoverHold({ dwell: 350, grace: 300 });
  const bank = word();
  assert.equal(short.move(bank, 0), null);
  assert.equal(short.tick(349), null, 'Passing over a word does nothing.');
  assert.equal(short.move(null, 349), null);
  assert.equal(short.tick(1000), null);
  assert.equal(short.held, false);
  const dwell = model.hoverHold();
  dwell.move(bank, 0);
  assert.equal(dwell.due(0), 350);
  assert.equal(dwell.tick(350), 'hold');
  assert.equal(dwell.move(bank, 400), null, 'Moving within the word keeps the hold.');
  assert.equal(dwell.move(word('learning'), 500), null, 'So does moving to another word.');
  assert.equal(dwell.move(null, 600), null);
  assert.equal(dwell.due(600), 300);
  assert.equal(dwell.tick(899), null);
  assert.equal(dwell.tick(900), 'release');
  assert.equal(dwell.tick(2000), null, 'Released once.');
  const back = model.hoverHold();
  back.move(bank, 0);
  back.tick(350);
  back.move(null, 400);
  assert.equal(back.move(bank, 500), null);
  assert.equal(back.tick(1000), null, 'Coming back within the grace keeps the hold.');
});

test('a word drawn again under a resting pointer keeps its dwell, its hold, and its Escape', () => {
  const node = {};
  const drawn = (key = 'plans', start = 13) => ({ key, state: 'unassessed', range: { startContainer: node, startOffset: start, endContainer: node, endOffset: start + 5 } });
  const dwell = model.hoverHold();
  dwell.move(drawn(), 0);
  assert.equal(dwell.move(drawn(), 200), null, 'A reply redrawing the line mid-dwell is the same word.');
  assert.equal(dwell.due(200), 150, 'The dwell keeps its start.');
  assert.equal(dwell.tick(350), 'hold');
  assert.equal(dwell.move(drawn(), 400), null);
  assert.equal(dwell.move(null, 450), null);
  assert.equal(dwell.tick(750), 'release', 'Redrawn, the held word still releases once the pointer leaves.');
  const other = model.hoverHold();
  other.move(drawn(), 0);
  other.move(drawn('friends', 29), 200);
  assert.equal(other.tick(350), null, 'Another word starts its own dwell.');
  assert.equal(other.tick(550), 'hold');
  const moved = model.hoverHold();
  moved.move(drawn(), 0);
  moved.move(drawn('plans', 20), 200);
  assert.equal(moved.tick(350), null, 'The same word elsewhere on the line is another occurrence.');
  const escaped = model.hoverHold();
  escaped.move(drawn(), 0);
  escaped.tick(350);
  assert.equal(escaped.escape(), 'release');
  escaped.move(drawn(), 400);
  assert.equal(escaped.tick(2000), null, 'Escape still lets a redrawn word go until the pointer leaves it.');
});

test('a hover owes nothing on a paused video, nor on a known word without Option/Alt', () => {
  const paused = model.hoverHold();
  assert.equal(paused.move(word(), 0, { paused: true }), null);
  assert.equal(paused.tick(400, { paused: true }), null);
  assert.equal(paused.due(400), undefined, 'No timer while it waits.');
  assert.equal(paused.move(null, 500), null);
  assert.equal(paused.tick(900), null, 'No hold, so nothing to release.');
  const known = model.hoverHold();
  for (const state of ['known', 'ignored']) {
    assert.equal(known.move(word(state), 0), null);
    assert.equal(known.tick(1000), null, state);
  }
  const option = model.hoverHold();
  option.move(word('known'), 0, { altKey: true });
  assert.equal(option.tick(350), 'hold', 'Option/Alt inspects a known word.');
});

test('the pointer moving into the panel, or a click opening the word, keeps the hover\'s one hold; Escape releases it', () => {
  const panel = model.hoverHold();
  panel.move(word(), 0);
  assert.equal(panel.tick(350), 'hold');
  panel.move(null, 400);
  assert.equal(panel.enterPanel(), null);
  assert.equal(panel.tick(2000), null, 'Inside the panel the video stays paused.');
  assert.equal(panel.held, true);
  panel.leavePanel(2100);
  assert.equal(panel.tick(2400), 'release');

  const actions = [];
  const clicked = model.hoverHold();
  const bank = word();
  actions.push(clicked.move(bank, 0), clicked.tick(350), clicked.open(), clicked.move(null, 400), clicked.tick(5000), clicked.escape());
  assert.deepEqual(actions.filter(Boolean), ['hold'], 'The panel owns the hold from the click on: the hover never releases it.');
  clicked.close();
  assert.equal(clicked.held, false);
  const rest = model.hoverHold();
  rest.move(bank, 0);
  rest.tick(350);
  rest.close();
  assert.equal(rest.held, true, 'Closing a panel that never took the hover\'s hold (Mark the rest) leaves it.');
  assert.equal(clicked.move(bank, 6000), null);
  assert.equal(clicked.tick(7000), 'hold', 'After the panel closes a new dwell can pause again.');

  const escaped = model.hoverHold();
  const word2 = word();
  escaped.move(word2, 0);
  escaped.tick(350);
  assert.equal(escaped.escape(), 'release');
  assert.equal(escaped.escape(), null);
  assert.equal(escaped.move(word2, 400), null);
  assert.equal(escaped.tick(2000), null, 'Escape lets the word go until the pointer leaves it.');
  escaped.move(null, 2100);
  escaped.move(word2, 2200);
  assert.equal(escaped.tick(2550), 'hold');
});
