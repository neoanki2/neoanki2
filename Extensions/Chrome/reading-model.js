// Pure Known Words rules shared by Reading Mode, the worker, and Settings.
// A classic script: content scripts cannot import modules, so it publishes one global.
// Keep matchKey and stateFor in sync with VocabularyTerm.matchKey and
// VocabularySnapshot.state(of:lemmas:) in NeoAnkiCore.
globalThis.NeoAnkiReadingModel = (() => {
  // Unicode White_Space, which Swift's Character.isWhitespace uses (JavaScript's \s differs).
  const whitespace = /[\t-\r \u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]+/u;
  const stressMarked = new Set(['uk', 'ru', 'be']);
  const apostrophes = new Set(['uk', 'be']);
  const labels = { known: 'Known', learning: 'Learning', unfamiliar: 'Not known', unassessed: 'Unassessed', ignored: 'Ignored' };
  const explicit = new Set(['known', 'unfamiliar', 'ignored']);
  const batchLimit = 20000;

  const primaryLanguage = language => String(language || '').trim().replaceAll('_', '-').toLowerCase().split('-')[0];

  // Dictionaries mark stress in uk/ru/be (\u043a\u043d\u0438\u0301\u0436\u043a\u0430); text and match keys leave it out. Case is kept.
  function withoutStress(text, language) {
    const value = String(text);
    return stressMarked.has(primaryLanguage(language)) ? value.normalize('NFD').replace(/[\u0300\u0301]/gu, '').normalize('NFC') : value;
  }

  function matchKey(text, language) {
    // JavaScript lowercases a final \u03a3 to \u03c2; Swift always to \u03c3. Keys use \u03c3 in every language.
    let value = String(text).normalize('NFC').toLowerCase().split(whitespace).filter(Boolean).join(' ').replaceAll('\u03c2', '\u03c3');
    value = withoutStress(value, language);
    if (apostrophes.has(primaryLanguage(language))) value = value.replace(/[\u2019\u02bc]/gu, "'");
    return value;
  }

  // Words such as "constructor" must not read inherited properties.
  const lookup = (map, key) => map && Object.hasOwn(map, key) ? map[key] : undefined;

  // A copy of a snapshot map without a prototype, so `map[key] = state` is safe for "__proto__".
  const record = (map = {}) => Object.assign(Object.create(null), map);

  // The dictionary forms a pack resolved for `word`, from a `{ word: [forms] }` reply.
  const formsIn = (data, word) => {
    const value = lookup(data, word);
    return Array.isArray(value) ? value.filter(form => typeof form === 'string') : [];
  };

  // Words whose endings look inflected but are not, and whose stripped stem is a common word
  // (news → new, its → it, evening → even, number → numb, forest → for).
  const englishLexical = new Set(('news his its series species always perhaps evening during ' +
    'number corner brother mother flower shower tower offer poster master cover border finger hunger shoulder liver ' +
    'proper sober forest honest modest digest interest protest contest harvest earnest').split(' '));
  // Comparatives that double their final consonant (bigger, hottest); other doubled -er words
  // are usually nouns (letter, butter, summer), so only these undouble.
  const doublingAdjectives = new Set('big hot fat thin wet sad red fit flat slim dim mad glad grim trim'.split(' '));

  // Possible base forms of an English word under the regular inflection rules: possessives,
  // plurals and third person, past tense, -ing, and comparatives. Candidates need not be words;
  // Reading Mode only uses one that the learner has already marked.
  function englishBases(word) {
    const bases = new Set();
    const vowel = /[aeiouy]/;
    const add = base => { if (base.length >= 2 && vowel.test(base) && base !== word) bases.add(base); };
    // A one-syllable stem such as "not" or "hop" would have doubled its consonant (hopped),
    // so "noted" and "hoping" come from "note" and "hope", never "not" or "hop".
    const plain = stem => { if (!/^[^aeiou]*[aeiou][b-df-hj-np-tvz]$/.test(stem)) add(stem); };
    const undoubled = stem => /([b-df-hj-np-tv-z])\1$/.test(stem) ? stem.slice(0, -1) : null;
    function inflections(value) {
      if (!/^[a-z]+$/.test(value) || englishLexical.has(value)) return;
      if (value.endsWith('s') && !/(?:ss|us|is)$/.test(value)) {
        if (value.endsWith('ies') && value.length > 4) add(value.slice(0, -3) + 'y');
        // boxes → box and goes → go, but not notes → not.
        if (/(?:[sxzo]|[cs]h)es$/.test(value)) add(value.slice(0, -2));
        add(value.slice(0, -1));
      }
      if (value.endsWith('ed') && value.length >= 4) {
        const stem = value.slice(0, -2);
        if (value.endsWith('ied')) add(value.slice(0, -3) + 'y');
        if (vowel.test(stem)) {
          plain(stem);
          if (undoubled(stem)) add(undoubled(stem));
          // liked → like, but not shed → she, seed → see, or need → nee.
          if (!value.endsWith('eed') || value.length >= 5) add(value.slice(0, -1));
        }
      }
      if (value.endsWith('ing') && value.length >= 5) {
        const stem = value.slice(0, -3);
        if (vowel.test(stem)) {
          if (stem.endsWith('y')) add(stem.slice(0, -1) + 'ie');
          plain(stem);
          if (undoubled(stem)) add(undoubled(stem));
          // taking → take, but not being → bee.
          else if (/[^aeiouy]$/.test(stem)) add(stem + 'e');
        }
      }
      for (const suffix of ['er', 'est']) {
        if (!value.endsWith(suffix) || value.length < suffix.length + 3) continue;
        const stem = value.slice(0, -suffix.length);
        if (!vowel.test(stem)) continue;
        if (stem.endsWith('i')) add(stem.slice(0, -1) + 'y');
        plain(stem);
        if (/[^aeiouy]$/.test(stem)) add(stem + 'e');
        if (doublingAdjectives.has(undoubled(stem))) add(undoubled(stem));
      }
    }
    const key = String(word);
    // Contractions: you're → you, we've → we, don't → do, can't → can, won't → will.
    const negative = /^(.+)n['\u2019]t$/u.exec(key);
    if (negative) {
      const irregular = { ca: 'can', wo: 'will', sha: 'shall' }[negative[1]];
      if (irregular) bases.add(irregular);
      else add(negative[1]);
      return [...bases];
    }
    const contraction = /^(.+)['\u2019](?:re|ve|ll|d|m)$/u.exec(key);
    if (contraction) {
      add(contraction[1]);
      if (contraction[1] === 'i') bases.add('i');
      return [...bases];
    }
    const possessive = /^(.+)['\u2019]s$/u.exec(key) || /^(.+s)['\u2019]$/u.exec(key);
    if (possessive) {
      add(possessive[1]);
      inflections(possessive[1]);
    } else inflections(key);
    return [...bases];
  }

  // The packs Reading Mode asks for dictionary forms in `language`, from `GET /v1/vocabulary-packs`:
  // the selected pack when it covers the language and has morphology; otherwise the selected pack
  // if it covers the language, then other installed packs for the language with morphology.
  function formsPacks(packs, selectedId, language, limit = 3) {
    const primary = primaryLanguage(language);
    const covers = pack => Array.isArray(pack?.languages) && pack.languages.some(code => primaryLanguage(code) === primary);
    const morphology = pack => Array.isArray(pack?.capabilities) && pack.capabilities.includes('morphology');
    const list = Array.isArray(packs) ? packs.filter(pack => typeof pack?.id === 'string' && covers(pack)) : [];
    const selected = list.find(pack => pack.id === selectedId);
    if (selected && morphology(selected)) return [selected.id];
    const others = list.filter(pack => pack.id !== selectedId && morphology(pack)).map(pack => pack.id);
    return [...(selected ? [selected.id] : []), ...others].slice(0, limit);
  }

  const stateOfKey = (snapshot, key) => lookup(snapshot.lemmas, key) ?? lookup(snapshot.expressions, key) ?? 'unassessed';

  // The state of a word in text, given the dictionary forms a pack resolves it to.
  // Every pack form must be known or ignored, which keeps ambiguous forms unassessed.
  // In English, a regular inflection of a known (or learning) word is known (or learning) too;
  // this rule is Reading Mode's own and is not part of VocabularySnapshot.
  function stateFor(snapshot, text, lemmaCandidates = []) {
    const language = snapshot.language;
    const key = matchKey(text, language);
    const own = lookup(snapshot.expressions, key);
    if (typeof own === 'string') return own;
    const states = new Set((Array.isArray(lemmaCandidates) ? lemmaCandidates : []).map(form => matchKey(form, language))
      .map(form => stateOfKey(snapshot, form)));
    if (states.size && [...states].every(state => state === 'known' || state === 'ignored')) {
      return states.has('known') ? 'known' : 'ignored';
    }
    if (states.has('learning')) return 'learning';
    if (primaryLanguage(language) !== 'en' || states.has('unfamiliar')) return 'unassessed';
    // An English form a pack lists under several entries (said: the adjective and "say") is
    // known when any of them is known and none is marked not known.
    if (states.has('known')) return 'known';
    const bases = new Set(englishBases(key).map(base => stateOfKey(snapshot, base)));
    return bases.has('known') ? 'known' : bases.has('learning') ? 'learning' : 'unassessed';
  }

  // Word-like segments with at least one letter. Numbers and symbols are not vocabulary.
  function isCountableWord(segment) {
    if (typeof segment === 'object' && segment?.isWordLike === false) return false;
    const text = typeof segment === 'string' ? segment : segment?.segment;
    return /\p{L}/u.test(text || '');
  }

  // Share of word occurrences that are known. Ignored words are left out; `newWords`
  // counts distinct unassessed words. Takes `{ key, state }` occurrences.
  function coverage(words) {
    let counted = 0, known = 0;
    const fresh = new Set();
    for (const { key, state } of words) {
      if (state === 'ignored') continue;
      counted++;
      if (state === 'known') known++;
      if (state === 'unassessed') fresh.add(key);
    }
    return { counted, known, newWords: fresh.size, percent: counted ? Math.floor(known * 100 / counted) : null };
  }

  // What the panel says about one spelling, from its `GET /v1/known-words?expression=` rows.
  // `fallback` is the snapshot state, used when the spelling has no rows (for example, known
  // through its dictionary form).
  function describe(rows, fallback = 'unassessed') {
    const general = rows.find(row => !row.term?.sense);
    const state = rows.find(row => row.expressionState)?.expressionState || fallback;
    let detail = '';
    if (state === 'known') {
      const marked = general?.judgment === 'known' ? general : rows.find(row => row.judgment === 'known');
      detail = marked ? (marked.origin === 'archivedReviews' ? 'Kept from deleted cards' : 'Marked by you')
        : rows.some(row => row.readingMature) ? 'From reviews' : rows.length ? '' : 'Through its dictionary form';
    }
    return {
      state, label: labels[state] || labels.unassessed, detail,
      clozeMature: rows.some(row => row.clozeMature), explicit: explicit.has(general?.judgment),
      previous: general?.judgment || 'reviewHistory',
    };
  }

  // The dictionary form of an exact pack search, when every entry agrees on one.
  function lemmaFromEntries(entries, language) {
    const forms = (entries || []).map(entry => entry.canonicalForm?.text?.value?.trim()).filter(Boolean);
    return new Set(forms.map(form => matchKey(form, language))).size === 1 ? forms[0] : undefined;
  }

  // "Mark the rest as known": each distinct unassessed single word on the page, except words
  // the reader opened here (`touched` match keys) or whose dictionary form they opened. A word
  // is listed lowercase when the page has it lowercase anywhere, else as first written. Takes
  // `{ key, text, state, phrase }` occurrences; `formsOf` and `lemmaOf` take a match key.
  function restOfPage(words, { language, touched = new Set(), formsOf = () => [], lemmaOf = () => undefined }) {
    const lower = text => text.toLocaleLowerCase(language);
    const chosen = new Map();
    const opened = word => touched.has(word.key) || (formsOf(word.key) || []).some(form => touched.has(matchKey(form, language)));
    for (const word of words) {
      if (word.phrase || word.state !== 'unassessed' || opened(word)) continue;
      const prior = chosen.get(word.key);
      if (!prior || (prior !== lower(prior) && word.text === lower(word.text))) chosen.set(word.key, word.text);
    }
    return Array.from(chosen, ([key, expression]) => {
      const lemma = lemmaOf(key);
      return { key, term: { expression, ...(lemma ? { lemma } : {}) }, judgment: 'known' };
    });
  }

  function chunks(values, size = batchLimit) {
    const result = [];
    for (let index = 0; index < values.length; index += size) result.push(values.slice(index, index + size));
    return result;
  }

  // Bands are `{ end, sample, known }` from most frequent. Returns how many top words to mark:
  // every band up to the first one where the learner knows less than 80% of the sample.
  function placementTarget(bands, total = Infinity) {
    let end = 0;
    for (const band of bands) {
      if (!band.sample || band.known / band.sample < 0.8) break;
      end = band.end;
    }
    return Math.min(end, total);
  }

  return { batchLimit, chunks, coverage, describe, englishBases, formsIn, formsPacks, isCountableWord, lemmaFromEntries, lookup, matchKey, placementTarget,
    primaryLanguage, record, restOfPage, stateFor, withoutStress };
})();
