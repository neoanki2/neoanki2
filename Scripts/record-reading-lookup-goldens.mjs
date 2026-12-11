#!/usr/bin/env node
// Records what the Chrome companion's JavaScript lookup does today, as golden data for the Swift
// port in Sources/NeoAnkiReading/Lookup (Tests/NeoAnkiReadingTests/Lookup/LookupParityTests.swift).
//
// The real functions run unchanged: core.js and creator-model.js are imported, reading-model.js
// is loaded as Chrome loads it, and the lookup functions of reading-worker.js (lookUpMeanings,
// dictionaryMeanings, readingDictionary, dictionaryForms) and creator-worker.js (lookUpMeaning)
// are taken from their source text and run against a stand-in for the local API. That stand-in
// answers from a cache of real answers of the fixture packs (Extensions/Chrome/tests/corpus/packs),
// which the Swift recorder fills: a query the cache lacks is written to `missing.json`, and
// `--fill` runs `swift test --filter recordLookupQueries` until nothing is missing.
//
//   node Scripts/record-reading-lookup-goldens.mjs --fill
//
// Cases: every lookupSamples word of Tests/NeoAnkiAPITests/ReaderScenarioTests.swift, as written
// and capitalized, inside a sentence and starting one, with the language's pack selected and with
// another language's pack selected (the fallback); and every distinct word of the reading corpus as
// Reading Mode underlines it, with the sentence-initial flag it has on the page.
import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
// NEOANKI_LOOKUP_EXTENSION records another copy of the extension, such as one exported from a commit.
const chrome = process.env.NEOANKI_LOOKUP_EXTENSION || join(root, 'Extensions/Chrome');
const core = await import(pathToFileURL(join(chrome, 'core.js')));
const creatorModel = await import(pathToFileURL(join(chrome, 'creator-model.js')));
const corpus = await import(pathToFileURL(join(chrome, 'tests/corpus.mjs')));
const model = corpus.readingModel();
const plain = value => JSON.parse(JSON.stringify(value));

const cacheDirectory = process.env.NEOANKI_LOOKUP_CACHE || join(root, '.build/reading-lookup-cache');
const cacheFile = join(cacheDirectory, 'answers.json');
const missingFile = join(cacheDirectory, 'missing.json');
const output = join(root, 'Tests/NeoAnkiReadingTests/Lookup/Fixtures');

// --- The local API, answered from recorded pack answers -------------------------------------
const packs = corpus.packManifest().packs.map(pack => ({ id: pack.id, title: pack.title, languages: pack.languages,
  capabilities: pack.capabilities }));
// The dictionary forms the corpus pages were joined with (Japanese runs, hyphenated compounds).
const recordedForms = corpus.recordedForms();
const loadCache = () => existsSync(cacheFile) ? JSON.parse(readFileSync(cacheFile, 'utf8')) : { search: {}, forms: {} };
let cache = loadCache();
const missing = { search: new Map(), forms: new Map() };
const searchKey = (pack, language, limit, query) => [pack, language ?? '', limit, query].join('\u001f');
const formsKey = (pack, language, word) => [pack, language, word].join('\u001f');

function search(pack, params) {
  const query = params.get('query');
  const language = params.get('language') ?? undefined;
  const limit = Number(params.get('limit') || 50);
  const key = searchKey(pack, language, limit, query);
  if (key in cache.search) return cache.search[key];
  missing.search.set(key, { pack, query, language, limit });
  return [];
}

function forms(pack, language, words) {
  const data = {};
  for (const word of words) {
    const key = formsKey(pack, language, word);
    if (!(key in cache.forms)) missing.forms.set(key, { pack, language, word });
    else if (cache.forms[key].length) data[word] = cache.forms[key];
  }
  return data;
}

async function api(path, { method = 'GET', body } = {}) {
  const url = new URL(path, 'http://127.0.0.1');
  const parts = url.pathname.split('/').filter(Boolean).map(decodeURIComponent);
  if (method === 'GET' && url.pathname === '/v1/vocabulary-packs') return { data: packs };
  if (method === 'GET' && parts.length === 4 && parts[3] === 'entries' && url.searchParams.get('mode') === 'exact') {
    return { data: structuredClone(search(parts[2], url.searchParams)) };
  }
  if (method === 'POST' && parts.length === 4 && parts[3] === 'dictionary-forms') {
    return { data: forms(parts[2], body.language, body.words) };
  }
  throw new Error(`Unexpected request ${method} ${path}`);
}

// --- The worker functions, from their source --------------------------------------------------
function between(file, start, end) {
  const source = readFileSync(join(chrome, file), 'utf8');
  const from = source.indexOf(start);
  const to = source.indexOf(end, from);
  if (from < 0 || to < 0) throw new Error(`${file}: cannot find ${start} … ${end}`);
  return source.slice(from, to);
}
const readingSource = between('reading-worker.js', 'const FORMS_CACHE_LIMIT', 'async function captureOptions');
const creatorSource = between('creator-worker.js', 'async function lookUpMeaning', 'async function duplicates');
const config = { packId: '' };
const resolvedForms = new Map();
const imported = Object.keys(core).filter(name => !['makeAPI', 'hasCapabilities'].includes(name));
const reading = new Function('deps', `const { ${imported.join(', ')} } = deps.core;
  const { model, readState, makeAPI, hasCapabilities, resolvedForms } = deps;
  ${readingSource}
  return { readingDictionary, lookUpMeanings };`)({
  core, model, resolvedForms,
  readState: async () => ({ config }), makeAPI: () => api, hasCapabilities: async () => true,
});
const creator = new Function('deps', `const { oneClickEntries, inWordsAlphabet } = deps.core;
  const { meaningFromEntry, primaryLanguage } = deps.creatorModel;
  const globalThis = { NeoAnkiReadingModel: deps.model };
  ${creatorSource}
  return { lookUpMeaning };`)({ core, creatorModel, model });

// --- One case ---------------------------------------------------------------------------------
const meaningLanguage = 'en';
const ids = entries => entries.map(entry => entry.id);

async function record(text, language, selectedPack, initial) {
  config.packId = selectedPack;
  const mode = { language, meaningLanguage };
  // The word's own ranked exact entries in the selected pack, as the panel ranks them.
  const own = (await api(`/v1/vocabulary-packs/${encodeURIComponent(selectedPack)}/entries?${new URLSearchParams(
    { query: text, mode: 'exact', language, limit: '20' })}`)).data;
  const ranked = ids(core.rankedEntries(core.inWordsAlphabet(own, text), text, { initial }));
  // The word panel: meanings, note, whether they are offered automatically, and the lemma saved.
  const panel = plain(await reading.readingDictionary(api, selectedPack, text, mode, { initial }));
  // One-Click: the entries the Card Creator takes a meaning from, and the meaning it fills in.
  let oneClick = null;
  const searchOneClick = async spelling => core.inWordsAlphabet((await api(`/v1/vocabulary-packs/${encodeURIComponent(
    selectedPack)}/entries?${new URLSearchParams({ query: spelling, mode: 'exact', limit: '20',
    ...(creatorModel.primaryLanguage(language) ? { language: creatorModel.primaryLanguage(language) } : {}) })}`)).data, spelling);
  if (text && text.split(/\s+/).length <= 4) {
    const found = await core.oneClickEntries(text, language, model, searchOneClick, { initial });
    if (found) oneClick = { spelling: found.spelling, entries: ids(found.entries) };
  }
  const oneClickMeaning = await creator.lookUpMeaning(api, config, text, language, { initial });
  return {
    ranked,
    meanings: panel.meanings,
    ...(panel.note !== undefined ? { note: panel.note } : {}),
    automatic: panel.automatic !== false,
    ...(panel.lemma !== undefined ? { lemma: panel.lemma } : {}),
    oneClick,
    oneClickMeaning,
  };
}

// --- Cases ------------------------------------------------------------------------------------
function lookupSamples() {
  const source = readFileSync(join(root, 'Tests/NeoAnkiAPITests/ReaderScenarioTests.swift'), 'utf8');
  const literal = source.slice(source.indexOf('private let lookupSamples'), source.indexOf('\n]\n', source.indexOf('private let lookupSamples')));
  const result = {};
  for (const match of literal.matchAll(/"(en|ja|uk)":\s*\[([\s\S]*?)\]/gu)) {
    const body = match[2].split('\n').map(line => line.replace(/\/\/.*$/u, '')).join('\n');
    result[match[1]] = [...new Set([...body.matchAll(/"((?:[^"\\]|\\.)*)"/gu)].map(value => JSON.parse(`"${value[1]}"`)))];
  }
  return result;
}
const capitalized = word => word.charAt(0).toUpperCase() + word.slice(1);
const packFor = language => packs.find(pack => pack.languages[0] === language).id;
const foreignPack = language => packs.find(pack => pack.languages[0] !== language).id;

function sampleCases() {
  const cases = [];
  for (const [language, words] of Object.entries(lookupSamples())) {
    for (const word of words) {
      for (const text of [...new Set([word, capitalized(word)])]) {
        for (const initial of [false, true]) cases.push({ text, language, pack: packFor(language), initial });
      }
      cases.push({ text: word, language, pack: foreignPack(language), initial: false });
    }
  }
  return cases;
}

// Every distinct word of the corpus as Reading Mode underlines it (Japanese joined and hyphenated
// compounds joined through the recorded dictionary forms), with whether it starts its sentence.
function corpusCases() {
  const cases = new Map();
  for (const language of ['en', 'ja', 'uk']) {
    const formsOf = key => recordedForms[packFor(language)][key] || [];
    const sentences = new Intl.Segmenter(language, { granularity: 'sentence' });
    for (const entry of corpus.texts(language)) {
      for (const block of corpus.paragraphs(entry)) {
        const spans = Array.from(sentences.segment(block));
        for (const word of corpus.occurrences(block, language, model, formsOf)) {
          const context = spans.find(value => word.index >= value.index && word.index < value.index + value.segment.length);
          const initial = Boolean(context) && model.startsSentence(context.segment.slice(0, word.index - context.index));
          const key = `${language}\u001f${word.text}\u001f${initial}`;
          if (!cases.has(key)) cases.set(key, { text: word.text, language, pack: packFor(language), initial });
        }
      }
    }
  }
  return [...cases.values()].sort((a, b) => a.language.localeCompare(b.language) || (a.text < b.text ? -1 : a.text > b.text ? 1 : 0)
    || Number(a.initial) - Number(b.initial));
}

async function run(cases) {
  const results = [];
  for (const value of cases) results.push({ ...value, expected: await record(value.text, value.language, value.pack, value.initial) });
  return results;
}

function writeMissing() {
  mkdirSync(cacheDirectory, { recursive: true });
  writeFileSync(missingFile, JSON.stringify({ search: [...missing.search.values()], forms: [...missing.forms.values()] }));
}

const fill = process.argv.includes('--fill');
for (let round = 1; ; round++) {
  missing.search.clear();
  missing.forms.clear();
  resolvedForms.clear();
  const samples = await run(sampleCases());
  const words = await run(corpusCases());
  const count = missing.search.size + missing.forms.size;
  if (!count) {
    mkdirSync(output, { recursive: true });
    // Example sources repeat ("Open English WordNet · … · https://…"): each is stored once, in
    // `sources`, and an example names it by index.
    const golden = cases => {
      const sources = [];
      const index = new Map();
      for (const value of cases) {
        for (const meaning of value.expected.meanings) {
          for (const example of meaning.examples) {
            if (!index.has(example.source)) { index.set(example.source, sources.length); sources.push(example.source); }
            example.source = index.get(example.source);
          }
        }
      }
      return { generatedBy: 'Scripts/record-reading-lookup-goldens.mjs', meaningLanguage, sources, cases };
    };
    writeFileSync(join(output, 'js-lookup-samples.json'), JSON.stringify(golden(samples), null, 1) + '\n');
    writeFileSync(join(output, 'js-lookup-corpus.json'), JSON.stringify(golden(words)) + '\n');
    console.log(`Recorded ${samples.length} sample cases and ${words.length} corpus cases.`);
    break;
  }
  writeMissing();
  console.log(`Round ${round}: ${missing.search.size} searches and ${missing.forms.size} dictionary forms are not recorded yet.`);
  if (!fill) process.exit(2);
  if (round > 12) throw new Error('The recorded answers do not converge.');
  execFileSync('swift', ['test', '--filter', 'recordLookupQueries'], { cwd: root, stdio: 'inherit',
    env: { ...process.env, NEOANKI_RECORD_LOOKUP_QUERIES: cacheDirectory } });
  cache = loadCache();
}
