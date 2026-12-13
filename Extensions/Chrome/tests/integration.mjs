import assert from 'node:assert/strict';
import { spawn, execFileSync } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, mkdir, readFile, rm } from 'node:fs/promises';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright';

const extensionPath = fileURLToPath(new URL('..', import.meta.url));
const repo = path.resolve(extensionPath, '../..');
const results = path.join(extensionPath, 'test-results');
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
let fixture, context, sourceServer, fixtureControl, reviewInFixture;
const failures = [];
const deferred = () => { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; };
const bulkWords = ('pathway footbridge marketplace hedgerow courtyard neighborhood bookstore lamppost intersection ' +
  'playground observatory riverside allotment cobblestone greenhouse watershed fountain footpath underpass promenade ' +
  'boardwalk waterfront boulevard embankment pedestrian roundabout commuter bicycle garden wetland evergreen').split(' ');
try {
  fixture = spawn(path.join(bin, 'neoanki-chrome-fixture'), ['--test-fixture', String(port), root], { stdio: ['pipe', 'pipe', 'pipe'] });
  let output = '', errors = '';
  fixture.stderr.on('data', bytes => { errors += bytes.toString(); });
  await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`Fixture did not become ready. ${errors}`)), 30000);
    fixture.once('exit', code => { clearTimeout(timer); reject(new Error(`Fixture exited (${code}). ${errors}`)); });
    fixture.stdout.on('data', bytes => {
      output += bytes.toString();
      if (output.includes('CHROME_FIXTURE_READY')) { clearTimeout(timer); resolve(); }
    });
  });
  // Sends one test-only command to the fixture and waits for its acknowledgement line;
  // a failure or unknown-command line rejects with the fixture's own message.
  fixtureControl = (command, success, failure, timeout = 10000) => new Promise((resolve, reject) => {
    let heardText = '';
    const timer = setTimeout(() => { fixture.stdout.off('data', heard); reject(new Error(`No acknowledgement for ${command}.`)); }, timeout);
    function heard(bytes) {
      heardText += bytes.toString();
      const lines = heardText.split('\n');
      const failed = lines.find(line => line.startsWith(failure) || line.startsWith('CHROME_FIXTURE_UNKNOWN_COMMAND'));
      if (!failed && !lines.includes(success)) return;
      clearTimeout(timer); fixture.stdout.off('data', heard);
      if (failed) reject(new Error(failed)); else resolve();
    }
    fixture.stdout.on('data', heard);
    fixture.stdin.write(`${command}\n`);
  });
  // Records one Good review in the fixture library and waits for its acknowledgement.
  reviewInFixture = cardId => fixtureControl(`review ${cardId}`, `CHROME_FIXTURE_REVIEWED ${cardId}`, 'CHROME_FIXTURE_REVIEW_FAILED');
  sourceServer = http.createServer((request, response) => {
    response.setHeader('Content-Type', 'text/html; charset=utf-8');
    response.end(`<!doctype html><html lang="en"><title>Vocabulary reading</title><p id="word">serendipity</p><p id="surrogate"></p><script>document.getElementById('surrogate').textContent = 'cats \\uD83D dogs';</script><p id="contextual">The novel revealed a <em>subtlety</em> she had missed.</p><p id="fortunate">A <em>serendipitous</em> meeting changed her plans. Then she left.</p><p id="bank">bank</p><p id="name">Zorblax</p><p id="count">Chapter 42</p><p id="inflected">Lanterns glowed.</p><p>${bulkWords.join(' ')}</p><p id="railing" lang="uk">Степан стояв за <em>поруччям</em> на палубі.</p><p id="sooty" lang="uk">На столі стояв <em>кіптявий</em> чайник.</p><p id="missing-word" lang="uk">Його огорнула <em>млость</em>.</p><p id="dictionary-only" lang="uk"><em>чередою</em>.</p><p id="japanese" lang="ja">下人は<em>云った</em>。</p></html>`);
  });
  sourceServer.listen(0, '127.0.0.1'); await once(sourceServer, 'listening');
  const sourceURL = `http://127.0.0.1:${sourceServer.address().port}/watch?v=fixture`;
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
      console.error('API problem:', response.request().method(), new URL(response.url()).pathname,
        response.status(), problem.code, problem.detail);
    }
  });
  context.on('page', page => page.on('pageerror', error => failures.push(error.message)));
  // Bodies of the Reading requests the extension sends, by path, to check it uses the app's endpoints.
  const readingRequests = { analysis: [], lookups: [], transcripts: [] };
  context.on('request', request => {
    const name = request.url().startsWith(base + '/v1/reading/') && request.url().slice((base + '/v1/reading/').length);
    if (readingRequests[name]) readingRequests[name].push(request.postDataJSON());
  });
  // Reading requests the app rejected, by path and status; none are expected.
  const readingRejections = [];
  context.on('response', response => {
    if (response.url().startsWith(base + '/v1/reading/') && response.status() >= 400) {
      readingRejections.push(`${new URL(response.url()).pathname} ${response.status()}`);
    }
  });
  const browserCDP = await context.browser().newBrowserCDPSession();
  await browserCDP.send('Target.setDiscoverTargets', { discover: true, filter: [{}] });
  const extensions = await browserCDP.send('Extensions.getExtensions');
  const extension = extensions.extensions.find(value => value.name === 'NeoAnki2 Companion');
  assert.ok(extension, 'The unpacked extension loads in a real headless Chromium profile.');
  const origin = `chrome-extension://${extension.id}`;
  const settings = await context.newPage();
  await settings.goto(origin + '/settings.html');
  await settings.locator('#port').fill(String(port));
  await settings.locator('#connect').click();
  await settings.locator('#status').filter({ hasText: 'Connected.' }).waitFor();
  await settings.locator('#pack option[value="companion-fixture"]').waitFor({ state: 'attached' });
  assert.equal(await settings.locator('#pack').inputValue(), 'companion-fixture');

  const apiCall = (page, apiPath, options) => page.evaluate(async ({ apiPath, options }) => {
    const { makeAPI } = await import('./core.js');
    const { readState } = await import('./storage.js');
    return makeAPI((await readState()).config)(apiPath, options);
  }, { apiPath, options });
  const waitForStored = (page, key, property, expected) => page.evaluate(({ key, property, expected }) => new Promise((resolve, reject) => {
    const changed = (changes, area) => {
      if (area === 'local' && changes[key]) check(changes[key].newValue);
    };
    const timer = setTimeout(() => { cleanup(); reject(new Error(`Stored ${key}.${property} did not become ready.`)); }, 10000);
    function cleanup() { clearTimeout(timer); chrome.storage.onChanged.removeListener(changed); }
    function check(value) {
      if ((property === null ? value : value?.[property]) === expected) { cleanup(); resolve(); }
    }
    chrome.storage.onChanged.addListener(changed);
    chrome.storage.local.get(key).then(values => check(values[key])).catch(error => { cleanup(); reject(error); });
  }), { key, property, expected });
  const grant = await apiCall(settings, '/v1/clients/current');
  assert.equal(grant.origin, origin, 'Pairing binds the actual extension origin.');
  assert.deepEqual(grant.scopes.sort(), ['items.write', 'known-words.read', 'known-words.write', 'library.read', 'media.write', 'vocabulary.read']);
  console.log('PASS: real-origin pairing and authenticated dictionary/deck reads');

  const source = await context.newPage();
  await source.goto(sourceURL);
  const { targetInfos } = await browserCDP.send('Target.getTargets', { filter: [{ type: 'tab' }] });
  const targetInfo = targetInfos.find(target => target.url === sourceURL);
  assert.ok(targetInfo, `Source tab target missing: ${JSON.stringify(targetInfos.map(({ type, url }) => ({ type, url })))}`);
  // The toolbar action opens the real popup. Playwright can't expose an action popup as a Page, so
  // the same unmodified popup document is driven in a 320-wide tab, with `chrome.tabs.query`
  // answering with the source tab as the popup would see it.
  const sourceTabId = await settings.evaluate(async origin => (await chrome.tabs.query({ url: `${origin}/*` }))[0]?.id,
    new URL(sourceURL).origin);
  assert.ok(Number.isInteger(sourceTabId), 'The source tab is visible to the extension.');
  async function popup(tabId = sourceTabId) {
    const page = await context.newPage();
    await page.addInitScript(id => {
      const query = chrome.tabs.query.bind(chrome.tabs);
      chrome.tabs.query = async info => info?.active ? [await chrome.tabs.get(id)] : query(info);
    }, tabId);
    await page.setViewportSize({ width: 320, height: 460 });
    await page.goto(origin + '/popup.html');
    return page;
  }
  {
    await source.bringToFront();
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
    await browserCDP.send('Extensions.triggerAction', { id: extension.id, targetId: targetInfo.targetId });
    await browserCDP.send('Target.closeTarget', { targetId: (await opened).targetId });
  }
  const reading = await popup();
  const readingAction = (type, language = 'en', meaningLanguage = language) => reading.evaluate(async ({ type, language, meaningLanguage, sourceURL }) => {
    const tabs = await chrome.tabs.query({});
    const sourceTab = tabs.find(tab => tab.url?.startsWith(new URL(sourceURL).origin));
    if (!sourceTab) throw new Error('The toolbar gesture did not grant source-tab access.');
    const result = await chrome.runtime.sendMessage({ type, tabId: sourceTab.id, language, meaningLanguage });
    if (result.error) throw new Error(result.error);
    return result.value;
  }, { type, language, meaningLanguage, sourceURL });
  // An app without Reading analysis is told to update; the companion has no fallback.
  const realMeta = await apiCall(settings, '/v1/meta');
  assert.ok(realMeta.capabilities.includes('reading.analysis'), 'The fixture app advertises Reading analysis.');
  const outdatedMeta = route => route.fulfill({ status: 200, contentType: 'application/json',
    body: JSON.stringify({ ...realMeta, capabilities: realMeta.capabilities.filter(value => value !== 'reading.analysis') }) });
  await context.route(base + '/v1/meta', outdatedMeta);
  await reading.locator('#reading-toggle:not(:disabled)').click();
  await reading.locator('#status.error').filter({ hasText: 'Update NeoAnki2 to use Reading Mode.' }).waitFor();
  await context.unroute(base + '/v1/meta', outdatedMeta);
  assert.equal(await source.evaluate(() => CSS.highlights.has('neoanki-new')), false, 'Nothing is underlined without the app.');
  await reading.locator('#reading-toggle:not(:disabled)').waitFor();
  assert.equal(await reading.locator('#reading-toggle').textContent(), 'Start reading');
  // No language menus: the English page picks the English pair from NeoAnki2's Settings → Languages.
  assert.equal(await reading.locator('select').count(), 0, 'The popup asks for no languages.');
  assert.deepEqual([await reading.locator('#pair-learning').textContent(), await reading.locator('#pair-meaning').textContent()],
    ['English', 'English']);
  assert.equal(await reading.locator('#setup').isHidden(), true, 'With pairs set, the popup sends no one to Settings.');
  await reading.reload();
  await reading.locator('#reading-toggle:not(:disabled)').waitFor();
  await reading.screenshot({ path: path.join(results, 'popup-light.png') });
  await reading.locator('#reading-toggle').click();
  await reading.locator('#status.on').filter({ hasText: 'On in this tab' }).waitFor();
  await source.waitForFunction(() => CSS.highlights.get('neoanki-new')?.size > 0);
  await reading.emulateMedia({ colorScheme: 'dark' });
  await reading.screenshot({ path: path.join(results, 'popup-dark.png') });
  await reading.emulateMedia({ colorScheme: 'light' });
  await reading.locator('#reading-toggle').filter({ hasText: 'Stop reading' }).click();
  await reading.locator('#status').filter({ hasText: 'Reading Mode is off.' }).waitFor();
  await source.waitForFunction(() => !CSS.highlights.has('neoanki-new'));
  // A page without a pair offers each pair as one tap; the pairs come from the app.
  const onlyJapanese = route => route.fulfill({ status: 200, contentType: 'application/json',
    body: JSON.stringify({ data: [{ learningLanguage: 'ja', meaningLanguage: 'en' }] }) });
  await context.route(base + '/v1/language-pairs', onlyJapanese);
  const unpaired = await popup();
  await unpaired.locator('#choices-label').filter({ hasText: "This page looks like English, which isn't one of your languages." }).waitFor();
  assert.equal(await unpaired.locator('#reading-form').isHidden(), true);
  await unpaired.screenshot({ path: path.join(results, 'popup-choices.png') });
  await unpaired.getByRole('button', { name: 'Japanese → English' }).click();
  await unpaired.locator('#status.on').waitFor();
  assert.equal((await readingAction('neoankiReadingStatus')).language, 'ja', 'The chosen pair starts Reading Mode.');
  await unpaired.locator('#reading-toggle').filter({ hasText: 'Stop reading' }).click();
  await unpaired.locator('#status').filter({ hasText: 'Reading Mode is off.' }).waitFor();
  await unpaired.close();
  await context.unroute(base + '/v1/language-pairs', onlyJapanese);
  // With no pairs, the page's language is read with meanings in the browser's, and Settings is suggested.
  const noPairs = route => route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ data: [] }) });
  await context.route(base + '/v1/language-pairs', noPairs);
  const unset = await popup();
  await unset.locator('#reading-toggle:not(:disabled)').waitFor();
  assert.equal(await unset.locator('#pair-learning').textContent(), 'English');
  assert.equal(await unset.locator('#setup').isVisible(), true);
  await unset.close();
  await context.unroute(base + '/v1/language-pairs', noPairs);
  readingRequests.analysis.length = 0; // The Japanese pick above; the checks below are about English.
  // An extension page can't be read; the popup says so instead of offering Start.
  const ownTab = await popup(await settings.evaluate(async () => (await chrome.tabs.getCurrent()).id));
  await ownTab.locator('#status').filter({ hasText: 'Open a web page' }).waitFor();
  assert.equal(await ownTab.locator('#reading-toggle').isDisabled(), true);
  await ownTab.close();
  console.log('PASS: toolbar popup picks the language pair for the page, offers pairs for an unpaired page, and starts and stops Reading Mode');

  // Reading Mode uses the pack for meanings and dictionary forms; "bank" has two meanings.
  const deckId = (await apiCall(settings, '/v1/decks')).data.find(value => value.name === 'Browser vocabulary').id;
  assert.equal(await source.evaluate(() => CSS.highlights.has('neoanki-new')), false);
  await readingAction('neoankiReadingStart');
  await source.waitForFunction(() => CSS.highlights.get('neoanki-new')?.size > 0);
  const sourceCDP = await context.newCDPSession(source);
  async function axElement(role, name) {
    const end = Date.now() + 5000;
    let element;
    while (Date.now() < end && !element) {
      const { nodes } = await sourceCDP.send('Accessibility.getFullAXTree');
      element = nodes.find(node => node.role?.value === role && node.name?.value === name
        && !node.properties?.some(property => property.name === 'disabled' && property.value?.value));
      if (!element) await source.waitForFunction(() => CSS.highlights.has('neoanki-new'));
    }
    assert.ok(element?.backendDOMNodeId, role + ': ' + name);
    return element.backendDOMNodeId;
  }
  async function tap(role, name) {
    const backendNodeId = await axElement(role, name);
    await sourceCDP.send('DOM.focus', { backendNodeId });
    await source.keyboard.press('Enter');
  }
  async function composerDeck(deckID = null) {
    return composerChoice('Deck', deckID);
  }
  async function composerChoice(name, value) {
    const backendNodeId = await axElement('combobox', name);
    const { object: { objectId } } = await sourceCDP.send('DOM.resolveNode', { backendNodeId });
    const { result } = await sourceCDP.send('Runtime.callFunctionOn', { objectId, arguments: [{ value }],
      returnByValue: true, functionDeclaration: `function (value) {
        if (value !== null) {
          this.value = value;
          this.dispatchEvent(new Event('input', { bubbles: true }));
          this.dispatchEvent(new Event('change', { bubbles: true }));
        }
        return this.value;
      }` });
    return result.value;
  }
  const underlines = ['neoanki-new', 'neoanki-cards'];
  const underlined = (word, expected = true, names = underlines) => source.waitForFunction(({ word, expected, names }) =>
    names.some(name => Array.from(CSS.highlights.get(name) || [], String).includes(word)) === expected, { word, expected, names });
  async function badgeText() {
    const { nodes } = await sourceCDP.send('Accessibility.getFullAXTree');
    return nodes.map(node => node.name?.value || '').find(name => name.startsWith('Reading · '));
  }
  // The underlines `word` shows right now, by highlight name: read at once, without waiting.
  const styles = word => source.evaluate(({ word, names }) => names.filter(name =>
    Array.from(CSS.highlights.get(name) || [], String).includes(word)), { word, names: underlines });
  // Records every set of underlines `word` shows, sampled between tasks, until `watchedStyles()`.
  const watchStyles = word => source.evaluate(({ word, names }) => {
    const seen = new Set();
    const look = () => seen.add(names.filter(name => Array.from(CSS.highlights.get(name) || [], String).includes(word)).join(' '));
    look();
    const timer = setInterval(look, 0);
    window.neoankiWatchedStyles = () => { clearInterval(timer); look(); return [...seen]; };
  }, { word, names: underlines });
  const watchedStyles = () => source.evaluate(() => window.neoankiWatchedStyles());
  // Holds every POST request `match` accepts. `next(test, after)` waits for the first request
  // `test` accepts, held after the first `after`, that wasn't taken yet; `pass` lets it through,
  // refused (`fail`) or with its JSON reply rewritten (`rewrite(json, body)`); `stop` lets the rest
  // through and holds no more.
  async function holdRequests(match) {
    const held = [], waiting = new Set();
    const handler = route => route.request().method() !== 'POST' ? route.fallback() : new Promise(done => {
      held.push({ route, request: route.request(), done });
      for (const check of waiting) check();
    });
    await context.route(match, handler);
    const pass = async (entry, { fail = false, rewrite } = {}) => {
      entry.taken = entry.passed = true;
      if (fail) await entry.route.abort('connectionrefused');
      else if (!rewrite) await entry.route.continue();
      else {
        const response = await entry.route.fetch();
        await entry.route.fulfill({ response, json: rewrite(await response.json(), entry.request.postDataJSON()) });
      }
      entry.done();
    };
    return {
      held,
      next: (test = () => true, after = 0) => new Promise((resolve, reject) => {
        const timer = setTimeout(() => { waiting.delete(check); reject(new Error(`No held request for ${match}.`)); }, 10000);
        function check() {
          const entry = held.slice(after).find(value => !value.taken && test(value.request));
          if (!entry) return;
          entry.taken = true;
          waiting.delete(check);
          clearTimeout(timer);
          resolve(entry);
        }
        waiting.add(check);
        check();
      }),
      pass,
      async stop() {
        await context.unroute(match, handler);
        for (const entry of held) if (!entry.passed) await pass(entry);
      },
    };
  }
  const analysisURL = `${base}/v1/reading/analysis`;
  const batches = `${base}/v1/known-words/judgment-batches`;
  const undos = url => url.href.startsWith(`${batches}/`) && url.pathname.endsWith('/undo');
  const hasBlock = (request, test) => request.postDataJSON().blocks.some(block => test(block.text));
  // Resolves once a request to `match` has its whole response: NeoAnki2 has saved the change.
  const finished = match => context.waitForEvent('requestfinished', request => match(new URL(request.url())));
  const showsWord = word => request => hasBlock(request, text => text.split(/\P{L}+/u).includes(word));
  // Rewrites the units of the "Chapter 42" block in an analysis reply: a visible sign that the
  // reply was drawn, for checks on words whose underline must not change when it is.
  const chapterAs = values => (json, body) => {
    const id = body.blocks.find(block => block.text === 'Chapter 42')?.id;
    for (const block of json.blocks) if (block.id === id) for (const unit of block.units) if (unit.text === 'Chapter') Object.assign(unit, values);
    return json;
  };
  // A change made with `act` shows `expected` (the word's underlines by highlight name) at once,
  // while NeoAnki2 is still saving it (requests to `saving`). An analysis the page asked before the
  // change, answered while it is saved, doesn't bring the old underline back, and when NeoAnki2's
  // analysis after the save arrives and agrees, nothing about the word changes, not even briefly.
  async function changesAtOnce({ word, act, expected, saving, coverage = false }) {
    const analysis = await holdRequests(analysisURL);
    const save = await holdRequests(saving);
    try {
      // Coming back to the tab asks for the screen again: the analysis from before the change.
      await source.evaluate(() => window.dispatchEvent(new Event('focus')));
      const before = await analysis.next(showsWord(word));
      assert.ok(hasBlock(before.request, text => text === 'Chapter 42'), 'The screen is analyzed with the word and "Chapter 42" together.');
      const badge = await badgeText();
      await act();
      assert.deepEqual(await styles(word), expected, `${word} changes its underline at once.`);
      if (coverage) assert.notEqual(await badgeText(), badge, 'The coverage in the badge follows at once.');
      const changed = await badgeText();
      await watchStyles(word);
      for (const entry of analysis.held) if (!entry.passed) await analysis.pass(entry, { rewrite: chapterAs({ state: 'known' }) });
      await underlined('Chapter', false);
      assert.deepEqual(await styles(word), expected, 'An analysis asked before the change keeps the new underline.');
      const since = analysis.held.length;
      await save.pass(await save.next());
      const after = await analysis.next(showsWord(word), since);
      assert.ok(hasBlock(after.request, text => text === 'Chapter 42'), 'The word is analyzed again with "Chapter 42".');
      await analysis.pass(after, { rewrite: chapterAs({ state: 'learning', cards: true }) });
      await underlined('Chapter', true, ['neoanki-cards']);
      assert.deepEqual(await watchedStyles(), [expected.join(' ')], `NeoAnki2's answer agrees: ${word} never shows another underline.`);
      await analysis.stop();
      await source.evaluate(() => window.dispatchEvent(new Event('focus')));
      await underlined('Chapter', true, ['neoanki-new']);
      if (coverage) assert.equal(await badgeText(), changed, 'The coverage shown at once is the one NeoAnki2 reports.');
    } finally {
      await save.stop();
      await analysis.stop();
    }
  }
  await source.locator('#word').evaluate(element => document.getSelection().removeAllRanges());
  await source.locator('#word').click({ position: { x: 14, y: 10 } });
  await changesAtOnce({ word: 'serendipity', act: () => tap('button', 'I know this'), expected: [], saving: batches, coverage: true });
  await axElement('StaticText', 'serendipity marked as known.');
  let known = (await apiCall(settings, '/v1/known-words?language=en')).data;
  assert.equal(known.find(row => row.term.expression === 'serendipity').judgment, 'known');
  // Undo in the corner brings the underline back at once.
  {
    const undo = await holdRequests(undos);
    try {
      await tap('button', 'Undo');
      assert.deepEqual(await styles('serendipity'), ['neoanki-new'], 'Undo restores the underline at once.');
      await undo.pass(await undo.next());
    } finally { await undo.stop(); }
  }
  await axElement('StaticText', 'Undone.');
  await underlined('serendipity', true, ['neoanki-new']);
  known = (await apiCall(settings, '/v1/known-words?language=en')).data;
  assert.ok(!known.some(row => row.term.expression === 'serendipity' && row.judgment === 'known'));
  await underlined('42', false);
  assert.match(await badgeText(), /\d+% known · \d+ new/, 'The badge shows page coverage.');
  // A lone UTF-16 surrogate (a split emoji) goes to the app as U+FFFD, so the block's words are
  // underlined at their own offsets rather than the whole batch being rejected.
  await underlined('dogs');
  assert.deepEqual(await source.evaluate(() => Array.from(CSS.highlights.get('neoanki-new'))
    .filter(range => range.startContainer.parentElement?.id === 'surrogate')
    .map(range => [String(range), range.startOffset, range.endOffset])), [['cats', 0, 4], ['dogs', 7, 11]]);
  assert.ok(readingRequests.analysis.some(body => body.blocks.some(block => block.text === 'cats \uFFFD dogs')),
    'The block is sent well formed, with the same length.');
  // Reading Mode sends the page's blocks to the app and underlines the units it returns.
  const analyzed = readingRequests.analysis.flatMap(body => body.blocks.map(block => block.text));
  assert.ok(analyzed.includes('serendipity') && analyzed.includes('The novel revealed a subtlety she had missed.'),
    'The page blocks go to POST /v1/reading/analysis.');
  assert.ok(readingRequests.analysis.every(body => body.language === 'en' && body.packId === 'companion-fixture'));
  // The word panel asks the app, with the word's block, so the app finds its sentence.
  assert.deepEqual(readingRequests.lookups.find(body => body.text === 'serendipity')?.context?.block,
    { text: 'serendipity', start: 0, end: 11 });

  // The panel's layout, read from one of its buttons: the rects of its three main buttons and the
  // panel's own, whether the late content has arrived, and whether it all follows the buttons.
  const panelLayout = async objectId => (await sourceCDP.send('Runtime.callFunctionOn', {
    objectId, returnByValue: true, functionDeclaration: `function () {
      const panel = this.closest('section');
      const rect = element => { const { left, top, width, height } = element.getBoundingClientRect(); return [left, top, width, height]; };
      const buttons = Array.from(panel.querySelectorAll('button'));
      const main = ['Mine sentence', 'I know this', 'Ignore'].map(name => buttons.find(button => button.textContent === name));
      const late = [panel.querySelector('select'), panel.querySelector('.definition'), panel.querySelector('.status')];
      return { hidden: panel.hidden, panel: rect(panel), buttons: main.map(button => button && rect(button)),
        chooser: !late[0].closest('label').hidden, definition: !late[1].hidden,
        below: late.every(element => main.every(button => button.compareDocumentPosition(element) & Node.DOCUMENT_POSITION_FOLLOWING)) };
    }` })).result.value;
  // Opens a word's panel with its lookup (meanings and status) held, and returns the panel's layout
  // then and once `ready` says its content arrived, with the panel's I know this button. The panel
  // reads no Known Words rows of its own: the app's lookup carries its status.
  async function fillingPanel(expression, open, ready) {
    const reads = url => url.pathname === '/v1/reading/lookups';
    const release = deferred();
    const hold = async route => { await release.promise; await route.continue(); };
    await context.route(reads, hold);
    const rowReads = [];
    const rowRead = request => { if (new URL(request.url()).pathname === '/v1/known-words') rowReads.push(request.url()); };
    context.on('request', rowRead);
    let objectId, held;
    try {
      const requested = context.waitForEvent('request', request => new URL(request.url()).pathname === '/v1/reading/lookups');
      requested.catch(() => {});
      await source.keyboard.press('Escape');
      await open();
      await requested;
      ({ object: { objectId } } = await sourceCDP.send('DOM.resolveNode', { backendNodeId: await axElement('button', 'I know this') }));
      held = await panelLayout(objectId);
      assert.ok(!held.definition && !ready(held), 'The panel opens before its meanings and details arrive.');
    } finally {
      release.resolve();
      await context.unroute(reads, hold);
    }
    context.off('request', rowRead);
    assert.deepEqual(rowReads, [], 'The panel takes its status from the lookup.');
    let loaded = await panelLayout(objectId);
    for (const end = Date.now() + 5000; !ready(loaded) && Date.now() < end;) {
      await source.evaluate(() => new Promise(requestAnimationFrame));
      loaded = await panelLayout(objectId);
    }
    assert.ok(ready(loaded), `The panel's content for ${expression} arrives.`);
    assert.ok(held.buttons.every(Boolean), 'Mine sentence, I know this, and Ignore show as the panel opens.');
    assert.deepEqual(loaded.buttons, held.buttons, 'The buttons stay in place as the panel fills in.');
    assert.equal(loaded.panel[1], held.panel[1], 'The panel stays in place as it fills in.');
    assert.ok(loaded.below, 'The meaning chooser, definition, and status follow the buttons.');
    return { objectId, held, loaded };
  }
  // The word panel's buttons stay where they are while its meanings and details arrive: the
  // late content appears below them and the panel doesn't move.
  let { objectId: bankButton } = await fillingPanel('bank',
    () => source.locator('#bank').click({ position: { x: 10, y: 10 } }), layout => layout.chooser && layout.definition);
  await axElement('StaticText', 'Choose a meaning below to mine this sentence.');

  // A word with several meanings is known as a whole; choosing a meaning is only for mining.
  // I know this closes the panel at once and saves in the background; a failure still shows.
  // The underline goes at once, and comes back as soon as the save fails.
  {
    const refused = await holdRequests(batches);
    try {
      await tap('button', 'I know this');
      assert.equal((await panelLayout(bankButton)).hidden, true, 'I know this closes the panel at once.');
      assert.deepEqual(await styles('bank'), [], 'I know this takes the underline away at once.');
      await refused.pass(await refused.next(), { fail: true });
      await axElement('StaticText', "bank wasn't marked as known. Could not reach NeoAnki2. Keep the app running, enable Local API, and check the port in Settings.");
      assert.deepEqual(await styles('bank'), ['neoanki-new'], 'A failed judgment restores the underline with its message.');
    } finally { await refused.stop(); }
  }
  await underlined('bank', true, ['neoanki-new']);
  const releaseJudgment = deferred();
  const holdJudgment = async route => { await releaseJudgment.promise; await route.continue(); };
  await context.route(batches, holdJudgment);
  try {
    const judging = context.waitForEvent('request', request => request.url() === batches);
    judging.catch(() => {});
    await source.locator('#bank').click({ position: { x: 10, y: 10 } });
    ({ object: { objectId: bankButton } } = await sourceCDP.send('DOM.resolveNode', { backendNodeId: await axElement('button', 'I know this') }));
    await tap('button', 'I know this');
    await judging;
    assert.equal((await panelLayout(bankButton)).hidden, true, 'The panel closes before the judgment is saved.');
    assert.deepEqual(await styles('bank'), [], 'The underline goes before the judgment is saved.');
  } finally {
    releaseJudgment.resolve();
    await context.unroute(batches, holdJudgment);
  }
  await underlined('bank', false);
  await axElement('StaticText', 'bank marked as known.');
  known = (await apiCall(settings, '/v1/known-words?language=en&expression=bank')).data;
  assert.ok(known.some(row => !row.term.sense && row.judgment === 'known'), 'The judgment is saved without a meaning.');
  assert.ok(known.every(row => row.expressionState === 'known'));

  // A plain click on a known word opens nothing; Option/Alt-click reopens it.
  await source.keyboard.press('Escape');
  await source.locator('#bank').click({ position: { x: 10, y: 10 }, modifiers: ['Alt'] });
  {
    const removing = await holdRequests(batches);
    try {
      await tap('button', 'Remove from Known');
      assert.deepEqual(await styles('bank'), ['neoanki-new'], 'Remove from Known underlines the word at once.');
      await removing.pass(await removing.next());
    } finally { await removing.stop(); }
  }
  await axElement('StaticText', 'bank removed from Known.');
  // Not known without cards looks the same as unassessed.
  await underlined('bank', true, ['neoanki-new']);
  await underlined('bank', false, ['neoanki-cards']);

  // Hold the panel's background read (its lookup, with meanings and status) so Ignore must work as
  // soon as the panel opens. Decks load only when the composer opens.
  const panelReads = [`${base}/v1/reading/lookups`];
  const releasePanelReads = deferred();
  const holdPanelRead = async route => {
    await releasePanelReads.promise;
    await route.continue();
  };
  for (const url of panelReads) await context.route(url, holdPanelRead);
  try {
    const requested = Promise.all(panelReads.map(url => context.waitForEvent('request', request => request.url() === url)));
    requested.catch(() => {});
    await source.keyboard.press('Escape');
    await source.locator('#name').click({ position: { x: 10, y: 10 } });
    await requested;
    const { nodes } = await sourceCDP.send('Accessibility.getFullAXTree');
    const ignore = nodes.find(node => node.role?.value === 'button' && node.name?.value === 'Ignore');
    assert.ok(ignore, 'Ignore is shown when the word panel opens.');
    assert.ok(!ignore.properties?.some(property => property.name === 'disabled' && property.value?.value),
      'Ignore is enabled while the lookup is still loading.');
    const ignoring = await holdRequests(batches);
    try {
      const ignored = finished(url => url.href === batches);
      await tap('button', 'Ignore');
      assert.deepEqual(await styles('Zorblax'), [], 'Ignore takes the underline away at once.');
      await ignoring.pass(await ignoring.next());
      await ignored;
    } finally { await ignoring.stop(); }
    await underlined('Zorblax', false);
    known = (await apiCall(settings, '/v1/known-words?language=en&expression=zorblax')).data;
    assert.equal(known.find(row => !row.term.sense)?.judgment, 'ignored');
    const undoing = await holdRequests(undos);
    try {
      const undone = finished(undos);
      await tap('button', 'Undo');
      assert.deepEqual(await styles('Zorblax'), ['neoanki-new'], 'Undo in the panel restores the underline at once.');
      await undoing.pass(await undoing.next());
      await undone;
    } finally { await undoing.stop(); }
    await underlined('Zorblax', true, ['neoanki-new']);
    known = (await apiCall(settings, '/v1/known-words?language=en&expression=zorblax')).data;
    assert.ok(!known.some(row => row.judgment === 'ignored'), 'Undo works while the panel reads are still held.');
    await tap('button', 'Ignore');
    await underlined('Zorblax', false);
  } finally {
    releasePanelReads.resolve();
    for (const url of panelReads) await context.unroute(url, holdPanelRead);
  }

  await underlined('subtlety', true, ['neoanki-new']);
  await source.keyboard.press('Escape');
  await source.locator('#contextual em').click();
  await axElement('button', 'Mine sentence');
  await source.screenshot({ path: path.join(results, 'word-panel.png') });
  await tap('button', 'Mine sentence');
  await axElement('StaticText', 'Cloze preview: The novel revealed a […] she had missed.');
  await source.screenshot({ path: path.join(results, 'mine-sentence.png') });
  assert.equal(await composerDeck(), '', 'Reading Mode starts with no saved deck for English.');
  assert.equal(await composerDeck(deckId), deckId);
  await waitForStored(settings, 'card-set-deck:en', null, deckId);
  await sourceCDP.send('DOM.focus', { backendNodeId: await axElement('textbox', 'Meaning') });
  await source.keyboard.type('a fine distinction');
  // Save cards switches the word to the cards underline at once, before NeoAnki2 saves the set; it
  // goes back if the set isn't saved.
  const vocabularySets = `${base}/v1/vocabulary-sets`;
  {
    const refused = await holdRequests(vocabularySets);
    try {
      await tap('button', 'Save cards');
      assert.deepEqual(await styles('subtlety'), ['neoanki-cards'], 'Save cards switches the underline at once.');
      await refused.pass(await refused.next(), { fail: true });
      await axElement('StaticText', 'Could not reach NeoAnki2. Keep the app running, enable Local API, and check the port in Settings.');
      assert.deepEqual(await styles('subtlety'), ['neoanki-new'], 'A failed save restores the underline with its message.');
    } finally { await refused.stop(); }
  }
  await changesAtOnce({ word: 'subtlety', act: () => tap('button', 'Save cards'), expected: ['neoanki-cards'], saving: vocabularySets });
  // The new card set keeps the cards underline, before any review.
  await underlined('subtlety', true, ['neoanki-cards']);
  await underlined('subtlety', false, ['neoanki-new']);
  const sets = (await apiCall(settings, '/v1/items?limit=200')).data.filter(item => item.cardIds.length === 2);
  assert.equal(sets.length, 1);
  assert.equal(sets[0].deckId, deckId);
  // The item's source is the page and the sentence in it, so NeoAnki2 can show where it came from.
  assert.equal(sets[0].source?.url, sourceURL);
  assert.deepEqual([sets[0].source?.locator?.kind, sets[0].source?.locator?.exact],
    ['textQuote', 'The novel revealed a subtlety she had missed.']);
  // Review it now; the word stays in the cards underline as Learning.
  await reviewInFixture(sets[0].cardIds[0]);

  // Mark the rest as known skips words opened on this page, learning, not-known, and ignored words.
  await source.setViewportSize({ width: 1000, height: 650 });
  await source.keyboard.press('Escape');
  await tap('button', 'Mark the rest as known');
  const preview = await axElement('region', 'Words in this batch');
  const { object } = await sourceCDP.send('DOM.resolveNode', { backendNodeId: preview });
  const readBulkPreview = async () => (await sourceCDP.send('Runtime.callFunctionOn', {
    objectId: object.objectId,
    functionDeclaration: `function() {
      const entries = Array.from(this.querySelectorAll('.word-entry'));
      const [first, second] = entries;
      const panel = this.closest('section');
      const { left, right, width, bottom } = panel.getBoundingClientRect();
      return { entries: entries.map(word => word.firstElementChild.textContent),
        actions: [...new Set(Array.from(this.querySelectorAll('button'), button => button.textContent))],
        inline: first.getBoundingClientRect().top === second.getBoundingClientRect().top,
        scrollable: this.scrollHeight > this.clientHeight,
        footerVisible: panel.querySelector('.actions').getBoundingClientRect().bottom <= bottom,
        left, right, width };
    }`,
    returnByValue: true,
  })).result.value;
  const widePreview = await readBulkPreview();
  assert.ok(widePreview.width >= 600 && widePreview.inline, 'Desktop preview gives the inline words a wider panel.');
  await source.setViewportSize({ width: 320, height: 480 });
  await source.evaluate(() => new Promise(requestAnimationFrame));
  const words = await readBulkPreview();
  assert.ok(words.inline && words.left >= 8 && words.right <= 312, 'The open preview wraps inline words inside a narrow viewport.');
  assert.ok(words.scrollable, 'Long word lists can scroll inside the confirmation panel.');
  assert.ok(words.footerVisible, 'The confirmation buttons remain visible when the list scrolls.');
  assert.deepEqual(words.actions, ['×'], 'The full list uses compact controls at narrow widths.');
  assert.deepEqual(words.entries.filter(word => bulkWords.includes(word)), bulkWords, 'The preview includes every bulk word in page order.');
  assert.ok(words.entries.includes('cats') && words.entries.includes('dogs'), 'Mark the rest includes the words around a lone surrogate.');
  assert.ok(['serendipity', 'subtlety', 'bank', 'Zorblax'].every(word => !words.entries.includes(word)),
    'The full preview omits every word excluded from the batch.');
  await tap('button', 'Ignore evergreen');
  await tap('button', 'Ignore pathway');
  await tap('button', 'Keep pathway');
  await underlined('evergreen', true, ['neoanki-new']);
  known = (await apiCall(settings, '/v1/known-words?language=en&expression=evergreen')).data;
  assert.equal(known.length, 0, 'Preview choices are saved only on confirmation.');
  const restRequest = readingRequests.analysis.findLast(body => body.restOfPage);
  assert.ok(restRequest?.restOfPage.touched.includes('serendipity'), 'Mark the rest asks the app, leaving out opened words.');
  assert.ok(restRequest.blocks.some(block => block.text.includes('evergreen')));
  await tap('button', 'Apply changes');
  await underlined('revealed', false);
  await underlined('evergreen', false);
  await underlined('serendipity', true, ['neoanki-new']);
  await underlined('subtlety', true, ['neoanki-cards']);
  await underlined('bank', true, ['neoanki-new']);
  known = (await apiCall(settings, '/v1/known-words?language=en')).data;
  const judgment = word => known.find(row => !row.term.sense && row.term.expression === word)?.judgment;
  assert.equal(judgment('revealed'), 'known');
  assert.equal(judgment('dogs'), 'known');
  await underlined('dogs', false);
  assert.deepEqual(readingRejections, [], 'The app accepts every Reading request.');
  assert.equal(judgment('pathway'), 'known', 'Keep restores the word to the known portion of the batch.');
  assert.equal(judgment('evergreen'), 'ignored', 'Ignore saves the word as ignored, even at the end of the full list.');
  await tap('button', 'Undo');
  await underlined('revealed', true, ['neoanki-new']);
  await underlined('evergreen', true, ['neoanki-new']);
  known = (await apiCall(settings, '/v1/known-words?language=en')).data;
  assert.equal(judgment('revealed'), undefined);
  assert.equal(judgment('evergreen'), undefined, 'The same Undo restores both statuses.');
  await source.goto(new URL('/next', sourceURL).href);
  await source.waitForFunction(() => Array.from(CSS.highlights.get('neoanki-cards') || [], String).includes('subtlety'));
  // On English pages a regular inflection of a known word is known, without any pack form.
  await underlined('Lanterns', true, ['neoanki-new']);
  await apiCall(settings, '/v1/known-words/judgments', { method: 'POST', key: crypto.randomUUID(),
    body: { term: { language: 'en', expression: 'lantern' }, judgment: 'known' } });
  await source.reload();
  await source.waitForFunction(() => Array.from(CSS.highlights.get('neoanki-cards') || [], String).includes('subtlety'));
  await underlined('Lanterns', false);
  await underlined('glowed', true, ['neoanki-new']);
  // Use review history goes back at once to what the word showed before your judgment: Lanterns,
  // known through lantern, loses the underline Remove from Known gave it.
  await source.locator('#inflected').click({ position: { x: 10, y: 10 }, modifiers: ['Alt'] });
  await axElement('StaticText', 'Known — Through its dictionary form');
  for (const [action, expected] of [['Remove from Known', ['neoanki-new']], ['Use review history', []]]) {
    if (action === 'Use review history') await source.locator('#inflected').click({ position: { x: 10, y: 10 } });
    const saving = await holdRequests(batches);
    try {
      const saved = finished(url => url.href === batches);
      await tap('button', action);
      assert.deepEqual(await styles('Lanterns'), expected, `${action} changes the underline at once.`);
      await saving.pass(await saving.next());
      await saved;
    } finally { await saving.stop(); }
  }
  await source.keyboard.press('Escape');
  await readingAction('neoankiReadingStop');
  await source.waitForFunction(() => ['new', 'cards'].every(name => !CSS.highlights.has(`neoanki-${name}`)));
  await readingAction('neoankiReadingStart', 'uk');
  await underlined('кіптявий');
  await source.locator('#sooty em').click();
  await axElement('StaticText', 'Який коптить.');
  await tap('button', 'Mine sentence');
  await axElement('StaticText', 'Cloze hint · Який коптить.');
  await tap('button', 'Back');
  await tap('button', 'Close');
  await underlined('поруччям');
  await source.locator('#railing em').click();
  const definition = 'по́ручні — Невисока огорожа, за яку можна триматися.';
  await axElement('StaticText', definition);
  const { nodes: wordPanel } = await sourceCDP.send('Accessibility.getFullAXTree');
  assert.ok(!wordPanel.some(node => node.role?.value === 'combobox' && node.name?.value === 'Meaning' && !node.ignored),
    'A single definition is visible without an empty meaning picker.');
  await tap('button', 'Mine sentence');
  await axElement('StaticText', `Cloze hint · ${definition}`);
  assert.equal(await composerDeck(), '', 'A new learning language starts unassigned.');
  const ukrainianDeck = (await apiCall(settings, '/v1/decks')).data.find(value => value.name === 'Ukrainian vocabulary');
  assert.ok(ukrainianDeck);
  assert.equal(await composerDeck(ukrainianDeck.id), ukrainianDeck.id);
  await waitForStored(settings, 'card-set-deck:uk', null, ukrainianDeck.id);
  await axElement('StaticText', 'Cloze preview: Степан стояв за […] на палубі.');
  assert.equal(await composerChoice('Dictionary example for Cloze', '0'), '0');
  await axElement('StaticText', 'Cloze preview: […] блищало на сонці.');
  let minedSet = finished(url => url.href === vocabularySets);
  await tap('button', 'Save cards');
  await underlined('поруччям', true, ['neoanki-cards']); // Mined: the cards underline before any review.
  await minedSet;
  const ukrainianSet = (await apiCall(settings, '/v1/items?limit=200')).data.find(item => item.cardIds.length === 2
    && item.fields.some(field => field.value.text === 'поруччям'));
  assert.ok(ukrainianSet?.fields.some(field => field.value.text === definition && field.value.lang === 'uk'),
    'The local Ukrainian gloss is saved as the Meaning field without manual input.');
  assert.equal(ukrainianSet.deckId, ukrainianDeck.id);
  // Context examples are stored as rows inside the set; read their values too.
  const setValues = item => item.fields.flatMap(field => field.value.type === 'rows'
    ? field.value.rows.flatMap(row => row.values) : [field]);
  const cloze = setValues(ukrainianSet).find(field => field.value.type === 'cloze').value;
  const { start, length } = cloze.blanks[0];
  assert.equal(cloze.text.slice(start, start + length), 'Поруччя');
  assert.ok(setValues(ukrainianSet).some(field => field.value.text?.includes(source.url())
    && field.value.text.includes('СУМ-11 · (Тестовий автор, 12)')));
  await source.locator('#dictionary-only em').click();
  await axElement('StaticText', 'Ряд предметів.');
  await tap('button', 'Mine sentence');
  await axElement('StaticText', 'Cloze preview: Події тяглися […].');
  minedSet = finished(url => url.href === vocabularySets);
  await tap('button', 'Save cards');
  await underlined('чередою', true, ['neoanki-cards']);
  await minedSet;
  const dictionarySet = (await apiCall(settings, '/v1/items?limit=200')).data.find(item => item.cardIds.length === 2
    && item.fields.some(field => field.value.text === 'чередою'));
  assert.ok(dictionarySet && setValues(dictionarySet).some(field => field.value.text === 'СУМ-11 · (Тестовий автор, 19)'));
  await source.locator('#missing-word em').click();
  await axElement('StaticText', 'No definition found. You can enter one when you mine the sentence.');
  await tap('button', 'Mine sentence');
  await axElement('StaticText', 'Cloze preview: Його огорнула […].');
  assert.equal(await composerDeck(), ukrainianDeck.id, 'Another Ukrainian card set defaults to the last picked deck.');
  assert.equal(await composerDeck(''), '');
  await waitForStored(settings, 'card-set-deck:uk', null, '');
  await tap('button', 'Back');
  await tap('button', 'Mine sentence');
  assert.equal(await composerDeck(), '', 'Unassigned is remembered even before saving.');
  await readingAction('neoankiReadingStop');
  // Japanese: segmenter pieces join into dictionary words (下|人 → 下人, 云|っ|た → 云った); the
  // particle は is not underlined; the conjugation's meaning and saved lemma come from 云う.
  await readingAction('neoankiReadingStart', 'ja', 'en');
  await underlined('下人');
  await underlined('云った');
  for (const piece of ['下', '人', '云', 'っ', 'は']) await underlined(piece, false);
  // Near the bottom of the window the panel opens above the word at its filled-in height, so it
  // neither moves nor covers the word as it fills in.
  await source.locator('#japanese').evaluate(element => {
    element.style.marginTop = '100vh';
    element.scrollIntoView({ block: 'end' });
  });
  const word = await source.locator('#japanese em').boundingBox();
  const { loaded: above } = await fillingPanel('云った', () => source.locator('#japanese em').click(), layout => layout.definition);
  assert.ok(above.panel[1] + above.panel[3] <= word.y, 'The panel opens above a word near the bottom without covering it.');
  await axElement('StaticText', 'To say.');
  const knownInJapanese = finished(url => url.href === batches);
  await tap('button', 'I know this');
  await underlined('云った', false);
  await knownInJapanese;
  const japanese = (await apiCall(settings, '/v1/known-words?language=ja')).data;
  assert.deepEqual(japanese.map(row => [row.term.expression, row.term.lemma, row.judgment]), [['云った', '云う', 'known']]);
  await source.keyboard.press('Escape');
  await readingAction('neoankiReadingStop');
  await readingAction('neoankiReadingStart');
  await underlined('subtlety', true, ['neoanki-cards']);
  await source.locator('#contextual em').click();
  await tap('button', 'Mine sentence');
  assert.equal(await composerDeck(), deckId, 'Returning to English restores its own deck.');
  await readingAction('neoankiReadingStop');
  await reading.close();

  console.log('PASS: opt-in Reading Mode, mark and undo, meanings, Ignore, Option-click, mark the rest, sentence mining, navigation, English inflections, Japanese conjugations, and cleanup');

  // Video mining on a YouTube watch page. www.youtube.com is routed to a fixture: a player stub
  // whose getPlayerResponse() lists caption tracks, served captions, and a short video with
  // sound from the same origin, so the page may record it and read its frames.
  const lecture = await readFile(new URL('./fixtures/lecture.webm', import.meta.url));
  const json3 = events => JSON.stringify({ events: events.map(([start, end, text]) => ({
    tStartMs: start * 1000, dDurationMs: (end - start) * 1000, segs: [{ utf8: text }] })) });
  const youtubeVideos = {
    fixture: { title: 'A lecture on luck', captions: json3([[0.5, 3, 'Then she left the bank.'], [3.5, 6.5, 'Serendipity changed her plans.']]) },
    // Its captions come only with the player's own request, as when YouTube asks for a proof token;
    // its recognized track is a separate request with kind=asr.
    second: { title: 'A second lecture', captions: json3([[0.5, 4, 'The novel revealed a subtlety she had missed.']]), proof: true,
      asr: json3([[0.5, 4, 'the novel revealed a subtlety she had missed']]) },
    silent: { title: 'No captions here', captions: null },
  };
  const watchPage = `<!doctype html><html lang="en"><title>Lecture - YouTube</title><body><main>
    <div id="movie_player" class="html5-video-player" style="position:relative;width:768px;height:432px;background:#000">
      <video class="html5-main-video" src="/fixture/lecture.webm" style="width:768px;height:432px"></video>
      <div class="ytp-caption-window-container">YouTube's own captions</div></div>
    <p id="description">A description in English that video mode leaves alone.</p></main>
    <script>
      // YouTube clears its resource timings: the player's caption request is gone from the list by
      // the time anyone looks, while the companion's own earlier requests may still be in it.
      new PerformanceObserver(list => {
        if (list.getEntries().some(entry => entry.name.includes('pot='))) performance.clearResourceTimings();
      }).observe({ type: 'resource' });
      const videos = ${JSON.stringify(Object.fromEntries(Object.entries(youtubeVideos).map(([id, value]) => [id, { title: value.title, captions: Boolean(value.captions), asr: Boolean(value.asr) }])))};
      const player = document.getElementById('movie_player');
      const current = () => new URLSearchParams(location.search).get('v');
      player.getPlayerResponse = () => ({ videoDetails: { videoId: current(), title: videos[current()].title, isLive: false },
        ...(videos[current()].captions ? { captions: { playerCaptionsTracklistRenderer: { captionTracks: [
          { baseUrl: '/api/timedtext?v=' + current() + '&lang=en', languageCode: 'en', name: { simpleText: 'English' } },
          ...(videos[current()].asr ? [{ baseUrl: '/api/timedtext?v=' + current() + '&lang=en&kind=asr', languageCode: 'en', kind: 'asr',
            name: { simpleText: 'English (auto-generated)' } }] : [])] } } } : {}) });
      player.setOption = (module, option, value) => {
        if (module === 'captions' && option === 'track' && value.languageCode) fetch('/api/timedtext?v=' + current() + '&lang=' + value.languageCode + (value.kind === 'asr' ? '&kind=asr' : '') + '&pot=proof');
      };
      // YouTube's shortcuts, which listen on the document: space and k play or pause, m mutes.
      document.addEventListener('keydown', event => {
        const video = document.querySelector('video');
        if (event.key === ' ' || event.key === 'k') { event.preventDefault(); if (video.paused) video.play(); else video.pause(); }
        if (event.key === 'm') video.muted = !video.muted;
      });
      window.navigateTo = id => { history.pushState({}, '', '/watch?v=' + id); document.title = videos[id].title + ' - YouTube';
        document.dispatchEvent(new Event('yt-navigate-finish')); };
    </script></body></html>`;
  await context.route('https://www.youtube.com/**', async route => {
    const url = new URL(route.request().url());
    if (url.pathname === '/watch') return route.fulfill({ contentType: 'text/html; charset=utf-8', body: watchPage });
    if (url.pathname === '/fixture/lecture.webm') {
      // Byte ranges, as a video server answers them: Chromium seeks only in media served this way.
      const range = /bytes=(\d+)-(\d*)/.exec(route.request().headers().range || '');
      const from = range ? Number(range[1]) : 0, to = range?.[2] ? Number(range[2]) : lecture.length - 1;
      return route.fulfill({ status: range ? 206 : 200, body: lecture.subarray(from, to + 1), headers: {
        'Content-Type': 'video/webm', 'Accept-Ranges': 'bytes', 'Content-Length': String(to - from + 1),
        ...(range ? { 'Content-Range': `bytes ${from}-${to}/${lecture.length}` } : {}) } });
    }
    if (url.pathname === '/api/timedtext') {
      const video = youtubeVideos[url.searchParams.get('v')];
      const shared = video?.captions && (!video.proof || url.searchParams.get('pot'));
      const body = url.searchParams.get('kind') === 'asr' ? video?.asr : video?.captions;
      // The player's request crosses the network as YouTube's does; the companion waits for it.
      if (url.searchParams.get('pot')) await new Promise(resolve => setTimeout(resolve, 400));
      return route.fulfill({ contentType: 'application/json', body: shared && body ? body : '' });
    }
    return route.fulfill({ status: 404, body: '' });
  });
  const watch = await context.newPage();
  await watch.setViewportSize({ width: 1000, height: 700 });
  const watchURL = 'https://www.youtube.com/watch?v=fixture';
  await watch.goto(watchURL);
  await watch.waitForFunction(() => document.querySelector('video').readyState >= 1, null, { timeout: 10000 });
  const step = name => process.env.VIDEO_STEPS && console.log('video step:', name);
  step('loaded');
  const { targetInfos: watchTargets } = await browserCDP.send('Target.getTargets', { filter: [{ type: 'tab' }] });
  const watchTarget = watchTargets.find(target => target.url === watchURL);
  {
    // The toolbar gesture grants the companion this tab, as for the reading page above.
    await watch.bringToFront();
    const opened = new Promise((resolve, reject) => {
      setTimeout(() => reject(new Error('The toolbar action did not open its popup on the video.')), 10000);
      const changed = ({ targetInfo: info }) => {
        if (info.type !== 'page' || info.url !== origin + '/popup.html') return;
        browserCDP.off('Target.targetCreated', changed);
        browserCDP.off('Target.targetInfoChanged', changed);
        resolve(info);
      };
      browserCDP.on('Target.targetCreated', changed);
      browserCDP.on('Target.targetInfoChanged', changed);
    });
    await browserCDP.send('Extensions.triggerAction', { id: extension.id, targetId: watchTarget.targetId });
    await browserCDP.send('Target.closeTarget', { targetId: (await opened).targetId });
  }
  const watchTabId = await settings.evaluate(async () => (await chrome.tabs.query({ url: 'https://www.youtube.com/*' }))[0]?.id);
  const videoPopup = await popup(watchTabId);
  const watchAction = type => videoPopup.evaluate(async ({ type, tabId }) => {
    const result = await chrome.runtime.sendMessage({ type, tabId, language: 'en', meaningLanguage: 'en' });
    if (result.error) throw new Error(result.error);
  }, { type, tabId: watchTabId });
  step('granted');
  await watchAction('neoankiReadingStart');
  step('started');
  const subtitle = watch.locator('[data-neoanki-subtitle]');
  const seekTo = time => watch.locator('video').evaluate((video, time) => new Promise((resolve, reject) => {
    video.pause();
    setTimeout(() => reject(new Error('The video did not seek.')), 5000);
    video.addEventListener('seeked', resolve, { once: true });
    video.currentTime = time;
  }), time);
  await seekTo(4.2);
  await subtitle.filter({ hasText: 'Serendipity changed her plans.' }).waitFor().catch(async error => {
    console.error('Video overlay:', await watch.evaluate(() => ({ overlay: document.querySelector('[data-neoanki-video]')?.outerHTML,
      time: document.querySelector('video').currentTime })));
    throw error;
  });
  assert.equal(await watch.locator('.ytp-caption-window-container').isVisible(), false, 'YouTube\'s own captions give way to the subtitle line.');
  await watch.waitForFunction(() => Array.from(CSS.highlights.get('neoanki-new') || [], String).includes('Serendipity'));
  assert.equal(await watch.evaluate(() => Array.from(CSS.highlights.get('neoanki-new') || [], String).includes('description')), false,
    'Video mode reads the subtitle line, not the rest of the page.');
  const transcriptRequest = readingRequests.transcripts.at(-1);
  assert.deepEqual([transcriptRequest.language, transcriptRequest.tracks.length, transcriptRequest.tracks[0].kind], ['en', 1, 'captions']);
  await watch.screenshot({ path: path.join(results, 'video-subtitle.png') });

  // Opening a word pauses the video; mining it records the phrase once and saves its frame and audio.
  const wordPoint = await subtitle.evaluate(line => {
    const text = line.firstChild, range = document.createRange();
    range.setStart(text, 0); range.setEnd(text, 'Serendipity'.length);
    const rect = range.getBoundingClientRect();
    return { x: rect.left + rect.width / 2, y: rect.top + rect.height / 2 };
  });
  await watch.locator('video').evaluate(video => video.play());
  await watch.mouse.click(wordPoint.x, wordPoint.y);
  await watch.waitForFunction(() => document.querySelector('video').paused);
  const watchCDP = await context.newCDPSession(watch);
  const watchElement = async (role, name) => {
    const end = Date.now() + 10000;
    while (Date.now() < end) {
      const { nodes } = await watchCDP.send('Accessibility.getFullAXTree');
      const found = nodes.find(node => node.role?.value === role && node.name?.value === name
        && !node.properties?.some(property => property.name === 'disabled' && property.value?.value));
      if (found?.backendDOMNodeId) return found.backendDOMNodeId;
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    throw new Error(`${role}: ${name}`);
  };
  const watchTap = async (role, name) => {
    await watchCDP.send('DOM.focus', { backendNodeId: await watchElement(role, name) });
    await watch.keyboard.press('Enter');
  };
  await watchTap('button', 'Mine sentence');
  await watchElement('checkbox', 'Screenshot and audio');
  await watchCDP.send('DOM.focus', { backendNodeId: await watchElement('textbox', 'Meaning') });
  await watch.keyboard.press('ControlOrMeta+A');
  await watch.keyboard.type('a happy moment');
  const pausedAt = await watch.locator('video').evaluate(video => video.currentTime);
  await watchTap('button', 'Save cards');
  await watchElement('StaticText', 'Sentence mined with its screenshot and audio: its cards are in NeoAnki2.');
  await watch.screenshot({ path: path.join(results, 'video-mined.png') });
  // Saving closes the panel, and the video goes on from where the panel paused it.
  const restored = await watch.locator('video').evaluate(video => ({ paused: video.paused, time: video.currentTime }));
  assert.ok(!restored.paused && restored.time >= pausedAt - 0.3 && restored.time < pausedAt + 2,
    `Recording the phrase puts the player back as it was: ${JSON.stringify({ pausedAt, ...restored })}`);
  const mined = (await apiCall(settings, '/v1/items?limit=200')).data.find(item => item.source?.url === watchURL);
  assert.ok(mined, 'The set\'s source is the video\'s canonical link.');
  // Typing in the panel reaches the panel alone: the page's shortcuts neither took the spaces nor muted the video.
  assert.ok(JSON.stringify(mined.fields).includes('a happy moment'), 'The typed meaning keeps its spaces.');
  assert.equal(await watch.locator('video').evaluate(video => video.muted), false, 'Typing m in the panel does not mute the video.');
  assert.deepEqual(mined.source.locator, { kind: 'timestamp', seconds: 3 });
  assert.equal(mined.source.excerpt, 'Serendipity changed her plans.');
  const media = mined.fields.map(field => field.value).filter(value => value.type === 'media');
  assert.deepEqual(media.map(value => [value.kind, value.fileExtension]).sort(), [['audio', 'm4a'], ['image', 'jpg']]);
  const audio = await apiCall(settings, `/v1/media/${media.find(value => value.kind === 'audio').sha256}/metadata`);
  assert.ok(audio.byteSize > 1000, 'The phrase\'s audio was recorded.');

  // In-site navigation loads the next video's captions, through the player's own request when
  // YouTube wants its proof token; a video without captions in the language says so.
  await watch.evaluate(() => window.navigateTo('second'));
  await seekTo(1);
  await subtitle.filter({ hasText: 'The novel revealed a subtlety she had missed.' }).waitFor({ timeout: 15000 });
  // Each track's body comes from the player's request for that track, not another's.
  assert.deepEqual(readingRequests.transcripts.at(-1).tracks.map(track => [track.kind, JSON.parse(track.body).events[0].segs[0].utf8]),
    [['captions', 'The novel revealed a subtlety she had missed.'], ['recognized', 'the novel revealed a subtlety she had missed']]);
  await watch.evaluate(() => window.navigateTo('silent'));
  await watch.locator('[data-neoanki-ui] [role="status"]').filter({ hasText: 'This video has no captions in English.' }).waitFor({ timeout: 15000 });
  assert.equal(await subtitle.isVisible(), false);
  await watchAction('neoankiReadingStop');
  assert.equal(await watch.locator('[data-neoanki-video]').count(), 0, 'Stopping Reading Mode removes the subtitle line.');
  await videoPopup.close();
  await watch.close();
  console.log('PASS: YouTube video mining: subtitle line, underlines, panel pause, frame and audio, timestamp source, in-site navigation, proof-token captions, and no captions');

  await settings.evaluate(async () => { window.fixtureConfig = (await chrome.storage.local.get('config')).config; });
  await settings.locator('#disconnect').click();
  await settings.locator('#status').filter({ hasText: 'Disconnected.' }).waitFor();
  // Restore only the fixture's now-revoked credential to exercise stale-token recovery.
  await settings.evaluate(async () => { await chrome.storage.local.set({ config: window.fixtureConfig }); });
  const revokedPage = await popup();
  await revokedPage.locator('#status.error').filter({ hasText: 'revoked or expired' }).waitFor();
  assert.equal(await revokedPage.locator('#reading-toggle').isDisabled(), true);
  assert.equal(await revokedPage.locator('#connect').isVisible(), true, 'Revoked access offers Settings.');
  await revokedPage.close();
  console.log('PASS: revoked access shows an actionable error and disables Start');

  fixture.stdin.end(); await once(fixture, 'exit');
  const offline = await popup();
  await offline.locator('#status.error').filter({ hasText: 'Could not reach NeoAnki2' }).waitFor();
  assert.equal(await offline.locator('#reading-toggle').isDisabled(), true);
  assert.deepEqual(failures, [], 'No uncaught extension-page errors.');
  console.log('PASS: offline recovery and no uncaught extension errors');
  console.log(`Screenshots: ${results}`);
} catch (error) {
  if (context) {
    const cdp = await context.browser().newBrowserCDPSession();
    console.error('Targets:', (await cdp.send('Target.getTargets', { filter: [{}] })).targetInfos.map(({ type, url }) => ({ type, url })));
    for (const page of context.pages()) {
      if (page.url().startsWith('chrome-extension://')) {
        console.error('Extension status:', await page.locator('#status').textContent().catch(() => 'unavailable'));
        await page.screenshot({ path: path.join(results, `failure-${context.pages().indexOf(page)}.png`) }).catch(() => {});
      }
    }
  }
  throw error;
} finally {
  if (context) await context.close();
  if (fixture && fixture.exitCode === null) {
    fixture.stdin.end();
    const deadline = setTimeout(() => fixture.kill('SIGTERM'), 3000);
    await once(fixture, 'exit'); clearTimeout(deadline);
  }
  if (sourceServer) await new Promise(resolve => sourceServer.close(resolve));
  await rm(temporary, { recursive: true, force: true });
}
