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

// A sense that names a letter of an alphabet ("the 1st letter of the Roman alphabet",
// "The fourteenth letter of the Ukrainian alphabet"): labelled `letter` by the OEWN and Kaikki
// adapters; older OEWN packs are recognised by the gloss.
const letterGloss = /\bletter of the [\w ]*alphabet\b/i;
const isLetter = sense => (Array.isArray(sense?.labels) && sense.labels.includes('letter'))
  || (sense?.definitions || []).some(definition => letterGloss.test(definition?.text?.value || ''));
const traitValue = (entry, name) => (entry?.canonicalForm?.grammaticalFeatures || []).find(trait => trait?.name === name)?.value;
const count = (entry, name) => Number(traitValue(entry, name)) || 0;
// "He", "Do", "I": a capital letter followed by lowercase letters only.
const isTitleCase = word => word.length > 0 && word[0] !== word[0].toLowerCase() && word.slice(1) === word.slice(1).toLowerCase();
// Whether `text` reads as a lowercase word: written lowercase, or capitalized only because it
// starts a sentence (`initial`).
const readsLowercase = (word, initial) => word === word.toLowerCase() || (Boolean(initial) && isTitleCase(word));
const isLowercase = value => value === value.toLowerCase();
const canonicalOf = entry => entry?.canonicalForm?.text?.value?.trim() || '';

// Exact-lookup entries in the order a reader expects:
// 1. entries with a meaning of their own before entries that only name a form of another word
//    ("м'яса": meat before "genitive of м'ясо");
// 2. for a lowercase word, or a capitalized one that starts a sentence (`initial`), entries
//    spelled in lowercase before capitalized ones ("it" before the acronym IT, sentence-initial
//    "He" before helium); an all-caps word, or a capitalized one inside a sentence, keeps its
//    exact spelling first;
// 3. entries that are more than a letter of the alphabet before letter entries (й "and");
// 4. the exact spelling, then other lowercase entries, then the rest;
// 5. in English, the entry used most (its usage-count trait: come, the verb, before the noun),
//    then its sense tag count, then the entry with more senses; then dictionary order. For a
//    lowercase word, a form of a lemma used at least INFLECTION_DOMINANCE times more than the
//    word's own entries counts as its exact spelling in step 4 (am: be first).
// How many times more a form's lemma must be used than the word's own entries to rank with them.
const INFLECTION_DOMINANCE = 5;
export function rankedEntries(entries, text, { initial = false } = {}) {
  const word = String(text || '').trim();
  const lowercase = readsLowercase(word, initial);
  const lower = word === word.toLowerCase();
  // An English form of a lemma used far more than the word's own entries (am: be; fell: fall;
  // said: say) ranks with the exact spelling, so usage puts it first; wound and ground, whose
  // own entries are used about as much, keep them. Packs without usage counts are unchanged.
  const ownUsage = Math.max(0, ...(entries || []).filter(entry => canonicalOf(entry).toLowerCase() === word.toLowerCase())
    .map(entry => count(entry, 'neoanki.usageCount')));
  const dominates = entry => primaryCode(entry?.language) === 'en' && count(entry, 'neoanki.usageCount') > 0
    && count(entry, 'neoanki.usageCount') >= INFLECTION_DOMINANCE * ownUsage;
  const rank = entry => {
    const canonical = canonicalOf(entry);
    const senses = entry?.senses || [];
    const caseClass = lowercase ? (isLowercase(canonical) ? (canonical === word.toLowerCase() || dominates(entry) ? 0 : 1) : 2)
      : canonical === word ? 0 : lower && isLowercase(canonical) ? 1 : 2;
    const english = primaryCode(entry?.language) === 'en';
    return [
      senses.length > 0 && senses.every(isFormOf) ? 1 : 0,
      lowercase && caseClass === 2 ? 1 : 0,
      (senses.length > 0 && senses.every(isLetter)) || traitValue(entry, 'partOfSpeech') === 'character' ? 1 : 0,
      caseClass,
      english ? -count(entry, 'neoanki.usageCount') : 0,
      english ? -count(entry, 'neoanki.senseTagCount') : 0,
      english ? -senses.length : 0,
    ];
  };
  const order = (a, b) => {
    for (let index = 0; index < a.rank.length; index++) if (a.rank[index] !== b.rank[index]) return a.rank[index] - b.rank[index];
    return a.index - b.index;
  };
  return (entries || []).map((entry, index) => ({ entry, index, rank: rank(entry) })).sort(order).map(value => value.entry);
}

// Whether exact-lookup entries are only other capitalizations of a lowercase word (it: only the
// acronym IT; windows: only Windows), so the word has no entry of its own. A capitalized word
// that starts a sentence counts as lowercase: its base forms come first (Windows: window), and
// entries spelled as written are its own only when there are none (`ownCapitalized`: Mr, Christmas).
export function onlyOtherCapitalization(entries, text, { initial = false } = {}) {
  const word = String(text || '').trim();
  return Boolean(entries?.length) && readsLowercase(word, initial)
    && entries.every(entry => !isLowercase(canonicalOf(entry)));
}

// A base spelling written like the capitalized word it comes from: Americans → American (the
// English rules give the lowercase american), so its capitalized entries are its own.
export const writtenLike = (spelling, word) => isTitleCase(String(word || '')) && String(spelling) === String(spelling).toLowerCase()
  ? String(spelling).charAt(0).toUpperCase() + String(spelling).slice(1) : String(spelling);

// Whether a capitalized word has an entry spelled exactly as written (Mr, Christmas, May).
export function ownCapitalized(entries, text) {
  const word = String(text || '').trim();
  return word !== word.toLowerCase() && (entries || []).some(entry => canonicalOf(entry) === word);
}

// English function words whose Open English WordNet entries are other words, `{ word: [class,
// coverage] }`. A word is listed when closed-class uses (determiner, pronoun, preposition,
// conjunction, modal verb, particle, interjection) carry at least half of its count in the OANC
// written word list and the parts of speech OEWN has entries for carry less than a fifth;
// coverage is that share. Below FUNCTION_WORD_NO_MEANING, Reading Mode and the Card Creator
// offer no automatic meaning. Generated by Scripts/generate-english-usage-data.py into
// Tools/VocabularySources/data/english/function-words.json; a unit test keeps this copy equal.
export const FUNCTION_WORDS_CREDIT = 'Word lists by Lingevo (lingevo.com/resources), derived from the Open American National '
  + 'Corpus (OANC); Open English WordNet 2025 (CC BY 4.0) for coverage.';
export const FUNCTION_WORD_NO_MEANING = 0.05;
const FUNCTION_WORDS = Object.assign(Object.create(null), {
  the: ['determiner', 0.0], of: ['preposition', 0.0], and: ['conjunction', 0.0], to: ['preposition', 0.0],
  a: ['determiner', 0.0], 'in': ['preposition', 0.0001], that: ['preposition', 0.0], 'for': ['preposition', 0.0],
  on: ['preposition', 0.0], as: ['preposition', 0.109], it: ['pronoun', 0.0], 'with': ['preposition', 0.0],
  by: ['preposition', 0.0], from: ['preposition', 0.0], 'this': ['determiner', 0.0], at: ['preposition', 0.0],
  an: ['determiner', 0.0], but: ['conjunction', 0.0], or: ['conjunction', 0.0], he: ['pronoun', 0.0003],
  his: ['determiner', 0.0], you: ['pronoun', 0.0], i: ['pronoun', 0.0013], they: ['pronoun', 0.0],
  their: ['determiner', 0.0], its: ['determiner', 0.0], we: ['pronoun', 0.0], will: ['modal verb', 0.0021],
  can: ['modal verb', 0.0042], who: ['pronoun', 0.0], all: ['determiner', 0.0059], which: ['determiner', 0.0],
  about: ['preposition', 0.0573], would: ['modal verb', 0.0], 'if': ['preposition', 0.0], than: ['preposition', 0.0],
  there: ['pronoun', 0.1229], some: ['determiner', 0.0], out: ['particle', 0.0202], what: ['pronoun', 0.0],
  no: ['determiner', 0.0728], these: ['determiner', 0.0], up: ['particle', 0.1257], into: ['preposition', 0.0],
  them: ['pronoun', 0.0], her: ['determiner', 0.0], like: ['preposition', 0.145], our: ['determiner', 0.0],
  over: ['preposition', 0.0195], may: ['modal verb', 0.0], your: ['determiner', 0.0], after: ['preposition', 0.0],
  should: ['modal verb', 0.0], could: ['modal verb', 0.0], because: ['preposition', 0.0], she: ['pronoun', 0.0],
  my: ['determiner', 0.0], any: ['determiner', 0.0], those: ['determiner', 0.0], him: ['pronoun', 0.0],
  both: ['determiner', 0.0], through: ['preposition', 0.0012], between: ['preposition', 0.0],
  'while': ['preposition', 0.0449], before: ['preposition', 0.0579], might: ['modal verb', 0.0],
  each: ['determiner', 0.0], another: ['determiner', 0.0], me: ['pronoun', 0.0], during: ['preposition', 0.0],
  since: ['preposition', 0.0], under: ['preposition', 0.0], must: ['modal verb', 0.0], against: ['preposition', 0.0],
  us: ['pronoun', 0.0], around: ['preposition', 0.1095], off: ['particle', 0.0429], every: ['determiner', 0.0],
  though: ['preposition', 0.1617], without: ['preposition', 0.0], among: ['preposition', 0.0],
  along: ['preposition', 0.131], whether: ['preposition', 0.0], until: ['preposition', 0.0],
  although: ['preposition', 0.0], within: ['preposition', 0.0], itself: ['pronoun', 0.0],
  across: ['preposition', 0.0024], themselves: ['pronoun', 0.0], whose: ['determiner', 0.0],
  himself: ['pronoun', 0.0], toward: ['preposition', 0.0], above: ['preposition', 0.1166], per: ['preposition', 0.0],
  near: ['preposition', 0.1754], behind: ['preposition', 0.0302], throughout: ['preposition', 0.0],
  beyond: ['preposition', 0.0], despite: ['preposition', 0.0], nor: ['conjunction', 0.0], upon: ['preposition', 0.0],
  below: ['preposition', 0.0068], whom: ['pronoun', 0.0], neither: ['determiner', 0.0081],
  except: ['preposition', 0.0106], de: ['preposition', 0.0], whatever: ['determiner', 0.0],
  shall: ['modal verb', 0.0], yes: ['interjection', 0.0257], unless: ['preposition', 0.0],
  plus: ['conjunction', 0.08], unlike: ['preposition', 0.0], via: ['preposition', 0.0], onto: ['preposition', 0.0],
  herself: ['pronoun', 0.0], yourself: ['pronoun', 0.0], myself: ['pronoun', 0.0], ought: ['modal verb', 0.0],
  oh: ['interjection', 0.0], besides: ['preposition', 0.0], beneath: ['preposition', 0.0],
  beside: ['preposition', 0.0], ourselves: ['pronoun', 0.0], whereas: ['preposition', 0.0],
  towards: ['preposition', 0.0], amid: ['preposition', 0.0], atop: ['preposition', 0.0],
  albeit: ['preposition', 0.0], aboard: ['preposition', 0.1781], en: ['preposition', 0.1087],
  underneath: ['preposition', 0.0], yeah: ['interjection', 0.0], whoever: ['pronoun', 0.0],
  alas: ['interjection', 0.0], oneself: ['pronoun', 0.0], unto: ['preposition', 0.0], uh: ['interjection', 0.0],
  amongst: ['preposition', 0.0], amidst: ['preposition', 0.0], whichever: ['determiner', 0.0],
  astride: ['preposition', 0.0], lest: ['preposition', 0.0], whereupon: ['preposition', 0.0]
});

// The OANC list tags subordinating conjunctions as prepositions (the Penn tag IN): name them as
// readers know them.
const FUNCTION_WORD_CLASSES = Object.assign(Object.create(null), {
  ...Object.fromEntries('if because although though whether unless whereas lest whereupon'.split(' ').map(word => [word, 'conjunction'])),
  ...Object.fromEntries('while since until before after as'.split(' ').map(word => [word, 'preposition or conjunction'])),
  that: 'determiner, pronoun, or conjunction',
});

// The function-word class of an English word ("modal verb"), with whether the dictionary's own
// meanings should not be offered automatically, or null. A function word is read in lowercase:
// lowercase, capitalized at the start of a sentence (`initial`), or one letter (I, A). Capitalized
// inside a sentence it is one only when the dictionary has no entry spelled so (`ownSpelling`:
// May is the month, but My and Oh are function words); in capitals (IT, US) it is an acronym.
const readsAsFunctionWord = (word, initial, ownSpelling) => readsLowercase(word, initial) || [...word].length === 1
  || (!ownSpelling && isTitleCase(word));
export function functionWord(text, language, { initial = false, ownSpelling = true } = {}) {
  if (primaryCode(language) !== 'en') return null;
  const written = String(text || '').trim();
  if (!readsAsFunctionWord(written, initial, ownSpelling)) return null;
  const key = written.toLowerCase().replaceAll('\u2019', "'");
  const value = FUNCTION_WORDS[key];
  return value ? { word: key, kind: FUNCTION_WORD_CLASSES[key] || value[0], coverage: value[1],
    automatic: value[1] >= FUNCTION_WORD_NO_MEANING } : null;
}

// The function word behind a lookup of `text`: the word itself, or, for cannot and contractions
// (can't, won't), the base `spelling` whose entries were used, read with the word's
// capitalization. Regular inflections are other words: cans are containers, wills documents.
const throughBase = word => word.toLowerCase() === 'cannot' || /['\u2019]/u.test(word);
export function functionWordOf(text, spelling, language, { initial = false, ownSpelling = true } = {}) {
  const word = String(text || '').trim();
  const itself = functionWord(word, language, { initial, ownSpelling });
  if (itself || !spelling || spelling.toLowerCase() === word.toLowerCase() || !throughBase(word)
    || !readsAsFunctionWord(word, initial, ownSpelling)) return itself;
  const base = functionWord(spelling.toLowerCase(), language);
  return base && { ...base, spelling: base.word };
}

// Parts of speech of a function word's own entries in packs that list them (Wiktionary: pronoun,
// determiner). Such an entry is the word itself, so its meaning is offered as usual.
const closedClasses = new Set(['pronoun', 'determiner', 'article', 'preposition', 'conjunction', 'conj', 'prep', 'det',
  'pron', 'particle', 'interjection', 'intj', 'modal verb', 'auxiliary', 'contraction', 'postposition', 'adposition']);
export const hasClosedClassEntry = entries => (entries || []).some(entry => closedClasses.has(String(traitValue(entry, 'partOfSpeech') || '').toLowerCase()));

// The note the word panel shows for an English function word: `listed` when the dictionary has
// entries for its spelling (`word.spelling`, the base that supplied them: cannot, can). Below the coverage threshold those entries are other words; above
// it (as, up, like) they cover some of its uses, and the meaning is shown with the note.
export function functionWordNote(word, listed) {
  const kind = `Function word (${word.kind}).`;
  if (!listed) return `${kind} The dictionary has no entry for it. You can enter a meaning in the card set.`;
  return word.automatic ? `${kind} The dictionary's meanings cover only some of its uses.`
    : `${kind} The dictionary's entries for ${word.spelling ? `“${word.spelling}”` : 'this spelling'} cover little of its use.`;
}

// The word panel's result for `expression` with its notes. An English function word whose
// dictionary entries are other words (it, he, will: the acronym IT, helium, the noun "will") gets
// a note; below the coverage threshold its meanings are not offered automatically. Meanings
// found only under another capitalization are not either. `result` is the lookup's: meanings,
// the `spelling` that supplied them (cannot: can), whether that spelling has an entry spelled
// exactly so (`ownSpelling`), a closed-class entry (`closedClass`), and `otherCapitalization`.
export function withNotes(result, expression, language, { initial = false } = {}) {
  const { closedClass, otherCapitalization, spelling, ownSpelling, ...value } = result;
  const word = functionWordOf(expression, spelling, language, { initial,
    ownSpelling: Boolean(ownSpelling) && spelling === expression });
  if (word && !closedClass) {
    return { ...value, note: functionWordNote(word, value.meanings.length > 0),
      ...(word.automatic && !otherCapitalization ? {} : { automatic: false }) };
  }
  if (otherCapitalization) {
    return { ...value, automatic: false, note: 'The dictionary lists this word only with other capitalization.' };
  }
  return value;
}

// Meanings Reading Mode shows for exact-lookup entries in `mode.meaningLanguage`, each once,
// with the examples of its sense that are in the learning language and mark their target.
// Form-of senses ("genitive of м'я́со") are shown only when no entry gives a meaning, and letter
// senses only when no other sense does.
export function readingDefinitions(entries, mode) {
  const meanings = new Map();
  const meaningLanguage = primaryCode(mode.meaningLanguage);
  const glossed = (entries || []).some(entry => (entry.senses || []).some(sense => !isFormOf(sense)
    && (sense.definitions || []).some(definition => definition.text?.value?.trim())));
  // Letter senses ("the 1st letter of the Roman alphabet") too, when another sense has a meaning.
  const worded = (entries || []).some(entry => (entry.senses || []).some(sense => !isFormOf(sense) && !isLetter(sense)
    && (sense.definitions || []).some(definition => definition.text?.value?.trim())));
  for (const entry of entries) {
    for (const sense of entry.senses || []) {
      if ((glossed && isFormOf(sense)) || (worded && isLetter(sense))) continue;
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

// The Latin, Cyrillic, and Greek alphabets a text is written in; other scripts are not told apart.
function alphabets(text) {
  const found = new Set();
  for (const letter of String(text || '').match(/\p{L}/gu) || []) {
    if (/\p{Script=Latin}/u.test(letter)) found.add('latin');
    else if (/\p{Script=Cyrillic}/u.test(letter)) found.add('cyrillic');
    else if (/\p{Script=Greek}/u.test(letter)) found.add('greek');
  }
  return found;
}

// Exact-lookup entries for a word read on a page, without entries written in another alphabet
// (Latin, Cyrillic, Greek): Latin "ja" on a Ukrainian page is not я, which a dictionary lists
// with the romanization "ja". A word in another script keeps every entry. As the
// dictionary-forms endpoint does; the general search keeps every entry.
export function inWordsAlphabet(entries, text) {
  const written = alphabets(text);
  if (!written.size) return entries || [];
  return (entries || []).filter(entry => {
    const own = alphabets(entry?.canonicalForm?.text?.value);
    return !own.size || [...own].some(alphabet => written.has(alphabet));
  });
}

// Words to look up, in order, for a selection: the selection itself, then for one English word
// its regular base forms (dictionaries such as Open English WordNet list only irregular forms,
// so "animals" and "looked" have no entry of their own). `helper` is the reading model, or its
// `englishBases` alone; contractions and possessives keep their own spelling only. A hyphenated
// compound (door-nail, to-morrow) is also looked up as the reading model's `compoundSpellings`:
// spaced and closed (door nail, doornail), and with the base of its last part (pine-apples).
export function lookupSpellings(text, language, helper) {
  const word = String(text || '').trim();
  if (!word) return [];
  const bases = typeof helper === 'function' ? helper : helper?.englishBases;
  const compounds = typeof helper?.compoundSpellings === 'function' ? helper.compoundSpellings(word, language) : [];
  if (compounds.length) return [...new Set([word, ...compounds])];
  if (primaryCode(language) !== 'en' || typeof bases !== 'function' || !/^[A-Za-z]+$/.test(word)) return [word];
  return [word, ...bases(word.toLowerCase())];
}

// The exact-lookup entries One-Click takes a meaning from: those of the first spelling from
// `lookupSpellings` that has entries of its own, best first, where `search(spelling)` returns
// a pack's exact-lookup entries. Entries under another capitalization only are not the word's
// own (windows: Windows, so the base window is used; it: only IT, so nothing). An English
// function word below the coverage threshold gets nothing, unless the pack lists it as a
// function word itself. Returns `{ spelling, entries }` or null.
export async function oneClickEntries(text, language, helper, search, { initial = false } = {}) {
  const word = String(text || '').trim();
  const accept = (spelling, entries) => {
    // The function word may be the base that supplied the entries (cannot: can).
    const functional = functionWordOf(word, spelling, language,
      { initial, ownSpelling: entries.some(entry => canonicalOf(entry) === word) });
    return functional && !functional.automatic && !hasClosedClassEntry(entries) ? null : { spelling, entries };
  };
  let capitalized;
  for (const spelling of lookupSpellings(word, language, helper)) {
    const options = spelling === word ? { initial } : {};
    const entries = rankedEntries(await search(spelling), spelling, options);
    if (!entries.length) continue;
    if (onlyOtherCapitalization(entries, writtenLike(spelling, word), options)) {
      // A sentence-initial Mr or Christmas: its own entries, unless a base form has some.
      if (spelling === word && ownCapitalized(entries, word)) capitalized ??= entries;
      continue;
    }
    return accept(spelling, entries);
  }
  return capitalized ? accept(word, capitalized) : null;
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
