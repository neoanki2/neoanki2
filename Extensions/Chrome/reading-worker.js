import './reading-model.js';
import { openCreator } from './creator-worker.js';
import { readingCapture } from './creator-model.js';
import { allPages, APIError, hasCapabilities, hasClosedClassEntry, lookupSpellings, makeAPI,
  inWordsAlphabet, onlyOtherCapitalization, ownCapitalized, writtenLike, postJudgmentBatches, rankedEntries, READING_CAPABILITIES, readingDefinitions,
  requireCapabilities, safeSource,
  undoJudgmentBatches, withNotes } from './core.js';
import { readState, storageReady, writeState } from './storage.js';

const model = globalThis.NeoAnkiReadingModel;
const recordable = ['known', 'unfamiliar', 'ignored', 'reviewHistory'];
const snapshots = new Map();
const resolvedForms = new Map();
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

// One request per refresh: the app answers `unchanged` while the cached version is current.
// If NeoAnki2 is unreachable, Reading Mode keeps showing the saved snapshot, read-only.
async function snapshotFor(mode, since) {
  const state = await readState();
  const key = `known-words-snapshot:${mode.language}`;
  await storageReady;
  let snapshot = snapshots.get(key) || (await chrome.storage.local.get(key))[key];
  let offline = false;
  try {
    const query = new URLSearchParams({ language: mode.language, ...(snapshot ? { since: snapshot.version } : {}) });
    const fresh = await makeAPI(state.config)(`/v1/known-words/snapshot?${query}`);
    if (!fresh.unchanged || !snapshot) {
      snapshot = { version: fresh.version, language: mode.language, expressions: fresh.expressions || {}, lemmas: fresh.lemmas || {} };
      await writeState({ [key]: snapshot }).catch(() => {});
    }
  } catch (error) {
    if (error instanceof APIError || !snapshot) throw error;
    offline = true;
  }
  snapshots.set(key, snapshot);
  // Dictionary forms may come from any installed pack for the language, not only the selected one.
  const result = { version: snapshot.version, offline, dictionary: true };
  return since && since === snapshot.version ? { ...result, unchanged: true } : { ...result, snapshot };
}

async function details(message, mode) {
  const { config } = await readState();
  const query = new URLSearchParams({ language: mode.language, expression: String(message.expression || '') });
  return allPages(makeAPI(config), `/v1/known-words?${query}`);
}

// Dictionary forms of words the snapshot doesn't list, from the packs `model.formsPacks` picks
// for the Reading Mode language, cached per pack and language. Forms from several packs are merged.
const FORMS_CACHE_LIMIT = 200000;
const NO_FORMS = Object.freeze([]);
const FORMS_REQUESTS = 3;
async function dictionaryForms(message, mode) {
  const { config } = await readState();
  if (!(await hasCapabilities(config, ['vocabulary.dictionary-forms']))) return {};
  const api = makeAPI(config);
  const listed = await api('/v1/vocabulary-packs').then(({ data }) => data, () => null);
  // If the list is unavailable, the selected pack alone is asked, as before.
  const packIds = listed ? model.formsPacks(listed, config.packId, mode.language) : (config.packId ? [config.packId] : []);
  const words = [...new Set(message.words)].filter(word => typeof word === 'string' && word
    && new TextEncoder().encode(word).length <= 256).slice(0, 20000);
  const caches = [];
  let failure;
  for (const packId of packIds) {
    const cacheKey = `${packId}\u001f${mode.language}`;
    const cache = resolvedForms.get(cacheKey) || new Map();
    resolvedForms.set(cacheKey, cache);
    try {
      // A few requests at a time, so NeoAnki2 can answer one while the next is on its way.
      const missing = words.filter(word => !cache.has(word));
      const chunks = model.chunks(missing, Math.min(2000, Math.max(250, Math.ceil(missing.length / FORMS_REQUESTS))));
      // After one request fails, the others send nothing more.
      let next = 0, failed = false;
      const ask = async () => {
        while (!failed && next < chunks.length) {
          const chunk = chunks[next++];
          const { data } = await api(`/v1/vocabulary-packs/${encodeURIComponent(packId)}/dictionary-forms`,
            { method: 'POST', body: { language: mode.language, words: chunk } }).catch(error => { failed = true; throw error; });
          for (const word of chunk) {
            const found = model.formsIn(data, word);
            cache.set(word, found.length ? found : NO_FORMS);
          }
        }
      };
      await Promise.all(Array.from({ length: Math.min(FORMS_REQUESTS, chunks.length) }, ask));
      caches.push(cache);
    } catch (error) { failure ??= error; }
  }
  // One pack that fails is skipped; when every pack fails, the page retries later.
  if (failure && !caches.length) throw failure;
  const result = Object.fromEntries(words.map(word => [word, [...new Set(caches.flatMap(cache => cache.get(word) || []))]]));
  // The oldest answers go first, so one long Japanese page, which asks about tens of thousands
  // of spans, does not empty the cache and make every later page ask again.
  for (const cache of caches) {
    for (const word of cache.keys()) {
      if (cache.size <= FORMS_CACHE_LIMIT) break;
      cache.delete(word);
    }
  }
  return result;
}

const termFor = (term, mode) => ({ language: mode.language, expression: String(term?.expression || ''),
  ...(term?.lemma ? { lemma: String(term.lemma) } : {}) });

const ukrainianReference = /^(?:Те саме, що|Див\.)\s+([\p{L}\p{M}'’ʼ-]+)\.?$/iu;

// `written`: the base spelled like the capitalized word it comes from (Americans: American).
async function lookUpMeanings(api, packId, expression, mode, { initial = false, written = expression } = {}) {
  async function search(word) {
    const query = new URLSearchParams({ query: word, mode: 'exact', language: mode.language, limit: '20' });
    const { data } = await api(`/v1/vocabulary-packs/${encodeURIComponent(packId)}/entries?${query}`);
    return inWordsAlphabet(data, word);
  }

  const entries = rankedEntries(await search(expression), expression, { initial });
  // Only capitalized entries for a lowercase word (it: IT; windows: Windows) are not its own.
  const other = onlyOtherCapitalization(entries, written, { initial });
  const meanings = (await Promise.all(readingDefinitions(entries, mode).map(async gloss => {
    const reference = model.primaryLanguage(gloss.language) === 'uk' && ukrainianReference.exec(gloss.meaning)?.[1];
    if (!reference) return gloss;
    // Follow one dictionary cross-reference and keep the original entry's example for the card.
    const referred = await search(model.withoutStress(reference, mode.language)).catch(() => []);
    const definition = readingDefinitions(referred, mode).find(value => !ukrainianReference.test(value.meaning));
    return definition ? { ...gloss, meaning: `${reference} — ${definition.meaning.replace(/^\)\.\s+/u, '')}` } : null;
  }))).filter(Boolean);
  // Only other capitals, but spelled as written (a sentence-initial Mr): a last resort that is
  // the word's own (`ownCapitalized`).
  const capitalized = other && ownCapitalized(entries, expression);
  return { meanings, ...(other ? { otherCapitalization: true } : {}), ...(capitalized ? { ownCapitalized: true } : {}),
    ...(!other || capitalized ? { lemma: model.lemmaFromEntries(entries, mode.language) } : {}),
    closedClass: hasClosedClassEntry(entries), spelling: expression,
    ownSpelling: entries.some(entry => entry.canonicalForm?.text?.value?.trim() === expression) };
}

// The selected pack first, then other installed packs for the language. A word without
// meanings of its own is then looked up by its regular English base forms ("animals" → animal),
// then by the dictionary forms the packs resolve it to (食べました → 食べる).
async function dictionaryMeanings(api, selectedPack, expression, mode, { initial = false } = {}) {
  const empty = { meanings: [] };
  if (!selectedPack) return empty;
  let packs, otherCase;
  // A result with meanings of the word's own. Meanings under another capitalization only are
  // kept as the last resort, after base forms and other packs (`otherCase`).
  const own = result => {
    if (result.meanings.length && result.otherCapitalization) { otherCase ??= result; return false; }
    return result.meanings.length > 0;
  };
  async function inPacks(word) {
    const lookup = packId => lookUpMeanings(api, packId, word, mode,
      word === expression ? { initial } : { written: writtenLike(word, expression) }).catch(() => empty);
    const selected = await lookup(selectedPack);
    if (own(selected)) return selected;
    packs ??= (await api('/v1/vocabulary-packs').catch(() => ({ data: [] }))).data;
    const language = model.primaryLanguage(mode.language);
    for (const pack of packs) {
      if (pack.id === selectedPack || !pack.languages.some(code => model.primaryLanguage(code) === language)) continue;
      const fallback = await lookup(pack.id);
      if (own(fallback)) return fallback;
    }
    return { ...selected, meanings: selected.otherCapitalization ? [] : selected.meanings };
  }
  const [word, ...bases] = lookupSpellings(expression, mode.language, model);
  // Japanese forms come best first, and a conjugated word's own entries are often unrelated
  // (来た, the interjection "here goes!"): its first dictionary form is looked up first.
  if (model.primaryLanguage(mode.language) === 'ja') {
    const [lemma] = (await dictionaryForms({ words: [word] }, mode).catch(() => ({})))[word] || [];
    if (lemma && lemma !== word) {
      const found = await inPacks(lemma);
      if (found.meanings.length) return { ...found, lemma };
    }
  }
  const itself = await inPacks(word);
  if (itself.meanings.length) return itself;
  for (const base of bases) {
    const found = await inPacks(base);
    if (found.meanings.length) return found;
  }
  // A lowercase word's capitalized dictionary forms (it: IT) are other words.
  const lowercase = word === word.toLowerCase();
  const lemmas = ((await dictionaryForms({ words: [word] }, mode).catch(() => ({})))[word] || [])
    .filter(value => value !== word && (!lowercase || value === value.toLowerCase()));
  const found = [];
  for (const lemma of lemmas) {
    const result = await inPacks(lemma);
    if (result.meanings.length) found.push({ ...result, lemma: result.lemma ?? lemma });
  }
  if (!found.length && otherCase?.ownCapitalized) {
    const { otherCapitalization, ownCapitalized: own, ...value } = otherCase;
    return value;
  }
  if (!found.length) return otherCase ? { ...otherCase, lemma: undefined } : itself;
  // Several dictionary forms (いた: 居る, 射る) offer all their meanings and save no lemma.
  return { meanings: found.flatMap(result => result.meanings), ...(found.length === 1 ? { lemma: found[0].lemma } : {}),
    closedClass: found.some(result => result.closedClass), ...(found.length === 1 ? { spelling: found[0].spelling } : {}) };
}

const readingDictionary = async (api, selectedPack, expression, mode, options) =>
  withNotes(await dictionaryMeanings(api, selectedPack, expression, mode, options), expression, mode.language, options);

async function captureOptions(message, mode) {
  const { config } = await readState();
  const api = makeAPI(config);
  const expression = String(message.expression || '');
  const lookup = word => readingDictionary(api, config.packId, word, mode, { initial: message.initial === true });
  const [decks, local] = await Promise.all([allPages(api, '/v1/decks'), lookup(expression)]);
  const deckKey = deckKeyFor(mode.language);
  const { [deckKey]: lastDeck = '' } = await chrome.storage.local.get(deckKey);
  return { decks, lastDeck, ...local };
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
    await requireCapabilities((await readState()).config, READING_CAPABILITIES, 'Update NeoAnki2 to use this version of Reading Mode.');
    await snapshotFor(next);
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
  if (message.type === 'neoankiReadingSnapshot') return snapshotFor(mode, message.since);
  if (message.type === 'neoankiReadingDetails') return details(message, mode);
  if (message.type === 'neoankiReadingForms') return dictionaryForms(message, mode);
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
