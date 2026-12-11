// In-page Card Creator: the worker captures the selection, talks to NeoAnki2,
// and drives a panel injected into the active tab. The page never receives
// the token; it only sends the learner's choices back.
import './reading-model.js';
import { allPages, APIError, BASIC_ID, inWordsAlphabet, makeAPI, oneClickEntries, readCapture } from './core.js';
import {
  effectiveRoles, initialDraft, isUUID, itemBody, meaningFromEntry, missingRequired, normalizedTags, oldestPending,
  pendingKey, pendingMessage, pendingSource, primaryLanguage, rememberDefaults, rememberedDefaults, resolveChoice,
  sourceFor, textFields, valuesForEdit,
} from './creator-model.js';
import { readState, storageReady, writeState } from './storage.js';

export const COMMANDS = ['open-card-creator', 'one-click-card'];
const sessionKey = tabId => `creator:${tabId}`;
const MAPPINGS = 'creatorMappings';
const DEFAULTS = 'creatorDefaults';
// Written only by Settings, so card saves and Settings never overwrite each other.
const PINNED = 'creatorPinned';
// Session only: marks an item this extension created in this browser session
// (Undo and Edit are allowed only for these) and keeps the role values behind
// it for Edit from its confirmation.
const savedKey = itemId => `creator-saved:${itemId}`;
const itemPath = itemId => `/v1/items/${encodeURIComponent(itemId)}`;
const NOT_CREATED_HERE = "This card wasn't created here. Edit it in NeoAnki2.";
const CHANGED = 'This card changed in NeoAnki2 since you opened it. Close and edit it again.';

async function unfinished() {
  await storageReady;
  return oldestPending(await chrome.storage.local.get(null));
}

async function pendingEntry(pendingId) {
  if (!isUUID(pendingId)) throw new Error('There is nothing left to retry.');
  const entry = (await local(pendingKey(pendingId)))[pendingKey(pendingId)];
  if (!entry) throw new Error('There is nothing left to retry.');
  return { ...entry, id: pendingId };
}

async function createdHere(itemId) {
  if (!isUUID(itemId)) throw new Error(NOT_CREATED_HERE);
  const record = (await chrome.storage.session.get(savedKey(itemId)))[savedKey(itemId)];
  if (!record) throw new Error(NOT_CREATED_HERE);
  return record;
}

function pendingView(entry) {
  return { mode: 'create', pending: true, pendingId: entry.id, error: pendingMessage(entry), source: pendingSource(entry) };
}

async function local(keys) {
  await storageReady;
  return chrome.storage.local.get(keys);
}

function originOf(url) {
  try {
    const parsed = new URL(url);
    return ['http:', 'https:'].includes(parsed.protocol) ? parsed.origin : null;
  } catch { return null; }
}

async function inject(tabId) {
  await chrome.scripting.executeScript({ target: { tabId }, files: ['creator-page.js'] });
}

async function show(tabId, message) {
  await inject(tabId);
  await chrome.tabs.sendMessage(tabId, message, { frameId: 0 });
}

const deckLabels = decks => {
  const byID = new Map(decks.map(deck => [deck.id, deck]));
  return decks.map(deck => {
    const names = [deck.name];
    const seen = new Set([deck.id]);
    let parent = byID.get(deck.parentId);
    while (parent && !seen.has(parent.id)) { seen.add(parent.id); names.unshift(parent.name); parent = byID.get(parent.parentId); }
    return { id: deck.id, label: names.join(' / ') };
  }).sort((a, b) => a.label.localeCompare(b.label));
};

async function library(api) {
  const [decks, types] = await Promise.all([allPages(api, '/v1/decks'), allPages(api, '/v1/item-types')]);
  return { decks, types: types.filter(type => textFields(type).length) };
}

// Dictionary meaning for a short selection (a word or phrase), from the chosen pack: the best
// ranked entry for the selection, else for its regular English base form ("animals" → animal)
// or the spellings of a hyphenated compound (to-morrow → tomorrow). See `oneClickEntries`:
// lowercase words skip entries that are only capitalized (it: IT), and function words such as
// "a" or "will" get no automatic meaning.
async function lookUpMeaning(api, config, text, language, { initial = false } = {}) {
  if (!config.packId || !text || text.split(/\s+/).length > 4) return '';
  const search = async spelling => {
    // Exact search sorts alphabetically before it truncates; 20 keeps be among am's entries.
    const query = new URLSearchParams({ query: spelling, mode: 'exact', limit: '20',
      ...(primaryLanguage(language) ? { language: primaryLanguage(language) } : {}) });
    return inWordsAlphabet((await api(`/v1/vocabulary-packs/${encodeURIComponent(config.packId)}/entries?${query}`)).data, spelling);
  };
  try {
    const found = await oneClickEntries(text, language, globalThis.NeoAnkiReadingModel, search, { initial });
    return found ? meaningFromEntry(found.entries[0]) : '';
  } catch { return ''; }
}

async function duplicates(api, body) {
  try {
    const { candidates } = await api('/v1/item-duplicate-checks', { method: 'POST', body: { ...body, id: undefined } });
    return candidates.length;
  } catch { return 0; }
}

function viewTypes(types, mappings) {
  return types.map(type => ({
    id: type.id, name: type.name,
    fields: textFields(type).map(field => ({ id: field.id, name: field.name })),
    required: type.fields.filter(field => field.isRequired).map(field => field.id),
    mapping: effectiveRoles(type, mappings[type.id]),
  }));
}

async function context(tabId) {
  return (await chrome.storage.session.get(sessionKey(tabId)))[sessionKey(tabId)];
}

async function pageOrigin(tabId) {
  const origin = originOf((await chrome.tabs.get(tabId)).url);
  if (!origin) throw new Error('The Card Creator works on ordinary web pages.');
  return origin;
}

/// Entry point for the keyboard commands and the popup button.
export async function runCommand(command, tabId) {
  if (!COMMANDS.includes(command)) throw new Error('Unknown Card Creator command.');
  const origin = await pageOrigin(tabId);
  const [{ result: capture }] = await chrome.scripting.executeScript({ target: { tabId }, func: readCapture });
  return openCreator(tabId, capture, { origin, oneClick: command === 'one-click-card' });
}

/// Opens the creator in `tabId` for a capture: from the selection (commands)
/// or from a Reading Mode word. A non-empty `meaning` replaces the dictionary
/// lookup. One-Click saves at once when nothing required is missing.
export async function openCreator(tabId, capture, { origin, oneClick = false, meaning = '' } = {}) {
  origin ??= await pageOrigin(tabId);
  await chrome.storage.session.set({ [sessionKey(tabId)]: { origin, capture } });
  const { config } = await readState();
  if (!config.token) {
    await show(tabId, { type: 'neoankiCreatorShow', view: { error: 'Connect the companion to NeoAnki2 first.', needsConnection: true } });
    return { opened: true };
  }
  const api = makeAPI(config);
  let lib;
  try { lib = await library(api); } catch (error) {
    await show(tabId, { type: 'neoankiCreatorShow', view: {
      error: error.message, needsConnection: error instanceof APIError && [401, 403].includes(error.status) } });
    return { opened: true };
  }
  // Never start a second card over an uncertain save, from any tab; offer Retry instead.
  const waiting = await unfinished();
  if (waiting) {
    await show(tabId, { type: 'neoankiCreatorShow', view: pendingView(waiting) });
    return { opened: true };
  }
  const stored = await local([MAPPINGS, DEFAULTS, PINNED]);
  const defaults = rememberedDefaults({ creatorDefaults: stored[DEFAULTS], creatorPinned: stored[PINNED] }, capture.language);
  const choice = resolveChoice(defaults, lib.decks, lib.types, BASIC_ID);
  // A capitalized selection that starts its sentence ("He") is looked up as a lowercase word.
  const at = capture.sentence ? capture.sentence.indexOf(capture.text) : -1;
  const initial = at >= 0 && Boolean(globalThis.NeoAnkiReadingModel?.startsSentence(capture.sentence.slice(0, at)));
  const filled = meaning.trim() ? meaning : await lookUpMeaning(api, config, capture.text, capture.language, { initial });
  const draft = initialDraft(capture, { meaning: filled, ...choice, tags: defaults.tags });
  const types = viewTypes(lib.types, stored[MAPPINGS] || {});
  const type = lib.types.find(value => value.id === draft.itemTypeId);
  const mapping = types.find(value => value.id === draft.itemTypeId)?.mapping || {};
  const source = sourceFor(capture);
  const body = type && itemBody({ id: crypto.randomUUID(), type, mapping, values: draft.values, deckId: draft.deckId,
    tags: draft.tags, source, language: primaryLanguage(capture.language) });
  const duplicateCount = body && draft.values.selection ? await duplicates(api, body) : 0;
  const view = {
    mode: 'create', draft, decks: deckLabels(lib.decks), types, duplicateCount,
    source: source ? { title: source.title || '', host: source.url ? new URL(source.url).hostname : '' } : null,
  };
  if (oneClick && type) {
    const missing = missingRequired(type, mapping, draft.values);
    if (!missing.length && draft.values.selection) {
      try {
        const saved = await submit(tabId, { draft, mapping }, { duplicateCount });
        await show(tabId, { type: 'neoankiCreatorToast', toast: saved });
        return { created: saved.itemId };
      } catch (error) {
        view.error = error.message;
        view.pending = error.retryable === true;
        if (view.pending) view.pendingId = error.pendingId;
      }
    } else {
      view.notice = draft.values.selection ? `Fill ${missing.join(', ')} to create this card.` : 'Select text on the page first.';
    }
  }
  await show(tabId, { type: 'neoankiCreatorShow', view });
  return { opened: true };
}

const sameFields = (a, b) => JSON.stringify([...a].sort((x, y) => x.fieldId.localeCompare(y.fieldId)))
  === JSON.stringify([...b].sort((x, y) => x.fieldId.localeCompare(y.fieldId)));

/// Sends a saved request. A lost or uncertain response keeps the exact body,
/// key, and If-Match revision so a retry replays it; a definite rejection is
/// released only after a read confirms the item does not exist.
async function sendPending(api, pending) {
  const release = () => chrome.storage.local.remove(pendingKey(pending.id));
  try {
    if (pending.method === 'PUT') {
      const { id, ...replacement } = pending.body;
      return await api(itemPath(id), { method: 'PUT', body: replacement, ifMatch: `"revision-${pending.revision}"` });
    }
    return await api('/v1/items', { method: 'POST', body: pending.body, key: pending.key });
  } catch (error) {
    if (error instanceof APIError && error.status === 412 && pending.method === 'PUT') {
      // A lost response to this same PUT also moves the revision on; it is finished if the item holds exactly these changes.
      const current = await api(itemPath(pending.body.id)).catch(() => null);
      if (current && current.revision === pending.revision + 1 && (current.deckId ?? null) === (pending.body.deckId ?? null)
        && JSON.stringify(current.tags) === JSON.stringify(pending.body.tags) && sameFields(current.fields, pending.body.fields)) {
        return current;
      }
      await release();
      throw new Error(CHANGED);
    }
    if (error instanceof APIError && [400, 404, 409, 413, 422].includes(error.status) && pending.method !== 'PUT') {
      try { return await api(itemPath(pending.body.id)); }
      catch (probe) {
        if (probe instanceof APIError && probe.status === 404) await release();
      }
      throw error;
    }
    if (error instanceof APIError && error.status < 500) {
      await release();
      throw error;
    }
    throw Object.assign(new Error(`${error.message} Your card is kept; choose Retry to finish saving it.`),
      { retryable: true, pendingId: pending.id });
  }
}

async function finish(saved, pending, { duplicateCount = 0 } = {}) {
  await chrome.storage.local.remove(pendingKey(pending.id));
  if (!saved.cardIds?.length) throw new Error('NeoAnki2 saved the item without a study card. Check its card setup in NeoAnki2.');
  const { decks } = await library(makeAPI((await readState()).config)).catch(() => ({ decks: [] }));
  const deck = decks.find(value => value.id === saved.deckId);
  return { itemId: saved.id, deck: deck?.name || 'Unassigned', duplicateCount, edited: pending.method === 'PUT' };
}

async function submit(tabId, { draft, mapping, itemId, revision }, extra = {}) {
  const { config } = await readState();
  const api = makeAPI(config);
  const session = await context(tabId);
  if (itemId !== undefined) {
    await createdHere(itemId);
    if (!Number.isSafeInteger(revision) || revision < 1) throw new Error(CHANGED);
  } else if (await unfinished()) {
    throw new Error('Another card has not finished saving. Close this panel and open the Card Creator again to retry it.');
  }
  const { types } = await library(api);
  const type = types.find(value => value.id === draft.itemTypeId);
  if (!type) throw new Error('Choose a card setup from the list.');
  const effective = effectiveRoles(type, mapping);
  const missing = missingRequired(type, effective, draft.values);
  if (missing.length) throw new Error(`Fill ${missing.join(', ')} before creating the card.`);
  const origin = { port: Number(config.port), clientId: config.clientId, origin: session.origin,
    title: session.capture?.title || '', createdAt: new Date().toISOString() };
  let pending;
  if (itemId !== undefined) {
    const existing = await api(itemPath(itemId));
    // Edit replaces exactly the revision the learner opened; anything newer is theirs to resolve in NeoAnki2.
    if (existing.revision !== revision) throw new Error(CHANGED);
    const body = itemBody({ id: itemId, type, mapping: effective, values: draft.values, deckId: draft.deckId, tags: draft.tags,
      language: primaryLanguage(session?.capture?.language) });
    const mapped = new Set(Object.values(effective));
    const fields = [...existing.fields.filter(field => !mapped.has(field.fieldId)), ...body.fields];
    pending = { method: 'PUT', revision, ...origin,
      body: { id: itemId, itemTypeId: existing.itemTypeId, deckId: body.deckId, tags: body.tags, fields } };
  } else {
    pending = { method: 'POST', key: crypto.randomUUID(), ...origin,
      body: itemBody({ id: crypto.randomUUID(), type, mapping: effective, values: draft.values, deckId: draft.deckId,
        tags: draft.tags, source: sourceFor(session?.capture), language: primaryLanguage(session?.capture?.language) }) };
  }
  const id = crypto.randomUUID();
  // Durable before sending, so a closed tab, restarted worker, or lost response can be retried.
  await chrome.storage.local.set({ [pendingKey(id)]: { ...pending, values: draft.values } });
  pending.id = id;
  if (pending.method === 'POST') {
    // Only new cards update the remembered choices; Edit leaves them alone.
    const stored = await local([MAPPINGS, DEFAULTS]);
    await writeState({
      [MAPPINGS]: { ...(stored[MAPPINGS] || {}), [type.id]: effective },
      [DEFAULTS]: rememberDefaults({ creatorDefaults: stored[DEFAULTS] }, session?.capture?.language,
        { deckId: draft.deckId, itemTypeId: type.id }),
    });
  }
  const saved = await sendPending(api, pending);
  await chrome.storage.session.set({ [savedKey(saved.id)]: { values: draft.values, itemTypeId: type.id } });
  return finish(saved, pending, extra);
}

async function retry(pendingId) {
  const pending = await pendingEntry(pendingId);
  const { config } = await readState();
  if (pending.port !== Number(config.port) || pending.clientId !== config.clientId) {
    throw new Error('This card was started with another connection. Check NeoAnki2 for it before discarding it.');
  }
  const saved = await sendPending(makeAPI(config), pending);
  await chrome.storage.session.set({ [savedKey(saved.id)]: { values: pending.values, itemTypeId: saved.itemTypeId } });
  return finish(saved, pending);
}

async function discard(pendingId) {
  const pending = await pendingEntry(pendingId);
  await chrome.storage.local.remove(pendingKey(pending.id));
  return null;
}

async function undo(itemId) {
  await createdHere(itemId);
  const api = makeAPI((await readState()).config);
  const current = await api(itemPath(itemId));
  await api(itemPath(itemId), { method: 'DELETE', ifMatch: `"revision-${current.revision}"` });
  await chrome.storage.session.remove(savedKey(itemId));
  return { removed: true };
}

async function edit(itemId) {
  const saved = await createdHere(itemId);
  const api = makeAPI((await readState()).config);
  const [item, lib, stored] = await Promise.all([api(itemPath(itemId)), library(api), local([MAPPINGS])]);
  const type = lib.types.find(value => value.id === item.itemTypeId);
  if (!type) throw new Error('This card setup has no text fields to edit here. Open the item in NeoAnki2.');
  const types = viewTypes([type], stored[MAPPINGS] || {});
  const mapping = types[0].mapping;
  return {
    mode: 'edit', itemId, revision: item.revision, decks: deckLabels(lib.decks), types,
    draft: { values: valuesForEdit(item, type, mapping, saved), deckId: item.deckId || '', itemTypeId: item.itemTypeId, tags: item.tags },
    source: item.source ? { title: item.source.title || '', host: item.source.url ? new URL(item.source.url).hostname : '' } : null,
  };
}

async function check(tabId, { draft, mapping }) {
  const { config } = await readState();
  const api = makeAPI(config);
  const { types } = await library(api);
  const type = types.find(value => value.id === draft.itemTypeId);
  if (!type || !draft.values.selection?.trim()) return { duplicateCount: 0 };
  const body = itemBody({ id: crypto.randomUUID(), type, mapping: effectiveRoles(type, mapping), values: draft.values,
    deckId: draft.deckId, tags: draft.tags });
  return { duplicateCount: await duplicates(api, body) };
}

async function handle(message, sender) {
  const extensionPage = sender.url?.startsWith(chrome.runtime.getURL(''));
  if (message.type === 'neoankiCreatorCommand') {
    if (!extensionPage) throw new Error('Open the Card Creator from the companion.');
    return runCommand(message.command, message.tabId);
  }
  const tabId = sender.tab?.id;
  const session = Number.isInteger(tabId) && sender.frameId === 0 ? await context(tabId) : null;
  if (!session || originOf(sender.url) !== session.origin) throw new Error('Open the Card Creator from the companion.');
  switch (message.type) {
  case 'neoankiCreatorSubmit':
    return submit(tabId, { draft: { ...message.draft, tags: normalizedTags(message.draft?.tags) },
      mapping: message.mapping, itemId: message.itemId, revision: message.revision });
  case 'neoankiCreatorRetry': return retry(message.pendingId);
  case 'neoankiCreatorDiscard': return discard(message.pendingId);
  case 'neoankiCreatorCheck': return check(tabId, message);
  case 'neoankiCreatorUndo': return undo(message.itemId);
  case 'neoankiCreatorEdit': return edit(message.itemId);
  case 'neoankiCreatorSettings': await chrome.runtime.openOptionsPage(); return null;
  default: throw new Error('Unknown Card Creator action.');
  }
}

chrome.runtime.onMessage.addListener((message, sender, respond) => {
  if (!message?.type?.startsWith('neoankiCreator')) return;
  handle(message, sender).then(value => respond({ value }),
    error => respond({ error: error.message, status: error.status, retryable: error.retryable === true,
      ...(error.pendingId ? { pendingId: error.pendingId } : {}) }));
  return true;
});

chrome.commands.onCommand.addListener((command, tab) => {
  if (!COMMANDS.includes(command) || !Number.isInteger(tab?.id)) return;
  runCommand(command, tab.id).catch(() => {});
});

chrome.tabs.onRemoved.addListener(tabId => { void chrome.storage.session.remove(sessionKey(tabId)); });
