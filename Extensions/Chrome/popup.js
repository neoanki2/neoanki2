import { choosePair, hasCapabilities, languageTag, makeAPI } from './core.js';
import { readState } from './storage.js';

// The toolbar popup: Reading Mode on or off for the active tab. The languages come from the
// learner's pairs in NeoAnki2 (Known Words → Languages) and the page's own language; the popup asks
// only when the page has no pair. Everything else happens on the page or in Settings.
const $ = id => document.getElementById(id);
const PAIRS = 'vocabulary.language-pairs';
const names = new Intl.DisplayNames([navigator.language], { type: 'language' });
const nameOf = code => { try { return names.of(code) || code; } catch { return code; } };
let tab, mode, pair, busy = false;

function status(message, kind = '') {
  $('status').textContent = message;
  $('status').className = kind;
}

function render() {
  const shown = mode || pair;
  $('pair').hidden = !shown;
  if (shown) {
    $('pair-learning').textContent = nameOf(shown.language);
    $('pair-meaning').textContent = nameOf(shown.meaningLanguage);
    $('pair').title = `Reading ${nameOf(shown.language)}, meanings in ${nameOf(shown.meaningLanguage)}`;
  }
  $('reading-form').hidden = !shown;
  $('reading-toggle').textContent = mode ? 'Stop reading' : 'Start reading';
  $('reading-toggle').classList.toggle('primary', !mode);
  $('reading-toggle').classList.toggle('secondary', Boolean(mode));
  $('reading-toggle').disabled = busy || !shown;
  for (const button of $('choice-buttons').children) button.disabled = busy;
  document.body.classList.toggle('on', Boolean(mode));
  if (mode) status('On in this tab', 'on');
}

async function send(type, attributes = {}) {
  const result = await chrome.runtime.sendMessage({ type, tabId: tab.id, ...attributes });
  if (result?.error) {
    throw new Error(result.status === 403 ? 'Reconnect in Settings and approve Known Words access in NeoAnki2.' : result.error);
  }
  return result?.value;
}

// The page's language as Chrome reads its text, and as the page declares it. Chrome answers
// `und` when it can't tell.
async function pageLanguages() {
  const [detected, declared] = await Promise.all([
    chrome.tabs.detectLanguage(tab.id).catch(() => ''),
    chrome.scripting.executeScript({ target: { tabId: tab.id }, func: () => document.documentElement.lang })
      .then(([result]) => result?.result || '', () => ''),
  ]);
  return { detected: languageTag(detected), declared: languageTag(declared) };
}

async function toggle(next) {
  if (busy) return;
  busy = true;
  render();
  if (!mode) status('Starting…');
  try {
    mode = await send(mode ? 'neoankiReadingStop' : 'neoankiReadingStart', next || {});
    if (!mode) status('Reading Mode is off.');
    $('choices').hidden = Boolean(mode) || $('choices').hidden;
  } catch (error) {
    status(error.message, 'error');
  } finally {
    busy = false;
    render();
  }
}

// The page has no pair: offer each pair, one tap to read the page as that language.
function offer(choices, detected) {
  $('choices').hidden = false;
  $('choices-label').textContent = detected
    ? `This page looks like ${nameOf(detected)}, which isn't one of your languages. Read it as:`
    : 'NeoAnki2 couldn\'t tell this page\'s language. Read it as:';
  $('choice-buttons').replaceChildren(...choices.map(choice => {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'secondary';
    button.textContent = `${nameOf(choice.language)} → ${nameOf(choice.meaningLanguage)}`;
    button.addEventListener('click', () => {
      pair = choice;
      $('choices').hidden = true;
      void toggle(choice);
    });
    return button;
  }));
}

async function init() {
  const { config } = await readState();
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
  // An app without language pairs reads the page's language with meanings in the browser's.
  const [current, pairs, languages] = await Promise.all([
    send('neoankiReadingStatus'),
    hasCapabilities(config, [PAIRS]).then(supported => supported ? api('/v1/language-pairs').then(value => value.data) : [])
      .catch(() => []),
    pageLanguages(),
  ]);
  mode = current;
  $('setup').hidden = Boolean(pairs.length);
  if (mode) return;
  const choice = choosePair(pairs, languages, navigator.language);
  if (choice.pair) {
    pair = choice.pair;
    status('');
  } else if (choice.choices.length) {
    status('');
    offer(choice.choices, choice.detected);
  } else {
    status('NeoAnki2 couldn\'t tell this page\'s language.');
  }
}

$('settings').addEventListener('click', () => chrome.runtime.openOptionsPage());
$('connect').addEventListener('click', () => chrome.runtime.openOptionsPage());
$('reading-form').addEventListener('submit', event => {
  event.preventDefault();
  void toggle(mode ? null : pair);
});

init().catch(error => status(error.message, 'error')).finally(render);
