import { apiBase, hasCapabilities, KNOWN_WORDS, makeAPI, revokeClient, READING_SCOPES, SCOPES } from './core.js';
import { readState, writeState } from './storage.js';

// Settings: the pairing with NeoAnki2 and the vocabulary pack Reading Mode asks first.
const $ = id => document.getElementById(id);
let config;
let busy = true;

function status(message, kind = '') {
  $('status').textContent = message;
  $('status').className = kind;
}

function controls() {
  $('connect').disabled = busy || !config;
  $('disconnect').disabled = busy;
  $('port').disabled = busy;
  $('pack').disabled = busy || !config?.token;
  $('connect').textContent = busy ? 'Waiting…' : config?.token ? 'Reconnect' : 'Connect';
  $('disconnect').hidden = !config?.token;
}

async function dictionaries() {
  const packs = (await makeAPI(config)('/v1/vocabulary-packs')).data;
  packs.sort((a, b) => a.title.localeCompare(b.title));
  $('pack').replaceChildren(new Option('Let NeoAnki2 choose', ''));
  // A pack teaches its target language with meanings in its host language ("ja → en"); older
  // packs declare no host and list their languages.
  const languages = pack => pack.hostLanguage ? `${pack.targetLanguage} → ${pack.hostLanguage}` : pack.languages.join(', ');
  for (const pack of packs) $('pack').add(new Option(`${pack.title} (${languages(pack)})`, pack.id));
  const chosen = config.packId === '' ? '' : packs.find(pack => pack.id === config.packId)?.id || packs[0]?.id || '';
  $('pack').value = chosen;
  config.packId = chosen;
  await writeState({ config });
  $('dictionary-status').textContent = packs.length ? '' : 'No vocabulary packs installed. Add one in NeoAnki2, then reconnect to refresh this list.';
}

// A revoked token must be removed so the next Connect can actually pair.
async function forgetToken() {
  config = { port: config.port, packId: config.packId };
  await writeState({ config });
}

$('connection-form').addEventListener('submit', async event => {
  event.preventDefault();
  if (busy) return;
  busy = true; controls();
  try {
    const port = Number($('port').value);
    apiBase(port);
    const requestedScopes = await hasCapabilities({ port }, [KNOWN_WORDS]) ? [...SCOPES, ...READING_SCOPES] : SCOPES;
    const prior = config.token && port === config.port ? await makeAPI(config)('/v1/clients/current') : null;
    if (!prior || !requestedScopes.every(scope => prior.scopes.includes(scope))) {
      status('Approve “NeoAnki2 Chrome Companion” in NeoAnki2. Keep this tab open while you approve.');
      const paired = await makeAPI({ port })('/v1/pairings', {
        method: 'POST', timeout: 310000,
        body: { displayName: 'NeoAnki2 Chrome Companion', requestedScopes, origin: location.origin },
      });
      const previousConfig = config;
      config = { port, token: paired.token, clientId: paired.client.id,
        ...(config.port === port && config.packId !== undefined ? { packId: config.packId } : {}) };
      await writeState({ config });
      if (prior) await revokeClient(makeAPI(previousConfig)).catch(() => {});
    }
    status('Connected. Open a web page and start Reading Mode from the toolbar.', 'ok');
    await dictionaries();
  } catch (error) {
    if (error.status === 401 || error.status === 403) await forgetToken();
    status(error.message, 'error');
  } finally { busy = false; controls(); }
});

$('disconnect').addEventListener('click', async () => {
  if (busy) return;
  busy = true; controls();
  try {
    try { await revokeClient(makeAPI(config)); }
    catch (error) { if (error.status !== 401) throw error; }
    await forgetToken();
    status('Disconnected.');
  } catch (error) { status(error.message, 'error'); }
  finally { busy = false; controls(); }
});

$('pack').addEventListener('change', async () => {
  config.packId = $('pack').value;
  try { await writeState({ config }); }
  catch { status('The dictionary choice could not be saved. Try again.', 'error'); }
});

async function init() {
  config = (await readState()).config;
  $('port').value = config.port;
  controls();
  if (!config.token) {
    status('Connect once and approve access in NeoAnki2.');
    return;
  }
  await makeAPI(config)('/v1/clients/current');
  status('Connected to NeoAnki2.', 'ok');
  await dictionaries();
}

controls();
init().catch(async error => {
  if (error.status === 401 || error.status === 403) await forgetToken();
  status(error.message, 'error');
}).finally(() => { busy = false; controls(); });
