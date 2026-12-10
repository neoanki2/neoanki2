export const BASIC_ID = 'a2000001-0000-4000-8000-000000000001';
export const SCOPES = ['library.read', 'items.write', 'vocabulary.read'];
export const READING_SCOPES = ['known-words.read', 'known-words.write'];

export function apiBase(port = 8766) {
  if (!/^\d+$/.test(String(port)) || Number(port) < 1024 || Number(port) > 65535) {
    throw new Error('Enter a port from 1024 through 65535.');
  }
  return `http://127.0.0.1:${Number(port)}`;
}

export class APIError extends Error {
  constructor(status, problem = {}) {
    const message = status === 401 ? 'Access was revoked or expired. Open Settings and connect again.'
      : status === 403 ? 'Access was denied. Check the approved client permissions in NeoAnki2.'
      : problem.detail || problem.title || `NeoAnki2 returned an error (${status}).`;
    super(message);
    this.status = status;
    this.code = problem.code;
  }
}

export function makeAPI(config, fetcher = fetch) {
  const base = apiBase(config.port);
  return async (path, { method = 'GET', body, key, ifMatch, timeout = 15000, signal } = {}) => {
    if (!path.startsWith('/v1/')) throw new Error('Invalid API path.');
    const headers = {};
    // Privileged Chrome extension GETs omit Origin unless explicitly supplied.
    // Send it on every method so reads match the origin-bound pairing grant too.
    const origin = globalThis.location?.origin;
    if (origin?.startsWith('chrome-extension://')) headers.Origin = origin;
    if (config.token) headers.Authorization = `Bearer ${config.token}`;
    if (body !== undefined) headers['Content-Type'] = 'application/json';
    if (key) headers['Idempotency-Key'] = key;
    if (ifMatch) headers['If-Match'] = ifMatch;
    let response;
    try {
      response = await fetcher(base + path, {
        method, headers, mode: 'cors', credentials: 'omit', redirect: 'error',
        signal: signal ? AbortSignal.any([signal, AbortSignal.timeout(timeout)]) : AbortSignal.timeout(timeout),
        ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
      });
    } catch (error) {
      if (signal?.aborted) throw error;
      throw new Error('Could not reach NeoAnki2. Keep the app running, enable Local API, and check the port in Settings.');
    }
    if (!response.ok) {
      const problem = await response.json().catch(() => ({}));
      throw new APIError(response.status, problem);
    }
    if (response.status === 204) return null;
    return response.json();
  };
}

// What the running app supports, from `GET /v1/meta`, cached per port for the life of this
// worker or page. A failed or insufficient check is not kept, so updating the app takes effect.
export const READING_CAPABILITIES = ['vocabulary.known-words.snapshot', 'vocabulary.known-words.batches'];
export const PLACEMENT_CAPABILITIES = [...READING_CAPABILITIES, 'vocabulary.frequency-bands'];
const capabilityCache = new Map();
export async function capabilities(config, fetcher = fetch) {
  const port = Number(config.port);
  if (!capabilityCache.has(port)) {
    capabilityCache.set(port, makeAPI({ port }, fetcher)('/v1/meta').then(meta => new Set(meta?.capabilities || [])));
  }
  try { return await capabilityCache.get(port); }
  catch (error) { capabilityCache.delete(port); throw error; }
}

export async function hasCapabilities(config, needed, fetcher = fetch) {
  const available = await capabilities(config, fetcher);
  if (needed.every(capability => available.has(capability))) return true;
  capabilityCache.delete(Number(config.port));
  return false;
}

export async function requireCapabilities(config, needed, message, fetcher = fetch) {
  if (!(await hasCapabilities(config, needed, fetcher))) throw new Error(message);
}

export async function revokeClient(api) {
  const client = await api('/v1/clients/current');
  await api('/v1/clients/current', { method: 'DELETE', ifMatch: `"revision-${client.revision}"` });
}

export async function allPages(api, path) {
  const values = [];
  let cursor;
  const visited = new Set();
  do {
    const page = await api(`${path}${path.includes('?') ? '&' : '?'}limit=200${cursor ? `&cursor=${encodeURIComponent(cursor)}` : ''}`);
    values.push(...page.data);
    cursor = page.page?.nextCursor;
    if (cursor && visited.has(cursor)) throw new Error('NeoAnki2 returned a repeated page. Reopen the extension to try again.');
    visited.add(cursor);
  } while (cursor);
  return values;
}

// Bulk judgments go out in batches of at most 20,000 entries, one Idempotency-Key each.
// Keep the keys with the entries so a retry replays the same batches instead of adding new ones.
export const BATCH_LIMIT = 20000;
export const batchKeys = (count, uuid = () => crypto.randomUUID()) =>
  Array.from({ length: Math.ceil(count / BATCH_LIMIT) }, () => uuid());

export async function postJudgmentBatches(api, entries, keys) {
  const receipts = [];
  for (let index = 0; index * BATCH_LIMIT < entries.length; index++) {
    if (!keys[index]) throw new Error('Missing batch key.');
    receipts.push(await api('/v1/known-words/judgment-batches', { method: 'POST', key: keys[index], timeout: 60000,
      body: { entries: entries.slice(index * BATCH_LIMIT, (index + 1) * BATCH_LIMIT) } }));
  }
  return { batchIds: receipts.map(receipt => receipt.batchId ?? receipt.batchID),
    recorded: receipts.reduce((sum, receipt) => sum + (receipt.recorded || 0), 0),
    unchanged: receipts.reduce((sum, receipt) => sum + (receipt.unchanged || 0), 0) };
}

export async function undoJudgmentBatches(api, batchIds, keys) {
  let recorded = 0;
  for (let index = batchIds.length - 1; index >= 0; index--) {
    if (!keys[index]) throw new Error('Missing undo key.');
    const receipt = await api(`/v1/known-words/judgment-batches/${encodeURIComponent(batchIds[index])}/undo`,
      { method: 'POST', key: keys[index], timeout: 60000 });
    recorded += receipt?.recorded || 0;
  }
  return { recorded };
}

export function basicFields(types) {
  const basic = types.find(type => type.id === BASIC_ID) || types.find(type => type.name === 'Basic');
  const front = basic?.fields.find(field => field.name === 'Front' && field.type === 'text');
  const back = basic?.fields.find(field => field.name === 'Back' && field.type === 'text');
  const slotUses = (slots, id) => slots?.some(slot => slot.source.kind === 'field' && slot.source.fieldId === id);
  const hasCard = basic?.templates.some(template => template.interaction === 'reveal'
    && !template.generateWhen && slotUses(template.prompt, front?.id) && slotUses(template.answer, back?.id));
  if (!front || !back || !hasCard || basic.fields.some(field => field.isRequired && ![front.id, back.id].includes(field.id))) {
    throw new Error('The Basic item type needs text fields named Front and Back and an unconditional reveal card. Restore this setup in NeoAnki2 before saving.');
  }
  return { itemTypeId: basic.id, frontId: front.id, backId: back.id };
}

export function safeSource(source) {
  try {
    const url = new URL(source.url);
    if (!['http:', 'https:'].includes(url.protocol)) return null;
    return { title: source.title || url.hostname, url: url.href };
  } catch { return null; }
}

export function emptyDraft(deckId = '') {
  return { front: '', back: '', lastAuto: null, source: null, deckId, pending: null };
}

// The page is kept as the item's source (ADR 0011), not appended to a field.
export function createPending(draft, fields, config, uuid = () => crypto.randomUUID(), now = new Date()) {
  if (!draft.front.trim() || !draft.back.trim()) throw new Error('Add both a front and an answer before saving.');
  const source = safeSource(draft.source || {});
  return {
    port: Number(config.port || 8766), clientId: config.clientId, key: uuid(),
    body: {
      id: uuid(), itemTypeId: fields.itemTypeId, deckId: draft.deckId || null, tags: [],
      fields: [
        { fieldId: fields.frontId, value: { type: 'text', text: draft.front.trim() } },
        { fieldId: fields.backId, value: { type: 'text', text: draft.back.trim() } },
      ],
      ...(source ? { source: { title: source.title.slice(0, 1000), url: source.url, capturedAt: now.toISOString() } } : {}),
    },
  };
}

// Persist before POST. An uncertain response keeps this exact body/key across popup lifetimes.
export async function saveDraft(draft, fields, config, persist, api) {
  draft.pending ||= createPending(draft, fields, config);
  if (draft.pending.port !== Number(config.port || 8766) || draft.pending.clientId !== config.clientId) {
    throw new Error('This draft has an unresolved save from another connection. Check NeoAnki2 for the card before discarding the draft.');
  }
  await persist();
  const pending = draft.pending;
  try {
    return await api('/v1/items', { method: 'POST', body: pending.body, key: pending.key });
  } catch (error) {
    // Definite validation/resource rejections can be edited once a read confirms
    // that the known item UUID does not exist. Network/5xx failures stay immutable.
    if (error instanceof APIError && [400, 404, 413, 422].includes(error.status)) {
      let existing;
      try { existing = await api(`/v1/items/${pending.body.id}`); }
      catch (probeError) {
        if (probeError instanceof APIError && probeError.status === 404) {
          draft.pending = null;
          await persist();
        }
      }
      if (existing && existing.itemTypeId === pending.body.itemTypeId && existing.deckId === pending.body.deckId
        && pending.body.fields.every(field => existing.fields.some(value => value.fieldId === field.fieldId
          && value.value.type === field.value.type && value.value.text === field.value.text))) return existing;
    }
    throw error;
  }
}

const ukrainianGrammar = new Set([
  'а', 'е', 'я', 'є', 'и', 'і', 'ї', 'у', 'ю', 'о', 'ого', 'ього', 'ова', 'ове', 'ому',
  'ч', 'ж', 'с', 'сер', 'р', 'мн', 'одн', 'род', 'знах', 'дав', 'оруд', 'місц', 'клич', 'відм',
  'невідм', 'незм', 'збірн', 'док', 'недок', 'безос', 'присл', 'прикм', 'дієприкм', 'дієпр',
  'розм', 'діал', 'заст', 'перен', 'спец', 'пестл', 'зменш', 'і', 'та',
]);

// Older Ukrainian packs sometimes store a StarDict heading fragment as a definition.
export function isUkrainianDefinition(text) {
  const plain = text.trim().normalize('NFD').replace(/[\u0300\u0301]/gu, '').normalize('NFC');
  if (!/\p{L}/u.test(plain)) return false;
  if (/^[\p{Script=Cyrillic}’ʼ'-]+[¹²³⁴⁵⁶⁷⁸⁹⁰]*\s+\d+\)\.?$/u.test(plain)) return false;
  const words = plain.toLowerCase().match(/\p{L}+/gu) || [];
  return !(/[.,;:]|^[-–]/u.test(plain) && words.every(word => ukrainianGrammar.has(word)));
}

const primaryCode = language => String(language || '').trim().replaceAll('_', '-').toLowerCase().split('-')[0];
const languageTag = value => String(value || '').trim().toLowerCase().replaceAll('_', '-');

// A sense that only names a grammatical form of another word, such as Wiktionary's
// "genitive of м'я́со (mʺjáso)", labelled `form-of` by the Kaikki adapter.
const isFormOf = sense => Array.isArray(sense?.labels) && sense.labels.includes('form-of');

// Exact-lookup entries in the order a reader expects: entries with a meaning of their own
// before entries that only name a form of another word ("м'яса": meat before "genitive of
// м'ясо"); among those, entries spelled exactly as the selection, then entries with its
// capitalization pattern ("it": a lowercase entry before the acronym "IT"), then the rest.
export function rankedEntries(entries, text) {
  const word = String(text || '').trim();
  const lower = word === word.toLowerCase();
  const rank = entry => {
    const canonical = entry?.canonicalForm?.text?.value?.trim() || '';
    const senses = entry?.senses || [];
    const formOnly = senses.length > 0 && senses.every(isFormOf) ? 3 : 0;
    if (canonical === word) return formOnly;
    if (lower && canonical === canonical.toLowerCase()) return formOnly + 1;
    return formOnly + 2;
  };
  return (entries || []).map((entry, index) => ({ entry, index, rank: rank(entry) }))
    .sort((a, b) => a.rank - b.rank || a.index - b.index).map(value => value.entry);
}

// Meanings Reading Mode shows for exact-lookup entries in `mode.meaningLanguage`, each once,
// with the examples of its sense that are in the learning language and mark their target.
// Form-of senses ("genitive of м'я́со") are shown only when no entry gives a meaning.
export function readingDefinitions(entries, mode) {
  const meanings = new Map();
  const meaningLanguage = primaryCode(mode.meaningLanguage);
  const glossed = (entries || []).some(entry => (entry.senses || []).some(sense => !isFormOf(sense)
    && (sense.definitions || []).some(definition => definition.text?.value?.trim())));
  for (const entry of entries) {
    for (const sense of entry.senses || []) {
      if (glossed && isFormOf(sense)) continue;
      const definitions = (sense.definitions || []).filter(definition => {
        const language = primaryCode(definition.text.language) || meaningLanguage;
        return language !== 'uk' || isUkrainianDefinition(definition.text.value);
      });
      const gloss = definitions.find(definition => primaryCode(definition.text.language) === meaningLanguage)
        || definitions.find(definition => !definition.text.language);
      const meaning = gloss?.text?.value?.trim();
      if (!meaning || meanings.has(meaning)) continue;
      const examples = (sense.examples || []).filter(value => value.target?.exactText &&
        (!value.text.language || primaryCode(value.text.language) === primaryCode(mode.language)))
        .map(value => ({
          sentence: value.text.value,
          form: value.target.exactText,
          source: [value.provenance?.sourceName || value.provenance?.sourceID,
            value.provenance?.attribution, value.provenance?.sourceURL].filter(Boolean).join(' · '),
        }));
      meanings.set(meaning, { meaning, language: languageTag(gloss.text.language) || mode.meaningLanguage, examples });
    }
  }
  return [...meanings.values()];
}

// Words to look up, in order, for a selection: the selection itself, then for one English word
// its regular base forms (dictionaries such as Open English WordNet list only irregular forms,
// so "animals" and "looked" have no entry of their own). `bases` is the reading model's
// `englishBases`; contractions and possessives keep their own spelling only.
export function lookupSpellings(text, language, bases) {
  const word = String(text || '').trim();
  if (!word) return [];
  if (primaryCode(language) !== 'en' || typeof bases !== 'function' || !/^[A-Za-z]+$/.test(word)) return [word];
  return [word, ...bases(word.toLowerCase())];
}

export function renderEntry(entry) {
  const seen = new Set();
  const unique = values => values.filter(value => {
    if (!value?.trim() || seen.has(value)) return false;
    seen.add(value);
    return true;
  });
  const spellings = unique([entry.canonicalForm.text.value, ...entry.forms.map(form => form.text.value)]);
  const annotations = unique(entry.pronunciations.flatMap(pronunciation => pronunciation.representations
    .map(representation => representation.text?._0?.value).filter(Boolean)));
  const definitions = unique(entry.senses.flatMap(sense => sense.definitions.map(definition => definition.text.value)));
  return [spellings.join('\n'), annotations.join('\n'), ...definitions].filter(Boolean).join('\n\n');
}

export function applyAutofill(draft, value) {
  if (draft.back.trim() && draft.back !== draft.lastAuto) return false;
  draft.back = value;
  draft.lastAuto = value;
  return true;
}

export class DictionaryLookup {
  constructor(api, publish, delay = 300) {
    this.api = api;
    this.publish = publish;
    this.delay = delay;
    this.generation = 0;
  }

  cancel() {
    clearTimeout(this.timer);
    this.controller?.abort();
    this.generation++;
  }

  search(query, packId) {
    this.cancel();
    const generation = this.generation;
    query = query.trim();
    if (!query || !packId) {
      this.publish({ entries: [], message: packId ? '' : 'No dictionary selected. You can type an answer.' });
      return;
    }
    this.controller = new AbortController();
    const signal = this.controller.signal;
    this.publish({ entries: [], message: 'Looking up…' });
    this.timer = setTimeout(async () => {
      const path = `/v1/vocabulary-packs/${encodeURIComponent(packId)}/entries?query=${encodeURIComponent(query)}&limit=20`;
      try {
        const exact = await this.api(path + '&mode=exact', { signal });
        if (generation !== this.generation) return;
        const entries = exact.data.length ? exact.data : (await this.api(path + '&mode=prefix', { signal })).data;
        if (generation !== this.generation) return;
        this.publish({ entries, automaticText: exact.data.length === 1 ? renderEntry(exact.data[0]) : null,
          message: entries.length ? '' : 'No match. You can type an answer.' });
      } catch (error) {
        if (generation === this.generation) this.publish({ entries: [], message: `Dictionary unavailable. ${error.message} You can type an answer.` });
      }
    }, this.delay);
  }
}

// Runs in an isolated world on the active page; no credential or API access.
export function readSelection() {
  const element = document.activeElement;
  let text = window.getSelection()?.toString() || '';
  if (element && (element.tagName === 'TEXTAREA' || (element.tagName === 'INPUT'
    && ['text', 'search', 'url', 'tel'].includes(element.type))) && element.selectionStart != null) {
    text = element.value.slice(element.selectionStart, element.selectionEnd);
  }
  return { text: text.trim(), title: document.title, url: location.href };
}

// Runs in an isolated world on the active page; no credential or API access.
// Returns the selection with what the Card Creator needs around it: the
// sentence it sits in, up to 32 characters of quote context on each side,
// and the nearest declared language. Self-contained for executeScript.
export function readCapture() {
  const collapse = value => value.replace(/\s+/g, ' ');
  const base = { title: document.title, url: location.href, text: '', sentence: '', prefix: '', suffix: '',
    language: document.documentElement.lang || '' };
  const element = document.activeElement;
  if (element && (element.tagName === 'TEXTAREA' || (element.tagName === 'INPUT'
    && ['text', 'search', 'url', 'tel'].includes(element.type))) && element.selectionStart != null) {
    return { ...base, text: element.value.slice(element.selectionStart, element.selectionEnd).trim() };
  }
  const selection = window.getSelection();
  if (!selection || !selection.rangeCount || selection.isCollapsed) return base;
  const range = selection.getRangeAt(0);
  const text = collapse(range.toString()).trim();
  let block = range.commonAncestorContainer;
  if (block.nodeType !== Node.ELEMENT_NODE) block = block.parentElement;
  while (block && block !== document.body && getComputedStyle(block).display.startsWith('inline')) block = block.parentElement;
  block ||= document.body;
  const before = document.createRange();
  before.setStart(block, 0);
  before.setEnd(range.startContainer, range.startOffset);
  const after = document.createRange();
  after.setStart(range.endContainer, range.endOffset);
  after.setEnd(block, block.childNodes.length);
  const pre = collapse(before.toString()).trimStart();
  const post = collapse(after.toString()).trimEnd();
  const boundary = /[.!?。！？](?:["'”’)\]]*)\s/g;
  let start = 0;
  for (const match of pre.matchAll(boundary)) start = match.index + match[0].length;
  const end = post.search(/[.!?。！？]/);
  const sentence = (pre.slice(start) + range.toString() + (end >= 0 ? post.slice(0, end + 1) : post)).replace(/\s+/g, ' ').trim();
  const language = (block.closest('[lang]')?.getAttribute('lang')) || base.language;
  return { ...base, text, sentence: sentence.length <= 2000 ? sentence : '', prefix: pre.slice(-32), suffix: post.slice(0, 32), language };
}
