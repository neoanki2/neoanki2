import assert from 'node:assert/strict';
import { spawn, execFileSync } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, mkdir, rm } from 'node:fs/promises';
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
const BASIC_TYPE = 'a2000001-0000-4000-8000-000000000001';
const BACK_FIELD = 'a2000001-0002-4000-8000-000000000001';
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
    if (request.url.startsWith('/creator')) {
      response.end(`<!doctype html><html lang="en"><title>Photosynthesis notes</title><main>
        <p id="science">In the <span id="organelle">thylakoid</span> membrane of every leaf, <span id="pigment">chlorophyll</span> absorbs mostly blue and red light. Green light is reflected.</p>
        <p id="spanish" lang="es">Por la mañana, la <em id="luz">luz</em> del sol entra por la ventana.</p>
      </main></html>`);
      return;
    }
    response.end(`<!doctype html><html lang="en"><title>Vocabulary reading</title><p id="word">serendipity</p><p id="unicode">їжак 🦔</p><p id="surrogate"></p><script>document.getElementById('surrogate').textContent = 'cats \\uD83D dogs';</script><p id="contextual">The novel revealed a <em>subtlety</em> she had missed.</p><p id="fortunate">A <em>serendipitous</em> meeting changed her plans. Then she left.</p><p id="bank">bank</p><p id="name">Zorblax</p><p id="count">Chapter 42</p><p id="inflected">Lanterns glowed.</p><p>${bulkWords.join(' ')}</p><p id="railing" lang="uk">Степан стояв за <em>поруччям</em> на палубі.</p><p id="sooty" lang="uk">На столі стояв <em>кіптявий</em> чайник.</p><p id="missing-word" lang="uk">Його огорнула <em>млость</em>.</p><p id="dictionary-only" lang="uk"><em>чередою</em>.</p><p id="japanese" lang="ja">下人は<em>云った</em>。</p><textarea id="input">selected phrase</textarea><button id="focus">Focus</button></html>`);
  });
  sourceServer.listen(0, '127.0.0.1'); await once(sourceServer, 'listening');
  const sourceURL = `http://127.0.0.1:${sourceServer.address().port}/watch?v=fixture`;
    context = await chromium.launchPersistentContext(path.join(temporary, 'profile'), {
    channel: 'chromium', headless: true,
    args: [`--disable-extensions-except=${extensionPath}`, `--load-extension=${extensionPath}`, '--enable-unsafe-extension-debugging'],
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
  const readingRequests = { analysis: [], lookups: [], placements: [] };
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
  assert.deepEqual(grant.scopes.sort(), ['items.write', 'known-words.read', 'known-words.write', 'library.read', 'vocabulary.read']);
  console.log('PASS: real-origin pairing and authenticated dictionary/deck reads');

  const source = await context.newPage();
  await source.goto(sourceURL);
  const { targetInfos } = await browserCDP.send('Target.getTargets', { filter: [{ type: 'tab' }] });
  const targetInfo = targetInfos.find(target => target.url === sourceURL);
  assert.ok(targetInfo, `Source tab target missing: ${JSON.stringify(targetInfos.map(({ type, url }) => ({ type, url })))}`);
  let selectedText = '';
  async function select(selector) {
    await source.bringToFront();
    selectedText = await source.locator(selector).evaluate(element => {
      if (element.tagName === 'TEXTAREA') { element.focus(); element.setSelectionRange(0, 8); return element.value.slice(0, 8); }
      document.activeElement?.blur();
      const range = document.createRange(); range.selectNodeContents(element);
      window.getSelection().removeAllRanges(); window.getSelection().addRange(range);
      return window.getSelection().toString();
    });
  }
  async function popup(ready = true) {
    const previous = await settings.evaluate(async () => (await chrome.storage.local.get('draft')).draft);
    await source.bringToFront();
    const targetReady = new Promise((resolve, reject) => {
      const changed = ({ targetInfo }) => {
        if (targetInfo.type === 'page' && targetInfo.url === origin + '/popup.html') {
          cleanup(); resolve(targetInfo);
        }
      };
      const timer = setTimeout(() => { cleanup(); reject(new Error('The toolbar action did not expose its popup target.')); }, 10000);
      function cleanup() {
        clearTimeout(timer);
        browserCDP.off('Target.targetCreated', changed);
        browserCDP.off('Target.targetInfoChanged', changed);
      }
      browserCDP.on('Target.targetCreated', changed);
      browserCDP.on('Target.targetInfoChanged', changed);
    });
    targetReady.catch(() => {});
    await browserCDP.send('Extensions.triggerAction', { id: extension.id, targetId: targetInfo.targetId });
    const actionPopup = await targetReady;
    // Action popups currently lack the browserContextId Playwright needs to
    // expose a Page. Observe their real activeTab capture in durable storage,
    // then drive the same unmodified popup document in a constrained normal tab.
    await waitForStored(settings, 'draft', 'front', previous?.front || previous?.back || previous?.pending ? previous.front : selectedText);
    await browserCDP.send('Target.closeTarget', { targetId: actionPopup.targetId });
    const page = await context.newPage();
    await page.setViewportSize({ width: 380, height: 600 });
    await page.goto(origin + '/popup.html');
    if (ready) await page.locator('#save:not(:disabled)').waitFor();
    return page;
  }
  async function discardStoredDraft() {
    await settings.evaluate(async () => {
      const { writeState } = await import('./storage.js');
      await writeState({ draft: null });
    });
  }
  await select('#word');
  assert.equal(selectedText, 'serendipity', 'The fixture has a real DOM selection before the toolbar invocation.');
  let card = await popup();
  assert.equal(await card.locator('#front').inputValue(), 'serendipity');
  await card.waitForFunction(() => document.getElementById('back').value.includes('Finding something good by chance.'));
  assert.match(await card.locator('#back').inputValue(), /ˌserənˈdɪpəti/);
  const deckId = await card.locator('#deck option').nth(1).getAttribute('value');
  await card.locator('#deck').selectOption(deckId);
  await card.screenshot({ path: path.join(results, 'popup-light.png') });
  await card.emulateMedia({ colorScheme: 'dark' });
  await card.screenshot({ path: path.join(results, 'popup-dark.png') });
  await card.locator('#save').click();
  await card.locator('#status').filter({ hasText: 'Card saved' }).waitFor();
  assert.equal(await card.evaluate(async () => (await chrome.storage.local.get('draft')).draft.source.url), sourceURL,
    'The same popup retains its source for another manually entered card.');
  let items = (await apiCall(settings, '/v1/items?limit=200')).data;
  assert.equal(items.length, 1);
  assert.equal(items[0].deckId, deckId);
  assert.equal(items[0].cardIds.length, 1);
  assert.equal(items[0].source.title, 'Vocabulary reading');
  assert.equal(items[0].source.url, sourceURL);
  assert.ok(!items[0].fields.some(field => field.value.text?.includes('Source:')), 'The page is kept as the source, not field text.');
  const studyCard = await apiCall(settings, `/v1/cards/${items[0].cardIds[0]}`);
  assert.equal(studyCard.itemId, items[0].id);
  assert.equal(studyCard.isSuspended, false);
  await card.close();
  console.log('PASS: toolbar activeTab gesture → selected text → offline dictionary → one studyable card with source');

  await select('#unicode'); card = await popup();
  assert.equal(await card.locator('#front').inputValue(), 'їжак 🦔');
  assert.equal(await card.locator('#deck').inputValue(), deckId, 'Last deck is remembered.');
  await card.waitForFunction(() => document.getElementById('back').value.includes('A hedgehog.'));
  await card.locator('#back').fill('My own translation 🦔');
  // Wait for the observable storage write before destroying the popup.
  await waitForStored(card, 'draft', 'back', 'My own translation 🦔');
  await card.close(); card = await popup();
  assert.equal(await card.locator('#back').inputValue(), 'My own translation 🦔');
  await card.locator('#suggestions button').first().waitFor();
  await card.locator('#back').fill('');
  await card.locator('#suggestions button').first().click();
  assert.match(await card.locator('#back').inputValue(), /A hedgehog\./);
  await card.locator('#back').fill('My own translation 🦔');
  await card.locator('#front').fill('bank');
  await card.locator('#suggestions button').first().waitFor();
  assert.equal(await card.locator('#suggestions button').count(), 2);
  const saveBounds = await card.locator('#save').boundingBox();
  assert.ok(saveBounds.y + saveBounds.height <= 600, 'Save remains visible within Chrome’s popup height cap.');
  assert.equal(await card.locator('#back').inputValue(), 'My own translation 🦔');
  await card.locator('#suggestions button').first().click();
  await card.locator('#lookup-status').filter({ hasText: 'has edits' }).waitFor();
  await card.locator('#back').fill('');
  await card.locator('#suggestions button').first().click();
  assert.match(await card.locator('#back').inputValue(), /^bank/);
  await card.close(); await discardStoredDraft();
  console.log('PASS: Unicode, remembered deck, draft restoration, ambiguity, and preserved manual edits');

  // Abort the browser response after the real server has committed the card.
  await select('#unicode'); card = await popup();
  await card.waitForFunction(() => document.getElementById('back').value.includes('A hedgehog.'));
  const committed = deferred();
  const dropAfterCommit = async route => {
    const response = await route.fetch();
    assert.equal(response.status(), 201);
    committed.resolve();
    await route.abort('failed');
  };
  await context.route(base + '/v1/items', dropAfterCommit);
  await card.locator('#save').click(); await committed.promise;
  await card.locator('#status').filter({ hasText: 'Your draft is kept' }).waitFor();
  assert.equal((await apiCall(settings, '/v1/items?limit=200')).data.length, 2);
  await card.close(); await context.unroute(base + '/v1/items', dropAfterCommit);
  card = await popup();
  assert.equal(await card.locator('#front').isDisabled(), true);
  assert.equal(await card.locator('#save').textContent(), 'Retry save');
  await card.locator('#save').click();
  await card.locator('#status').filter({ hasText: 'Card saved' }).waitFor();
  items = (await apiCall(settings, '/v1/items?limit=200')).data;
  assert.equal(items.length, 2, 'Retry after popup destruction must not duplicate a committed item.');
  await card.close();
  console.log('PASS: lost POST response and popup destruction retry without duplicate items/cards');

  await select('#word'); card = await popup();
  await card.waitForFunction(() => document.getElementById('back').value.includes('Finding something good by chance.'));
  const rejectInvalid = route => route.fulfill({ status: 422, contentType: 'application/problem+json',
    body: JSON.stringify({ detail: 'Choose another destination deck.' }) });
  await context.route(base + '/v1/items', rejectInvalid);
  await card.locator('#save').click();
  await card.locator('#status').filter({ hasText: 'Choose another destination deck' }).waitFor();
  await card.locator('#front:not(:disabled)').waitFor();
  assert.equal(await card.locator('#front').inputValue(), 'serendipity');
  assert.match(await card.locator('#back').inputValue(), /Finding something good/);
  await context.unroute(base + '/v1/items', rejectInvalid);
  await card.locator('#save').click();
  await card.locator('#status').filter({ hasText: 'Card saved' }).waitFor();
  await card.close();
  console.log('PASS: definite rejected save preserves authored fields and allows correction after absence check');

  await settings.locator('#pack').selectOption('');
  await waitForStored(settings, 'config', 'packId', '');
  await select('#input'); card = await popup();
  assert.equal(await card.locator('#front').inputValue(), 'selected');
  await card.locator('#lookup-status').filter({ hasText: 'No dictionary selected' }).waitFor();
  await card.locator('#back').fill('Manual answer');
  await card.locator('#save').click();
  await card.locator('#status').filter({ hasText: 'Card saved' }).waitFor();
  await card.close();
  console.log('PASS: editable-field selection and manual cards without a dictionary');

  // The Basic compatibility failure is a read-only response fixture, not a library mutation.
  const missingBasic = route => route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ data: [], page: { limit: 200 } }) });
  await context.route(base + '/v1/item-types?*', missingBasic);
  card = await popup(false);
  await card.locator('#status').filter({ hasText: 'Basic item type' }).waitFor();
  assert.equal(await card.locator('#save').isDisabled(), true);
  await card.close(); await context.unroute(base + '/v1/item-types?*', missingBasic);
  await discardStoredDraft();

  // Reading Mode uses the pack for meanings and dictionary forms; "bank" has two meanings.
  await settings.locator('#pack').selectOption('companion-fixture');
  await waitForStored(settings, 'config', 'packId', 'companion-fixture');
  await select('#word');
  const reading = await popup();
  const readingAction = (type, language = 'en', meaningLanguage = language) => reading.evaluate(async ({ type, language, meaningLanguage, sourceURL }) => {
    const tabs = await chrome.tabs.query({});
    const sourceTab = tabs.find(tab => tab.url?.startsWith(new URL(sourceURL).origin));
    if (!sourceTab) throw new Error('The toolbar gesture did not grant source-tab access.');
    const result = await chrome.runtime.sendMessage({ type, tabId: sourceTab.id, language, meaningLanguage });
    if (result.error) throw new Error(result.error);
    return result.value;
  }, { type, language, meaningLanguage, sourceURL });
  assert.equal(await source.evaluate(() => CSS.highlights.has('neoanki-unassessed')), false);
  // An app without Reading analysis is told to update; the companion has no fallback.
  const realMeta = await apiCall(settings, '/v1/meta');
  assert.ok(realMeta.capabilities.includes('reading.analysis'), 'The fixture app advertises Reading analysis.');
  const outdatedMeta = route => route.fulfill({ status: 200, contentType: 'application/json',
    body: JSON.stringify({ ...realMeta, capabilities: realMeta.capabilities.filter(value => value !== 'reading.analysis') }) });
  await context.route(base + '/v1/meta', outdatedMeta);
  await assert.rejects(readingAction('neoankiReadingStart'), /Error: Update NeoAnki2 to use Reading Mode\.$/m);
  await context.unroute(base + '/v1/meta', outdatedMeta);
  assert.equal(await source.evaluate(() => CSS.highlights.has('neoanki-unassessed')), false, 'Nothing is underlined without the app.');
  await readingAction('neoankiReadingStart');
  await source.waitForFunction(() => CSS.highlights.get('neoanki-unassessed')?.size > 0);
  const sourceCDP = await context.newCDPSession(source);
  async function axElement(role, name) {
    const end = Date.now() + 5000;
    let element;
    while (Date.now() < end && !element) {
      const { nodes } = await sourceCDP.send('Accessibility.getFullAXTree');
      element = nodes.find(node => node.role?.value === role && node.name?.value === name
        && !node.properties?.some(property => property.name === 'disabled' && property.value?.value));
      if (!element) await source.waitForFunction(() => CSS.highlights.has('neoanki-unassessed'));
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
  const underlines = ['neoanki-unassessed', 'neoanki-unfamiliar', 'neoanki-learning'];
  const underlined = (word, expected = true, names = underlines) => source.waitForFunction(({ word, expected, names }) =>
    names.some(name => Array.from(CSS.highlights.get(name) || [], String).includes(word)) === expected, { word, expected, names });
  async function badgeText() {
    const { nodes } = await sourceCDP.send('Accessibility.getFullAXTree');
    return nodes.map(node => node.name?.value || '').find(name => name.startsWith('Reading · '));
  }
  await source.locator('#word').evaluate(element => document.getSelection().removeAllRanges());
  await source.locator('#word').click({ position: { x: 14, y: 10 } });
  await tap('button', 'I know this');
  await source.waitForFunction(() => !Array.from(CSS.highlights.get('neoanki-unassessed') || [], String).includes('serendipity'));
  let known = (await apiCall(settings, '/v1/known-words?language=en')).data;
  assert.equal(known.find(row => row.term.expression === 'serendipity').judgment, 'known');
  await tap('button', 'Undo');
  await source.waitForFunction(() => Array.from(CSS.highlights.get('neoanki-unassessed') || [], String).includes('serendipity'));
  known = (await apiCall(settings, '/v1/known-words?language=en')).data;
  assert.ok(!known.some(row => row.term.expression === 'serendipity' && row.judgment === 'known'));
  await underlined('42', false);
  assert.match(await badgeText(), /\d+% known · \d+ new/, 'The badge shows page coverage.');
  // A lone UTF-16 surrogate (a split emoji) goes to the app as U+FFFD, so the block's words are
  // underlined at their own offsets rather than the whole batch being rejected.
  await underlined('dogs');
  assert.deepEqual(await source.evaluate(() => Array.from(CSS.highlights.get('neoanki-unassessed'))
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

  // "Create card" opens the in-page Card Creator with the word, its sentence, and the panel's meaning.
  async function sourceValue(role, name) {
    const { object: { objectId } } = await sourceCDP.send('DOM.resolveNode', { backendNodeId: await axElement(role, name) });
    return (await sourceCDP.send('Runtime.callFunctionOn', { objectId, returnByValue: true,
      functionDeclaration: 'function () { return this.value; }' })).result.value;
  }
  await source.keyboard.press('Escape');
  await source.locator('#fortunate em').click();
  const fortunate = 'Happening by a fortunate chance.';
  await axElement('StaticText', fortunate);
  const itemsBeforeCreator = (await apiCall(settings, '/v1/items?limit=200')).data;
  await tap('button', 'Create card');
  await axElement('dialog', 'Card Creator');
  assert.equal(await sourceValue('textbox', 'Selection'), 'serendipitous');
  assert.equal(await sourceValue('textbox', 'Sentence'), 'A serendipitous meeting changed her plans.');
  assert.equal(await sourceValue('textbox', 'Meaning'), fortunate);
  await tap('button', 'Create card');
  await axElement('StaticText', 'Added to Unassigned.');
  const readingCards = (await apiCall(settings, '/v1/items?limit=200')).data
    .filter(item => !itemsBeforeCreator.some(earlier => earlier.id === item.id));
  assert.equal(readingCards.length, 1, 'Create card adds exactly one item.');
  const [readingCard] = readingCards;
  assert.equal(readingCard.itemTypeId, BASIC_TYPE);
  assert.equal(readingCard.cardIds.length, 1);
  assert.deepEqual(readingCard.fields.map(field => field.value.text), ['serendipitous', fortunate]);
  assert.equal(readingCard.source.title, 'Vocabulary reading');
  assert.equal(readingCard.source.url, sourceURL);
  assert.deepEqual(readingCard.source.locator, { kind: 'textQuote', prefix: 'A ', exact: 'serendipitous',
    suffix: ' meeting changed her plans. Then she left.'.slice(0, 32) });
  await tap('button', 'Dismiss');
  await underlined('serendipitous', true, ['neoanki-unassessed']);

  // A word with several meanings is known as a whole; choosing a meaning is only for card sets.
  await source.keyboard.press('Escape');
  await source.locator('#bank').click({ position: { x: 10, y: 10 } });
  await tap('button', 'I know this');
  await underlined('bank', false);
  known = (await apiCall(settings, '/v1/known-words?language=en&expression=bank')).data;
  assert.ok(known.some(row => !row.term.sense && row.judgment === 'known'), 'The judgment is saved without a meaning.');
  assert.ok(known.every(row => row.expressionState === 'known'));

  // A plain click on a known word opens nothing; Option/Alt-click reopens it.
  await source.keyboard.press('Escape');
  await source.locator('#bank').click({ position: { x: 10, y: 10 }, modifiers: ['Alt'] });
  await tap('button', 'Remove from Known');
  await underlined('bank', true, ['neoanki-unfamiliar']);

  // Hold both background reads so Ignore must work as soon as the panel opens.
  const panelReads = [`${base}/v1/decks?limit=200`, `${base}/v1/known-words?language=en&expression=Zorblax&limit=200`];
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
      'Ignore is enabled while deck and word details are still loading.');
    await tap('button', 'Ignore');
    await underlined('Zorblax', false);
    known = (await apiCall(settings, '/v1/known-words?language=en&expression=zorblax')).data;
    assert.equal(known.find(row => !row.term.sense)?.judgment, 'ignored');
    await tap('button', 'Undo');
    await underlined('Zorblax', true, ['neoanki-unassessed']);
    known = (await apiCall(settings, '/v1/known-words?language=en&expression=zorblax')).data;
    assert.ok(!known.some(row => row.judgment === 'ignored'), 'Undo works while the panel reads are still held.');
    await tap('button', 'Ignore');
    await underlined('Zorblax', false);
  } finally {
    releasePanelReads.resolve();
    for (const url of panelReads) await context.unroute(url, holdPanelRead);
  }

  await source.keyboard.press('Escape');
  await source.locator('#contextual em').click();
  await tap('button', 'Create card set');
  assert.equal(await composerDeck(), '', 'Reading Mode starts with no saved deck for English.');
  assert.equal(await composerDeck(deckId), deckId);
  await waitForStored(settings, 'card-set-deck:en', null, deckId);
  await sourceCDP.send('DOM.focus', { backendNodeId: await axElement('textbox', 'Meaning') });
  await source.keyboard.type('a fine distinction');
  await tap('button', 'Create card set');
  // A new card set leaves the word Not known; its first review makes it Learning.
  await source.waitForFunction(() => Array.from(CSS.highlights.get('neoanki-unfamiliar') || [], String).includes('subtlety'));
  const sets = (await apiCall(settings, '/v1/items?limit=200')).data.filter(item => item.cardIds.length === 2);
  assert.equal(sets.length, 1);
  assert.equal(sets[0].deckId, deckId);
  // Review it now; the next Reading Mode refresh shows it as Learning.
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
  await underlined('evergreen', true, ['neoanki-unassessed']);
  known = (await apiCall(settings, '/v1/known-words?language=en&expression=evergreen')).data;
  assert.equal(known.length, 0, 'Preview choices are saved only on confirmation.');
  const restRequest = readingRequests.analysis.findLast(body => body.restOfPage);
  assert.ok(restRequest?.restOfPage.touched.includes('serendipity'), 'Mark the rest asks the app, leaving out opened words.');
  assert.ok(restRequest.blocks.some(block => block.text.includes('evergreen')));
  await tap('button', 'Apply changes');
  await underlined('revealed', false);
  await underlined('evergreen', false);
  await underlined('serendipity', true, ['neoanki-unassessed']);
  await underlined('subtlety', true, ['neoanki-learning']);
  await underlined('bank', true, ['neoanki-unfamiliar']);
  known = (await apiCall(settings, '/v1/known-words?language=en')).data;
  const judgment = word => known.find(row => !row.term.sense && row.term.expression === word)?.judgment;
  assert.equal(judgment('revealed'), 'known');
  assert.equal(judgment('dogs'), 'known');
  await underlined('dogs', false);
  assert.deepEqual(readingRejections, [], 'The app accepts every Reading request.');
  assert.equal(judgment('pathway'), 'known', 'Keep restores the word to the known portion of the batch.');
  assert.equal(judgment('evergreen'), 'ignored', 'Ignore saves the word as ignored, even at the end of the full list.');
  await tap('button', 'Undo');
  await underlined('revealed', true, ['neoanki-unassessed']);
  await underlined('evergreen', true, ['neoanki-unassessed']);
  known = (await apiCall(settings, '/v1/known-words?language=en')).data;
  assert.equal(judgment('revealed'), undefined);
  assert.equal(judgment('evergreen'), undefined, 'The same Undo restores both statuses.');
  await source.goto(new URL('/next', sourceURL).href);
  await source.waitForFunction(() => Array.from(CSS.highlights.get('neoanki-learning') || [], String).includes('subtlety'));
  // On English pages a regular inflection of a known word is known, without any pack form.
  await underlined('Lanterns', true, ['neoanki-unassessed']);
  await apiCall(settings, '/v1/known-words/judgments', { method: 'POST', key: crypto.randomUUID(),
    body: { term: { language: 'en', expression: 'lantern' }, judgment: 'known' } });
  await source.reload();
  await source.waitForFunction(() => Array.from(CSS.highlights.get('neoanki-learning') || [], String).includes('subtlety'));
  await underlined('Lanterns', false);
  await underlined('glowed', true, ['neoanki-unassessed']);
  await readingAction('neoankiReadingStop');
  await source.waitForFunction(() => ['unassessed', 'unfamiliar', 'learning'].every(state => !CSS.highlights.has(`neoanki-${state}`)));
  await readingAction('neoankiReadingStart', 'uk');
  await underlined('кіптявий');
  await source.locator('#sooty em').click();
  await axElement('StaticText', 'Який коптить.');
  await tap('button', 'Create card set');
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
  await tap('button', 'Create card set');
  await axElement('StaticText', `Cloze hint · ${definition}`);
  assert.equal(await composerDeck(), '', 'A new learning language starts unassigned.');
  const ukrainianDeck = (await apiCall(settings, '/v1/decks')).data.find(value => value.name === 'Ukrainian vocabulary');
  assert.ok(ukrainianDeck);
  assert.equal(await composerDeck(ukrainianDeck.id), ukrainianDeck.id);
  await waitForStored(settings, 'card-set-deck:uk', null, ukrainianDeck.id);
  await axElement('StaticText', 'Cloze preview: Степан стояв за […] на палубі.');
  assert.equal(await composerChoice('Dictionary example for Cloze', '0'), '0');
  await axElement('StaticText', 'Cloze preview: […] блищало на сонці.');
  await tap('button', 'Create card set');
  await underlined('поруччям', true, ['neoanki-unfamiliar']); // Not known until its first review.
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
  await tap('button', 'Create card set');
  await axElement('StaticText', 'Cloze preview: Події тяглися […].');
  await tap('button', 'Create card set');
  await underlined('чередою', true, ['neoanki-unfamiliar']); // Not known until its first review.
  const dictionarySet = (await apiCall(settings, '/v1/items?limit=200')).data.find(item => item.cardIds.length === 2
    && item.fields.some(field => field.value.text === 'чередою'));
  assert.ok(dictionarySet && setValues(dictionarySet).some(field => field.value.text === 'СУМ-11 · (Тестовий автор, 19)'));
  await source.locator('#missing-word em').click();
  await axElement('StaticText', 'No definition found. You can enter one in the card set.');
  await tap('button', 'Create card set');
  await axElement('StaticText', 'Cloze preview: Його огорнула […].');
  assert.equal(await composerDeck(), ukrainianDeck.id, 'Another Ukrainian card set defaults to the last picked deck.');
  assert.equal(await composerDeck(''), '');
  await waitForStored(settings, 'card-set-deck:uk', null, '');
  await tap('button', 'Back');
  await tap('button', 'Create card set');
  assert.equal(await composerDeck(), '', 'Unassigned is remembered even before saving.');
  await readingAction('neoankiReadingStop');
  // Japanese: segmenter pieces join into dictionary words (下|人 → 下人, 云|っ|た → 云った); the
  // particle は is not underlined; the conjugation's meaning and saved lemma come from 云う.
  await readingAction('neoankiReadingStart', 'ja', 'en');
  await underlined('下人');
  await underlined('云った');
  for (const piece of ['下', '人', '云', 'っ', 'は']) await underlined(piece, false);
  await source.locator('#japanese em').click();
  await axElement('StaticText', 'To say.');
  await tap('button', 'I know this');
  await underlined('云った', false);
  const japanese = (await apiCall(settings, '/v1/known-words?language=ja')).data;
  assert.deepEqual(japanese.map(row => [row.term.expression, row.term.lemma, row.judgment]), [['云った', '云う', 'known']]);
  await source.keyboard.press('Escape');
  await readingAction('neoankiReadingStop');
  await readingAction('neoankiReadingStart');
  await underlined('subtlety', true, ['neoanki-learning']);
  await source.locator('#contextual em').click();
  await tap('button', 'Create card set');
  assert.equal(await composerDeck(), deckId, 'Returning to English restores its own deck.');
  await readingAction('neoankiReadingStop');
  await reading.close();

  // "Estimate my level" in Settings: the app picks how many top words to mark from the ticked
  // samples (POST /v1/reading/placements) and lists them; one undoable batch marks them.
  await settings.bringToFront();
  await settings.locator('#placement:not([hidden])').waitFor();
  await settings.locator('#placement-language').selectOption('uk');
  await settings.locator('#placement-start').click();
  await settings.locator('#placement-status').filter({ hasText: 'Tick every word you know' }).waitFor();
  const samples = settings.locator('#placement-bands input[type="checkbox"]');
  assert.deepEqual((await samples.evaluateAll(boxes => boxes.map(box => box.value))).sort(), ['кни́жка', 'ха́та']);
  await samples.first().check();
  await settings.locator('#placement-band-0').filter({ hasText: 'You know 1 of 2.' }).waitFor();
  assert.equal(await settings.locator('#placement-mark').isHidden(), true, 'Half of a band known marks nothing.');
  await samples.nth(1).check();
  await settings.locator('#placement-mark').filter({ hasText: 'Mark the top 2 words as known' }).waitFor();
  await settings.locator('#placement-mark').click();
  await settings.locator('#placement-status').filter({ hasText: 'Marked 2 words as known.' }).waitFor();
  const placed = (await apiCall(settings, '/v1/known-words?language=uk')).data.filter(row => row.origin !== 'archivedReviews');
  assert.deepEqual(placed.filter(row => ['книжка', 'хата'].includes(row.term.expression))
    .map(row => [row.term.expression, row.term.lemma, row.judgment]).sort(),
    [['книжка', 'кни́жка', 'known'], ['хата', 'ха́та', 'known']], 'Placement saves each word without stress marks, with its lemma.');
  await settings.locator('#placement-undo').click();
  await settings.locator('#placement-status').filter({ hasText: 'Undone.' }).waitFor();
  const unplaced = (await apiCall(settings, '/v1/known-words?language=uk')).data;
  assert.ok(!unplaced.some(row => ['книжка', 'хата'].includes(row.term.expression) && row.judgment === 'known'));
  assert.ok(readingRequests.placements.length >= 2 && readingRequests.placements.every(body => body.language === 'uk'
    && body.packId === 'companion-fixture'), 'Estimate my level asks POST /v1/reading/placements.');
  console.log('PASS: Estimate my level through the app’s placement, and Undo');
  console.log('PASS: opt-in Reading Mode, mark and undo, meanings, Ignore, Option-click, mark the rest, Create card, Cloze set, navigation, English inflections, Japanese conjugations, and cleanup');

  {
  // Card Creator release conditions (Milestone 1). Everything runs headless
  // against the fixture; no keyboard shortcut or desktop interaction is needed:
  // the popup button and the commands share `neoankiCreatorCommand`.
  await settings.bringToFront();
  await settings.locator('#pack').selectOption('companion-fixture');
  await waitForStored(settings, 'config', 'packId', 'companion-fixture');
  const creatorURL = `${new URL(sourceURL).origin}/creator`;
  let creator = await context.newPage();
  await creator.goto(creatorURL);
  let creatorCDP = await context.newCDPSession(creator);
  async function creatorNode(role, name, { present = true } = {}) {
    const end = Date.now() + 8000;
    for (;;) {
      const { nodes } = await creatorCDP.send('Accessibility.getFullAXTree');
      const found = nodes.find(node => node.role?.value === role && node.name?.value === name
        && !node.properties?.some(property => property.name === 'disabled' && property.value?.value));
      if (Boolean(found) === present) return found?.backendDOMNodeId;
      if (Date.now() >= end) {
        const shown = nodes.filter(node => node.role?.value === 'StaticText' && node.name?.value).map(node => node.name.value).slice(-40);
        assert.fail(`${present ? 'Missing' : 'Unexpected'} ${role}: ${name}. Shown: ${shown.join(' | ')}`);
      }
      await new Promise(resolve => setTimeout(resolve, 100));
    }
  }
  async function creatorTap(name) {
    await creatorCDP.send('DOM.focus', { backendNodeId: await creatorNode('button', name) });
    await creator.keyboard.press('Enter');
  }
  // Cancel and Close hide the panel; wait until it is gone before the next step.
  async function closeCreator(name = 'Cancel') {
    await creatorTap(name);
    await creatorNode('dialog', 'Card Creator', { present: false });
  }
  async function creatorValue(role, name, value = null) {
    const { object: { objectId } } = await creatorCDP.send('DOM.resolveNode', { backendNodeId: await creatorNode(role, name) });
    const { result } = await creatorCDP.send('Runtime.callFunctionOn', { objectId, arguments: [{ value }], returnByValue: true,
      functionDeclaration: `function (value) {
        if (value !== null) {
          this.value = value;
          this.dispatchEvent(new Event('input', { bubbles: true }));
          this.dispatchEvent(new Event('change', { bubbles: true }));
        }
        return this.value;
      }` });
    return result.value;
  }
  async function openCreatorFields() {
    await creatorCDP.send('DOM.focus', { backendNodeId: await creatorNode('DisclosureTriangle', 'Fields') });
    await creator.keyboard.press('Enter');
  }
  async function selectInCreator(selector) {
    await creator.bringToFront();
    return creator.locator(selector).evaluate(element => {
      const range = document.createRange(); range.selectNodeContents(element);
      window.getSelection().removeAllRanges(); window.getSelection().addRange(range);
      return window.getSelection().toString();
    });
  }
  const creatorCommand = command => settings.evaluate(async ({ command, creatorURL }) => {
    const [tab] = await chrome.tabs.query({ url: `${creatorURL}*` });
    const result = await chrome.runtime.sendMessage({ type: 'neoankiCreatorCommand', command, tabId: tab.id });
    if (result.error) throw new Error(result.error);
    return result.value;
  }, { command, creatorURL });
  // Every item, paging past 200, so new items are found by id rather than by count.
  const allItems = () => settings.evaluate(async () => {
    const { allPages, makeAPI } = await import('./core.js');
    const { readState } = await import('./storage.js');
    return allPages(makeAPI((await readState()).config), '/v1/items');
  });
  const added = (before, after) => after.filter(item => !before.some(earlier => earlier.id === item.id));
  const sameIds = (a, b) => assert.deepEqual(a.map(item => item.id).sort(), b.map(item => item.id).sort());
  const storedPending = () => settings.evaluate(async () => Object.entries(await chrome.storage.local.get(null))
    .filter(([key]) => key.startsWith('creator-pending:'))
    .map(([key, value]) => ({ id: key.slice('creator-pending:'.length), method: value.method, itemId: value.body?.id, title: value.title })));
  const decks = await apiCall(settings, '/v1/decks?limit=200');
  const scienceDeck = decks.data.find(deck => deck.name === 'Wonders of science');
  const spanishDeck = decks.data.find(deck => deck.name === 'Vida en español');

  // Science, Edit first, then One-Click: the creator opens prefilled, remembers
  // the deck for English pages, and One-Click then creates with no panel.
  await selectInCreator('#pigment');
  await creatorCommand('open-card-creator');
  await creatorNode('dialog', 'Card Creator');
  assert.equal(await creatorValue('textbox', 'Selection'), 'chlorophyll');
  assert.equal(await creatorValue('textbox', 'Meaning'), 'The green pigment that lets plants absorb light.');
  assert.equal(await creatorValue('textbox', 'Sentence'), 'In the thylakoid membrane of every leaf, chlorophyll absorbs mostly blue and red light.');
  assert.equal(await creatorValue('combobox', 'Card setup'), BASIC_TYPE);
  await creatorValue('combobox', 'Deck', scienceDeck.id);
  await closeCreator();
  let before = await allItems();
  await selectInCreator('#pigment');
  await creatorCommand('open-card-creator');
  await creatorValue('combobox', 'Deck', scienceDeck.id);
  await creatorTap('Create card');
  await creatorNode('StaticText', 'Added to Wonders of science.');
  let fresh = added(before, await allItems());
  assert.equal(fresh.length, 1);
  const [created] = fresh;
  assert.ok(created.fields.some(field => field.value.text === 'chlorophyll'));
  assert.equal(created.deckId, scienceDeck.id);
  assert.equal(created.cardIds.length, 1);
  assert.equal(created.fields.find(field => field.value.text === 'chlorophyll').value.lang, 'en');
  assert.deepEqual(created.source.locator, { kind: 'textQuote', prefix: 'In the thylakoid membrane of every leaf, '.slice(-32),
    exact: 'chlorophyll', suffix: ' absorbs mostly blue and red light.'.slice(0, 32) });
  assert.equal(created.source.title, 'Photosynthesis notes');
  assert.equal(created.source.url, creatorURL);
  assert.ok(!created.fields.some(field => field.value.text?.includes('Source:')), 'The page is the source, not field text.');

  // A second One-Click on the same passage warns about the duplicate and can be undone.
  before = await allItems();
  await selectInCreator('#pigment');
  await creatorCommand('one-click-card');
  await creatorNode('StaticText', 'Possible duplicate.');
  fresh = added(before, await allItems());
  assert.equal(fresh.length, 1, 'One-Click creates immediately, without a panel.');
  await creatorTap('Undo');
  await creatorNode('StaticText', 'Card removed.');
  sameIds(await allItems(), before);
  await selectInCreator('#pigment');
  await creatorCommand('open-card-creator');
  await creatorNode('StaticText', 'Possible duplicate: a similar item already exists.');
  await closeCreator();

  // Undo, Edit, Retry, and Discard are refused outside a creator tab: here from the
  // extension's own Settings page, which has no creator session.
  const fromSettings = message => settings.evaluate(value => chrome.runtime.sendMessage(value), message);
  for (const message of [{ type: 'neoankiCreatorUndo', itemId: created.id }, { type: 'neoankiCreatorEdit', itemId: created.id },
    { type: 'neoankiCreatorRetry', pendingId: crypto.randomUUID() }, { type: 'neoankiCreatorDiscard', pendingId: crypto.randomUUID() }]) {
    const reply = await fromSettings(message);
    assert.ok(reply?.error, `${message.type} from Settings is refused.`);
    assert.equal(reply.value, undefined);
  }
  assert.equal((await apiCall(settings, `/v1/items/${created.id}`)).id, created.id, 'A refused Undo leaves the card in NeoAnki2.');

  // One-Click on a dictionary word: no panel at all, the remembered science deck, and the page as source.
  before = await allItems();
  assert.equal(await selectInCreator('#organelle'), 'thylakoid');
  await creatorCommand('one-click-card');
  await creatorNode('StaticText', 'Added to Wonders of science.');
  await creatorNode('dialog', 'Card Creator', { present: false });
  fresh = added(before, await allItems());
  assert.equal(fresh.length, 1, 'One-Click creates exactly one item.');
  const [oneClick] = fresh;
  const oneClickLookup = readingRequests.lookups.findLast(body => body.text === 'thylakoid');
  assert.equal(oneClickLookup?.packId, 'companion-fixture', 'One-Click takes its meaning from POST /v1/reading/lookups.');
  assert.equal(oneClickLookup.context.block.text.slice(oneClickLookup.context.block.start, oneClickLookup.context.block.end), 'thylakoid');
  assert.equal(oneClick.deckId, scienceDeck.id, 'One-Click uses the deck remembered for English pages.');
  assert.equal(oneClick.cardIds.length, 1);
  assert.deepEqual(oneClick.fields.map(field => field.value.text),
    ['thylakoid', 'A membrane sac inside a chloroplast where light is captured.']);
  assert.equal(oneClick.source.title, 'Photosynthesis notes');
  assert.equal(oneClick.source.url, creatorURL);
  assert.equal(oneClick.source.excerpt, 'thylakoid');
  assert.deepEqual(oneClick.source.locator, { kind: 'textQuote', prefix: 'In the ', exact: 'thylakoid',
    suffix: ' membrane of every leaf, chlorophyll absorbs'.slice(0, 32) });
  // Edit replaces only the revision it opened: a change made in NeoAnki2 meanwhile is not overwritten.
  await creatorTap('Edit');
  await creatorNode('dialog', 'Card Creator');
  const opened = await apiCall(settings, `/v1/items/${oneClick.id}`);
  await apiCall(settings, `/v1/items/${oneClick.id}`, { method: 'PUT', ifMatch: `"revision-${opened.revision}"`,
    body: { itemTypeId: opened.itemTypeId, deckId: opened.deckId, tags: ['changed-in-app'], fields: opened.fields } });
  await creatorValue('textbox', 'Meaning', 'Overwrites the app change');
  await creatorTap('Save changes');
  await creatorNode('StaticText', 'This card changed in NeoAnki2 since you opened it. Close and edit it again.');
  await closeCreator();
  const kept = await apiCall(settings, `/v1/items/${oneClick.id}`);
  assert.deepEqual(kept.tags, ['changed-in-app']);
  assert.equal(kept.fields.find(field => field.fieldId === BACK_FIELD).value.text, oneClick.fields[1].value.text);
  assert.deepEqual(await storedPending(), [], 'A conflicting edit leaves nothing to retry.');
  // Studying the card keeps its source.
  await reviewInFixture(oneClick.cardIds[0]);
  assert.deepEqual((await apiCall(settings, `/v1/items/${oneClick.id}`)).source, oneClick.source, 'A review keeps the source.');
  console.log('PASS: science Card Creator, remembered deck, One-Click without a panel, duplicate warning, source, Undo, refused actions, and edit conflicts');

  // Spanish with dictionary fill, edited first: map Sentence and Meaning onto Back.
  await selectInCreator('#luz');
  await creatorCommand('open-card-creator');
  assert.equal(await creatorValue('textbox', 'Selection'), 'luz');
  assert.equal(await creatorValue('textbox', 'Meaning'), 'light');
  assert.equal(await creatorValue('combobox', 'Deck'), scienceDeck.id, 'A new language starts from the last deck used.');
  await creatorValue('combobox', 'Deck', spanishDeck.id);
  await openCreatorFields();
  await creatorValue('combobox', 'Sentence field', BACK_FIELD);
  await creatorValue('textbox', 'Meaning', 'light (sunlight)');
  await creatorValue('textbox', 'Tags', 'spanish, nouns');
  before = await allItems();
  await creatorCDP.send('DOM.focus', { backendNodeId: await creatorNode('textbox', 'Meaning') });
  await creator.keyboard.press('Control+Enter');
  await creatorNode('StaticText', 'Added to Vida en español.');
  fresh = added(before, await allItems());
  assert.equal(fresh.length, 1);
  const [spanish] = fresh;
  assert.ok(spanish.fields.some(field => field.value.text === 'luz'));
  assert.equal(spanish.deckId, spanishDeck.id);
  assert.deepEqual(spanish.tags, ['spanish', 'nouns']);
  assert.equal(spanish.fields.find(field => field.value.text === 'luz').value.lang, 'es');
  assert.equal(spanish.fields.find(field => field.fieldId === BACK_FIELD).value.text,
    'Por la mañana, la luz del sol entra por la ventana.\n\nlight (sunlight)');
  assert.equal(spanish.source.locator.exact, 'luz');
  assert.equal(spanish.source.locator.prefix, 'Por la mañana, la ');

  // Edit after creation keeps the source; the Spanish deck and mapping are remembered for Spanish pages.
  const remembered = await settings.evaluate(async () => chrome.storage.local.get(['creatorDefaults', 'creatorMappings']));
  await creatorTap('Edit');
  await creatorNode('dialog', 'Card Creator');
  await creatorValue('textbox', 'Meaning', 'light');
  await creatorTap('Save changes');
  await creatorNode('StaticText', 'Saved changes in Vida en español.');
  const edited = await apiCall(settings, `/v1/items/${spanish.id}`);
  assert.equal(edited.fields.find(field => field.fieldId === BACK_FIELD).value.text, 'Por la mañana, la luz del sol entra por la ventana.\n\nlight');
  assert.deepEqual(edited.source, spanish.source);
  assert.deepEqual(edited.cardIds, spanish.cardIds, 'Editing keeps the card and its history.');
  assert.deepEqual(await settings.evaluate(async () => chrome.storage.local.get(['creatorDefaults', 'creatorMappings'])), remembered,
    'Edit does not change the remembered choices.');
  await reviewInFixture(edited.cardIds[0]);
  assert.deepEqual((await apiCall(settings, `/v1/items/${spanish.id}`)).source, spanish.source, 'A review after Edit keeps the source.');
  await selectInCreator('#luz');
  await creatorCommand('open-card-creator');
  assert.equal(await creatorValue('combobox', 'Deck'), spanishDeck.id);
  await openCreatorFields();
  assert.equal(await creatorValue('combobox', 'Sentence field'), BACK_FIELD);
  await closeCreator();
  await selectInCreator('#pigment');
  await creatorCommand('open-card-creator');
  assert.equal(await creatorValue('combobox', 'Deck'), scienceDeck.id, 'English pages keep their own deck.');
  await closeCreator();
  console.log('PASS: Spanish Card Creator with dictionary fill, field roles, tags, Edit, and per-language defaults');

  // A lost response after commit: Retry finishes the same save, creating one item.
  const dropped = deferred();
  let committedId;
  const dropCreatorCommit = async route => {
    if (route.request().method() !== 'POST') { await route.continue(); return; }
    const response = await route.fetch();
    assert.equal(response.status(), 201);
    committedId = (await response.json()).id;
    dropped.resolve();
    await route.abort('failed');
  };
  await context.route(base + '/v1/items', dropCreatorCommit);
  before = await allItems();
  await selectInCreator('#luz');
  await creatorCommand('open-card-creator');
  await creatorValue('textbox', 'Notes', 'lost response');
  await openCreatorFields();
  await creatorValue('combobox', 'Notes field', BACK_FIELD);
  await creatorTap('Create card');
  let droppedTimer;
  await Promise.race([dropped.promise, new Promise((_, reject) => {
    droppedTimer = setTimeout(() => reject(new Error('The Card Creator POST never reached the lost-response route.')), 10000);
  })]).finally(() => clearTimeout(droppedTimer));
  await creatorNode('button', 'Retry');
  fresh = added(before, await allItems());
  assert.deepEqual(fresh.map(item => item.id), [committedId], 'The server committed once.');
  await context.unroute(base + '/v1/items', dropCreatorCommit);
  await creatorTap('Retry');
  await creatorNode('StaticText', 'Added to Vida en español.');
  fresh = added(before, await allItems());
  assert.deepEqual(fresh.map(item => item.id), [committedId], 'Retry after a lost response finishes the committed item, without a duplicate.');
  assert.deepEqual(await storedPending(), []);
  await creatorTap('Dismiss');

  // App unavailable: NeoAnki2's local API really stops while a One-Click save is on
  // its way. The route only holds that POST until the server is down, then lets the
  // browser send it for real, so the failure is a genuine refused connection. The
  // save is kept through a closed tab and a restarted service worker, and Retry from
  // a new tab creates exactly that one item once the app is back.
  before = await allItems();
  const postHeld = deferred();
  const releasePost = deferred();
  const holdPost = async route => {
    if (route.request().method() !== 'POST') { await route.continue(); return; }
    postHeld.resolve();
    await releasePost.promise;
    await route.continue().catch(() => {});
  };
  await context.route(base + '/v1/items', holdPost);
  await selectInCreator('#luz');
  const oneClickDone = creatorCommand('one-click-card');
  oneClickDone.catch(() => {});
  let heldTimer;
  await Promise.race([postHeld.promise, new Promise((_, reject) => {
    heldTimer = setTimeout(() => reject(new Error('The One-Click POST never reached NeoAnki2.')), 10000);
  })]).finally(() => clearTimeout(heldTimer));
  await fixtureControl('stop-server', 'CHROME_FIXTURE_SERVER_STOPPED', 'CHROME_FIXTURE_SERVER_STOP_FAILED');
  for (const end = Date.now() + 5000; ;) {
    const reachable = await fetch(`${base}/v1/meta`).then(() => true, () => false);
    if (!reachable) break;
    assert.ok(Date.now() < end, 'The fixture API still answers after stop-server.');
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  releasePost.resolve();
  await oneClickDone;
  await creatorNode('button', 'Retry');
  await context.unroute(base + '/v1/items', holdPost);
  const [unsent, ...others] = await storedPending();
  assert.equal(others.length, 0, 'Exactly one unfinished save is kept.');
  assert.equal(unsent.method, 'POST');
  assert.equal(unsent.title, 'Photosynthesis notes');
  await closeCreator('Close');
  // While the app is down, One-Click reports it and saves nothing more.
  await selectInCreator('#luz');
  await creatorCommand('one-click-card');
  await creatorNode('StaticText', 'Could not reach NeoAnki2. Keep the app running, enable Local API, and check the port in Settings.');
  await closeCreator('Close');
  assert.deepEqual((await storedPending()).map(entry => entry.id), [unsent.id]);
  // Stop the extension service worker; the unfinished save is durable storage, not worker memory.
  const workerTargets = async () => (await browserCDP.send('Target.getTargets', { filter: [{ type: 'service_worker' }] }))
    .targetInfos.filter(target => target.url.startsWith(origin));
  assert.ok((await workerTargets()).length, 'The extension service worker is running before it is stopped.');
  const workerCDP = await context.newCDPSession(settings);
  await workerCDP.send('ServiceWorker.enable');
  await workerCDP.send('ServiceWorker.stopAllWorkers');
  for (const end = Date.now() + 5000; (await workerTargets()).length;) {
    assert.ok(Date.now() < end, 'The extension service worker did not stop.');
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  await workerCDP.detach();
  await fixtureControl('start-server', 'CHROME_FIXTURE_SERVER_STARTED', 'CHROME_FIXTURE_SERVER_START_FAILED', 70000);
  assert.deepEqual(added(before, await allItems()), [], 'Nothing reached NeoAnki2 while it was stopped.');
  await creator.close();
  creator = await context.newPage();
  await creator.goto(creatorURL);
  creatorCDP = await context.newCDPSession(creator);
  await selectInCreator('#pigment');
  await creatorCommand('open-card-creator');
  await creatorNode('StaticText', `A card from “Photosynthesis notes” on ${new URL(sourceURL).host} may not have finished saving. `
    + 'Retry to finish it, or discard it after checking NeoAnki2.');
  await creatorTap('Retry');
  await creatorNode('StaticText', 'Added to Vida en español.');
  fresh = added(before, await allItems());
  assert.deepEqual(fresh.map(item => item.id), [unsent.itemId], 'Retry creates exactly the kept item, once.');
  assert.equal(fresh[0].deckId, spanishDeck.id);
  assert.deepEqual(await storedPending(), []);
  await creatorTap('Dismiss');
  console.log('PASS: Card Creator retry after a lost response and after NeoAnki2 stops (closed tab, restarted worker) creates one item each');

  // Pinned defaults from Settings override the per-language memory until reset to "remember".
  const storedCreatorState = () => settings.evaluate(async () => chrome.storage.local.get(['creatorDefaults', 'creatorPinned']));
  await settings.bringToFront();
  await settings.locator(`#creator-deck option[value="${scienceDeck.id}"]`).waitFor({ state: 'attached' });
  assert.equal(await settings.locator('#creator-deck').inputValue(), 'remember');
  assert.equal(await settings.locator('#creator-type').inputValue(), 'remember');
  await settings.getByLabel('Deck', { exact: true }).selectOption(scienceDeck.id);
  await settings.getByLabel('Default tags').fill('pinned, science');
  await settings.getByRole('button', { name: 'Save defaults' }).click();
  await settings.locator('#creator-status').filter({ hasText: 'New cards start with these defaults.' }).waitFor();
  let creatorState = await storedCreatorState();
  assert.deepEqual(creatorState.creatorPinned, { deckId: scienceDeck.id, tags: ['pinned', 'science'] });
  assert.equal(creatorState.creatorDefaults.pinned, undefined, 'Pins have their own storage key.');
  assert.equal(creatorState.creatorDefaults.languages.es.deckId, spanishDeck.id, 'Pinning keeps the per-language memory.');
  await selectInCreator('#luz');
  await creatorCommand('open-card-creator');
  await creatorNode('dialog', 'Card Creator');
  assert.equal(await creatorValue('combobox', 'Deck'), scienceDeck.id, 'A pinned deck wins over the Spanish deck.');
  assert.equal(await creatorValue('textbox', 'Tags'), 'pinned, science');
  await closeCreator();
  await settings.bringToFront();
  await settings.getByLabel('Deck', { exact: true }).selectOption('remember');
  await settings.getByLabel('Default tags').fill('');
  await settings.getByRole('button', { name: 'Save defaults' }).click();
  await settings.locator('#creator-status').filter({ hasText: 'The Card Creator remembers your last choices.' }).waitFor();
  creatorState = await storedCreatorState();
  assert.deepEqual(creatorState.creatorPinned, {});
  assert.equal(creatorState.creatorDefaults.languages.es.deckId, spanishDeck.id);
  await selectInCreator('#luz');
  await creatorCommand('open-card-creator');
  await creatorNode('dialog', 'Card Creator');
  assert.equal(await creatorValue('combobox', 'Deck'), spanishDeck.id, 'Without a pin, Spanish pages use their remembered deck.');
  assert.equal(await creatorValue('textbox', 'Tags'), '');
  await closeCreator();
  await creator.close();
  console.log('PASS: pinned Card Creator deck and tags from Settings override per-language defaults until reset');
  }

  await settings.evaluate(async () => { window.fixtureConfig = (await chrome.storage.local.get('config')).config; });
  await settings.locator('#disconnect').click();
  await settings.locator('#status').filter({ hasText: 'Disconnected.' }).waitFor();
  // Restore only the fixture's now-revoked credential to exercise stale-token recovery.
  await settings.evaluate(async () => { await chrome.storage.local.set({ config: window.fixtureConfig }); });
  await source.bringToFront();
  const revokedPage = await context.newPage();
  await revokedPage.goto(origin + '/popup.html');
  await revokedPage.locator('#status').filter({ hasText: 'revoked or expired' }).waitFor();
  assert.equal(await revokedPage.locator('#save').isDisabled(), true);
  await revokedPage.close();
  console.log('PASS: incompatible Basic and revoked access show actionable errors and disable Save');

  fixture.stdin.end(); await once(fixture, 'exit');
  const offline = await context.newPage();
  await offline.goto(origin + '/popup.html');
  await offline.locator('#status').filter({ hasText: 'Could not reach NeoAnki2' }).waitFor();
  assert.equal(await offline.locator('#save').isDisabled(), true);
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
