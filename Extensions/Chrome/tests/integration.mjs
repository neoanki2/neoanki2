// A smoke test of the companion in a real headless Chromium against the local
// neoanki-chrome-fixture API: what only a browser can show. Loading the MV3 extension, pairing
// from its chrome-extension:// origin, the toolbar grant and script injection, CSS Custom
// Highlights, the closed-shadow-root panel, and the YouTube player integration. The rules behind
// them (the worker's routing, the popup, the panel, Mine sentence, Mark the rest, captions, page
// text offsets) are unit-tested in tests/*.test.js.
import assert from 'node:assert/strict';
import { spawn, execFileSync } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, mkdir, readFile, rm } from 'node:fs/promises';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright';

const extensionPath = fileURLToPath(new URL('..', import.meta.url));
const repo = path.resolve(extensionPath, '../..');
const results = path.join(extensionPath, 'test-results');
await mkdir(results, { recursive: true });
// The unit-test gate passes its app build directory and flags, so the fixture links from the
// products those tests just compiled instead of rebuilding the package in the default .build.
const scratch = process.env.NEOANKI_CHROME_FIXTURE_SCRATCH_PATH;
const buildFlags = scratch ? ['--scratch-path', scratch, '--disable-index-store'] : [];
execFileSync('swift', ['build', ...buildFlags, '--product', 'neoanki-chrome-fixture'], { cwd: repo, stdio: 'inherit' });
const bin = execFileSync('swift', ['build', ...buildFlags, '--show-bin-path'], { cwd: repo, encoding: 'utf8' }).trim();
const temporary = await mkdtemp(path.join(os.tmpdir(), 'neoanki-chrome-'));
const root = path.join(temporary, 'neoanki-chrome-api');
await mkdir(root);
// The fixture binds a free port itself (port 0) and reports it, so a parallel test run cannot take
// the port between choosing and binding it.
let port, base;
let fixture, context, sourceServer;
const failures = [];
try {
  fixture = spawn(path.join(bin, 'neoanki-chrome-fixture'), ['--test-fixture', '0', root], { stdio: ['pipe', 'pipe', 'pipe'] });
  let output = '', errors = '';
  fixture.stderr.on('data', bytes => { errors += bytes.toString(); });
  port = await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`Fixture did not become ready. ${errors}`)), 30000);
    fixture.once('exit', (code, signal) => { clearTimeout(timer); reject(new Error(`Fixture exited (${signal ?? code}). ${errors}`)); });
    fixture.stdout.on('data', bytes => {
      output += bytes.toString();
      const ready = /CHROME_FIXTURE_READY port=(\d+)/.exec(output);
      if (ready) { clearTimeout(timer); resolve(Number(ready[1])); }
    });
  });
  base = `http://127.0.0.1:${port}`;
  sourceServer = http.createServer((request, response) => {
    response.setHeader('Content-Type', 'text/html; charset=utf-8');
    response.end('<!doctype html><html lang="en"><title>Vocabulary reading</title><p id="word">serendipity</p>'
      + '<p id="contextual">The novel revealed a <em>subtlety</em> she had missed.</p></html>');
  });
  sourceServer.listen(0, '127.0.0.1'); await once(sourceServer, 'listening');
  const sourceURL = `http://127.0.0.1:${sourceServer.address().port}/novel`;
  context = await chromium.launchPersistentContext(path.join(temporary, 'profile'), {
    channel: 'chromium', headless: true,
    args: [`--disable-extensions-except=${extensionPath}`, `--load-extension=${extensionPath}`, '--enable-unsafe-extension-debugging',
      // The video fixture plays when a sentence is mined, as a click on Save would allow.
      '--autoplay-policy=no-user-gesture-required'],
  });
  context.setDefaultTimeout(10000);
  // Fail closed: even a bad settings default must never contact the user's local API.
  await context.route('http://127.0.0.1/**', async route => {
    const requestOrigin = new URL(route.request().url()).origin;
    if (requestOrigin !== base && requestOrigin !== new URL(sourceURL).origin) {
      failures.push(`Blocked unexpected loopback destination: ${requestOrigin}`);
      await route.abort('blockedbyclient');
    } else await route.continue();
  });
  context.on('response', async response => {
    if (response.url().startsWith(base + '/v1/') && response.status() >= 400) {
      const problem = await response.json().catch(() => ({}));
      failures.push(`API problem: ${response.request().method()} ${new URL(response.url()).pathname} ${response.status()} ${problem.code} ${problem.detail}`);
    }
  });
  context.on('page', page => page.on('pageerror', error => failures.push(error.message)));

  // The unmodified extension loads, and pairing binds its real chrome-extension:// origin.
  const browserCDP = await context.browser().newBrowserCDPSession();
  await browserCDP.send('Target.setDiscoverTargets', { discover: true, filter: [{}] });
  const extension = (await browserCDP.send('Extensions.getExtensions')).extensions.find(value => value.name === 'NeoAnki2 Companion');
  assert.ok(extension, 'The unpacked extension loads in a real headless Chromium profile.');
  const origin = `chrome-extension://${extension.id}`;
  const settings = await context.newPage();
  await settings.goto(origin + '/settings.html');
  await settings.locator('#port').fill(String(port));
  await settings.locator('#connect').click();
  await settings.locator('#status').filter({ hasText: 'Connected.' }).waitFor();
  const apiCall = (apiPath, options) => settings.evaluate(async ({ apiPath, options }) => {
    const { makeAPI } = await import('./core.js');
    const { readState } = await import('./storage.js');
    return makeAPI((await readState()).config)(apiPath, options);
  }, { apiPath, options });
  const grant = await apiCall('/v1/clients/current');
  assert.equal(grant.origin, origin, 'Pairing binds the actual extension origin.');
  assert.deepEqual(grant.scopes.sort(), ['items.write', 'known-words.read', 'known-words.write', 'library.read', 'media.write', 'vocabulary.read']);
  console.log('PASS: the extension loads and pairs from its own origin');

  // The toolbar action grants the companion the tab (activeTab). Playwright can't expose an action
  // popup as a Page, so the same popup document is then driven in a 320-wide tab whose
  // `chrome.tabs.query` answers with the granted tab.
  async function grantTab(page, url) {
    await page.bringToFront();
    const { targetInfos } = await browserCDP.send('Target.getTargets', { filter: [{ type: 'tab' }] });
    const target = targetInfos.find(value => value.url === url);
    assert.ok(target, `Tab target for ${url}`);
    const opened = new Promise((resolve, reject) => {
      const timer = setTimeout(() => { cleanup(); reject(new Error('The toolbar action did not open its popup.')); }, 10000);
      const changed = ({ targetInfo: info }) => {
        if (info.type === 'page' && info.url === origin + '/popup.html') { cleanup(); resolve(info); }
      };
      function cleanup() {
        clearTimeout(timer);
        browserCDP.off('Target.targetCreated', changed);
        browserCDP.off('Target.targetInfoChanged', changed);
      }
      browserCDP.on('Target.targetCreated', changed);
      browserCDP.on('Target.targetInfoChanged', changed);
    });
    await browserCDP.send('Extensions.triggerAction', { id: extension.id, targetId: target.targetId });
    await browserCDP.send('Target.closeTarget', { targetId: (await opened).targetId });
    const tabId = await settings.evaluate(async url => (await chrome.tabs.query({ url }))[0]?.id, url);
    assert.ok(Number.isInteger(tabId), 'The granted tab is visible to the extension.');
    const popup = await context.newPage();
    await popup.addInitScript(id => {
      const query = chrome.tabs.query.bind(chrome.tabs);
      chrome.tabs.query = async info => info?.active ? [await chrome.tabs.get(id)] : query(info);
    }, tabId);
    await popup.setViewportSize({ width: 320, height: 460 });
    await popup.goto(origin + '/popup.html');
    return popup;
  }
  // The panel lives in a closed shadow root: it is reached through the accessibility tree.
  const accessible = cdp => async (role, name) => {
    for (const end = Date.now() + 10000; Date.now() < end;) {
      const { nodes } = await cdp.send('Accessibility.getFullAXTree');
      const found = nodes.find(node => node.role?.value === role && node.name?.value === name
        && !node.properties?.some(property => property.name === 'disabled' && property.value?.value));
      if (found?.backendDOMNodeId) return found.backendDOMNodeId;
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    throw new Error(`${role}: ${name}`);
  };
  const tapper = (cdp, page, find) => async (role, name) => {
    await cdp.send('DOM.focus', { backendNodeId: await find(role, name) });
    await page.keyboard.press('Enter');
  };
  const underlined = (page, word, names = ['neoanki-new', 'neoanki-cards'], expected = true) => page.waitForFunction(
    ({ word, names, expected }) => names.some(name => Array.from(CSS.highlights.get(name) || [], String).includes(word)) === expected,
    { word, names, expected });
  const items = async () => (await apiCall('/v1/items?limit=200')).data;

  // (a) A web page: the popup starts Reading Mode, the app's words are underlined, the panel
  // judges a word and mines a sentence, and Stop leaves nothing behind.
  const source = await context.newPage();
  await source.goto(sourceURL);
  const reading = await grantTab(source, sourceURL);
  await reading.locator('#reading-toggle:not(:disabled)').waitFor();
  assert.deepEqual([await reading.locator('#pair-learning').textContent(), await reading.locator('#pair-meaning').textContent()],
    ['English', 'English'], 'The page\'s language picks the learner\'s pair.');
  await reading.screenshot({ path: path.join(results, 'popup.png') });
  await reading.locator('#reading-toggle').click();
  await reading.locator('#status.on').filter({ hasText: 'On in this tab' }).waitFor();
  await underlined(source, 'serendipity', ['neoanki-new']);
  await underlined(source, 'subtlety', ['neoanki-new']);
  const sourceCDP = await context.newCDPSession(source);
  const find = accessible(sourceCDP), tap = tapper(sourceCDP, source, find);
  await source.locator('#word').click({ position: { x: 14, y: 10 } });
  await find('button', 'Mine sentence');
  await source.screenshot({ path: path.join(results, 'word-panel.png') });
  await tap('button', 'I know this');
  await underlined(source, 'serendipity', undefined, false);
  await find('StaticText', 'serendipity marked as known.');
  const known = (await apiCall('/v1/known-words?language=en')).data;
  assert.equal(known.find(row => row.term.expression === 'serendipity')?.judgment, 'known', 'I know this is saved in the app.');

  await source.keyboard.press('Escape');
  await source.locator('#contextual em').click();
  await tap('button', 'Mine sentence');
  await find('StaticText', 'Cloze preview: The novel revealed a […] she had missed.');
  await sourceCDP.send('DOM.focus', { backendNodeId: await find('textbox', 'Meaning') });
  await source.keyboard.type('a fine distinction');
  await tap('button', 'Save cards');
  await find('StaticText', 'Sentence mined: its cards are in NeoAnki2.');
  await underlined(source, 'subtlety', ['neoanki-cards']);
  const mined = (await items()).filter(item => item.cardIds.length === 2);
  assert.equal(mined.length, 1, 'One card set: a meaning card and a Cloze card.');
  assert.equal(mined[0].source?.url, sourceURL, 'The card set keeps its page as its source.');
  assert.deepEqual([mined[0].source?.locator?.kind, mined[0].source?.locator?.exact], ['textQuote', 'The novel revealed a subtlety she had missed.']);

  await reading.locator('#reading-toggle').filter({ hasText: 'Stop reading' }).click();
  await reading.locator('#status').filter({ hasText: 'Reading Mode is off.' }).waitFor();
  await source.waitForFunction(() => !CSS.highlights.has('neoanki-new') && !CSS.highlights.has('neoanki-cards')
    && !document.querySelector('[data-neoanki-host]'));
  await reading.close();
  console.log('PASS: Reading Mode on a page: underlines, I know this, Mine sentence with its source, and Stop');

  // (b) A YouTube watch page, routed to a fixture: a player stub whose getPlayerResponse() lists a
  // caption track, its captions, and a short video with sound from the same origin, so the page
  // may record it and read its frames. The second sentence runs over two captions, too many words
  // for one phrase: the line shows them one after the other, and the card takes the whole sentence.
  const lecture = await readFile(new URL('./fixtures/lecture.webm', import.meta.url));
  const sentence = 'Serendipity changed everything for her that summer by the sea, and so she made new plans with the friends she met.';
  const captions = JSON.stringify({ events: [[0.5, 3, 'Then she left the bank.'],
    [3.5, 5.5, 'Serendipity changed everything for her that summer by the sea, and so'], [5.5, 7.5, 'she made new plans with the friends she met.']]
    .map(([start, end, text]) => ({ tStartMs: start * 1000, dDurationMs: (end - start) * 1000, segs: [{ utf8: text }] })) });
  const watchPage = `<!doctype html><html lang="en"><title>Lecture - YouTube</title><body><main>
    <div id="movie_player" class="html5-video-player" style="position:relative;width:768px;height:432px;background:#000">
      <video class="html5-main-video" src="/fixture/lecture.webm" style="width:768px;height:432px"></video></div></main>
    <script>
      document.getElementById('movie_player').getPlayerResponse = () => ({
        videoDetails: { videoId: 'fixture', title: 'A lecture on luck', isLive: false },
        captions: { playerCaptionsTracklistRenderer: { captionTracks: [
          { baseUrl: '/api/timedtext?v=fixture&lang=en', languageCode: 'en', name: { simpleText: 'English' } }] } } });
      // YouTube's shortcuts, which listen on the document: space plays or pauses, m mutes.
      document.addEventListener('keydown', event => {
        const video = document.querySelector('video');
        if (event.key === ' ') { event.preventDefault(); if (video.paused) video.play(); else video.pause(); }
        if (event.key === 'm') video.muted = !video.muted;
      });
    </script></body></html>`;
  await context.route('https://www.youtube.com/**', async route => {
    const url = new URL(route.request().url());
    if (url.pathname === '/watch') return route.fulfill({ contentType: 'text/html; charset=utf-8', body: watchPage });
    if (url.pathname === '/api/timedtext') return route.fulfill({ contentType: 'application/json', body: captions });
    if (url.pathname === '/fixture/lecture.webm') {
      // Byte ranges, as a video server answers them: Chromium seeks only in media served this way.
      const range = /bytes=(\d+)-(\d*)/.exec(route.request().headers().range || '');
      const from = range ? Number(range[1]) : 0, to = range?.[2] ? Number(range[2]) : lecture.length - 1;
      return route.fulfill({ status: range ? 206 : 200, body: lecture.subarray(from, to + 1), headers: {
        'Content-Type': 'video/webm', 'Accept-Ranges': 'bytes', 'Content-Length': String(to - from + 1),
        ...(range ? { 'Content-Range': `bytes ${from}-${to}/${lecture.length}` } : {}) } });
    }
    return route.fulfill({ status: 404, body: '' });
  });
  const watch = await context.newPage();
  await watch.setViewportSize({ width: 1000, height: 700 });
  const watchURL = 'https://www.youtube.com/watch?v=fixture';
  await watch.goto(watchURL);
  await watch.waitForFunction(() => document.querySelector('video').readyState >= 1);
  const videoPopup = await grantTab(watch, watchURL);
  await videoPopup.locator('#reading-toggle:not(:disabled)').click();
  await videoPopup.locator('#status.on').waitFor();
  await watch.locator('video').evaluate(video => new Promise((resolve, reject) => {
    setTimeout(() => reject(new Error('The video did not seek.')), 5000);
    video.addEventListener('seeked', resolve, { once: true });
    video.currentTime = 4.2;
  }));
  const subtitle = watch.locator('[data-neoanki-subtitle]');
  await subtitle.filter({ hasText: 'Serendipity changed everything' }).waitFor();
  await watch.locator('video').evaluate(video => new Promise(resolve => {
    video.addEventListener('seeked', resolve, { once: true });
    video.currentTime = 6;
  }));
  await subtitle.filter({ hasText: 'she made new plans with the friends she met.' }).waitFor();
  // "plans", on the sentence's second phrase, is still to learn.
  await underlined(watch, 'plans', ['neoanki-new']);
  const wordPoint = await subtitle.evaluate(line => {
    const range = document.createRange(), start = line.firstChild.data.indexOf('plans');
    range.setStart(line.firstChild, start); range.setEnd(line.firstChild, start + 'plans'.length);
    const rect = range.getBoundingClientRect();
    return { x: rect.left + rect.width / 2, y: rect.top + rect.height / 2 };
  });
  assert.ok(await watch.evaluate(() => 'neoankiVideoPage' in document.documentElement.dataset),
    'YouTube\'s own captions are hidden once Reading Mode\'s subtitles are ready.');
  // Lookahead: the next cue is underlined as it appears, without waiting for its own analysis.
  await watch.evaluate(() => {
    const line = document.querySelector('[data-neoanki-subtitle]');
    window.neoankiFirstFrames = [];
    new MutationObserver(() => window.neoankiFirstFrames.push({ text: line.textContent,
      drawn: Array.from(CSS.highlights.get('neoanki-new') || []).some(range => line.contains(range.startContainer) && String(range) === 'plans') }))
      .observe(line, { childList: true, characterData: true, subtree: true });
  });
  await watch.locator('video').evaluate(video => new Promise(resolve => {
    video.addEventListener('seeked', resolve, { once: true });
    video.currentTime = 0.6;
  }));
  await subtitle.filter({ hasText: 'Then she left the bank.' }).waitFor();
  await watch.waitForTimeout(500);
  await watch.locator('video').evaluate(video => video.play());
  await subtitle.filter({ hasText: 'she made new plans' }).waitFor({ timeout: 10000 });
  await watch.locator('video').evaluate(video => video.pause());
  const firstFrame = (await watch.evaluate(() => window.neoankiFirstFrames)).find(frame => frame.text.includes('plans'));
  assert.ok(firstFrame?.drawn, 'A later cue is underlined on its first frame.');
  // Resting the pointer on an unfamiliar word pauses the video; moving away plays it again.
  // The fixture ends 2 s after this cue, and an ended video also reads as paused, so the hold
  // is observed as paused before the end, at a quarter speed that leaves 8 s of runway.
  const heldBeforeTheEnd = () => { const video = document.querySelector('video'); return video.paused && !video.ended; };
  await watch.locator('video').evaluate(video => new Promise(resolve => {
    video.addEventListener('seeked', resolve, { once: true });
    video.playbackRate = 0.25;
    video.currentTime = 6;
  }));
  await watch.locator('video').evaluate(video => video.play());
  // The pointer arrives over a drawn line: its cue shown, analyzed, and "plans" underlined.
  await subtitle.filter({ hasText: 'she made new plans' }).waitFor();
  await watch.waitForFunction(() => !document.querySelector('[data-neoanki-subtitle]')?.hasAttribute('data-neoanki-pending'));
  await underlined(watch, 'plans', ['neoanki-new']);
  await watch.mouse.move(wordPoint.x, wordPoint.y);
  await watch.waitForFunction(heldBeforeTheEnd, null, { timeout: 3000 });
  await watch.mouse.move(5, 5);
  await watch.waitForFunction(() => !document.querySelector('video').paused, null, { timeout: 3000 });
  await watch.locator('video').evaluate(video => new Promise(resolve => {
    video.addEventListener('seeked', resolve, { once: true });
    video.playbackRate = 1;
    video.currentTime = 6;
  }));
  await watch.mouse.click(wordPoint.x, wordPoint.y);
  await watch.waitForFunction(heldBeforeTheEnd, null, { timeout: 5000 });
  const watchCDP = await context.newCDPSession(watch);
  const watchFind = accessible(watchCDP), watchTap = tapper(watchCDP, watch, watchFind);
  await watchTap('button', 'Mine sentence');
  await watchFind('checkbox', 'Screenshot and audio');
  // The composer starts from the whole sentence, though its first half was the phrase before.
  await watchFind('StaticText', `Cloze preview: ${sentence.replace('plans', '[…]')}`);
  await watchCDP.send('DOM.focus', { backendNodeId: await watchFind('textbox', 'Meaning') });
  await watch.keyboard.press('ControlOrMeta+A');
  await watch.keyboard.type('a happy moment');
  // The card set is saved in the background: the app is held answering it, and the video plays on
  // once the phrase is recorded, well before the cards are saved.
  let releaseCreate, createAsked = false;
  const createHeld = new Promise(resolve => { releaseCreate = resolve; });
  await context.route(`${base}/v1/vocabulary-sets`, async route => { createAsked = true; await createHeld; await route.continue(); });
  await watchTap('button', 'Save cards');
  for (const end = Date.now() + 20000; !createAsked; await watch.waitForTimeout(50)) {
    if (Date.now() > end) throw new Error('The card set never reached the app.');
  }
  await watch.waitForFunction(() => !document.querySelector('video').paused, null, { timeout: 3000 });
  await watchFind('StaticText', 'Saving…');
  await watch.waitForTimeout(2000);
  const { nodes: whileSaving } = await watchCDP.send('Accessibility.getFullAXTree');
  assert.ok(!whileSaving.some(node => node.name?.value?.startsWith('Sentence mined')), 'Playback resumed before the cards were saved.');
  releaseCreate();
  await watchFind('StaticText', 'Sentence mined with its screenshot and audio: its cards are in NeoAnki2.');
  await context.unroute(`${base}/v1/vocabulary-sets`);
  await watch.screenshot({ path: path.join(results, 'video-mined.png') });
  const fromVideo = (await items()).find(item => item.source?.url === watchURL);
  assert.ok(fromVideo, 'The set\'s source is the video\'s canonical link.');
  // The sentence starts at 3.5 s, on the caption before the phrase the word was on (5.5 s).
  assert.deepEqual(fromVideo.source.locator, { kind: 'timestamp', seconds: 3 });
  assert.equal(fromVideo.source.excerpt, sentence, 'The source quotes the whole sentence.');
  assert.ok(JSON.stringify(fromVideo.fields).includes(JSON.stringify(sentence).slice(1, -1)), 'The card holds the whole sentence.');
  // Typing in the panel reaches the panel alone: the page's shortcuts neither took the spaces nor muted the video.
  assert.ok(JSON.stringify(fromVideo.fields).includes('a happy moment'), 'The typed meaning keeps its spaces.');
  assert.equal(await watch.locator('video').evaluate(video => video.muted), false, 'Typing m in the panel does not mute the video.');
  const media = fromVideo.fields.map(field => field.value).filter(value => value.type === 'media');
  assert.deepEqual(media.map(value => [value.kind, value.fileExtension]).sort(), [['audio', 'm4a'], ['image', 'jpg']]);
  const audio = await apiCall(`/v1/media/${media.find(value => value.kind === 'audio').sha256}/metadata`);
  assert.ok(audio.byteSize > 1000, 'The phrase\'s audio was recorded.');
  await videoPopup.locator('#reading-toggle').filter({ hasText: 'Stop reading' }).click();
  await videoPopup.locator('#status').filter({ hasText: 'Reading Mode is off.' }).waitFor();
  await watch.waitForFunction(() => !document.querySelector('[data-neoanki-video]'));
  console.log('PASS: YouTube: the subtitle line, lookahead underlines, hover pause, and a sentence over two phrases mined with its timestamp source, frame, and audio');

  assert.deepEqual(failures, [], 'No uncaught extension errors or rejected API requests.');
  console.log(`Screenshots: ${results}`);
} catch (error) {
  if (context) {
    for (const page of context.pages()) {
      if (page.url().startsWith('chrome-extension://')) {
        console.error('Extension status:', await page.locator('#status').textContent().catch(() => 'unavailable'));
      }
      await page.screenshot({ path: path.join(results, `failure-${context.pages().indexOf(page)}.png`) }).catch(() => {});
    }
  }
  if (failures.length) console.error('Failures:', failures);
  throw error;
} finally {
  if (context) await context.close();
  // A fixture that died from a signal has a null exitCode too, and its exit event is already past.
  if (fixture && fixture.exitCode === null && fixture.signalCode === null) {
    fixture.stdin.end();
    const deadline = setTimeout(() => fixture.kill('SIGTERM'), 3000);
    await once(fixture, 'exit'); clearTimeout(deadline);
  }
  if (sourceServer) await new Promise(resolve => sourceServer.close(resolve));
  await rm(temporary, { recursive: true, force: true });
}
