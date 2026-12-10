// In-page Card Creator: the worker captures the selection, talks to NeoAnki2,
// and drives a panel injected into the active tab. The page never receives
// the token; it only sends the learner's choices back.
import { allPages, APIError, BASIC_ID, makeAPI, readCapture } from './core.js';
import {
  effectiveRoles, initialDraft, itemBody, meaningFromEntry, missingRequired, normalizedTags, primaryLanguage,
  rememberDefaults, rememberedDefaults, resolveChoice, sourceFor, textFields, valuesForEdit,
} from './creator-model.js';
import { readState, storageReady, writeState } from './storage.js';

export const COMMANDS = ['open-card-creator', 'one-click-card'];
const sessionKey = tabId => `creator:${tabId}`;
const pendingKey = tabId => `creator-pending:${tabId}`;
const MAPPINGS = 'creatorMappings';
const DEFAULTS = 'creatorDefaults';
// Session only: the role values behind a card just created, for Edit from its confirmation.
const savedKey = itemId => `creator-saved:${itemId}`;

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

// Dictionary meaning for a short selection (a word or phrase), from the chosen pack.
async function lookUpMeaning(api, config, text, language) {
  if (!config.packId || !text || text.split(/\s+/).length > 4) return '';
  const query = new URLSearchParams({ query: text, mode: 'exact', limit: '5',
    ...(primaryLanguage(language) ? { language: primaryLanguage(language) } : {}) });
  try {
    const { data } = await api(`/v1/vocabulary-packs/${encodeURIComponent(config.packId)}/entries?${query}`);
    return meaningFromEntry(data[0]);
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

/// Entry point for the keyboard commands and the popup button.
export async function runCommand(command, tabId) {
  if (!COMMANDS.includes(command)) throw new Error('Unknown Card Creator command.');
  const tab = await chrome.tabs.get(tabId);
  const origin = originOf(tab.url);
  if (!origin) throw new Error('The Card Creator works on ordinary web pages.');
  const [{ result: capture }] = await chrome.scripting.executeScript({ target: { tabId }, func: readCapture });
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
  const stored = await local([MAPPINGS, DEFAULTS]);
  const defaults = rememberedDefaults({ creatorDefaults: stored[DEFAULTS] }, capture.language);
  const choice = resolveChoice(defaults, lib.decks, lib.types, BASIC_ID);
  const meaning = await lookUpMeaning(api, config, capture.text, capture.language);
  const draft = initialDraft(capture, { meaning, ...choice, tags: defaults.tags });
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
  const unfinished = (await local(pendingKey(tabId)))[pendingKey(tabId)];
  if (unfinished) {
    // Never start a second card over an uncertain save; offer Retry instead.
    view.pending = true;
    view.error = 'A card from this tab may not have finished saving. Retry to finish it, or discard it after checking NeoAnki2.';
    await show(tabId, { type: 'neoankiCreatorShow', view });
    return { opened: true };
  }
  if (command === 'one-click-card' && type) {
    const missing = missingRequired(type, mapping, draft.values);
    if (!missing.length && draft.values.selection) {
      try {
        const saved = await submit(tabId, { draft, mapping }, { duplicateCount });
        await show(tabId, { type: 'neoankiCreatorToast', toast: saved });
        return { created: saved.itemId };
      } catch (error) {
        view.error = error.message;
        view.pending = error.retryable === true;
      }
    } else {
      view.notice = draft.values.selection ? `Fill ${missing.join(', ')} to create this card.` : 'Select text on the page first.';
    }
  }
  await show(tabId, { type: 'neoankiCreatorShow', view });
  return { opened: true };
}

/// Sends a saved request. A lost or uncertain response keeps the exact body and
/// key so a retry replays it; a definite rejection is released only after a
/// read confirms the item does not exist.
async function sendPending(api, tabId, pending) {
  try {
    if (pending.method === 'PUT') {
      const current = await api(`/v1/items/${pending.body.id}`);
      const { id, ...replacement } = pending.body;
      return await api(`/v1/items/${id}`, { method: 'PUT', body: replacement, ifMatch: `"revision-${current.revision}"` });
    }
    return await api('/v1/items', { method: 'POST', body: pending.body, key: pending.key });
  } catch (error) {
    if (error instanceof APIError && [400, 404, 409, 413, 422].includes(error.status) && pending.method !== 'PUT') {
      try { return await api(`/v1/items/${pending.body.id}`); }
      catch (probe) {
        if (probe instanceof APIError && probe.status === 404) await chrome.storage.local.remove(pendingKey(tabId));
      }
      throw error;
    }
    if (error instanceof APIError && error.status < 500) {
      await chrome.storage.local.remove(pendingKey(tabId));
      throw error;
    }
    throw Object.assign(new Error(`${error.message} Your card is kept; choose Retry to finish saving it.`), { retryable: true });
  }
}

async function finish(tabId, saved, pending, { duplicateCount = 0 } = {}) {
  await chrome.storage.local.remove(pendingKey(tabId));
  if (!saved.cardIds?.length) throw new Error('NeoAnki2 saved the item without a study card. Check its card setup in NeoAnki2.');
  const { decks } = await library(makeAPI((await readState()).config)).catch(() => ({ decks: [] }));
  const deck = decks.find(value => value.id === saved.deckId);
  return { itemId: saved.id, deck: deck?.name || 'Unassigned', duplicateCount, edited: pending.method === 'PUT' };
}

async function submit(tabId, { draft, mapping, itemId }, extra = {}) {
  const { config } = await readState();
  const api = makeAPI(config);
  const session = await context(tabId);
  const { types } = await library(api);
  const type = types.find(value => value.id === draft.itemTypeId);
  if (!type) throw new Error('Choose a card setup from the list.');
  const effective = effectiveRoles(type, mapping);
  const missing = missingRequired(type, effective, draft.values);
  if (missing.length) throw new Error(`Fill ${missing.join(', ')} before creating the card.`);
  let pending;
  if (itemId) {
    const existing = await api(`/v1/items/${itemId}`);
    const body = itemBody({ id: itemId, type, mapping: effective, values: draft.values, deckId: draft.deckId, tags: draft.tags,
      language: primaryLanguage(session?.capture?.language) });
    const mapped = new Set(Object.values(effective));
    const fields = [...existing.fields.filter(field => !mapped.has(field.fieldId)), ...body.fields];
    pending = { method: 'PUT', body: { id: itemId, itemTypeId: existing.itemTypeId, deckId: body.deckId, tags: body.tags, fields } };
  } else {
    pending = { method: 'POST', key: crypto.randomUUID(), port: Number(config.port), clientId: config.clientId,
      body: itemBody({ id: crypto.randomUUID(), type, mapping: effective, values: draft.values, deckId: draft.deckId,
        tags: draft.tags, source: sourceFor(session?.capture), language: primaryLanguage(session?.capture?.language) }) };
  }
  // Durable before sending, so a closed tab or lost response can be retried.
  await chrome.storage.local.set({ [pendingKey(tabId)]: pending });
  const stored = await local([MAPPINGS, DEFAULTS]);
  await writeState({
    [MAPPINGS]: { ...(stored[MAPPINGS] || {}), [type.id]: effective },
    [DEFAULTS]: rememberDefaults({ creatorDefaults: stored[DEFAULTS] }, session?.capture?.language,
      { deckId: draft.deckId, itemTypeId: type.id }),
  });
  const saved = await sendPending(api, tabId, pending);
  await chrome.storage.session.set({ [savedKey(saved.id)]: { values: draft.values, itemTypeId: type.id } });
  return finish(tabId, saved, pending, extra);
}

async function retry(tabId) {
  const pending = (await local(pendingKey(tabId)))[pendingKey(tabId)];
  if (!pending) throw new Error('There is nothing left to retry.');
  const { config } = await readState();
  if (pending.method === 'POST' && (pending.port !== Number(config.port) || pending.clientId !== config.clientId)) {
    throw new Error('This card was started with another connection. Check NeoAnki2 for it before discarding it.');
  }
  const saved = await sendPending(makeAPI(config), tabId, pending);
  return finish(tabId, saved, pending);
}

async function undo(itemId) {
  const api = makeAPI((await readState()).config);
  const current = await api(`/v1/items/${itemId}`);
  await api(`/v1/items/${itemId}`, { method: 'DELETE', ifMatch: `"revision-${current.revision}"` });
  await chrome.storage.session.remove(savedKey(itemId));
  return { removed: true };
}

async function edit(tabId, itemId) {
  const api = makeAPI((await readState()).config);
  const [item, lib, stored, session] = await Promise.all([api(`/v1/items/${itemId}`), library(api), local([MAPPINGS]),
    chrome.storage.session.get(savedKey(itemId))]);
  const type = lib.types.find(value => value.id === item.itemTypeId);
  if (!type) throw new Error('This card setup has no text fields to edit here. Open the item in NeoAnki2.');
  const types = viewTypes([type], stored[MAPPINGS] || {});
  const mapping = types[0].mapping;
  return {
    mode: 'edit', itemId, decks: deckLabels(lib.decks), types,
    draft: { values: valuesForEdit(item, type, mapping, session[savedKey(itemId)]), deckId: item.deckId || '', itemTypeId: item.itemTypeId, tags: item.tags },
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
      mapping: message.mapping, itemId: message.itemId });
  case 'neoankiCreatorRetry': return retry(tabId);
  case 'neoankiCreatorDiscard': await chrome.storage.local.remove(pendingKey(tabId)); return null;
  case 'neoankiCreatorCheck': return check(tabId, message);
  case 'neoankiCreatorUndo': return undo(message.itemId);
  case 'neoankiCreatorEdit': return edit(tabId, message.itemId);
  case 'neoankiCreatorSettings': await chrome.runtime.openOptionsPage(); return null;
  default: throw new Error('Unknown Card Creator action.');
  }
}

chrome.runtime.onMessage.addListener((message, sender, respond) => {
  if (!message?.type?.startsWith('neoankiCreator')) return;
  handle(message, sender).then(value => respond({ value }),
    error => respond({ error: error.message, status: error.status, retryable: error.retryable === true }));
  return true;
});

chrome.commands.onCommand.addListener((command, tab) => {
  if (!COMMANDS.includes(command) || !Number.isInteger(tab?.id)) return;
  runCommand(command, tab.id).catch(() => {});
});

chrome.tabs.onRemoved.addListener(tabId => { void chrome.storage.session.remove(sessionKey(tabId)); });
