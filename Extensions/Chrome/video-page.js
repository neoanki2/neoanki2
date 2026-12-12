(() => {
  if (globalThis.NeoAnkiVideo) return;

  // Video sentence mining on YouTube: the subtitle line Reading Mode reads. NeoAnki2 picks the
  // caption track and plans the phrases (POST /v1/reading/transcripts, through the worker); this
  // script only shows the phrase being said, moves between phrases, and, when a sentence is
  // mined, records the phrase's audio and grabs a frame for the app to convert. Reading Mode
  // (reading-page.js) underlines the line and opens the word panel on it like any page text.
  const model = globalThis.NeoAnkiReadingModel;
  // The app keeps recordings of at most 30 s; a phrase is at most 7 s unless one caption is longer.
  const MAX_RECORDING = 28;
  const TICK = 100;

  let state;

  const youtubeHost = () => ['youtube.com', 'www.youtube.com', 'm.youtube.com'].includes(location.hostname);
  const videoIdOf = () => {
    if (!youtubeHost()) return null;
    if (location.pathname === '/watch') return new URLSearchParams(location.search).get('v');
    const shorts = location.pathname.match(/^\/shorts\/([\w-]+)/);
    return shorts ? shorts[1] : null;
  };
  const playerOf = () => document.getElementById('movie_player');
  const videoOf = () => playerOf()?.querySelector('video.html5-main-video') || playerOf()?.querySelector('video');
  const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
  const frames = () => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
  async function until(condition, timeout) {
    for (const end = Date.now() + timeout; !condition() && Date.now() < end;) await delay(40);
  }

  function element(tag, parent, attributes = {}, text = '') {
    const value = document.createElement(tag);
    for (const [key, attribute] of Object.entries(attributes)) value.setAttribute(key, attribute);
    if (text) value.textContent = text;
    parent?.append(value);
    return value;
  }

  // The overlay: the subtitle line, which is Reading Mode's text, and the controls beside it.
  // Clicks stay with the overlay, so reading the line never pauses or plays the video.
  function build(mode) {
    const overlay = element('div', null, { 'data-neoanki-video': '' });
    const line = element('div', overlay, { 'data-neoanki-subtitle': '', lang: mode.language, dir: 'auto' });
    const controls = element('div', overlay, { 'data-neoanki-ui': '', role: 'toolbar', 'aria-label': 'Subtitles' });
    const control = (label, text, action) => {
      const button = element('button', controls, { type: 'button', 'aria-label': label, title: label }, text);
      button.addEventListener('click', action);
      return button;
    };
    control('Previous phrase', '‹', () => go(-1));
    control('Replay phrase', '↺', () => go(0));
    control('Next phrase', '›', () => go(1));
    const status = element('span', controls, { role: 'status' });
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
  }

  function say(message) {
    if (state.status.textContent !== message) state.status.textContent = message;
  }

  async function load(videoId) {
    state.videoId = videoId;
    state.phrases = [];
    state.index = -1;
    state.chosen = -1;
    show(null);
    say('Loading subtitles…');
    const requested = ++state.request;
    try {
      const transcript = await state.send('Captions', {});
      if (requested !== state.request) return;
      if (transcript.videoId && transcript.videoId !== videoId) { state.videoId = null; return; }
      state.phrases = transcript.phrases || [];
      state.title = transcript.title || document.title;
      say('');
    } catch (error) {
      if (requested !== state.request) return;
      say(error.message);
      // The player may not have its data yet: ask again later for the same video.
      if (error.status === 503) setTimeout(() => { if (state?.videoId === videoId && !state.phrases.length) state.videoId = null; }, 3000);
    }
  }

  // Follows the player: in-site navigation, a replaced video element, ads, and the phrase being said.
  function tick() {
    if (!state || state.capturing) return;
    const videoId = videoIdOf();
    const player = playerOf();
    if (!videoId || !player) { show(null); return; }
    if (state.overlay.parentElement !== player) player.append(state.overlay);
    // During an ad the player's captions are the ad's: the video's are loaded once it ends.
    if (player.classList.contains('ad-showing')) { show(null); return; }
    if (videoId !== state.videoId) { void load(videoId); return; }
    const video = videoOf();
    if (!video) { show(null); return; }
    if (state.held) return;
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
    state.held = false;
    state.resume = false;
    state.chosen = next;
    video.currentTime = state.phrases[next].playbackStart;
    void video.play().catch(() => {});
  }

  function start({ mode, send }) {
    if (state || !youtubeHost()) return false;
    const { overlay, line, status } = build(mode);
    state = { mode, send, overlay, line, status, videoId: null, phrases: [], index: -1, chosen: -1, request: 0, shown: undefined,
      held: false, resume: false, capturing: false };
    document.documentElement.dataset.neoankiVideoPage = '';
    line.hidden = true;
    state.timer = setInterval(tick, TICK);
    tick();
    return true;
  }

  function stop() {
    if (!state) return;
    clearInterval(state.timer);
    state.request++;
    state.overlay.remove();
    delete document.documentElement.dataset.neoankiVideoPage;
    state = undefined;
  }

  // The subtitle line, while a video page is open: Reading Mode's root.
  const root = () => (state && videoIdOf() ? state.line : null);

  // The phrase on screen, with the video it belongs to, when the word panel opens on it.
  function phrase() {
    if (!state || state.index < 0 || state.shown !== state.phrases[state.index]) return null;
    return { ...state.phrases[state.index], videoId: state.videoId, title: state.title };
  }

  // The panel pauses the video while it is open and resumes it when it closes.
  function hold() {
    const video = videoOf();
    if (!state || state.held || !video) return;
    state.held = true;
    state.resume = !video.paused;
    video.pause();
  }

  function release() {
    if (!state?.held) return;
    state.held = false;
    if (state.resume) void videoOf()?.play().catch(() => {});
    state.resume = false;
  }

  // Where a mined phrase came from: the video's canonical link and the second its text starts.
  function source(picked) {
    return {
      title: String(picked.title || document.title).slice(0, 1000) || undefined,
      url: `https://www.youtube.com/watch?v=${encodeURIComponent(picked.videoId)}`,
      excerpt: picked.text.slice(0, 10000),
      locator: { kind: 'timestamp', seconds: Math.max(0, Math.floor(picked.start)) },
    };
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
  // the app from a capture of the tab (`crop`, in the capture's pixels).
  async function grab(video) {
    try {
      const canvas = document.createElement('canvas');
      canvas.width = video.videoWidth;
      canvas.height = video.videoHeight;
      if (!canvas.width || !canvas.height) throw new Error('No frame yet.');
      canvas.getContext('2d').drawImage(video, 0, 0);
      const blob = await new Promise(resolve => canvas.toBlob(resolve, 'image/jpeg', 0.92));
      if (!blob) throw new Error('No frame.');
      return { data: await base64(blob), type: 'image/jpeg' };
    } catch {
      document.documentElement.dataset.neoankiCapturing = 'tab';
      try {
        await frames();
        const rect = video.getBoundingClientRect();
        const scale = devicePixelRatio || 1;
        const shot = await state.send('CaptureTab', {});
        if (!shot) return null;
        return { data: shot.split(',')[1], type: 'image/jpeg',
          crop: [rect.left, rect.top, rect.width, rect.height].map(value => Math.max(0, value * scale)) };
      } catch { return null; } finally { document.documentElement.dataset.neoankiCapturing = 'video'; }
    }
  }

  // One pass over the phrase: plays it from its playback start, records its audio, and grabs the
  // frame halfway through its text, then puts the player back as it was. Either part may be
  // missing when the page doesn't allow it; `problem` says why.
  async function capture(picked) {
    const video = videoOf();
    if (!state || !video) return { problem: 'Saved without screenshot and audio: the video is no longer on the page.' };
    const saved = { time: video.currentTime, paused: video.paused, rate: video.playbackRate };
    const begin = Math.max(0, picked.playbackStart);
    const end = Math.min(picked.playbackEnd, begin + MAX_RECORDING, Number.isFinite(video.duration) ? video.duration : Infinity);
    const middle = Math.min(end, Math.max(begin, (picked.start + picked.end) / 2));
    state.capturing = true;
    document.documentElement.dataset.neoankiCapturing = 'video';
    let recorder, screenshot = null;
    const chunks = [];
    try {
      try {
        const tracks = video.captureStream().getAudioTracks();
        if (tracks.length && MediaRecorder.isTypeSupported('audio/webm;codecs=opus')) {
          recorder = new MediaRecorder(new MediaStream(tracks), { mimeType: 'audio/webm;codecs=opus' });
          recorder.addEventListener('dataavailable', event => { if (event.data.size) chunks.push(event.data); });
        }
      } catch { recorder = undefined; }
      video.pause();
      video.playbackRate = 1;
      const seeked = new Promise(resolve => video.addEventListener('seeked', resolve, { once: true }));
      video.currentTime = begin;
      await Promise.race([seeked, delay(5000)]);
      await frames();
      recorder?.start();
      await video.play();
      await until(() => video.currentTime >= middle || video.ended, (middle - begin) * 1000 + 5000);
      screenshot = await grab(video);
      await until(() => video.currentTime >= end || video.ended, (end - video.currentTime) * 1000 + 5000);
      if (recorder?.state === 'recording') {
        const stopped = new Promise(resolve => recorder.addEventListener('stop', resolve, { once: true }));
        recorder.stop();
        await stopped;
      }
    } catch {
      if (recorder?.state === 'recording') recorder.stop();
    } finally {
      video.pause();
      video.playbackRate = saved.rate;
      video.currentTime = saved.time;
      if (!saved.paused) void video.play().catch(() => {});
      delete document.documentElement.dataset.neoankiCapturing;
      state.capturing = false;
    }
    const audio = chunks.length ? { data: await base64(new Blob(chunks, { type: 'audio/webm' })), type: 'audio/webm' } : null;
    const media = { ...(screenshot ? { screenshot } : {}), ...(audio ? { audio } : {}) };
    if (!screenshot || !audio) {
      media.problem = screenshot || audio
        ? `Saved without ${screenshot ? 'audio' : 'a screenshot'}: this video doesn't allow it.`
        : 'Saved without screenshot and audio: this video doesn\'t allow capture.';
    }
    return media;
  }

  globalThis.NeoAnkiVideo = { start, stop, root, phrase, hold, release, source, capture };
})();
