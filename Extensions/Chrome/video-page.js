(() => {
  if (globalThis.NeoAnkiVideo) return;

  // Video sentence mining on YouTube: the subtitle line Reading Mode reads. NeoAnki2 picks the
  // caption track and plans the phrases (POST /v1/reading/transcripts, through the worker); this
  // script only shows the phrase being said, moves between phrases, finds the transcript sentence
  // a word on the line is in, and, when a sentence is mined, records its audio and grabs a frame
  // for the app to convert. Reading Mode (reading-page.js) underlines the line and opens the word
  // panel on it like any page text.
  const model = globalThis.NeoAnkiReadingModel;
  const { node } = globalThis.NeoAnkiReadingPanel;
  // A phrase is at most 7 s unless one caption is longer; a sentence at most about 30 s.
  const MAX_RECORDING = model.maxRecording;
  const TICK = 100;
  // A capture may take the phrase's length and this much more (ms); tests shorten it. The seek
  // and each frame wait take only part of it, so playing the phrase still fits.
  const timing = { slack: 2000 };
  const GONE = 'Saved without screenshot and audio: the video is no longer on the page.';
  const late = Symbol('late');

  let state;
  // Each session (one video in one player element, with or without an ad) has its own id.
  let generation = 0;

  const youtubeHost = () => model.youtubeHost(location.hostname);
  // Read each time: YouTube moves between videos without loading a page.
  const videoIdOf = () => model.videoIdOf(location);
  const playerOf = () => document.getElementById('movie_player');
  const videoOf = () => playerOf()?.querySelector('video.html5-main-video') || playerOf()?.querySelector('video');
  const adShowing = () => Boolean(playerOf()?.classList.contains('ad-showing'));
  const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
  const frames = () => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
  // Waits for `condition` until `deadline` (Date.now() ms) or until `alive` is no longer true.
  async function until(condition, deadline, alive) {
    while (!condition()) {
      if (Date.now() >= deadline || !alive()) return false;
      await delay(Math.min(40, deadline - Date.now()));
    }
    return true;
  }
  // `promise`, or `late` at the deadline (or after `cap` ms when sooner).
  const bounded = deadline => (promise, cap = Infinity) => new Promise((resolve, reject) => {
    const timer = setTimeout(() => resolve(late), Math.max(0, Math.min(cap, deadline - Date.now())));
    Promise.resolve(promise).then(value => { clearTimeout(timer); resolve(value); }, error => { clearTimeout(timer); reject(error); });
  });
  const notify = (callback, ...args) => { try { callback?.(...args); } catch { /* Reading Mode's error isn't the player's. */ } };

  // The extension's own pause, play, and seek on the session's video: their events aren't the
  // user's taking over (see `manual`). Only calls that make the browser fire the event count.
  function expect(video, type) {
    const session = state?.session;
    if (session?.video === video) session.expected[type]++;
  }
  function pause(video) {
    if (!video.paused) expect(video, 'pause');
    video.pause();
  }
  function play(video) {
    if (video.paused) expect(video, 'play');
    return video.play();
  }
  function seek(video, time) {
    if (video.readyState) expect(video, 'seeking');
    video.currentTime = time;
  }

  // The overlay: the subtitle line, which is Reading Mode's text, and the controls beside it.
  // Clicks stay with the overlay, so reading the line never pauses or plays the video.
  function build(mode) {
    const overlay = node('div', '', null, { 'data-neoanki-video': '' });
    const line = node('div', '', overlay, { 'data-neoanki-subtitle': '', lang: mode.language, dir: 'auto' });
    const controls = node('div', '', overlay, { 'data-neoanki-ui': '', role: 'toolbar', 'aria-label': 'Subtitles' });
    const control = (label, text, action) => {
      const button = node('button', text, controls, { type: 'button', 'aria-label': label, title: label });
      button.addEventListener('click', action);
      return button;
    };
    control('Previous phrase', '‹', () => go(-1));
    control('Replay phrase', '↺', () => go(0));
    control('Next phrase', '›', () => go(1));
    const status = node('span', '', controls, { role: 'status' });
    for (const type of ['click', 'dblclick', 'mousedown', 'pointerdown', 'keydown', 'keypress', 'keyup']) {
      overlay.addEventListener(type, event => event.stopPropagation());
    }
    return { overlay, line, status };
  }

  function show(phrase) {
    if (state.shown === phrase) return;
    state.shown = phrase;
    // A new text node replaces the old one, so Reading Mode collects and underlines the new phrase.
    state.line.textContent = phrase?.text || '';
    state.line.hidden = !phrase;
    // Reading Mode reads the new line at once rather than on its next look at the page.
    notify(state.onLine, state.line, phrase);
  }

  function say(message) {
    if (state.status.textContent !== message) state.status.textContent = message;
  }

  // YouTube's own captions are hidden (reading.css) only while the line has this video's phrases
  // to show instead: not while they load, when there are none, or during an ad.
  function nativeCaptions() {
    const hide = Boolean(state?.phrases.length && state.videoId && state.videoId === videoIdOf() && playerOf() && !adShowing());
    const { dataset } = document.documentElement;
    if (hide && !('neoankiVideoPage' in dataset)) dataset.neoankiVideoPage = '';
    else if (!hide && 'neoankiVideoPage' in dataset) delete dataset.neoankiVideoPage;
  }

  async function load(videoId) {
    const owner = state;
    owner.videoId = videoId;
    owner.phrases = [];
    owner.text = undefined;
    owner.sentences = undefined;
    owner.track = undefined;
    owner.loaded = false;
    owner.index = -1;
    owner.chosen = -1;
    show(null);
    nativeCaptions();
    say('Loading subtitles…');
    const requested = ++owner.request;
    // Stop, or a later request for another video, makes this reply nobody's.
    const current = () => state === owner && requested === owner.request;
    try {
      const transcript = await owner.send('Captions', {});
      if (!current()) return;
      if (transcript.videoId && transcript.videoId !== videoId) { owner.videoId = null; return; }
      owner.phrases = transcript.phrases || [];
      // The transcript's whole text and its sentences, by UTF-16 offsets into it: an app from
      // before them sends phrases alone.
      if (typeof transcript.text === 'string' && Array.isArray(transcript.sentences)) {
        owner.text = transcript.text;
        owner.sentences = transcript.sentences;
      }
      owner.track = transcript.track;
      owner.title = transcript.title || document.title;
      owner.loaded = true;
      say('');
    } catch (error) {
      if (!current()) return;
      say(error.message);
      // The player may not have its data yet: ask again later for the same video.
      if (error.status === 503) setTimeout(() => { if (current() && owner.videoId === videoId && !owner.phrases.length) owner.videoId = null; }, 3000);
    } finally {
      if (current()) nativeCaptions();
    }
  }

  // The user played, paused, or moved the video while the panel held it: the hold owes no resume.
  function listen(session) {
    session.manual = event => {
      if (session.expected[event.type] > 0) { session.expected[event.type]--; return; }
      if (state?.session === session && state.held) unhold();
    };
    for (const type of ['play', 'pause', 'seeking']) session.video?.addEventListener(type, session.manual);
  }

  function unhold() {
    state.hold.clear();
    state.held = null;
  }

  // The session ends with its video: a hold owes nothing to the next video, a replaced element, or
  // an ad, and Reading Mode closes the panel opened on it.
  function endSession() {
    const session = state.session;
    if (!session) return;
    for (const type of ['play', 'pause', 'seeking']) session.video?.removeEventListener(type, session.manual);
    state.session = null;
    unhold();
  }

  function follow(videoId, player) {
    const video = videoId && player ? videoOf() || null : null;
    const ad = adShowing();
    const session = state.session;
    if (session ? session.videoId === videoId && session.video === video && session.ad === ad : !videoId || !player) return;
    endSession();
    if (videoId && player) {
      state.session = { id: ++generation, videoId, video, ad, expected: { play: 0, pause: 0, seeking: 0 } };
      listen(state.session);
    }
    notify(state.onSession);
  }

  // Follows the player: in-site navigation, a replaced video element, ads, and the phrase being said.
  function tick() {
    if (!state || state.capturing) return;
    const videoId = videoIdOf();
    const player = playerOf();
    follow(videoId, player);
    // Reading Mode may stop the page when it hears of the new session.
    if (!state) return;
    nativeCaptions();
    if (!videoId || !player) { show(null); return; }
    if (state.overlay.parentElement !== player) player.append(state.overlay);
    // During an ad the player's captions are the ad's: the video's are loaded once it ends.
    if (player.classList.contains('ad-showing')) { show(null); return; }
    if (videoId !== state.videoId) { void load(videoId); return; }
    const video = videoOf();
    if (!video) { show(null); return; }
    if (state.hold.held) return;
    let index = model.phraseAt(state.phrases, video.currentTime);
    // The phrase ‹ ↺ › went to shows through its lead-in, which overlaps the phrase before.
    const chosen = state.phrases[state.chosen];
    if (chosen && video.currentTime >= chosen.playbackStart - 0.25 && video.currentTime < chosen.end) index = state.chosen;
    else state.chosen = -1;
    state.index = index;
    show(index >= 0 ? state.phrases[index] : null);
  }

  function go(step) {
    const video = videoOf();
    if (!video || !state.phrases.length) return;
    let index = state.index >= 0 ? state.index : model.phraseAt(state.phrases, video.currentTime, Infinity);
    if (index < 0) index = state.phrases.findIndex(phrase => phrase.start > video.currentTime) - (step > 0 ? 1 : 0);
    const next = Math.max(0, Math.min(state.phrases.length - 1, index + step));
    unhold();
    state.chosen = next;
    seek(video, state.phrases[next].playbackStart);
    void play(video).catch(() => {});
  }

  // `onLine(line, phrase)` hears of each phrase the line shows (null when it hides), and
  // `onSession()` of each change of video, player element, or ad, and of Stop.
  function start({ mode, send, onLine, onSession }) {
    if (state || !youtubeHost()) return false;
    const { overlay, line, status } = build(mode);
    state = { mode, send, onLine, onSession, overlay, line, status, videoId: null, phrases: [], track: undefined, loaded: false,
      index: -1, chosen: -1, request: 0, shown: undefined, hold: model.playbackHold(), held: null, session: null, capturing: false };
    line.hidden = true;
    state.timer = setInterval(tick, TICK);
    tick();
    return true;
  }

  function stop() {
    if (!state) return;
    const { onSession } = state;
    clearInterval(state.timer);
    state.request++;
    endSession();
    generation++;
    state.overlay.remove();
    delete document.documentElement.dataset.neoankiVideoPage;
    state = undefined;
    notify(onSession);
  }

  // The subtitle line, while a video page is open: Reading Mode's root.
  const root = () => (state && videoIdOf() ? state.line : null);

  // The phrase on screen, with the video it belongs to, when the word panel opens on it. With the
  // selection on the line (`block`, `{ text, start, end }` in the line's text), it also carries
  // the transcript sentence the selection is in (`sentence`, `model.lineSentence`), when the app
  // sent sentences: the lookup, the card, its source, and the recording follow the sentence, and
  // the phrase keeps its own window for ‹ ↺ ›.
  function phrase(block) {
    if (!state || state.index < 0 || state.shown !== state.phrases[state.index]) return null;
    const shown = { ...state.phrases[state.index], videoId: state.videoId, title: state.title };
    const sentence = block ? model.lineSentence(state, shown, block) : null;
    return sentence ? { ...shown, sentence } : shown;
  }

  // The loaded transcript of the session's video: its caption track, phrases, the phrase on
  // screen, and, from an app that sends them, its whole text and sentences.
  function transcript() {
    if (!state?.loaded || !state.session || state.session.videoId !== state.videoId) return null;
    return { videoId: state.videoId, track: state.track, phrases: state.phrases, index: state.index, session: state.session.id,
      ...(state.sentences ? { text: state.text, sentences: state.sentences } : {}) };
  }

  // The panel pauses the video while it is open and resumes it when it closes. The token names
  // this hold: a later hold, the next video, or the user's own play, pause, or seek outlive it.
  function hold() {
    const video = videoOf();
    const session = state?.session;
    if (!video || !session || session.video !== video) return null;
    if (state.held) return state.held.token;
    if (!state.hold.hold(video.paused)) return null;
    state.held = { token: Object.freeze({}), session };
    pause(video);
    return state.held.token;
  }

  // Without a token, releases the current hold.
  function release(token) {
    const held = state?.held;
    if (!held || (token !== undefined && token !== held.token)) return;
    state.held = null;
    const resume = state.hold.release();
    const video = videoOf();
    if (resume && state.session === held.session && video === held.session.video && videoIdOf() === held.session.videoId) {
      void play(video).catch(() => {});
    }
  }

  function base64(blob) {
    return new Promise((resolve, reject) => {
      const reader = new FileReader();
      reader.onload = () => resolve(String(reader.result).split(',')[1] || '');
      reader.onerror = () => reject(reader.error);
      reader.readAsDataURL(blob);
    });
  }

  // The frame on screen: drawn from the video, or, when the page doesn't allow reading it, cut by
  // the app from a capture of the tab (`crop`, in the capture's pixels). The tab is captured only
  // while it is the one on screen, before and after: Chrome captures whichever tab is visible.
  async function grab(video, { send, within, alive }) {
    try {
      // The frame after a seek may not be decoded yet: a few frames more before the tab is captured.
      for (let tries = 0; !video.videoWidth && tries < 5; tries++) {
        await within(frames(), timing.slack / 8);
        if (!alive()) return null;
      }
      const canvas = document.createElement('canvas');
      canvas.width = video.videoWidth;
      canvas.height = video.videoHeight;
      if (!canvas.width || !canvas.height) throw new Error('No frame yet.');
      canvas.getContext('2d').drawImage(video, 0, 0);
      const blob = await within(new Promise(resolve => canvas.toBlob(resolve, 'image/jpeg', 0.92)));
      if (blob === late) return null;
      if (!blob) throw new Error('No frame.');
      return { data: await base64(blob), type: 'image/jpeg' };
    } catch {
      const visible = () => document.visibilityState === 'visible' && alive();
      if (!visible()) return null;
      document.documentElement.dataset.neoankiCapturing = 'tab';
      try {
        await within(frames(), timing.slack / 8);
        if (!visible()) return null;
        const rect = video.getBoundingClientRect();
        const scale = devicePixelRatio || 1;
        const shot = await within(send('CaptureTab', {}));
        if (shot === late || !shot || !visible()) return null;
        return { data: shot.split(',')[1], type: 'image/jpeg',
          crop: [rect.left, rect.top, rect.width, rect.height].map(value => Math.max(0, value * scale)) };
      } catch { return null; } finally { if (alive()) document.documentElement.dataset.neoankiCapturing = 'video'; }
    }
  }

  // One pass over the phrase's sentence (`model.captureWindow`: the phrase itself without one, or
  // when the sentence is too long to record): plays it from its playback start, records its
  // audio, and grabs the frame halfway through its text, then puts the player back as it was.
  // Either part may be missing when the page doesn't allow it; `problem` says why. The capture belongs to the
  // phrase's video in this player element: Stop, navigation, a replaced element, or an ad end it
  // with nothing kept, and every wait ends at one deadline.
  async function capture(picked) {
    const owner = state, session = owner?.session, video = videoOf();
    if (!owner || !video) return { problem: GONE };
    // A phrase from the previous video is not recorded from this one.
    if (!session || session.video !== video || !picked?.videoId || picked.videoId !== session.videoId || picked.videoId !== videoIdOf()
      || adShowing()) return { problem: GONE };
    const alive = () => state === owner && owner.session === session && videoOf() === video && videoIdOf() === session.videoId && !adShowing();
    const saved = { time: video.currentTime, paused: video.paused, rate: video.playbackRate };
    const { begin, end, middle } = model.captureWindow(picked, video.duration, MAX_RECORDING);
    const deadline = Date.now() + (end - begin) * 1000 + timing.slack;
    const within = bounded(deadline);
    const gone = new Error(GONE);
    const check = () => { if (!alive()) throw gone; };
    owner.capturing = true;
    document.documentElement.dataset.neoankiCapturing = 'video';
    let recorder, screenshot = null, recorded = false, failure;
    const chunks = [];
    try {
      try {
        const tracks = video.captureStream().getAudioTracks();
        if (tracks.length && MediaRecorder.isTypeSupported('audio/webm;codecs=opus')) {
          recorder = new MediaRecorder(new MediaStream(tracks), { mimeType: 'audio/webm;codecs=opus' });
          recorder.addEventListener('dataavailable', event => { if (event.data.size) chunks.push(event.data); });
        }
      } catch { recorder = undefined; }
      pause(video);
      video.playbackRate = 1;
      const seeked = new Promise(resolve => video.addEventListener('seeked', resolve, { once: true }));
      seek(video, begin);
      // Without `seeked`, the video must be at the phrase: nothing is recorded from another moment.
      if (await within(seeked, timing.slack / 2) === late && (video.seeking || Math.abs(video.currentTime - begin) >= 0.25)) {
        throw new Error('The video did not move to the phrase.');
      }
      check();
      await within(frames(), timing.slack / 8);
      check();
      recorder?.start();
      if (await within(play(video)) === late) throw new Error('The video did not play.');
      check();
      if (!await until(() => video.currentTime >= middle || video.ended, deadline, alive)) { check(); throw new Error('The video stalled.'); }
      screenshot = await grab(video, { send: owner.send, within, alive });
      check();
      // A recording cut short by a stall, or whose end the recorder never confirmed, is dropped.
      recorded = await until(() => video.currentTime >= end || video.ended, deadline, alive);
      check();
      if (recorder?.state === 'recording') {
        const stopped = new Promise(resolve => recorder.addEventListener('stop', resolve, { once: true }));
        recorder.stop();
        if (await within(stopped) === late) recorded = false;
        check();
      }
    } catch (error) {
      failure = error;
    } finally {
      try { if (recorder?.state === 'recording') recorder.stop(); } catch { /* Already stopped. */ }
      // The player is put back only when it is still this video's: a replaced element or an ad is YouTube's.
      if (alive()) {
        pause(video);
        video.playbackRate = saved.rate;
        seek(video, saved.time);
        if (!saved.paused) void play(video).catch(() => {});
      }
      owner.capturing = false;
      if (!state?.capturing) delete document.documentElement.dataset.neoankiCapturing;
    }
    if (failure === gone || !alive()) return { problem: GONE };
    if (failure) screenshot = null;
    const audio = recorded && !failure && chunks.length ? { data: await base64(new Blob(chunks, { type: 'audio/webm' })), type: 'audio/webm' } : null;
    const media = { ...(screenshot ? { screenshot } : {}), ...(audio ? { audio } : {}) };
    const problem = model.captureProblem(screenshot, audio);
    if (problem) media.problem = problem;
    return media;
  }

  globalThis.NeoAnkiVideo = { start, stop, root, phrase, hold, release, capture, transcript, _test: { timing } };
})();
