// Opt-in live canary: the unpacked companion in headless Chromium mines a sentence from a real
// YouTube video into a temporary NeoAnki2 library (the API fixture, with the corpus dictionaries),
// then checks everything the app stored. It needs the network and YouTube's goodwill, so it is
// never a CI or release gate.
//
//   LIVE_PROVIDER_TESTS=1 node tests/live-youtube.mjs [WATCH_URL] [--at SECONDS]
//
// Artifacts (screenshots, the stored frame and audio, report.json) go to test-results/live-youtube/.
import assert from 'node:assert/strict';
import { spawn, execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { once } from 'node:events';
import { mkdtemp, mkdir, readdir, readFile, rm, writeFile } from 'node:fs/promises';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright';

if (process.env.LIVE_PROVIDER_TESTS !== '1') {
  console.log('SKIP: set LIVE_PROVIDER_TESTS=1 to mine from a real YouTube video.');
  process.exit(0);
}
const argv = process.argv.slice(2);
const atIndex = argv.indexOf('--at');
const startAt = atIndex >= 0 ? Number(argv.splice(atIndex, 2)[1]) : 75;
// A TED talk with human English captions; any watch URL with English captions works.
const [firstURL = 'https://www.youtube.com/watch?v=iG9CE55wbtY'] = argv;
const videoId = url => new URL(url).searchParams.get('v');

const extensionPath = fileURLToPath(new URL('..', import.meta.url));
const repo = path.resolve(extensionPath, '../..');
const results = path.join(extensionPath, 'test-results', 'live-youtube');
await rm(results, { recursive: true, force: true });
await mkdir(results, { recursive: true });
execFileSync('swift', ['build', '--product', 'neoanki-chrome-fixture'], { cwd: repo, stdio: 'inherit' });
const bin = execFileSync('swift', ['build', '--show-bin-path'], { cwd: repo, encoding: 'utf8' }).trim();
const temporary = await mkdtemp(path.join(os.tmpdir(), 'neoanki-chrome-'));
const root = path.join(temporary, 'neoanki-chrome-api');
await mkdir(root);
const portProbe = net.createServer();
portProbe.listen(0, '127.0.0.1');
await once(portProbe, 'listening');
const port = portProbe.address().port;
await new Promise(resolve => portProbe.close(resolve));
const base = `http://127.0.0.1:${port}`;
const chromeMajor = /Chromium (\d+)/.exec(execFileSync(chromium.executablePath(), ['--version'], { encoding: 'utf8' }))?.[1] || '158';
const report = { video: firstURL, startAt, steps: [] };
const pass = (name, detail = {}) => { report.steps.push({ name, ...detail }); console.log(`PASS: ${name}`, Object.keys(detail).length ? JSON.stringify(detail) : ''); };
const failures = [];
let fixture, context;
try {
  fixture = spawn(path.join(bin, 'neoanki-chrome-fixture'),
    ['--test-fixture', String(port), root, '--corpus-packs', path.join(extensionPath, 'tests/corpus/packs')], { stdio: ['pipe', 'pipe', 'pipe'] });
  let output = '', errors = '';
  fixture.stderr.on('data', bytes => { errors += bytes.toString(); });
  await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`Fixture did not become ready. ${errors}`)), 60000);
    fixture.once('exit', code => { clearTimeout(timer); reject(new Error(`Fixture exited (${code}). ${errors}`)); });
    fixture.stdout.on('data', bytes => {
      output += bytes.toString();
      if (output.includes('CHROME_FIXTURE_READY')) { clearTimeout(timer); resolve(); }
    });
  });

  context = await chromium.launchPersistentContext(path.join(temporary, 'profile'), {
    channel: 'chromium', headless: true, viewport: { width: 1280, height: 800 },
    // YouTube serves an automated browser empty captions, even to its own player. Without the
    // automation markers this headless Chromium is served as a person's Chrome is.
    ignoreDefaultArgs: ['--enable-automation'],
    userAgent: `Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${chromeMajor}.0.0.0 Safari/537.36`,
    args: [`--disable-extensions-except=${extensionPath}`, `--load-extension=${extensionPath}`, '--enable-unsafe-extension-debugging',
      '--disable-blink-features=AutomationControlled',
      // A click on Save allows playback in a person's browser; headless has no such gesture.
      '--autoplay-policy=no-user-gesture-required'],
  });
  context.setDefaultTimeout(30000);
  // Fail closed: only the temporary library's API is reachable on loopback, never the user's app.
  await context.route('http://127.0.0.1/**', async route => {
    if (new URL(route.request().url()).origin !== base) {
      failures.push(`Blocked unexpected loopback destination: ${route.request().url()}`);
      await route.abort('blockedbyclient');
    } else await route.continue();
  });
  const transcripts = [];
  context.on('response', async response => {
    if (!response.url().startsWith(base + '/v1/')) return;
    const pathname = new URL(response.url()).pathname;
    if (response.status() >= 400) {
      const problem = await response.json().catch(() => ({}));
      console.error('API problem:', response.request().method(), pathname, response.status(), problem.code, problem.detail);
    }
    if (pathname === '/v1/reading/transcripts' && response.ok()) {
      transcripts.push({ request: response.request().postDataJSON(), response: await response.json() });
    }
  });
  context.on('page', page => page.on('pageerror', error => { if (page.url().startsWith('chrome-extension://')) failures.push(error.message); }));

  const browserCDP = await context.browser().newBrowserCDPSession();
  await browserCDP.send('Target.setDiscoverTargets', { discover: true, filter: [{}] });
  const extension = (await browserCDP.send('Extensions.getExtensions')).extensions.find(value => value.name === 'NeoAnki2 Companion');
  assert.ok(extension, 'The unpacked extension loads.');
  const origin = `chrome-extension://${extension.id}`;
  const settings = await context.newPage();
  await settings.goto(origin + '/settings.html');
  await settings.locator('#port').fill(String(port));
  await settings.locator('#connect').click();
  await settings.locator('#status').filter({ hasText: 'Connected.' }).waitFor();
  const api = (apiPath, options) => settings.evaluate(async ({ apiPath, options }) => {
    const { makeAPI } = await import('./core.js');
    const { readState } = await import('./storage.js');
    return makeAPI((await readState()).config)(apiPath, options);
  }, { apiPath, options });
  // The companion may add media but not read it back: the stored file is read from the
  // temporary library, and its name must be its SHA-256.
  const stored = async (sha256, extension) => {
    const found = (await readdir(root, { recursive: true })).find(name => path.basename(name) === `${sha256}.${extension}`);
    assert.ok(found, `The library stores ${sha256}.${extension}`);
    const bytes = await readFile(path.join(root, found));
    assert.equal(createHash('sha256').update(bytes).digest('hex'), sha256, 'The stored file is the one the item names.');
    return bytes;
  };
  const grant = await api('/v1/clients/current');
  assert.ok(grant.scopes.includes('media.write'), 'Pairing asks for media.write.');
  pass('paired the companion with a temporary NeoAnki2 library', { scopes: grant.scopes.sort() });

  // The real watch page, with whatever YouTube serves a fresh headless profile.
  const watch = await context.newPage();
  // Opened at the start time: headless YouTube streams only what its player asked for, so a jump
  // far outside the buffer never finishes, even through the player's own seekTo.
  const at = url => { const value = new URL(url); value.searchParams.set('t', `${startAt}s`); return value.href; };
  await watch.goto(at(firstURL), { waitUntil: 'domcontentloaded' });
  if (new URL(watch.url()).hostname.startsWith('consent.')) {
    await watch.getByRole('button', { name: /Reject all/i }).first().click();
    await watch.waitForURL(url => url.hostname === 'www.youtube.com');
    pass('declined YouTube\'s consent screen');
  }
  const video = watch.locator('#movie_player video.html5-main-video');
  await video.waitFor({ state: 'attached', timeout: 60000 });
  const adFree = () => watch.waitForFunction(() => !document.getElementById('movie_player')?.classList.contains('ad-showing'), null, { timeout: 120000 });
  await adFree();
  await watch.waitForFunction(() => document.querySelector('#movie_player video')?.readyState >= 2, null, { timeout: 60000 });
  const page = await watch.evaluate(() => ({ title: document.title, lang: document.documentElement.lang,
    tracks: (document.getElementById('movie_player').getPlayerResponse()?.captions?.playerCaptionsTracklistRenderer?.captionTracks || [])
      .filter(track => track.languageCode.startsWith('en')).map(track => `${track.languageCode}${track.kind ? ':' + track.kind : ''}`) }));
  pass('opened the real watch page', page);

  // The toolbar gesture grants the tab; the popup then starts Reading Mode with the page's pair.
  const { targetInfos } = await browserCDP.send('Target.getTargets', { filter: [{ type: 'tab' }] });
  // YouTube may rewrite the address (a playlist, a start time), so the tab is found by its page.
  const watchTarget = targetInfos.find(target => target.url === watch.url())
    || targetInfos.find(target => new URL(target.url).hostname === 'www.youtube.com');
  assert.ok(watchTarget, `The watch tab is a target: ${JSON.stringify(targetInfos.map(target => target.url))}`);
  await watch.bringToFront();
  const opened = new Promise((resolve, reject) => {
    setTimeout(() => reject(new Error('The toolbar action did not open its popup.')), 10000);
    const changed = ({ targetInfo: info }) => {
      if (info.type !== 'page' || info.url !== origin + '/popup.html') return;
      browserCDP.off('Target.targetCreated', changed); browserCDP.off('Target.targetInfoChanged', changed);
      resolve(info);
    };
    browserCDP.on('Target.targetCreated', changed); browserCDP.on('Target.targetInfoChanged', changed);
  });
  await browserCDP.send('Extensions.triggerAction', { id: extension.id, targetId: watchTarget.targetId });
  await browserCDP.send('Target.closeTarget', { targetId: (await opened).targetId });
  const watchTabId = await settings.evaluate(async () => (await chrome.tabs.query({ url: 'https://www.youtube.com/*' }))[0]?.id);
  // Playwright can't hold an action popup as a Page: the same popup document runs in a tab whose
  // `chrome.tabs.query` answers with the watch tab, as the popup would see it.
  const popup = await context.newPage();
  await popup.addInitScript(id => {
    const query = chrome.tabs.query.bind(chrome.tabs);
    chrome.tabs.query = async info => info?.active ? [await chrome.tabs.get(id)] : query(info);
  }, watchTabId);
  await popup.setViewportSize({ width: 320, height: 460 });
  await popup.goto(origin + '/popup.html');
  await popup.locator('#reading-toggle:not(:disabled)').waitFor();
  const pair = [await popup.locator('#pair-learning').textContent(), await popup.locator('#pair-meaning').textContent()];
  await popup.locator('#reading-toggle').click();
  await popup.locator('#status.on').waitFor();
  await popup.screenshot({ path: path.join(results, 'popup.png') });
  pass('started Reading Mode from the popup', { pair });

  // Captions: read from the player, planned into phrases by the app, drawn over the video.
  const subtitle = watch.locator('[data-neoanki-subtitle]');
  const status = watch.locator('[data-neoanki-ui] [role="status"]');
  await video.evaluate(element => element.play());
  await subtitle.filter({ hasText: /\S/ }).waitFor({ timeout: 60000 }).catch(async error => {
    console.error('Status line:', await status.textContent().catch(() => 'none'));
    throw error;
  });
  const transcript = transcripts.find(value => value.request.tracks.length);
  assert.ok(transcript, 'The companion sent the video\'s caption tracks to the app.');
  const phrases = transcript.response.phrases;
  await writeFile(path.join(results, 'transcript.json'), JSON.stringify(transcript, null, 1));
  assert.ok(phrases.length > 20, `The app planned the talk into phrases: ${phrases.length}`);
  pass('the app planned the captions into phrases', {
    sentTracks: transcript.request.tracks.map(track => `${track.language}:${track.kind}:${track.body.length}B`),
    chosen: transcript.response.track, phrases: phrases.length,
    longest: Math.max(...phrases.map(value => value.end - value.start)).toFixed(2) });
  // A line's phrase, by its text and the moment: lyrics and refrains repeat.
  const phraseFor = (text, time, list = phrases) => list.filter(value => value.text === text)
    .sort((left, right) => Math.abs(left.start - time) - Math.abs(right.start - time))[0];
  const shown = async () => {
    const [text, time] = [await subtitle.textContent(), await video.evaluate(element => element.currentTime)];
    return { text, time, phrase: phraseFor(text, time) };
  };
  {
    // Sampled through several phrases: the line is always the phrase being said, never the
    // next one while the one before is still being said (human captions' leads overlap it).
    const seen = new Set();
    for (let sample = 0; sample < 24; sample++) {
      const { text, time } = await watch.evaluate(() => ({ text: document.querySelector('[data-neoanki-subtitle]')?.textContent || '',
        time: document.querySelector('#movie_player video').currentTime }));
      if (text) {
        const phrase = phraseFor(text, time);
        assert.ok(phrase, `The line is one of the app's phrases: ${text}`);
        // The line redraws every 100 ms.
        const said = phrases.find(value => value !== phrase && value.start + 0.25 <= time && time < value.end);
        assert.ok(!said && time >= phrase.playbackStart - 0.25 && time <= phrase.end + 1.75,
          `The line matches the moment: ${JSON.stringify({ time, shown: phrase, said })}`);
        seen.add(text);
      }
      await new Promise(resolve => setTimeout(resolve, 350));
    }
    assert.ok(seen.size >= 2, `The line followed playback through phrases: ${[...seen].join(' | ')}`);
    const own = watch.locator('.ytp-caption-window-container');
    if (await own.count()) assert.equal(await own.isVisible(), false, 'YouTube\'s own captions give way to the line.');
    await watch.screenshot({ path: path.join(results, 'subtitle.png') });
    pass('the subtitle line follows playback', { lines: [...seen] });
  }

  // A word in the line is underlined; clicking it pauses the video and opens the word panel.
  await watch.waitForFunction(() => {
    const line = document.querySelector('[data-neoanki-subtitle]');
    return Array.from(CSS.highlights.get('neoanki-unassessed') || []).some(range => line?.contains(range.startContainer));
  }, null, { timeout: 30000 });
  const target = await watch.evaluate(() => {
    const line = document.querySelector('[data-neoanki-subtitle]');
    const ranges = Array.from(CSS.highlights.get('neoanki-unassessed') || []).filter(range => line.contains(range.startContainer));
    const range = ranges.find(value => /^\p{L}{5,}$/u.test(String(value))) || ranges[0];
    const rect = range.getBoundingClientRect();
    return { word: String(range), line: line.textContent, x: rect.left + rect.width / 2, y: rect.top + rect.height / 2 };
  });
  await watch.mouse.click(target.x, target.y);
  await watch.waitForFunction(() => document.querySelector('#movie_player video').paused);
  const cdp = await context.newCDPSession(watch);
  const element = async (role, name, timeout = 30000) => {
    const end = Date.now() + timeout;
    while (Date.now() < end) {
      const { nodes } = await cdp.send('Accessibility.getFullAXTree');
      const found = nodes.find(node => node.role?.value === role && (name instanceof RegExp ? name.test(node.name?.value || '') : node.name?.value === name)
        && !node.properties?.some(property => property.name === 'disabled' && property.value?.value));
      if (found?.backendDOMNodeId) return found;
      await new Promise(resolve => setTimeout(resolve, 200));
    }
    throw new Error(`${role}: ${name}`);
  };
  const tap = async (role, name) => {
    await cdp.send('DOM.focus', { backendNodeId: (await element(role, name)).backendDOMNodeId });
    await watch.keyboard.press('Enter');
  };
  const property = async (node, name) => {
    const { object: { objectId } } = await cdp.send('DOM.resolveNode', { backendNodeId: node.backendDOMNodeId });
    return (await cdp.send('Runtime.callFunctionOn', { objectId, returnByValue: true, functionDeclaration: `function () { return this.${name}; }` })).result.value;
  };
  await element('heading', target.word).catch(() => element('StaticText', target.word));
  await watch.screenshot({ path: path.join(results, 'word-panel.png') });
  // A word with several meanings asks for one before its sentence can be mined.
  let chosenMeaning = null;
  const meanings = await element('combobox', 'Meaning', 3000).catch(() => null);
  if (meanings) {
    const { object: { objectId } } = await cdp.send('DOM.resolveNode', { backendNodeId: meanings.backendDOMNodeId });
    chosenMeaning = (await cdp.send('Runtime.callFunctionOn', { objectId, returnByValue: true, functionDeclaration: `function () {
      const option = Array.from(this.options).find(value => value.value);
      this.value = option.value;
      this.dispatchEvent(new Event('input', { bubbles: true }));
      this.dispatchEvent(new Event('change', { bubbles: true }));
      return option.textContent;
    }` })).result.value;
  }
  await element('button', 'Mine sentence');
  pass('a subtitle word opens the word panel and pauses the video', { word: target.word, chosenMeaning });

  // Mine the sentence with its frame and audio.
  await tap('button', 'Mine sentence');
  const capture = await element('checkbox', 'Screenshot and audio');
  assert.equal(await property(capture, 'checked'), true, 'Screenshot and audio is on by default.');
  const meaning = await element('textbox', 'Meaning');
  const suggested = await property(meaning, 'value');
  // Typed over the suggestion: spaces and YouTube's shortcut letters (k, m, f, j, l, digits).
  const typed = `${suggested.trim() || 'said in the talk'}; kept for 5 more mins, look fine`;
  await cdp.send('DOM.focus', { backendNodeId: meaning.backendDOMNodeId });
  await watch.keyboard.press('ControlOrMeta+A');
  const playerBefore = await video.evaluate(element => ({ muted: element.muted, time: element.currentTime }));
  await watch.keyboard.type(typed);
  assert.equal(await property(meaning, 'value'), typed, 'The meaning is typed as written.');
  const playerAfter = await video.evaluate(element => ({ muted: element.muted, time: element.currentTime, full: Boolean(document.fullscreenElement) }));
  assert.ok(!playerAfter.muted && !playerAfter.full && Math.abs(playerAfter.time - playerBefore.time) < 0.5,
    `Typing leaves the player alone: ${JSON.stringify({ playerBefore, playerAfter })}`);
  const minedPhrase = (await shown()).phrase || phrases.find(value => value.text === target.line);
  const before = await video.evaluate(element => element.currentTime);
  await watch.screenshot({ path: path.join(results, 'composer.png') });
  await tap('button', 'Save cards');
  const notice = (await element('StaticText', /^(Sentence mined|Saved)/, 90000)).name.value;
  await watch.screenshot({ path: path.join(results, 'mined.png') });
  assert.equal(notice, 'Sentence mined with its screenshot and audio: its cards are in NeoAnki2.');
  const restored = await video.evaluate(element => ({ paused: element.paused, time: element.currentTime }));
  assert.ok(!restored.paused && restored.time >= before - 0.5 && restored.time < before + 5,
    `The player goes on from where the panel paused it: ${JSON.stringify({ before, ...restored })}`);
  pass('mined the sentence with its screenshot and audio', { notice, dictionaryMeaning: suggested || null, typed, before: before.toFixed(2), restored });

  // What NeoAnki2 stored: the set, its structured source, the frame, the audio, and the cards.
  const canonical = `https://www.youtube.com/watch?v=${videoId(firstURL)}`;
  const item = (await api('/v1/items?limit=200')).data.find(value => value.source?.url === canonical);
  assert.ok(item, 'The set\'s source is the video\'s canonical link.');
  assert.equal(item.source.locator.kind, 'timestamp');
  assert.equal(item.source.excerpt, minedPhrase.text, 'The source quotes the mined phrase.');
  assert.equal(item.source.locator.seconds, Math.floor(minedPhrase.start), 'The source points at the phrase.');
  assert.ok(page.title.startsWith(item.source.title), `The source has the video's title: ${item.source.title}`);
  const text = item.fields.map(field => field.value).filter(value => value.type !== 'media').map(value => JSON.stringify(value)).join(' ');
  assert.ok(text.includes(target.word), 'The set holds the mined word.');
  assert.ok(text.includes(JSON.stringify(typed).slice(1, -1)), 'The set holds the meaning as typed.');
  const media = item.fields.map(field => ({ name: field.name, ...field.value })).filter(value => value.type === 'media');
  assert.deepEqual(media.map(value => [value.kind, value.fileExtension]).sort(), [['audio', 'm4a'], ['image', 'jpg']]);
  pass('the set has a structured timestamp source', { source: item.source });

  const image = media.find(value => value.kind === 'image'), sound = media.find(value => value.kind === 'audio');
  const imagePath = path.join(results, 'screenshot.jpg'), audioPath = path.join(results, 'sentence.m4a');
  const imageBytes = await stored(image.sha256, 'jpg');
  await writeFile(imagePath, imageBytes);
  await writeFile(audioPath, await stored(sound.sha256, 'm4a'));
  const sips = execFileSync('sips', ['-g', 'pixelWidth', '-g', 'pixelHeight', '-g', 'format', imagePath], { encoding: 'utf8' });
  const [width, height] = ['pixelWidth', 'pixelHeight'].map(key => Number(new RegExp(`${key}: (\\d+)`).exec(sips)[1]));
  const videoSize = await video.evaluate(element => ({ width: element.videoWidth, height: element.videoHeight }));
  assert.match(sips, /format: jpeg/);
  assert.ok(Math.max(width, height) <= 1280 && width >= 320, `The frame is a bounded JPEG: ${width}×${height}`);
  assert.ok(Math.abs(width / height - videoSize.width / videoSize.height) < 0.05,
    `The frame is the video alone, not the page: ${width}×${height} for a ${videoSize.width}×${videoSize.height} video`);
  // A real picture, not a blank or black frame: the luminance varies across the image.
  const spread = await settings.evaluate(async base64 => {
    const bitmap = await createImageBitmap(new Blob([Uint8Array.from(atob(base64), c => c.charCodeAt(0))], { type: 'image/jpeg' }));
    const canvas = new OffscreenCanvas(160, 90), context = canvas.getContext('2d');
    context.drawImage(bitmap, 0, 0, 160, 90);
    const { data } = context.getImageData(0, 0, 160, 90);
    const values = [];
    for (let index = 0; index < data.length; index += 4) values.push(0.2126 * data[index] + 0.7152 * data[index + 1] + 0.0722 * data[index + 2]);
    const mean = values.reduce((sum, value) => sum + value, 0) / values.length;
    return { mean, deviation: Math.sqrt(values.reduce((sum, value) => sum + (value - mean) ** 2, 0) / values.length) };
  }, imageBytes.toString('base64'));
  assert.ok(spread.deviation > 12, `The frame shows a picture: ${JSON.stringify(spread)}`);
  pass('the screenshot is the video frame as a JPEG', { width, height, video: videoSize, luminance: spread, altText: image.altText ?? null });

  const afinfo = execFileSync('afinfo', [audioPath], { encoding: 'utf8' });
  assert.match(afinfo, /Data format:\s+1 ch,\s+\d+ Hz, aac/, 'The audio is mono AAC.');
  const duration = Number(/estimated duration: ([\d.]+)/.exec(afinfo)[1]);
  const window = minedPhrase.playbackEnd - minedPhrase.playbackStart;
  assert.ok(Math.abs(duration - window) < 0.75, `The audio covers the phrase: ${duration} s for a ${window.toFixed(2)} s window`);
  const wav = path.join(temporary, 'sentence.wav');
  execFileSync('afconvert', ['-f', 'WAVE', '-d', 'LEI16', audioPath, wav]);
  const pcm = await readFile(wav);
  const dataAt = pcm.indexOf('data') + 8;
  let sum = 0, peak = 0, count = 0, fullScale = 0;
  for (let offset = dataAt; offset + 1 < pcm.length; offset += 2) {
    const sample = pcm.readInt16LE(offset) / 32768;
    sum += sample * sample; peak = Math.max(peak, Math.abs(sample)); count++;
    if (Math.abs(sample) >= 0.999) fullScale++;
  }
  report.audioFullScaleSamples = { fullScale, count };
  const rms = 20 * Math.log10(Math.sqrt(sum / count));
  assert.ok(rms > -40 && peak > 0.05, `The audio has the speech, not silence: ${rms.toFixed(1)} dBFS RMS, peak ${peak.toFixed(3)}`);
  pass('the sentence audio is the phrase as AAC', { fullScale, samples: count, duration, window: Number(window.toFixed(2)), rmsDBFS: Number(rms.toFixed(1)), peak: Number(peak.toFixed(3)) });

  const cards = (await api(`/v1/cards?itemId=${item.id}`)).data;
  assert.equal(cards.length, 2, 'The set makes two cards.');
  const rendered = [];
  for (const card of cards) {
    const content = await api(`/v1/cards/${card.id}/content`);
    await writeFile(path.join(results, `card-${rendered.length + 1}.json`), JSON.stringify(content, null, 1));
    const kinds = content.components.filter(component => component.value?.media)
      .map(component => `${component.value.media._0.fileExtension}:${component.region}:${component.presentation.media}:${component.presentation.reveal}`);
    assert.ok(kinds.includes('jpg:media:default:always'), `Each card shows the frame: ${JSON.stringify(kinds)}`);
    assert.ok(kinds.some(kind => kind.startsWith('m4a:supporting:playOnTap:')), `Each card plays the audio on tap: ${JSON.stringify(kinds)}`);
    rendered.push({ layout: content.layout, format: content.promptFormat, media: kinds });
  }
  // The fill-in card keeps the audio for the answer, since hearing it would give the blank away.
  assert.deepEqual(rendered.map(card => card.media.find(kind => kind.startsWith('m4a')).split(':')[3]).sort(), ['always', 'hiddenUntilAnswer']);
  pass('both cards render the frame and the audio', { cards: rendered });

  // The source opens the video at the moment (the app adds t=…s to YouTube links).
  const moment = `${canonical}&t=${item.source.locator.seconds}s`;
  const opened2 = await context.newPage();
  await opened2.goto(moment, { waitUntil: 'domcontentloaded' });
  await opened2.waitForFunction(() => !document.getElementById('movie_player')?.classList.contains('ad-showing')
    && document.querySelector('#movie_player video')?.readyState >= 2, null, { timeout: 120000 });
  const momentTime = await opened2.locator('#movie_player video').evaluate(element => element.currentTime);
  assert.ok(momentTime >= item.source.locator.seconds - 1 && momentTime < item.source.locator.seconds + 10,
    `The link opens at the moment: ${momentTime}`);
  await opened2.close();
  pass('the source link opens the video at the mined moment', { link: moment, openedAt: Number(momentTime.toFixed(2)) });

  // In-site navigation, as a person clicks a related video: its captions load after any ad.
  await watch.bringToFront();
  await tap('button', /^(Close|Done)$/).catch(() => {});
  const sentBefore = transcripts.length;
  const related = watch.locator('ytd-watch-next-secondary-results-renderer a[href*="/watch?v="]').first();
  const nextId = new URL(await related.getAttribute('href'), 'https://www.youtube.com').searchParams.get('v');
  await related.click();
  await watch.waitForURL(url => url.searchParams.get('v') === nextId, { timeout: 30000 });
  await adFree();
  await watch.waitForFunction(() => document.querySelector('#movie_player video')?.readyState >= 2, null, { timeout: 60000 });
  const english = await watch.evaluate(() => (document.getElementById('movie_player').getPlayerResponse()?.captions
    ?.playerCaptionsTracklistRenderer?.captionTracks || []).some(track => track.languageCode.startsWith('en')));
  if (english) {
    // Just after the click YouTube's player still describes the last video; the page drops that
    // transcript and asks again, so the next video's is the first with other captions.
    const previousBody = transcript.request.tracks[0].body;
    const fresh = () => transcripts.slice(sentBefore).find(value => value.request.tracks[0]?.body !== previousBody);
    const deadline = Date.now() + 60000;
    while (Date.now() < deadline && !fresh()) await new Promise(resolve => setTimeout(resolve, 250));
    const next = fresh();
    assert.ok(next, `The next video's captions went to the app; the line says: ${await status.textContent()}`);
    await watch.waitForFunction(texts => {
      const line = document.querySelector('[data-neoanki-subtitle]')?.textContent;
      return line && texts.includes(line);
    }, next.response.phrases.map(value => value.text), { timeout: 60000 });
    await watch.screenshot({ path: path.join(results, 'second-video.png') });
    pass('in-site navigation shows the next video\'s subtitles', { video: nextId, staleDropped: transcripts.slice(sentBefore).indexOf(next), title: await watch.title(), phrases: next.response.phrases.length,
      tracks: next.request.tracks.map(track => `${track.language}:${track.kind}:${track.body.length}B`), line: await subtitle.textContent() });
  } else {
    await status.filter({ hasText: 'This video has no captions in English.' }).waitFor({ timeout: 30000 });
    pass('in-site navigation to a video without English captions says so', { video: nextId, title: await watch.title() });
  }

  await popup.locator('#reading-toggle').filter({ hasText: 'Stop reading' }).click();
  await watch.waitForFunction(() => !document.querySelector('[data-neoanki-video]'));
  assert.deepEqual(failures, [], 'No extension errors and no other loopback destinations.');
  pass('stopping Reading Mode removes the overlay; no extension errors');
} catch (error) {
  report.error = String(error?.stack || error);
  for (const page of context?.pages() || []) await page.screenshot({ path: path.join(results, `failure-${context.pages().indexOf(page)}.png`) }).catch(() => {});
  throw error;
} finally {
  await writeFile(path.join(results, 'report.json'), JSON.stringify(report, null, 2));
  console.log(`Artifacts: ${results}`);
  if (context) await context.close();
  if (fixture && fixture.exitCode === null) {
    fixture.stdin.end();
    const deadline = setTimeout(() => fixture.kill('SIGTERM'), 3000);
    await once(fixture, 'exit'); clearTimeout(deadline);
  }
  await rm(temporary, { recursive: true, force: true });
}
