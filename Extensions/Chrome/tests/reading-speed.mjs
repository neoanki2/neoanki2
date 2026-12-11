// Reading Mode speed on a long Japanese page, headless, against a release build of the fixture
// app with the reading corpus's real dictionaries (JMdict). Not part of CI; run it after changing
// how the page batches its analysis:
//   swift build -c release --product neoanki-chrome-fixture && node tests/reading-speed.mjs
// The page is about 150,000 characters: the corpus's Japanese paragraphs, cycled and numbered.
// Targets (reading-mode-speed-target): first underlines within 1 s, the screen in visible steps,
// the whole screen within 10 s, and no main-thread task over 250 ms.
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdir, mkdtemp, rm } from 'node:fs/promises';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright';
import { paragraphs, texts } from './corpus.mjs';

const extensionPath = fileURLToPath(new URL('..', import.meta.url));
const repo = path.resolve(extensionPath, '../..');
const bin = execFileSync('swift', ['build', '-c', 'release', '--show-bin-path'], { cwd: repo, encoding: 'utf8' }).trim();
const corpusPacks = path.join(extensionPath, 'tests/corpus/packs');
const blocks = [];
const source = texts('ja').flatMap(paragraphs);
for (let size = 0; size < 150000;) {
  const text = `（${blocks.length + 1}）${source[blocks.length % source.length]}`;
  blocks.push(text);
  size += text.length;
}
const characters = blocks.reduce((sum, text) => sum + text.length, 0);

const temporary = await mkdtemp(path.join(os.tmpdir(), 'neoanki-chrome-'));
const root = path.join(temporary, 'neoanki-chrome-api');
await mkdir(root);
const probe = net.createServer().listen(0, '127.0.0.1');
await once(probe, 'listening');
const port = probe.address().port;
await new Promise(resolve => probe.close(resolve));
let fixture, context, server;
try {
  fixture = spawn(path.join(bin, 'neoanki-chrome-fixture'), ['--test-fixture', String(port), root, '--corpus-packs', corpusPacks],
    { stdio: ['pipe', 'pipe', 'inherit'] });
  await new Promise((resolve, reject) => {
    fixture.once('exit', code => reject(new Error(`Fixture exited (${code}).`)));
    fixture.stdout.on('data', bytes => { if (bytes.toString().includes('CHROME_FIXTURE_READY')) resolve(); });
  });
  server = http.createServer((request, response) => {
    response.setHeader('Content-Type', 'text/html; charset=utf-8');
    response.end(`<!doctype html><html lang="ja"><title>長いページ</title><main>${blocks.map(text => `<p>${text}</p>`).join('')}</main></html>`);
  }).listen(0, '127.0.0.1');
  await once(server, 'listening');
  const pageURL = `http://127.0.0.1:${server.address().port}/long`;
  context = await chromium.launchPersistentContext(path.join(temporary, 'profile'), {
    channel: 'chromium', headless: true, viewport: { width: 1280, height: 800 },
    args: [`--disable-extensions-except=${extensionPath}`, `--load-extension=${extensionPath}`, '--enable-unsafe-extension-debugging'],
  });
  // Each analysis request: when it was sent and answered, its size, and its status.
  const requests = [];
  context.on('request', request => {
    if (!request.url().endsWith('/v1/reading/analysis')) return;
    const body = request.postDataJSON();
    requests.push({ request, sent: Date.now(), blocks: body.blocks.length,
      characters: body.blocks.reduce((sum, block) => sum + block.text.length, 0) });
  });
  const answered = async (request, failure) => {
    const entry = requests.find(value => value.request === request);
    if (entry) Object.assign(entry, { ms: Date.now() - entry.sent, status: failure || (await request.response())?.status() });
  };
  context.on('requestfinished', request => void answered(request));
  context.on('requestfailed', request => void answered(request, request.failure()?.errorText || 'failed'));
  const browserCDP = await context.browser().newBrowserCDPSession();
  await browserCDP.send('Target.setDiscoverTargets', { discover: true, filter: [{}] });
  const extension = (await browserCDP.send('Extensions.getExtensions')).extensions.find(value => value.name === 'NeoAnki2 Companion');
  const origin = `chrome-extension://${extension.id}`;
  const settings = await context.newPage();
  await settings.goto(origin + '/settings.html');
  await settings.locator('#port').fill(String(port));
  await settings.locator('#connect').click();
  await settings.locator('#status').filter({ hasText: 'Connected.' }).waitFor();
  await settings.locator('#pack option[value="fixture.jmdict.ja-en"]').waitFor({ state: 'attached' });
  await settings.locator('#pack').selectOption('fixture.jmdict.ja-en');

  const page = await context.newPage();
  await page.goto(pageURL);
  // The toolbar gesture grants the companion this tab, as a reader's click does.
  const { targetInfos } = await browserCDP.send('Target.getTargets', { filter: [{ type: 'tab' }] });
  const tab = targetInfos.find(target => target.url === pageURL);
  await page.bringToFront();
  const popupShown = new Promise((resolve, reject) => {
    const changed = ({ targetInfo }) => { if (targetInfo.url === origin + '/popup.html') resolve(targetInfo); };
    browserCDP.on('Target.targetCreated', changed);
    browserCDP.on('Target.targetInfoChanged', changed);
    setTimeout(() => reject(new Error('The toolbar action did not expose its popup target.')), 10000);
  });
  await browserCDP.send('Extensions.triggerAction', { id: extension.id, targetId: tab.targetId });
  await browserCDP.send('Target.closeTarget', { targetId: (await popupShown).targetId });
  const control = await context.newPage();
  await control.goto(origin + '/popup.html');
  await page.bringToFront();

  // Watch the page: long tasks, and underlines over time, the screen's paragraphs separately.
  await page.evaluate(() => {
    const watch = globalThis.readingSpeed = { longTasks: [], steps: [], screenDone: null, start: 0 };
    new PerformanceObserver(list => { for (const entry of list.getEntries()) watch.longTasks.push(entry.duration); })
      .observe({ type: 'longtask' });
    const screen = Array.from(document.querySelectorAll('p')).filter(element => {
      const rect = element.getBoundingClientRect();
      return rect.bottom >= 0 && rect.top <= innerHeight;
    });
    watch.screenBlocks = screen.length;
    const pending = new Set(screen);
    let seen = 0, total = -1;
    const poll = () => {
      const ranges = Array.from(CSS.highlights.get('neoanki-unassessed') || []);
      if (ranges.length !== total) {
        total = ranges.length;
        for (; seen < ranges.length; seen++) {
          const block = ranges[seen].startContainer.parentElement?.closest('p');
          if (pending.delete(block) && !pending.size) watch.screenDone = performance.now() - watch.start;
        }
        watch.steps.push([Math.round(performance.now() - watch.start), total, screen.length - pending.size]);
      }
      setTimeout(poll, 50);
    };
    watch.begin = () => { watch.start = performance.now(); poll(); };
  });
  const tabId = await control.evaluate(async url => (await chrome.tabs.query({})).find(value => value.url === url).id, pageURL);
  await page.evaluate(() => globalThis.readingSpeed.begin());
  const started = await control.evaluate(async tabId => chrome.runtime.sendMessage({ type: 'neoankiReadingStart', tabId,
    language: 'ja', meaningLanguage: 'en' }), tabId);
  assert.ok(!started.error, started.error);
  await page.waitForFunction(() => globalThis.readingSpeed.screenDone !== null, null, { timeout: 60000, polling: 100 });
  // The rest of the page: until every paragraph has underlines, or they stop changing for 30 s.
  const underlined = () => page.evaluate(() => new Set(Array.from(CSS.highlights.get('neoanki-unassessed') || [],
    range => range.startContainer.parentElement?.closest('p'))).size);
  for (let last = -1, still = 0; still < 30;) {
    await new Promise(resolve => setTimeout(resolve, 1000));
    const count = await page.evaluate(() => globalThis.readingSpeed.steps.at(-1)[1]);
    still = count === last ? still + 1 : 0;
    last = count;
    if (await underlined() === blocks.length) break;
  }
  const result = await page.evaluate(() => globalThis.readingSpeed);
  result.blocksUnderlined = await underlined();
  const first = result.steps.find(step => step[1] > 0);
  const screenSteps = result.steps.filter(step => step[2] > 0 && step[0] <= result.screenDone).length;
  const pageDone = result.steps.at(-1);
  console.log(JSON.stringify({
    characters, blocks: blocks.length, screenBlocks: result.screenBlocks,
    firstUnderlinesMs: first?.[0], screenStepsShown: screenSteps, screenJoinedMs: Math.round(result.screenDone),
    pageAnalyzedMs: pageDone[0], underlines: pageDone[1], blocksUnderlined: result.blocksUnderlined,
    pageSteps: result.steps.length,
    longestTaskMs: Math.round(Math.max(0, ...result.longTasks)), longTasks: result.longTasks.length,
    requests: requests.slice(1).map(({ blocks, characters, ms, status }) => [blocks, characters, ms, status]),
    screenSteps: result.steps.filter(step => step[0] <= result.screenDone),
  }, null, 1));
} finally {
  await context?.close();
  if (fixture && fixture.exitCode === null && fixture.signalCode === null) { fixture.kill(); }
  if (server) await new Promise(resolve => server.close(resolve));
  await rm(temporary, { recursive: true, force: true });
}
