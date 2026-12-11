import { openCreator } from './creator-worker.js';
import { readingCapture } from './creator-model.js';
import { allPages, makeAPI, wellFormed, postJudgmentBatches, READING_CAPABILITIES, READING_UPDATE, requireCapabilities, safeSource,
  undoJudgmentBatches } from './core.js';
import { readState, writeState } from './storage.js';

const recordable = ['known', 'unfamiliar', 'ignored', 'reviewHistory'];
const keyFor = tabId => `reading-mode:${tabId}`;
const deckKeyFor = language => `card-set-deck:${language}`;
const languageCode = value => String(value || '').trim().toLowerCase().replaceAll('_', '-');
function originOf(url) {
  try {
    const parsed = new URL(url);
    return ['http:', 'https:'].includes(parsed.protocol) ? parsed.origin : null;
  } catch { return null; }
}

async function modeFor(tabId) {
  const key = keyFor(tabId);
  return (await chrome.storage.session.get(key))[key];
}

async function inject(tabId, mode) {
  const target = { tabId };
  await chrome.scripting.insertCSS({ target, files: ['reading.css'] });
  await chrome.scripting.executeScript({ target, files: ['reading-model.js', 'reading-page.js'] });
  await chrome.tabs.sendMessage(tabId, { type: 'neoankiReadingStart', mode }, { frameId: 0 });
}

async function stop(tabId) {
  await chrome.storage.session.remove(keyFor(tabId));
  await Promise.allSettled([
    chrome.tabs.sendMessage(tabId, { type: 'neoankiReadingStop' }, { frameId: 0 }),
    chrome.scripting.removeCSS({ target: { tabId }, files: ['reading.css'] }),
  ]);
}

async function details(message, mode) {
  const { config } = await readState();
  const query = new URLSearchParams({ language: mode.language, expression: String(message.expression || '') });
  return allPages(makeAPI(config), `/v1/known-words?${query}`);
}

const textOf = wellFormed;

// Units, states, and coverage for blocks of page text (POST /v1/reading/analysis). The app picks
// the packs for dictionary forms, starting with the selected one, and keeps them cached.
async function analysis(message, mode) {
  const blocks = Array.isArray(message.blocks) ? message.blocks : [];
  if (!blocks.length || blocks.length > 10000
      || !blocks.every(block => typeof block?.id === 'string' && typeof block.text === 'string')) {
    throw new Error('Reading Mode sent no text to analyze.');
  }
  const touched = message.restOfPage?.touched;
  const { config } = await readState();
  return makeAPI(config)('/v1/reading/analysis', { method: 'POST', timeout: 60000, body: {
    language: mode.language, ...(config.packId ? { packId: config.packId } : {}),
    blocks: blocks.map(block => ({ id: block.id, text: wellFormed(block.text) })),
    ...(message.restOfPage ? { restOfPage: { touched: Array.isArray(touched) ? touched.filter(value => typeof value === 'string').map(wellFormed) : [] } } : {}),
  } });
}

const termFor = (term, mode) => ({ language: mode.language, expression: wellFormed(String(term?.expression || '')),
  ...(term?.lemma ? { lemma: wellFormed(String(term.lemma)) } : {}) });

// The word panel: the app's meanings, note, lemma, and the word's sentence in its block
// (POST /v1/reading/lookups), with the decks for a card set.
async function captureOptions(message, mode) {
  const { config } = await readState();
  const api = makeAPI(config);
  const block = message.block;
  const context = block && typeof block.text === 'string' && Number.isInteger(block.start) && Number.isInteger(block.end)
    ? { block: { text: wellFormed(block.text), start: block.start, end: block.end } } : undefined;
  const [decks, lookup] = await Promise.all([allPages(api, '/v1/decks'), api('/v1/reading/lookups', { method: 'POST', body: {
    text: textOf(message.expression), language: mode.language, meaningLanguage: mode.meaningLanguage,
    ...(config.packId ? { packId: config.packId } : {}), ...(context ? { context } : {}),
  } })]);
  const deckKey = deckKeyFor(mode.language);
  const { [deckKey]: lastDeck = '' } = await chrome.storage.local.get(deckKey);
  return { decks, lastDeck, ...lookup };
}

// "Create card" from the word panel: the page sends only the word, its context, and the chosen meaning.
// The title, link, and language come from the tab and its Reading Mode, never from the page.
async function openCreatorFromReading(message, sender, tabId, mode) {
  if (sender.id !== chrome.runtime.id || !sender.tab || originOf(sender.tab.url) !== mode.origin) {
    throw new Error('Start Reading Mode from the companion.');
  }
  const request = readingCapture(message, { title: sender.tab.title, url: sender.tab.url, language: mode.language });
  if (!request) throw new Error('Choose a word on the page first.');
  await openCreator(tabId, request.capture, { origin: mode.origin, meaning: request.meaning });
  return null;
}

async function handle(message, sender) {
  if (!message?.type?.startsWith('neoankiReading')) return null;
  const popup = sender.url === chrome.runtime.getURL('popup.html');
  const tabId = popup ? message.tabId : sender.tab?.id;
  if (!Number.isInteger(tabId) || (!popup && sender.frameId !== 0)) throw new Error('Reading Mode is available in the current tab.');
  const mode = await modeFor(tabId);
  if (popup) {
    if (message.type === 'neoankiReadingStatus') return mode ?? null;
    if (message.type === 'neoankiReadingStop') { await stop(tabId); return null; }
    if (message.type !== 'neoankiReadingStart') throw new Error('Choose Start Reading Mode.');
    const tab = await chrome.tabs.get(tabId);
    const origin = originOf(tab.url);
    if (!origin) throw new Error('Reading Mode works on ordinary web pages.');
    const next = { origin, language: languageCode(message.language), meaningLanguage: languageCode(message.meaningLanguage) };
    if (!next.language || !next.meaningLanguage) throw new Error('Choose the learning and meaning languages.');
    const { config } = await readState();
    await requireCapabilities(config, READING_CAPABILITIES, READING_UPDATE);
    // Fails here, in the popup, when Known Words access is missing; it also warms the app's packs.
    await makeAPI(config)('/v1/reading/analysis', { method: 'POST', body: { language: next.language,
      ...(config.packId ? { packId: config.packId } : {}), blocks: [{ id: 'start', text: '' }] } });
    await chrome.storage.session.set({ [keyFor(tabId)]: next });
    try {
      await inject(tabId, next);
      await writeState({ readingLanguages: { language: next.language, meaningLanguage: next.meaningLanguage } });
    } catch (error) {
      await stop(tabId);
      throw error;
    }
    return next;
  }
  if (!mode || originOf(sender.url) !== mode.origin) throw new Error('Start Reading Mode from the companion.');
  if (message.type === 'neoankiReadingStop') { await stop(tabId); return null; }
  if (message.type === 'neoankiReadingOpenCreator') return openCreatorFromReading(message, sender, tabId, mode);
  if (message.type === 'neoankiReadingAnalyze') return analysis(message, mode);
  if (message.type === 'neoankiReadingDetails') return details(message, mode);
  if (message.type === 'neoankiReadingOptions') return captureOptions(message, mode);
  if (message.type === 'neoankiReadingRememberDeck') {
    const { deckID } = message;
    if (deckID !== '' && (typeof deckID !== 'string' || !/^[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}$/i.test(deckID))) {
      throw new Error('Choose a deck from the list.');
    }
    await writeState({ [deckKeyFor(mode.language)]: deckID });
    return null;
  }
  const { config } = await readState();
  const api = makeAPI(config);
  if (['neoankiReadingJudge', 'neoankiReadingBatch'].includes(message.type)
      && ![message.judgment, ...(message.entries || []).map(entry => entry.judgment)].filter(Boolean).every(value => recordable.includes(value))) {
    throw new Error('Unknown vocabulary judgment.');
  }
  // Reading judgments apply to the word as a whole, never to one meaning.
  if (message.type === 'neoankiReadingJudge') {
    return api('/v1/known-words/judgments', { method: 'POST', key: message.key,
      body: { term: termFor(message.term, mode), judgment: message.judgment } });
  }
  if (message.type === 'neoankiReadingBatch') {
    const entries = message.entries.map(entry => ({ term: termFor(entry.term, mode), judgment: entry.judgment }));
    return postJudgmentBatches(api, entries, message.keys);
  }
  if (message.type === 'neoankiReadingUndoBatches') return undoJudgmentBatches(api, message.batchIds, message.keys);
  if (message.type !== 'neoankiReadingCreate') throw new Error('Unknown Reading Mode action.');
  const { draft } = message;
  const page = draft.usePageSource !== false ? safeSource({ url: sender.url, title: sender.tab?.title }) : null;
  const source = [page?.title, page?.url, ...(draft.dictionarySources || [])].filter(Boolean).join('\n');
  return api('/v1/vocabulary-sets', { method: 'POST', key: message.key, body: {
    term: { ...draft.term, language: mode.language }, meaning: draft.meaning,
    meaningLanguage: draft.meaningLanguage || mode.meaningLanguage, sentence: draft.sentence,
    occurrence: draft.occurrence ?? 0,
    ...(draft.productionSentence && draft.productionForm ? { productionSentence: draft.productionSentence, productionForm: draft.productionForm } : {}),
    ...(draft.deckID ? { deckID: draft.deckID } : {}),
    ...(source ? { source } : {}),
  } });
}

chrome.runtime.onMessage.addListener((message, sender, respond) => {
  if (!message?.type?.startsWith('neoankiReading')) return;
  handle(message, sender).then(value => respond({ value }), error => respond({ error: error.message, status: error.status }));
  return true;
});

chrome.tabs.onUpdated.addListener((tabId, info, tab) => {
  if (info.status !== 'complete') return;
  void (async () => {
    const mode = await modeFor(tabId);
    if (!mode) return;
    if (originOf(tab.url) !== mode.origin) { await stop(tabId); return; }
    try { await inject(tabId, mode); } catch { await stop(tabId); }
  })();
});
chrome.tabs.onRemoved.addListener(tabId => { void chrome.storage.session.remove(keyFor(tabId)); });
// Earlier versions kept a copy of the known words per language; the app now analyzes the page.
chrome.runtime.onInstalled.addListener(() => void chrome.storage.local.get(null).then(values => {
  const stale = Object.keys(values).filter(key => key.startsWith('known-words-snapshot:'));
  return stale.length ? chrome.storage.local.remove(stale) : undefined;
}).catch(() => {}));
