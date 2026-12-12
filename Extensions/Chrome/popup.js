import { makeAPI } from './core.js';
import { readState } from './storage.js';

// The toolbar popup: Reading Mode on or off for the active tab. Everything else happens on the
// page (the word panel and sentence mining) or in Settings (connection and dictionary).
const $ = id => document.getElementById(id);
// Offered in both menus, together with the languages of the installed vocabulary packs.
const COMMON = ['ar', 'de', 'en', 'es', 'fr', 'hi', 'it', 'ja', 'ko', 'nl', 'pl', 'pt', 'ru', 'sv', 'tr', 'uk', 'zh'];
const primary = value => String(value || '').trim().toLowerCase().replaceAll('_', '-').split('-')[0];
const names = new Intl.DisplayNames([navigator.language], { type: 'language' });
const nameOf = code => { try { return names.of(code) || code; } catch { return code; } };
let tab, mode, busy = false, ready = false;

function status(message, kind = '') {
  $('status').textContent = message;
  $('status').className = kind;
}

function render() {
  const on = Boolean(mode);
  $('reading-toggle').textContent = on ? 'Stop reading' : 'Start reading';
  $('reading-toggle').classList.toggle('primary', !on);
  $('reading-toggle').classList.toggle('secondary', on);
  $('reading-toggle').disabled = busy || !ready;
  for (const id of ['reading-language', 'meaning-language']) $(id).disabled = busy || !ready || on;
  document.body.classList.toggle('on', on);
  if (on) status(`On in this tab · ${nameOf(mode.language)} → ${nameOf(mode.meaningLanguage)}`, 'on');
}

function fill(select, codes, chosen) {
  const options = [...new Set([...codes, chosen].filter(Boolean))]
    .map(code => ({ code, name: nameOf(code) }))
    .sort((a, b) => a.name.localeCompare(b.name));
  select.replaceChildren(...options.map(({ code, name }) => new Option(name, code)));
  select.value = chosen && options.some(option => option.code === chosen) ? chosen : options[0]?.code || '';
}

async function send(type, attributes = {}) {
  const result = await chrome.runtime.sendMessage({ type, tabId: tab.id, ...attributes });
  if (result?.error) {
    throw new Error(result.status === 403 ? 'Reconnect in Settings and approve Known Words access in NeoAnki2.' : result.error);
  }
  return result?.value;
}

// The page's declared language, as a first guess for a page you haven't read before.
async function pageLanguage() {
  try {
    const [result] = await chrome.scripting.executeScript({ target: { tabId: tab.id }, func: () => document.documentElement.lang });
    return primary(result?.result);
  } catch { return ''; }
}

async function init() {
  const { config, readingLanguages = {} } = await readState();
  [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (!config.token) {
    status('Connect the companion to NeoAnki2 to start reading.');
    $('connect').textContent = 'Connect to NeoAnki2';
    $('connect').hidden = false;
    return;
  }
  const api = makeAPI(config);
  try {
    await api('/v1/clients/current');
  } catch (error) {
    status(error.message, 'error');
    $('connect').hidden = error.status !== 401 && error.status !== 403;
    return;
  }
  if (!tab?.id || !/^https?:/.test(tab.url || '')) {
    status('Open a web page to read it with NeoAnki2.');
    return;
  }
  const [current, packs, declared] = await Promise.all([
    send('neoankiReadingStatus'),
    api('/v1/vocabulary-packs').then(value => value.data, () => []),
    readingLanguages.language ? '' : pageLanguage(),
  ]);
  mode = current;
  const installed = packs.flatMap(pack => pack.languages || []).map(primary);
  const codes = [...COMMON, ...installed];
  fill($('reading-language'), codes, mode?.language || readingLanguages.language || declared || installed[0]);
  fill($('meaning-language'), codes, mode?.meaningLanguage || readingLanguages.meaningLanguage || primary(navigator.language));
  ready = true;
  if (!mode) status('');
}

$('settings').addEventListener('click', () => chrome.runtime.openOptionsPage());
$('connect').addEventListener('click', () => chrome.runtime.openOptionsPage());
$('reading-form').addEventListener('submit', async event => {
  event.preventDefault();
  if (busy || !ready) return;
  busy = true;
  render();
  if (!mode) status('Starting…');
  try {
    mode = await send(mode ? 'neoankiReadingStop' : 'neoankiReadingStart', {
      language: $('reading-language').value, meaningLanguage: $('meaning-language').value,
    });
    if (!mode) status('Reading Mode is off.');
  } catch (error) {
    status(error.message, 'error');
  } finally {
    busy = false;
    render();
  }
});

init().catch(error => status(error.message, 'error')).finally(render);
