// Card Creator logic shared by the service worker and unit tests. No DOM,
// Chrome, or network access: the worker owns credentials and I/O.

export const ROLES = ['selection', 'sentence', 'meaning', 'notes'];
export const ROLE_LABELS = { selection: 'Selection', sentence: 'Sentence', meaning: 'Meaning', notes: 'Notes' };
export const LIMITS = { title: 1000, url: 2048, excerpt: 10000, quoteContext: 256, contextShown: 32, field: 30000 };
const TEXT_TYPES = new Set(['text', 'richText']);

const NAME_HINTS = {
  selection: /^(front|term|word|expression|question|cue|prompt|target|selection|phrase|vocab)/i,
  sentence: /(sentence|context|example|passage|quote|excerpt)/i,
  meaning: /^(back|meaning|definition|answer|translation|gloss)/i,
  notes: /(notes?|extra|usage|comment|remarks?)$/i,
};

const UUID_PATTERN = /^[\da-f]{8}-[\da-f]{4}-[\da-f]{4}-[\da-f]{4}-[\da-f]{12}$/i;
export const isUUID = value => typeof value === 'string' && UUID_PATTERN.test(value);

export const textFields = type => (type?.fields || []).filter(field => TEXT_TYPES.has(field.type));

/// Suggests which field each role fills, from field names first, then order.
/// A role maps to at most one field and two roles never share a field.
export function suggestRoles(type) {
  const fields = textFields(type);
  const mapping = {};
  const used = new Set();
  for (const role of ROLES) {
    const match = fields.find(field => !used.has(field.id) && NAME_HINTS[role].test(field.name.trim()));
    if (match) { mapping[role] = match.id; used.add(match.id); }
  }
  const unused = () => fields.find(field => !used.has(field.id));
  for (const role of ['selection', 'meaning']) {
    if (mapping[role]) continue;
    const next = unused();
    if (next) { mapping[role] = next.id; used.add(next.id); }
  }
  return mapping;
}

/// A remembered mapping is kept only while its fields still exist as text fields.
export function effectiveRoles(type, remembered) {
  const ids = new Set(textFields(type).map(field => field.id));
  const valid = Object.fromEntries(Object.entries(remembered || {})
    .filter(([role, id]) => ROLES.includes(role) && ids.has(id)));
  return Object.keys(valid).length ? valid : suggestRoles(type);
}

const clip = (value, limit) => (value == null ? '' : String(value)).slice(0, limit);

export function safeURL(value) {
  try {
    const url = new URL(value);
    if (!['http:', 'https:'].includes(url.protocol) || !url.hostname) return null;
    return url.href.length <= LIMITS.url ? url.href : null;
  } catch { return null; }
}

/// The item source for a page capture: title, link, excerpt, and a W3C
/// TextQuoteSelector so the passage can be found again.
export function sourceFor(capture, capturedAt = new Date()) {
  const exact = clip(capture?.text?.trim(), LIMITS.excerpt);
  const url = safeURL(capture?.url);
  const title = clip(capture?.title?.trim(), LIMITS.title);
  if (!exact && !url && !title) return null;
  return {
    ...(title ? { title } : {}),
    ...(url ? { url } : {}),
    ...(exact ? { excerpt: exact } : {}),
    ...(exact ? { locator: {
      kind: 'textQuote',
      prefix: (capture.prefix == null ? '' : String(capture.prefix)).slice(-LIMITS.contextShown),
      exact,
      suffix: clip(capture.suffix, LIMITS.contextShown),
    } } : {}),
    capturedAt: capturedAt.toISOString(),
  };
}

/// The fields, deck, setup, and tags the creator starts with.
export function initialDraft(capture, { meaning = '', deckId = '', itemTypeId = '', tags = [] } = {}) {
  const selection = clip(capture?.text?.trim(), LIMITS.excerpt);
  const sentence = clip(capture?.sentence?.trim(), LIMITS.excerpt);
  return {
    values: { selection, sentence: sentence === selection ? '' : sentence, meaning: clip(meaning, LIMITS.field), notes: '' },
    deckId, itemTypeId, tags: [...tags],
  };
}

export function normalizedTags(text) {
  const tags = (Array.isArray(text) ? text : String(text || '').split(','))
    .map(tag => String(tag).trim().normalize('NFC')).filter(Boolean);
  return [...new Set(tags)].slice(0, 256);
}

/// Required fields the draft leaves empty; one-click opens the creator instead.
export function missingRequired(type, mapping, values) {
  const filled = new Set(ROLES.filter(role => mapping[role] && values[role]?.trim()).map(role => mapping[role]));
  return (type?.fields || []).filter(field => field.isRequired && !filled.has(field.id)).map(field => field.name);
}

/// The `POST /v1/items` body. Roles that share a field are joined by a blank
/// line in role order; empty roles are skipped.
export function itemBody({ id, type, mapping, values, deckId, tags, source, language }) {
  const byField = new Map();
  for (const role of ROLES) {
    const fieldId = mapping[role];
    const text = values[role]?.trim();
    if (!fieldId || !text) continue;
    const entry = byField.get(fieldId) || { parts: [], language: null };
    entry.parts.push(text);
    if (language && ['selection', 'sentence'].includes(role)) entry.language = language;
    byField.set(fieldId, entry);
  }
  const fields = textFields(type).filter(field => byField.has(field.id)).map(field => {
    const entry = byField.get(field.id);
    return { fieldId: field.id, value: { type: 'text', text: clip(entry.parts.join('\n\n'), LIMITS.field),
      ...(entry.language ? { lang: entry.language } : {}) } };
  });
  return {
    id, itemTypeId: type.id, deckId: deckId || null, tags: normalizedTags(tags), fields,
    ...(source ? { source } : {}),
  };
}

/// Reverses `itemBody` for Edit after One-Click: each mapped field's text
/// returns to the first role that targets it.
export function valuesFromItem(item, mapping) {
  const values = { selection: '', sentence: '', meaning: '', notes: '' };
  const seen = new Set();
  for (const role of ROLES) {
    const fieldId = mapping[role];
    if (!fieldId || seen.has(fieldId)) continue;
    seen.add(fieldId);
    const value = item.fields.find(field => field.fieldId === fieldId)?.value;
    if (value?.type === 'text') values[role] = value.text;
  }
  return values;
}

/// Values for Edit. When roles share a field, the saved text cannot be split
/// back reliably, so the values the creator just saved are reused while the
/// item's fields still hold exactly what they produced.
export function valuesForEdit(item, type, mapping, saved) {
  if (saved?.values && saved.itemTypeId === item.itemTypeId) {
    const expected = itemBody({ id: item.id, type, mapping, values: saved.values, deckId: '', tags: [] }).fields;
    const mapped = new Set(Object.values(mapping));
    const actual = item.fields.filter(field => mapped.has(field.fieldId) && field.value?.type === 'text');
    if (expected.length === actual.length && expected.every(field => actual.some(value => value.fieldId === field.fieldId
      && value.value.text === field.value.text))) return { ...saved.values };
  }
  return valuesFromItem(item, mapping);
}

export const primaryLanguage = value => String(value || '').trim().toLowerCase().split(/[-_]/)[0];

/// Pinned defaults as Settings stores them under `creatorPinned`, keeping only
/// well-formed values: a deck id ('' is Unassigned), a setup id, and tags. A
/// missing key means "remember" for that choice.
export function pinnedDefaults(value) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return {};
  return {
    ...(typeof value.deckId === 'string' ? { deckId: value.deckId } : {}),
    ...(typeof value.itemTypeId === 'string' && value.itemTypeId ? { itemTypeId: value.itemTypeId } : {}),
    ...(Array.isArray(value.tags) && normalizedTags(value.tags).length ? { tags: normalizedTags(value.tags) } : {}),
  };
}

/// Choices the creator starts with: pinned defaults from Settings
/// (`state.creatorPinned`) first, then per page language, then the last used
/// anywhere. A pinned Unassigned deck is `deckId: ''`; a missing key means
/// "remember". When something is pinned, `fallback` holds the remembered
/// choice for a pin that no longer exists.
export function rememberedDefaults(state, language) {
  const byLanguage = state.creatorDefaults?.languages?.[primaryLanguage(language)] || {};
  const last = state.creatorDefaults?.last || {};
  const pinned = pinnedDefaults(state.creatorPinned);
  const remembered = {
    deckId: byLanguage.deckId ?? last.deckId ?? '',
    itemTypeId: byLanguage.itemTypeId ?? last.itemTypeId ?? '',
  };
  const isPinned = pinned.deckId != null || pinned.itemTypeId != null;
  return {
    deckId: pinned.deckId ?? remembered.deckId,
    itemTypeId: pinned.itemTypeId ?? remembered.itemTypeId,
    tags: pinned.tags ?? [],
    ...(isPinned ? { fallback: remembered } : {}),
  };
}

/// Remembers a new card's deck and setup. Pins live under their own key, so
/// this never touches them.
export function rememberDefaults(state, language, { deckId, itemTypeId }) {
  const defaults = structuredClone(state.creatorDefaults || {});
  delete defaults.pinned;
  defaults.last = { deckId, itemTypeId };
  const code = primaryLanguage(language);
  if (code) defaults.languages = { ...(defaults.languages || {}), [code]: { deckId, itemTypeId } };
  return defaults;
}

/// The deck and setup to use now: pinned or remembered values that still
/// exist, then the remembered fallback for a deleted pin, else Unassigned and
/// Basic (or the first type with a text field).
export function resolveChoice(defaults, decks, types, basicId) {
  const deckExists = id => id === '' || decks.some(deck => deck.id === id);
  const deckId = [defaults.deckId, defaults.fallback?.deckId].find(id => id != null && deckExists(id)) ?? '';
  const usable = types.filter(type => textFields(type).length);
  const type = usable.find(value => value.id === defaults.itemTypeId)
    || usable.find(value => value.id === defaults.fallback?.itemTypeId)
    || usable.find(value => value.id === basicId) || usable[0];
  return { deckId, itemTypeId: type?.id || '' };
}

/// Deck choices labelled with their parent path ("Languages / Spanish"), sorted by label.
export function deckLabels(decks) {
  const byID = new Map(decks.map(deck => [deck.id, deck]));
  return decks.map(deck => {
    const names = [deck.name];
    const seen = new Set([deck.id]);
    let parent = byID.get(deck.parentId);
    while (parent && !seen.has(parent.id)) { seen.add(parent.id); names.unshift(parent.name); parent = byID.get(parent.parentId); }
    return { id: deck.id, label: names.join(' / ') };
  }).sort((a, b) => a.label.localeCompare(b.label));
}

/// A short meaning from a dictionary entry: up to three distinct definitions.
export function meaningFromEntry(entry) {
  if (!entry) return '';
  const definitions = [...new Set((entry.senses || []).flatMap(sense => (sense.definitions || [])
    .map(definition => definition.text?.value?.trim()).filter(Boolean)))];
  return definitions.slice(0, 3).join('; ');
}

/// The capture for "Create card" from a Reading Mode word. The page supplies
/// only the word, its sentence, 32 characters of context, and the chosen
/// meaning; the worker supplies the tab's title, link, and learning language.
/// Returns null when the message is malformed.
export function readingCapture(message, { title, url, language }) {
  const strings = ['text', 'sentence', 'prefix', 'suffix', 'meaning'];
  if (!message || typeof message !== 'object'
    || strings.some(key => message[key] != null && typeof message[key] !== 'string')) return null;
  const text = (message.text || '').replace(/\s+/g, ' ').trim();
  if (!text || text.length > LIMITS.excerpt) return null;
  const sentence = (message.sentence || '').replace(/\s+/g, ' ').trim();
  return {
    capture: {
      title: clip(title, LIMITS.title), url: safeURL(url) || '', text,
      // A sentence that doesn't contain the word is not its sentence.
      sentence: sentence.length <= LIMITS.excerpt && sentence.includes(text) ? sentence : '',
      prefix: (message.prefix || '').slice(-LIMITS.contextShown), suffix: clip(message.suffix, LIMITS.contextShown),
      language: String(language || ''),
    },
    meaning: clip((message.meaning || '').trim(), LIMITS.field),
  };
}

/// Unfinished saves are stored one per key, `creator-pending:<uuid>`, so a
/// closed tab or a reused tab id never hides or overwrites one.
export const PENDING_PREFIX = 'creator-pending:';
export const pendingKey = id => `${PENDING_PREFIX}${id}`;

/// The oldest unfinished save in a storage snapshot, as `{ id, ...entry }`, or null.
export function oldestPending(stored) {
  const entries = Object.entries(stored || {})
    .filter(([key, value]) => key.startsWith(PENDING_PREFIX) && isUUID(key.slice(PENDING_PREFIX.length))
      && value && typeof value === 'object' && ['POST', 'PUT'].includes(value.method) && value.body)
    .map(([key, value]) => ({ ...value, id: key.slice(PENDING_PREFIX.length) }));
  const time = entry => Date.parse(entry.createdAt) || 0;
  entries.sort((a, b) => time(a) - time(b) || a.id.localeCompare(b.id));
  return entries[0] || null;
}

/// Where an unfinished save came from: the page title and host it was started on.
export function pendingSource(entry) {
  let host = '';
  try { host = entry?.origin ? new URL(entry.origin).host : ''; } catch { host = ''; }
  return { title: clip(typeof entry?.title === 'string' ? entry.title.trim() : '', LIMITS.title), host };
}

export function pendingMessage(entry) {
  const { title, host } = pendingSource(entry);
  const from = title && host ? `“${title}” on ${host}` : title ? `“${title}”` : host || 'an earlier page';
  return `A card from ${from} may not have finished saving. Retry to finish it, or discard it after checking NeoAnki2.`;
}
