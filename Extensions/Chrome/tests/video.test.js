// The video page's lifecycle: the session it follows (the video, its player element, ads), the
// word panel's hold on playback, caption replies, and recording a mined phrase. video-page.js is
// a classic content script; it is loaded the way Chrome loads it, after the scripts it uses, with
// fakes for the player, the page, and the media APIs it touches. Playback runs on the real clock
// with phrases of a fraction of a second and a small capture slack.
import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { readFileSync } from 'node:fs';

const source = file => readFileSync(new URL(`../${file}`, import.meta.url), 'utf8');
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
const settle = () => wait(5);
// Values from the script's realm have other prototypes; compare their JSON.
const plain = value => JSON.parse(JSON.stringify(value));

class Target {
  constructor() { this.listeners = []; }
  addEventListener(type, listener, options) { this.listeners.push({ type, listener, once: Boolean(options?.once) }); }
  removeEventListener(type, listener) { this.listeners = this.listeners.filter(entry => entry.type !== type || entry.listener !== listener); }
  dispatch(type, fields = {}) {
    const event = { type, target: this, ...fields, stopPropagation() {} };
    for (const entry of [...this.listeners]) {
      if (entry.type !== type) continue;
      if (entry.once) this.removeEventListener(type, entry.listener);
      entry.listener(event);
    }
  }
}

class Element extends Target {
  constructor(tag) { super(); this.tagName = tag; this.attributes = {}; this.children = []; this.parentElement = null; this.textContent = ''; this.hidden = false; }
  setAttribute(key, value) { this.attributes[key] = String(value); }
  append(child) { child.parentElement = this; this.children.push(child); }
  remove() { if (this.parentElement) this.parentElement.children = this.parentElement.children.filter(child => child !== this); this.parentElement = null; }
}

// A <video> that plays on the real clock. `log` records what the script did to it; events come
// a moment later, as in a browser. `options` withhold events or promises to fake a stuck player.
class Video extends Target {
  constructor(name, options = {}) {
    super();
    Object.assign(this, { name, options, log: [], paused: true, playbackRate: 1, duration: 600, ended: false, seeking: false,
      readyState: 4, videoWidth: options.videoWidth ?? 640, videoHeight: 360, position: 0, since: 0 });
  }
  get currentTime() { return this.paused ? this.position : this.position + (Date.now() - this.since) / 1000 * this.playbackRate; }
  set currentTime(time) {
    this.log.push(['seek', time]);
    if (!this.options.stuckSeek) this.position = time;
    this.since = Date.now();
    setTimeout(() => this.dispatch('seeking'));
    if (!this.options.lostSeeked) setTimeout(() => this.dispatch('seeked'), 2);
  }
  pause() {
    this.log.push(['pause']);
    if (this.paused) return;
    this.position = this.currentTime;
    this.paused = true;
    setTimeout(() => this.dispatch('pause'));
  }
  play() {
    this.log.push(['play']);
    if (this.options.stuckPlay) return new Promise(() => {});
    if (this.paused) { this.since = Date.now(); this.paused = false; setTimeout(() => this.dispatch('play')); }
    return Promise.resolve();
  }
  // What the user does with YouTube's own controls.
  userPlay() { this.since = Date.now(); this.paused = false; setTimeout(() => this.dispatch('play')); }
  captureStream() { return { getAudioTracks: () => (this.options.silent ? [] : [{ kind: 'audio' }]) }; }
  getBoundingClientRect() { return { left: 0, top: 0, width: 640, height: 360 }; }
}

function page({ videoId = 'first', recorder = {}, frames = true } = {}) {
  const player = new Element('div');
  player.classes = new Set();
  player.classList = { contains: name => player.classes.has(name) };
  player.video = new Video('first');
  player.querySelector = () => player.video;
  const documentElement = { dataset: {} };
  const timers = { tick: null };
  const recorders = [];
  class MediaRecorder extends Target {
    static isTypeSupported() { return true; }
    constructor() { super(); this.state = 'inactive'; recorders.push(this); }
    start() { this.state = 'recording'; }
    stop() {
      this.state = 'inactive';
      setTimeout(() => {
        this.dispatch('dataavailable', { data: new Blob(['opus']) });
        if (!recorder.lostStop) this.dispatch('stop');
      });
    }
  }
  class FileReader {
    readAsDataURL(blob) { blob.arrayBuffer().then(buffer => { this.result = `data:x;base64,${Buffer.from(buffer).toString('base64')}`; this.onload(); }); }
  }
  const globals = {
    URLSearchParams, Blob, FileReader, MediaRecorder, MediaStream: class {}, devicePixelRatio: 2, setTimeout, clearTimeout,
    setInterval: callback => { timers.tick = callback; return 1; }, clearInterval: () => { timers.tick = null; },
    requestAnimationFrame: callback => { if (frames.value ?? frames) setTimeout(callback, 1); },
    location: { hostname: 'www.youtube.com', pathname: '/watch', search: `?v=${videoId}` },
    document: {
      title: 'A video', visibilityState: 'visible', documentElement,
      getElementById: id => (id === 'movie_player' ? player : null),
      createElement: tag => {
        const element = new Element(tag);
        if (tag === 'canvas') {
          element.getContext = () => ({ drawImage: () => element.drawn = true });
          element.toBlob = callback => setTimeout(() => callback(new Blob(['jpeg'])));
        }
        return element;
      },
    },
  };
  const context = vm.createContext(globals);
  for (const file of ['reading-model.js', 'reading-panel.js', 'video-page.js']) vm.runInContext(source(file), context);
  const api = context.NeoAnkiVideo;
  return { api, context, player, documentElement, recorders, timers, tick: () => timers.tick?.(),
    navigate: id => { globals.location.search = `?v=${id}`; },
    replace: name => { player.video = new Video(name); return player.video; } };
}

const phrases = [
  { text: 'First phrase.', start: 1, end: 1.2, playbackStart: 1, playbackEnd: 1.2 },
  { text: 'Second phrase.', start: 2, end: 2.2, playbackStart: 2, playbackEnd: 2.2 },
];

// A page with the first video's phrases loaded and the first phrase on screen.
async function watching(options = {}, start = {}) {
  const fake = page(options);
  const calls = { line: [], session: 0 };
  const send = start.send || (async type => {
    if (type === 'Captions') return { videoId: 'first', title: 'First video', track: { language: 'en', kind: 'captions' }, phrases };
    if (type === 'CaptureTab') return 'data:image/jpeg;base64,dGFi';
    return null;
  });
  if (fake.api._test) fake.api._test.timing.slack = start.slack ?? 300;
  assert.equal(fake.api.start({ mode: { language: 'en' }, send,
    onLine: (line, phrase) => calls.line.push({ line, phrase, text: line.textContent, hidden: line.hidden }),
    onSession: () => calls.session++ }), true);
  await settle();
  fake.player.video.position = 1.05;
  fake.tick();
  return { ...fake, calls, send };
}

function rejections() {
  const seen = [];
  const listener = reason => seen.push(reason);
  process.on('unhandledRejection', listener);
  return { seen, done: () => process.off('unhandledRejection', listener) };
}

test('a caption reply that arrives after Stop is dropped without an error', async () => {
  const caught = rejections();
  try {
    let reply;
    const fake = page();
    if (fake.api._test) fake.api._test.timing.slack = 300;
    fake.api.start({ mode: { language: 'en' }, send: () => new Promise(resolve => { reply = resolve; }) });
    fake.api.stop();
    reply({ videoId: 'first', phrases });
    await settle();
    // An error reply after Stop, too.
    let fail;
    fake.api.start({ mode: { language: 'en' }, send: () => new Promise((resolve, reject) => { fail = reject; }) });
    fake.api.stop();
    fail(Object.assign(new Error('Waiting for the video player…'), { status: 503 }));
    await settle();
    assert.deepEqual(caught.seen.map(String), []);
    assert.equal('neoankiVideoPage' in fake.documentElement.dataset, false);
  } finally { caught.done(); }
});

test('YouTube\'s captions are hidden only while the line has this video\'s phrases, and not during an ad', async () => {
  let reply;
  const fake = page();
  const calls = [];
  fake.api.start({ mode: { language: 'en' }, send: () => new Promise((resolve, reject) => { reply = { resolve, reject }; calls.push(reply); }) });
  assert.equal('neoankiVideoPage' in fake.documentElement.dataset, false, 'Not while the captions load.');
  reply.resolve({ videoId: 'first', track: { language: 'en', kind: 'recognized' }, phrases });
  await settle();
  assert.equal('neoankiVideoPage' in fake.documentElement.dataset, true);
  fake.player.classes.add('ad-showing');
  fake.tick();
  assert.equal('neoankiVideoPage' in fake.documentElement.dataset, false, 'An ad shows its own captions.');
  fake.player.classes.delete('ad-showing');
  fake.tick();
  assert.equal('neoankiVideoPage' in fake.documentElement.dataset, true);
  fake.navigate('second');
  fake.tick();
  assert.equal('neoankiVideoPage' in fake.documentElement.dataset, false, 'Not while the next video\'s captions load.');
  reply.reject(new Error('This video has no captions in English.'));
  await settle();
  assert.equal('neoankiVideoPage' in fake.documentElement.dataset, false, 'Not when the video has none.');
  fake.api.stop();
  assert.equal('neoankiVideoPage' in fake.documentElement.dataset, false);
});

test('the line tells Reading Mode at once about each phrase it shows, and the transcript keeps its track', async () => {
  const fake = await watching();
  const [first] = fake.calls.line.filter(call => call.phrase);
  assert.equal(first.text, 'First phrase.');
  assert.equal(first.phrase.text, 'First phrase.');
  assert.equal(first.hidden, false);
  assert.equal(first.line, fake.api.root());
  fake.player.video.position = 9;
  fake.tick();
  assert.deepEqual([fake.calls.line.at(-1).phrase, fake.calls.line.at(-1).hidden], [null, true]);
  const transcript = fake.api.transcript();
  assert.deepEqual(JSON.parse(JSON.stringify({ ...transcript, session: typeof transcript.session })),
    { videoId: 'first', track: { language: 'en', kind: 'captions' }, phrases, index: -1, session: 'number' });
  fake.api.stop();
  assert.equal(fake.api.transcript(), null);
});

test('a hold owes nothing to the next video: navigation, a replaced player, and an ad end it', async () => {
  for (const change of ['navigate', 'replace', 'ad']) {
    const fake = await watching();
    const video = fake.player.video;
    video.userPlay();
    const sessions = fake.calls.session;
    const before = fake.api.transcript().session;
    const token = fake.api.hold();
    assert.ok(token, change);
    assert.equal(video.paused, true);
    if (change === 'navigate') fake.navigate('second');
    if (change === 'replace') fake.replace('second');
    if (change === 'ad') fake.player.classes.add('ad-showing');
    fake.tick();
    assert.equal(fake.calls.session, sessions + 1, `${change}: Reading Mode hears of the new session.`);
    if (change !== 'navigate') assert.notEqual(fake.api.transcript()?.session, before);
    video.log.length = 0;
    fake.api.release(token);
    fake.api.release();
    assert.deepEqual(video.log, [], `${change}: nothing is resumed.`);
    assert.deepEqual(fake.player.video === video ? [] : fake.player.video.log, []);
    fake.api.stop();
  }
});

test('a hold resumes once, only for its own token, and not after the user takes over', async () => {
  const fake = await watching();
  const video = fake.player.video;
  video.userPlay();
  await settle();
  const token = fake.api.hold();
  assert.equal(fake.api.hold(), token, 'Holding again keeps the hold.');
  await settle();
  video.log.length = 0;
  fake.api.release({});
  assert.deepEqual(video.log, [], 'Another token releases nothing.');
  fake.api.release(token);
  fake.api.release(token);
  assert.deepEqual(video.log, [['play']], 'Played once.');
  await settle();
  // The user plays the video from YouTube's controls while the panel is open.
  const second = fake.api.hold();
  await settle();
  assert.notEqual(second, token);
  video.userPlay();
  await settle();
  video.pause();
  await settle();
  video.log.length = 0;
  fake.api.release(second);
  assert.deepEqual(video.log, [], 'The user\'s pause stands.');
  // The user moves the video while it is held: it stays paused.
  video.userPlay();
  await settle();
  const third = fake.api.hold();
  await settle();
  video.currentTime = 30;
  await settle();
  video.log.length = 0;
  fake.api.release(third);
  assert.deepEqual(video.log, []);
  // Without a token, the current hold is released, as before.
  video.userPlay();
  await settle();
  fake.api.hold();
  await settle();
  video.log.length = 0;
  fake.api.release();
  assert.deepEqual(video.log, [['play']]);
  fake.api.stop();
});

test('a phrase is recorded with its frame and audio, and the player is put back', async () => {
  const fake = await watching();
  const video = fake.player.video;
  video.position = 50;
  const media = await fake.api.capture(fake.api.phrase() || { ...phrases[0], videoId: 'first' });
  assert.equal(media.problem, undefined);
  assert.equal(media.screenshot.type, 'image/jpeg');
  assert.equal(media.audio.type, 'audio/webm');
  assert.equal(video.paused, true);
  assert.ok(Math.abs(video.currentTime - 50) < 0.01, 'Back where it was.');
  fake.api.stop();
});

test('a phrase from the previous video is not recorded from this one', async () => {
  const fake = await watching();
  fake.navigate('second');
  fake.tick();
  const video = fake.player.video;
  video.log.length = 0;
  const media = await fake.api.capture({ ...phrases[0], videoId: 'first' });
  assert.ok(media.problem);
  assert.equal(media.screenshot ?? media.audio, undefined);
  assert.deepEqual(video.log.filter(([op]) => op === 'seek'), [], 'No seek.');
  fake.api.stop();
});

test('a capture that ends after Stop, a replaced player, or an ad keeps nothing and leaves the player alone', async () => {
  const caught = rejections();
  try {
    for (const change of ['stop', 'replace', 'ad']) {
      const fake = await watching();
      const video = fake.player.video;
      const capturing = fake.api.capture({ ...phrases[0], videoId: 'first' });
      await wait(60);
      let replacement;
      if (change === 'stop') fake.api.stop();
      if (change === 'replace') replacement = fake.replace('second');
      if (change === 'ad') fake.player.classes.add('ad-showing');
      const logged = video.log.length;
      const media = await capturing;
      assert.ok(media.problem, change);
      assert.equal(media.screenshot ?? media.audio, undefined, `${change}: no media.`);
      assert.deepEqual(video.log.slice(logged).filter(([op]) => op !== 'pause'), [], `${change}: no seek or play afterwards.`);
      if (replacement) assert.deepEqual(replacement.log, [], 'The new player is not touched.');
      fake.api.stop();
    }
    await settle();
    assert.deepEqual(caught.seen.map(String), []);
  } finally { caught.done(); }
});

test('a seek that is never confirmed records only from the phrase\'s start', async () => {
  const stuck = await watching();
  stuck.player.video.options = { lostSeeked: true, stuckSeek: true };
  stuck.player.video.position = 40;
  const dropped = await stuck.api.capture({ ...phrases[0], videoId: 'first' });
  assert.equal(dropped.screenshot ?? dropped.audio, undefined, 'The video is elsewhere: nothing recorded.');
  stuck.api.stop();
  const lost = await watching();
  lost.player.video.options = { lostSeeked: true };
  const kept = await lost.api.capture({ ...phrases[0], videoId: 'first' });
  assert.ok(kept.screenshot && kept.audio, 'The video is at the phrase: recorded.');
  lost.api.stop();
});

test('a stuck play(), a lost recorder stop, and suspended frames end at the capture deadline', async () => {
  for (const stuck of ['play', 'recorder', 'frames']) {
    const fake = await watching({ recorder: { lostStop: stuck === 'recorder' } });
    const video = fake.player.video;
    if (stuck === 'play') video.options = { stuckPlay: true };
    if (stuck === 'frames') { fake.context.requestAnimationFrame = () => {}; video.videoWidth = 0; fake.context.document.visibilityState = 'hidden'; }
    const started = Date.now();
    const media = await fake.api.capture({ ...phrases[0], videoId: 'first' });
    const took = Date.now() - started;
    // The phrase lasts 0.2 s; the slack is 0.3 s.
    assert.ok(took < 700, `${stuck}: took ${took} ms.`);
    if (stuck === 'play') assert.equal(media.screenshot ?? media.audio, undefined);
    if (stuck === 'recorder') assert.deepEqual([Boolean(media.screenshot), media.audio], [true, undefined]);
    if (stuck === 'frames') assert.deepEqual([media.screenshot, Boolean(media.audio)], [undefined, true], 'A hidden tab isn\'t captured.');
    fake.api.stop();
  }
});

test('the screenshot falls back to the tab only while it stays visible, and waits a few frames for the video\'s first', async () => {
  const fake = await watching();
  const video = fake.player.video;
  // The first frame after the seek is decoded two frames into the grab.
  let reads = 0;
  Object.defineProperty(video, 'videoWidth', { get: () => (++reads > 2 ? 640 : 0) });
  const drawn = await fake.api.capture({ ...phrases[0], videoId: 'first' });
  assert.ok(drawn.screenshot, 'A screenshot was taken.');
  assert.equal(drawn.screenshot.crop, undefined, 'Drawn from the video once it has a frame.');
  fake.api.stop();
  const hidden = await watching({}, { send: async type => {
    if (type === 'Captions') return { videoId: 'first', phrases };
    hidden.context.document.visibilityState = 'hidden';
    return 'data:image/jpeg;base64,dGFi';
  } });
  hidden.player.video.videoWidth = 0;
  const media = await hidden.api.capture({ ...phrases[0], videoId: 'first' });
  assert.equal(media.screenshot, undefined, 'The tab was hidden when it was captured.');
  hidden.api.stop();
  const shown = await watching();
  shown.player.video.videoWidth = 0;
  const tab = await shown.api.capture({ ...phrases[0], videoId: 'first' });
  assert.deepEqual(JSON.parse(JSON.stringify(tab.screenshot)), { data: 'dGFi', type: 'image/jpeg', crop: [0, 0, 1280, 720] });
  shown.api.stop();
});

// A transcript with the app's sentences: the second crosses two phrases, and the last caption
// holds two (`coarse`). Times are fractions of a second so a capture plays on the real clock.
const lecture = (() => {
  const text = 'Then she left. The cat saw the dog, and the cat ran off. I missed it. Ana waved.';
  const span = part => { const textStart = text.indexOf(part); return { textStart, textEnd: textStart + part.length }; };
  const phrase = (part, start, end, playbackStart) => ({ id: `${start}`, text: part, ...span(part), start, end,
    playbackStart, playbackEnd: end + 0.02 });
  const sentence = (part, start, end, playbackStart, playbackEnd, coarse = false) => {
    const range = span(part);
    return { id: `${range.textStart}-${range.textEnd}`, ...range, text: part, start, end, playbackStart, playbackEnd, coarse };
  };
  return { videoId: 'first', title: 'First video', track: { index: 0, language: 'en', kind: 'captions' }, text,
    phrases: [phrase('Then she left.', 0.5, 0.7, 0.45), phrase('The cat saw the dog,', 1, 1.2, 0.95),
      phrase('and the cat ran off.', 1.2, 1.4, 1.15), phrase('I missed it. Ana waved.', 2, 2.2, 1.95)],
    sentences: [sentence('Then she left.', 0.5, 0.7, 0.45, 0.72), sentence('The cat saw the dog, and the cat ran off.', 1, 1.4, 0.95, 1.42),
      sentence('I missed it.', 2, 2.2, 1.95, 2.22, true), sentence('Ana waved.', 2, 2.2, 1.95, 2.22, true)] };
})();
const lineSelection = (line, word) => { const start = line.indexOf(word); return { text: line, start, end: start + word.length }; };

test('a word on the line maps to its sentence across phrases, which the capture records; the line keeps its phrase', async () => {
  const fake = await watching({}, { send: async type => (type === 'Captions' ? lecture : null) });
  fake.player.video.position = 1.25;
  fake.tick();
  const shown = fake.calls.line.at(-1).phrase;
  assert.equal(shown.text, 'and the cat ran off.');
  const picked = fake.api.phrase(lineSelection(shown.text, 'cat'));
  assert.deepEqual(plain(picked.sentence), lecture.sentences[1], 'The sentence began on the phrase before.');
  assert.deepEqual([picked.text, picked.playbackStart, picked.videoId, picked.title], ['and the cat ran off.', 1.15, 'first', 'First video']);
  assert.equal(fake.api.phrase().sentence, undefined, 'Without a selection, the phrase alone.');
  const transcript = fake.api.transcript();
  assert.deepEqual([transcript.text, plain(transcript.sentences)], [lecture.text, lecture.sentences]);
  // The capture plays the sentence from its start, not the phrase on screen.
  const video = fake.player.video;
  video.log.length = 0;
  const media = await fake.api.capture(picked);
  assert.ok(media.screenshot && media.audio);
  assert.deepEqual(video.log.find(([op]) => op === 'seek'), ['seek', 0.95]);
  // Two sentences in one caption: the word's own, with the caption's bounds.
  video.position = 2.05;
  fake.tick();
  const caption = fake.api.phrase(lineSelection('I missed it. Ana waved.', 'Ana'));
  assert.deepEqual([caption.sentence.text, caption.sentence.coarse], ['Ana waved.', true]);
  fake.api.stop();
});

test('an app without sentences, or a line that is not the phrase, keeps the phrase for lookup and capture', async () => {
  const older = { ...lecture, text: undefined, sentences: undefined };
  const fake = await watching({}, { send: async type => (type === 'Captions' ? older : null) });
  fake.player.video.position = 1.25;
  fake.tick();
  const picked = fake.api.phrase(lineSelection('and the cat ran off.', 'cat'));
  assert.deepEqual([picked.text, picked.sentence], ['and the cat ran off.', undefined]);
  const transcript = fake.api.transcript();
  assert.deepEqual(['text' in transcript, 'sentences' in transcript], [false, false]);
  const video = fake.player.video;
  video.log.length = 0;
  await fake.api.capture(picked);
  assert.deepEqual(video.log.find(([op]) => op === 'seek'), ['seek', 1.15], 'The phrase\'s own window.');
  fake.api.stop();
  const current = await watching({}, { send: async type => (type === 'Captions' ? lecture : null) });
  current.player.video.position = 1.25;
  current.tick();
  assert.equal(current.api.phrase(lineSelection('The cat saw the dog,', 'cat')).sentence, undefined, 'The line shows another phrase.');
  current.api.stop();
});
